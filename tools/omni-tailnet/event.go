package main

import (
	"encoding/json"
	"io"
	"regexp"
	"sync"
)

type loginEvent struct {
	State string `json:"state"`
	URL   string `json:"url"`
}

type readyEvent struct {
	State string `json:"state"`
	IP    string `json:"ip"`
	Port  int    `json:"port"`
}

type errorEvent struct {
	State   string `json:"state"`
	Message string `json:"message"`
}

var (
	urlPattern     = regexp.MustCompile(`https?://[^\s"'<>]+`)
	authKeyPattern = regexp.MustCompile(`tskey-[A-Za-z0-9_-]+`)
)

func redactSecrets(s string) string {
	s = urlPattern.ReplaceAllString(s, "[redacted-url]")
	s = authKeyPattern.ReplaceAllString(s, "[redacted-key]")
	return s
}

type emitter struct {
	mu           sync.Mutex
	enc          *json.Encoder
	readyEmitted bool
}

func newEmitter(w io.Writer) *emitter {
	return &emitter{enc: json.NewEncoder(w)}
}

func (e *emitter) emitLogin(url string) {
	if url == "" {
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.readyEmitted {
		return
	}
	_ = e.enc.Encode(loginEvent{State: "login", URL: url})
}

func (e *emitter) emitReady(ip string, port int) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.readyEmitted {
		return
	}
	e.readyEmitted = true
	_ = e.enc.Encode(readyEvent{State: "ready", IP: ip, Port: port})
}

func (e *emitter) emitError(msg string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	_ = e.enc.Encode(errorEvent{State: "error", Message: redactSecrets(msg)})
}
