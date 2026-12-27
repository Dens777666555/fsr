GO ?= go
BUILD = CGO_ENABLED=0 GOOS=linux $(GO) build -mod=readonly -trimpath -buildvcs=false -ldflags="-s -w" -o dist/warp-cli-linux-$@ .

.PHONY: all arm64 armv7 mipsle mips test checksums notices

all: checksums notices

checksums: arm64 armv7 mipsle mips
	cd dist && sha256sum warp-cli-linux-arm64 warp-cli-linux-armv7 warp-cli-linux-mipsle warp-cli-linux-mips > SHA256SUMS-warp-cli
	cd dist && sha256sum -c SHA256SUMS-warp-cli

arm64:
	GOARCH=arm64 $(BUILD)

armv7:
	GOARCH=arm GOARM=7 $(BUILD)

mipsle mips:
	GOARCH=$@ GOMIPS=softfloat $(BUILD)

# Include the actual licenses of the pinned Linux dependencies with the
# binaries. Use the module cache populated by go build, never a remote URL.
notices: arm64
	@set -eu; \
	list=dist/.modules; trap 'rm -f "$$list"' 0; \
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64 $(GO) list -mod=readonly -deps -f '{{if and .Module (not .Module.Main)}}{{.Module.Path}}@{{.Module.Version}}|{{.Module.Dir}}{{end}}' . > "$$list"; \
	sort -u -o "$$list" "$$list"; \
	{ cat ../../LICENSE; printf '\nGo\n'; cat "$$($(GO) env GOROOT)/LICENSE"; \
	  while IFS='|' read -r name dir; do \
	    test -n "$$name" || continue; printf '\n%s\n' "$$name"; \
	    case "$$name" in \
	      github.com/gen2brain/ovpn@*) echo 'Source: https://github.com/gen2brain/ovpn/tree/v0.1.1 (FSR TLS, key_method_2 and handshake events)' ;; \
	      github.com/metacubex/mipstack@*) echo 'Source: https://github.com/MetaCubeX/mipstack/tree/9a80a07eaeb9' ;; \
	      golang.zx2c4.com/wireguard@*) echo 'Copyright (C) 2017-2025 WireGuard LLC. All Rights Reserved.' ;; \
	    esac; \
	    if test -f "$$dir/LICENSE"; then cat "$$dir/LICENSE"; else cat "$$dir/LICENSE.md"; fi; \
	    if test -f "$$dir/NOTICE"; then cat "$$dir/NOTICE"; fi; \
	  done < "$$list"; \
	} > dist/LICENSES-warp-cli.txt

test:
	$(GO) test -mod=readonly ./... github.com/gen2brain/ovpn
	$(GO) vet -mod=readonly ./... github.com/gen2brain/ovpn
