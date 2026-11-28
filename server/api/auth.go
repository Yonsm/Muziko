package api

import (
	"crypto/subtle"
	"net/http"
	"net/url"
	"strings"

	"muziko/config"
)

type authUserCtxKey struct{}

func authUser(r *http.Request) string {
	u, _ := r.Context().Value(authUserCtxKey{}).(string)
	return u
}

func requireMainUser(w http.ResponseWriter, r *http.Request, msg string) bool {
	if authUser(r) != "" {
		writeJSONError(w, http.StatusForbidden, msg)
		return false
	}
	return true
}

func matchPass(got, want string) bool {
	return subtle.ConstantTimeCompare([]byte(got), []byte(want)) == 1
}

func matchUserPage(p string, users map[string]string) (string, bool) {
	if p == "/" || p == "/index.htm" {
		return "", true
	}
	name := strings.Trim(p, "/")
	_, ok := users[name]
	return name, name != "" && !strings.Contains(name, "/") && ok
}

func (s *Handler) checkAuth(r *http.Request, users map[string]string, pageUser string, isPage bool) (string, bool) {
	if first, _, _ := strings.Cut(r.URL.RawQuery, "&"); isPage && first != "" && !strings.Contains(first, "=") {
		pass, _ := url.QueryUnescape(first)
		if want, ok := users[pageUser]; ok && matchPass(pass, want) {
			return pageUser, true
		}
	}
	if user, pass, ok := r.BasicAuth(); ok {
		if want, exists := users[user]; exists && matchPass(pass, want) {
			return user, true
		}
	}
	if q := r.URL.Query().Get("auth"); q != "" {
		u, p, ok := strings.Cut(q, ":")
		if !ok {
			u, p = "", q
		}
		if want, exists := users[u]; exists && matchPass(p, want) {
			return u, true
		}
	}
	return "", false
}

func (s *Handler) users() map[string]string {
	s.authMu.RLock()
	if s.authRaw == s.cfg.Token {
		u := s.authUsers
		s.authMu.RUnlock()
		return u
	}
	s.authMu.RUnlock()
	u := config.ParseUsers(s.cfg.Token)
	s.authMu.Lock()
	s.authRaw, s.authUsers = s.cfg.Token, u
	s.authMu.Unlock()
	return u
}

func isPublicPWAAsset(p string) bool {
	switch p {
	case "/manifest.webmanifest", "/sw.js", "/icon.svg", "/apple-touch-icon.png", "/icon-180.png", "/icon-512.png":
		return true
	default:
		return false
	}
}
