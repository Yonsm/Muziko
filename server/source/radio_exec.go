package source

import (
	"cmp"
	"context"
	"net/http"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

func buildFeaturedStations(src RadioSource) []Station {
	var out []Station
	seen := make(map[string]bool)
	for _, g := range src.Groups {
		base := cmp.Or(g.Base, src.Base)
		for _, it := range g.Items {
			u := strings.TrimSpace(it.URL)
			if u == "" {
				continue
			}
			if !isHTTPURL(u) && base != "" {
				u = strings.TrimRight(base, "/") + "/" + strings.TrimLeft(u, "/")
			}
			if !isHTTPURL(u) || seen[u] {
				continue
			}
			seen[u] = true
			out = append(out, Station{
				Name:     strings.TrimSpace(it.Name),
				URL:      u,
				Category: strings.TrimSpace(g.Name),
				Pic:      strings.TrimSpace(it.Pic),
				Codec:    cmp.Or(strings.TrimSpace(it.Codec), strings.TrimSpace(g.Codec), inferCodec(u), "MP3"),
				Bitrate:  cmp.Or(it.Br, g.Br, 64),
				Country:  cmp.Or(strings.TrimSpace(it.Country), strings.TrimSpace(g.Country), "CN"),
				Source:   cmp.Or(strings.TrimSpace(it.Src), strings.TrimSpace(g.Src), src.ID()),
				Tags:     strings.TrimSpace(it.Tags),
			})
		}
	}
	return out
}

type radioRunner struct {
	src         RadioSource
	rootHeaders map[string]string
	cli         *http.Client

	mu           sync.RWMutex
	groups       []FeedBoard
	groupsExp    time.Time
	countries    []Country
	countriesExp time.Time
	allStations  []Station
	allExp       time.Time
}

func newRadioSpec(src RadioSource, rootHeaders map[string]string, order int) RadioSpec {
	r := &radioRunner{
		src:         src,
		rootHeaders: rootHeaders,
		cli:         newSafeClient(),
	}
	spec := RadioSpec{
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

func (r *radioRunner) fetchGroups(ctx context.Context, vars map[string]any) []FeedBoard {
	if r.src.Group == nil {
		return DefaultFeedBoards()
	}
	r.mu.RLock()
	if len(r.groups) > 0 && time.Now().Before(r.groupsExp) {
		out := append([]FeedBoard(nil), r.groups...)
		r.mu.RUnlock()
		return out
	}
	r.mu.RUnlock()

	op := r.src.Group
	hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
	data, _, err := doWithHosts(ctx, r.cli, r.src.Hosts, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
	if err != nil {
		return DefaultFeedBoards()
	}
	rawList, _ := QueryPath(data, op.List).([]any)
	out := make([]FeedBoard, 0, len(rawList)+1)
	if r.src.Region || len(r.src.Regions) > 0 {
		out = append(out, FeedBoard{ID: "", Name: "全部"})
	}
	seen := make(map[string]bool)
	for _, it := range rawList {
		id := EvalField(op.Map["id"], vars, it)
		name := EvalField(op.Map["name"], vars, it)
		if id == "" || name == "" || seen[id] {
			continue
		}
		seen[id] = true
		out = append(out, FeedBoard{ID: id, Name: name})
	}
	if len(out) > 0 {
		r.mu.Lock()
		r.groups = out
		r.groupsExp = time.Now().Add(12 * time.Hour)
		r.mu.Unlock()
	}
	return out
}

func (r *radioRunner) fetchCountries(ctx context.Context, vars map[string]any) []Country {
	if r.src.Countries == nil {
		return nil
	}
	r.mu.RLock()
	if len(r.countries) > 0 && time.Now().Before(r.countriesExp) {
		out := append([]Country(nil), r.countries...)
		r.mu.RUnlock()
		return out
	}
	r.mu.RUnlock()

	op := r.src.Countries
	hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
	data, _, err := doWithHosts(ctx, r.cli, r.src.Hosts, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
	if err != nil {
		return nil
	}
	rawList, _ := QueryPath(data, op.List).([]any)
	out := make([]Country, 0, len(rawList))
	seen := make(map[string]bool)
	for _, it := range rawList {
		code := EvalField(op.Map["code"], vars, it)
		name := EvalField(op.Map["name"], vars, it)
		cnt, _ := strconv.Atoi(EvalField(op.Map["count"], vars, it))
		if len(code) != 2 || seen[code] || cnt <= 0 {
			continue
		}
		seen[code] = true
		out = append(out, Country{Code: code, Name: cmp.Or(name, code), Count: cnt})
	}
	if len(out) > 0 {
		r.mu.Lock()
		r.countries = out
		r.countriesExp = time.Now().Add(24 * time.Hour)
		r.mu.Unlock()
	}
	return out
}

func (r *radioRunner) boards(svc *RadioService, ctx context.Context, country, tag string, limit int) ([]Station, []FeedBoard, []Country, error) {
	if limit <= 0 || limit > 60 {
		limit = 30
	}
	cc := strings.ToUpper(strings.TrimSpace(country))
	if cc == strings.ToUpper(r.src.ID()) || cc == "GLOBAL" {
		cc = ""
	}
	vars := baseVars("")
	vars["country"] = cc
	vars["tag"] = tag
	vars["limit"] = strconv.Itoa(limit)
	vars["page"] = "1"

	boards := r.fetchGroups(ctx, vars)
	countries := r.fetchCountries(ctx, vars)

	// 若未指定 tag 且首分类非空，默认选中首分类
	if tag == "" && len(boards) > 0 && boards[0].ID != "" {
		tag = boards[0].ID
		vars["tag"] = tag
		vars["tagName"] = boards[0].Name
	} else {
		for _, b := range boards {
			if strings.EqualFold(b.ID, tag) || strings.EqualFold(b.Name, tag) {
				tag = b.ID
				vars["tag"] = b.ID
				vars["tagName"] = b.Name
				break
			}
		}
	}

	op := r.src.Boards
	// 支持 groupBy（全量频道缓存后按字段聚合并过滤）
	if op.GroupBy != "" {
		all, err := r.fetchAllGrouped(ctx, op, vars)
		if err != nil {
			return nil, DefaultFeedBoards(), countries, err
		}
		boards = groupBoardsFromStations(all)
		out := all
		if tag != "" {
			out = make([]Station, 0, len(all))
			for _, st := range all {
				if strings.Contains(strings.ToLower(st.Category+" "+st.Tags), strings.ToLower(tag)) {
					out = append(out, st)
				}
			}
		}
		if len(out) > limit {
			out = out[:limit]
		}
		return out, boards, countries, nil
	}

	hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
	data, _, err := doWithHosts(ctx, r.cli, r.src.Hosts, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
	if err != nil {
		return nil, boards, countries, err
	}
	out := r.mapStations(data, op, vars, limit)
	return out, boards, countries, nil
}

func (r *radioRunner) fetchAllGrouped(ctx context.Context, op *FeedOpSpec, vars map[string]any) ([]Station, error) {
	r.mu.RLock()
	if len(r.allStations) > 0 && time.Now().Before(r.allExp) {
		out := append([]Station(nil), r.allStations...)
		r.mu.RUnlock()
		return out, nil
	}
	r.mu.RUnlock()

	hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
	data, _, err := doWithHosts(ctx, r.cli, r.src.Hosts, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
	if err != nil {
		return nil, err
	}
	out := r.mapStations(data, op, vars, 0)
	if len(out) > 0 {
		r.mu.Lock()
		r.allStations = out
		r.allExp = time.Now().Add(time.Hour)
		r.mu.Unlock()
	}
	return out, nil
}

func (r *radioRunner) discover(svc *RadioService, ctx context.Context, country, keyword string, limit int) ([]Station, error) {
	keyword = strings.TrimSpace(keyword)
	if keyword == "" {
		return []Station{}, nil
	}
	if limit <= 0 || limit > 40 {
		limit = 25
	}
	cc := strings.ToUpper(strings.TrimSpace(country))
	if len(cc) != 2 {
		cc = ""
	}
	vars := baseVars("")
	vars["q"] = keyword
	vars["country"] = cc
	vars["limit"] = strconv.Itoa(limit)
	op := r.src.Search
	hdrs := mergeHeaders(vars, r.rootHeaders, op.Headers)
	data, _, err := doWithHosts(ctx, r.cli, r.src.Hosts, http.MethodGet, op.URL, op.Query, nil, hdrs, "", false, false, vars)
	if err != nil {
		return nil, err
	}
	if len(op.Map) == 0 && r.src.Boards != nil {
		cp := *op
		cp.Map = r.src.Boards.Map
		op = &cp
	}
	return r.mapStations(data, op, vars, limit), nil
}

func (r *radioRunner) mapStations(data any, op *FeedOpSpec, vars map[string]any, limit int) []Station {
	rawList, _ := QueryPath(data, op.List).([]any)
	type ranked struct {
		st  Station
		val int
	}
	sortField := strings.TrimPrefix(op.Sort, "-")
	desc := strings.HasPrefix(op.Sort, "-")

	list := make([]ranked, 0, len(rawList))
	seen := make(map[string]bool)
	for _, item := range rawList {
		name := EvalField(op.Map["name"], vars, item)
		u := EvalField(op.Map["url"], vars, item)
		if name == "" || !isHTTPURL(u) || strings.Contains(strings.ToLower(u), ".m3u8") || seen[u] {
			continue
		}
		seen[u] = true
		br, _ := strconv.Atoi(EvalField(op.Map["br"], vars, item))
		sv := 0
		if sortField != "" {
			sv, _ = strconv.Atoi(EvalField(sortField, vars, item))
		}
		list = append(list, ranked{
			st: Station{
				Name:     name,
				URL:      u,
				Category: EvalField(op.Map["cat"], vars, item),
				Pic:      EvalField(op.Map["pic"], vars, item),
				Codec:    EvalField(op.Map["codec"], vars, item),
				Bitrate:  br,
				Country:  EvalField(op.Map["country"], vars, item),
				Source:   r.src.ID(),
				Tags:     EvalField(op.Map["tags"], vars, item),
			},
			val: sv,
		})
	}
	if sortField != "" {
		sort.Slice(list, func(i, j int) bool {
			if desc {
				return list[i].val > list[j].val
			}
			return list[i].val < list[j].val
		})
	}
	if limit > 0 && len(list) > limit {
		list = list[:limit]
	}
	out := make([]Station, len(list))
	for i, it := range list {
		out[i] = it.st
	}
	return out
}

func groupBoardsFromStations(stations []Station) []FeedBoard {
	counts, labels := make(map[string]int), make(map[string]string)
	for _, st := range stations {
		for _, g := range strings.Split(st.Category, "/") {
			if g = strings.TrimSpace(g); g != "" && g != "国际" {
				low := strings.ToLower(g)
				counts[low]++
				if labels[low] == "" {
					labels[low] = g
				}
			}
		}
	}
	keys := make([]string, 0, len(counts))
	for k := range counts {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool {
		if counts[keys[i]] != counts[keys[j]] {
			return counts[keys[i]] > counts[keys[j]]
		}
		return keys[i] < keys[j]
	})
	out := []FeedBoard{{ID: "", Name: "全部"}}
	for _, k := range keys {
		out = append(out, FeedBoard{ID: k, Name: labels[k]})
		if len(out) >= 16 {
			break
		}
	}
	return out
}
