package source

import (
	"sync"
	"time"
)

type cacheEntry[V any] struct {
	val       V
	expiresAt time.Time
}

// TTLCache 是轻量并发安全 TTL 内存缓存，超限时先清理过期项再淘汰最早到期项。
type TTLCache[V any] struct {
	mu    sync.RWMutex
	max   int
	items map[string]cacheEntry[V]
}

// NewTTLCache 创建指定上限的 TTL 缓存（max <= 0 表示不限条目数）。
func NewTTLCache[V any](max int) *TTLCache[V] {
	return &TTLCache[V]{max: max}
}

// Get 返回未过期缓存值；若不存在或已过期返回零值与 false。
func (c *TTLCache[V]) Get(key string) (V, bool) {
	v, fresh, ok := c.Peek(key)
	if !ok || !fresh {
		var zero V
		return zero, false
	}
	return v, true
}

// Peek 返回缓存值、是否未过期、是否存在（便于上游故障时降级使用过期缓存）。
func (c *TTLCache[V]) Peek(key string) (val V, fresh, ok bool) {
	if c == nil {
		return val, false, false
	}
	c.mu.RLock()
	e, ok := c.items[key]
	c.mu.RUnlock()
	if !ok {
		return val, false, false
	}
	return e.val, time.Now().Before(e.expiresAt), true
}

// Set 写入缓存值并按需淘汰过期项或最早到期项。
func (c *TTLCache[V]) Set(key string, val V, ttl time.Duration) {
	if c == nil {
		return
	}
	now := time.Now()
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.items == nil {
		c.items = make(map[string]cacheEntry[V])
	}
	if c.max > 0 && len(c.items) >= c.max {
		if _, exists := c.items[key]; !exists {
			for k, v := range c.items {
				if !now.Before(v.expiresAt) {
					delete(c.items, k)
				}
			}
			if len(c.items) >= c.max {
				var oldest string
				var oldestAt time.Time
				for k, v := range c.items {
					if oldest == "" || v.expiresAt.Before(oldestAt) {
						oldest, oldestAt = k, v.expiresAt
					}
				}
				if oldest != "" {
					delete(c.items, oldest)
				}
			}
		}
	}
	c.items[key] = cacheEntry[V]{val: val, expiresAt: now.Add(ttl)}
}

// Clear 清空缓存条目。
func (c *TTLCache[V]) Clear() {
	if c == nil {
		return
	}
	c.mu.Lock()
	c.items = nil
	c.mu.Unlock()
}
