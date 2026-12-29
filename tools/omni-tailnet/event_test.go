package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func TestEmitterNDJSONSchemaAndOrdering(t *testing.T) {
	var buf bytes.Buffer
	em := newEmitter(&buf)
	em.emitLogin("https://login.tailscale.com/a/abc123")
	em.emitReady("100.64.0.7", 17321)
	em.emitLogin("https://login.tailscale.com/a/late")
	em.emitError("boom with https://login.tailscale.com/a/secretkey and tskey-auth-123456")

	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) != 3 {
		t.Fatalf("expected 3 lines, got %d: %q", len(lines), buf.String())
	}

	wantExact := []string{
		`{"state":"login","url":"https://login.tailscale.com/a/abc123"}`,
		`{"state":"ready","ip":"100.64.0.7","port":17321}`,
	}
	for i, want := range wantExact {
		if lines[i] != want {
			t.Errorf("line %d = %s, want %s", i, lines[i], want)
		}
	}

	var errObj map[string]any
	if err := json.Unmarshal([]byte(lines[2]), &errObj); err != nil {
		t.Fatalf("error line not valid JSON: %v", err)
	}
	if errObj["state"] != "error" || len(errObj) != 2 {
		t.Fatalf("unexpected error object: %v", errObj)
	}
	msg, _ := errObj["message"].(string)
	if strings.Contains(msg, "login.tailscale.com") || strings.Contains(msg, "tskey-") {
		t.Fatalf("error message leaked secret material: %q", msg)
	}
}
