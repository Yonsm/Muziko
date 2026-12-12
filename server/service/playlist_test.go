package service

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"testing"

	"muziko/config"
	"muziko/source"
)

type testRoundTripper func(*http.Request) (*http.Response, error)

func (f testRoundTripper) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func newMockPlaylistService(t *testing.T, totalTracks int, failAtOffset int) *Service {
	t.Helper()
	src := source.OnlineSource{
		En:   "mock",
		Name: "Mock",
		OK:   map[string]any{"code": 200},
	}
	src.Ops.Playlists = &source.PlaylistSpec{
		Detail: &source.OpSpec{
			URL:  "https://mock.invalid/detail?id={id}&limit={limit}&offset={offset}",
			List: "tracks",
			Map: map[string]string{
				"pl_name":  "name",
				"pl_count": "total",
				"rid":      "id",
				"title":    "name",
				"artist":   "artist",
			},
		},
	}
	p := source.NewOnlineProvider(src, nil, "")
	p.SetHTTPClient(&http.Client{
		Transport: testRoundTripper(func(r *http.Request) (*http.Response, error) {
			offset, _ := strconv.Atoi(r.URL.Query().Get("offset"))
			limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
			if limit <= 0 || limit > 100 {
				limit = 100
			}
			if failAtOffset >= 0 && offset == failAtOffset {
				return &http.Response{
					StatusCode: http.StatusBadGateway,
					Body:       io.NopCloser(bytes.NewBufferString(`{"code":502}`)),
					Header:     make(http.Header),
				}, nil
			}
			end := min(offset+limit, totalTracks)
			tracks := make([]map[string]any, 0, max(0, end-offset))
			for i := offset; i < end; i++ {
				tracks = append(tracks, map[string]any{
					"id":     fmt.Sprintf("rid_%d", i+1),
					"name":   fmt.Sprintf("Track %d", i+1),
					"artist": "Tester",
				})
			}
			var buf bytes.Buffer
			_ = json.NewEncoder(&buf).Encode(map[string]any{
				"code":   200,
				"name":   "测试长歌单",
				"total":  totalTracks,
				"tracks": tracks,
			})
			return &http.Response{
				StatusCode: http.StatusOK,
				Body:       io.NopCloser(&buf),
				Header:     make(http.Header),
			}, nil
		}),
	})
	reg := source.NewOnlineRegistry()
	reg.Register(p)
	return New(config.Config{CacheMB: 4}, nil, reg, nil, nil)
}

func TestPlaylistDetailAllAndInvoke(t *testing.T) {
	ctx := context.Background()

	// 1. 243 首在线歌单：Invoke(limit=500, offset=0) 应自动翻 3 页拉全 243 首，且不破坏 limit=100 单页语义
	svc243 := newMockPlaylistService(t, 243, -1)
	raw100, err := svc243.Invoke(ctx, "playlist", []byte(`{"source":"mock","id":"p243","limit":100,"offset":0}`), InvokeOptions{})
	if err != nil {
		t.Fatalf("Invoke(limit=100) 失败: %v", err)
	}
	var resp100 struct {
		Tracks  []source.Track `json:"tracks"`
		Total   int            `json:"total"`
		HasMore bool           `json:"hasMore"`
	}
	if err := json.Unmarshal(raw100, &resp100); err != nil {
		t.Fatalf("Unmarshal(limit=100) 失败: %v", err)
	}
	if len(resp100.Tracks) != 100 || resp100.Total != 243 || !resp100.HasMore {
		t.Fatalf("limit=100 应保持单页语义: len=%d total=%d hasMore=%v", len(resp100.Tracks), resp100.Total, resp100.HasMore)
	}

	raw500, err := svc243.Invoke(ctx, "playlist", []byte(`{"source":"mock","id":"p243","limit":500,"offset":0}`), InvokeOptions{})
	if err != nil {
		t.Fatalf("Invoke(limit=500) 失败: %v", err)
	}
	var resp500 struct {
		Tracks  []source.Track `json:"tracks"`
		Total   int            `json:"total"`
		HasMore bool           `json:"hasMore"`
	}
	if err := json.Unmarshal(raw500, &resp500); err != nil {
		t.Fatalf("Unmarshal(limit=500) 失败: %v", err)
	}
	if len(resp500.Tracks) != 243 || resp500.Total != 243 || resp500.HasMore {
		t.Fatalf("243 首长歌单应完整拉回: len=%d total=%d hasMore=%v", len(resp500.Tracks), resp500.Total, resp500.HasMore)
	}

	// 2. 620 首超长歌单：受本地歌单 500 首上限约束，返回 500 首且 hasMore=true
	svc620 := newMockPlaylistService(t, 620, -1)
	_, tracks620, total620, more620, err := svc620.PlaylistDetailAll(ctx, "mock", "p620", 800)
	if err != nil {
		t.Fatalf("PlaylistDetailAll(620) 失败: %v", err)
	}
	if len(tracks620) != maxPlaylistDetailItems || total620 != 620 || !more620 {
		t.Fatalf("620 首超长歌单应截断在 500 首并标记 hasMore: len=%d total=%d hasMore=%v", len(tracks620), total620, more620)
	}

	// 3. 翻页中途第 3 页上游报错：应保留前 200 首并标记 hasMore=true，不整体失败
	svcPartial := newMockPlaylistService(t, 243, 200)
	_, partialTracks, _, partialMore, err := svcPartial.PlaylistDetailAll(ctx, "mock", "p243", 500)
	if err != nil {
		t.Fatalf("中途失败应保留已拉取部分，不应返回错误: %v", err)
	}
	if len(partialTracks) != 200 || !partialMore {
		t.Fatalf("期望保留前 200 首且 hasMore=true，实际 len=%d hasMore=%v", len(partialTracks), partialMore)
	}

	// 4. {page} 分页源若第 1 页过滤掉 2 首仅返回 98 首（已知总数 243），应自动对齐到下一页拉全 241 首
	pageSrc := source.OnlineSource{En: "paged", Name: "Paged", OK: map[string]any{"code": 200}}
	pageSrc.Ops.Playlists = &source.PlaylistSpec{
		Detail: &source.OpSpec{
			URL:  "https://mock.invalid/paged?id={id}&page={page}&limit={limit}",
			List: "tracks",
			Map:  map[string]string{"pl_name": "name", "pl_count": "total", "rid": "id", "title": "name", "artist": "artist"},
		},
	}
	pp := source.NewOnlineProvider(pageSrc, nil, "")
	pp.SetHTTPClient(&http.Client{
		Transport: testRoundTripper(func(r *http.Request) (*http.Response, error) {
			page, _ := strconv.Atoi(r.URL.Query().Get("page"))
			start := (page - 1) * 100
			end := min(start+100, 243)
			tracks := make([]map[string]any, 0, max(0, end-start))
			for i := start; i < end; i++ {
				if i == 10 || i == 20 {
					continue // 模拟第 1 页有 2 首失效曲目被上游省略
				}
				tracks = append(tracks, map[string]any{"id": fmt.Sprintf("prid_%d", i+1), "name": fmt.Sprintf("PTrack %d", i+1), "artist": "Tester"})
			}
			var buf bytes.Buffer
			_ = json.NewEncoder(&buf).Encode(map[string]any{"code": 200, "name": "页码歌单", "total": 243, "tracks": tracks})
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(&buf), Header: make(http.Header)}, nil
		}),
	})
	pageReg := source.NewOnlineRegistry()
	pageReg.Register(pp)
	svcPaged := New(config.Config{CacheMB: 4}, nil, pageReg, nil, nil)
	plPaged, pagedTracks, pagedTotal, pagedMore, err := svcPaged.PlaylistDetailAll(ctx, "paged", "p243", 500)
	if err != nil {
		t.Fatalf("PlaylistDetailAll(paged) 失败: %v", err)
	}
	if len(pagedTracks) != 241 || pagedTotal != 243 || plPaged.Count != 243 || pagedMore {
		t.Fatalf("页码分页源应自动对齐拉全 241 首: len=%d total=%d plCount=%d hasMore=%v", len(pagedTracks), pagedTotal, plPaged.Count, pagedMore)
	}
}
