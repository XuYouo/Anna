package main

import (
	"os"
	"testing"

	"tailscale.com/envknob"
)

func TestSanitizeEnvironment(t *testing.T) {
	keys := []string{
		"TS_AUTHKEY", "TS_AUTH_KEY", "TS_CLIENT_SECRET", "TS_CLIENT_ID",
		"TS_ID_TOKEN", "TS_AUDIENCE", "TS_CONTROL_URL", "TS_DISABLE_FEATURE",
		"TSNET_FORCE_LOGIN",
	}
	for _, k := range keys {
		val := "poison-value"
		if k == "TSNET_FORCE_LOGIN" {
			val = "true"
		}
		t.Setenv(k, val)
		envknob.Setenv(k, val)
		k := k
		t.Cleanup(func() { envknob.Setenv(k, "") })
	}
	if !envknob.Bool("TSNET_FORCE_LOGIN") {
		t.Fatal("precondition failed: TSNET_FORCE_LOGIN should be cached true")
	}
	t.Setenv("OMNI_UNRELATED_TEST_VAR", "keep-me")

	sanitizeEnvironment()

	for _, k := range keys {
		if v, ok := os.LookupEnv(k); ok {
			t.Errorf("expected %s removed from environment, still set to %q", k, v)
		}
	}
	if envknob.Bool("TSNET_FORCE_LOGIN") {
		t.Fatal("TSNET_FORCE_LOGIN still true after sanitizeEnvironment")
	}
	if got := os.Getenv("OMNI_UNRELATED_TEST_VAR"); got != "keep-me" {
		t.Fatalf("unrelated env modified: %q", got)
	}
}
