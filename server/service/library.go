package service

import (
	"errors"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"

	"muziko/library"
)

// resolveLibraryPath 将曲库相对路径解析为根目录内的绝对路径与规范化 POSIX 相对路径。
func (s *Service) resolveLibraryPath(rawRel string) (absFull, relSlash string, ok bool) {
	if s.Library == nil || s.LibraryDisabled() || s.Library.Root() == "" {
		return "", "", false
	}
	relSlash = strings.TrimPrefix(path.Clean("/"+rawRel), "/")
	if relSlash == "" || relSlash == "." {
		return "", "", false
	}
	root := s.Library.Root()
	absRoot, err1 := filepath.Abs(root)
	absFull, err2 := filepath.Abs(filepath.Join(root, filepath.FromSlash(relSlash)))
	if err1 != nil || err2 != nil {
		return "", "", false
	}
	rel, err := filepath.Rel(absRoot, absFull)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || filepath.IsAbs(rel) {
		return "", "", false
	}
	return absFull, relSlash, true
}

// ResolveLibraryFile 校验曲库相对路径、音频扩展名与软链接目标，返回可直接打开的真实文件路径。
func (s *Service) ResolveLibraryFile(rawRel string) (string, error) {
	absFull, _, ok := s.resolveLibraryPath(rawRel)
	if !ok {
		return "", ErrForbidden
	}
	if !library.IsSupportedExt(absFull) {
		return "", ErrInvalidInput
	}
	realFull, err := filepath.EvalSymlinks(absFull)
	if err != nil {
		return "", err
	}
	if !library.IsSupportedExt(realFull) {
		return "", ErrInvalidInput
	}
	return realFull, nil
}

// readLocalSidecarLRC 读取本地音频同目录同名 .lrc。
func (s *Service) readLocalSidecarLRC(rawRel string) string {
	absAudio, _, ok := s.resolveLibraryPath(rawRel)
	if !ok {
		return ""
	}
	lrcPath := strings.TrimSuffix(absAudio, filepath.Ext(absAudio)) + ".lrc"
	info, err := os.Stat(lrcPath)
	if err != nil || info.IsDir() || info.Size() > 1<<20 {
		return ""
	}
	b, err := os.ReadFile(lrcPath)
	if err != nil {
		return ""
	}
	return strings.TrimPrefix(string(b), "\ufeff")
}

// NormalizeLocalPicFile 将相对封面地址（/pic?file=...）还原为本地曲库相对路径。
func NormalizeLocalPicFile(raw string) string {
	if strings.HasPrefix(raw, "/") {
		if u, err := url.Parse(raw); err == nil {
			if f := u.Query().Get("file"); f != "" {
				return f
			}
		}
	}
	return raw
}

// LocalPic 提取本地音频的内嵌封面；返回 MIME 与原始字节。
func (s *Service) LocalPic(rawRel string) (string, []byte, error) {
	absFull, relSlash, ok := s.resolveLibraryPath(NormalizeLocalPicFile(rawRel))
	if !ok || !library.IsSupportedExt(relSlash) {
		return "", nil, ErrLocalPicNotFound
	}
	realFull, err := filepath.EvalSymlinks(absFull)
	if err != nil {
		return "", nil, ErrLocalPicNotFound
	}
	key := "localpic:" + relSlash
	if s.Cache != nil {
		if cached, ok := s.Cache.Get(key); ok && len(cached) > 0 {
			if sep := strings.IndexByte(string(cached[:min(64, len(cached))]), '\n'); sep > 0 {
				return string(cached[:sep]), cached[sep+1:], nil
			}
		}
	}
	img, mime, ok := library.ExtractCover(realFull)
	if !ok || len(img) == 0 {
		return "", nil, ErrLocalPicNotFound
	}
	if s.Cache != nil && len(img) <= 512<<10 {
		buf := make([]byte, 0, len(mime)+1+len(img))
		buf = append(buf, mime...)
		buf = append(buf, '\n')
		buf = append(buf, img...)
		s.Cache.Set(key, buf, 2*time.Hour)
	}
	return mime, img, nil
}

// ErrLocalPicNotFound 表示本地曲目没有可用内嵌封面。
var ErrLocalPicNotFound = errors.New("本地封面不存在")

// Local 查询本地曲库分页；直调客户端可能没有在服务启动时扫描。
func (s *Service) Local(offset, limit int, q, dirFilter string, withDirs bool) ([]library.Track, int, time.Time, bool, []string, map[string]int) {
	if s.Library == nil || s.LibraryDisabled() {
		return nil, 0, time.Time{}, false, nil, nil
	}
	if limit > 500 {
		limit = 500
	}
	if !s.Library.Scanned() {
		s.Library.ScanAsync(nil)
	}
	return s.LocalPage(offset, limit, q, dirFilter, withDirs)
}

// LocalPage 查询当前曲库快照，不触发扫描。调用方按各自契约处理参数。
func (s *Service) LocalPage(offset, limit int, q, dirFilter string, withDirs bool) ([]library.Track, int, time.Time, bool, []string, map[string]int) {
	if s.Library == nil || s.LibraryDisabled() {
		return nil, 0, time.Time{}, false, nil, nil
	}
	var match func(library.Track) bool
	if q != "" || dirFilter != "" {
		dirPrefix := dirFilter + "/"
		match = func(t library.Track) bool {
			if dirFilter != "" {
				dir := path.Dir(t.File)
				if dirFilter == "." {
					if dir != "." {
						return false
					}
				} else if dir != dirFilter && !strings.HasPrefix(dir, dirPrefix) {
					return false
				}
			}
			if q == "" {
				return true
			}
			return strings.Contains(strings.ToLower(t.Title+" "+t.Artist+" "+t.Album+" "+t.File), q)
		}
	}
	return s.Library.PageStatus(offset, limit, match, withDirs)
}

// Rescan 触发曲库异步重扫。
func (s *Service) Rescan() bool {
	if s.Library == nil || s.LibraryDisabled() {
		return false
	}
	return s.Library.ScanAsync(nil)
}

// DeleteLocalTrack 删除本地曲库音频文件并清理空父目录。
func (s *Service) DeleteLocalTrack(file string) error {
	if s.Library == nil || s.LibraryDisabled() {
		return ErrLibraryDisabled
	}
	return s.Library.DeleteTrack(file)
}

