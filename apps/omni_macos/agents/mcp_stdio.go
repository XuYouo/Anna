// The workbench owns the MCP server. This transport lets stdio-only ACP
// agents reach the same per-connection server as HTTP-capable clients.
package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"sync"
	"time"
)

type transport struct {
	endpoint string
	grant    string
	client   *http.Client
	session  string
	version  string
	output   io.Writer
	writeMu  sync.Mutex
}

func main() {
	port, err := strconv.ParseUint(os.Getenv("OMNI_MCP_PORT"), 10, 16)
	grant := os.Getenv("OMNI_MCP_GRANT")
	if err != nil || port == 0 || grant == "" {
		os.Exit(2)
	}
	t := transport{
		endpoint: fmt.Sprintf("http://127.0.0.1:%d/mcp", port),
		grant:    grant, output: os.Stdout,
		client: &http.Client{
			Transport:     &http.Transport{Proxy: nil, MaxIdleConnsPerHost: 8},
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}
	if t.run(os.Stdin) != nil {
		os.Exit(1)
	}
}

type envelope struct {
	Method string          `json:"method"`
	ID     json.RawMessage `json:"id"`
}

func (t *transport) run(input io.Reader) error {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	lines := bufio.NewScanner(input)
	lines.Buffer(make([]byte, 4096), 1<<20)
	inflight := make(chan struct{}, 32)
	var pending sync.WaitGroup
	for lines.Scan() {
		line := bytes.Clone(lines.Bytes())
		var req envelope
		if json.Unmarshal(line, &req) != nil || req.Method == "" {
			continue
		}
		if req.Method == "initialize" {
			if t.session != "" {
				t.reject(req.ID)
				continue
			}
			t.dispatch(ctx, req, line)
			continue
		}
		if t.session == "" {
			t.reject(req.ID)
			continue
		}
		if req.Method == "notifications/initialized" {
			t.dispatch(ctx, req, line)
			continue
		}
		// Waiting on one child must not prevent another call from stopping it.
		select {
		case inflight <- struct{}{}:
			pending.Add(1)
			go func() {
				defer pending.Done()
				defer func() { <-inflight }()
				t.dispatch(ctx, req, line)
			}()
		default:
			t.reject(req.ID)
		}
	}
	cancel()
	pending.Wait()
	if t.session != "" {
		cleanup, done := context.WithTimeout(context.Background(), time.Second)
		defer done()
		if res, err := t.request(cleanup, http.MethodDelete, nil); err == nil {
			res.Body.Close()
		}
	}
	t.client.CloseIdleConnections()
	return lines.Err()
}

func (t *transport) request(ctx context.Context, method string, line []byte) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, method, t.endpoint, bytes.NewReader(line))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+t.grant)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	if t.session != "" {
		req.Header.Set("Mcp-Session-Id", t.session)
		if t.version != "" {
			req.Header.Set("Mcp-Protocol-Version", t.version)
		}
	}
	return t.client.Do(req)
}

func (t *transport) dispatch(ctx context.Context, req envelope, line []byte) {
	data, err := t.forward(ctx, req, line)
	if err != nil {
		t.reject(req.ID)
		return
	}
	if len(req.ID) != 0 && len(data) > 0 {
		t.write(data)
	}
}
func (t *transport) forward(ctx context.Context, req envelope, line []byte) ([]byte, error) {
	res, err := t.request(ctx, http.MethodPost, line)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return nil, errors.New("MCP call rejected")
	}
	if len(req.ID) == 0 {
		_, err = io.Copy(io.Discard, res.Body)
		return nil, err
	}
	body, err := io.ReadAll(io.LimitReader(res.Body, 8<<20))
	if err != nil {
		return nil, err
	}
	var out bytes.Buffer
	if err = json.Compact(&out, body); err != nil {
		return nil, err
	}
	if req.Method == "initialize" {
		var response struct {
			Result struct{ ProtocolVersion string }
		}
		if err = json.Unmarshal(body, &response); err != nil {
			return nil, err
		}
		t.version = response.Result.ProtocolVersion
		t.session = res.Header.Get("Mcp-Session-Id")
	}
	return out.Bytes(), nil
}

func (t *transport) reject(id json.RawMessage) {
	if len(id) == 0 {
		return
	}
	data, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": id, "error": map[string]any{
		"code": -32603, "message": "Workbench MCP transport unavailable",
	}})
	t.write(data)
}
func (t *transport) write(data []byte) {
	t.writeMu.Lock()
	defer t.writeMu.Unlock()
	_, _ = t.output.Write(append(data, '\n'))
}
