//go:build android

package main

import (
	_ "tailscale.com/feature/androidbin"
	"tailscale.com/net/netmon"
)

func init() {
	ensurePlatformHooks()
}

func ensurePlatformHooks() {
	if !netmon.HookInterfacesFallback.IsSet() {
		netmon.HookInterfacesFallback.Set(syntheticInterfaces)
	}
}
