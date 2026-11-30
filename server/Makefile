BINARY := muziko
CMD := ./cmd/muziko
DIST := ../dist
VERSION := $(shell bash ../version.sh "$(MUZIKO_VERSION)")
BUILD_TIME := $(shell date "+%Y-%m-%d %H:%M:%S")
LDFLAGS := -s -w -buildid= -X 'muziko/config.Version=$(VERSION)' -X 'muziko/config.BuildTime=$(BUILD_TIME)'

.PHONY: run build vet test cross clean version

vet:
	go vet ./...

test:
	go test -race ./...

build:
	CGO_ENABLED=0 go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(BINARY) $(CMD)

run:
	go run -tags no_store $(CMD) $(ARGS)

cross:
	@mkdir -p $(DIST)
	CGO_ENABLED=0 GOOS=linux   GOARCH=arm    GOARM=7          go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-linux-armv7        $(CMD)
	CGO_ENABLED=0 GOOS=linux   GOARCH=arm64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-linux-arm64        $(CMD)
	CGO_ENABLED=0 GOOS=linux   GOARCH=amd64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-linux-amd64        $(CMD)
	CGO_ENABLED=0 GOOS=linux   GOARCH=mipsle GOMIPS=softfloat go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-linux-mipsle       $(CMD)
	CGO_ENABLED=0 GOOS=darwin  GOARCH=arm64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-darwin-arm64       $(CMD)
	CGO_ENABLED=0 GOOS=darwin  GOARCH=amd64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-darwin-amd64       $(CMD)
	CGO_ENABLED=0 GOOS=windows GOARCH=amd64                   go build -trimpath -tags no_store -ldflags="$(LDFLAGS)" -o $(DIST)/$(BINARY)-windows-amd64.exe  $(CMD)
	@(cd $(DIST) && set -- $(BINARY)-linux-* $(BINARY)-darwin-* $(BINARY)-windows-*; if command -v sha256sum >/dev/null 2>&1; then sha256sum "$$@" > SHA256SUMS.txt; else shasum -a 256 "$$@" > SHA256SUMS.txt; fi)

version:
	@echo $(VERSION)

clean:
	rm -rf $(BINARY) $(DIST)
