package service

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"

	"muziko/library"
	"muziko/netx"
)

func newDownloadHTTPClient() *http.Client {
	cli := netx.SafeProxyHTTPClient(15*time.Second, 32, 0)
	if tr, ok := cli.Transport.(*http.Transport); ok {
		tr.ReadBufferSize = 64 << 10
		tr.MaxIdleConnsPerHost = 8
		tr.DisableCompression = true
	}
	return cli
}

var (
	downloadHTTPClient  = newDownloadHTTPClient()
	ErrLibraryDisabled  = errors.New("本地曲库未启用或未配置目录")
	ErrOnlineDisabled   = errors.New("在线音乐功能已关闭")
	ErrDownloadConflict = errors.New("目标文件已存在，未覆盖；请使用不同的曲目名称")
	ErrDownloadBusy     = errors.New("下载任务已达上限，请稍后再试")
)

const maxDownloadSize int64 = 300 << 20

// DownloadRequest 描述一首要下载入库的在线曲目。
type DownloadRequest struct {
	Source  string `json:"source"`
	RID     string `json:"rid"`
	Quality string `json:"quality"`
	Title   string `json:"title"`
	Artist  string `json:"artist"`
}

// DownloadResult 描述下载结果；曲目已存在时 Skipped 为 true。
type DownloadResult struct {
	File    string `json:"file"`
	Size    int64  `json:"size"`
	Skipped bool   `json:"skipped"`
}

func downloadKey(req DownloadRequest) (title, artist string) {
	artist = library.SafeNameSegment(req.Artist)
	title = library.SafeNameSegment(req.Title)
	if title == "" {
		title = library.SafeNameSegment(req.RID)
	}
	return title, artist
}

// CheckDownloaded 批量检测曲目是否已存在于本地曲库索引（O(1) 内存查表，无网络/磁盘 I/O）。
func (s *Service) CheckDownloaded(items []DownloadRequest) []bool {
	out := make([]bool, len(items))
	if s.Library == nil || s.Cfg.MusicDir == "" {
		return out
	}
	for i, req := range items {
		if title, artist := downloadKey(req); title != "" {
			_, out[i] = s.Library.FindTrack(title, artist)
		}
	}
	return out
}

// Download 取链并下载到曲库，按「歌手 - 歌名」平铺落盘后增量入库；已存在于曲库内存索引时直接跳过。
func (s *Service) Download(ctx context.Context, req DownloadRequest) (DownloadResult, error) {
	if s.Library == nil || s.Cfg.MusicDir == "" {
		return DownloadResult{}, ErrLibraryDisabled
	}
	if s.Providers == nil {
		return DownloadResult{}, ErrOnlineDisabled
	}
	source, rid := req.Source, req.RID
	if source == "" || rid == "" {
		return DownloadResult{}, errors.New("缺少曲目来源")
	}
	title, artist := downloadKey(req)
	if title == "" {
		return DownloadResult{}, errors.New("无法生成文件名")
	}
	if existing, ok := s.Library.FindTrack(title, artist); ok {
		return DownloadResult{File: existing, Skipped: true}, nil
	}
	if s.downloads != nil {
		select {
		case s.downloads <- struct{}{}:
			defer func() { <-s.downloads }()
		default:
			return DownloadResult{}, ErrDownloadBusy
		}
	}
	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	if err := reqCtx.Err(); err != nil {
		return DownloadResult{}, err
	}
	quality := req.Quality
	if quality == "" {
		quality = "320k"
	}
	directURL, err := s.URL(reqCtx, source, rid, quality, req.Title, req.Artist)
	if err != nil && reqCtx.Err() == nil {
		if fresh, ferr := s.URLFresh(reqCtx, source, rid, quality, req.Title, req.Artist); ferr == nil {
			directURL, err = fresh, nil
		}
	}
	if err != nil {
		return DownloadResult{}, err
	}
	if err := reqCtx.Err(); err != nil {
		return DownloadResult{}, err
	}

	rootDir := s.Library.Root()
	if err := os.MkdirAll(rootDir, 0o755); err != nil {
		return DownloadResult{}, fmt.Errorf("创建曲库目录失败: %w", err)
	}

	httpReq, err := http.NewRequestWithContext(reqCtx, http.MethodGet, directURL, nil)
	if err != nil {
		return DownloadResult{}, err
	}
	httpReq.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
	for k, v := range s.PlaybackHeaders(source, directURL) {
		httpReq.Header.Set(k, v)
	}
	httpReq.Header.Set("Accept-Encoding", "identity")
	resp, err := downloadHTTPClient.Do(httpReq)
	if err != nil {
		if errors.Is(err, context.Canceled) || reqCtx.Err() == context.Canceled {
			return DownloadResult{}, errors.New("下载已取消")
		}
		return DownloadResult{}, fmt.Errorf("下载失败: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		switch resp.StatusCode {
		case http.StatusUnauthorized, http.StatusForbidden:
			return DownloadResult{}, fmt.Errorf("该曲目受版权或会员限制，无法下载（HTTP %d）", resp.StatusCode)
		case http.StatusNotFound:
			return DownloadResult{}, fmt.Errorf("曲目文件不存在或已下架（HTTP %d）", resp.StatusCode)
		case http.StatusTooManyRequests:
			return DownloadResult{}, fmt.Errorf("上游请求过于频繁，请稍后重试（HTTP %d）", resp.StatusCode)
		default:
			return DownloadResult{}, fmt.Errorf("上游返回异常状态码 %d", resp.StatusCode)
		}
	}
	if resp.Header.Get("Content-Range") != "" {
		return DownloadResult{}, errors.New("上游返回了部分音频")
	}
	if encoding := resp.Header.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
		return DownloadResult{}, fmt.Errorf("不支持的音频内容编码 (%s)", encoding)
	}
	if resp.ContentLength > maxDownloadSize {
		return DownloadResult{}, errors.New("音频文件超过 300MB 限制")
	}
	if resp.ContentLength < 0 && resp.Close && len(resp.TransferEncoding) == 0 {
		return DownloadResult{}, errors.New("上游响应仅以关闭连接标记结束，无法确认音频完整")
	}
	ctype := strings.ToLower(strings.TrimSpace(strings.Split(resp.Header.Get("Content-Type"), ";")[0]))
	if ctype != "" && !strings.HasPrefix(ctype, "audio/") && !strings.HasPrefix(ctype, "video/") && ctype != "application/octet-stream" && ctype != "application/ogg" && ctype != "application/mp4" {
		return DownloadResult{}, fmt.Errorf("上游返回非音频内容 (%s)", ctype)
	}

	tmp, err := os.CreateTemp(rootDir, ".download-*.part")
	if err != nil {
		return DownloadResult{}, fmt.Errorf("创建临时文件失败: %w", err)
	}
	tmpPath := tmp.Name()
	defer os.Remove(tmpPath)
	defer tmp.Close()

	bw := bufio.NewWriterSize(tmp, 256<<10)
	copyBuf := make([]byte, 128<<10)
	written, err := io.CopyBuffer(bw, io.LimitReader(resp.Body, maxDownloadSize), copyBuf)
	if err != nil {
		if errors.Is(err, context.Canceled) || reqCtx.Err() == context.Canceled {
			return DownloadResult{}, errors.New("下载已取消")
		}
		return DownloadResult{}, fmt.Errorf("下载或写入中断: %w", err)
	}
	if err := bw.Flush(); err != nil {
		return DownloadResult{}, fmt.Errorf("写入缓冲失败: %w", err)
	}
	if written == maxDownloadSize {
		var extra [1]byte
		if _, err := io.ReadFull(resp.Body, extra[:]); err == nil {
			return DownloadResult{}, errors.New("音频文件超过 300MB 限制")
		} else if err != io.EOF {
			return DownloadResult{}, fmt.Errorf("下载中断: %w", err)
		}
	}
	if written == 0 {
		return DownloadResult{}, errors.New("下载内容为空")
	}
	if resp.ContentLength >= 0 && written != resp.ContentLength {
		return DownloadResult{}, errors.New("音频长度与上游声明不符")
	}
	ext := sniffAudioExt(tmp, ctype, directURL)
	if ext == "" {
		return DownloadResult{}, errors.New("无法识别下载内容为受支持的音频")
	}
	if _, err := tmp.Seek(0, io.SeekStart); err != nil {
		return DownloadResult{}, fmt.Errorf("读取音频失败: %w", err)
	}
	base := title
	if artist != "" {
		base = artist + " - " + title
	}
	for r := []rune(base); len(base)+len(ext) > 200 && len(r) > 1; r = r[:len(r)-1] {
		base = strings.TrimRight(string(r[:len(r)-1]), ". ")
	}
	name := base + ext
	track := library.NewTrack(name, written, library.ReadAudioMetaFile(tmp, ext))
	if err := tmp.Sync(); err != nil {
		return DownloadResult{}, fmt.Errorf("同步音频失败: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return DownloadResult{}, fmt.Errorf("写入失败: %w", err)
	}
	if err := reqCtx.Err(); err != nil {
		return DownloadResult{}, err
	}
	dstPath := filepath.Join(rootDir, name)
	if _, err := os.Stat(dstPath); err == nil {
		return DownloadResult{}, ErrDownloadConflict
	} else if !errors.Is(err, os.ErrNotExist) {
		return DownloadResult{}, fmt.Errorf("保存失败: %w", err)
	}
	if err := os.Rename(tmpPath, dstPath); err != nil {
		return DownloadResult{}, fmt.Errorf("保存失败: %w", err)
	}
	if fi, err := os.Stat(dstPath); err == nil {
		track.ModTime = fi.ModTime().UnixNano()
	}
	s.Library.AddPublishedTrack(track)
	return DownloadResult{File: track.File, Size: written}, nil
}

func sniffAudioExt(f *os.File, ctype, rawURL string) string {
	var b [16]byte
	n, _ := f.ReadAt(b[:], 0)
	switch {
	case n >= 4 && string(b[:4]) == "fLaC":
		return ".flac"
	case n >= 3 && string(b[:3]) == "ID3":
		return ".mp3"
	case n >= 8 && string(b[4:8]) == "ftyp":
		return ".m4a"
	case n >= 4 && string(b[:4]) == "OggS":
		return ".ogg"
	case n >= 12 && (string(b[:4]) == "RIFF" || string(b[:4]) == "RF64") && string(b[8:12]) == "WAVE":
		return ".wav"
	case n >= 4 && string(b[:4]) == "MAC ":
		return ".ape"
	case n >= 2 && b[0] == 0xff && b[1]&0xe0 == 0xe0:
		if b[1]&0xf6 == 0xf0 {
			return ".aac"
		}
		return ".mp3"
	}
	switch ctype {
	case "audio/flac", "audio/x-flac":
		return ".flac"
	case "audio/mpeg", "audio/mp3":
		return ".mp3"
	case "audio/mp4", "audio/x-m4a", "application/mp4":
		return ".m4a"
	case "audio/aac", "audio/x-aac":
		return ".aac"
	case "audio/ogg", "application/ogg":
		return ".ogg"
	case "audio/opus":
		return ".opus"
	case "audio/wav", "audio/x-wav":
		return ".wav"
	}
	if u, err := url.Parse(rawURL); err == nil {
		switch ext := strings.ToLower(path.Ext(u.Path)); ext {
		case ".flac", ".mp3", ".m4a", ".aac", ".ogg", ".opus", ".wav", ".ape":
			return ext
		}
	}
	return ""
}
