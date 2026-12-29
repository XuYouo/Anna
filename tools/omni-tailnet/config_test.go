package main

import (
	"strings"
	"testing"
)

func TestParseConfig(t *testing.T) {
	abs := t.TempDir()
	validServe := []string{"--mode", "serve", "--state-dir", abs, "--hostname", "node-a", "--target", "127.0.0.1:43210"}
	validDial := []string{"--mode", "dial", "--state-dir", abs, "--hostname", "node-b", "--target", "100.100.1.2:17321"}

	if _, err := parseConfig(validServe); err != nil {
		t.Fatalf("valid serve rejected: %v", err)
	}
	if _, err := parseConfig(validDial); err != nil {
		t.Fatalf("valid dial rejected: %v", err)
	}

	cases := []struct {
		name string
		args []string
	}{
		{"no args", nil},
		{"bad mode", []string{"--mode", "proxy", "--state-dir", abs, "--hostname", "h", "--target", "127.0.0.1:80"}},
		{"relative state dir", []string{"--mode", "serve", "--state-dir", "rel/dir", "--hostname", "h", "--target", "127.0.0.1:80"}},
		{"empty hostname", []string{"--mode", "serve", "--state-dir", abs, "--hostname", "  ", "--target", "127.0.0.1:80"}},
		{"serve non-loopback target", []string{"--mode", "serve", "--state-dir", abs, "--hostname", "h", "--target", "192.168.1.5:8080"}},
		{"serve 0.0.0.0 target", []string{"--mode", "serve", "--state-dir", abs, "--hostname", "h", "--target", "0.0.0.0:8080"}},
		{"serve port zero", []string{"--mode", "serve", "--state-dir", abs, "--hostname", "h", "--target", "127.0.0.1:0"}},
		{"serve hostname target", []string{"--mode", "serve", "--state-dir", abs, "--hostname", "h", "--target", "localhost:8080"}},
		{"extra positional arg", append(append([]string{}, validServe...), "extra")},
		{"unknown flag", append(append([]string{}, validServe...), "--control-url", "http://evil")},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := parseConfig(tc.args); err == nil {
				t.Fatalf("expected error for args %v", tc.args)
			}
		})
	}
}

func TestValidateDialTarget(t *testing.T) {
	valid := []string{
		"100.64.0.1:17321",
		"100.100.1.2:17321",
		"100.127.255.255:17321",
		"[fd7a:115c:a1e0::1]:17321",
		"[::ffff:100.64.0.5]:17321",
	}
	for _, target := range valid {
		if err := validateDialTarget(target); err != nil {
			t.Errorf("expected valid tailnet target %q, got %v", target, err)
		}
	}

	invalid := []string{
		"8.8.8.8:17321",
		"1.1.1.1:17321",
		"100.63.255.255:17321",
		"100.128.0.1:17321",
		"127.0.0.1:17321",
		"192.168.1.1:17321",
		"10.0.0.5:17321",
		"172.16.0.1:17321",
		"169.254.1.1:17321",
		"0.0.0.0:17321",
		"[::1]:17321",
		"[::ffff:8.8.8.8]:17321",
		"100.64.0.1:80",
		"100.64.0.1:17320",
		"100.64.0.1:17322",
		"100.64.0.1",
		"example.com:17321",
		"localhost:17321",
		"100.64.0.1:17321:extra",
	}
	for _, target := range invalid {
		err := validateDialTarget(target)
		if err == nil {
			t.Errorf("expected rejection for non-tailnet target %q", target)
			continue
		}
		if strings.Contains(err.Error(), "tskey-") {
			t.Fatalf("unexpected key material in error: %v", err)
		}
	}
}
