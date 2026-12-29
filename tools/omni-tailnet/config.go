package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"net/netip"
	"path/filepath"
	"strings"
)

const serveListenPort = 17321

var (
	cgnatPrefix = netip.MustParsePrefix("100.64.0.0/10")
	tsV6Prefix  = netip.MustParsePrefix("fd7a:115c:a1e0::/48")
)

type config struct {
	Mode     string
	StateDir string
	Hostname string
	Target   string
}

func parseConfig(args []string) (config, error) {
	fs := flag.NewFlagSet("omni-tailnet", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	mode := fs.String("mode", "", "serve or dial")
	stateDir := fs.String("state-dir", "", "absolute path to private state directory")
	hostname := fs.String("hostname", "", "tailnet node hostname")
	target := fs.String("target", "", "host:port target")
	if err := fs.Parse(args); err != nil {
		return config{}, fmt.Errorf("invalid arguments: %w", err)
	}
	if fs.NArg() != 0 {
		return config{}, fmt.Errorf("unexpected positional arguments: %v", fs.Args())
	}
	cfg := config{
		Mode:     *mode,
		StateDir: *stateDir,
		Hostname: *hostname,
		Target:   *target,
	}
	if err := cfg.validate(); err != nil {
		return config{}, err
	}
	return cfg, nil
}

func (cfg config) validate() error {
	if cfg.Mode != "serve" && cfg.Mode != "dial" {
		return fmt.Errorf("--mode must be serve or dial, got %q", cfg.Mode)
	}
	if cfg.StateDir == "" || !filepath.IsAbs(cfg.StateDir) {
		return fmt.Errorf("--state-dir must be an absolute path, got %q", cfg.StateDir)
	}
	hostname := strings.TrimSpace(cfg.Hostname)
	if hostname == "" || len(hostname) > 253 || strings.ContainsAny(hostname, "\r\n\x00") {
		return errors.New("--hostname must be a non-empty node name without control characters")
	}
	switch cfg.Mode {
	case "serve":
		return validateServeTarget(cfg.Target)
	case "dial":
		return validateDialTarget(cfg.Target)
	}
	return nil
}

func validateServeTarget(target string) error {
	ap, err := netip.ParseAddrPort(target)
	if err != nil {
		return fmt.Errorf("serve --target must be 127.0.0.1:<port>, got %q", target)
	}
	if ap.Addr() != netip.MustParseAddr("127.0.0.1") || ap.Port() == 0 {
		return fmt.Errorf("serve --target must be 127.0.0.1:<port>, got %q", target)
	}
	return nil
}

func isTailnetIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	if ip.Is4() {
		return cgnatPrefix.Contains(ip)
	}
	return ip.Is6() && tsV6Prefix.Contains(ip)
}

func validateDialTarget(target string) error {
	ap, err := netip.ParseAddrPort(target)
	if err != nil {
		return fmt.Errorf("dial --target must be a tailnet IP literal:17321, got %q", target)
	}
	if !isTailnetIP(ap.Addr()) || ap.Port() != serveListenPort {
		return fmt.Errorf("dial --target must be a tailnet IP (100.64.0.0/10 or fd7a:115c:a1e0::/48) on port 17321, got %q", target)
	}
	return nil
}
