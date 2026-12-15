package api

import (
	"crypto/subtle"
	"net/http"
	"strings"

	"muziko/config"
	"muziko/service"
)

type authState struct {
	token   string
	isAdmin bool
}

type authCtxKey struct{}

func getAuth(r *http.Request) authState {
	if a, ok := r.Context().Value(authCtxKey{}).(authState); ok {
		return a
	}
	return authState{isAdmin: true}
}

func authToken(r *http.Request) string { return getAuth(r).token }

func isAdmin(r *http.Request) bool { return getAuth(r).isAdmin }

func (s *Handler) tokens() []string {
	s.authMu.RLock()
	if s.authRaw == s.cfg.Token {
		t := s.authTokens
		s.authMu.RUnlock()
		return t
	}
	s.authMu.RUnlock()
	t := config.ParseTokens(s.cfg.Token)
	s.authMu.Lock()
	s.authRaw, s.authTokens = s.cfg.Token, t
	s.authMu.Unlock()
	return t
}

// matchPathToken 校验并剥离路径首段 /<token>；第 1 个配置的令牌为 admin，其余为只读成员。
func matchPathToken(p string, tokens []string) (tok string, admin bool, rest string, ok bool) {
	trimmed := strings.TrimPrefix(p, "/")
	seg, tail, hasSlash := strings.Cut(trimmed, "/")
	if seg == "" {
		return "", false, "", false
	}
	matchedIdx := -1
	for i, want := range tokens {
		if subtle.ConstantTimeCompare([]byte(seg), []byte(want)) == 1 {
			matchedIdx = i
		}
	}
	if matchedIdx < 0 {
		return "", false, "", false
	}
	if hasSlash {
		rest = "/" + tail
	} else {
		rest = "/"
	}
	return seg, matchedIdx == 0, rest, true
}

// isPublicStaticAsset 放行不含敏感数据的 PWA 图标与 Service Worker 脚本（manifest 走 /<token>/manifest.webmanifest）。
func isPublicStaticAsset(p string) bool {
	if strings.HasPrefix(p, "/t/") {
		return true
	}
	switch p {
	case "/sw.js", "/icon.svg", "/apple-touch-icon.png", "/icon-180.png", "/icon-512.png":
		return true
	default:
		return false
	}
}

// writeTokenGateHTML 为浏览器页面导航返回极简 401 访问令牌输入页（无 Cookie/无 Basic 弹窗），提交后直接跳转 /<token>。
func writeTokenGateHTML(w http.ResponseWriter, acceptLang string, invalid bool) {
	isZh := service.NormalizeLang(acceptLang) == "zh"
	htmlLang, title, placeholder, btnText, invalidMsg := "zh-CN", "众乐乐", "请输入访问令牌", "进入", "访问令牌无效，请重新输入"
	if !isZh {
		htmlLang, title, placeholder, btnText, invalidMsg = "en", "Muziko", "Enter access token", "Enter", "Invalid access token, please try again"
	}
	msg := ""
	if invalid {
		msg = `<p style="color:#fa233b;margin:0 0 12px;font-size:13px">` + invalidMsg + `</p>`
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Vary", "Accept-Language")
	w.WriteHeader(http.StatusUnauthorized)
	_, _ = w.Write([]byte(`<!doctype html><html lang="` + htmlLang + `"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>` + title + `</title>` +
		`<style>:root{color-scheme:light dark}body{margin:0;min-height:100vh;display:grid;place-items:center;font:15px/1.5 system-ui,-apple-system,sans-serif;background:#f5f5f7;color:#1d1d1f}@media(prefers-color-scheme:dark){body{background:#111;color:#f5f5f7}input{background:#1c1c1e;color:#fff;border-color:#333}}form{width:min(320px,86vw);text-align:center}input{width:100%;box-sizing:border-box;padding:12px 14px;border:1px solid #d2d2d7;border-radius:12px;font:inherit;outline:none}button{margin-top:12px;width:100%;padding:11px;border:0;border-radius:12px;background:#fa233b;color:#fff;font:600 15px system-ui,sans-serif;cursor:pointer}</style>` +
		`<form onsubmit="event.preventDefault();var t=this.t.value.trim();if(t)location.href='/'+encodeURIComponent(t)">` +
		`<h2 style="margin:0 0 14px;font-weight:600">` + title + `</h2>` + msg +
		`<input name="t" type="password" placeholder="` + placeholder + `" autofocus autocomplete="current-password" required>` +
		`<button type="submit">` + btnText + `</button></form></html>`))
}
