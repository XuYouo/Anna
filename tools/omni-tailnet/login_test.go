package main

import (
	"context"
	"sync"
	"testing"
	"time"

	"tailscale.com/ipn/ipnstate"
)

type fakeStatusSource struct {
	mu   sync.Mutex
	urls []string
	idx  int
}

func (f *fakeStatusSource) Status(ctx context.Context) (*ipnstate.Status, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	u := f.urls[f.idx]
	if f.idx < len(f.urls)-1 {
		f.idx++
	}
	return &ipnstate.Status{AuthURL: u}, nil
}

func TestWatchLoginDedupAndCancel(t *testing.T) {
	src := &fakeStatusSource{urls: []string{
		"",
		"https://login.tailscale.com/a/one",
		"https://login.tailscale.com/a/one",
		"https://login.tailscale.com/a/two",
	}}
	ctx, cancel := context.WithCancel(context.Background())
	var mu sync.Mutex
	var got []string
	done := make(chan struct{})
	go func() {
		defer close(done)
		watchLogin(ctx, src, 5*time.Millisecond, func(u string) {
			mu.Lock()
			got = append(got, u)
			mu.Unlock()
		})
	}()

	deadline := time.After(3 * time.Second)
	for {
		mu.Lock()
		n := len(got)
		mu.Unlock()
		if n >= 2 {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("timeout waiting for 2 login URLs, got %v", got)
		case <-time.After(10 * time.Millisecond):
		}
	}
	time.Sleep(30 * time.Millisecond)
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("watchLogin did not exit on context cancel")
	}

	mu.Lock()
	defer mu.Unlock()
	if len(got) != 2 || got[0] != "https://login.tailscale.com/a/one" || got[1] != "https://login.tailscale.com/a/two" {
		t.Fatalf("unexpected login URLs: %v", got)
	}
}
