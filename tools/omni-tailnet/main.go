package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"
)

func main() {
	os.Exit(mainExitCode(os.Args[1:], os.Stdin, os.Stdout, os.Stderr))
}

func mainExitCode(args []string, stdin *os.File, stdout, stderr *os.File) int {
	cfg, err := parseConfig(args)
	if err != nil {
		em := newEmitter(stdout)
		em.emitError(err.Error())
		return 2
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()

	if err := run(ctx, cfg, stdin, stdout, stderr, runDeps{}); err != nil {
		return 1
	}
	return 0
}
