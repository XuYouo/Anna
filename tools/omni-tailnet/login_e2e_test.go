//go:build !android

package main

import (
	"context"
	"net/http/httptest"
	"net/netip"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func TestOfflineInteractiveLoginEventThenReady(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()

	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })

	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{
		DERPMap:        derpMap,
		RequireAuth:    true,
		DNSConfig:      &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain: "tail-scale.ts.net",
		Logf:           logger.Discard,
	}
	hs := httptest.NewUnstartedServer(control)
	control.HTTPTestServer = hs
	hs.Start()
	t.Cleanup(hs.Close)

	backendPort := startLocalEchoServer(t)
	cfg := config{
		Mode:     "serve",
		StateDir: filepath.Join(t.TempDir(), "login-state"),
		Hostname: "omni-login-test",
		Target:   "127.0.0.1:" + itoa(backendPort),
	}
	h := startRunHandle(ctx, cfg, runDeps{controlURL: hs.URL, statusPollInterval: 100 * time.Millisecond})
	defer h.stop(t)

	var loginURL string
	for loginURL == "" {
		ev, ok := nextEvent(t, h, 30*time.Second)
		if !ok {
			t.Fatal("event stream closed before login")
		}
		switch st := ev["state"].(string); st {
		case "login":
			if len(ev) != 2 {
				t.Fatalf("login event must have exactly state and url keys: %v", ev)
			}
			loginURL, _ = ev["url"].(string)
			if loginURL == "" {
				t.Fatalf("empty login url: %v", ev)
			}
		case "ready":
			t.Fatalf("received ready before interactive login approval: %v", ev)
		case "error":
			t.Fatalf("received error before login: %v", ev)
		default:
			t.Fatalf("unexpected event before login: %v", ev)
		}
	}

	select {
	case ev := <-h.events:
		if st := ev["state"].(string); st == "ready" {
			t.Fatalf("ready emitted before login was approved: %v", ev)
		}
	case <-time.After(300 * time.Millisecond):
	}

	if !control.CompleteAuth(loginURL) {
		t.Fatalf("testcontrol rejected auth URL %q", loginURL)
	}
	readyIP, readyPort := waitReady(t, h, 45*time.Second)
	if readyPort != serveListenPort || !cgnatPrefix.Contains(netip.MustParseAddr(readyIP).Unmap()) {
		t.Fatalf("unexpected ready after login: ip=%s port=%d", readyIP, readyPort)
	}
	t.Logf("interactive login verified: received login URL, approved via testcontrol, then ready ip=%s port=%d", readyIP, readyPort)
}

func itoa(n int) string {
	return strconv.Itoa(n)
}
