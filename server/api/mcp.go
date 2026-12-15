//go:build !no_mcp

package api

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"crypto/sha1"
	"crypto/tls"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/netx"
	"muziko/service"
	"muziko/source"
)

const (
	mcpProtocolVersion   = "2025-03-26"
	mcpDefaultChunkBytes = 102400
	mcpMaxChunkBytes     = 512 * 1024
	mcpMaxBodyBytes      = 2 << 20
	mcpMaxNoRangeSkip    = 4 << 20
	mcpMaxBatchSize      = 50
	mcpWSConcurrency     = 8
)

func init() {
	registerRoutePlugin("mcp", func(s *Handler) {
		s.mux.HandleFunc("POST /mcp", s.handleMCPHTTP)
		s.mux.HandleFunc("GET /mcp", func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Allow", "POST, DELETE, OPTIONS")
			writeJSONError(w, http.StatusMethodNotAllowed, "MCP 端点仅支持 POST JSON-RPC 请求")
		})
		s.mux.HandleFunc("DELETE /mcp", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) })
		s.mux.HandleFunc("OPTIONS /mcp", func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Allow", "POST, DELETE, OPTIONS")
			w.WriteHeader(http.StatusNoContent)
		})
		if s.cfg.Bind != "" {
			if ep := strings.TrimSpace(os.Getenv("MCP_ENDPOINT")); ep != "" {
				go s.runMCPBridge(s.ctx, ep)
			}
		}
	}, func(s *Handler) service.PluginSection {
		return service.PluginSection{
			Title:   "MCP 服务",
			TitleEn: "MCP Server",
			Endpoints: []service.PluginEndpoint{
				{Name: "流式协议端点", NameEn: "Streamable HTTP", Path: "/mcp", Method: "POST"},
			},
		}
	})
}

type mcpRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params,omitempty"`
}

type mcpResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Result  any             `json:"result,omitempty"`
	Error   *mcpError       `json:"error,omitempty"`
}

type mcpError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

type mcpTool struct {
	Name        string         `json:"name"`
	Description string         `json:"description"`
	InputSchema map[string]any `json:"inputSchema"`
}

type mcpContent struct {
	Type        string `json:"type"`
	Text        string `json:"text,omitempty"`
	URI         string `json:"uri,omitempty"`
	Name        string `json:"name,omitempty"`
	Description string `json:"description,omitempty"`
	MimeType    string `json:"mimeType,omitempty"`
}

type mcpToolResult struct {
	Content []mcpContent `json:"content"`
	IsError bool         `json:"isError,omitempty"`
}

type mcpResourceContent struct {
	URI      string `json:"uri"`
	MimeType string `json:"mimeType,omitempty"`
	Text     string `json:"text,omitempty"`
	Blob     string `json:"blob,omitempty"`
}

func mcpLog(format string, args ...any) {
	fmt.Fprintf(os.Stdout, time.Now().Format("01-02 15:04:05")+" "+format+"\n", args...)
}

func mcpArgSummary(raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	var m map[string]any
	if err := json.Unmarshal(raw, &m); err != nil || len(m) == 0 {
		return ""
	}
	var parts []string
	for _, k := range []string{"query", "title", "source", "rid", "board_id", "dir", "file", "id", "url"} {
		v, ok := m[k]
		if !ok || v == nil {
			continue
		}
		s := strings.TrimSpace(fmt.Sprint(v))
		if s == "" {
			continue
		}
		if k == "url" {
			s = redactMCPEndpoint(s)
		}
		if r := []rune(s); len(r) > 36 {
			s = string(r[:36]) + "…"
		}
		parts = append(parts, k+"="+s)
	}
	return strings.Join(parts, " ")
}

func mcpResultBrief(res mcpToolResult) string {
	if res.IsError {
		if len(res.Content) > 0 {
			line, _, _ := strings.Cut(strings.TrimSpace(res.Content[0].Text), "\n")
			if r := []rune(line); len(r) > 48 {
				return string(r[:48]) + "…"
			}
			return line
		}
		return ""
	}
	for _, c := range res.Content {
		if c.Type == "resource_link" && c.Name != "" {
			return "▶ " + c.Name
		}
	}
	return ""
}

func (s *Handler) handleMCPHTTP(w http.ResponseWriter, r *http.Request) {
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, mcpMaxBodyBytes))
	if err != nil {
		code := http.StatusBadRequest
		if errors.As(err, new(*http.MaxBytesError)) {
			code = http.StatusRequestEntityTooLarge
		}
		writeJSONError(w, code, "读取请求体失败")
		return
	}
	out, status := s.handleMCPPayload(r.Context(), raw, requestBaseURL(r), !isAdmin(r))
	w.Header().Set("Cache-Control", "no-store")
	if status == http.StatusAccepted || len(out) == 0 {
		w.WriteHeader(http.StatusAccepted)
		return
	}
	writeRawJSON(w, status, out)
}

func (s *Handler) handleMCPPayload(ctx context.Context, raw []byte, baseURL string, readOnly bool) ([]byte, int) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return mcpMarshalErr(-32700, "请求体为空"), http.StatusBadRequest
	}
	if trimmed[0] == '[' {
		var batch []mcpRequest
		if err := json.Unmarshal(trimmed, &batch); err != nil || len(batch) == 0 {
			return mcpMarshalErr(-32700, "JSON-RPC 批量请求解析失败"), http.StatusBadRequest
		}
		if len(batch) > mcpMaxBatchSize {
			return mcpMarshalErr(-32600, "JSON-RPC 批量请求数量超限"), http.StatusBadRequest
		}
		var replies []mcpResponse
		for _, req := range batch {
			if rep := s.dispatchMCP(ctx, req, baseURL, readOnly); rep != nil {
				replies = append(replies, *rep)
			}
		}
		if len(replies) == 0 {
			return nil, http.StatusAccepted
		}
		b, _ := json.Marshal(replies)
		return b, http.StatusOK
	}
	var req mcpRequest
	if err := json.Unmarshal(trimmed, &req); err != nil {
		return mcpMarshalErr(-32700, "JSON-RPC 解析失败: "+err.Error()), http.StatusBadRequest
	}
	rep := s.dispatchMCP(ctx, req, baseURL, readOnly)
	if rep == nil {
		return nil, http.StatusAccepted
	}
	b, _ := json.Marshal(rep)
	return b, http.StatusOK
}

func mcpMarshalErr(code int, msg string) []byte {
	b, _ := json.Marshal(mcpErrorResp(nil, code, msg))
	return b
}

func mcpErrorResp(id json.RawMessage, code int, msg string) *mcpResponse {
	if len(id) == 0 {
		id = json.RawMessage("null")
	}
	return &mcpResponse{JSONRPC: "2.0", ID: id, Error: &mcpError{Code: code, Message: msg}}
}

func mcpOKResp(id json.RawMessage, result any) *mcpResponse {
	return &mcpResponse{JSONRPC: "2.0", ID: id, Result: result}
}

const mcpDoneBlob = "W0RPTkVd" // base64("[DONE]")

func mcpDoneResp(id json.RawMessage, uri string) *mcpResponse {
	return mcpOKResp(id, map[string]any{
		"contents": []mcpResourceContent{{URI: uri, MimeType: "text/plain", Blob: mcpDoneBlob}},
	})
}

func (s *Handler) dispatchMCP(ctx context.Context, req mcpRequest, baseURL string, readOnly bool) *mcpResponse {
	if len(req.ID) == 0 || strings.HasPrefix(req.Method, "notifications/") {
		return nil
	}
	if req.JSONRPC != "" && req.JSONRPC != "2.0" {
		return mcpErrorResp(req.ID, -32600, "仅支持 JSON-RPC 2.0")
	}
	switch req.Method {
	case "initialize":
		var p struct {
			ProtocolVersion string `json:"protocolVersion"`
		}
		_ = json.Unmarshal(req.Params, &p)
		ver := mcpProtocolVersion
		if p.ProtocolVersion == "2024-11-05" || p.ProtocolVersion == "2025-03-26" || p.ProtocolVersion == "2025-06-18" {
			ver = p.ProtocolVersion
		}
		mcpLog("[MCP] initialize (%s)", ver)
		return mcpOKResp(req.ID, map[string]any{
			"protocolVersion": ver,
			"capabilities": map[string]any{
				"tools":     map[string]any{"listChanged": false},
				"resources": map[string]any{"subscribe": false, "listChanged": false},
			},
			"serverInfo": map[string]any{"name": "muziko", "version": config.Version},
		})
	case "ping":
		return mcpOKResp(req.ID, map[string]any{})
	case "tools/list":
		tools := mcpTools(readOnly)
		mcpLog("[MCP] tools/list (%d)", len(tools))
		return mcpOKResp(req.ID, map[string]any{"tools": tools})
	case "tools/call":
		var p struct {
			Name      string          `json:"name"`
			Arguments json.RawMessage `json:"arguments"`
		}
		if err := json.Unmarshal(req.Params, &p); err != nil || p.Name == "" {
			return mcpErrorResp(req.ID, -32602, "缺少工具名 name")
		}
		start := time.Now()
		res := s.callMCPTool(ctx, p.Name, p.Arguments, baseURL, readOnly)
		status := "ok"
		if res.IsError {
			status = "err"
		}
		args, brief := mcpArgSummary(p.Arguments), mcpResultBrief(res)
		if args != "" {
			args = " " + args
		}
		if brief != "" {
			brief = " " + brief
		}
		mcpLog("[MCP] %s%s -> %s%s (%dms)", p.Name, args, status, brief, time.Since(start).Milliseconds())
		return mcpOKResp(req.ID, res)
	case "resources/list":
		return mcpOKResp(req.ID, map[string]any{"resources": []any{}})
	case "resources/templates/list":
		return mcpOKResp(req.ID, map[string]any{
			"resourceTemplates": []map[string]any{{
				"uriTemplate": "resource://read_from_http",
				"name":        "Muziko Audio Stream",
				"description": "按字节范围分页读取本地或在线音频流（兼容小智 AI 边读边播协议）",
				"mimeType":    "audio/mpeg",
			}},
		})
	case "resources/read":
		return s.handleMCPResourceRead(ctx, req.ID, req.Params)
	default:
		return mcpErrorResp(req.ID, -32601, "不支持的方法: "+req.Method)
	}
}

func mcpSchema(props map[string]any, required ...string) map[string]any {
	if props == nil {
		props = map[string]any{}
	}
	s := map[string]any{"type": "object", "properties": props}
	if len(required) > 0 {
		s["required"] = required
	}
	return s
}

func mcpProp(typ, desc string) map[string]any {
	return map[string]any{"type": typ, "description": desc}
}

// mcpAllTools 预构建全部静态工具描述（download_track 置末位以便只读视图 O(1) 切片复用）。
var mcpAllTools = [...]mcpTool{
	{
		Name:        "muziko_play",
		Description: "Muziko 一句话点歌：按歌名、歌手或关键词搜索本地曲库与在线音源，自动解析可用播放链接并返回小智兼容的音频资源流。",
		InputSchema: mcpSchema(map[string]any{
			"query":   mcpProp("string", "歌名、歌手或关键词，例如：晴天 周杰伦"),
			"source":  mcpProp("string", "可选：library（本地曲库）或具体在线源代号，留空自动优先本地再搜在线"),
			"quality": mcpProp("string", "可选音质：standard / high / lossless"),
		}, "query"),
	},
	{
		Name:        "muziko_search",
		Description: "Muziko 搜索音乐曲目列表（支持本地曲库与多在线音源聚合），返回歌名、歌手、专辑、来源与曲目 ID。",
		InputSchema: mcpSchema(map[string]any{
			"query":  mcpProp("string", "搜索关键词"),
			"source": mcpProp("string", "可选：library / all 或具体在线源代号"),
			"limit":  mcpProp("integer", "返回条数（1-30，默认 10）"),
		}, "query"),
	},
	{
		Name:        "muziko_play_url",
		Description: "Muziko 根据来源与曲目 ID（或本地相对路径）解析真实播放地址，同时返回小智兼容的音频资源链接。",
		InputSchema: mcpSchema(map[string]any{
			"source":  mcpProp("string", "音源代号（本地曲库填 library）"),
			"rid":     mcpProp("string", "曲目 ID（本地曲库填相对文件路径）"),
			"title":   mcpProp("string", "可选：歌名，用于跨源兜底与展示"),
			"artist":  mcpProp("string", "可选：歌手名"),
			"quality": mcpProp("string", "可选音质：standard / high / lossless"),
		}, "source", "rid"),
	},
	{
		Name:        "muziko_lyrics",
		Description: "Muziko 查询本地或在线歌曲的歌词内容。",
		InputSchema: mcpSchema(map[string]any{
			"query":  mcpProp("string", "歌名或 歌名 歌手"),
			"source": mcpProp("string", "可选：在线音源代号"),
			"rid":    mcpProp("string", "可选：曲目 ID"),
			"file":   mcpProp("string", "可选：本地曲库相对路径"),
		}),
	},
	{
		Name:        "muziko_library",
		Description: "Muziko 浏览或按关键词/目录检索本地曲库。",
		InputSchema: mcpSchema(map[string]any{
			"query":  mcpProp("string", "可选：按歌名/歌手/专辑过滤"),
			"dir":    mcpProp("string", "可选：子目录名"),
			"limit":  mcpProp("integer", "返回条数（1-50，默认 20）"),
			"offset": mcpProp("integer", "分页偏移量"),
		}),
	},
	{
		Name:        "muziko_boards",
		Description: "Muziko 获取在线音乐榜单列表，或传入 board_id 获取该榜单下的热门曲目。",
		InputSchema: mcpSchema(map[string]any{
			"board_id": mcpProp("string", "可选：榜单 ID，留空返回全部可用榜单"),
			"source":   mcpProp("string", "可选：按音源筛选榜单"),
			"limit":    mcpProp("integer", "返回曲目条数（默认 20）"),
		}),
	},
	{
		Name:        "muziko_radios",
		Description: "Muziko 列出或搜索网络电台；匹配到单一电台时附带可直接播放的音频流资源。",
		InputSchema: mcpSchema(map[string]any{
			"query": mcpProp("string", "可选：按电台名、地区或标签过滤"),
			"limit": mcpProp("integer", "返回条数（默认 20）"),
		}),
	},
	{
		Name:        "muziko_podcasts",
		Description: "Muziko 列出已配置的播客频道，或传入 id/url 获取该播客的最新单集列表。",
		InputSchema: mcpSchema(map[string]any{
			"id":    mcpProp("string", "可选：播客频道 ID"),
			"url":   mcpProp("string", "可选：播客 RSS 链接"),
			"limit": mcpProp("integer", "返回条数（默认 15）"),
		}),
	},
	{
		Name:        "muziko_status",
		Description: "查看 Muziko 服务健康状态、版本、已启用音源及本地曲库/电台/播客数量。",
		InputSchema: mcpSchema(nil),
	},
	{
		Name:        "muziko_download",
		Description: "将指定在线歌曲下载到本地曲库目录（仅主用户权限可用）。",
		InputSchema: mcpSchema(map[string]any{
			"source":  mcpProp("string", "在线音源代号"),
			"rid":     mcpProp("string", "曲目 ID"),
			"title":   mcpProp("string", "歌名"),
			"artist":  mcpProp("string", "歌手"),
			"album":   mcpProp("string", "可选：专辑名"),
			"quality": mcpProp("string", "可选音质"),
		}, "source", "rid", "title"),
	},
}

func mcpTools(readOnly bool) []mcpTool {
	if readOnly {
		return mcpAllTools[:len(mcpAllTools)-1]
	}
	return mcpAllTools[:]
}

func mcpTextResult(text string, isErr bool) mcpToolResult {
	return mcpToolResult{Content: []mcpContent{{Type: "text", Text: text}}, IsError: isErr}
}

func mcpJSONText(v any) string {
	b, err := json.Marshal(v)
	if err != nil {
		return "{}"
	}
	return string(b)
}

func mcpClampLimit(v, def, maxVal int) int {
	if v <= 0 {
		return def
	}
	return min(v, maxVal)
}

func mcpAudioMime(nameOrURL string) string {
	mt := netx.NormalizeMediaContentType("", nameOrURL)
	if mt == "" || mt == "application/octet-stream" {
		return "audio/mpeg"
	}
	return mt
}

func mcpTrackLabel(title, artist string) string {
	if artist != "" {
		return title + " - " + artist
	}
	return title
}

func mcpAudioLink(name, resURL, mimeType string) mcpContent {
	return mcpContent{Type: "resource_link", URI: "resource://read_from_http", Name: name, Description: resURL, MimeType: mimeType}
}

func (s *Handler) callMCPTool(ctx context.Context, name string, rawArgs json.RawMessage, baseURL string, readOnly bool) mcpToolResult {
	switch name {
	case "muziko_play":
		return s.mcpToolPlayMusic(ctx, rawArgs, baseURL)
	case "muziko_search":
		return s.mcpToolSearchMusic(ctx, rawArgs)
	case "muziko_play_url":
		return s.mcpToolGetPlayURL(ctx, rawArgs, baseURL)
	case "muziko_lyrics":
		return s.mcpToolGetLyrics(ctx, rawArgs)
	case "muziko_library":
		return s.mcpToolListLibrary(rawArgs)
	case "muziko_boards":
		return s.mcpToolListBoards(ctx, rawArgs)
	case "muziko_radios":
		return s.mcpToolListRadios(rawArgs, baseURL)
	case "muziko_podcasts":
		return s.mcpToolListPodcasts(ctx, rawArgs)
	case "muziko_status":
		return s.mcpToolGetStatus(readOnly)
	case "muziko_download":
		if readOnly {
			return mcpTextResult(service.ErrForbidden.Error(), true)
		}
		return s.mcpToolDownloadTrack(ctx, rawArgs)
	default:
		return mcpTextResult("未知工具: "+name, true)
	}
}

func (s *Handler) hasLibrary() bool {
	return s.svc.Library != nil && !s.svc.LibraryDisabled()
}

func (s *Handler) mcpLocalAudioRef(relFile, baseURL string) (playURL, resourceURL, mimeType string) {
	esc := escapePathSegments(relFile)
	resourceURL = "muziko://lib/" + esc
	playURL = resourceURL
	if baseURL != "" {
		playURL = baseURL + "/lib/" + esc
	}
	return playURL, resourceURL, mcpAudioMime(relFile)
}

func (s *Handler) mcpToolPlayMusic(ctx context.Context, rawArgs json.RawMessage, baseURL string) mcpToolResult {
	var a struct {
		Query, Source, Quality string
	}
	if err := json.Unmarshal(rawArgs, &a); err != nil || strings.TrimSpace(a.Query) == "" {
		return mcpTextResult("请提供要播放的歌名、歌手或关键词 query", true)
	}
	q, src := strings.TrimSpace(a.Query), strings.TrimSpace(a.Source)
	if strings.EqualFold(src, "library") && !s.hasLibrary() {
		return mcpTextResult("本地曲库未启用", true)
	}

	if s.hasLibrary() && (src == "" || strings.EqualFold(src, "library")) {
		tracks, _, _, _, _, _ := s.svc.Local(0, 5, strings.ToLower(q), "", false)
		if len(tracks) > 0 {
			t := tracks[0]
			playURL, resURL, mt := s.mcpLocalAudioRef(t.File, baseURL)
			label := mcpTrackLabel(t.Title, t.Artist)
			return mcpToolResult{Content: []mcpContent{
				{Type: "text", Text: fmt.Sprintf("已从本地曲库找到：%s\n来源：library\n地址：%s", label, playURL)},
				mcpAudioLink(label, resURL, mt),
			}}
		}
		if strings.EqualFold(src, "library") {
			return mcpTextResult("本地曲库未找到匹配歌曲: "+q, true)
		}
	}

	if s.svc.Providers == nil {
		return mcpTextResult("未找到匹配歌曲，且在线音源未启用", true)
	}
	if strings.EqualFold(src, "all") {
		src = ""
	}
	tracks, _, _ := s.svc.Search(ctx, src, q, 10)
	if len(tracks) == 0 {
		return mcpTextResult("未搜索到相关歌曲: "+q, true)
	}
	var lastErr error
	for tried, i := 0, 0; i < len(tracks) && tried < 3; i++ {
		t := tracks[i]
		if t.Source == "" || t.RID == "" || (t.VIPTag != "" && !s.svc.ResolveVIPPlayable(t)) {
			continue
		}
		tried++
		directURL, err := s.svc.URL(ctx, t.Source, t.RID, a.Quality, t.Title, t.Artist)
		if err != nil || directURL == "" {
			lastErr = err
			continue
		}
		label := mcpTrackLabel(t.Title, t.Artist)
		return mcpToolResult{Content: []mcpContent{
			{Type: "text", Text: fmt.Sprintf("正在播放：%s\n来源：%s\n专辑：%s\n地址：%s", label, t.Source, t.Album, directURL)},
			mcpAudioLink(label, directURL, mcpAudioMime(directURL)),
		}}
	}
	if lastErr != nil {
		return mcpTextResult("解析播放地址失败: "+lastErr.Error(), true)
	}
	return mcpTextResult("搜索到的候选曲目均无法播放（可能需要会员或已下架）", true)
}

func (s *Handler) mcpToolSearchMusic(ctx context.Context, rawArgs json.RawMessage) mcpToolResult {
	var a struct {
		Query, Source string
		Limit         int
	}
	if err := json.Unmarshal(rawArgs, &a); err != nil || strings.TrimSpace(a.Query) == "" {
		return mcpTextResult("缺少搜索关键词 query", true)
	}
	q, src, limit := strings.TrimSpace(a.Query), strings.TrimSpace(a.Source), mcpClampLimit(a.Limit, 10, 30)

	type item struct {
		Title    string `json:"title"`
		Artist   string `json:"artist"`
		Album    string `json:"album,omitempty"`
		Duration string `json:"duration,omitempty"`
		Source   string `json:"source"`
		RID      string `json:"rid"`
		VIPTag   string `json:"vipTag,omitempty"`
	}
	out := []item{}
	if s.hasLibrary() && (src == "" || strings.EqualFold(src, "all") || strings.EqualFold(src, "library")) {
		localTracks, _, _, _, _, _ := s.svc.Local(0, limit, strings.ToLower(q), "", false)
		for _, t := range localTracks {
			out = append(out, item{Title: t.Title, Artist: t.Artist, Album: t.Album, Source: "library", RID: t.File})
		}
	}
	if s.svc.Providers != nil && !strings.EqualFold(src, "library") && len(out) < limit {
		onlineSrc := src
		if strings.EqualFold(onlineSrc, "all") {
			onlineSrc = ""
		}
		tracks, _, _ := s.svc.Search(ctx, onlineSrc, q, limit)
		for _, t := range tracks {
			if len(out) >= limit {
				break
			}
			out = append(out, item{
				Title: t.Title, Artist: t.Artist, Album: t.Album,
				Duration: t.Duration, Source: t.Source, RID: t.RID, VIPTag: t.VIPTag,
			})
		}
	}
	return mcpTextResult(mcpJSONText(map[string]any{"total": len(out), "tracks": out}), false)
}

func (s *Handler) mcpToolGetPlayURL(ctx context.Context, rawArgs json.RawMessage, baseURL string) mcpToolResult {
	var a struct {
		Source, RID, Title, Artist, Quality string
	}
	if err := json.Unmarshal(rawArgs, &a); err != nil {
		return mcpTextResult("缺少 source 或 rid 参数", true)
	}
	a.Source, a.RID, a.Title, a.Artist, a.Quality = strings.TrimSpace(a.Source), strings.TrimSpace(a.RID), strings.TrimSpace(a.Title), strings.TrimSpace(a.Artist), strings.TrimSpace(a.Quality)
	if a.Source == "" || a.RID == "" {
		return mcpTextResult("缺少 source 或 rid 参数", true)
	}
	label := cmp.Or(mcpTrackLabel(a.Title, a.Artist), a.RID)
	if strings.EqualFold(a.Source, "library") {
		if !s.hasLibrary() {
			return mcpTextResult("本地曲库未启用", true)
		}
		if _, err := s.svc.ResolveLibraryFile(a.RID); err != nil {
			return mcpTextResult("本地音频不可用: "+err.Error(), true)
		}
		playURL, resURL, mt := s.mcpLocalAudioRef(a.RID, baseURL)
		return mcpToolResult{Content: []mcpContent{
			{Type: "text", Text: mcpJSONText(map[string]any{"source": "library", "rid": a.RID, "url": playURL})},
			mcpAudioLink(label, resURL, mt),
		}}
	}
	if s.svc.Providers == nil {
		return mcpTextResult("在线音源未启用", true)
	}
	directURL, err := s.svc.URL(ctx, a.Source, a.RID, a.Quality, a.Title, a.Artist)
	if err != nil {
		return mcpTextResult("解析播放地址失败: "+err.Error(), true)
	}
	return mcpToolResult{Content: []mcpContent{
		{Type: "text", Text: mcpJSONText(map[string]any{"source": a.Source, "rid": a.RID, "url": directURL})},
		mcpAudioLink(label, directURL, mcpAudioMime(directURL)),
	}}
}

func (s *Handler) mcpToolGetLyrics(ctx context.Context, rawArgs json.RawMessage) mcpToolResult {
	var a struct {
		Query, Source, RID, File string
	}
	if err := json.Unmarshal(rawArgs, &a); err != nil {
		return mcpTextResult("参数解析失败", true)
	}
	a.Query, a.Source, a.RID, a.File = strings.TrimSpace(a.Query), strings.TrimSpace(a.Source), strings.TrimSpace(a.RID), strings.TrimSpace(a.File)
	if a.Query == "" && a.File == "" && (a.Source == "" || a.RID == "") {
		return mcpTextResult("请提供 query、source+rid 或 file 之一", true)
	}
	lines, _, err := s.svc.LyricLines(ctx, a.Source, a.RID, a.Query, a.File)
	if err != nil {
		return mcpTextResult("获取歌词失败: "+err.Error(), true)
	}
	if len(lines) == 0 {
		return mcpTextResult("未找到歌词", false)
	}
	var b strings.Builder
	for _, ln := range lines {
		txt := strings.TrimSpace(ln.Text)
		if txt == "" {
			continue
		}
		if b.Len()+len(txt)+1 > 6000 {
			b.WriteString("\n...(已截断)")
			break
		}
		if b.Len() > 0 {
			b.WriteByte('\n')
		}
		b.WriteString(txt)
	}
	if b.Len() == 0 {
		return mcpTextResult("未找到歌词", false)
	}
	return mcpTextResult(b.String(), false)
}

func (s *Handler) mcpToolListLibrary(rawArgs json.RawMessage) mcpToolResult {
	if !s.hasLibrary() {
		return mcpTextResult("本地曲库未启用", true)
	}
	var a struct {
		Query, Dir    string
		Limit, Offset int
	}
	_ = json.Unmarshal(rawArgs, &a)
	tracks, total, _, scanning, dirs, _ := s.svc.Local(
		max(0, a.Offset), mcpClampLimit(a.Limit, 20, 50),
		strings.ToLower(strings.TrimSpace(a.Query)), strings.Trim(a.Dir, "/"), true,
	)
	type item struct {
		Title  string `json:"title"`
		Artist string `json:"artist"`
		Album  string `json:"album,omitempty"`
		File   string `json:"file"`
	}
	items := make([]item, len(tracks))
	for i, t := range tracks {
		items[i] = item{Title: t.Title, Artist: t.Artist, Album: t.Album, File: t.File}
	}
	return mcpTextResult(mcpJSONText(map[string]any{"total": total, "scanning": scanning, "dirs": dirs, "tracks": items}), false)
}

func (s *Handler) mcpToolListBoards(ctx context.Context, rawArgs json.RawMessage) mcpToolResult {
	var a struct {
		BoardID string `json:"board_id"`
		Source  string `json:"source"`
		Limit   int    `json:"limit"`
	}
	_ = json.Unmarshal(rawArgs, &a)
	limit := mcpClampLimit(a.Limit, 20, 50)
	boardID, src := strings.TrimSpace(a.BoardID), strings.TrimSpace(a.Source)
	if boardID == "" {
		out := []source.BoardInfo{}
		for _, b := range s.svc.Boards("") {
			if src == "" || strings.EqualFold(b.Source, src) {
				out = append(out, b)
			}
		}
		return mcpTextResult(mcpJSONText(map[string]any{"boards": out}), false)
	}
	info, tracks, err := s.svc.BoardTracks(ctx, boardID, limit, 0, "")
	if err != nil {
		return mcpTextResult("获取榜单失败: "+err.Error(), true)
	}
	return mcpTextResult(mcpJSONText(map[string]any{"board": info, "tracks": tracks}), false)
}

func (s *Handler) mcpToolListRadios(rawArgs json.RawMessage, baseURL string) mcpToolResult {
	if s.svc.Radios == nil {
		return mcpTextResult("电台模块未启用", true)
	}
	var a struct {
		Query string
		Limit int
	}
	_ = json.Unmarshal(rawArgs, &a)
	limit := mcpClampLimit(a.Limit, 20, 50)
	q := strings.ToLower(strings.TrimSpace(a.Query))
	type radioItem struct {
		Name    string `json:"name"`
		Country string `json:"country,omitempty"`
		Tags    string `json:"tags,omitempty"`
		URL     string `json:"url"`
	}
	out := []radioItem{}
	var singleRawURL string
	for _, st := range s.svc.Stations("") {
		if q != "" && !strings.Contains(strings.ToLower(st.Name+" "+st.Tags+" "+st.Country), q) {
			continue
		}
		u := st.URL
		if baseURL != "" && (strings.HasPrefix(u, "http://") || strings.HasPrefix(u, "https://")) {
			u = baseURL + "/net/" + netx.EncodeStreamURL(u)
		}
		out = append(out, radioItem{Name: st.Name, Country: st.Country, Tags: st.Tags, URL: u})
		singleRawURL = st.URL
		if len(out) >= limit {
			break
		}
	}
	res := mcpTextResult(mcpJSONText(map[string]any{"total": len(out), "radios": out}), false)
	if len(out) == 1 && singleRawURL != "" {
		// resource_link 使用原始上游地址，避免本机回环 baseURL 触发 SSRF 拦截。
		res.Content = append(res.Content, mcpAudioLink(out[0].Name, singleRawURL, mcpAudioMime(singleRawURL)))
	}
	return res
}

func (s *Handler) mcpToolListPodcasts(ctx context.Context, rawArgs json.RawMessage) mcpToolResult {
	if s.svc.Podcasts == nil {
		return mcpTextResult("播客模块未启用", true)
	}
	var a struct {
		ID, URL string
		Limit   int
	}
	_ = json.Unmarshal(rawArgs, &a)
	limit := mcpClampLimit(a.Limit, 15, 50)
	if strings.TrimSpace(a.ID) == "" && strings.TrimSpace(a.URL) == "" {
		feeds := s.svc.Feeds("")
		if len(feeds) > limit {
			feeds = feeds[:limit]
		}
		return mcpTextResult(mcpJSONText(map[string]any{"total": len(feeds), "podcasts": feeds}), false)
	}
	feed, eps, err := s.svc.PodcastEpisodes(ctx, strings.TrimSpace(a.ID), strings.TrimSpace(a.URL))
	if err != nil {
		return mcpTextResult("获取播客单集失败: "+err.Error(), true)
	}
	if len(eps) > limit {
		eps = eps[:limit]
	}
	return mcpTextResult(mcpJSONText(map[string]any{"feed": feed, "episodes": eps}), false)
}

func (s *Handler) mcpToolGetStatus(readOnly bool) mcpToolResult {
	h := s.svc.Health("zh")
	h.Sources = append(h.Sources, EnabledRoutePluginNames(s.cfg)...)
	libCount := 0
	if s.hasLibrary() {
		libCount = s.svc.Library.Count()
	}
	return mcpTextResult(mcpJSONText(map[string]any{
		"version":       config.Version,
		"readOnly":      readOnly,
		"library":       libCount,
		"libraryStatus": h.LibraryStatus,
		"onlineSources": h.OnlineSources,
		"sources":       h.Sources,
		"radios":        s.svc.StationCount(),
		"podcasts":      s.svc.FeedCount(),
	}), false)
}

func (s *Handler) mcpToolDownloadTrack(ctx context.Context, rawArgs json.RawMessage) mcpToolResult {
	var a service.DownloadRequest
	if err := json.Unmarshal(rawArgs, &a); err != nil {
		return mcpTextResult("缺少 source、rid 或 title 参数", true)
	}
	a.Source, a.RID, a.Title = strings.TrimSpace(a.Source), strings.TrimSpace(a.RID), strings.TrimSpace(a.Title)
	if a.Source == "" || a.RID == "" || a.Title == "" {
		return mcpTextResult("缺少 source、rid 或 title 参数", true)
	}
	res, err := s.svc.Download(ctx, a)
	if err != nil {
		return mcpTextResult("下载失败: "+err.Error(), true)
	}
	return mcpTextResult(mcpJSONText(res), false)
}

// handleMCPResourceRead 兼容小智 resource://read_from_http 分页音频流读取协议。
func (s *Handler) handleMCPResourceRead(ctx context.Context, id json.RawMessage, rawParams json.RawMessage) *mcpResponse {
	var p struct {
		URI       string `json:"uri"`
		Arguments struct {
			URL        string `json:"url"`
			Start, End int64
		} `json:"arguments"`
	}
	if err := json.Unmarshal(rawParams, &p); err != nil || p.URI == "" {
		return mcpErrorResp(id, -32602, "缺少 uri 参数")
	}

	target, start, end := strings.TrimSpace(p.Arguments.URL), p.Arguments.Start, p.Arguments.End
	if u, err := url.Parse(p.URI); err == nil {
		q := u.Query()
		if target == "" {
			target = strings.TrimSpace(q.Get("url"))
		}
		if start == 0 {
			start, _ = strconv.ParseInt(q.Get("start"), 10, 64)
		}
		if end == 0 {
			end, _ = strconv.ParseInt(q.Get("end"), 10, 64)
		}
	}
	if target == "" {
		if strings.HasPrefix(p.URI, "muziko://lib/") || strings.HasPrefix(p.URI, "http://") || strings.HasPrefix(p.URI, "https://") {
			target = p.URI
		} else {
			return mcpErrorResp(id, -32602, "缺少音频 url 参数")
		}
	}
	start = max(0, start)
	if end <= start {
		end = start + mcpDefaultChunkBytes
	}
	end = min(end, start+mcpMaxChunkBytes)

	t0 := time.Now()
	var rep *mcpResponse
	rel, isLocal := extractMCPLocalRel(target)
	if isLocal {
		rep = s.readMCPLocalChunk(id, p.URI, rel, start, end)
	} else {
		rep = s.readMCPRemoteChunk(ctx, id, p.URI, target, start, end)
	}
	if start == 0 || (rep != nil && rep.Error != nil) {
		name := rel
		if !isLocal {
			name = redactMCPEndpoint(target)
		}
		if rep != nil && rep.Error != nil {
			mcpLog("[MCP] stream %s -> err %s (%dms)", name, rep.Error.Message, time.Since(t0).Milliseconds())
		} else {
			mcpLog("[MCP] stream %s -> ok (%dms)", name, time.Since(t0).Milliseconds())
		}
	}
	return rep
}

func extractMCPLocalRel(target string) (string, bool) {
	for _, prefix := range []string{"muziko://lib/", "/lib/"} {
		if raw, ok := strings.CutPrefix(target, prefix); ok {
			if unesc, err := url.PathUnescape(raw); err == nil {
				return unesc, true
			}
			return raw, true
		}
	}
	return "", false
}

func mcpBlobResp(id json.RawMessage, uri, mimeType string, data []byte, done bool) *mcpResponse {
	contents := []mcpResourceContent{{URI: uri, MimeType: mimeType, Blob: base64.StdEncoding.EncodeToString(data)}}
	if done {
		contents = append(contents, mcpResourceContent{URI: uri, MimeType: "text/plain", Blob: mcpDoneBlob})
	}
	return mcpOKResp(id, map[string]any{"contents": contents})
}

func (s *Handler) readMCPLocalChunk(id json.RawMessage, uri, rel string, start, end int64) *mcpResponse {
	if !s.hasLibrary() {
		return mcpErrorResp(id, -32000, "本地曲库未启用")
	}
	realFull, err := s.svc.ResolveLibraryFile(rel)
	if err != nil {
		return mcpErrorResp(id, -32000, "本地音频不可读: "+err.Error())
	}
	f, err := os.Open(realFull)
	if err != nil {
		return mcpErrorResp(id, -32000, "打开音频失败: "+err.Error())
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || info.IsDir() {
		return mcpErrorResp(id, -32000, "音频文件不存在")
	}
	if start >= info.Size() {
		return mcpDoneResp(id, uri)
	}
	if _, err := f.Seek(start, io.SeekStart); err != nil {
		return mcpErrorResp(id, -32000, "定位音频偏移失败")
	}
	buf := make([]byte, end-start)
	n, err := io.ReadFull(f, buf)
	if err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrUnexpectedEOF) {
		return mcpErrorResp(id, -32000, "读取音频失败: "+err.Error())
	}
	if n == 0 {
		return mcpDoneResp(id, uri)
	}
	return mcpBlobResp(id, uri, mcpAudioMime(rel), buf[:n], start+int64(n) >= info.Size())
}

func parseContentRangeTotal(cr string) int64 {
	if _, tail, ok := strings.Cut(cr, "/"); ok {
		if total, err := strconv.ParseInt(strings.TrimSpace(tail), 10, 64); err == nil && total > 0 {
			return total
		}
	}
	return -1
}

func (s *Handler) readMCPRemoteChunk(ctx context.Context, id json.RawMessage, uri, target string, start, end int64) *mcpResponse {
	rctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()

	u, err := url.Parse(target)
	if err != nil || netx.ValidateProxyURL(rctx, u) != nil {
		return mcpErrorResp(id, -32000, "拒绝读取受限或非法地址")
	}
	req, err := http.NewRequestWithContext(rctx, http.MethodGet, target, nil)
	if err != nil {
		return mcpErrorResp(id, -32000, "构造音频请求失败")
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
	req.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", start, end-1))
	for k, v := range s.svc.PlaybackHeaders("", target) {
		req.Header.Set(k, v)
	}
	resp, err := audioProxyClient.Do(req)
	if err != nil {
		return mcpErrorResp(id, -32000, "拉取远程音频失败: "+err.Error())
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusRequestedRangeNotSatisfiable {
		return mcpDoneResp(id, uri)
	}
	if resp.StatusCode >= 400 || !netx.IsAllowedMediaContentType(resp.Header.Get("Content-Type")) {
		return mcpErrorResp(id, -32000, fmt.Sprintf("远程音频不可用(状态码 %d)", resp.StatusCode))
	}

	want := end - start
	if resp.StatusCode == http.StatusOK && start > 0 {
		if resp.ContentLength >= 0 && start >= resp.ContentLength {
			return mcpDoneResp(id, uri)
		}
		if start > mcpMaxNoRangeSkip {
			return mcpErrorResp(id, -32000, "上游不支持 Range 分段且偏移过大")
		}
		if _, err := io.CopyN(io.Discard, resp.Body, start); err != nil {
			return mcpDoneResp(id, uri)
		}
	}
	buf := make([]byte, want)
	n, err := io.ReadFull(resp.Body, buf)
	if err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrUnexpectedEOF) {
		return mcpErrorResp(id, -32000, "读取远程音频流失败: "+err.Error())
	}
	if n == 0 {
		return mcpDoneResp(id, uri)
	}
	total := parseContentRangeTotal(resp.Header.Get("Content-Range"))
	if total <= 0 && resp.StatusCode == http.StatusOK && resp.ContentLength > 0 {
		total = resp.ContentLength
	}
	done := int64(n) < want || (total > 0 && start+int64(n) >= total)
	return mcpBlobResp(id, uri, netx.NormalizeMediaContentType(resp.Header.Get("Content-Type"), target), buf[:n], done)
}

// ---------- 零依赖 RFC 6455 WebSocket 出站桥接（直连小智 xiaozhi.me 接入点） ----------

func redactMCPEndpoint(raw string) string {
	u, err := url.Parse(raw)
	if err != nil {
		return "<invalid>"
	}
	if u.RawQuery != "" {
		u.RawQuery = "token=***"
	}
	return u.String()
}

func (s *Handler) runMCPBridge(ctx context.Context, endpoint string) {
	safeEP := redactMCPEndpoint(endpoint)
	if u, err := url.Parse(endpoint); err != nil || (strings.ToLower(u.Scheme) != "ws" && strings.ToLower(u.Scheme) != "wss") {
		mcpLog("[WARN] MCP_ENDPOINT 无效 (%s)，已忽略", safeEP)
		return
	}
	backoff := time.Second
	for ctx.Err() == nil {
		ws, err := dialMCPWS(ctx, endpoint)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			mcpLog("[WARN] MCP 接入点连接失败 (%s): %v，%s 后重试", safeEP, err, backoff)
		} else {
			backoff = time.Second
			mcpLog("[INFO] MCP 已连接小智接入点：%s", safeEP)
			s.serveMCPWS(ctx, ws)
			_ = ws.close()
			if ctx.Err() != nil {
				return
			}
			mcpLog("[WARN] MCP 连接已断开 (%s)，%s 后重连", safeEP, backoff)
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		backoff = min(backoff*2, 60*time.Second)
	}
}

func (s *Handler) serveMCPWS(ctx context.Context, ws *mcpWSConn) {
	done := make(chan struct{})
	defer close(done)

	go func() {
		tk := time.NewTicker(30 * time.Second)
		defer tk.Stop()
		for {
			select {
			case <-ctx.Done():
				_ = ws.close()
				return
			case <-done:
				return
			case <-tk.C:
				if err := ws.writeFrame(0x9, nil); err != nil {
					_ = ws.close()
					return
				}
			}
		}
	}()

	sem := make(chan struct{}, mcpWSConcurrency)
	var wg sync.WaitGroup
	defer wg.Wait()

	for {
		op, payload, err := ws.readMessage()
		if err != nil {
			return
		}
		if op == 0x8 {
			_ = ws.writeFrame(0x8, nil)
			return
		}
		if op != 0x1 && op != 0x2 {
			continue
		}
		select {
		case sem <- struct{}{}:
		case <-ctx.Done():
			return
		}
		wg.Add(1)
		go func(msg []byte) {
			defer func() { <-sem; wg.Done() }()
			cctx, cancel := context.WithTimeout(ctx, 60*time.Second)
			defer cancel()
			out, status := s.handleMCPPayload(cctx, msg, "", false)
			if status != http.StatusAccepted && len(out) > 0 {
				if err := ws.writeFrame(0x1, out); err != nil {
					_ = ws.close()
				}
			}
		}(payload)
	}
}

type mcpWSConn struct {
	conn net.Conn
	br   *bufio.Reader
	wmu  sync.Mutex
}

func dialMCPWS(ctx context.Context, rawURL string) (*mcpWSConn, error) {
	u, err := url.Parse(rawURL)
	if err != nil {
		return nil, err
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "ws" && scheme != "wss" {
		return nil, fmt.Errorf("仅支持 ws:// 或 wss:// 协议，实际: %q", u.Scheme)
	}
	host := u.Host
	if u.Port() == "" {
		host += map[bool]string{true: ":443", false: ":80"}[scheme == "wss"]
	}
	dialer := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}
	var conn net.Conn
	if scheme == "wss" {
		conn, err = (&tls.Dialer{
			NetDialer: dialer,
			Config:    &tls.Config{ServerName: u.Hostname(), MinVersion: tls.VersionTLS12},
		}).DialContext(ctx, "tcp", host)
	} else {
		conn, err = dialer.DialContext(ctx, "tcp", host)
	}
	if err != nil {
		return nil, err
	}
	return handshakeMCPWS(conn, u)
}

func handshakeMCPWS(conn net.Conn, u *url.URL) (*mcpWSConn, error) {
	var keyBytes [16]byte
	if _, err := rand.Read(keyBytes[:]); err != nil {
		_ = conn.Close()
		return nil, err
	}
	wsKey := base64.StdEncoding.EncodeToString(keyBytes[:])
	handshake := fmt.Sprintf(
		"GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\nUser-Agent: Muziko/%s\r\n\r\n",
		cmp.Or(u.RequestURI(), "/"), u.Host, wsKey, config.Version,
	)
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	if _, err := io.WriteString(conn, handshake); err != nil {
		_ = conn.Close()
		return nil, err
	}
	br := bufio.NewReaderSize(conn, 8192)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodGet})
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	_ = resp.Body.Close()
	sum := sha1.Sum([]byte(wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
	if resp.StatusCode != http.StatusSwitchingProtocols || strings.TrimSpace(resp.Header.Get("Sec-WebSocket-Accept")) != base64.StdEncoding.EncodeToString(sum[:]) {
		_ = conn.Close()
		return nil, fmt.Errorf("WebSocket 握手失败: HTTP %d", resp.StatusCode)
	}
	_ = conn.SetDeadline(time.Time{})
	return &mcpWSConn{conn: conn, br: br}, nil
}

func (c *mcpWSConn) close() error { return c.conn.Close() }

func (c *mcpWSConn) writeFrame(opcode byte, payload []byte) error {
	c.wmu.Lock()
	defer c.wmu.Unlock()

	var hdr [14]byte
	hdr[0] = 0x80 | (opcode & 0x0F)
	n, idx := len(payload), 2
	switch {
	case n < 126:
		hdr[1] = 0x80 | byte(n)
	case n <= 65535:
		hdr[1] = 0x80 | 126
		binary.BigEndian.PutUint16(hdr[2:4], uint16(n))
		idx = 4
	default:
		hdr[1] = 0x80 | 127
		binary.BigEndian.PutUint64(hdr[2:10], uint64(n))
		idx = 10
	}
	var mask [4]byte
	_, _ = rand.Read(mask[:])
	copy(hdr[idx:idx+4], mask[:])
	idx += 4

	frame := make([]byte, idx+n)
	copy(frame, hdr[:idx])
	for i := range n {
		frame[idx+i] = payload[i] ^ mask[i&3]
	}
	_ = c.conn.SetWriteDeadline(time.Now().Add(15 * time.Second))
	_, err := c.conn.Write(frame)
	return err
}

// readMessage 读取完整 WebSocket 消息，支持分片重组并原地响应穿插的 Ping/Pong 控制帧。
func (c *mcpWSConn) readMessage() (byte, []byte, error) {
	var msgOp byte
	var msgBuf []byte
	for {
		// 90s 读超时（3 倍于 30s Ping 周期），避免半开 TCP 连接永久挂起不重连。
		_ = c.conn.SetReadDeadline(time.Now().Add(90 * time.Second))
		var hdr [2]byte
		if _, err := io.ReadFull(c.br, hdr[:]); err != nil {
			return 0, nil, err
		}
		fin, op, masked := hdr[0]&0x80 != 0, hdr[0]&0x0F, hdr[1]&0x80 != 0
		length := uint64(hdr[1] & 0x7F)
		switch length {
		case 126:
			var ext [2]byte
			if _, err := io.ReadFull(c.br, ext[:]); err != nil {
				return 0, nil, err
			}
			length = uint64(binary.BigEndian.Uint16(ext[:]))
		case 127:
			var ext [8]byte
			if _, err := io.ReadFull(c.br, ext[:]); err != nil {
				return 0, nil, err
			}
			length = binary.BigEndian.Uint64(ext[:])
		}
		if length > mcpMaxBodyBytes || (op < 0x8 && uint64(len(msgBuf))+length > mcpMaxBodyBytes) {
			return 0, nil, errors.New("WebSocket 帧超出长度上限")
		}
		var mask [4]byte
		if masked {
			if _, err := io.ReadFull(c.br, mask[:]); err != nil {
				return 0, nil, err
			}
		}
		payload := make([]byte, length)
		if length > 0 {
			if _, err := io.ReadFull(c.br, payload); err != nil {
				return 0, nil, err
			}
			if masked {
				for i := range payload {
					payload[i] ^= mask[i&3]
				}
			}
		}
		switch op {
		case 0x9: // Ping：原地回 Pong，不破坏正在重组的分片消息
			if err := c.writeFrame(0xA, payload); err != nil {
				return 0, nil, err
			}
			continue
		case 0xA: // Pong
			continue
		case 0x8: // Close
			return op, payload, nil
		}
		if op != 0 {
			msgOp = op
		}
		msgBuf = append(msgBuf, payload...)
		if len(msgBuf) > mcpMaxBodyBytes {
			return 0, nil, errors.New("WebSocket 消息超出长度上限")
		}
		if fin {
			return msgOp, msgBuf, nil
		}
	}
}
