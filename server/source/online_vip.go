package source

import (
	"context"
	"strings"
	"time"
)

// VIPInfo 描述一个音源会员的公开资料与权益状态（不含 Cookie）。
type VIPInfo struct {
	Nickname string `json:"nickname,omitempty"`
	Avatar   string `json:"avatar,omitempty"`
	UserID   string `json:"userId,omitempty"`
	VIPType  int    `json:"vipType,omitempty"`
	VIPLabel string `json:"vipLabel,omitempty"`
}

// NormalizeCookieKeys 从纯值、整段 Cookie 或浏览器 Copy as cURL 文本中提取指定必需键。
func NormalizeCookieKeys(keys []string, raw string) string {
	cookie := strings.TrimSpace(raw)
	if cookie == "" {
		return ""
	}
	if len(keys) == 0 {
		return cookie
	}
	pairs := parseCookiePairs(cookie)
	out := make([]string, 0, len(keys))
	for _, key := range keys {
		if v := pairs[strings.ToLower(key)]; v != "" {
			out = append(out, key+"="+v)
		}
	}
	if len(out) > 0 {
		return strings.Join(out, "; ")
	}
	// 仅在输入为不含分隔符/空白的单个纯值时，按平台首个必需键补齐；其余不含必需键的文本一律视为无效。
	clean := strings.Map(func(r rune) rune {
		if r == '\r' || r == '\n' {
			return -1
		}
		return r
	}, cookie)
	if clean != "" && !strings.ContainsAny(clean, "=; \t") {
		return keys[0] + "=" + clean
	}
	return ""
}

// parseCookiePairs 宽松解析 k=v 对，兼容 `a=b; c=d`、多行 Cookie 与含引号的 cURL 文本。
func parseCookiePairs(raw string) map[string]string {
	out := make(map[string]string, 8)
	i := 0
	for i < len(raw) {
		for i < len(raw) && !isCookieKeyByte(raw[i]) {
			i++
		}
		start := i
		for i < len(raw) && isCookieKeyByte(raw[i]) {
			i++
		}
		key := raw[start:i]
		if key == "" || i >= len(raw) || raw[i] != '=' {
			continue
		}
		i++
		j := i
		for j < len(raw) && raw[j] != ';' && raw[j] != '"' && raw[j] != '\'' && raw[j] != ' ' && raw[j] != '\t' && raw[j] != '\r' && raw[j] != '\n' {
			j++
		}
		if j > i {
			out[strings.ToLower(key)] = raw[i:j]
		}
		i = j
	}
	// 兼容酷狗复合 Cookie KuGoo=KugooID=...&t=...，自动拆出 userid 与 token
	if kg := out["kugoo"]; kg != "" && (out["userid"] == "" || out["token"] == "") {
		for _, part := range strings.Split(kg, "&") {
			k, v, ok := strings.Cut(part, "=")
			if !ok || v == "" {
				continue
			}
			switch strings.ToLower(strings.TrimSpace(k)) {
			case "kugooid", "userid":
				if out["userid"] == "" {
					out["userid"] = strings.TrimSpace(v)
				}
			case "t", "token":
				if out["token"] == "" {
					out["token"] = strings.TrimSpace(v)
				}
			}
		}
	}
	return out
}

func isCookieKeyByte(b byte) bool {
	return b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b >= '0' && b <= '9' || b == '_' || b == '-' || b == '.'
}

// HasRequiredCookieKeys 校验 Cookie 是否满足 login.need 声明的全部必需键（支持 "a|b" 或语法）。
func HasRequiredCookieKeys(need []string, cookie string) bool {
	if len(need) == 0 {
		return strings.TrimSpace(cookie) != ""
	}
	pairs := parseCookiePairs(cookie)
	for _, expr := range need {
		ok := false
		for _, part := range strings.Split(expr, "|") {
			if k := strings.ToLower(strings.TrimSpace(part)); k != "" && pairs[k] != "" {
				ok = true
				break
			}
		}
		if !ok {
			return false
		}
	}
	return true
}

// NormalizeCookie 按已注册音源的必需 Cookie 键规范化输入文本，不满足 login.need 时返回空串。
func (r *OnlineRegistry) NormalizeCookie(platform, raw string) string {
	if p, ok := r.Get(platform); ok {
		norm := NormalizeCookieKeys(p.CookieKeys(), raw)
		if !HasRequiredCookieKeys(p.CookieNeed(), norm) {
			return ""
		}
		return norm
	}
	return raw
}

// CanLogin 返回指定音源是否已注册且支持账号 Cookie 授权。
func (r *OnlineRegistry) CanLogin(platform string) bool {
	p, ok := r.Get(platform)
	return ok && p.CanLogin()
}

// SetVIPCookie 将 Cookie 写入支持会员的音源；未启用的音源静默跳过。
func (r *OnlineRegistry) SetVIPCookie(platform, cookie string) bool {
	p, ok := r.Get(platform)
	if !ok {
		return false
	}
	p.SetCookie(cookie)
	return true
}

// VerifyVIPCookie 使用候选 Cookie 探活指定音源会员资料，不修改当前生效凭据。
func (r *OnlineRegistry) VerifyVIPCookie(ctx context.Context, platform, cookie string) (VIPInfo, error) {
	p, ok := r.Get(platform)
	if !ok {
		return VIPInfo{}, ErrNotFound
	}
	return p.ProfileWithCookie(ctx, cookie)
}

// RecordVIPResult 更新指定音源的会员令牌观测状态。
func (r *OnlineRegistry) RecordVIPResult(platform string, ok bool, reason string) {
	if p, exists := r.Get(platform); exists {
		p.RecordTokenResult(ok, reason)
	}
}

// VIPStatus 返回指定音源的令牌观测状态。
func (r *OnlineRegistry) VIPStatus(platform string) (VIPStatus, bool) {
	p, ok := r.Get(platform)
	if !ok {
		return VIPStatus{}, false
	}
	return p.VIPStatus(), true
}

// HasVIPCookie 返回指定音源是否已配置会话 Cookie。
func (r *OnlineRegistry) HasVIPCookie(platform string) bool {
	p, ok := r.Get(platform)
	return ok && p.HasCookie()
}

// HasVIPProfile 返回指定音源是否配置了资料探活接口（ops.profile）。
func (r *OnlineRegistry) HasVIPProfile(platform string) bool {
	p, ok := r.Get(platform)
	return ok && p.HasProfile()
}

// HasVIPRefresh 返回指定音源是否配置了声明式凭据续期规则（login.refresh）。
func (r *OnlineRegistry) HasVIPRefresh(platform string) bool {
	p, ok := r.Get(platform)
	return ok && p.HasRefresh()
}

// CanRefreshVIP 返回指定音源是否配置了续期规则且当前 Cookie 满足刷新所需键。
func (r *OnlineRegistry) CanRefreshVIP(platform string) bool {
	p, ok := r.Get(platform)
	return ok && p.CanRefresh()
}

// VIPRefreshInterval 返回指定音源的凭据刷新周期（未配置时默认 12 小时）。
func (r *OnlineRegistry) VIPRefreshInterval(platform string) time.Duration {
	if p, ok := r.Get(platform); ok {
		return p.RefreshInterval()
	}
	return defaultRefreshInterval
}

// RefreshVIP 按声明式规则续期指定音源的会员 Cookie，返回更新后的完整 Cookie（缺少刷新凭据跳过时返回空串）。
func (r *OnlineRegistry) RefreshVIP(ctx context.Context, platform string) (string, error) {
	p, ok := r.Get(platform)
	if !ok {
		return "", ErrNotFound
	}
	return p.RefreshCookie(ctx)
}

// ProbeVIP 使用当前已生效 Cookie 探活指定音源并实时更新 tokenState。
func (r *OnlineRegistry) ProbeVIP(ctx context.Context, platform string) (VIPInfo, error) {
	p, ok := r.Get(platform)
	if !ok {
		return VIPInfo{}, ErrNotFound
	}
	return p.Profile(ctx)
}

// VIPCapabilities 返回支持会话 Cookie 的已注册音源列表。
func (r *OnlineRegistry) VIPCapabilities() []string {
	r.mu.RLock()
	defer r.mu.RUnlock()
	out := make([]string, 0, len(r.order))
	for _, name := range r.order {
		if p, ok := r.providers[name]; ok && p.CanLogin() {
			out = append(out, name)
		}
	}
	return out
}
