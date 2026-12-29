package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"sync"
	"time"

	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

const serveTailnetListenAddr = ":17321"

type runDeps struct {
	controlURL         string
	statusPollInterval time.Duration
}

type statusSource interface {
	Status(ctx context.Context) (*ipnstate.Status, error)
}

func watchLogin(ctx context.Context, src statusSource, interval time.Duration, emit func(string)) {
	if interval <= 0 {
		interval = 500 * time.Millisecond
	}
	lastURL := ""
	poll := func() {
		pollCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
		st, err := src.Status(pollCtx)
		cancel()
		if err != nil || st == nil || st.AuthURL == "" || ctx.Err() != nil {
			return
		}
		if st.AuthURL != lastURL {
			lastURL = st.AuthURL
			emit(st.AuthURL)
		}
	}
	poll()
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			poll()
		}
	}
}

func watchStdinEOF(ctx context.Context, stdin io.Reader, cancel context.CancelFunc) {
	if stdin == nil {
		return
	}
	go func() {
		buf := make([]byte, 4096)
		for {
			_, err := stdin.Read(buf)
			if err != nil {
				cancel()
				return
			}
		}
	}()
}

func run(parentCtx context.Context, cfg config, stdin io.Reader, stdout, stderr io.Writer, deps runDeps) error {
	em := newEmitter(stdout)
	if err := cfg.validate(); err != nil {
		em.emitError(err.Error())
		return err
	}

	sanitizeEnvironment()
	ensurePlatformHooks()

	if err := os.MkdirAll(cfg.StateDir, 0o700); err != nil {
		em.emitError("cannot create state directory: " + err.Error())
		return err
	}
	if err := os.Chmod(cfg.StateDir, 0o700); err != nil {
		em.emitError("cannot secure state directory permissions: " + err.Error())
		return err
	}

	ctx, cancel := context.WithCancel(parentCtx)
	defer cancel()
	watchStdinEOF(ctx, stdin, cancel)

	tracker := newConnTracker()
	defer tracker.closeAll()

	srv := &tsnet.Server{
		Dir:          cfg.StateDir,
		Hostname:     cfg.Hostname,
		ControlURL:   deps.controlURL,
		Ephemeral:    false,
		RunWebClient: false,
		UserLogf:     func(string, ...any) {},
		Logf:         nil,
	}
	defer srv.Close()

	lc, err := srv.LocalClient()
	if err != nil {
		if ctx.Err() != nil {
			return nil
		}
		em.emitError("tsnet start failed: " + err.Error())
		return err
	}

	loginCtx, stopLoginWatch := context.WithCancel(ctx)
	var loginWg sync.WaitGroup
	loginWg.Add(1)
	go func() {
		defer loginWg.Done()
		watchLogin(loginCtx, lc, deps.statusPollInterval, em.emitLogin)
	}()
	stopLoginWatcher := func() {
		stopLoginWatch()
		loginWg.Wait()
	}

	st, err := srv.Up(ctx)
	if err != nil {
		stopLoginWatcher()
		if ctx.Err() != nil {
			return nil
		}
		err = errors.New(redactSecrets("tsnet up failed: " + err.Error()))
		em.emitError(err.Error())
		return err
	}

	ip4 := tailscaleIPv4(srv, st)
	if !ip4.IsValid() {
		stopLoginWatcher()
		err := errors.New("tsnet reached Running state without an IPv4 tailnet address")
		em.emitError(err.Error())
		return err
	}
	ipStr := ip4.String()

	var ln net.Listener
	var readyPort int
	switch cfg.Mode {
	case "serve":
		ln, err = srv.Listen("tcp", serveTailnetListenAddr)
		if err != nil {
			stopLoginWatcher()
			if ctx.Err() != nil {
				return nil
			}
			em.emitError("tsnet listen failed: " + err.Error())
			return err
		}
		readyPort = serveListenPort
	case "dial":
		ln, err = net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			stopLoginWatcher()
			if ctx.Err() != nil {
				return nil
			}
			em.emitError("local listen failed: " + err.Error())
			return err
		}
		readyPort = ln.Addr().(*net.TCPAddr).Port
	}

	defer ln.Close()
	em.emitReady(ipStr, readyPort)
	stopLoginWatcher()

	acceptDone := make(chan struct{})
	go func() {
		defer close(acceptDone)
		<-ctx.Done()
		_ = ln.Close()
	}()

	acceptErr := serveAccepted(ctx, ln, cfg, srv, tracker)
	wasCanceled := ctx.Err() != nil
	cancel()
	_ = ln.Close()
	<-acceptDone
	tracker.closeAll()

	if wasCanceled || parentCtx.Err() != nil {
		return nil
	}
	if acceptErr != nil {
		err := errors.New(redactSecrets("listener failed: " + acceptErr.Error()))
		em.emitError(err.Error())
		return err
	}
	return nil
}

func tailscaleIPv4(srv *tsnet.Server, st *ipnstate.Status) netip.Addr {
	if st != nil {
		for _, ip := range st.TailscaleIPs {
			if ip.Is4() {
				return ip.Unmap()
			}
		}
	}
	ip4, _ := srv.TailscaleIPs()
	if ip4.Is4() {
		return ip4.Unmap()
	}
	return netip.Addr{}
}

func serveAccepted(ctx context.Context, ln net.Listener, cfg config, srv *tsnet.Server, tracker *connTracker) error {
	for {
		conn, err := ln.Accept()
		if err != nil {
			if ctx.Err() != nil || errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		go handleAcceptedConn(ctx, conn, cfg, srv, tracker)
	}
}

func handleAcceptedConn(ctx context.Context, src net.Conn, cfg config, srv *tsnet.Server, tracker *connTracker) {
	dialCtx, cancelDial := context.WithTimeout(ctx, 30*time.Second)
	defer cancelDial()

	var dst net.Conn
	var dialErr error
	if cfg.Mode == "serve" {
		var d net.Dialer
		dst, dialErr = d.DialContext(dialCtx, "tcp", cfg.Target)
	} else {
		dst, dialErr = srv.Dial(dialCtx, "tcp", cfg.Target)
	}
	if dialErr != nil {
		_ = src.Close()
		return
	}
	proxyBidirectional(ctx, src, dst, tracker)
}
