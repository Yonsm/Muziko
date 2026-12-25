package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
	"unsafe"

	"muziko"
	"muziko/config"
	"muziko/internal/update"
	"muziko/netx"
	"muziko/service"
)

func safeGoString(s *C.char) string {
	if s == nil {
		return ""
	}
	return C.GoString(s)
}

func cBytesString(b []byte) *C.char {
	n := len(b)
	p := C.malloc(C.size_t(n + 1))
	if p == nil {
		return nil
	}
	dst := unsafe.Slice((*byte)(p), n+1)
	copy(dst, b)
	dst[n] = 0
	return (*C.char)(p)
}

var netOnce sync.Once

//export MuzikoFreeString
func MuzikoFreeString(s *C.char) {
	if s != nil {
		C.free(unsafe.Pointer(s))
	}
}

func main() {}

// ---- 进程内直调（无 HTTP） ----

type serviceHandle struct {
	svc         *service.Service
	cleanup     func()
	started     time.Time
	closeCtx    context.Context
	closeCancel context.CancelFunc
	wg          sync.WaitGroup
	closed      bool
	proxyMu     sync.Mutex
	proxyClosed bool
	proxySrv    *http.Server
	proxyCli  *http.Client
	proxyBase string
	proxySeq  int
	proxyMap  map[string]service.PlayResult

	dlMu     sync.Mutex
	dlCtx    context.Context
	dlCancel context.CancelFunc

	remoteMu     sync.RWMutex
	remoteFile   string
	remote       service.RemoteConfig
	remoteClient *http.Client
}

func (h *serviceHandle) downloadParent() context.Context {
	h.dlMu.Lock()
	defer h.dlMu.Unlock()
	if h.dlCtx == nil {
		h.dlCtx, h.dlCancel = context.WithCancel(context.Background())
	}
	return h.dlCtx
}

func (h *serviceHandle) cancelDownloads() {
	h.dlMu.Lock()
	cancel := h.dlCancel
	h.dlCtx, h.dlCancel = nil, nil
	h.dlMu.Unlock()
	if cancel != nil {
		cancel()
	}
}


func (h *serviceHandle) getRemote() (service.RemoteConfig, *http.Client) {
	h.remoteMu.RLock()
	cfg, cli := h.remote, h.remoteClient
	h.remoteMu.RUnlock()
	return cfg, cli
}

func newRemoteHTTPClient() *http.Client {
	// 远程下载等长耗操作由单次 ctx 控制超时（30s / 5m），避免 ResponseHeaderTimeout 30s 提前掐断。
	cli := netx.SafeHTTPClient(15*time.Second, 8, 0)
	if tr, ok := cli.Transport.(*http.Transport); ok {
		tr.ResponseHeaderTimeout = 0
	}
	return cli
}

func (h *serviceHandle) setRemote(cfg service.RemoteConfig) {
	h.remoteMu.Lock()
	h.remote = cfg
	if cfg.BaseURL != "" && h.remoteClient == nil {
		h.remoteClient = newRemoteHTTPClient()
	}
	h.remoteMu.Unlock()
}

func (h *serviceHandle) wrapProxyURL(res service.PlayResult) string {
	h.proxyMu.Lock()
	defer h.proxyMu.Unlock()
	if h.proxyClosed {
		return res.URL
	}
	if h.proxySrv == nil {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			return res.URL
		}
		h.proxyMap = make(map[string]service.PlayResult)
		h.proxyBase = "http://" + ln.Addr().String() + "/net/"
		h.proxyCli = netx.SafeProxyHTTPClient(15*time.Second, 8, 0)
		client := h.proxyCli
		h.proxySrv = &http.Server{
			ReadHeaderTimeout: 10 * time.Second,
			IdleTimeout:       60 * time.Second,
			Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				id := strings.TrimPrefix(r.URL.Path, "/net/")
				h.proxyMu.Lock()
				target, ok := h.proxyMap[id]
				h.proxyMu.Unlock()
				if !ok {
					http.NotFound(w, r)
					return
				}
				if u, err := url.Parse(target.URL); err != nil || netx.ValidateProxyURL(r.Context(), u) != nil {
					http.Error(w, "forbidden target", http.StatusForbidden)
					return
				}
				req, err := http.NewRequestWithContext(r.Context(), r.Method, target.URL, nil)
				if err != nil {
					http.Error(w, err.Error(), http.StatusBadGateway)
					return
				}
				req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
				for k, v := range target.Headers {
					req.Header.Set(k, v)
				}
				if rng := r.Header.Get("Range"); rng != "" {
					req.Header.Set("Range", rng)
				}
				if icy := r.Header.Get("Icy-MetaData"); icy != "" {
					req.Header.Set("Icy-MetaData", icy)
				}
				resp, err := client.Do(req)
				if err != nil {
					if errors.Is(err, netx.ErrRestrictedURL) {
						http.Error(w, err.Error(), http.StatusForbidden)
						return
					}
					http.Error(w, err.Error(), http.StatusBadGateway)
					return
				}
				defer resp.Body.Close()
				if resp.StatusCode >= 400 || !netx.IsAllowedMediaContentType(resp.Header.Get("Content-Type")) {
					http.Error(w, "upstream media unavailable", http.StatusBadGateway)
					return
				}
				netx.CopyMediaResponse(w, resp, target.URL, r.Method == http.MethodHead)
			})}
		srv := h.proxySrv
		go func() {
			_ = srv.Serve(ln)
			h.proxyMu.Lock()
			if h.proxySrv == srv {
				h.proxySrv = nil
			}
			h.proxyMu.Unlock()
		}()
	}
	h.proxySeq++
	if h.proxySeq > 64 {
		delete(h.proxyMap, strconv.Itoa(h.proxySeq-64))
	}
	id := strconv.Itoa(h.proxySeq)
	h.proxyMap[id] = res
	return h.proxyBase + id
}

var (
	svcMu  sync.Mutex
	svcSeq int
	svcMap = map[int]*serviceHandle{}
)

func acquireHandle(id int) *serviceHandle {
	svcMu.Lock()
	h := svcMap[id]
	if h == nil || h.closed {
		svcMu.Unlock()
		return nil
	}
	h.wg.Add(1)
	svcMu.Unlock()
	return h
}

//export MuzikoOpenService
func MuzikoOpenService(musicDirC *C.char) (res *C.char) {
	defer func() {
		if r := recover(); r != nil {
			res = C.CString("ERR:internal panic")
		}
	}()
	netOnce.Do(netx.Init)
	raw := safeGoString(musicDirC)
	musicDir, dataDir := raw, ""
	if strings.HasPrefix(raw, "{") {
		var a struct {
			MusicDir string `json:"musicDir"`
			DataDir  string `json:"dataDir"`
		}
		if json.Unmarshal([]byte(raw), &a) == nil {
			musicDir = a.MusicDir
			dataDir = a.DataDir
		}
	}
	cfg := muziko.Config{
		MusicDir:  musicDir,
		NoLibrary: musicDir == "",
	}
	if dataDir != "" {
		cfg.DataFile = filepath.Join(dataDir, "muziko.json")
	}
	if err := cfg.Normalize(); err != nil {
		return C.CString("ERR:" + err.Error())
	}
	remoteFile := ""
	if cfg.DataFile != "" {
		remoteFile = filepath.Join(filepath.Dir(cfg.DataFile), "muziko.remote")
	}
	savedRemote := service.LoadRemoteConfig(remoteFile)
	if savedRemote.BaseURL != "" {
		cfg.SkipAutoScan = true
	}
	svc, cleanup, err := muziko.OpenService(cfg)
	if err != nil {
		return C.CString("ERR:" + err.Error())
	}
	closeCtx, closeCancel := context.WithCancel(context.Background())
	h := &serviceHandle{svc: svc, cleanup: cleanup, started: time.Now(), closeCtx: closeCtx, closeCancel: closeCancel, remoteFile: remoteFile}
	if savedRemote.BaseURL != "" {
		h.setRemote(savedRemote)
	}
	svcMu.Lock()
	svcSeq++
	id := svcSeq
	svcMap[id] = h
	svcMu.Unlock()
	return C.CString(strconv.Itoa(id))
}

//export MuzikoCloseService
func MuzikoCloseService(idC *C.char) {
	defer func() { _ = recover() }()
	id, err := strconv.Atoi(safeGoString(idC))
	if err != nil {
		return
	}
	svcMu.Lock()
	h := svcMap[id]
	if h != nil {
		h.closed = true
		delete(svcMap, id)
	}
	svcMu.Unlock()
	if h != nil {
		h.closeCancel()
		h.cancelDownloads()
		h.svc.CloseTransfers()
		h.svc.StopPrefetch()
		h.proxyMu.Lock()
		h.proxyClosed = true
		srv, pcli := h.proxySrv, h.proxyCli
		h.proxySrv = nil
		h.proxyMu.Unlock()
		if srv != nil {
			_ = srv.Close()
		}
		if pcli != nil {
			pcli.CloseIdleConnections()
		}
		if _, rcli := h.getRemote(); rcli != nil {
			rcli.CloseIdleConnections()
		}
		done := make(chan struct{})
		go func() {
			h.wg.Wait()
			close(done)
		}()
		timer := time.NewTimer(2 * time.Second)
		select {
		case <-done:
			timer.Stop()
		case <-timer.C:
		}
		if h.cleanup != nil {
			h.cleanup()
		}
	}
}

//export MuzikoInvoke
func MuzikoInvoke(idC, opC, argsC *C.char) (res *C.char) {
	defer func() {
		if r := recover(); r != nil {
			res = C.CString(`{"error":"internal panic"}`)
		}
	}()
	id, err := strconv.Atoi(safeGoString(idC))
	if err != nil {
		return C.CString(`{"error":"invalid handle"}`)
	}
	h := acquireHandle(id)
	if h == nil {
		return C.CString(`{"error":"handle not found"}`)
	}
	defer h.wg.Done()
	out, err := invokeService(h, safeGoString(opC), []byte(safeGoString(argsC)))
	if err != nil {
		b, _ := json.Marshal(map[string]string{"error": err.Error()})
		return cBytesString(b)
	}
	return cBytesString(out)
}

//export MuzikoReadLibraryPic
func MuzikoReadLibraryPic(idC, fileC *C.char, outLen *C.int) (res *C.char) {
	defer func() {
		if r := recover(); r != nil {
			if outLen != nil {
				*outLen = 0
			}
			res = nil
		}
	}()
	if outLen != nil {
		*outLen = 0
	}
	id, err := strconv.Atoi(safeGoString(idC))
	if err != nil {
		return nil
	}
	h := acquireHandle(id)
	if h == nil {
		return nil
	}
	defer h.wg.Done()
	relFile := service.NormalizeLocalPicFile(safeGoString(fileC))
	var img []byte
	if cfg, cli := h.getRemote(); cfg.BaseURL != "" {
		img = service.ReadRemoteLibraryPic(h.closeCtx, cfg, cli, relFile)
	} else {
		_, img, err = h.svc.LocalPic(relFile)
		if err != nil {
			img = nil
		}
	}
	if len(img) == 0 {
		return nil
	}
	p := C.malloc(C.size_t(len(img)))
	if p == nil {
		return nil
	}
	copy(unsafe.Slice((*byte)(p), len(img)), img)
	if outLen != nil {
		*outLen = C.int(len(img))
	}
	return (*C.char)(p)
}

func patchJSONObject(raw []byte, fn func(map[string]any)) []byte {
	var m map[string]any
	if len(bytes.TrimSpace(raw)) > 0 {
		if err := json.Unmarshal(raw, &m); err != nil {
			return raw
		}
	}
	if m == nil {
		m = map[string]any{}
	}
	fn(m)
	if b, err := json.Marshal(m); err == nil {
		return b
	}
	return raw
}

func (h *serviceHandle) syncRemoteUserStore(op string, out []byte, cfg service.RemoteConfig, callerParseOnly bool) ([]byte, error) {
	isTransferHit := op == "transfer_import" ||
		(op == "library" && bytes.HasPrefix(out, []byte(`{"transfer":`))) ||
		(op == "transfer_poll" && bytes.Contains(out, []byte(`"received":true`)))
	if !isTransferHit {
		return out, nil
	}
	if h.svc.UserStore != nil && !(op == "transfer_import" && callerParseOnly) {
		var resp struct {
			Kind     string `json:"kind"`
			JSON     string `json:"json"`
			Received bool   `json:"received"`
			Transfer *struct {
				Kind string `json:"kind"`
				JSON string `json:"json"`
			} `json:"transfer"`
		}
		if json.Unmarshal(out, &resp) == nil {
			var kind, rawJSON string
			if op == "library" && resp.Transfer != nil {
				kind, rawJSON = resp.Transfer.Kind, resp.Transfer.JSON
			} else if op == "transfer_import" || resp.Received {
				kind, rawJSON = resp.Kind, resp.JSON
			}
			if kind == "user" && rawJSON != "" {
				if _, err := h.svc.UserStore.Import(rawJSON); err != nil {
					return nil, err
				}
			}
		}
	}
	return service.InjectRemoteHealth(out, cfg), nil
}

func invokeService(h *serviceHandle, op string, raw []byte) ([]byte, error) {
	if op == "set_remote" {
		var a struct {
			URL string `json:"url"`
		}
		if len(raw) > 0 {
			if err := json.Unmarshal(raw, &a); err != nil {
				return nil, err
			}
		}
		cfg, err := service.ParseRemoteConfig(a.URL)
		if err != nil {
			return nil, err
		}
		if cfg.BaseURL != "" {
			ctx, cancel := context.WithTimeout(h.closeCtx, 10*time.Second)
			defer cancel()
			_, cli := h.getRemote()
			if cli == nil {
				cli = newRemoteHTTPClient()
			}
			if _, err := service.InvokeRemote(ctx, cfg, cli, "health", nil, nil); err != nil {
				return nil, err
			}
			h.remoteMu.Lock()
			h.remote = cfg
			h.remoteClient = cli
			h.remoteMu.Unlock()
		} else {
			h.setRemote(cfg)
		}
		service.SaveRemoteConfig(h.remoteFile, cfg)
		if cfg.BaseURL == "" && h.svc.Library != nil && !h.svc.Library.Scanned() {
			h.svc.Rescan()
		}
		return json.Marshal(map[string]any{"ok": true, "url": cfg.BaseURL})
	}

	switch op {
	case "cancel_downloads":
		h.cancelDownloads()
		return []byte(`{"ok":true}`), nil
	case "update_download":
		var a update.DownloadRequest
		if len(raw) > 0 {
			if err := json.Unmarshal(raw, &a); err != nil {
				return nil, err
			}
		}
		ctx, cancel := context.WithTimeout(h.closeCtx, 10*time.Minute)
		defer cancel()
		if err := update.Download(ctx, a); err != nil {
			return nil, err
		}
		return []byte(`{"ok":true}`), nil
	}

	parent, timeout := h.closeCtx, 12*time.Second
	switch op {
	case "download":
		parent, timeout = h.downloadParent(), 5*time.Minute
	case "playlist_export":
		timeout = 10 * time.Minute
	case "health":
		timeout = 8 * time.Second
	case "about":
		timeout = 2 * time.Second
	case "check_update":
		timeout = 22 * time.Second
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()

	localOnly := strings.HasPrefix(op, "store_")
	if !localOnly && (strings.HasPrefix(op, "transfer_") || op == "library") {
		var ta struct {
			Kind string `json:"kind"`
			ID   string `json:"id"`
			Text string `json:"text"`
			Q    string `json:"q"`
		}
		if len(raw) > 0 {
			_ = json.Unmarshal(raw, &ta)
		}
		kind := strings.TrimSpace(ta.Kind)
		if op == "transfer_import" || op == "library" {
			t := strings.TrimSpace(ta.Text)
			if op == "library" {
				t = strings.TrimSpace(ta.Q)
			}
			if strings.HasPrefix(strings.ToLower(t), "muziko://") {
				if u, err := url.Parse(t); err == nil {
					if qk := strings.TrimSpace(u.Query().Get("kind")); qk != "" {
						kind = qk
					} else if kind == "" {
						kind = "user"
					}
				}
			}
		}
		if strings.EqualFold(kind, "user") || (op == "transfer_poll" && h.svc.HasTransferSession(ta.ID)) {
			localOnly = true
		}
	}

	cfg, cli := h.getRemote()
	if !localOnly && cfg.BaseURL != "" {
		if op == "about" && h.svc.UserStore != nil {
			fav, pl, hist := h.svc.UserStore.Counts()
			raw = patchJSONObject(raw, func(m map[string]any) {
				m["fav"], m["pl"], m["hist"] = fav, pl, hist
			})
		}
		if op == "check_update" {
			raw = patchJSONObject(raw, func(m map[string]any) {
				if v, _ := m["clientVersion"].(string); strings.TrimSpace(v) == "" {
					m["clientVersion"] = config.Version
				}
			})
		}
		callerParseOnly := false
		if op == "transfer_import" && len(raw) > 0 {
			var a struct {
				ParseOnly bool `json:"parseOnly"`
			}
			if json.Unmarshal(raw, &a) == nil {
				callerParseOnly = a.ParseOnly
			}
			if !callerParseOnly {
				raw = patchJSONObject(raw, func(m map[string]any) {
					m["parseOnly"] = true
				})
			}
		}
		out, err := service.InvokeRemote(ctx, cfg, cli, op, raw, h.wrapProxyURL)
		if op == "health" && err != nil {
			return service.OfflineRemoteHealth(cfg, err), nil
		}
		if op == "check_update" && err != nil {
			msg := err.Error()
			if strings.Contains(msg, "unknown op") || strings.Contains(msg, "版本过旧") || strings.Contains(msg, "outdated") {
				if localOut, localErr := h.svc.Invoke(ctx, op, raw, service.InvokeOptions{StartedAt: h.started}); localErr == nil {
					return patchJSONObject(localOut, func(m map[string]any) {
						m["serverCurrentVersion"], m["serverHasUpdate"] = "", false
					}), nil
				}
			}
		}
		if err == nil {
			switch op {
			case "health", "sources":
				out = service.InjectRemoteHealth(out, cfg)
			case "library", "transfer_poll", "transfer_import":
				out, err = h.syncRemoteUserStore(op, out, cfg, callerParseOnly)
			}
		}
		return out, err
	}

	return h.svc.Invoke(ctx, op, raw, service.InvokeOptions{
		StartedAt:    h.started,
		ReadOnly:     op == "transfer_start" && cfg.BaseURL != "",
		WrapProxyURL: h.wrapProxyURL,
	})
}
