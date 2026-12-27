package ovpn

import (
	"cmp"
	"crypto/aes"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"
)

const (
	protoDataV2      = 1 << 1
	protoRequestPush = 1 << 2
	protoKeyExport   = 1 << 3
	protoPendingKW   = 1 << 4
	protoExitNotify  = 1 << 7
	protoAuthTemp    = 1 << 8
	protoDynCrypt    = 1 << 9
	protoDataEpoch   = 1 << 10
	protoDNS         = 1 << 11
	protoPushUpdate  = 1 << 12

	protoAll = protoDataV2 | protoRequestPush | protoKeyExport | protoPendingKW | protoExitNotify | protoAuthTemp |
		protoDynCrypt | protoDataEpoch | protoDNS | protoPushUpdate
)

const (
	exportLabel = "EXPORTER-OpenVPN-datakeys"
	wrapLabel   = "EXPORTER-OpenVPN-dynamic-tls-crypt"
)

type keySource struct {
	preMaster [48]byte
	random1   [32]byte
	random2   [32]byte
}

func appendString(b []byte, s string) []byte {
	if s == "" {
		return binary.BigEndian.AppendUint16(b, 0)
	}
	b = binary.BigEndian.AppendUint16(b, uint16(len(s)+1))
	b = append(b, s...)
	return append(b, 0)
}

func (c *Conn) keyExchange(src *keySource, user, pass string) ([]byte, error) {
	info := c.peerInfo()
	if len(user) > 0xfff0 || len(pass) > 0xfff0 || len(info) > 0xfff0 {
		return nil, errors.New("ovpn: the user name, password or peer info is too long")
	}
	rand.Read(src.preMaster[:])
	rand.Read(src.random1[:])
	rand.Read(src.random2[:])
	b := make([]byte, 0, 512)
	b = append(b, 0, 0, 0, 0, 2)
	b = append(b, src.preMaster[:]...)
	b = append(b, src.random1[:]...)
	b = append(b, src.random2[:]...)
	b = appendString(b, c.optionsString())
	b = appendString(b, user)
	b = appendString(b, pass)
	return appendString(b, info), nil
}

func parseKeyExchange(b []byte, src *keySource) error {
	if len(b) < 5+64+2 || b[4] != 2 {
		return errors.New("ovpn: the server's key exchange message is not key method 2")
	}
	copy(src.random1[:], b[5:])
	copy(src.random2[:], b[37:])
	return nil
}

func (c *Conn) optionsString() string {
	proto := "UDPv4"
	if c.tr.stream {
		proto = "TCPv4_CLIENT"
	}
	// The options compatibility string describes the initial data-v1
	// framing, before any peer-id or cipher is negotiated by PUSH_REPLY.
	const tunMTU = 1500
	linkMTU := tunMTU
	spec, _ := findCipher(c.cfg.Cipher) // validated by newConn
	if spec.keyLen != 0 {
		linkMTU += 1 + 4 // opcode and packet ID
		if c.tr.stream {
			linkMTU += 2
		}
		if c.cfg.Compress == FramingLZO || c.cfg.Compress == FramingStub {
			linkMTU++
		}
		if spec.aead == nil {
			h, _ := digest(c.cfg.Auth)
			linkMTU += h().Size() + 2*aes.BlockSize // MAC, IV, maximum padding
		} else {
			linkMTU += tagSize
		}
	}
	s := fmt.Sprintf("V4,dev-type tun,link-mtu %d,tun-mtu %d,proto %s", linkMTU, tunMTU, proto)
	if c.cfg.TLSAuth != nil {
		switch c.cfg.KeyDirection {
		case DirectionNormal:
			s += ",keydir 0"
		case DirectionInverse:
			s += ",keydir 1"
		}
	}
	if c.cfg.Cipher != "" {
		s += ",cipher " + strings.ToUpper(c.cfg.Cipher)
	}
	s += ",auth " + strings.ToUpper(c.cfg.auth())
	if spec.keyLen != 0 {
		s += ",keysize " + strconv.Itoa(8*spec.keyLen)
	}
	s += ",key-method 2,tls-client"
	return s
}

func (cfg *Config) auth() string {
	return cmp.Or(cfg.Auth, "SHA1")
}

func (cfg *Config) dataCiphers() []string {
	if len(cfg.Ciphers) > 0 {
		return cfg.Ciphers
	}
	return []string{"AES-256-GCM", "AES-128-GCM", "CHACHA20-POLY1305"}
}

func (cfg *Config) allowedCiphers() []string {
	if cfg.Cipher == "" {
		return cfg.dataCiphers()
	}
	return slices.Concat(cfg.dataCiphers(), []string{cfg.Cipher})
}

func platform() string {
	switch runtime.GOOS {
	case "windows":
		return "win"
	case "darwin":
		return "mac"
	}
	return runtime.GOOS
}

func (c *Conn) peerInfo() string {
	var b strings.Builder
	fmt.Fprintf(&b, "IV_VER=%s\nIV_PLAT=%s\nIV_TCPNL=1\nIV_MTU=1600\nIV_NCP=2\n", Version, platform())
	// Include the explicitly allowed legacy cipher exactly once, even if
	// an older profile only provided "cipher" and no "data-ciphers".
	names := c.cfg.dataCiphers()
	if c.cfg.Cipher != "" && !slices.ContainsFunc(names, func(s string) bool { return strings.EqualFold(s, c.cfg.Cipher) }) {
		names = c.cfg.allowedCiphers()
	}
	fmt.Fprintf(&b, "IV_CIPHERS=%s\n", strings.ToUpper(strings.Join(names, ":")))
	fmt.Fprintf(&b, "IV_PROTO=%d\n", protoAll&^c.cfg.withoutProto)
	b.WriteString("IV_LZO_STUB=1\nIV_COMP_STUB=1\nIV_COMP_STUBv2=1\nIV_GUI_VER=ovpn_" + Version + "\n")
	var sso []string
	if c.cfg.Info != nil {
		sso = append(sso, "webauth")
	}
	if c.cfg.Challenge != nil {
		sso = append(sso, "crtext")
	}
	if len(sso) > 0 {
		fmt.Fprintf(&b, "IV_SSO=%s\n", strings.Join(sso, ","))
	}
	for _, kv := range c.cfg.PeerInfo {
		if k, _, ok := strings.Cut(kv, "="); ok && (strings.HasPrefix(k, "UV_") || strings.HasPrefix(k, "IV_")) && !strings.ContainsAny(kv, "\n\x00") {
			b.WriteString(kv)
			b.WriteByte('\n')
		}
	}
	return b.String()
}

// Route is a network the server wants reached through the tunnel.
type Route struct {
	Prefix  netip.Prefix
	Gateway netip.Addr
	Metric  int
	// Direct reports net_gateway: the network is reached outside the tunnel.
	Direct bool
}

// Options holds the options pushed by the server.
type Options struct {
	// Addr is the tunnel's IPv4 address; Peer is set when the topology is not a subnet.
	Addr netip.Prefix
	Peer netip.Addr
	// Gateway is the default gateway for routes that name none.
	Gateway netip.Addr
	// Addr6 is the tunnel's IPv6 address; Gateway6 is the server's end.
	Addr6    netip.Prefix
	Gateway6 netip.Addr
	Routes   []Route
	// RedirectGateway reports redirect-gateway; RedirectFlags are its arguments.
	RedirectGateway bool
	RedirectFlags   []string
	// BlockIPv6 reports block-ipv6: IPv6 traffic must not go around the tunnel.
	BlockIPv6 bool
	DNS       []netip.Addr
	Domains   []string
	// MTU is the largest IP packet the tunnel carries.
	MTU int
	// Raw lists every pushed option.
	Raw []string
}

type pushed struct {
	Options
	peerID      int
	cipher      string
	exportKeys  bool
	epoch       bool
	dynCrypt    bool
	exitNotify  bool
	ping        time.Duration
	pingRestart time.Duration
	pingExit    time.Duration
	token       string
	tokenUser   string
	framing     Framing
	renegotiate time.Duration
	hasReneg    bool
}

func maskBits(s string) (int, bool) {
	ip := net.ParseIP(s).To4()
	if ip == nil {
		return 0, false
	}
	ones, bits := net.IPMask(ip).Size()
	return ones, bits == 32
}

func seconds(s string) time.Duration {
	n, _ := strconv.Atoi(s)
	return time.Duration(max(n, 0)) * time.Second
}

func compressFraming(args []string) Framing {
	if len(args) == 0 {
		return FramingStub
	}
	switch args[0] {
	case "stub-v2", "lz4-v2":
		return FramingStubV2
	case "lzo":
		return FramingLZO
	case "migrate":
		return FramingNone
	}
	return FramingStub
}

func (p *pushed) parse(reply string) (more bool) {
	if p.MTU == 0 {
		p.MTU = 1500
	}
	type ifconfig struct{ a, b string }
	var v4 *ifconfig
	for opt := range strings.SplitSeq(reply, ",") {
		f := strings.Fields(opt)
		if len(f) == 0 {
			continue
		}
		name, args := f[0], f[1:]
		if name == "push-continuation" {
			more = len(args) > 0 && args[0] == "2"
			continue
		}
		if name != "auth-token" && name != "auth-token-user" {
			p.Raw = append(p.Raw, strings.TrimSpace(opt))
		}
		arg := func(i int) string {
			if i < len(args) {
				return strings.Trim(args[i], "\"'")
			}
			return ""
		}
		switch name {
		case "ifconfig":
			if len(args) >= 2 {
				v4 = &ifconfig{arg(0), arg(1)}
			}
		case "ifconfig-ipv6":
			if pfx, err := netip.ParsePrefix(arg(0)); err == nil {
				p.Addr6 = pfx
			}
			p.Gateway6, _ = netip.ParseAddr(arg(1))
		case "route-gateway":
			p.Gateway, _ = netip.ParseAddr(arg(0))
		case "route":
			a, err := netip.ParseAddr(arg(0))
			bits, ok := 32, true
			if arg(1) != "" && arg(1) != "default" {
				bits, ok = maskBits(arg(1))
			}
			if err == nil && a.Is4() && ok {
				gw, _ := netip.ParseAddr(arg(2))
				metric, _ := strconv.Atoi(arg(3))
				p.Routes = append(p.Routes, Route{Prefix: netip.PrefixFrom(a, bits).Masked(), Gateway: gw, Metric: metric, Direct: arg(2) == "net_gateway"})
			}
		case "route-ipv6":
			if pfx, err := netip.ParsePrefix(arg(0)); err == nil {
				gw, _ := netip.ParseAddr(arg(1))
				metric, _ := strconv.Atoi(arg(2))
				p.Routes = append(p.Routes, Route{Prefix: pfx.Masked(), Gateway: gw, Metric: metric, Direct: arg(1) == "net_gateway"})
			}
		case "redirect-gateway", "redirect-private":
			p.RedirectGateway = p.RedirectGateway || name == "redirect-gateway"
			p.RedirectFlags = append(p.RedirectFlags, args...)
		case "block-ipv6":
			p.BlockIPv6 = true
		case "dhcp-option":
			switch strings.ToUpper(arg(0)) {
			case "DNS", "DNS6":
				if a, err := netip.ParseAddr(arg(1)); err == nil {
					p.server(a)
				}
			case "DOMAIN", "DOMAIN-SEARCH", "ADAPTER_DOMAIN_SUFFIX":
				if arg(1) != "" {
					p.Domains = append(p.Domains, arg(1))
				}
			}
		case "dns":
			p.dns(args)
		case "tun-mtu":
			if n, err := strconv.Atoi(arg(0)); err == nil && n >= 576 && n <= 65535 {
				p.MTU = n
			}
		case "peer-id":
			if n, err := strconv.Atoi(arg(0)); err == nil && n >= 0 && n < 0xffffff {
				p.peerID = n
			}
		case "cipher":
			p.cipher = arg(0)
		case "key-derivation":
			p.exportKeys = p.exportKeys || arg(0) == "tls-ekm"
		case "protocol-flags":
			for _, flag := range args {
				switch flag {
				case "tls-ekm":
					p.exportKeys = true
				case "cc-exit":
					p.exitNotify = true
				case "aead-epoch":
					p.epoch = true
				case "dyn-tls-crypt":
					p.dynCrypt = true
				}
			}
		case "keepalive":
			p.ping, p.pingRestart = seconds(arg(0)), seconds(arg(1))
		case "ping":
			p.ping = seconds(arg(0))
		case "ping-restart":
			p.pingRestart = seconds(arg(0))
		case "ping-exit":
			p.pingExit = seconds(arg(0))
		case "auth-token":
			p.token = arg(0)
		case "auth-token-user":
			if u, err := base64.StdEncoding.DecodeString(arg(0)); err == nil {
				p.tokenUser = string(u)
			}
		case "comp-lzo":
			p.framing = FramingLZO
		case "compress":
			p.framing = compressFraming(args)
		case "reneg-sec":
			p.renegotiate, p.hasReneg = seconds(arg(0)), true
		}
	}
	if v4 != nil {
		if a, err := netip.ParseAddr(v4.a); err == nil && a.Is4() {
			if bits, ok := maskBits(v4.b); ok && bits > 0 {
				p.Addr = netip.PrefixFrom(a, bits)
			} else if peer, err := netip.ParseAddr(v4.b); err == nil {
				p.Addr, p.Peer = netip.PrefixFrom(a, 32), peer
				if !p.Gateway.IsValid() {
					p.Gateway = peer
				}
			}
		}
	}
	return more
}

func (p *pushed) server(a netip.Addr) {
	if !slices.Contains(p.DNS, a) {
		p.DNS = append(p.DNS, a)
	}
}

func (p *pushed) dns(args []string) {
	switch {
	case len(args) >= 2 && args[0] == "search-domains":
		p.Domains = append(p.Domains, args[1:]...)
	case len(args) >= 4 && args[0] == "server" && args[2] == "resolve-domains":
		p.Domains = append(p.Domains, args[3:]...)
	case len(args) >= 4 && args[0] == "server" && args[2] == "address":
		for _, s := range args[3:] {
			if ap, err := netip.ParseAddrPort(s); err == nil {
				p.server(ap.Addr())
			} else if a, err := netip.ParseAddr(strings.Trim(s, "[]")); err == nil {
				p.server(a)
			}
		}
	}
}

var updatable = map[string][]string{
	"block-ipv6":        {"block-ipv6"},
	"block-outside-dns": {"block-outside-dns"},
	"dhcp-option":       {"dhcp-option"},
	"dns":               {"dns"},
	"ifconfig":          {"ifconfig"},
	"ifconfig-ipv6":     {"ifconfig-ipv6"},
	"redirect-gateway":  {"redirect-gateway", "redirect-private"},
	"redirect-private":  {"redirect-gateway", "redirect-private"},
	"route":             {"route"},
	"route-gateway":     {"route-gateway"},
	"route-ipv6":        {"route-ipv6"},
	"route-metric":      {"route-metric"},
	"topology":          {"topology"},
	"tun-mtu":           {"tun-mtu"},
	"keepalive":         {"keepalive", "ping", "ping-restart"},
}

func (p *pushed) update(msg string, seen map[string]bool) (more bool, err error) {
	raw := slices.Clone(p.Raw)
	for opt := range strings.SplitSeq(msg, ",") {
		opt = strings.TrimSpace(opt)
		opt, remove := strings.CutPrefix(opt, "-")
		opt, optional := strings.CutPrefix(opt, "?")
		f := strings.Fields(opt)
		if len(f) == 0 {
			continue
		}
		if f[0] == "push-continuation" {
			more = len(f) > 1 && f[1] == "2"
			continue
		}
		names, ok := updatable[f[0]]
		if !ok {
			if optional {
				continue
			}
			return false, fmt.Errorf("ovpn: the server changed the option %q, which needs a new connection", f[0])
		}
		if remove || !seen[names[0]] {
			raw = slices.DeleteFunc(raw, func(s string) bool {
				old := strings.Fields(s)
				return len(old) > 0 && slices.Contains(names, old[0])
			})
		}
		if !remove {
			seen[names[0]] = true
			raw = append(raw, opt)
		}
	}
	fresh := pushed{}
	fresh.parse(strings.Join(raw, ","))
	p.Options, p.ping, p.pingRestart = fresh.Options, fresh.ping, fresh.pingRestart
	return more, nil
}

// AuthError is the server refusing the user name, the password or the session.
type AuthError struct {
	// Reason is the server's text after AUTH_FAILED.
	Reason string
	// Temporary reports AUTH_FAILED,TEMP.
	Temporary bool
}

// Challenge is a question the server asks before it accepts the login.
type Challenge struct {
	Text string
	// Echo reports that the answer may be shown while it is typed.
	Echo bool
	// Response reports that an answer is expected.
	Response bool

	state string
	user  string
}

// Challenge returns the question carried by an AUTH_FAILED with a dynamic challenge.
func (e *AuthError) Challenge() (*Challenge, bool) {
	f := strings.SplitN(e.Reason, ":", 5)
	if len(f) != 5 || f[0] != "CRV1" {
		return nil, false
	}
	user, err := base64.StdEncoding.DecodeString(f[3])
	if err != nil {
		return nil, false
	}
	c := &Challenge{Text: f[4], state: f[2], user: string(user)}
	c.Echo, c.Response = challengeFlags(f[1])
	return c, true
}

// Credentials returns the user name and password that carry the answer in the next Dial.
func (c *Challenge) Credentials(response string) (username, password string) {
	return c.user, "CRV1::" + c.state + "::" + response
}

// StaticChallenge returns the password that carries the answer to the static-challenge of a profile.
func StaticChallenge(password, response string) string {
	return "SCRV1:" + base64.StdEncoding.EncodeToString([]byte(password)) + ":" + base64.StdEncoding.EncodeToString([]byte(response))
}

func challengeFlags(s string) (echo, response bool) {
	for flag := range strings.SplitSeq(s, ",") {
		switch flag {
		case "E":
			echo = true
		case "R":
			response = true
		}
	}
	return echo, response
}

func (e *AuthError) Error() string {
	if e.Reason == "" {
		return "ovpn: the server refused the login"
	}
	return "ovpn: the server refused the login: " + e.Reason
}

// ServerError is the server ending the session with RESTART or HALT.
type ServerError struct {
	// Restart reports RESTART or the server leaving; otherwise it was HALT.
	Restart bool
	// Flags holds the letters the server put in brackets: N for the same server, P to ask the password again.
	Flags   string
	Message string
}

func (e *ServerError) Error() string {
	word := "halted"
	if e.Restart {
		word = "restarted"
	}
	if e.Message == "" {
		return "ovpn: the server " + word + " the session"
	}
	return "ovpn: the server " + word + " the session: " + e.Message
}

func messageError(msg string) error {
	name, rest, _ := strings.Cut(msg, ",")
	switch name {
	case "AUTH_FAILED":
		e := &AuthError{Reason: rest}
		if after, ok := strings.CutPrefix(rest, "TEMP"); ok {
			e.Temporary = true
			if _, text, ok := strings.Cut(after, ":"); ok {
				e.Reason = text
			} else {
				e.Reason = ""
			}
		}
		return e
	case "RESTART", "HALT":
		var flags string
		if strings.HasPrefix(rest, "[") {
			if inside, after, ok := strings.Cut(rest[1:], "]"); ok {
				flags, rest = inside, after
			}
		}
		return &ServerError{Restart: name == "RESTART", Flags: flags, Message: rest}
	}
	return nil
}
