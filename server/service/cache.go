package service

import (
	"container/list"
	"encoding/json"
	"sync"
	"time"

	"muziko/source"
)

type cacheEntry struct {
	key       string
	value     []byte
	expiresAt time.Time
}

// ByteLRU 是按总字节数与 TTL 严格限容的内存 LRU 缓存，适合低内存路由器与 R1。
type ByteLRU struct {
	mu       sync.Mutex
	maxBytes int64
	curBytes int64
	ll       *list.List
	items    map[string]*list.Element
}

// NewByteLRU 创建指定字节上限的 LRU 缓存（默认上限 6 MB）。
func NewByteLRU(maxBytes int64) *ByteLRU {
	if maxBytes <= 0 {
		maxBytes = 6 << 20
	}
	return &ByteLRU{
		maxBytes: maxBytes,
		ll:       list.New(),
		items:    make(map[string]*list.Element),
	}
}

// Get 查询未过期的缓存值；命中时将其移到队首。
func (c *ByteLRU) Get(key string) ([]byte, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()

	ele, ok := c.items[key]
	if !ok {
		return nil, false
	}
	ent := ele.Value.(*cacheEntry)
	if !ent.expiresAt.IsZero() && time.Now().After(ent.expiresAt) {
		c.removeElement(ele)
		return nil, false
	}
	c.ll.MoveToFront(ele)
	cp := make([]byte, len(ent.value))
	copy(cp, ent.value)
	return cp, true
}

// Set 写入缓存并在超过字节上限时按 LRU 淘汰最久未用项。
func (c *ByteLRU) Set(key string, val []byte, ttl time.Duration) {
	if int64(len(key)+len(val)) > c.maxBytes {
		return
	}
	cp := make([]byte, len(val))
	copy(cp, val)

	var exp time.Time
	if ttl > 0 {
		exp = time.Now().Add(ttl)
	}

	c.mu.Lock()
	defer c.mu.Unlock()

	if ele, ok := c.items[key]; ok {
		ent := ele.Value.(*cacheEntry)
		c.curBytes -= int64(len(ent.value))
		ent.value = cp
		ent.expiresAt = exp
		c.curBytes += int64(len(cp))
		c.ll.MoveToFront(ele)
	} else {
		ent := &cacheEntry{key: key, value: cp, expiresAt: exp}
		ele := c.ll.PushFront(ent)
		c.items[key] = ele
		c.curBytes += int64(len(key) + len(cp))
	}

	for c.curBytes > c.maxBytes {
		back := c.ll.Back()
		if back == nil {
			break
		}
		c.removeElement(back)
	}
}

// DeletePrefix 清除所有指定前缀的缓存条目（用于登录态变更后失效旧试听链）。
func (c *ByteLRU) DeletePrefix(prefix string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	removed := 0
	for k, ele := range c.items {
		if len(k) >= len(prefix) && k[:len(prefix)] == prefix {
			c.removeElement(ele)
			removed++
		}
	}
	return removed
}

// Stats 返回当前缓存条目数与已占用字节数。
func (c *ByteLRU) Stats() (items int, bytes int64) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.items), c.curBytes
}

func (c *ByteLRU) removeElement(ele *list.Element) {
	ent := ele.Value.(*cacheEntry)
	c.curBytes -= int64(len(ent.key) + len(ent.value))
	if c.curBytes < 0 {
		c.curBytes = 0
	}
	delete(c.items, ent.key)
	c.ll.Remove(ele)
}

type searchCache struct {
	Tracks []source.Track `json:"tracks"`
}

func encodeSearchCache(tracks []source.Track) ([]byte, error) {
	return json.Marshal(searchCache{Tracks: tracks})
}

func decodeSearchCache(b []byte) ([]source.Track, map[string]string, []string) {
	var v searchCache
	if err := json.Unmarshal(b, &v); err != nil || v.Tracks == nil {
		return nil, nil, nil
	}
	return v.Tracks, map[string]string{}, []string{}
}
