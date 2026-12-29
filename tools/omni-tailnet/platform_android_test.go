//go:build android

package main

import (
	"testing"

	"tailscale.com/feature"
	"tailscale.com/net/netmon"
)

func TestAndroidNetmonFallbackRegistered(t *testing.T) {
	ensurePlatformHooks()
	if !netmon.HookInterfacesFallback.IsSet() {
		t.Fatal("netmon.HookInterfacesFallback must be set on Android for standalone binaries")
	}
	if !feature.IsRegistered("androidbin") {
		t.Fatal("expected tailscale.com/feature/androidbin to be registered")
	}
	ifs, err := netmon.GetInterfaceList()
	if err != nil {
		t.Fatalf("netmon.GetInterfaceList failed on Android: %v", err)
	}
	if len(ifs) == 0 {
		t.Fatal("netmon.GetInterfaceList returned no interfaces on Android")
	}
}
