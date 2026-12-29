package main

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestHelperProcess(t *testing.T) {
	if os.Getenv("OMNI_TAILNET_HELPER") != "1" {
		return
	}
	sep := -1
	for i, a := range os.Args {
		if a == "--" {
			sep = i
			break
		}
	}
	if sep < 0 || sep+1 > len(os.Args) {
		os.Exit(99)
	}
	args := os.Args[sep+1:]
	os.Exit(mainExitCode(args, os.Stdin, os.Stdout, os.Stderr))
}

func TestSubprocessInvalidArgsEmitsNDJSONError(t *testing.T) {
	abs := t.TempDir()
	cases := [][]string{
		{"--mode", "invalid", "--state-dir", abs, "--hostname", "h", "--target", "127.0.0.1:80"},
		{"--mode", "serve", "--state-dir", "relative", "--hostname", "h", "--target", "127.0.0.1:80"},
		{"--mode", "dial", "--state-dir", abs, "--hostname", "h", "--target", "8.8.8.8:17321"},
		{"--mode", "serve", "--state-dir", abs, "--hostname", "h", "--target", "10.0.0.1:80"},
	}
	for _, args := range cases {
		cmd := exec.Command(os.Args[0], append([]string{"-test.run=TestHelperProcess", "--"}, args...)...)
		cmd.Env = append(os.Environ(), "OMNI_TAILNET_HELPER=1")
		var stdout, stderr bytes.Buffer
		cmd.Stdout = &stdout
		cmd.Stderr = &stderr
		err := cmd.Run()
		if err == nil {
			t.Fatalf("expected non-zero exit for args %v", args)
		}
		lines := strings.Split(strings.TrimSpace(stdout.String()), "\n")
		if len(lines) != 1 {
			t.Fatalf("expected single NDJSON error line, got %q", stdout.String())
		}
		var ev map[string]any
		if jerr := json.Unmarshal([]byte(lines[0]), &ev); jerr != nil {
			t.Fatalf("stdout is not JSON: %v (%q)", jerr, lines[0])
		}
		if ev["state"] != "error" || ev["message"] == "" || len(ev) != 2 {
			t.Fatalf("unexpected error event: %v", ev)
		}
	}
}

func TestSubprocessStdinEOFAndSIGTERMWithPoisonEnv(t *testing.T) {
	if runtimeGOOSWindows() {
		t.Skip("signals test is unix-only")
	}
	const secretMarker = "POISONSECRET_should_never_leak"
	stateRoot := t.TempDir()

	for _, mode := range []string{"serve", "dial"} {
		for _, stopHow := range []string{"stdin-eof", "sigterm"} {
			t.Run(mode+"/"+stopHow, func(t *testing.T) {
				target := "100.64.0.2:17321"
				if mode == "serve" {
					target = "127.0.0.1:9"
				}
				stateDir := filepath.Join(stateRoot, mode+"-"+stopHow)
				args := []string{"-test.run=TestHelperProcess", "--",
					"--mode", mode, "--state-dir", stateDir, "--hostname", "lifecycle-" + mode, "--target", target}
				cmd := exec.Command(os.Args[0], args...)
				cmd.Env = append(os.Environ(),
					"OMNI_TAILNET_HELPER=1",
					"TS_AUTHKEY=tskey-auth-"+secretMarker,
					"TS_AUTH_KEY=tskey-auth-"+secretMarker,
					"TS_CLIENT_SECRET="+secretMarker,
					"TS_CLIENT_ID=bad-client",
					"TS_ID_TOKEN="+secretMarker,
					"TS_AUDIENCE=bad-audience",
					"TS_CONTROL_URL=http://127.0.0.1:1",
					"TSNET_FORCE_LOGIN=1",
					"TS_DISABLE_FEATURE=serve,dial",
				)
				var stdout, stderr bytes.Buffer
				cmd.Stdout = &stdout
				cmd.Stderr = &stderr
				stdinW, err := cmd.StdinPipe()
				if err != nil {
					t.Fatal(err)
				}
				if err := cmd.Start(); err != nil {
					t.Fatal(err)
				}

				time.Sleep(1500 * time.Millisecond)
				if err := cmd.Process.Signal(syscall.Signal(0)); err != nil {
					t.Fatalf("process exited prematurely before %s: %v", stopHow, err)
				}

				if stopHow == "stdin-eof" {
					_ = stdinW.Close()
				} else {
					if err := cmd.Process.Signal(syscall.SIGTERM); err != nil {
						t.Fatalf("SIGTERM failed: %v", err)
					}
				}

				waitDone := make(chan error, 1)
				go func() { waitDone <- cmd.Wait() }()
				select {
				case err := <-waitDone:
					if err != nil {
						t.Fatalf("expected exit code 0 on %s, got %v\nstdout=%s\nstderr=%s", stopHow, err, stdout.String(), stderr.String())
					}
				case <-time.After(20 * time.Second):
					_ = cmd.Process.Kill()
					<-waitDone
					t.Fatalf("process did not exit within 20s of %s\nstdout=%s\nstderr=%s", stopHow, stdout.String(), stderr.String())
				}
				_ = stdinW.Close()

				combined := stdout.String() + "\n" + stderr.String()
				if strings.Contains(combined, secretMarker) || strings.Contains(combined, "tskey-auth-") {
					t.Fatalf("credential material leaked to output: %s", combined)
				}
				trimmed := strings.TrimSpace(stdout.String())
				if trimmed != "" {
					for _, line := range strings.Split(trimmed, "\n") {
						var ev map[string]any
						if jerr := json.Unmarshal([]byte(line), &ev); jerr != nil {
							t.Fatalf("non-JSON stdout line %q: %v", line, jerr)
						}
						st, _ := ev["state"].(string)
						if st != "login" && st != "ready" {
							t.Fatalf("unexpected stdout event during clean shutdown: %s", line)
						}
					}
				}
			})
		}
	}
}

func runtimeGOOSWindows() bool { return os.PathSeparator == '\\' }
