GO ?= go
BUILD = CGO_ENABLED=0 GOOS=linux $(GO) build -mod=readonly -trimpath -buildvcs=false -ldflags="-s -w" -o dist/warp-cli-linux-$@ .

.PHONY: all arm64 armv7 mipsle mips test

all: arm64 armv7 mipsle mips

arm64:
	GOARCH=arm64 $(BUILD)

armv7:
	GOARCH=arm GOARM=7 $(BUILD)

mipsle mips:
	GOARCH=$@ GOMIPS=softfloat $(BUILD)

test:
	$(GO) test -mod=readonly ./...
	$(GO) vet -mod=readonly ./...
