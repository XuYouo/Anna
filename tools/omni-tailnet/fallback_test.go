package main

import (
	"net"
	"testing"
)

func TestSyntheticInterfaces(t *testing.T) {
	ifs, err := syntheticInterfaces()
	if err != nil {
		t.Skipf("no outbound route in current sandbox: %v", err)
	}
	if len(ifs) != 1 || ifs[0].Interface == nil {
		t.Fatalf("expected one synthetic interface, got %+v", ifs)
	}
	nif := ifs[0].Interface
	if nif.Flags&net.FlagUp == 0 || nif.MTU != 1500 {
		t.Fatalf("unexpected interface flags/mtu: %+v", nif)
	}
	hasUsableAddr := false
	for _, a := range ifs[0].AltAddrs {
		ipn, ok := a.(*net.IPNet)
		if !ok {
			t.Fatalf("AltAddrs entry is not *net.IPNet: %T", a)
		}
		if !ipn.IP.IsLoopback() && ipn.IP.IsGlobalUnicast() {
			hasUsableAddr = true
		}
	}
	if !hasUsableAddr {
		t.Fatalf("no usable non-loopback addresses in %+v", ifs[0].AltAddrs)
	}
}
