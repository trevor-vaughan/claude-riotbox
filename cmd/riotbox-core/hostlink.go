package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"net"
	"net/url"
	"os"
	"os/signal"
	"regexp"
	"strconv"
	"syscall"
	"time"

	"github.com/trevor-vaughan/claude-riotbox/internal/display"
	"github.com/trevor-vaughan/claude-riotbox/internal/egress/hostlink"
)

// hostlinkRelay runs the hostlink sidecar's relay (hostlink.Relay) on a
// Unix socket at --socket, mode 0600, replacing a stale one, until killed.
// It logs to stderr, which the sidecar discards (--log-driver=none).
func hostlinkRelay(a parsedArgs, _, stderr io.Writer) int {
	target := a.opts["--target"]
	if net.ParseIP(target) == nil {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: hostlink-relay: --target %s is not an IP address\n", display.Quote(target))
		return badUsage(stderr)
	}
	socket := a.opts["--socket"]
	if err := os.Remove(socket); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return egressFailed(stderr, err)
	}
	ln, err := net.Listen("unix", socket)
	if err != nil {
		return egressFailed(stderr, err)
	}
	if err := os.Chmod(socket, 0o600); err != nil {
		return egressFailed(stderr, errors.Join(err, ln.Close()))
	}
	r := hostlink.Relay{
		PortsFile: a.opts["--ports"],
		Target:    target,
		Log:       log.New(stderr, "hostlink-relay: ", log.LstdFlags),
	}
	if err := r.Serve(ln); err != nil {
		return egressFailed(stderr, err)
	}
	return 0
}

// hostlinkListen runs the agent's host-loopback listeners
// (hostlink.Listener) until SIGTERM or SIGINT.
func hostlinkListen(a parsedArgs, _, stderr io.Writer) int {
	proxy, ok := proxyAddr("hostlink-listen", a.opts["--proxy"], stderr)
	if !ok {
		return badUsage(stderr)
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	hostlink.Listener{
		PortsFile: a.opts["--ports"],
		Proxy:     proxy,
		Poll:      2 * time.Second,
		Log:       log.New(stderr, "hostlink-listen: ", log.LstdFlags),
	}.Run(ctx)
	return 0
}

// proxyAddr returns the host:port of an http://host:port proxy URL. Otherwise
// it says so on stderr, naming verb, and reports false.
func proxyAddr(verb, raw string, stderr io.Writer) (string, bool) {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "http" || u.Hostname() == "" || u.Port() == "" {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: %s: --proxy %s is not http://host:port\n", verb, display.Quote(raw))
		return "", false
	}
	return u.Host, true
}

// tunnelHost is what connect-tunnel accepts as a host: a name or an IP
// literal, with nothing that could end or extend the CONNECT request line.
var tunnelHost = regexp.MustCompile(`^[0-9A-Za-z._:-]+$`)

// connectTunnel is an ssh ProxyCommand: it opens a CONNECT to host:port
// through the egress proxy and carries stdin and stdout over it. host and
// port come from ssh's %h and %p, so it checks both before they reach the
// request line.
func connectTunnel(a parsedArgs, stdout, stderr io.Writer) int {
	proxy, ok := proxyAddr("connect-tunnel", a.opts["--proxy"], stderr)
	if !ok {
		return badUsage(stderr)
	}
	host, port := a.args[0], a.args[1]
	if n, err := strconv.Atoi(port); !tunnelHost.MatchString(host) || err != nil || n < 1 || n > 65535 {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: connect-tunnel: %s %s is not a host and a port\n", display.Quote(host), display.Quote(port))
		return badUsage(stderr)
	}
	if err := hostlink.ConnectStdio(proxy, net.JoinHostPort(host, port), os.Stdin, stdout); err != nil {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: connect-tunnel: %v\n", err)
		return 1
	}
	return 0
}
