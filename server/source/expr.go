package source

import (
	"crypto/md5"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"html"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

var htmlTagRe = regexp.MustCompile(`<[^>]+>`)

// ExpandTemplate 展开字符串中的 {var|pipe1|pipe2} 和 {md5:...} 占位符。
func ExpandTemplate(tmpl string, vars map[string]any, data any) string {
	if !strings.Contains(tmpl, "{") {
		return tmpl
	}
	var out strings.Builder
	i := 0
	for i < len(tmpl) {
		start := strings.IndexByte(tmpl[i:], '{')
		if start < 0 {
			out.WriteString(tmpl[i:])
			break
		}
		out.WriteString(tmpl[i : i+start])
		// 找到匹配的 '}'，支持嵌套花括号（例如 {md5:{q}salt}）
		pos := i + start + 1
		depth := 1
		for pos < len(tmpl) && depth > 0 {
			switch tmpl[pos] {
			case '{':
				depth++
			case '}':
				depth--
			}
			pos++
		}
		if depth != 0 {
			out.WriteString(tmpl[i+start:])
			break
		}
		expr := tmpl[i+start+1 : pos-1]
		out.WriteString(evalExpr(expr, vars, data))
		i = pos
	}
	return out.String()
}

func evalExpr(expr string, vars map[string]any, data any) string {
	if strings.HasPrefix(expr, "md5:") {
		inner := ExpandTemplate(expr[4:], vars, data)
		sum := md5.Sum([]byte(inner))
		return hex.EncodeToString(sum[:])
	}
	parts := splitPipes(expr)
	if len(parts) == 0 {
		return ""
	}
	val := resolveValue(strings.TrimSpace(parts[0]), vars, data)
	for _, p := range parts[1:] {
		val = applyPipe(val, strings.TrimSpace(p), vars, data)
	}
	return valStr(val)
}

// splitPipes 按顶层 '|' 分割管道（忽略 '||' 备选语法和嵌套 '{}' 内部的 '|'）。
func splitPipes(expr string) []string {
	var parts []string
	depth := 0
	last := 0
	for i := 0; i < len(expr); i++ {
		switch expr[i] {
		case '{':
			depth++
		case '}':
			if depth > 0 {
				depth--
			}
		case '|':
			if depth == 0 {
				if i+1 < len(expr) && expr[i+1] == '|' {
					i++ // 跳过 '||'
					continue
				}
				parts = append(parts, expr[last:i])
				last = i + 1
			}
		}
	}
	parts = append(parts, expr[last:])
	return parts
}

func resolveValue(key string, vars map[string]any, data any) any {
	// 支持 "a || b || c" 备选路径
	if strings.Contains(key, "||") {
		for _, alt := range strings.Split(key, "||") {
			v := resolveSingle(strings.TrimSpace(alt), vars, data)
			if s := strings.TrimSpace(valStr(v)); s != "" {
				return v
			}
		}
		return ""
	}
	return resolveSingle(key, vars, data)
}

func resolveSingle(key string, vars map[string]any, data any) any {
	if key == "" {
		return ""
	}
	if strings.HasPrefix(key, "cookie:") {
		ckName := strings.TrimSpace(key[len("cookie:"):])
		if cookie, _ := vars["cookie"].(string); cookie != "" {
			return extractCookieVal(cookie, ckName)
		}
		return ""
	}
	if vars != nil {
		if v, ok := vars[key]; ok {
			return v
		}
	}
	if data != nil {
		if v := QueryPath(data, key); v != nil {
			return v
		}
	}
	// 字面量常量（无 '.' 且无 '[' 且不在 vars/data 中）
	if !strings.ContainsAny(key, ".[]") && vars != nil {
		// 仅当明确不是已知变量名时，在 EvalField 中处理字面量
		return nil
	}
	return nil
}

// EvalField 解析映射字段规则（支持路径、|| 备选、管道、模板、或纯字面量）。
func EvalField(rule string, vars map[string]any, data any) string {
	rule = strings.TrimSpace(rule)
	if rule == "" {
		return ""
	}
	if strings.Contains(rule, "{") {
		return ExpandTemplate(rule, vars, data)
	}
	parts := splitPipes(rule)
	expr := strings.TrimSpace(parts[0])
	val := resolveValue(expr, vars, data)
	if val == nil && !strings.ContainsAny(expr, ".[]|") && !strings.HasPrefix(expr, "cookie:") {
		if _, inVars := vars[expr]; !inVars && data != nil {
			if m, ok := data.(map[string]any); ok {
				if _, inData := m[expr]; !inData {
					val = expr
				}
			}
		}
	}
	for _, p := range parts[1:] {
		val = applyPipe(val, strings.TrimSpace(p), vars, data)
	}
	return strings.TrimSpace(valStr(val))
}

func applyPipe(val any, pipe string, vars map[string]any, data any) any {
	s := valStr(val)
	switch {
	case pipe == "upper":
		return strings.ToUpper(s)
	case pipe == "lower":
		return strings.ToLower(s)
	case pipe == "https":
		if strings.HasPrefix(s, "//") {
			return "https:" + s
		}
		if strings.HasPrefix(s, "http://") {
			return "https://" + strings.TrimPrefix(s, "http://")
		}
		return s
	case pipe == "text":
		s = htmlTagRe.ReplaceAllString(s, "")
		s = html.UnescapeString(s)
		return strings.TrimSpace(strings.Join(strings.Fields(s), " "))
	case pipe == "digits":
		var b strings.Builder
		for i := 0; i < len(s); i++ {
			if s[i] >= '0' && s[i] <= '9' {
				b.WriteByte(s[i])
			}
		}
		return b.String()
	case pipe == "int":
		if s == "" {
			return 0
		}
		if f, err := strconv.ParseFloat(s, 64); err == nil {
			return int64(f)
		}
		return 0
	case pipe == "ms":
		if f, err := strconv.ParseFloat(s, 64); err == nil && f > 0 {
			sec := int(f) / 1000
			return fmt.Sprintf("%02d:%02d", sec/60, sec%60)
		}
		return ""
	case pipe == "sec":
		if f, err := strconv.ParseFloat(s, 64); err == nil && f > 0 {
			sec := int(f)
			return fmt.Sprintf("%02d:%02d", sec/60, sec%60)
		}
		return ""
	case pipe == "dur":
		parts := strings.Split(strings.TrimSpace(s), ":")
		if len(parts) == 2 {
			m, e1 := strconv.Atoi(parts[0])
			sec, e2 := strconv.Atoi(parts[1])
			if e1 == nil && e2 == nil {
				return fmt.Sprintf("%02d:%02d", m, sec)
			}
		}
		return s
	case pipe == "b64":
		if b, err := base64.StdEncoding.DecodeString(strings.TrimSpace(s)); err == nil {
			return string(b)
		}
		return s
	case pipe == "url":
		return url.QueryEscape(s)
	case pipe == "hash33" || pipe == "gtk":
		var h uint32
		if pipe == "gtk" {
			h = 5381
		}
		for i := 0; i < len(s); i++ {
			h = (h*33 + uint32(s[i])) & 0x7fffffff
		}
		return strconv.FormatUint(uint64(h), 10)
	case pipe == "kwsecret":
		return kuwoSecret(s, defaultKuwoSecretKey)
	case strings.HasPrefix(pipe, "kwsecret:"):
		return kuwoSecret(s, pipe[9:])
	case strings.HasPrefix(pipe, "qparam:"):
		if u, err := url.Parse(s); err == nil {
			return u.Query().Get(pipe[7:])
		}
		return ""
	case pipe == "lrc":
		return formatTimedLRC(val)
	case strings.HasPrefix(pipe, "trim:"):
		return strings.TrimPrefix(s, pipe[5:])
	case strings.HasPrefix(pipe, "prefix:"):
		if s == "" || strings.HasPrefix(s, "http://") || strings.HasPrefix(s, "https://") {
			return s
		}
		return pipe[7:] + strings.TrimPrefix(s, "/")
	case strings.HasPrefix(pipe, "suffix:"):
		if s == "" {
			return ""
		}
		return s + pipe[7:]
	case strings.HasPrefix(pipe, "or:"):
		if strings.TrimSpace(s) != "" {
			return s
		}
		fb := pipe[3:]
		if strings.Contains(fb, "{") {
			return ExpandTemplate(fb, vars, data)
		}
		return fb
	case strings.HasPrefix(pipe, "bool:"):
		if strings.TrimSpace(s) != "" {
			return pipe[5:]
		}
		return ""
	case strings.HasPrefix(pipe, "replace:"):
		args := strings.SplitN(pipe[8:], ":", 2)
		if len(args) == 2 {
			return strings.ReplaceAll(s, args[0], args[1])
		}
		return s
	case strings.HasPrefix(pipe, "size:"):
		return strings.ReplaceAll(s, "{size}", pipe[5:])
	case strings.HasPrefix(pipe, "before:"):
		if idx := strings.Index(s, pipe[7:]); idx >= 0 {
			return strings.TrimSpace(s[:idx])
		}
		return ""
	case strings.HasPrefix(pipe, "after:"):
		if idx := strings.Index(s, pipe[6:]); idx >= 0 {
			return strings.TrimSpace(s[idx+len(pipe[6:]):])
		}
		return s
	case strings.HasPrefix(pipe, "map:"):
		for _, pair := range strings.Split(pipe[4:], ",") {
			k, v, ok := strings.Cut(pair, "=")
			if ok && k == s {
				return v
			}
		}
		return s
	}
	return s
}

func formatTimedLRC(val any) string {
	arr, ok := val.([]any)
	if !ok || len(arr) == 0 {
		return ""
	}
	var b strings.Builder
	for _, item := range arr {
		m, ok := item.(map[string]any)
		if !ok {
			continue
		}
		line := strings.TrimSpace(valStr(m["lineLyric"]))
		if line == "" {
			continue
		}
		sec, err := strconv.ParseFloat(valStr(m["time"]), 64)
		if err != nil {
			continue
		}
		minPart := int(sec) / 60
		secPart := sec - float64(minPart*60)
		fmt.Fprintf(&b, "[%02d:%05.2f]%s\n", minPart, secPart, line)
	}
	return strings.TrimSpace(b.String())
}

// QueryPath 在解码后的 JSON 结构上执行路径查询：支持 a || b 备选路径、a.b[0].c、[*]、[*][*] 与 $ 根数组。
func QueryPath(data any, path string) any {
	path = strings.TrimSpace(path)
	if path == "" || data == nil {
		return nil
	}
	if strings.Contains(path, "||") {
		for _, alt := range strings.Split(path, "||") {
			if v := QueryPath(data, alt); v != nil {
				if arr, ok := v.([]any); ok && len(arr) == 0 {
					continue
				}
				return v
			}
		}
		return nil
	}
	if path == "$" {
		return data
	}
	segs := parsePathSegments(path)
	return evalSegments(data, segs)
}

type pathSeg struct {
	key     string
	idx     int
	hasIdx  bool
	wild    bool
	eqKey   string
	eqVal   string
}

func parsePathSegments(path string) []pathSeg {
	var segs []pathSeg
	i := 0
	for i < len(path) {
		if path[i] == '.' {
			i++
			continue
		}
		if path[i] == '[' {
			end := strings.IndexByte(path[i:], ']')
			if end < 0 {
				break
			}
			inner := path[i+1 : i+end]
			if inner == "*" {
				segs = append(segs, pathSeg{wild: true})
			} else if ek, ev, ok := strings.Cut(inner, "="); ok {
				segs = append(segs, pathSeg{eqKey: strings.TrimSpace(ek), eqVal: strings.TrimSpace(ev)})
			} else if n, err := strconv.Atoi(inner); err == nil {
				segs = append(segs, pathSeg{idx: n, hasIdx: true})
			}
			i += end + 1
			continue
		}
		end := i
		for end < len(path) && path[end] != '.' && path[end] != '[' {
			end++
		}
		segs = append(segs, pathSeg{key: path[i:end]})
		i = end
	}
	return segs
}

func evalSegments(cur any, segs []pathSeg) any {
	if len(segs) == 0 || cur == nil {
		return cur
	}
	seg := segs[0]
	rest := segs[1:]
	switch {
	case seg.wild:
		arr, ok := cur.([]any)
		if !ok {
			return nil
		}
		var out []any
		for _, item := range arr {
			v := evalSegments(item, rest)
			if v == nil {
				continue
			}
			if len(rest) > 0 && rest[0].wild {
				if sub, ok := v.([]any); ok {
					out = append(out, sub...)
					continue
				}
			}
			out = append(out, v)
		}
		return out
	case seg.eqKey != "":
		arr, ok := cur.([]any)
		if !ok {
			return nil
		}
		for _, item := range arr {
			if m, ok := item.(map[string]any); ok && valStr(m[seg.eqKey]) == seg.eqVal {
				return evalSegments(item, rest)
			}
		}
		return nil
	case seg.hasIdx:
		arr, ok := cur.([]any)
		if !ok || seg.idx < 0 || seg.idx >= len(arr) {
			return nil
		}
		return evalSegments(arr[seg.idx], rest)
	default:
		m, ok := cur.(map[string]any)
		if !ok {
			return nil
		}
		return evalSegments(m[seg.key], rest)
	}
}

func valStr(v any) string {
	switch x := v.(type) {
	case nil:
		return ""
	case string:
		return x
	case float64:
		if x == float64(int64(x)) {
			return strconv.FormatInt(int64(x), 10)
		}
		return strconv.FormatFloat(x, 'f', -1, 64)
	case int:
		return strconv.Itoa(x)
	case int64:
		return strconv.FormatInt(x, 10)
	case bool:
		return strconv.FormatBool(x)
	case []any:
		parts := make([]string, 0, len(x))
		for _, it := range x {
			if s := strings.TrimSpace(valStr(it)); s != "" {
				parts = append(parts, s)
			}
		}
		return strings.Join(parts, "、")
	case map[string]any:
		for _, k := range []string{"title", "name", "label"} {
			if s := strings.TrimSpace(valStr(x[k])); s != "" {
				return s
			}
		}
		return ""
	default:
		return fmt.Sprint(x)
	}
}

// ExpandBody 递归展开 JSON 对象/数组模板中的占位符（若字符串仅含 {var|int} 则转为数字）。
func ExpandBody(tmpl any, vars map[string]any) any {
	switch v := tmpl.(type) {
	case string:
		if strings.HasPrefix(v, "{") && strings.HasSuffix(v, "}") && strings.Count(v, "{") == 1 {
			key := strings.TrimSpace(v[1 : len(v)-1])
			if raw, ok := vars[key]; ok {
				switch raw.(type) {
				case []any, map[string]any:
					return raw
				}
			}
			if strings.HasSuffix(v, "|int}") {
				s := ExpandTemplate(v, vars, nil)
				if n, err := strconv.ParseInt(s, 10, 64); err == nil {
					return n
				}
			}
		}
		return ExpandTemplate(v, vars, nil)
	case map[string]any:
		out := make(map[string]any, len(v))
		for k, val := range v {
			out[k] = ExpandBody(val, vars)
		}
		return out
	case []any:
		out := make([]any, len(v))
		for i, val := range v {
			out[i] = ExpandBody(val, vars)
		}
		return out
	default:
		return v
	}
}

// EvalOK 校验响应 JSON 是否满足 ok 条件（例如 {"code": 200}）。
func EvalOK(data any, okMap map[string]any) bool {
	if len(okMap) == 0 {
		return true
	}
	for k, expected := range okMap {
		got := QueryPath(data, k)
		if !valuesEqual(got, expected) {
			return false
		}
	}
	return true
}

func valuesEqual(a, b any) bool {
	if a == nil && b == nil {
		return true
	}
	if ab, ok := a.(bool); ok {
		if bb, ok := b.(bool); ok {
			return ab == bb
		}
	}
	return strings.TrimSpace(valStr(a)) == strings.TrimSpace(valStr(b))
}

func extractCookieVal(cookie, key string) string {
	key = strings.ToLower(strings.TrimSpace(key))
	for _, part := range strings.Split(cookie, ";") {
		k, v, ok := strings.Cut(strings.TrimSpace(part), "=")
		if ok && strings.ToLower(strings.TrimSpace(k)) == key {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

const defaultKuwoSecretKey = "Hm_Iuvt_cdb524f42f23cer9b268564v7y735ewrq2324"

func kuwoSecret(t, key string) string {
	t = strings.TrimSpace(t)
	if t == "" {
		return ""
	}
	if key == "" {
		key = defaultKuwoSecretKey
	}
	var rb [4]byte
	_, _ = rand.Read(rb[:])
	d := int64(binary.BigEndian.Uint32(rb[:])) % 100000000
	return kuwoSecretWithRand(t, key, d)
}

func jsParseLeadingInt(s string) float64 {
	i := 0
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		i++
	}
	if i == 0 {
		return 0
	}
	f, _ := strconv.ParseFloat(s[:i], 64)
	return f
}

func kuwoSecretWithRand(t, key string, d int64) string {
	if t == "" || key == "" {
		return ""
	}
	var nb strings.Builder
	for i := 0; i < len(key); i++ {
		nb.WriteString(strconv.Itoa(int(key[i])))
	}
	n := nb.String()
	o := len(n) / 5
	var rb strings.Builder
	for k := 1; k <= 5; k++ {
		if idx := k * o; idx < len(n) {
			rb.WriteByte(n[idx])
		}
	}
	r, err := strconv.ParseInt(rb.String(), 10, 64)
	if err != nil || r < 2 {
		return ""
	}
	c := int64((len(key) + 1) / 2)
	const l int64 = (1 << 31) - 1
	n += strconv.FormatInt(d, 10)
	for len(n) > 10 {
		sum := jsParseLeadingInt(n[:10]) + jsParseLeadingInt(n[10:])
		if sum >= 1e21 {
			n = strconv.FormatFloat(sum, 'e', -1, 64)
		} else {
			n = strconv.FormatInt(int64(sum), 10)
		}
	}
	nv, _ := strconv.ParseInt(n, 10, 64)
	nv = (r*nv + c) % l
	var out strings.Builder
	out.Grow(len(t)*2 + 8)
	for i := 0; i < len(t); i++ {
		f := int(t[i]) ^ int(nv*255/l)
		fmt.Fprintf(&out, "%02x", f)
		nv = (r*nv + c) % l
	}
	fmt.Fprintf(&out, "%08x", d)
	return out.String()
}

func randomUUID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}
