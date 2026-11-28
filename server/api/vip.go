package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"

	"muziko/config"
	"muziko/service"
)

// handleVIPs 返回全部音源的实时会员状态（脱敏视图来自内存与 muziko.vip）。
func (s *Handler) handleVIPs(w http.ResponseWriter, r *http.Request) {
	var active []string
	if s.svc.Providers != nil {
		active = s.svc.Providers.VIPCapabilities()
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"list":   s.svc.VIPList(),
		"active": active,
	})
}

func (s *Handler) userDataFile(r *http.Request) string {
	u := filepath.Base(authUser(r))
	if u == "" || u == "." || u == "/" || s.cfg.DataFile == "" {
		return s.cfg.DataFile
	}
	return filepath.Join(filepath.Dir(s.cfg.DataFile), u+".muziko.json")
}

// handleUserData 低频整文件读写当前用户的 muziko.json（会员凭据独立收口于 muziko.vip）。
func (s *Handler) handleUserData(w http.ResponseWriter, r *http.Request) {
	dataFile := s.userDataFile(r)
	switch r.Method {
	case http.MethodGet:
		raw, err := readUserDataFile(dataFile)
		if err != nil {
			storageFailed(w, err)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		if len(raw) == 0 {
			w.Header().Set("X-Muziko-Empty", "1")
			writeRawJSON(w, http.StatusOK, []byte("{}"))
			return
		}
		writeRawJSON(w, http.StatusOK, raw)
	case http.MethodPut, http.MethodPost:
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 8<<20))
		if err != nil {
			writeJSONError(w, http.StatusBadRequest, "读取请求体失败")
			return
		}
		if storageFailed(w, writeUserDataFile(dataFile, body)) {
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"status": "ok"})
	}
}

// handleVIPPlatform 处理 /api/vip/{platform} 的保存与清除（仅主用户可管理）。
func (s *Handler) handleVIPPlatform(w http.ResponseWriter, r *http.Request) {
	if !requireMainUser(w, r, "仅主用户可管理会员凭据") {
		return
	}
	platform := r.PathValue("platform")
	switch r.Method {
	case http.MethodPost:
		var req struct {
			Cookie   string `json:"cookie"`
			Nickname string `json:"nickname"`
		}
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 32<<10)).Decode(&req); err != nil {
			writeJSONError(w, http.StatusBadRequest, "无效的请求体")
			return
		}
		cookie := s.svc.Providers.NormalizeCookie(platform, req.Cookie)
		if cookie == "" {
			writeJSONError(w, http.StatusBadRequest, "Cookie 不能为空")
			return
		}
		if !s.svc.Providers.CanLogin(platform) {
			writeJSONError(w, http.StatusBadRequest, "该音源暂不支持会员授权")
			return
		}
		if _, err := s.svc.SaveVIP(r.Context(), platform, cookie, req.Nickname); err != nil {
			storageFailed(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"status": "ok", "vip": s.svc.VIPStatusOf(platform), "list": s.svc.VIPList()})
	case http.MethodDelete:
		if err := s.svc.DeleteVIP(platform); err != nil {
			storageFailed(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"status": "ok", "vip": s.svc.VIPStatusOf(platform), "list": s.svc.VIPList()})
	}
}

// handleVIPQRStart 处理 POST /api/vip/{platform}/qr（创建声明式扫码会话，仅主用户可用）。
func (s *Handler) handleVIPQRStart(w http.ResponseWriter, r *http.Request) {
	if !requireMainUser(w, r, "仅主用户可管理会员凭据") {
		return
	}
	platform := r.PathValue("platform")
	res, err := s.svc.StartVIPQR(r.Context(), platform)
	if err != nil {
		writeJSONError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, res)
}

// handleVIPQRPoll 处理 GET /api/vip/{platform}/qr/{id}（轮询扫码状态并在确认后自动保存凭据）。
func (s *Handler) handleVIPQRPoll(w http.ResponseWriter, r *http.Request) {
	if !requireMainUser(w, r, "仅主用户可管理会员凭据") {
		return
	}
	platform := r.PathValue("platform")
	id := r.PathValue("id")
	res, err := s.svc.PollVIPQR(r.Context(), platform, id)
	if err != nil {
		writeJSONError(w, http.StatusBadRequest, err.Error())
		return
	}
	out := map[string]any{"status": res.Status, "message": res.Message}
	if res.Status == "ok" {
		out["vip"] = s.svc.VIPStatusOf(platform)
		out["list"] = s.svc.VIPList()
	}
	writeJSON(w, http.StatusOK, out)
}

func readUserDataFile(path string) ([]byte, error) {
	if path == "" {
		return nil, nil
	}
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	return b, err
}

func writeUserDataFile(path string, raw []byte) error {
	if path == "" {
		return service.ErrInvalidInput
	}
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || trimmed[0] != '{' || !json.Valid(trimmed) {
		return service.ErrInvalidInput
	}
	return config.WriteFileAtomic(path, trimmed, 0o600)
}
