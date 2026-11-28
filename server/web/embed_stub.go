//go:build no_web

package web

import "net/http"

// Enabled 在 no_web 构建下为 false。
const Enabled = false

// Handler 在 no_web 构建下不提供内嵌 Web 页面。
func Handler() http.Handler {
	return http.NotFoundHandler()
}
