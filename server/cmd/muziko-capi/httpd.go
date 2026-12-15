//go:build !no_svr

package main

import "C"

import (
	"context"
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko"
	"muziko/api"
	"muziko/config"
	"muziko/netx"
)

// ---- 进程内 HTTP 服务（与 CLI 共用 muziko.Server，供 app-daemon 等宿主经 FFI 启停） ----

const maxSvrLogs = 60

var (
	svrMu   sync.Mutex
	svrSeq  int
	svrMap  = map[int]*muziko.Server{}
	svrLogs []string
)

func appendSvrLog(format string, args ...any) {
	line := fmt.Sprintf(format, args...)
	svrMu.Lock()
	if len(svrLogs) >= maxSvrLogs {
		svrLogs = append(svrLogs[1:], line)
	} else {
		svrLogs = append(svrLogs, line)
	}
	svrMu.Unlock()
}

type startServerArgs struct {
	Bind     string `json:"bind"`
	MusicDir string `json:"musicDir"`
	Token    string `json:"token"`
	DataFile string `json:"dataFile"`
	Profile  string `json:"profile"`
	R1       *bool  `json:"r1"`
	MCP      *bool  `json:"mcp"`
}

//export MuzikoStartServer
func MuzikoStartServer(cfgJSON *C.char) *C.char {
	netOnce.Do(netx.Init)
	var a startServerArgs
	if raw := safeGoString(cfgJSON); raw != "" {
		if err := json.Unmarshal([]byte(raw), &a); err != nil {
			return C.CString("ERR:invalid config json: " + err.Error())
		}
	}
	cfg := muziko.Config{
		Bind:      a.Bind,
		MusicDir:  a.MusicDir,
		NoLibrary: a.MusicDir == "",
		Token:     a.Token,
		DataFile:  a.DataFile,
		Profile:   a.Profile,
		EnableR1:  a.R1 == nil || *a.R1,
		EnableMCP: a.MCP == nil || *a.MCP,
	}
	srv, err := muziko.New(cfg)
	if err != nil {
		appendSvrLog("[ERR ] 初始化服务失败: %v", err)
		return C.CString("ERR:" + err.Error())
	}
	if err := srv.Start(); err != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		_ = srv.Stop(ctx)
		cancel()
		appendSvrLog("[ERR ] 启动服务失败: %v", err)
		return C.CString("ERR:" + err.Error())
	}
	svrMu.Lock()
	svrSeq++
	id := svrSeq
	svrMap[id] = srv
	svrMu.Unlock()
	appendSvrLog("[INFO] Muziko %s 已启动: http://%s (music=%s)", config.Version, srv.Addr(), cfg.MusicDir)
	return C.CString(strconv.Itoa(id))
}

//export MuzikoStopServer
func MuzikoStopServer(idC *C.char) {
	id, err := strconv.Atoi(safeGoString(idC))
	if err != nil {
		return
	}
	svrMu.Lock()
	srv := svrMap[id]
	delete(svrMap, id)
	svrMu.Unlock()
	if srv == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := srv.Stop(ctx); err != nil {
		appendSvrLog("[WARN] 停止服务异常: %v", err)
	} else {
		appendSvrLog("[INFO] Muziko 服务已停止")
	}
}

//export MuzikoServerAddr
func MuzikoServerAddr(idC *C.char) *C.char {
	raw := safeGoString(idC)
	if raw == "plugins" {
		return C.CString("," + strings.Join(api.RoutePluginNames(), ",") + ",")
	}
	id, err := strconv.Atoi(raw)
	if err != nil {
		return C.CString("")
	}
	svrMu.Lock()
	srv := svrMap[id]
	svrMu.Unlock()
	if srv == nil {
		return C.CString("")
	}
	return C.CString(srv.Addr())
}

//export MuzikoServerLogs
func MuzikoServerLogs() *C.char {
	svrMu.Lock()
	out := strings.Join(svrLogs, "\n")
	svrMu.Unlock()
	return C.CString(out)
}
