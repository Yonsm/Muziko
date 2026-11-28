package service

import (
	"cmp"
	"math"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"muziko/netx"
	"muziko/source"
)

// LyricLine 表示单行同步歌词（时间秒 + 文本）。
type LyricLine struct {
	Time float64 `json:"t"`
	Text string  `json:"text"`
}

// NormalizeLang 将语言标识（如 "zh-CN"、"en-US"、"Accept-Language"）归约为 "zh" 或 "en"（默认 "zh"）。
func NormalizeLang(raw string) string {
	low := strings.ToLower(strings.TrimSpace(strings.Split(raw, ",")[0]))
	if low == "" || strings.HasPrefix(low, "zh") {
		return "zh"
	}
	return "en"
}

var radioCategoryEn = map[string]string{
	"电台": "Radio", "音乐": "Music", "国际": "Global", "交通": "Traffic", "新闻": "News",
	"文艺": "Arts", "综合": "General", "爵士": "Jazz", "古典": "Classical",
	"轻音": "Ambient", "摇滚": "Rock", "电子": "Electronic", "怀旧": "Oldies",
	"谈话": "Talk", "英语": "English", "自定义": "Custom",
}

// LocalizeRadioCategory 按语言返回电台分类展示名（空值兜底为「电台」/ "Radio"）。
func LocalizeRadioCategory(cat, lang string) string {
	cat = cmp.Or(cat, "电台")
	if NormalizeLang(lang) == "zh" {
		return cat
	}
	return cmp.Or(radioCategoryEn[cat], cat)
}

// LocalizeRadioStations 按语言转换电台列表的 Category 字段。
func LocalizeRadioStations(stations []source.Station, lang string) []source.Station {
	out := slices.Clone(stations)
	for i := range out {
		out[i].Category = LocalizeRadioCategory(out[i].Category, lang)
	}
	return out
}

// PastedURL 描述用户输入中解析出的粘贴地址（「名称 URL」或纯 URL）。
type PastedURL struct {
	Name   string
	URL    string
	IsJSON bool
}

// ParsePastedURL 解析「名称 https://...」或纯 http(s):// 地址；非 URL 时返回 ok=false。
func ParsePastedURL(raw string) (PastedURL, bool) {
	s := strings.TrimSpace(raw)
	if s == "" || !strings.Contains(s, "://") {
		return PastedURL{}, false
	}
	low := strings.ToLower(s)
	pos := strings.Index(low, "https://")
	if p := strings.Index(low, "http://"); p >= 0 && (pos < 0 || p < pos) {
		pos = p
	}
	if pos < 0 {
		return PastedURL{}, false
	}
	if pos > 0 && !unicode.IsSpace(rune(s[pos-1])) {
		return PastedURL{}, false
	}
	rawURL := strings.TrimSpace(s[pos:])
	if strings.ContainsAny(rawURL, " \t\r\n") {
		return PastedURL{}, false
	}
	u, err := url.Parse(rawURL)
	if err != nil || u.Host == "" {
		return PastedURL{}, false
	}
	name := strings.TrimSpace(s[:pos])
	isJSON := strings.HasSuffix(strings.ToLower(u.Path), ".json")
	return PastedURL{Name: name, URL: rawURL, IsJSON: isJSON}, true
}

// FallbackURLTitle 在用户未指定名称时从 URL 主机名推导默认标题。
func FallbackURLTitle(rawURL, fallback string) string {
	if u, err := url.Parse(strings.TrimSpace(rawURL)); err == nil && u.Hostname() != "" {
		return u.Hostname()
	}
	return fallback
}

// normTrackKey 归一化曲名与歌手用于全源搜索去重。
func normTrackKey(title, artist string) string {
	clean := func(s string) string {
		var b strings.Builder
		for _, r := range strings.ToLower(s) {
			if unicode.IsLetter(r) || unicode.IsDigit(r) {
				b.WriteRune(r)
			}
		}
		return b.String()
	}
	return clean(title) + "|" + clean(artist)
}

// RankAndDedupOnline 对全源聚合搜索结果按「歌名|歌手」去重，并将可播曲目排在未解锁 VIP 之前。
func RankAndDedupOnline(tracks []source.Track, limit int) []source.Track {
	playable := func(t source.Track) bool { return t.VIPTag == "" || t.VIPPlayable }
	seen := make(map[string]int, len(tracks))
	dedup := make([]source.Track, 0, len(tracks))
	for _, it := range tracks {
		k := normTrackKey(it.Title, it.Artist)
		if strings.HasPrefix(k, "|") {
			k = it.Source + ":" + it.RID
		}
		if idx, ok := seen[k]; ok {
			if !playable(dedup[idx]) && playable(it) {
				dedup[idx] = it
			}
			continue
		}
		seen[k] = len(dedup)
		dedup = append(dedup, it)
	}
	out := make([]source.Track, 0, min(len(dedup), limit))
	var locked []source.Track
	for _, it := range dedup {
		if playable(it) {
			out = append(out, it)
		} else {
			locked = append(locked, it)
		}
	}
	out = append(out, locked...)
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

// FillOnlineThumbs 为在线曲目列表就地补齐封面缩略图。
func FillOnlineThumbs(tracks []source.Track) {
	for i := range tracks {
		if tracks[i].Pic != "" {
			tracks[i].Pic = strings.TrimSpace(tracks[i].Pic)
		}
	}
}

// FillRadioMeta 为电台列表补齐默认来源、国家码与跨端 key。
func FillRadioMeta(stations []source.Station, fallbackSource, fallbackCountry string) {
	for i := range stations {
		stations[i].Source = cmp.Or(stations[i].Source, fallbackSource)
		if fallbackCountry != "" {
			stations[i].Country = cmp.Or(stations[i].Country, fallbackCountry)
		}
		if stations[i].Key == "" && stations[i].URL != "" {
			stations[i].Key = "radio:" + netx.EncodeStreamURL(stations[i].URL)
		}
	}
}

// FillPodcastFeeds 为播客频道列表补齐来源。
func FillPodcastFeeds(feeds []source.Feed, fallbackSource string) {
	for i := range feeds {
		feeds[i].Source = cmp.Or(feeds[i].Source, fallbackSource)
	}
}

// FillPodcastEpisodes 为播客单集列表补齐跨端 key。
func FillPodcastEpisodes(episodes []source.Episode) {
	for i := range episodes {
		if episodes[i].Key == "" && episodes[i].AudioURL != "" {
			episodes[i].Key = "podcast:" + netx.EncodeStreamURL(episodes[i].AudioURL)
		}
	}
}

// ParseLRC 解析标准 LRC 歌词，支持一行多时间戳并按时间稳定排序。
func ParseLRC(raw string) []LyricLine {
	var out []LyricLine
	for _, line := range strings.Split(raw, "\n") {
		rest := strings.TrimSpace(line)
		var ts []float64
		for strings.HasPrefix(rest, "[") {
			end := strings.IndexByte(rest, ']')
			if end < 4 {
				break
			}
			minsStr, secStr, ok := strings.Cut(rest[1:end], ":")
			if !ok {
				break
			}
			mins, err1 := strconv.Atoi(minsStr)
			secs, err2 := strconv.ParseFloat(secStr, 64)
			if err1 != nil || err2 != nil || mins < 0 || secs < 0 {
				break
			}
			ts = append(ts, math.Round((float64(mins*60)+secs)*1000)/1000)
			rest = rest[end+1:]
		}
		if text := strings.TrimSpace(rest); len(ts) > 0 && text != "" {
			for _, t := range ts {
				out = append(out, LyricLine{Time: t, Text: text})
			}
		}
	}
	slices.SortStableFunc(out, func(a, b LyricLine) int { return cmp.Compare(a.Time, b.Time) })
	return out
}
