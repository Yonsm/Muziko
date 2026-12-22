package service

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"muziko/config"
	"muziko/source"
)

// VIP 描述单个在线音乐平台的会员凭据（统一持久化于单例文件 muziko.vip）。
type VIP struct {
	Platform  string `json:"platform"`
	Cookie    string `json:"cookie"`
	UserID    int64  `json:"userId,omitempty"`
	Nickname  string `json:"nickname,omitempty"`
	Avatar    string `json:"avatar,omitempty"`
	VIPType   int    `json:"vipType,omitempty"`
	VIPLabel  string `json:"vipLabel,omitempty"`
	UpdatedAt int64  `json:"updatedAt"`
}

// VIPStatus 是基于在线源实时状态与 muziko.vip 元数据生成的视图（只读模式由调用方置空 Cookie）。
type VIPStatus struct {
	Platform    string `json:"platform"`
	LoggedIn    bool   `json:"loggedIn"`
	Cookie      string `json:"cookie,omitempty"`
	Nickname    string `json:"nickname,omitempty"`
	Avatar      string `json:"avatar,omitempty"`
	VIPLabel    string `json:"vipLabel,omitempty"`
	TokenState  string `json:"tokenState,omitempty"`
	TokenSource string `json:"tokenSource,omitempty"`
	TokenReason string `json:"tokenReason,omitempty"`
	CheckedAt   int64  `json:"checkedAt,omitempty"`
}

// VIPStatusOf 返回单个在线源当前的实时会员状态（合并 muziko.vip 中的脱敏元数据）。
func (s *Service) VIPStatusOf(platform string) VIPStatus {
	if s.Providers == nil {
		return VIPStatus{Platform: platform, TokenState: "none"}
	}
	loggedIn := s.Providers.HasVIPCookie(platform)
	st := VIPStatus{Platform: platform, LoggedIn: loggedIn, TokenState: "none"}
	if loggedIn {
		st.TokenSource = "saved"
		st.TokenState = "untested"
		s.vipMu.Lock()
		if meta, ok := s.vipMeta[platform]; ok {
			st.Cookie = meta.Cookie
			st.Nickname = meta.Nickname
			st.Avatar = meta.Avatar
			st.VIPLabel = meta.VIPLabel
		}
		s.vipMu.Unlock()
		if ps, ok := s.Providers.VIPStatus(platform); ok && ps.State != "" {
			st.TokenState = ps.State
			st.TokenReason = ps.Reason
			st.CheckedAt = ps.CheckedAt
		}
	}
	return st
}

// VIPList 返回支持会话 Cookie 的音源实时会员状态。
func (s *Service) VIPList() []VIPStatus {
	if s.Providers == nil {
		return []VIPStatus{}
	}
	platforms := s.Providers.VIPCapabilities()
	out := make([]VIPStatus, 0, len(platforms))
	for _, p := range platforms {
		out = append(out, s.VIPStatusOf(p))
	}
	return out
}

// VerifyUntestedVIPs 仅探活仍处于 untested 状态且支持 ops.profile 的已登录平台。
func (s *Service) VerifyUntestedVIPs(ctx context.Context, platforms ...string) {
	s.VerifyVIPs(ctx, 0, platforms...)
}

// VerifyVIPs 并发探活与按需续期已登录平台（staleAfter > 0 时额外复检 invalid 与距上次校验超过该时长的平台；同平台单飞复用）。
func (s *Service) VerifyVIPs(ctx context.Context, staleAfter time.Duration, platforms ...string) {
	if s == nil || s.Providers == nil {
		return
	}
	if len(platforms) == 0 {
		platforms = s.Providers.VIPCapabilities()
	}
	var waitChs []chan struct{}
	type probeJob struct {
		plat        string
		origCookie  string
		needRefresh bool
		done        chan struct{}
	}
	var jobs []probeJob
	now := time.Now()
	s.vipMu.Lock()
	if s.vipProbing == nil {
		s.vipProbing = make(map[string]chan struct{})
	}
	for _, plat := range platforms {
		hasProfile := s.Providers.HasVIPProfile(plat)
		hasRefresh := s.Providers.CanRefreshVIP(plat)
		if plat == "" || !s.Providers.HasVIPCookie(plat) || (!hasProfile && !hasRefresh) {
			continue
		}
		meta, hasMeta := s.vipMeta[plat]
		needRefresh := hasRefresh && hasMeta && (meta.UpdatedAt == 0 || now.Sub(time.Unix(meta.UpdatedAt, 0)) >= s.Providers.VIPRefreshInterval(plat))
		needProfile := false
		if ps, ok := s.Providers.VIPStatus(plat); ok {
			if hasRefresh && hasMeta && ps.State == "invalid" {
				needRefresh = true
			}
			age := now.Sub(time.Unix(ps.CheckedAt, 0))
			needProfile = hasProfile && (ps.State == "untested" || (staleAfter > 0 && (ps.CheckedAt == 0 || age >= staleAfter || (ps.State == "invalid" && age >= 30*time.Second))))
		}
		if !needProfile && !needRefresh {
			continue
		}
		if ch, busy := s.vipProbing[plat]; busy {
			waitChs = append(waitChs, ch)
			continue
		}
		if failAt, ok := s.vipProbeFail[plat]; ok && now.Sub(failAt) < time.Minute {
			continue
		}
		ch := make(chan struct{})
		s.vipProbing[plat] = ch
		waitChs = append(waitChs, ch)
		jobs = append(jobs, probeJob{plat: plat, origCookie: meta.Cookie, needRefresh: needRefresh, done: ch})
	}
	s.vipMu.Unlock()
	markFail := func(plat, origCookie string) {
		s.vipMu.Lock()
		if meta, ok := s.vipMeta[plat]; ok && meta.Cookie == origCookie {
			if s.vipProbeFail == nil {
				s.vipProbeFail = make(map[string]time.Time)
			}
			s.vipProbeFail[plat] = time.Now()
		}
		s.vipMu.Unlock()
	}
	applyRefreshed := func(plat, origCookie, newCookie string, hasProfile bool) string {
		s.vipMu.Lock()
		defer s.vipMu.Unlock()
		meta, ok := s.vipMeta[plat]
		if !ok || meta.Cookie != origCookie {
			return origCookie
		}
		meta.Cookie = newCookie
		meta.UpdatedAt = time.Now().Unix()
		s.vipMeta[plat] = meta
		s.Providers.SetVIPCookie(plat, newCookie)
		if !hasProfile {
			s.Providers.RecordVIPResult(plat, true, "")
		}
		s.invalidateVIPCache(plat)
		delete(s.vipProbeFail, plat)
		_ = saveVIPFile(s.Cfg.DataFile, s.vipMeta)
		return newCookie
	}
	for _, job := range jobs {
		go func(j probeJob) {
			defer func() {
				s.vipMu.Lock()
				delete(s.vipProbing, j.plat)
				s.vipMu.Unlock()
				close(j.done)
			}()
			pCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			hasProfile := s.Providers.HasVIPProfile(j.plat)
			hasRefresh := s.Providers.CanRefreshVIP(j.plat)
			refreshed, refreshFailed := false, false
			if j.needRefresh {
				refreshed = true
				if newCookie, refErr := s.Providers.RefreshVIP(pCtx, j.plat); refErr == nil && newCookie != "" {
					j.origCookie = applyRefreshed(j.plat, j.origCookie, newCookie, hasProfile)
				} else if refErr != nil {
					refreshFailed = true
					if !hasProfile {
						markFail(j.plat, j.origCookie)
						return
					}
				}
			}
			if !hasProfile {
				return
			}
			info, err := s.Providers.ProbeVIP(pCtx, j.plat)
			if errors.Is(err, source.ErrVIPRequired) && !refreshed && hasRefresh {
				if newCookie, refErr := s.Providers.RefreshVIP(pCtx, j.plat); refErr == nil && newCookie != "" {
					j.origCookie = applyRefreshed(j.plat, j.origCookie, newCookie, true)
					info, err = s.Providers.ProbeVIP(pCtx, j.plat)
				}
			}
			if err != nil {
				markFail(j.plat, j.origCookie)
				return
			}
			s.vipMu.Lock()
			if meta, ok := s.vipMeta[j.plat]; ok && meta.Cookie == j.origCookie {
				if refreshFailed {
					if s.vipProbeFail == nil {
						s.vipProbeFail = make(map[string]time.Time)
					}
					s.vipProbeFail[j.plat] = time.Now()
				} else {
					delete(s.vipProbeFail, j.plat)
				}
				changed := false
				setStr := func(dst *string, val string) {
					if val != "" && *dst != val {
						*dst, changed = val, true
					}
				}
				setStr(&meta.Nickname, info.Nickname)
				setStr(&meta.Avatar, info.Avatar)
				setStr(&meta.VIPLabel, info.VIPLabel)
				if info.VIPType != 0 && meta.VIPType != info.VIPType {
					meta.VIPType, changed = info.VIPType, true
				}
				if uid, parseErr := strconv.ParseInt(info.UserID, 10, 64); parseErr == nil && uid > 0 && meta.UserID != uid {
					meta.UserID, changed = uid, true
				}
				if changed {
					s.vipMeta[j.plat] = meta
					_ = saveVIPFile(s.Cfg.DataFile, s.vipMeta)
				}
			}
			s.vipMu.Unlock()
		}(job)
	}
	for _, ch := range waitChs {
		select {
		case <-ch:
		case <-ctx.Done():
			return
		}
	}
}

// maybeRefreshVIPAsync 在播放取链时惰性检查凭据是否超过刷新周期，超时则后台单飞续期，不阻塞播放。
func (s *Service) maybeRefreshVIPAsync(platform string) {
	if s == nil || s.Providers == nil || platform == "" || !s.Providers.CanRefreshVIP(platform) || !s.Providers.HasVIPCookie(platform) {
		return
	}
	s.vipMu.Lock()
	meta, ok := s.vipMeta[platform]
	_, busy := s.vipProbing[platform]
	failAt, failed := s.vipProbeFail[platform]
	s.vipMu.Unlock()
	if !ok || busy || (failed && time.Since(failAt) < time.Minute) {
		return
	}
	if meta.UpdatedAt > 0 && time.Since(time.Unix(meta.UpdatedAt, 0)) < s.Providers.VIPRefreshInterval(platform) {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
		defer cancel()
		s.VerifyVIPs(ctx, 0, platform)
	}()
}

// VerifyUntestedVIPsAsync 在后台异步探活未验证的平台账号，不阻塞启动或热重载。
func (s *Service) VerifyUntestedVIPsAsync(platforms ...string) {
	if s == nil || s.Providers == nil {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		s.VerifyUntestedVIPs(ctx, platforms...)
	}()
}

func (s *Service) invalidateVIPCache(platform string) {
	if s.Cache == nil {
		return
	}
	s.Cache.DeletePrefix("url:" + platform + ":")
	s.Cache.DeletePrefix("search:")
	s.Cache.DeletePrefix("board:")
	s.Cache.DeletePrefix("pl:")
	s.Cache.DeletePrefix("pldetail:" + platform + ":")
}

// SaveVIP 先探活校验再将规整后的 Cookie 热更新到在线源，并增量持久化到单例 muziko.vip。
func (s *Service) SaveVIP(ctx context.Context, platform, cookie, nickname string) (VIP, error) {
	if s.Providers == nil {
		return VIP{}, errors.New("在线音乐功能已关闭")
	}
	cookie = s.Providers.NormalizeCookie(platform, cookie)
	if platform == "" || cookie == "" {
		return VIP{}, errors.New("凭据格式无效，请粘贴对应平台的完整 Cookie 或 Copy as cURL")
	}
	pCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	info, verifyErr := s.Providers.VerifyVIPCookie(pCtx, platform, cookie)
	if errors.Is(verifyErr, source.ErrVIPRequired) {
		return VIP{}, errors.New("凭据无效或已过期，请重新获取后再试")
	}
	s.Providers.SetVIPCookie(platform, cookie)
	s.invalidateVIPCache(platform)
	vip := VIP{Platform: platform, Cookie: cookie, Nickname: nickname, UpdatedAt: time.Now().Unix()}
	if verifyErr == nil {
		if info.Nickname != "" {
			vip.Nickname = info.Nickname
		}
		vip.Avatar = info.Avatar
		vip.VIPLabel = info.VIPLabel
		vip.VIPType = info.VIPType
		if info.UserID != "" {
			s.Providers.SetVIPUserID(platform, info.UserID)
			if uid, err := strconv.ParseInt(info.UserID, 10, 64); err == nil {
				vip.UserID = uid
			}
		}
		s.Providers.RecordVIPResult(platform, true, "")
	}
	s.vipMu.Lock()
	if s.vipMeta == nil {
		s.vipMeta = make(map[string]VIP)
	}
	s.vipMeta[platform] = vip
	delete(s.vipProbeFail, platform)
	saveErr := saveVIPFile(s.Cfg.DataFile, s.vipMeta)
	s.vipMu.Unlock()
	return vip, saveErr
}

// DeleteVIP 清除在线源中的平台 Cookie 并同步更新 muziko.vip。
func (s *Service) DeleteVIP(platform string) error {
	if s.Providers != nil {
		s.Providers.SetVIPCookie(platform, "")
	}
	s.invalidateVIPCache(platform)
	var saveErr error
	s.vipMu.Lock()
	delete(s.vipProbeFail, platform)
	if _, ok := s.vipMeta[platform]; ok {
		delete(s.vipMeta, platform)
		saveErr = saveVIPFile(s.Cfg.DataFile, s.vipMeta)
	}
	s.vipMu.Unlock()
	return saveErr
}

// ImportVIPs 批量合并导入会员凭据，立即热更新在线源、清缓存并原子落盘 muziko.vip。
func (s *Service) ImportVIPs(vips map[string]VIP) error {
	if len(vips) == 0 {
		return nil
	}
	now := time.Now().Unix()
	var prepared []VIP
	for k, v := range vips {
		plat := cmp.Or(v.Platform, k)
		v.Cookie = strings.TrimSpace(v.Cookie)
		if plat == "" || v.Cookie == "" {
			continue
		}
		if s.Providers != nil {
			if v.Cookie = s.Providers.NormalizeCookie(plat, v.Cookie); v.Cookie == "" {
				continue
			}
			s.Providers.SetVIPCookie(plat, v.Cookie)
			if v.UserID > 0 {
				s.Providers.SetVIPUserID(plat, strconv.FormatInt(v.UserID, 10))
			}
		}
		v.Platform = plat
		if v.UpdatedAt == 0 {
			v.UpdatedAt = now
		}
		s.invalidateVIPCache(plat)
		prepared = append(prepared, v)
	}
	if len(prepared) == 0 {
		return nil
	}
	plats := make([]string, 0, len(prepared))
	s.vipMu.Lock()
	if s.vipMeta == nil {
		s.vipMeta = make(map[string]VIP)
	}
	for _, v := range prepared {
		s.vipMeta[v.Platform] = v
		delete(s.vipProbeFail, v.Platform)
		plats = append(plats, v.Platform)
	}
	err := saveVIPFile(s.Cfg.DataFile, s.vipMeta)
	s.vipMu.Unlock()
	s.VerifyUntestedVIPsAsync(plats...)
	return err
}

// StartVIPQR 为支持声明式扫码的在线源创建扫码会话并返回二维码 PNG。
func (s *Service) StartVIPQR(ctx context.Context, platform string) (*source.QRStartResult, error) {
	if s.Providers == nil {
		return nil, errors.New("在线音源未启用")
	}
	return s.Providers.StartQRLogin(ctx, platform)
}

// PollVIPQR 轮询扫码会话；若已确认登录，自动收口保存凭据并返回最新状态。
func (s *Service) PollVIPQR(ctx context.Context, platform, id string) (*source.QRPollResult, error) {
	if s.Providers == nil {
		return nil, errors.New("在线音源未启用")
	}
	res, err := s.Providers.PollQRLogin(ctx, platform, id)
	if err != nil {
		return nil, err
	}
	if res.Status == "ok" && res.Cookie != "" {
		if _, err := s.SaveVIP(ctx, platform, res.Cookie, ""); err != nil {
			return &source.QRPollResult{Status: "failed", Message: err.Error()}, nil
		}
	}
	return res, nil
}

// VIPFilePath 返回与 DataFile 同目录的单例会员凭据文件路径（muziko.vip）。
func VIPFilePath(dataFile string) string {
	if dataFile == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(dataFile), "muziko.vip")
}

// LoadVIPs 从 muziko.vip 读取全部已保存的平台会员凭据。
func LoadVIPs(dataFile string) map[string]VIP {
	out := make(map[string]VIP)
	p := VIPFilePath(dataFile)
	if p == "" {
		return out
	}
	raw, err := config.ReadFileUTF8(p)
	if err != nil || len(raw) == 0 {
		return out
	}
	var loaded map[string]VIP
	if json.Unmarshal(raw, &loaded) != nil {
		return out
	}
	for plat, vip := range loaded {
		cookie := vip.Cookie
		if plat == "" || cookie == "" {
			continue
		}
		vip.Platform = plat
		vip.Cookie = cookie
		out[plat] = vip
	}
	return out
}

func saveVIPFile(dataFile string, vips map[string]VIP) error {
	p := VIPFilePath(dataFile)
	if p == "" {
		return nil
	}
	if len(vips) == 0 {
		if err := os.Remove(p); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	raw, err := json.Marshal(vips)
	if err != nil {
		return err
	}
	return config.WriteFileAtomic(p, raw, 0o600)
}

