package api

import (
	"cmp"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"muziko/netx"
	"muziko/service"
	"muziko/source"
)

type radioRespItem struct {
	Key       string `json:"key"`
	Name      string `json:"name"`
	Category  string `json:"category,omitempty"`
	URL       string `json:"url"`
	DirectURL string `json:"directUrl,omitempty"`
	RawURL    string `json:"rawUrl,omitempty"`
	Pic       string `json:"pic,omitempty"`
	Codec     string `json:"codec,omitempty"`
	Bitrate   int    `json:"bitrate,omitempty"`
	Country   string `json:"country,omitempty"`
	Source    string `json:"source,omitempty"`
	Tags      string `json:"tags,omitempty"`
	Healthy   bool   `json:"healthy"`
}

func (s *Handler) formatRadioItems(stations []source.Station, catFilter, lang string) []radioRespItem {
	list := make([]radioRespItem, 0, len(stations))
	for _, st := range stations {
		cat := service.LocalizeRadioCategory(st.Category, lang)
		if catFilter != "" && st.Category != catFilter && cat != catFilter {
			continue
		}
		direct := ""
		if strings.HasPrefix(st.URL, "https://") || strings.HasPrefix(st.URL, "http://") {
			direct = st.URL
		}
		encoded := netx.EncodeStreamURL(st.URL)
		list = append(list, radioRespItem{
			Key:       cmp.Or(st.Key, "radio:"+encoded),
			Name:      st.Name,
			Category:  cat,
			URL:       "/radio/" + encoded,
			DirectURL: direct,
			RawURL:    st.URL,
			Pic:       st.Pic,
			Codec:     st.Codec,
			Bitrate:   st.Bitrate,
			Country:   st.Country,
			Source:    st.Source,
			Tags:      st.Tags,
			Healthy:   true,
		})
	}
	return list
}

func (s *Handler) handleRadios(w http.ResponseWriter, r *http.Request) {
	catFilter := r.URL.Query().Get("category")
	list := s.formatRadioItems(s.svc.Stations(), catFilter, requestLang(r))
	writeJSON(w, http.StatusOK, map[string]any{
		"total":  len(list),
		"list":   list,
		"boards": source.DefaultFeedBoards(),
	})
}

func (s *Handler) handleRadioBoards(w http.ResponseWriter, r *http.Request) {
	limit := 0
	if raw := r.URL.Query().Get("limit"); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil && n > 0 && n <= 400 {
			limit = n
		}
	}
	country := r.URL.Query().Get("country")
	boardID := r.URL.Query().Get("id")
	stations, boards, countries, err := s.svc.RadioBoards(r.Context(), country, boardID, limit)
	if err != nil {
		status := http.StatusBadGateway
		if errors.Is(err, source.ErrInvalidBoard) {
			status = http.StatusBadRequest
		}
		writeJSONError(w, status, err.Error())
		return
	}
	list := s.formatRadioItems(stations, "", requestLang(r))
	writeJSON(w, http.StatusOK, map[string]any{
		"total":     len(list),
		"list":      list,
		"boards":    boards,
		"countries": countries,
		"country":   country,
	})
}

func (s *Handler) handlePodcasts(w http.ResponseWriter, r *http.Request) {
	feeds := s.svc.Feeds()
	writeJSON(w, http.StatusOK, map[string]any{
		"total": len(feeds),
		"list":  feeds,
	})
}

func (s *Handler) handlePodcastBoards(w http.ResponseWriter, r *http.Request) {
	limit := 20
	if raw := r.URL.Query().Get("limit"); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil && n > 0 && n <= 50 {
			limit = n
		}
	}
	country := r.URL.Query().Get("country")
	genre := r.URL.Query().Get("genre")
	feeds, boards, err := s.svc.PodcastBoards(r.Context(), country, genre, limit)
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"total":   len(feeds),
		"list":    feeds,
		"boards":  boards,
		"country": country,
	})
}

func (s *Handler) handlePodcastEpisodes(w http.ResponseWriter, r *http.Request) {
	feedURL := r.URL.Query().Get("url")
	feedName := r.URL.Query().Get("name")
	feedID := r.URL.Query().Get("id")
	if feedURL != "" {
		feedID = feedName
	}
	feed, episodes, err := s.svc.PodcastEpisodes(r.Context(), feedID, feedURL)
	if err != nil {
		status := http.StatusBadGateway
		if errors.Is(err, source.ErrRestrictedURL) {
			status = http.StatusForbidden
		}
		writeJSONError(w, status, err.Error())
		return
	}
	list := formatPodcastEpisodes(episodes)
	writeJSON(w, http.StatusOK, map[string]any{
		"feed":  feed,
		"total": len(list),
		"list":  list,
	})
}

func (s *Handler) handleRadioResolve(w http.ResponseWriter, r *http.Request) {
	input := cmp.Or(r.URL.Query().Get("input"), r.URL.Query().Get("q"))
	if input == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少输入参数 input")
		return
	}
	country := r.URL.Query().Get("country")
	res, err := s.svc.ResolveRadioInput(r.Context(), input, country, 25)
	if err != nil {
		status := http.StatusBadGateway
		if errors.Is(err, netx.ErrRestrictedURL) {
			status = http.StatusForbidden
		}
		writeJSONError(w, status, err.Error())
		return
	}
	list := s.formatRadioItems(res.List, "", requestLang(r))
	writeJSON(w, http.StatusOK, map[string]any{
		"mode":        res.Mode,
		"total":       len(list),
		"list":        list,
		"contentType": res.ContentType,
	})
}

func (s *Handler) handlePodcastResolve(w http.ResponseWriter, r *http.Request) {
	input := cmp.Or(r.URL.Query().Get("input"), r.URL.Query().Get("q"))
	if input == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少输入参数 input")
		return
	}
	country := r.URL.Query().Get("country")
	res, err := s.svc.ResolvePodcastInput(r.Context(), input, country, 15)
	if err != nil {
		status := http.StatusBadGateway
		if errors.Is(err, source.ErrRestrictedURL) {
			status = http.StatusForbidden
		}
		writeJSONError(w, status, err.Error())
		return
	}
	out := map[string]any{"mode": res.Mode}
	if res.Mode == "single" && res.Feed != nil {
		eps := formatPodcastEpisodes(res.Episodes)
		out["feed"] = res.Feed
		out["episodes"] = eps
		out["total"] = len(eps)
	} else {
		out["list"] = res.List
		out["total"] = len(res.List)
	}
	writeJSON(w, http.StatusOK, out)
}

type episodeRespItem struct {
	Key       string `json:"key"`
	Title     string `json:"title"`
	Artist    string `json:"artist"`
	Duration  string `json:"duration"`
	PubDate   string `json:"pubDate,omitempty"`
	Pic       string `json:"pic,omitempty"`
	URL       string `json:"url"`
	DirectURL string `json:"directUrl,omitempty"`
}

func formatPodcastEpisodes(episodes []source.Episode) []episodeRespItem {
	list := make([]episodeRespItem, 0, len(episodes))
	for _, ep := range episodes {
		direct := ""
		if strings.HasPrefix(ep.AudioURL, "https://") || strings.HasPrefix(ep.AudioURL, "http://") {
			direct = ep.AudioURL
		}
		encoded := netx.EncodeStreamURL(ep.AudioURL)
		key := ep.Key
		if key == "" {
			key = "podcast:" + encoded
		}
		list = append(list, episodeRespItem{
			Key:       key,
			Title:     ep.Title,
			Artist:    ep.Artist,
			Duration:  ep.Duration,
			PubDate:   ep.PubDate,
			Pic:       ep.Pic,
			URL:       "/podcast/" + encoded,
			DirectURL: direct,
		})
	}
	return list
}

func (s *Handler) handleFeedStream(w http.ResponseWriter, r *http.Request) {
	status, err := s.svc.Radios.Proxy(w, r, r.PathValue("stream"))
	if err != nil {
		writeJSONError(w, status, err.Error())
	}
}
