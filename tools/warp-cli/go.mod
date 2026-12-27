module github.com/Dens777666555/fsr/tools/warp-cli

go 1.27.5

// Pinned upstream with scoped OpenVPN TLS settings and handshake events.
// See third_party/ovpn/FSR.md for the exact changes.
replace github.com/gen2brain/ovpn v0.1.1 => ./third_party/ovpn

require (
	github.com/Diniboy1123/connect-ip-go v0.0.0-20261213152932-780f1c005fe0
	github.com/Diniboy1123/usque v1.5.1-0.20261213205028-671805cc9fd5
	github.com/gen2brain/ovpn v0.1.1
	github.com/metacubex/mipstack v0.0.0-20261019124225-9a80a07eaeb9
	github.com/quic-go/quic-go v0.67.0
	github.com/yosida95/uritemplate/v3 v3.0.2
	golang.org/x/sys v0.51.0
	golang.zx2c4.com/wireguard v0.0.0-20261024220952-b3bc704ef0ee
)

require (
	github.com/dunglas/httpsfv v1.1.2 // indirect
	github.com/google/btree v1.1.3 // indirect
	github.com/quic-go/qpack v0.6.0 // indirect
	golang.org/x/crypto v0.62.0 // indirect
	golang.org/x/exp v0.0.0-20261211212107-2c960c75c82f // indirect
	golang.org/x/net v0.65.0 // indirect
	golang.org/x/text v0.45.0 // indirect
	golang.org/x/time v0.16.0 // indirect
	golang.zx2c4.com/wintun v0.0.0-20230126152724-0fa3db229ce2 // indirect
	gvisor.dev/gvisor v0.0.0-20260616165937-8e4bc62602eb // indirect
)
