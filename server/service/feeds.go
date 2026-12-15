package service

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"muziko/netx"
	"muziko/source"
)

// StationCount 返回当前精选电台数量。
func (s *Service) StationCount() int { return s.Radios.Count() }

// Stations 按语言返回精选电台列表。
func (s *Service) Stations(lang string) []source.Station {
	if s.Radios == nil {
		return nil
	}
	list := s.Radios.Stations(lang)
	FillRadioMeta(list, "", "")
	return list
}

func normFeedScope(country, fallback string) string {
	s := strings.ToLower(country)
	if s == "" || s == "global" {
		return fallback
	}
	return s
}

// RadioBoards 拉取电台榜单并统一补齐来源与地区元数据（带 15 分钟缓存）。
func (s *Service) RadioBoards(ctx context.Context, country, boardID string, limit int) ([]source.Station, []source.FeedBoard, []source.Country, error) {
	if s.Radios == nil {
		return nil, nil, nil, errors.New("电台功能已关闭")
	}
	type radioBoardCache struct {
		Stations  []source.Station   `json:"stations"`
		Boards    []source.FeedBoard `json:"boards"`
		Countries []source.Country   `json:"countries"`
	}
	normLim := limit
	if normLim <= 0 || normLim > 60 {
		normLim = 30
	}
	key := fmt.Sprintf("radioboard:%s:%s:%d", normFeedScope(country, ""), strings.ToLower(boardID), normLim)
	if cached, ok := cacheGetJSON[radioBoardCache](s.Cache, key); ok && len(cached.Stations) > 0 {
		return cached.Stations, cached.Boards, cached.Countries, nil
	}
	stations, boards, countries, err := s.Radios.BoardsByCountry(ctx, country, boardID, limit)
	if err != nil {
		return nil, nil, nil, err
	}
	fallbackCountry := ""
	if len(country) == 2 {
		fallbackCountry = strings.ToUpper(country)
	}
	FillRadioMeta(stations, "", fallbackCountry)
	if len(stations) > 0 {
		cacheSetJSON(s.Cache, key, radioBoardCache{Stations: stations, Boards: boards, Countries: countries}, 15*time.Minute)
	}
	return stations, boards, countries, nil
}

// FeedCount 返回当前精选播客频道数量。
func (s *Service) FeedCount() int { return s.Podcasts.Count() }

// Feeds 按语言返回精选播客频道列表。
func (s *Service) Feeds(lang string) []source.Feed {
	if s.Podcasts == nil {
		return nil
	}
	list := s.Podcasts.Feeds(lang)
	FillPodcastFeeds(list, "")
	return list
}

// PodcastBoards 拉取播客榜单并统一补齐来源元数据（带 30 分钟缓存）。
func (s *Service) PodcastBoards(ctx context.Context, country, genre string, limit int) ([]source.Feed, []source.FeedBoard, error) {
	if s.Podcasts == nil {
		return nil, nil, errors.New("播客功能已关闭")
	}
	type podcastBoardCache struct {
		Feeds  []source.Feed      `json:"feeds"`
		Boards []source.FeedBoard `json:"boards"`
	}
	normLim := limit
	if normLim <= 0 || normLim > 50 {
		normLim = 20
	}
	key := fmt.Sprintf("podboard:%s:%s:%d", normFeedScope(country, "cn"), strings.ToLower(genre), normLim)
	if cached, ok := cacheGetJSON[podcastBoardCache](s.Cache, key); ok && len(cached.Feeds) > 0 {
		return cached.Feeds, cached.Boards, nil
	}
	feeds, boards, err := s.Podcasts.BoardsByCountry(ctx, country, genre, limit)
	if err != nil {
		return nil, nil, err
	}
	FillPodcastFeeds(feeds, "")
	if len(feeds) > 0 {
		cacheSetJSON(s.Cache, key, podcastBoardCache{Feeds: feeds, Boards: boards}, 30*time.Minute)
	}
	return feeds, boards, nil
}

// PodcastEpisodes 拉取频道单集。
func (s *Service) PodcastEpisodes(ctx context.Context, feedID, feedURL string) (source.Feed, []source.Episode, error) {
	if s.Podcasts == nil {
		return source.Feed{}, nil, errors.New("播客功能已关闭")
	}
	var (
		feed     source.Feed
		episodes []source.Episode
		err      error
	)
	if feedURL != "" {
		feed, episodes, err = s.Podcasts.EpisodesByURL(ctx, feedID, feedURL)
	} else {
		feed, episodes, err = s.Podcasts.Episodes(ctx, feedID)
	}
	if err == nil {
		FillPodcastEpisodes(episodes)
	}
	return feed, episodes, err
}

// PodcastResolveResult 表示统一播客搜索/粘贴 URL/JSON 清单解析结果。
type PodcastResolveResult struct {
	Mode     string           `json:"mode"` // "search" | "list" | "single"
	List     []source.Feed    `json:"list,omitempty"`
	Feed     *source.Feed     `json:"feed,omitempty"`
	Episodes []source.Episode `json:"episodes,omitempty"`
}

// ResolvePodcastInput 统一处理播客输入框的关键词搜索、RSS 单源或 .json 清单导入。
func (s *Service) ResolvePodcastInput(ctx context.Context, input, country string, limit int) (PodcastResolveResult, error) {
	if s.Podcasts == nil {
		return PodcastResolveResult{}, errors.New("播客功能已关闭")
	}
	if p, ok := ParsePastedURL(input); ok {
		if p.IsJSON {
			feeds, err := s.Podcasts.FetchFeeds(ctx, p.URL)
			if err != nil {
				return PodcastResolveResult{}, err
			}
			FillPodcastFeeds(feeds, "my")
			return PodcastResolveResult{Mode: "list", List: feeds}, nil
		}
		name := p.Name
		if name == "" {
			name = FallbackURLTitle(p.URL, "自定义播客")
		}
		feed, episodes, err := s.PodcastEpisodes(ctx, name, p.URL)
		if err != nil {
			return PodcastResolveResult{}, err
		}
		if len(episodes) == 0 {
			return PodcastResolveResult{}, errors.New("该地址没有可播放的单集")
		}
		feed.ID = "sub"
		feed.Source = "my"
		if feed.Pic == "" && len(episodes) > 0 {
			feed.Pic = episodes[0].Pic
		}
		return PodcastResolveResult{Mode: "single", Feed: &feed, Episodes: episodes}, nil
	}
	if limit <= 0 || limit > 25 {
		limit = 15
	}
	key := fmt.Sprintf("podsearch:%s:%d:%s", normFeedScope(country, "cn"), limit, strings.ToLower(input))
	if cached, ok := cacheGetJSON[[]source.Feed](s.Cache, key); ok && len(cached) > 0 {
		return PodcastResolveResult{Mode: "search", List: cached}, nil
	}
	feeds, err := s.Podcasts.DiscoverByCountry(ctx, country, input, limit)
	if err != nil {
		return PodcastResolveResult{}, err
	}
	FillPodcastFeeds(feeds, "")
	if len(feeds) > 0 {
		cacheSetJSON(s.Cache, key, feeds, 5*time.Minute)
	}
	return PodcastResolveResult{Mode: "search", List: feeds}, nil
}

// RadioResolveResult 表示统一电台搜索/粘贴流地址/JSON 清单解析结果。
type RadioResolveResult struct {
	Mode        string           `json:"mode"` // "search" | "list" | "single"
	List        []source.Station `json:"list,omitempty"`
	ContentType string           `json:"contentType,omitempty"`
}

// ResolveRadioInput 统一处理电台输入框的关键词搜索、直播流检测或 .json 清单导入。
func (s *Service) ResolveRadioInput(ctx context.Context, input, country string, limit int) (RadioResolveResult, error) {
	if s.Radios == nil {
		return RadioResolveResult{}, errors.New("电台功能已关闭")
	}
	if p, ok := ParsePastedURL(input); ok {
		if p.IsJSON {
			stations, err := s.Radios.FetchStations(ctx, p.URL)
			if err != nil {
				return RadioResolveResult{}, err
			}
			FillRadioMeta(stations, "my", "")
			return RadioResolveResult{Mode: "list", List: stations}, nil
		}
		resolved, err := s.Radios.ResolveStreamURL(ctx, p.URL)
		if errors.Is(err, netx.ErrRestrictedURL) {
			return RadioResolveResult{}, err
		}
		if err != nil || resolved == "" {
			return RadioResolveResult{}, errors.New("该地址无法作为音频流播放")
		}
		name := p.Name
		if name == "" {
			name = FallbackURLTitle(p.URL, "自定义电台")
		}
		st := source.Station{
			Key:    "radio:" + netx.EncodeStreamURL(resolved),
			Name:   name,
			URL:    resolved,
			Source: "my",
		}
		stations := []source.Station{st}
		FillRadioMeta(stations, "my", "")
		return RadioResolveResult{Mode: "single", List: stations}, nil
	}
	if limit <= 0 || limit > 40 {
		limit = 25
	}
	key := fmt.Sprintf("radiosearch:%s:%d:%s", normFeedScope(country, ""), limit, strings.ToLower(input))
	if cached, ok := cacheGetJSON[[]source.Station](s.Cache, key); ok && len(cached) > 0 {
		return RadioResolveResult{Mode: "search", List: cached}, nil
	}
	stations, err := s.Radios.DiscoverByCountry(ctx, country, input, limit)
	if err != nil {
		return RadioResolveResult{}, err
	}
	FillRadioMeta(stations, "", country)
	if len(stations) > 0 {
		cacheSetJSON(s.Cache, key, stations, 5*time.Minute)
	}
	return RadioResolveResult{Mode: "search", List: stations}, nil
}

