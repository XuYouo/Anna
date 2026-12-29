package main

import (
	"os"
	"strings"

	"tailscale.com/envknob"
)

func init() {
	sanitizeEnvironment()
}

func sanitizeEnvironment() {
	for _, kv := range os.Environ() {
		key, _, ok := strings.Cut(kv, "=")
		if !ok {
			continue
		}
		if strings.HasPrefix(key, "TS_") || strings.HasPrefix(key, "TSNET_") {
			envknob.Setenv(key, "")
			_ = os.Unsetenv(key)
		}
	}
}
