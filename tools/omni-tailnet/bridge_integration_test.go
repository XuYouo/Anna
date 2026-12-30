//go:build !android

package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

const bridgeITOptInEnv = "OMNI_BRIDGE_TAILNET_E2E"
const bridgeITHandoffEnv = "OMNI_BRIDGE_E2E_HANDOFF"

type bridgeITSafeBuffer struct {
	mu  sync.Mutex
	buf strings.Builder
}

func (b *bridgeITSafeBuffer) WriteString(s string) {
	b.mu.Lock()
	b.buf.WriteString(s)
	b.mu.Unlock()
}

func (b *bridgeITSafeBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

func writeBridgeITHandoff(path string, payload map[string]any) error {
	data, err := json.MarshalIndent(payload, "", "  ")
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func stopBridgeITSidecar(t *testing.T, h *runHandle) {
	t.Helper()
	_ = h.stdinW.Close()
	h.cancel()
	select {
	case <-h.runDone:
	case <-time.After(15 * time.Second):
		t.Logf("warning: sidecar %s did not stop within 15s of cancel; closing stdout pipe", h.cfg.Mode)
	}
	_ = h.stdoutR.Close()
}

func bridgeITSidecarStopper(t *testing.T, h *runHandle) func() {
	var once sync.Once
	return func() {
		once.Do(func() { stopBridgeITSidecar(t, h) })
	}
}

func bridgeITHTTPCheck(client *http.Client, url, bearer string) (int, map[string]any, error) {
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		return 0, nil, err
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return 0, nil, err
	}
	var decoded map[string]any
	if len(body) > 0 {
		if jerr := json.Unmarshal(body, &decoded); jerr != nil {
			return resp.StatusCode, nil, fmt.Errorf("non-JSON response from %s: %q", url, body)
		}
	}
	return resp.StatusCode, decoded, nil
}

func TestBridgeCrossLayerTailnetAcceptance(t *testing.T) {
	if os.Getenv(bridgeITOptInEnv) != "1" {
		t.Skipf("opt-in cross-layer test; run with %s=1", bridgeITOptInEnv)
	}

	ctx, cancelAll := context.WithTimeout(context.Background(), 210*time.Second)
	defer cancelAll()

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
	deps := runDeps{controlURL: hs.URL, statusPollInterval: 100 * time.Millisecond}

	controlLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = controlLn.Close() })

	tokenBytes := make([]byte, 32)
	if _, err := rand.Read(tokenBytes); err != nil {
		t.Fatal(err)
	}
	controlToken := hex.EncodeToString(tokenBytes)

	handoffPath := filepath.Join(t.TempDir(), "handoff.json")
	if err := writeBridgeITHandoff(handoffPath, map[string]any{
		"controlAddr":  controlLn.Addr().String(),
		"controlToken": controlToken,
		"phase":        "awaiting_bridge",
	}); err != nil {
		t.Fatalf("stage initial handoff file: %v", err)
	}

	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	flutterBin := os.Getenv("FLUTTER_BIN")
	if flutterBin == "" {
		flutterBin = filepath.Join(home, ".local", "share", "flutter", "bin", "flutter")
	}
	dartBin := os.Getenv("DART_BIN")
	if dartBin == "" {
		dartBin = filepath.Join(home, ".local", "share", "flutter", "bin", "cache", "dart-sdk", "bin", "dart")
	}
	if st, err := os.Stat(flutterBin); err != nil || st.IsDir() {
		t.Fatalf("flutter binary not usable at %s: %v", flutterBin, err)
	}
	if st, err := os.Stat(dartBin); err != nil || st.IsDir() {
		t.Fatalf("dart binary not usable at %s: %v", dartBin, err)
	}

	uiDir, err := filepath.Abs(filepath.Join("..", "..", "ui"))
	if err != nil {
		t.Fatal(err)
	}
	const dartTestRel = "test/desktop/interconnect/bridge_tailnet_e2e_test.dart"
	if _, err := os.Stat(filepath.Join(uiDir, filepath.FromSlash(dartTestRel))); err != nil {
		t.Fatalf("dart interconnect test missing: %v", err)
	}

	cmdCtx, cancelCmd := context.WithCancel(ctx)
	defer cancelCmd()
	cmd := exec.CommandContext(cmdCtx, flutterBin,
		"test", "--no-pub", "--reporter", "expanded", dartTestRel)
	cmd.Dir = uiDir
	cmd.Stdin = nil
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Env = append(os.Environ(),
		bridgeITOptInEnv+"=1",
		bridgeITHandoffEnv+"="+handoffPath,
		"OMNI_BRIDGE_DART_BIN="+dartBin,
		"DASH__SUPPRESS_ANALYTICS=true",
		"FLUTTER_SUPPRESS_ANALYTICS=true",
		"DART_SUPPRESS_ANALYTICS=true",
	)
	stdoutPipe, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	stderrPipe, err := cmd.StderrPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatalf("start flutter test: %v", err)
	}

	var output bridgeITSafeBuffer
	var scanWg sync.WaitGroup
	scan := func(r io.Reader, prefix string) {
		defer scanWg.Done()
		sc := bufio.NewScanner(r)
		sc.Buffer(make([]byte, 64*1024), 1024*1024)
		for sc.Scan() {
			line := sc.Text()
			output.WriteString(line + "\n")
			t.Logf("%s%s", prefix, line)
		}
	}
	scanWg.Add(2)
	go scan(stdoutPipe, "flutter: ")
	go scan(stderrPipe, "flutter stderr: ")

	var cmdWaitErr error
	cmdDone := make(chan struct{})
	go func() {
		cmdWaitErr = cmd.Wait()
		scanWg.Wait()
		close(cmdDone)
	}()

	// Registered last so it runs first on cleanup: kill the entire process group
	// (flutter wrapper, flutter_tester and any stray fixture children).
	t.Cleanup(func() {
		cancelCmd()
		if cmd.Process != nil {
			_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
			_ = cmd.Process.Kill()
		}
		select {
		case <-cmdDone:
		case <-time.After(10 * time.Second):
			t.Logf("warning: flutter test process did not exit within 10s after kill")
		}
	})

	type acceptResult struct {
		conn net.Conn
		err  error
	}
	if tcpLn, ok := controlLn.(*net.TCPListener); ok {
		_ = tcpLn.SetDeadline(time.Now().Add(90 * time.Second))
	}
	acceptCh := make(chan acceptResult, 1)
	go func() {
		c, aerr := controlLn.Accept()
		acceptCh <- acceptResult{conn: c, err: aerr}
	}()

	var ctrlConn net.Conn
	select {
	case ar := <-acceptCh:
		if ar.err != nil {
			t.Fatalf("accept Dart control connection: %v", ar.err)
		}
		ctrlConn = ar.conn
	case <-cmdDone:
		t.Fatalf("flutter test exited before control connection (err=%v)", cmdWaitErr)
	case <-time.After(95 * time.Second):
		t.Fatal("timed out waiting for Dart control connection")
	}
	t.Cleanup(func() { _ = ctrlConn.Close() })
	_ = ctrlConn.SetReadDeadline(time.Now().Add(60 * time.Second))

	ctrlDec := json.NewDecoder(ctrlConn)
	ctrlEnc := json.NewEncoder(ctrlConn)

	var helloMsg map[string]any
	if err := ctrlDec.Decode(&helloMsg); err != nil {
		t.Fatalf("decode hello_from_dart from control channel: %v", err)
	}
	if helloMsg["type"] != "hello_from_dart" || helloMsg["controlToken"] != controlToken {
		t.Fatalf("unexpected or unauthenticated control hello: %v", helloMsg)
	}
	bridgePortFloat, ok := helloMsg["bridgePort"].(float64)
	if !ok || bridgePortFloat < 1 || bridgePortFloat > 65535 {
		t.Fatalf("invalid bridgePort in control hello: %v", helloMsg["bridgePort"])
	}
	bridgePort := int(bridgePortFloat)
	bridgeToken, _ := helloMsg["token"].(string)
	authorizedCwd, _ := helloMsg["authorizedCwd"].(string)
	if bridgeToken == "" || authorizedCwd == "" {
		t.Fatalf("control hello missing token or authorizedCwd: %v", helloMsg)
	}
	t.Logf("Dart BridgeServer listening on loopback port %d (cwd=%s); starting tsnet serve/dial sidecars", bridgePort, authorizedCwd)

	stateBase := filepath.Dir(handoffPath)
	stateDir, _ := helloMsg["stateDir"].(string)
	if stateDir != filepath.Join(stateBase, "Library", "Application Support", "com.xuyouo.anna.macos", "omni-tailnet") {
		t.Fatalf("unexpected desktop state path %q", stateDir)
	}
	serveCfg := config{
		Mode:     "serve",
		StateDir: stateDir,
		Hostname: "omni-bridge-e2e-serve",
		Target:   fmt.Sprintf("127.0.0.1:%d", bridgePort),
	}
	serveH := startRunHandle(ctx, serveCfg, deps)
	stopServe := bridgeITSidecarStopper(t, serveH)
	t.Cleanup(stopServe)
	serveIP, servePort := waitReady(t, serveH, 60*time.Second)
	if servePort != serveListenPort {
		t.Fatalf("serve ready port = %d, want %d", servePort, serveListenPort)
	}
	if ip, err := netip.ParseAddr(serveIP); err != nil || !cgnatPrefix.Contains(ip.Unmap()) {
		t.Fatalf("serve IP %q not in CGNAT range", serveIP)
	}

	dialCfg := config{
		Mode:     "dial",
		StateDir: filepath.Join(stateBase, "dial-state"),
		Hostname: "omni-bridge-e2e-dial",
		Target:   fmt.Sprintf("%s:%d", serveIP, serveListenPort),
	}
	dialH := startRunHandle(ctx, dialCfg, deps)
	stopDial := bridgeITSidecarStopper(t, dialH)
	t.Cleanup(stopDial)
	dialIP, dialPort := waitReady(t, dialH, 60*time.Second)
	if dialIP == serveIP {
		t.Fatalf("expected two distinct tailnet nodes, both got %s", dialIP)
	}
	if ip, err := netip.ParseAddr(dialIP); err != nil || !cgnatPrefix.Contains(ip.Unmap()) {
		t.Fatalf("dial IP %q not in CGNAT range", dialIP)
	}
	if dialPort == serveListenPort || dialPort <= 0 {
		t.Fatalf("unexpected dial local port %d", dialPort)
	}

	// Go-side verification straight through the dial local port (same endpoint
	// Android uses after rewriteBridgeUrlThroughTunnel) before handing off.
	httpClient := &http.Client{
		Transport: &http.Transport{Proxy: nil},
		Timeout:   20 * time.Second,
	}
	localHTTP := fmt.Sprintf("http://127.0.0.1:%d", dialPort)
	if status, body, err := bridgeITHTTPCheck(httpClient, localHTTP+"/health", ""); err != nil || status != http.StatusUnauthorized || body["error"] != "unauthorized" {
		t.Fatalf("unauthenticated /health via dial port: status=%d body=%v err=%v", status, body, err)
	}
	if status, body, err := bridgeITHTTPCheck(httpClient, localHTTP+"/fs/list", ""); err != nil || status != http.StatusUnauthorized {
		t.Fatalf("unauthenticated /fs/list via dial port: status=%d body=%v err=%v", status, body, err)
	}
	if status, body, err := bridgeITHTTPCheck(httpClient, localHTTP+"/health", bridgeToken); err != nil || status != http.StatusOK || body["ok"] != true {
		t.Fatalf("authorized /health via dial port: status=%d body=%v err=%v", status, body, err)
	}
	t.Logf("Go HTTP smoke via dial port %d ok: /health and /fs/list enforce token", dialPort)

	tunnelReady := map[string]any{
		"type":      "tunnel_ready",
		"serveIp":   serveIP,
		"servePort": servePort,
		"dialIp":    dialIP,
		"dialPort":  dialPort,
	}
	if err := writeBridgeITHandoff(handoffPath, map[string]any{
		"controlAddr":  controlLn.Addr().String(),
		"controlToken": controlToken,
		"phase":        "tunnel_ready",
		"serveIp":      serveIP,
		"servePort":    servePort,
		"dialIp":       dialIP,
		"dialPort":     dialPort,
	}); err != nil {
		t.Fatalf("stage tunnel_ready handoff: %v", err)
	}

	_ = ctrlConn.SetWriteDeadline(time.Now().Add(15 * time.Second))
	if err := ctrlEnc.Encode(tunnelReady); err != nil {
		t.Fatalf("send tunnel_ready to Dart: %v", err)
	}
	_ = ctrlConn.SetReadDeadline(time.Now().Add(135 * time.Second))

	type ctrlEvent struct {
		msg map[string]any
		err error
	}
	doneCh := make(chan ctrlEvent, 1)
	go func() {
		var m map[string]any
		err := ctrlDec.Decode(&m)
		doneCh <- ctrlEvent{msg: m, err: err}
	}()

	clientFinished := false
	select {
	case ev := <-doneCh:
		clientFinished = true
		if ev.err == nil && ev.msg["type"] == "dart_client_done" {
			t.Log("Dart client finished tunnel assertions (dart_client_done)")
		} else if ev.err != nil {
			t.Logf("Dart control channel closed (err=%v); checking flutter exit code", ev.err)
		} else {
			t.Logf("Dart sent final control message: %v", ev.msg)
		}
	case <-cmdDone:
		clientFinished = false
		t.Logf("flutter test exited before final control message (err=%v)", cmdWaitErr)
	case <-time.After(140 * time.Second):
		t.Fatal("timed out waiting for Dart client to finish tunnel assertions")
	}

	// Tear down sidecars promptly once Dart is done with tunnel traffic.
	stopDial()
	stopServe()

	select {
	case <-cmdDone:
	case <-time.After(60 * time.Second):
		t.Fatalf("flutter test did not exit within 60s after client finished (clientFinished=%v)", clientFinished)
	}
	if cmdWaitErr != nil {
		t.Fatalf("flutter interconnect test failed: %v\n%s", cmdWaitErr, output.String())
	}
	t.Log("cross-layer acceptance passed: QR pairing, token guards, WS auth rejection and ACP turn over two real tsnet nodes")
}
