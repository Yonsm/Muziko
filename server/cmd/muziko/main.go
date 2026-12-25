//go:build !no_svr

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"muziko"
	"muziko/config"
	"muziko/netx"
	"muziko/source"
)

func runSourceCodec(mode, val string) error {
	if mode == "encode" {
		val = strings.TrimPrefix(val, "\ufeff")
		raw := []byte(val)
		if !strings.HasPrefix(val, "{") {
			var err error
			if raw, err = config.ReadFileUTF8(val); err != nil {
				return fmt.Errorf("读取文件失败: %w", err)
			}
		}
		var compacted bytes.Buffer
		if err := json.Compact(&compacted, raw); err != nil || compacted.Len() == 0 || compacted.Bytes()[0] != '{' {
			return errors.New("输入必须是合法 JSON 对象")
		}
		out, err := source.EncodeCompressedSources(compacted.Bytes())
		if err != nil {
			return fmt.Errorf("编码失败: %w", err)
		}
		fmt.Println(out)
		return nil
	}
	raw, err := source.DecodeCompressedSources(val)
	if err != nil {
		return fmt.Errorf("解码失败: %w", err)
	}
	var pretty bytes.Buffer
	if json.Indent(&pretty, raw, "", "  ") == nil {
		fmt.Println(pretty.String())
	} else {
		fmt.Println(string(raw))
	}
	return nil
}

func handleSourceCodecCLI(args []string) bool {
	if len(args) == 0 || !strings.HasPrefix(args[0], "-") {
		return false
	}
	name, val, hasEq := strings.Cut(strings.TrimLeft(args[0], "-"), "=")
	if name != "encode" && name != "decode" {
		return false
	}
	if !hasEq && len(args) > 1 {
		val = args[1]
	}
	if val == "" {
		fmt.Fprintf(os.Stderr, "缺少 --%s 参数值\n", name)
		os.Exit(2)
	}
	if err := runSourceCodec(name, val); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	return true
}

func main() {
	if handleSourceCodecCLI(os.Args[1:]) {
		return
	}
	netx.Init()
	cfg, err := config.Parse(os.Args[1:])
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			os.Exit(0)
		}
		fmt.Fprintf(os.Stdout, "%s [ERR ] 参数解析失败: %v\n",
			time.Now().Format("01-02 15:04:05"), err)
		os.Exit(2)
	}

	srv, err := muziko.New(cfg)
	if err != nil {
		fmt.Fprintf(os.Stdout, "%s [ERR ] 服务初始化失败: %v\n",
			time.Now().Format("01-02 15:04:05"), err)
		os.Exit(1)
	}

	if err := srv.Start(); err != nil {
		fmt.Fprintf(os.Stdout, "%s [ERR ] 服务启动失败: %v\n",
			time.Now().Format("01-02 15:04:05"), err)
		os.Exit(1)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	<-ctx.Done()

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := srv.Stop(shutdownCtx); err != nil {
		fmt.Fprintf(os.Stdout, "%s [ERR ] 服务关闭失败: %v\n",
			time.Now().Format("01-02 15:04:05"), err)
		os.Exit(1)
	}
}
