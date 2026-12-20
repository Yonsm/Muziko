BINARY := muziko
CMD := ./cmd/muziko
DIST := ../dist
VERSION := $(shell bash ../version.sh "$(MUZIKO_VERSION)")
BUILD_TIME := $(shell date "+%Y-%m-%d %H:%M:%S")
LDFLAGS := -s -w -buildid= -X 'muziko/config.Version=$(VERSION)' -X 'muziko/config.BuildTime=$(BUILD_TIME)'

WEB_GEN := web/index.htm.gz web/index_meta_gen.go
WEB_SRC := web/gen.go $(wildcard web/src/*.htm web/src/css/*.css web/src/js/*.js)

.PHONY: web run build vet test cross clean version

web: $(WEB_GEN)

web/index.htm.gz: $(WEB_SRC)
	go generate ./web

web/index_meta_gen.go: web/index.htm.gz
	@test -f $@ || go generate ./web

vet: web
	go vet ./...

test: web
	go test -race ./...

build: web
	CGO_ENABLED=0 go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(BINARY) $(CMD)

run: web
	-@killall -9 muziko 2>/dev/null || true
	go run -tags no_store $(CMD) $(ARGS)

cross: web
	@mkdir -p $(DIST)
	CGO_ENABLED=0 GOOS=linux   GOARCH=arm    GOARM=7          go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-linux-armv7        $(CMD)
	CGO_ENABLED=0 GOOS=linux   GOARCH=arm64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-linux-arm64        $(CMD)
	CGO_ENABLED=0 GOOS=linux   GOARCH=amd64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-linux-amd64        $(CMD)
	CGO_ENABLED=0 GOOS=linux   GOARCH=mipsle GOMIPS=softfloat go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-linux-mipsle       $(CMD)
	CGO_ENABLED=0 GOOS=darwin  GOARCH=arm64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-macos-arm64        $(CMD)
	CGO_ENABLED=0 GOOS=darwin  GOARCH=amd64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-macos-amd64        $(CMD)
	CGO_ENABLED=0 GOOS=windows GOARCH=amd64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-windows-amd64.exe  $(CMD)
	CGO_ENABLED=0 GOOS=windows GOARCH=arm64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-server-windows-arm64.exe  $(CMD)
	@(cd $(DIST) && set -- $(BINARY)-server-*; if command -v sha256sum >/dev/null 2>&1; then sha256sum "$$@" > SHA256SUMS.txt; else shasum -a 256 "$$@" > SHA256SUMS.txt; fi)

version:
	@echo $(VERSION)

clean:
	rm -rf $(BINARY) $(DIST) $(WEB_GEN)
