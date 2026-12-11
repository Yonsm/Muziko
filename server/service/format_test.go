package service

import (
	"context"
	"crypto/x509"
	"errors"
	"io"
	"net"
	"net/url"
	"testing"

	"muziko/source"
)

func TestFormatUserError(t *testing.T) {
	tests := []struct {
		name string
		err  error
		lang string
		want string
	}{
		{
			name: "dns offline zh",
			err:  &net.DNSError{Err: "no such host", Name: "example.com"},
			lang: "zh",
			want: "网络未连接，请检查网络后重试",
		},
		{
			name: "wrapped dns offline en",
			err:  &url.Error{Op: "Get", URL: "https://api.example.com", Err: &net.OpError{Op: "dial", Net: "tcp", Err: &net.DNSError{Err: "no such host", Name: "api.example.com"}}},
			lang: "en",
			want: "No network connection. Check your network and try again.",
		},
		{
			name: "timeout zh",
			err:  context.DeadlineExceeded,
			lang: "zh",
			want: "请求超时，请检查网络或稍后重试",
		},
		{
			name: "net op error en",
			err:  &net.OpError{Op: "dial", Net: "tcp", Err: errors.New("connection refused")},
			lang: "en",
			want: "Unable to reach upstream service. Please try again later.",
		},
		{
			name: "unexpected eof zh",
			err:  &url.Error{Op: "Get", URL: "https://api.example.com", Err: io.ErrUnexpectedEOF},
			lang: "zh",
			want: "无法连接上游服务，请稍后重试",
		},
		{
			name: "tls error zh",
			err:  x509.CertificateInvalidError{Reason: x509.Expired},
			lang: "zh",
			want: "安全连接校验失败，请检查网络或系统时间",
		},
		{
			name: "wbi cooldown zh",
			err:  &source.WBIError{Kind: "cooldown"},
			lang: "zh",
			want: "获取 WBI 密钥失败（冷却中），请稍后重试",
		},
		{
			name: "wbi cooldown en",
			err:  &source.WBIError{Kind: "cooldown"},
			lang: "en",
			want: "WBI key temporarily unavailable (cooling down). Please try again later.",
		},
		{
			name: "wbi status zh",
			err:  &source.WBIError{Kind: "status", StatusCode: 412},
			lang: "zh",
			want: "获取 WBI 密钥失败（状态码 412）",
		},
		{
			name: "wbi status en",
			err:  &source.WBIError{Kind: "status", StatusCode: 412},
			lang: "en",
			want: "Failed to fetch WBI key (HTTP 412)",
		},
		{
			name: "wbi parse en",
			err:  &source.WBIError{Kind: "parse", Err: errors.New("bad json")},
			lang: "en",
			want: "Failed to fetch WBI key: unexpected upstream response.",
		},
		{
			name: "business error with eof substring passthrough",
			err:  errors.New("terms thereof not accepted"),
			lang: "en",
			want: "terms thereof not accepted",
		},
		{
			name: "business error passthrough",
			err:  errors.New("电台功能已关闭"),
			lang: "zh",
			want: "电台功能已关闭",
		},
		{
			name: "canceled passthrough",
			err:  context.Canceled,
			lang: "zh",
			want: context.Canceled.Error(),
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got := FormatUserError(tc.err, tc.lang)
			if got == nil || got.Error() != tc.want {
				t.Fatalf("FormatUserError(%v, %q) = %v, want %q", tc.err, tc.lang, got, tc.want)
			}
		})
	}
}
