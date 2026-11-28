package source

import (
	"context"
	"fmt"
	"net/http"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

func buildFeaturedFeeds(src PodcastSource) []Feed {
	var out []Feed
	seen := make(map[string]bool)
	for _, g := range src.Groups {
		for i, it := range g.Items {
			u := strings.TrimSpace(it.URL)
			name := strings.TrimSpace(it.Name)
			if name == "" || !isHTTPURL(u) || seen[u] {
				continue
			}
			seen[u] = true
			id := strings.TrimSpace(it.ID)
			if id == "" {
				id = fmt.Sprintf("pod-%d", len(out)+i+1)
			}
			out = append(out, Feed{
				ID:       id,
				Name:     name,
				Category: strings.TrimSpace(g.Name),
				URL:      u,
				Pic:      strings.TrimSpace(it.Pic),
				Source:   src.ID(),
			})
		}
	}
	return out
}

type podcastRunner struct {
	src         PodcastSource
	rootHeaders map[string]string
	cli         *http.Client

	mu        sync.RWMutex
	groups    map[string][]FeedBoard
	groupsExp map[string]time.Time
}

func newPodcastSpec(src PodcastSource, rootHeaders map[string]string, order int) PodcastSpec {
	r := &podcastRunner{
		src:         src,
		rootHeaders: rootHeaders,
		cli:         newSafeClient(),
		groups:      make(map[string][]FeedBoard),
		groupsExp:   make(map[string]time.Time),
	}
	spec := PodcastSpec{
		ID:        src.ID(),
		Name:      src.Name,
		NameEn:    src.En,
		Order:     order,
		HasRegion: src.Region || len(src.Regions) > 0,
		Regions:   slices.Clone(src.Regions),
	}
	if src.Boards != nil {
		spec.Boards = r.boards
	}
	if src.Search != nil {
		spec.Discover = r.discover
	}
	return spec
}

func (r *podcastRunner) fetchGroups(ctx context.Context, cc string, vars map[string]any) []FeedBoard {
	if r.src.Group == nil {
		return DefaultFeedBoards()
	}
	r.mu.RLock()
	if cached, ok := r.groups[cc]; ok && time.Now().Before(r.groupsExp[cc]) {
		out := append([]FeedBoard(nil), cached...)
		r.mu.RUnlock()
		return out
	}
	r.mu.RUnlock()

	op := r.src.Group
	hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
	data, _, err := doRequest(ctx, r.cli, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
	if err != nil {
		return DefaultFeedBoards()
	}

	var subs []FeedBoard
	if op.MapEntries != "" {
		if m, ok := QueryPath(data, op.MapEntries).(map[string]any); ok {
			for k, v := range m {
				id := EvalField(op.Map["id"], vars, v)
				if id == "" {
					id = k
				}
				name := EvalField(op.Map["name"], vars, v)
				if id != "" && name != "" {
					subs = append(subs, FeedBoard{ID: id, Name: name})
				}
			}
			sort.Slice(subs, func(i, j int) bool {
				a, _ := strconv.Atoi(subs[i].ID)
				b, _ := strconv.Atoi(subs[j].ID)
				return a < b
			})
		}
	} else if rawList, ok := QueryPath(data, op.List).([]any); ok {
		for _, it := range rawList {
			id := EvalField(op.Map["id"], vars, it)
			name := EvalField(op.Map["name"], vars, it)
			if id != "" && name != "" {
				subs = append(subs, FeedBoard{ID: id, Name: name})
			}
		}
	}
	if len(subs) == 0 {
		return DefaultFeedBoards()
	}
	out := append([]FeedBoard{{ID: "", Name: "全部"}}, subs...)
	r.mu.Lock()
	r.groups[cc] = out
	r.groupsExp[cc] = time.Now().Add(24 * time.Hour)
	r.mu.Unlock()
	return out
}

func (r *podcastRunner) boards(svc *PodcastService, ctx context.Context, country, genre string, limit int) ([]Feed, []FeedBoard, error) {
	cc := strings.ToLower(country)
	if len(cc) != 2 {
		cc = "cn"
	}
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	vars := baseVars("")
	vars["country"] = cc
	vars["tag"] = genre
	vars["limit"] = strconv.Itoa(limit)

	boards := r.fetchGroups(ctx, cc, vars)
	op := r.src.Boards
	var data any
	var mapSpec map[string]string
	var listPath string
	if len(op.Steps) > 0 {
		for i, st := range op.Steps {
			hdrs := mergeHeaders(vars, r.rootHeaders, st.Headers)
			respData, _, err := doRequest(ctx, r.cli, st.Method, st.URL, st.Query, st.Body, hdrs, "", false, false, vars)
			if err != nil {
				return nil, boards, err
			}
			if st.JoinIDs != "" {
				var ids []string
				switch v := QueryPath(respData, st.List).(type) {
				case []any:
					for _, item := range v {
						if id := EvalField(st.JoinIDs, vars, item); id != "" {
							ids = append(ids, id)
						}
					}
				case map[string]any:
					if id := EvalField(st.JoinIDs, vars, v); id != "" {
						ids = append(ids, id)
					}
				}
				if len(ids) == 0 {
					return []Feed{}, boards, nil
				}
				vars["ids"] = strings.Join(ids, ",")
			}
			if i == len(op.Steps)-1 {
				data = respData
				listPath = st.List
				mapSpec = st.Map
			}
		}
	} else {
		hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
		var err error
		data, _, err = doRequest(ctx, r.cli, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
		if err != nil {
			return nil, boards, err
		}
		listPath = op.List
		mapSpec = op.Map
	}
	return r.mapFeeds(data, listPath, mapSpec, vars), boards, nil
}

func (r *podcastRunner) discover(svc *PodcastService, ctx context.Context, country, keyword string, limit int) ([]Feed, error) {
	if keyword == "" {
		return []Feed{}, nil
	}
	if limit <= 0 || limit > 25 {
		limit = 15
	}
	cc := strings.ToLower(country)
	if len(cc) != 2 {
		cc = "cn"
	}
	vars := baseVars("")
	vars["country"] = cc
	vars["q"] = keyword
	vars["limit"] = strconv.Itoa(limit)
	op := r.src.Search
	hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
	data, _, err := doRequest(ctx, r.cli, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
	if err != nil {
		return nil, err
	}
	return r.mapFeeds(data, op.List, op.Map, vars), nil
}

func (r *podcastRunner) mapFeeds(data any, listPath string, fieldMap map[string]string, vars map[string]any) []Feed {
	rawList, _ := QueryPath(data, listPath).([]any)
	out := make([]Feed, 0, len(rawList))
	seen := make(map[string]bool)
	for _, item := range rawList {
		u := EvalField(fieldMap["url"], vars, item)
		name := EvalField(fieldMap["name"], vars, item)
		if name == "" || !isHTTPURL(u) || seen[u] {
			continue
		}
		seen[u] = true
		out = append(out, Feed{
			ID:       EvalField(fieldMap["id"], vars, item),
			Name:     name,
			Category: EvalField(fieldMap["cat"], vars, item),
			URL:      u,
			Pic:      EvalField(fieldMap["pic"], vars, item),
			Source:   r.src.ID(),
		})
	}
	return out
}
