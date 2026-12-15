package service

import (
	"context"
	"crypto/x509"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"testing"

	"muziko/config"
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

func TestStationsAndFeedsLangInvoke(t *testing.T) {
	rad := source.NewRadioService()
	rad.SetStations([]source.Station{
		{Name: "FM1", URL: "https://example.invalid/1.mp3", Category: "音乐", CategoryEn: "Music", Source: "PICK"},
		{Name: "FM2", URL: "https://example.invalid/2.mp3", Category: "自建", Source: "PICK"},
	})
	pod := source.NewPodcastService()
	pod.SetFeeds([]source.Feed{
		{ID: "p1", Name: "Pod1", Category: "故事纪实", CategoryEn: "Stories", URL: "https://example.invalid/1.xml", Source: "PICK"},
	})
	svc := New(config.Config{}, nil, nil, rad, pod)

	if stZh := svc.Stations("zh"); len(stZh) != 2 || stZh[0].Category != "音乐" || stZh[1].Category != "自建" {
		t.Fatalf("Stations(zh) = %+v", stZh)
	}
	if stEn := svc.Stations("en"); len(stEn) != 2 || stEn[0].Category != "Music" || stEn[1].Category != "自建" {
		t.Fatalf("Stations(en) = %+v", stEn)
	}
	if fdZh := svc.Feeds("zh"); len(fdZh) != 1 || fdZh[0].Category != "故事纪实" {
		t.Fatalf("Feeds(zh) = %+v", fdZh)
	}
	if fdEn := svc.Feeds("en-US"); len(fdEn) != 1 || fdEn[0].Category != "Stories" {
		t.Fatalf("Feeds(en-US) = %+v", fdEn)
	}

	rawRad, err := svc.Invoke(context.Background(), "radios", []byte(`{"lang":"en"}`), InvokeOptions{})
	if err != nil {
		t.Fatalf("Invoke radios: %v", err)
	}
	var radResp struct {
		List []source.Station `json:"list"`
	}
	if err := json.Unmarshal(rawRad, &radResp); err != nil || len(radResp.List) != 2 || radResp.List[0].Category != "Music" || radResp.List[1].Category != "自建" {
		t.Fatalf("Invoke radios(en) = %s err=%v", rawRad, err)
	}

	rawPod, err := svc.Invoke(context.Background(), "podcasts", []byte(`{"lang":"en"}`), InvokeOptions{})
	if err != nil {
		t.Fatalf("Invoke podcasts: %v", err)
	}
	var podResp struct {
		List []source.Feed `json:"list"`
	}
	if err := json.Unmarshal(rawPod, &podResp); err != nil || len(podResp.List) != 1 || podResp.List[0].Category != "Stories" {
		t.Fatalf("Invoke podcasts(en) = %s err=%v", rawPod, err)
	}

	nilSvc := New(config.Config{}, nil, nil, nil, nil)
	for _, op := range []string{"radios", "podcasts"} {
		raw, err := nilSvc.Invoke(context.Background(), op, nil, InvokeOptions{})
		if err != nil || string(raw) != `{"list":[]}` {
			t.Fatalf("Invoke %s with nil service = %s err=%v", op, raw, err)
		}
	}
}

func TestFeedBoardsAllTabLocalization(t *testing.T) {
	sharedBoards := []source.FeedBoard{{ID: "", Name: ""}, {ID: "pop", Name: "Pop"}}
	rad := source.NewRadioService()
	rad.SetSources([]source.RadioSpec{{
		ID:        "rb",
		Name:      "Radio",
		HasRegion: true,
		Boards: func(_ *source.RadioService, _ context.Context, _, _ string, _ int) ([]source.Station, []source.FeedBoard, []source.Country, error) {
			return []source.Station{{Name: "FM1", URL: "https://example.invalid/1.mp3"}}, sharedBoards, nil, nil
		},
	}})
	pod := source.NewPodcastService()
	pod.SetSources([]source.PodcastSpec{{
		ID:   "itunes",
		Name: "iTunes",
		Boards: func(_ *source.PodcastService, _ context.Context, _, _ string, _ int) ([]source.Feed, []source.FeedBoard, error) {
			return []source.Feed{{ID: "p1", Name: "Pod1", URL: "https://example.invalid/1.xml"}}, sharedBoards, nil
		},
	}})
	svc := New(config.Config{}, nil, nil, rad, pod)

	for _, op := range []string{"radios_boards", "podcasts_boards"} {
		for _, tc := range []struct {
			payload string
			wantAll string
		}{
			{`{"lang":"zh"}`, "全部"},
			{`{"lang":"en"}`, "All"},
			{`{}`, "全部"},
			{`{"lang":"en-US"}`, "All"},
		} {
			raw, err := svc.Invoke(context.Background(), op, []byte(tc.payload), InvokeOptions{})
			if err != nil {
				t.Fatalf("Invoke %s(%s): %v", op, tc.payload, err)
			}
			var resp struct {
				Boards []source.FeedBoard `json:"boards"`
			}
			if err := json.Unmarshal(raw, &resp); err != nil || len(resp.Boards) != 2 || resp.Boards[0].Name != tc.wantAll || resp.Boards[1].Name != "Pop" {
				t.Fatalf("Invoke %s(%s) boards = %+v (raw=%s err=%v)", op, tc.payload, resp.Boards, raw, err)
			}
		}
	}
	if sharedBoards[0].Name != "" {
		t.Fatalf("sharedBoards mutated: %+v", sharedBoards)
	}
}

func TestBoardTracksAndInvokeBoardL10n(t *testing.T) {
	src := source.OnlineSource{
		En:   "mock",
		Name: "模拟",
		OK:   map[string]any{"code": 200},
	}
	src.Ops.Boards = &source.BoardSpec{
		Static: []source.BoardItem{{ID: "1", Name: "热歌榜", En: "Hot Songs"}},
		URL:    "https://mock.invalid/board?id={bid}",
		List:   "tracks",
		Map:    map[string]string{"rid": "id", "title": "name", "artist": "artist"},
	}
	src.Ops.Playlists = &source.PlaylistSpec{
		List: &source.OpSpec{
			URL:  "https://mock.invalid/playlists",
			List: "list",
			Map:  map[string]string{"id": "id", "name": "name", "count": "count"},
		},
	}
	p := source.NewOnlineProvider(src, nil, "")
	p.SetHTTPClient(&http.Client{
		Transport: testRoundTripper(func(r *http.Request) (*http.Response, error) {
			body := `{"code":200,"tracks":[{"id":"t1","name":"Song1","artist":"Artist1"}]}`
			if strings.Contains(r.URL.Path, "playlists") {
				body = `{"code":200,"list":[{"id":"p1","name":"PL1","count":2}]}`
			}
			return &http.Response{
				StatusCode: 200,
				Header:     http.Header{"Content-Type": {"application/json"}},
				Body:       io.NopCloser(strings.NewReader(body)),
			}, nil
		}),
	})
	reg := source.NewOnlineRegistry()
	reg.Register(p)
	svc := New(config.Config{}, nil, reg, nil, nil)

	// First call caches tracks in zh; second call in en hits cache and must still localize board.Name.
	for _, tc := range []struct {
		lang string
		want string
	}{
		{"zh", "热歌榜"},
		{"en", "Hot Songs"},
	} {
		_, first, trs, _, err := svc.BoardsWithFirst(context.Background(), "", true, 10, tc.lang)
		if err != nil || first == nil || first.Name != tc.want || len(trs) != 1 {
			t.Fatalf("BoardsWithFirst(%s) = %+v, len=%d, err=%v", tc.lang, first, len(trs), err)
		}
		raw, err := svc.Invoke(context.Background(), "board", []byte(`{"id":"mock-1","lang":"`+tc.lang+`"}`), InvokeOptions{})
		if err != nil {
			t.Fatalf("Invoke board(%s): %v", tc.lang, err)
		}
		var resp struct {
			Board source.BoardInfo `json:"board"`
		}
		if err := json.Unmarshal(raw, &resp); err != nil || resp.Board.Name != tc.want {
			t.Fatalf("Invoke board(%s) = %s err=%v", tc.lang, raw, err)
		}
	}

	// Verify -playlists branch preserved with localization.
	rawPL, err := svc.Invoke(context.Background(), "board", []byte(`{"id":"mock-playlists","lang":"en"}`), InvokeOptions{})
	if err != nil {
		t.Fatalf("Invoke board(mock-playlists, en): %v", err)
	}
	var plResp struct {
		Board  source.BoardInfo `json:"board"`
		Tracks []source.Track   `json:"tracks"`
	}
	if err := json.Unmarshal(rawPL, &plResp); err != nil || plResp.Board.Name != "mock Playlists" || len(plResp.Tracks) != 1 || plResp.Tracks[0].Artist != "2 tracks" {
		t.Fatalf("Invoke board(mock-playlists, en) = %s err=%v", rawPL, err)
	}
}
