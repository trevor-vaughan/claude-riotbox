package hostlink

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"strings"
	"time"
)

// connect opens a CONNECT to authority through the proxy at proxyAddr
// (host:port). On a 200 it returns the tunnel and a reader over it, which
// may hold bytes the proxy sent in the same write as its answer. Any other
// answer, or none, is an error and the connection is closed.
func connect(proxyAddr, authority string) (net.Conn, *bufio.Reader, error) {
	up, err := net.DialTimeout("tcp", proxyAddr, dialTimeout)
	if err != nil {
		return nil, nil, fmt.Errorf("reaching the proxy: %w", err)
	}
	fail := func(err error) (net.Conn, *bufio.Reader, error) {
		_ = up.Close() // the exchange failed; its close result is moot
		return nil, nil, err
	}
	if err := up.SetDeadline(time.Now().Add(headTimeout)); err != nil {
		return fail(err)
	}
	if _, err := fmt.Fprintf(up, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", authority, authority); err != nil {
		return fail(err)
	}
	br := bufio.NewReaderSize(up, maxHead)
	head, err := readHead(br)
	if err != nil {
		return fail(fmt.Errorf("reading the proxy's answer: %w", err))
	}
	if len(head) == 0 {
		return fail(fmt.Errorf("the proxy sent an empty answer"))
	}
	if f := strings.Fields(head[0]); len(f) < 2 || f[1] != "200" {
		return fail(fmt.Errorf("the proxy refused: %q", head[0]))
	}
	if err := up.SetDeadline(time.Time{}); err != nil {
		return fail(err)
	}
	return up, br, nil
}

// ConnectStdio opens a CONNECT to authority (host:port) through the proxy
// at proxyAddr and copies in to the tunnel and the tunnel to out, which
// makes it an ssh ProxyCommand. It returns when the far side ends, or at
// once on an error; an in that has ended half-closes the tunnel so the far
// side sees it.
func ConnectStdio(proxyAddr, authority string, in io.Reader, out io.Writer) error {
	up, br, err := connect(proxyAddr, authority)
	if err != nil {
		return err
	}
	defer func() { _ = up.Close() }() // the session is over; its close result is moot
	go func() {
		_, _ = io.Copy(up, in) // a copy error ends the direction as EOF does
		closeWrite(up)
	}()
	_, err = io.Copy(out, br)
	return err
}
