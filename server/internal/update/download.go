package update

import (
	"cmp"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/netx"
)

const (
	maxDownloadRedirects   = 8
	maxUpdateDownloadBytes = 512 << 20
)

// DownloadRequest 描述一次客户端应用内更新包下载请求。
type DownloadRequest struct {
	URL         string `json:"url"`
	DestPath    string `json:"destPath"`
	ExpectedSHA string `json:"sha256"`
	Lang        string `json:"lang"`
}

var (
	dlClientOnce sync.Once
	dlClient     *http.Client
)

func downloadHTTPClient() *http.Client {
	dlClientOnce.Do(func() {
		cli := netx.SafeHTTPClient(30*time.Second, 2, 0)
		cli.CheckRedirect = func(req *http.Request, via []*http.Request) error {
			if len(via) >= maxDownloadRedirects {
				return errors.New("too many download redirects")
			}
			if len(via) > 0 && strings.EqualFold(via[len(via)-1].URL.Scheme, "https") && !strings.EqualFold(req.URL.Scheme, "https") {
				return errors.New("blocked insecure HTTPS-to-HTTP redirect")
			}
			return netx.ValidatePublicURL(req.Context(), req.URL)
		}
		dlClient = cli
	})
	return dlClient
}

func trUpdate(lang, zh, en string) string {
	if strings.HasPrefix(strings.ToLower(strings.TrimSpace(lang)), "en") {
		return en
	}
	return zh
}

// Download 执行直连下载，失败时自动尝试 gh-proxy 镜像回退，并完成流式 SHA-256 校验与原子落盘。
func Download(ctx context.Context, req DownloadRequest) error {
	if ctx == nil {
		ctx = context.Background()
	}
	rawURL := strings.TrimSpace(req.URL)
	destPath := strings.TrimSpace(req.DestPath)
	expectedSHA := strings.TrimSpace(strings.TrimPrefix(strings.ToLower(strings.TrimSpace(req.ExpectedSHA)), "sha256:"))
	if rawURL == "" {
		return errors.New(trUpdate(req.Lang, "无效的下载地址", "Invalid download URL"))
	}
	if destPath == "" {
		return errors.New(trUpdate(req.Lang, "无效的目标保存路径", "Invalid destination path"))
	}
	if err := os.MkdirAll(filepath.Dir(destPath), 0o755); err != nil {
		return fmt.Errorf("%s: %w", trUpdate(req.Lang, "创建更新目录失败", "Failed to create update directory"), err)
	}

	retryable, err := downloadOnce(ctx, rawURL, destPath, expectedSHA, req.Lang)
	if err != nil && retryable && ctx.Err() == nil && expectedSHA != "" {
		if proxyURL := githubProxyURL(rawURL); proxyURL != "" {
			_, err = downloadOnce(ctx, proxyURL, destPath, expectedSHA, req.Lang)
		}
	}
	if ctx.Err() != nil {
		return errors.New(trUpdate(req.Lang, "下载超时或已中断，请重试", "Download timed out or interrupted"))
	}
	return err
}

func downloadOnce(ctx context.Context, rawURL, destPath, expectedSHA, lang string) (bool, error) {
	u, err := url.Parse(rawURL)
	if err != nil || netx.ValidatePublicURL(ctx, u) != nil {
		return false, errors.New(trUpdate(lang, "无效的下载地址", "Invalid download URL"))
	}
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return false, err
	}
	httpReq.Header.Set("User-Agent", "Muziko/"+cmp.Or(strings.TrimSpace(config.Version), "dev"))
	httpReq.Header.Set("Accept", "application/octet-stream, */*")

	resp, err := downloadHTTPClient().Do(httpReq)
	if err != nil {
		return true, errors.New(trUpdate(lang, "下载请求失败，请检查网络连接", "Download request failed"))
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return true, fmt.Errorf("%s (HTTP %d)", trUpdate(lang, "服务器返回异常状态", "Unexpected HTTP status"), resp.StatusCode)
	}

	f, err := os.CreateTemp(filepath.Dir(destPath), ".muziko_upd_*.part")
	if err != nil {
		return false, errors.New(trUpdate(lang, "无法创建临时安装包文件", "Failed to create temporary file"))
	}
	partPath := f.Name()
	defer os.Remove(partPath)
	hasher := sha256.New()
	n, copyErr := io.Copy(io.MultiWriter(f, hasher), io.LimitReader(resp.Body, maxUpdateDownloadBytes+1))
	closeErr := f.Close()
	if copyErr != nil {
		return true, errors.New(trUpdate(lang, "下载中断，请重试", "Download interrupted"))
	}
	if closeErr != nil {
		return false, errors.New(trUpdate(lang, "写入临时文件失败（请检查磁盘空间）", "Failed to write temporary file"))
	}
	if n > maxUpdateDownloadBytes {
		return true, errors.New(trUpdate(lang, "更新包体积超过安全上限，已取消下载", "Update package exceeds maximum allowed size"))
	}
	if n <= 0 {
		return true, errors.New(trUpdate(lang, "下载的文件为空", "Downloaded file is empty"))
	}
	if expectedSHA != "" && hex.EncodeToString(hasher.Sum(nil)) != expectedSHA {
		return true, errors.New(trUpdate(lang, "SHA-256 校验不匹配，已删除下载文件", "SHA-256 mismatch; downloaded file removed"))
	}
	if err := os.Rename(partPath, destPath); err != nil {
		return false, fmt.Errorf("%s: %w", trUpdate(lang, "保存安装包失败", "Failed to save downloaded file"), err)
	}
	return false, nil
}
