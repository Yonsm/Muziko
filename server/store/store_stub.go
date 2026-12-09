//go:build no_store

package store

import "errors"

// ErrDisabled 表示未编入用户存储模块（-tags no_store）。
var ErrDisabled = errors.New("用户存储模块未启用")

// Store 为 -tags no_store 下的空桩实现。
type Store struct{}

func New(string) *Store                                              { return &Store{} }
func (*Store) Get() map[string]any                                   { return map[string]any{} }
func (*Store) Counts() (int, int, int)                               { return 0, 0, 0 }
func (*Store) Set(map[string]any) error                              { return ErrDisabled }
func (*Store) Mutate(string, map[string]any) (map[string]any, error) { return nil, ErrDisabled }
func (*Store) Export() (string, error)                               { return "", ErrDisabled }
func (*Store) Import(string) (map[string]any, error)                 { return nil, ErrDisabled }
func (*Store) Flush() error                                          { return nil }
func (*Store) Close() error                                          { return nil }
