//go:build !no_mcp

package api

import (
	"bufio"
	"context"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"muziko/config"
	"muziko/library"
	"muziko/service"
	"muziko/source"
)

func TestMCPRoutes(t *testing.T) {
	hasMCP := false
	for _, name := range RoutePluginNames() {
		if name == "mcp" {
			hasMCP = true
			break
		}
	}
	if !hasMCP {
		t.Fatalf("mcp 路由插件未注册")
	}

	tmpDir := t.TempDir()
	audioData := []byte("ID3" + strings.Repeat("muziko-audio-frame-", 16))
	if err := os.WriteFile(filepath.Join(tmpDir, "周杰伦 - 晴天.mp3"), audioData, 0o600); err != nil {
		t.Fatalf("写入测试音频失败: %v", err)
	}
	t.Setenv("MCP_ENDPOINT", "")
	cfg := config.Config{
		Profile:    "standard",
		CacheMB:    8,
		DataFile:   filepath.Join(tmpDir, "muziko.json"),
		Token:      "adminTok,guestTok",
		MaxClients: 16,
		EnableMCP:  true,
	}
	lib := library.New(tmpDir, 100)
	if _, err := lib.Scan(); err != nil {
		t.Fatalf("扫描本地曲库失败: %v", err)
	}
	svc := service.New(cfg, lib, source.NewOnlineRegistry(), source.NewRadioService(), source.NewPodcastService())
	disabledCfg := cfg
	disabledCfg.EnableMCP = false
	disabledSrv := NewHandler(disabledCfg, svc)
	disabledRec := httptest.NewRecorder()
	disabledSrv.ServeHTTP(disabledRec, httptest.NewRequest(http.MethodPost, "/adminTok/mcp", strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"ping"}`)))
	if disabledRec.Code == http.StatusOK {
		t.Fatalf("默认未启用 -mcp 时 POST /mcp 不应返回 200，实际 %d %s", disabledRec.Code, disabledRec.Body.String())
	}
	srv := NewHandler(cfg, svc)

	call := func(path, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, req)
		return rec
	}

	// 1. 未鉴权拒绝；路径令牌 /<token>/mcp 正常放行
	if rec := call("/mcp", `{"jsonrpc":"2.0","id":1,"method":"ping"}`); rec.Code != http.StatusUnauthorized {
		t.Fatalf("未鉴权 POST /mcp 应返回 401，实际 %d", rec.Code)
	}
	if rec := call("/adminTok/mcp", `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}`); rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"name":"muziko"`) {
		t.Fatalf("initialize 失败: %d %s", rec.Code, rec.Body.String())
	}
	if rec := call("/adminTok/mcp", `{"jsonrpc":"2.0","method":"notifications/initialized"}`); rec.Code != http.StatusAccepted {
		t.Fatalf("notifications/initialized 应返回 202，实际 %d", rec.Code)
	}

	// 2. GET /mcp -> 405，DELETE /mcp -> 204
	getRec := httptest.NewRecorder()
	srv.ServeHTTP(getRec, httptest.NewRequest(http.MethodGet, "/adminTok/mcp", nil))
	if getRec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("GET /mcp 应返回 405，实际 %d", getRec.Code)
	}
	delRec := httptest.NewRecorder()
	srv.ServeHTTP(delRec, httptest.NewRequest(http.MethodDelete, "/adminTok/mcp", nil))
	if delRec.Code != http.StatusNoContent {
		t.Fatalf("DELETE /mcp 应返回 204，实际 %d", delRec.Code)
	}

	// 3. tools/list：主用户含 muziko_download，只读成员自动隐藏并拒绝调用
	adminTools := call("/adminTok/mcp", `{"jsonrpc":"2.0","id":2,"method":"tools/list"}`)
	if adminTools.Code != http.StatusOK || !strings.Contains(adminTools.Body.String(), `"muziko_play"`) || !strings.Contains(adminTools.Body.String(), `"muziko_download"`) {
		t.Fatalf("主用户 tools/list 异常: %d %s", adminTools.Code, adminTools.Body.String())
	}
	guestTools := call("/guestTok/mcp", `{"jsonrpc":"2.0","id":3,"method":"tools/list"}`)
	if guestTools.Code != http.StatusOK || strings.Contains(guestTools.Body.String(), `"muziko_download"`) {
		t.Fatalf("只读用户不应看到 muziko_download: %d %s", guestTools.Code, guestTools.Body.String())
	}
	guestDL := call("/guestTok/mcp", `{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"muziko_download","arguments":{"source":"a","rid":"1","title":"t"}}}`)
	if guestDL.Code != http.StatusOK || !strings.Contains(guestDL.Body.String(), `"isError":true`) {
		t.Fatalf("只读用户调用 muziko_download 应返回 isError=true: %d %s", guestDL.Code, guestDL.Body.String())
	}

	// 4. muziko_play 返回小智兼容 resource_link，随后通过 resources/read 分块读取本地音频直至 [DONE]
	playRec := call("/adminTok/mcp", `{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"muziko_play","arguments":{"query":"晴天"}}}`)
	if playRec.Code != http.StatusOK || !strings.Contains(playRec.Body.String(), `"type":"resource_link"`) || !strings.Contains(playRec.Body.String(), `"uri":"resource://read_from_http"`) {
		t.Fatalf("play_music 应返回 resource_link: %d %s", playRec.Code, playRec.Body.String())
	}
	var playResp struct {
		Result struct {
			Content []struct {
				Type        string `json:"type"`
				Description string `json:"description"`
			} `json:"content"`
		} `json:"result"`
	}
	if err := json.Unmarshal(playRec.Body.Bytes(), &playResp); err != nil {
		t.Fatalf("解析 play_music 响应失败: %v", err)
	}
	var resURL string
	for _, c := range playResp.Result.Content {
		if c.Type == "resource_link" {
			resURL = c.Description
		}
	}
	if resURL == "" {
		t.Fatalf("play_music 未返回音频资源地址: %s", playRec.Body.String())
	}
	readReq, _ := json.Marshal(map[string]any{
		"jsonrpc": "2.0",
		"id":      6,
		"method":  "resources/read",
		"params": map[string]any{
			"uri":       "resource://read_from_http",
			"arguments": map[string]any{"url": resURL, "start": 0, "end": 64},
		},
	})
	readRec := call("/adminTok/mcp", string(readReq))
	if readRec.Code != http.StatusOK || !strings.Contains(readRec.Body.String(), base64.StdEncoding.EncodeToString(audioData[:64])) {
		t.Fatalf("resources/read 首块读取失败: %d %s", readRec.Code, readRec.Body.String())
	}
	readEndReq, _ := json.Marshal(map[string]any{
		"jsonrpc": "2.0",
		"id":      7,
		"method":  "resources/read",
		"params": map[string]any{
			"uri":       "resource://read_from_http",
			"arguments": map[string]any{"url": resURL, "start": 64, "end": 1024},
		},
	})
	readEndRec := call("/adminTok/mcp", string(readEndReq))
	if readEndRec.Code != http.StatusOK || !strings.Contains(readEndRec.Body.String(), base64.StdEncoding.EncodeToString([]byte("[DONE]"))) {
		t.Fatalf("resources/read 末块应包含 base64([DONE]): %d %s", readEndRec.Code, readEndRec.Body.String())
	}
}

func TestMCPWebSocketBridge(t *testing.T) {
	clientConn, serverConn := net.Pipe()
	defer clientConn.Close()
	defer serverConn.Close()

	srvErr := make(chan error, 1)
	go func() {
		conn := serverConn
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
		br := bufio.NewReader(conn)
		req, err := http.ReadRequest(br)
		if err != nil {
			srvErr <- err
			return
		}
		sum := sha1.Sum([]byte(req.Header.Get("Sec-WebSocket-Key") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
		accept := base64.StdEncoding.EncodeToString(sum[:])
		_, _ = io.WriteString(conn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: "+accept+"\r\n\r\n")

		sendServerText := func(msg string) error {
			p := []byte(msg)
			var hdr []byte
			hdr = append(hdr, 0x81)
			if len(p) < 126 {
				hdr = append(hdr, byte(len(p)))
			} else {
				hdr = append(hdr, 126, byte(len(p)>>8), byte(len(p)))
			}
			if _, err := conn.Write(hdr); err != nil {
				return err
			}
			_, err := conn.Write(p)
			return err
		}
		readClientText := func() (string, error) {
			var h [2]byte
			if _, err := io.ReadFull(br, h[:]); err != nil {
				return "", err
			}
			n := int(h[1] & 0x7F)
			if n == 126 {
				var ext [2]byte
				if _, err := io.ReadFull(br, ext[:]); err != nil {
					return "", err
				}
				n = int(binary.BigEndian.Uint16(ext[:]))
			}
			var mask [4]byte
			if _, err := io.ReadFull(br, mask[:]); err != nil {
				return "", err
			}
			buf := make([]byte, n)
			if _, err := io.ReadFull(br, buf); err != nil {
				return "", err
			}
			for i := range buf {
				buf[i] ^= mask[i&3]
			}
			return string(buf), nil
		}

		if err := sendServerText(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}`); err != nil {
			srvErr <- err
			return
		}
		reply1, err := readClientText()
		if err != nil || !strings.Contains(reply1, `"name":"muziko"`) {
			srvErr <- errors.New("initialize 响应异常: " + reply1)
			return
		}
		if err := sendServerText(`{"jsonrpc":"2.0","id":2,"method":"tools/list"}`); err != nil {
			srvErr <- err
			return
		}
		reply2, err := readClientText()
		if err != nil || !strings.Contains(reply2, `"muziko_play"`) {
			srvErr <- errors.New("tools/list 响应异常: " + reply2)
			return
		}
		_, _ = conn.Write([]byte{0x88, 0x00}) // Close
		srvErr <- nil
	}()

	h := newTestHandler(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	u, _ := url.Parse("wss://api.xiaozhi.me/mcp/?token=test")
	ws, err := handshakeMCPWS(clientConn, u)
	if err != nil {
		t.Fatalf("handshakeMCPWS 失败: %v", err)
	}
	h.serveMCPWS(ctx, ws)
	_ = ws.close()
	if err := <-srvErr; err != nil {
		t.Fatalf("WebSocket 桥接校验失败: %v", err)
	}
}
