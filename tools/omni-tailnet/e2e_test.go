//go:build !android

package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

type ndjsonEvent map[string]any

type runHandle struct {
	cfg       config
	cancel    context.CancelFunc
	stdinW    *io.PipeWriter
	stdoutR   *io.PipeReader
	events    chan ndjsonEvent
	runDone   chan struct{}
	runResult error
	stopOnce  sync.Once
	stopErr   error
}

func startRunHandle(parentCtx context.Context, cfg config, deps runDeps) *runHandle {
	ctx, cancel := context.WithCancel(parentCtx)
	stdinR, stdinW := io.Pipe()
	stdoutR, stdoutW := io.Pipe()
	h := &runHandle{
		cfg:     cfg,
		cancel:  cancel,
		stdinW:  stdinW,
		stdoutR: stdoutR,
		events:  make(chan ndjsonEvent, 32),
		runDone: make(chan struct{}),
	}
	go func() {
		h.runResult = run(ctx, cfg, stdinR, stdoutW, io.Discard, deps)
		_ = stdoutW.CloseWithError(h.runResult)
		close(h.runDone)
	}()
	go func() {
		defer close(h.events)
		dec := json.NewDecoder(stdoutR)
		for {
			var ev ndjsonEvent
			if err := dec.Decode(&ev); err != nil {
				return
			}
			h.events <- ev
		}
	}()
	return h
}

func (h *runHandle) stop(t *testing.T) {
	t.Helper()
	h.stopOnce.Do(func() {
		_ = h.stdinW.Close()
		h.cancel()
		select {
		case <-h.runDone:
		case <-time.After(15 * time.Second):
			h.stopErr = fmt.Errorf("did not stop within 15s")
		}
		_ = h.stdoutR.Close()
	})
	if h.stopErr != nil {
		t.Errorf("run(%s) shutdown problem: %v", h.cfg.Mode, h.stopErr)
	}
}

func nextEvent(t *testing.T, h *runHandle, timeout time.Duration) (ndjsonEvent, bool) {
	t.Helper()
	select {
	case ev, ok := <-h.events:
		return ev, ok
	case <-time.After(timeout):
		t.Fatalf("timed out waiting for NDJSON event from %s", h.cfg.Mode)
		return nil, false
	}
}

func waitReady(t *testing.T, h *runHandle, timeout time.Duration) (string, int) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for {
		rem := time.Until(deadline)
		if rem <= 0 {
			t.Fatalf("timed out waiting for ready from %s", h.cfg.Mode)
		}
		ev, ok := nextEvent(t, h, rem)
		if !ok {
			t.Fatalf("event stream closed before ready for %s", h.cfg.Mode)
		}
		st, _ := ev["state"].(string)
		switch st {
		case "login":
			u, _ := ev["url"].(string)
			if u == "" {
				t.Fatalf("login event with empty url: %v", ev)
			}
			t.Logf("sidecar %s emitted login URL (length %d)", h.cfg.Mode, len(u))
		case "ready":
			ip, _ := ev["ip"].(string)
			portFloat, _ := ev["port"].(float64)
			if ip == "" || portFloat <= 0 {
				t.Fatalf("malformed ready event: %v", ev)
			}
			return ip, int(portFloat)
		case "error":
			t.Fatalf("sidecar %s emitted error event: %v", h.cfg.Mode, ev)
		default:
			t.Fatalf("unexpected state in event: %v", ev)
		}
	}
}

func startLocalEchoServer(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	t.Cleanup(func() {
		_ = ln.Close()
		wg.Wait()
	})
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			wg.Add(1)
			go func(c net.Conn) {
				defer wg.Done()
				defer c.Close()
				buf := make([]byte, 32*1024)
				for {
					n, err := c.Read(buf)
					if n > 0 {
						if _, werr := c.Write(buf[:n]); werr != nil {
							return
						}
					}
					if err != nil {
						return
					}
				}
			}(c)
		}
	}()
	return ln.Addr().(*net.TCPAddr).Port
}

func TestOfflineEndToEndTwoTSNetNodesForwarding(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Second)
	defer cancel()

	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })

	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{
		DERPMap: derpMap,
		DNSConfig: &tailcfg.DNSConfig{
			Proxied: true,
		},
		MagicDNSDomain: "tail-scale.ts.net",
		Logf:           logger.Discard,
	}
	hs := httptest.NewUnstartedServer(control)
	control.HTTPTestServer = hs
	hs.Start()
	t.Cleanup(hs.Close)
	controlURL := hs.URL

	backendPort := startLocalEchoServer(t)
	stateBase := t.TempDir()
	serveDir := filepath.Join(stateBase, "serve-state")

	deps := runDeps{controlURL: controlURL, statusPollInterval: 100 * time.Millisecond}
	serveCfg := config{
		Mode:     "serve",
		StateDir: serveDir,
		Hostname: "omni-e2e-serve",
		Target:   fmt.Sprintf("127.0.0.1:%d", backendPort),
	}
	serveH := startRunHandle(ctx, serveCfg, deps)
	defer serveH.stop(t)

	serveIP, servePort := waitReady(t, serveH, 60*time.Second)
	if servePort != serveListenPort {
		t.Fatalf("serve ready port = %d, want %d", servePort, serveListenPort)
	}
	if ip, err := netip.ParseAddr(serveIP); err != nil || !cgnatPrefix.Contains(ip.Unmap()) {
		t.Fatalf("serve ready ip %q not in 100.64.0.0/10", serveIP)
	}

	if fi, err := os.Stat(serveDir); err != nil || fi.Mode().Perm() != 0o700 {
		t.Fatalf("state dir permissions = %v (err=%v), want 0700", fi, err)
	}
	stateFile := filepath.Join(serveDir, "tailscaled.state")
	if fi, err := os.Stat(stateFile); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("tailscaled.state permissions = %v (err=%v), want 0600", fi, err)
	}

	dialCfg := config{
		Mode:     "dial",
		StateDir: filepath.Join(stateBase, "dial-state"),
		Hostname: "omni-e2e-dial",
		Target:   fmt.Sprintf("%s:17321", serveIP),
	}
	dialH := startRunHandle(ctx, dialCfg, deps)
	defer dialH.stop(t)

	dialIP, dialPort := waitReady(t, dialH, 60*time.Second)
	if ip, err := netip.ParseAddr(dialIP); err != nil || !cgnatPrefix.Contains(ip.Unmap()) {
		t.Fatalf("dial ready ip %q not in 100.64.0.0/10", dialIP)
	}
	if dialIP == serveIP {
		t.Fatalf("serve and dial got identical tailnet IP %s; expected two distinct nodes", serveIP)
	}
	if dialPort == serveListenPort || dialPort <= 0 {
		t.Fatalf("dial ready port = %d, expected ephemeral local port", dialPort)
	}
	t.Logf("two nodes ready: serve=%s:%d dialIP=%s localDialPort=%d", serveIP, servePort, dialIP, dialPort)

	localAddr := fmt.Sprintf("127.0.0.1:%d", dialPort)

	// 1) Half-close write -> read echo until EOF through both sidecars.
	{
		c, err := net.DialTimeout("tcp", localAddr, 15*time.Second)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		_ = c.SetDeadline(time.Now().Add(30 * time.Second))
		payload := make([]byte, 64*1024)
		_, _ = rand.Read(payload)
		if _, err := c.Write(payload); err != nil {
			t.Fatal(err)
		}
		if tc, ok := c.(*net.TCPConn); ok {
			_ = tc.CloseWrite()
		}
		got, err := io.ReadAll(c)
		if err != nil {
			t.Fatalf("ReadAll through tunnel: %v", err)
		}
		if !bytes.Equal(got, payload) {
			t.Fatalf("half-close echo mismatch: got %d bytes, want %d", len(got), len(payload))
		}
	}

	// 2) Large full-duplex transfer without half-close.
	{
		c, err := net.DialTimeout("tcp", localAddr, 15*time.Second)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		_ = c.SetDeadline(time.Now().Add(45 * time.Second))
		payload := make([]byte, 1<<20)
		_, _ = rand.Read(payload)
		werrCh := make(chan error, 1)
		go func() {
			_, werr := c.Write(payload)
			werrCh <- werr
		}()
		got := make([]byte, len(payload))
		if _, err := io.ReadFull(c, got); err != nil {
			t.Fatalf("ReadFull large echo: %v", err)
		}
		if err := <-werrCh; err != nil {
			t.Fatalf("Write large payload: %v", err)
		}
		if !bytes.Equal(got, payload) {
			t.Fatal("large payload mismatch through tunnel")
		}
	}

	// 3) Concurrent connections.
	{
		const workers = 4
		errs := make(chan error, workers)
		for i := 0; i < workers; i++ {
			go func(i int) {
				c, err := net.DialTimeout("tcp", localAddr, 15*time.Second)
				if err != nil {
					errs <- err
					return
				}
				defer c.Close()
				_ = c.SetDeadline(time.Now().Add(30 * time.Second))
				payload := bytes.Repeat([]byte{byte(65 + i)}, 32*1024+i*17)
				if _, err := c.Write(payload); err != nil {
					errs <- err
					return
				}
				got := make([]byte, len(payload))
				_, err = io.ReadFull(c, got)
				if err == nil && !bytes.Equal(got, payload) {
					err = fmt.Errorf("worker %d payload mismatch", i)
				}
				errs <- err
			}(i)
		}
		for i := 0; i < workers; i++ {
			if err := <-errs; err != nil {
				t.Fatalf("concurrent connection failed: %v", err)
			}
		}
	}

	// 4) Close serve stdin -> clean EOF shutdown, then restart with same state dir
	// and verify persisted identity (same tailnet IP, no login required).
	_ = serveH.stdinW.Close()
	select {
	case <-serveH.runDone:
		if serveH.runResult != nil {
			t.Fatalf("serve exited non-nil on stdin EOF: %v", serveH.runResult)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("serve did not exit cleanly after stdin EOF")
	}
	for ev := range serveH.events {
		if st, _ := ev["state"].(string); st == "error" {
			t.Fatalf("serve emitted error event after ready: %v", ev)
		}
	}
	_ = serveH.stdoutR.Close()
	serveH.cancel()

	serveRestartH := startRunHandle(ctx, serveCfg, deps)
	defer serveRestartH.stop(t)
	restartedIP, restartedPort := waitReady(t, serveRestartH, 60*time.Second)
	if restartedIP != serveIP || restartedPort != servePort {
		t.Fatalf("restarted serve got %s:%d, expected persisted %s:%d", restartedIP, restartedPort, serveIP, servePort)
	}
	t.Logf("persistence verified: restarted serve kept IP %s on port %d", restartedIP, restartedPort)
}

func TestRunRejectsPublicDialTargetBeforeStarting(t *testing.T) {
	stateDir := filepath.Join(t.TempDir(), "never-created")
	cfg := config{
		Mode:     "dial",
		StateDir: stateDir,
		Hostname: "bad-target",
		Target:   "8.8.8.8:17321",
	}
	var out bytes.Buffer
	err := run(context.Background(), cfg, nil, &out, io.Discard, runDeps{})
	if err == nil {
		t.Fatal("expected error for public dial target")
	}
	var ev map[string]any
	if jerr := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &ev); jerr != nil {
		t.Fatalf("error output not single NDJSON object: %v (%q)", jerr, out.String())
	}
	if ev["state"] != "error" {
		t.Fatalf("unexpected event: %v", ev)
	}
	if _, serr := os.Stat(stateDir); !os.IsNotExist(serr) {
		t.Fatalf("state dir should not be created for invalid target; stat err=%v", serr)
	}
}
