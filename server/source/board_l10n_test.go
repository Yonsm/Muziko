package source

import (
	"slices"
	"testing"
)

func TestBoardsLangAndFeedL10n(t *testing.T) {
	var src OnlineSource
	src.En = "audi"
	src.Name = "Audiomack"
	src.Ops.Boards = &BoardSpec{
		Static: []BoardItem{
			{ID: "trending", Name: "热门榜单"},
			{ID: "lofi", Name: "轻音律动", En: "Lo-Fi"},
			{ID: "1", Name: "飙升榜"},
		},
	}
	src.Ops.Playlists = &PlaylistSpec{
		List: &OpSpec{URL: "https://example.com"},
	}
	src.Login = &LoginSpec{
		URL:  "https://audiomack.com/login",
		Need: []string{"token"},
	}

	p := NewOnlineProvider(src, nil, "")
	zh := p.Boards("zh")
	if len(zh) != 4 || zh[0].Name != "热门榜单" || zh[1].Name != "轻音律动" || zh[2].Name != "飙升榜" || zh[3].Name != "Audiomack歌单" {
		t.Fatalf("Boards(zh) = %+v", zh)
	}
	for _, lang := range []string{"", "zh-CN", "ZH_tw"} {
		if got := p.Boards(lang); !slices.Equal(got, zh) {
			t.Fatalf("Boards(%q) = %+v, want %+v", lang, got, zh)
		}
	}
	en := p.Boards("en")
	if len(en) != 4 || en[0].Name != "Trending" || en[1].Name != "Lo-Fi" || en[2].Name != "飙升榜" || en[3].Name != "audi Playlists" {
		t.Fatalf("Boards(en) = %+v", en)
	}
	for _, lang := range []string{"en-US", " EN_gb "} {
		if got := p.Boards(lang); !slices.Equal(got, en) {
			t.Fatalf("Boards(%q) = %+v, want %+v", lang, got, en)
		}
	}

	reg := NewOnlineRegistry()
	reg.Register(p)
	if b, ok := reg.FindBoard("", "en"); !ok || b.ID != "audi-trending" || b.Name != "Trending" {
		t.Fatalf("FindBoard('', en) = %+v, %v", b, ok)
	}
	if b, ok := reg.FindBoard("audi-lofi", "zh"); !ok || b.Name != "轻音律动" {
		t.Fatalf("FindBoard(audi-lofi, zh) = %+v, %v", b, ok)
	}
	if b, ok := reg.FindBoard("audi-playlists", "en"); !ok || b.Kind != "playlists" || b.Name != "audi Playlists" {
		t.Fatalf("FindBoard(audi-playlists, en) = %+v, %v", b, ok)
	}

	metaEn := p.Meta("en-US")
	if metaEn.Name != "audi" || metaEn.ManualHint == "" || metaEn.ManualHint == p.Meta("zh").ManualHint {
		t.Fatalf("Meta(en-US) = %+v", metaEn)
	}

	// FeaturedGroup.En -> Station.CategoryEn & RadioService.Stations
	stations := buildFeaturedStations(RadioSource{
		En: "PICK",
		Groups: []FeaturedGroup{
			{Name: "音乐", En: "Music", Items: []FeaturedItem{{Name: "FM1", URL: "https://example.invalid/1.mp3"}}},
			{Name: "自建", Items: []FeaturedItem{{Name: "FM2", URL: "https://example.invalid/2.mp3"}}},
		},
	})
	if len(stations) != 2 || stations[0].CategoryEn != "Music" || stations[1].CategoryEn != "" {
		t.Fatalf("buildFeaturedStations CategoryEn = %+v", stations)
	}
	rad := NewRadioService()
	rad.SetStations(stations)
	if got := rad.Stations("en"); got[0].Category != "Music" || got[1].Category != "自建" {
		t.Fatalf("Stations(en) = %+v", got)
	}
	if got := rad.Stations("zh"); got[0].Category != "音乐" || got[1].Category != "自建" {
		t.Fatalf("Stations(zh) after en = %+v", got)
	}
	for _, lang := range []string{"", "zh-CN", "ZH"} {
		if got := rad.Stations(lang); got[0].Category != "音乐" || got[1].Category != "自建" {
			t.Fatalf("Stations(%q) = %+v", lang, got)
		}
	}
	for _, lang := range []string{"en-US", " En_gb "} {
		if got := rad.Stations(lang); got[0].Category != "Music" || got[1].Category != "自建" {
			t.Fatalf("Stations(%q) = %+v", lang, got)
		}
	}

	// FeaturedGroup.En -> Feed.CategoryEn & PodcastService.Feeds
	feeds := buildFeaturedFeeds(PodcastSource{
		En: "PICK",
		Groups: []FeaturedGroup{
			{Name: "故事纪实", En: "Stories", Items: []FeaturedItem{{ID: "s1", Name: "Pod1", URL: "https://example.invalid/1.xml"}}},
			{Name: "其他", Items: []FeaturedItem{{ID: "s2", Name: "Pod2", URL: "https://example.invalid/2.xml"}}},
		},
	})
	if len(feeds) != 2 || feeds[0].CategoryEn != "Stories" || feeds[1].CategoryEn != "" {
		t.Fatalf("buildFeaturedFeeds CategoryEn = %+v", feeds)
	}
	pod := NewPodcastService()
	pod.SetFeeds(feeds)
	if got := pod.Feeds("en-US"); got[0].Category != "Stories" || got[1].Category != "其他" {
		t.Fatalf("Feeds(en-US) = %+v", got)
	}
	if got := pod.Feeds("zh"); got[0].Category != "故事纪实" || got[1].Category != "其他" {
		t.Fatalf("Feeds(zh) after en = %+v", got)
	}

	// Error paths return nil boards
	if _, boards, _, err := rad.BoardsByCountry(t.Context(), "", "", 10); err == nil || boards != nil {
		t.Fatalf("rad.BoardsByCountry error boards = %+v, err=%v", boards, err)
	}
	if _, boards, err := pod.BoardsByCountry(t.Context(), "", "", 10); err == nil || boards != nil {
		t.Fatalf("pod.BoardsByCountry error boards = %+v, err=%v", boards, err)
	}

	// DefaultFeedBoards & groupBoardsFromStations use empty Name for "All" tab
	if def := DefaultFeedBoards(); !slices.Equal(def, []FeedBoard{{ID: "", Name: ""}}) {
		t.Fatalf("DefaultFeedBoards() = %+v", def)
	}
	if gb := groupBoardsFromStations([]Station{{Category: "Ambient"}}); len(gb) < 2 || gb[0] != (FeedBoard{ID: "", Name: ""}) {
		t.Fatalf("groupBoardsFromStations()[0] = %+v", gb)
	}

	// Builtin sources.json completeness check
	if len(BuiltinSourcesJSON) > 0 {
		cfg, err := Parse(BuiltinSourcesJSON)
		if err != nil {
			t.Fatalf("Parse(BuiltinSourcesJSON): %v", err)
		}
		staticCount := 0
		for _, os := range cfg.Online {
			if os.Ops.Boards != nil {
				for _, b := range os.Ops.Boards.Static {
					staticCount++
					if enName := boardEnglishName(b); enName == "" || enName == b.Name {
						t.Fatalf("online %s board %q missing english name", os.ID(), b.ID)
					}
				}
			}
		}
		if staticCount != 22 {
			t.Fatalf("expected 22 static boards, got %d", staticCount)
		}
		if len(cfg.Podcast) == 0 || len(cfg.Podcast[0].Groups) != 8 {
			t.Fatalf("expected 8 podcast[0].groups, got %v", len(cfg.Podcast))
		}
		for _, g := range cfg.Podcast[0].Groups {
			if g.En == "" {
				t.Fatalf("podcast group %q missing en", g.Name)
			}
		}
		if len(cfg.Radio) == 0 || len(cfg.Radio[0].Groups) != 14 {
			t.Fatalf("expected 14 radio[0].groups, got %v", len(cfg.Radio))
		}
		for _, g := range cfg.Radio[0].Groups {
			if g.En == "" {
				t.Fatalf("radio group %q missing en", g.Name)
			}
		}
	}
}
