package ovpn

import (
	"cmp"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Remote is a server named by a profile.
type Remote struct {
	Network string
	Address string
}

// Profile is the content of an OpenVPN client configuration file.
type Profile struct {
	Config
	Remotes []Remote
	// RemoteRandom reports remote-random.
	RemoteRandom bool
	// Timeout is server-poll-timeout, the time one server gets to answer.
	Timeout time.Duration
	// UserPass reports auth-user-pass without credentials in the profile.
	UserPass bool
	// ChallengeText is the question of static-challenge; ChallengeEcho reports its echo flag.
	ChallengeText string
	ChallengeEcho bool
	// Ignored lists the directives that have no meaning for this package.
	Ignored []string

	local   []string
	noPull  bool
	filters []pullFilter
}

type pullFilter struct {
	accept bool
	text   string
}

var routing = []string{"route", "route-ipv6", "redirect-gateway", "redirect-private", "dhcp-option", "dns", "block-ipv6", "block-outside-dns"}

// Options returns the options a server pushed as the profile wants them: without what route-nopull and pull-filter leave out, with the routes, redirect-gateway and DNS servers of the profile itself.
func (p *Profile) Options(o Options) Options {
	raw := slices.Clone(p.local)
	for _, opt := range o.Raw {
		name, _, _ := strings.Cut(opt, " ")
		keep := !p.noPull || !slices.Contains(routing, name)
		for _, f := range p.filters {
			if strings.HasPrefix(opt, f.text) {
				keep = keep && f.accept
				break
			}
		}
		if keep {
			raw = append(raw, opt)
		}
	}
	out := pushed{}
	out.parse(strings.Join(raw, ","))
	out.MTU = o.MTU
	return out.Options
}

var refused = map[string]string{
	"pkcs12":                  "PKCS#12 files",
	"secret":                  "static key mode",
	"fragment":                "fragment",
	"tls-server":              "server mode",
	"server":                  "server mode",
	"mode":                    "server mode",
	"http-proxy":              "an HTTP proxy inside the profile",
	"socks-proxy":             "a SOCKS proxy inside the profile",
	"cryptoapicert":           "cryptoapicert",
	"pkcs11-id":               "PKCS#11",
	"remote-cert-ku":          "remote-cert-ku",
	"verify-hash":             "verify-hash",
	"crl-verify":              "a certificate revocation list",
	"tls-verify":              "a verification script",
	"tls-export-cert":         "a verification script",
	"management-external-key": "an external key",
}

func splitLine(line string) ([]string, error) {
	var out []string
	var cur strings.Builder
	var quote rune
	started := false
	escaped := false
	for _, r := range line {
		switch {
		case escaped:
			cur.WriteRune(r)
			escaped = false
		case r == '\\' && quote != '\'':
			escaped, started = true, true
		case quote != 0:
			if r == quote {
				quote = 0
			} else {
				cur.WriteRune(r)
			}
		case r == '"' || r == '\'':
			quote, started = r, true
		case r == ' ' || r == '\t' || r == '\r':
			if started {
				out = append(out, cur.String())
				cur.Reset()
				started = false
			}
		case (r == '#' || r == ';') && !started:
			return out, nil
		default:
			cur.WriteRune(r)
			started = true
		}
	}
	if quote != 0 || escaped {
		return nil, errors.New("ovpn: unfinished quote in the profile")
	}
	if started {
		out = append(out, cur.String())
	}
	return out, nil
}

func remoteNetwork(proto string) (string, error) {
	switch strings.ToLower(proto) {
	case "udp", "udp4", "udp6":
		return strings.ToLower(proto), nil
	case "tcp", "tcp-client":
		return "tcp", nil
	case "tcp4", "tcp4-client":
		return "tcp4", nil
	case "tcp6", "tcp6-client":
		return "tcp6", nil
	}
	return "", fmt.Errorf("ovpn: protocol %q is not supported", proto)
}

func tlsVersion(s string) (uint16, error) {
	switch s {
	case "1.0":
		return tls.VersionTLS10, nil
	case "1.1":
		return tls.VersionTLS11, nil
	case "1.2":
		return tls.VersionTLS12, nil
	case "1.3":
		return tls.VersionTLS13, nil
	}
	return 0, fmt.Errorf("ovpn: TLS version %q is not known", s)
}

func parseFingerprint(s string) ([sha256.Size]byte, error) {
	var out [sha256.Size]byte
	b, err := hex.DecodeString(strings.ReplaceAll(strings.TrimSpace(s), ":", ""))
	if err != nil || len(b) != len(out) {
		return out, fmt.Errorf("ovpn: %q is not a SHA-256 fingerprint", s)
	}
	copy(out[:], b)
	return out, nil
}

func twoLines(b []byte) (first, second string) {
	first, rest, _ := strings.Cut(strings.TrimLeft(string(b), "\r\n"), "\n")
	second, _, _ = strings.Cut(rest, "\n")
	return strings.TrimRight(first, "\r"), strings.TrimRight(second, "\r")
}

type remoteLine struct {
	host, port, proto string
}

func connection(body []string) ([]remoteLine, error) {
	var remotes []remoteLine
	var proto, port string
	for _, line := range body {
		f, err := splitLine(line)
		if err != nil {
			return nil, err
		}
		if len(f) < 2 {
			continue
		}
		switch strings.TrimPrefix(f[0], "--") {
		case "remote":
			r := remoteLine{host: f[1]}
			if len(f) > 2 {
				r.port = f[2]
			}
			if len(f) > 3 {
				r.proto = f[3]
			}
			remotes = append(remotes, r)
		case "proto":
			proto = f[1]
		case "port", "rport":
			port = f[1]
		}
	}
	for i := range remotes {
		remotes[i].proto = cmp.Or(remotes[i].proto, proto)
		remotes[i].port = cmp.Or(remotes[i].port, port)
	}
	return remotes, nil
}

// ParseProfile reads an OpenVPN client configuration; read loads the files it names and may be nil when everything is inline.
func ParseProfile(data []byte, read func(name string) ([]byte, error)) (*Profile, error) {
	p := &Profile{}
	proto, port := "udp", "1194"
	var remotes []remoteLine
	blob := func(args []string, inline []byte) ([]byte, error) {
		if inline != nil {
			return inline, nil
		}
		if len(args) == 0 {
			return nil, errors.New("ovpn: a directive of the profile misses its file")
		}
		if read == nil {
			return nil, fmt.Errorf("ovpn: the profile names the file %q", args[0])
		}
		return read(args[0])
	}

	lines := strings.Split(string(data), "\n")
	for i := 0; i < len(lines); i++ {
		line := strings.TrimSpace(lines[i])
		var name string
		var args []string
		var inline []byte
		if strings.HasPrefix(line, "<") && strings.HasSuffix(line, ">") && !strings.HasPrefix(line, "</") {
			name = line[1 : len(line)-1]
			end := "</" + name + ">"
			var body []string
			for i++; i < len(lines) && strings.TrimSpace(lines[i]) != end; i++ {
				body = append(body, lines[i])
			}
			if i == len(lines) {
				return nil, fmt.Errorf("ovpn: the block <%s> of the profile has no end", name)
			}
			if name == "connection" {
				r, err := connection(body)
				if err != nil {
					return nil, err
				}
				remotes = append(remotes, r...)
				continue
			}
			inline = []byte(strings.Join(body, "\n") + "\n")
		} else {
			f, err := splitLine(line)
			if err != nil {
				return nil, err
			}
			if len(f) == 0 {
				continue
			}
			name, args = strings.TrimPrefix(f[0], "--"), f[1:]
		}
		arg := func(n int) string {
			if n < len(args) {
				return args[n]
			}
			return ""
		}
		if what, ok := refused[name]; ok {
			return nil, fmt.Errorf("ovpn: the profile asks for %s, which is not supported", what)
		}
		var err error
		switch name {
		case "remote":
			if arg(0) == "" {
				return nil, errors.New("ovpn: a remote of the profile has no host")
			}
			remotes = append(remotes, remoteLine{arg(0), arg(1), arg(2)})
		case "proto":
			proto = arg(0)
		case "port", "rport":
			port = arg(0)
		case "remote-random":
			p.RemoteRandom = true
		case "route", "route-ipv6", "redirect-gateway", "redirect-private", "dhcp-option", "dns", "block-ipv6":
			p.local = append(p.local, strings.Join(append([]string{name}, args...), " "))
		case "route-nopull":
			p.noPull = true
		case "pull-filter":
			if arg(0) != "accept" && arg(0) != "ignore" && arg(0) != "reject" || arg(1) == "" {
				return nil, fmt.Errorf("ovpn: pull-filter %q is not known", strings.Join(args, " "))
			}
			p.filters = append(p.filters, pullFilter{arg(0) == "accept", arg(1)})
		case "dev", "dev-type":
			if strings.HasPrefix(arg(0), "tap") {
				return nil, errors.New("ovpn: the profile asks for a tap device, which is not supported")
			}
		case "ca":
			p.CA, err = blob(args, inline)
		case "cert":
			p.Cert, err = blob(args, inline)
		case "key":
			p.Key, err = blob(args, inline)
		case "askpass":
			if inline != nil || arg(0) != "" {
				var pass []byte
				if pass, err = blob(args, inline); err == nil {
					p.KeyPassword, _ = twoLines(pass)
				}
			}
		case "tls-auth":
			if p.TLSAuth, err = blob(args, inline); err == nil && inline == nil && arg(1) != "" {
				p.KeyDirection, err = keyDirection(arg(1))
			}
		case "key-direction":
			p.KeyDirection, err = keyDirection(arg(0))
		case "tls-crypt":
			p.TLSCrypt, err = blob(args, inline)
		case "tls-crypt-v2":
			p.TLSCryptV2, err = blob(args, inline)
		case "peer-fingerprint":
			text := arg(0)
			if inline != nil {
				text = string(inline)
			}
			for s := range strings.FieldsSeq(text) {
				var fp [sha256.Size]byte
				if fp, err = parseFingerprint(s); err != nil {
					break
				}
				p.Fingerprints = append(p.Fingerprints, fp)
			}
		case "auth-user-pass":
			var creds []byte
			if inline != nil || arg(0) != "" {
				if creds, err = blob(args, inline); err != nil {
					break
				}
			}
			p.Username, p.Password = twoLines(creds)
			p.UserPass = p.Username == "" || p.Password == ""
		case "static-challenge":
			p.ChallengeText, p.ChallengeEcho = arg(0), arg(1) == "1"
		case "cipher", "data-ciphers-fallback":
			p.Cipher = arg(0)
		case "data-ciphers", "ncp-ciphers":
			p.Ciphers = nil
			for s := range strings.SplitSeq(arg(0), ":") {
				s = strings.TrimPrefix(s, "?")
				if _, cerr := findCipher(s); cerr == nil {
					p.Ciphers = append(p.Ciphers, s)
				}
			}
			if len(p.Ciphers) == 0 {
				err = fmt.Errorf("ovpn: none of the data ciphers %q is supported", arg(0))
			}
		case "auth":
			p.Auth = arg(0)
			_, err = digest(p.Auth)
		case "ns-cert-type", "remote-cert-tls":
			if arg(0) != "server" {
				err = fmt.Errorf("ovpn: %s %q makes no sense for a client", name, arg(0))
			}
			p.ServerCert = true
		case "remote-cert-eku":
			if arg(0) != "TLS Web Server Authentication" && arg(0) != "serverAuth" && arg(0) != "1.3.6.1.5.5.7.3.1" {
				err = fmt.Errorf("ovpn: remote-cert-eku %q is not supported", arg(0))
			}
			p.ServerCert = true
		case "verify-x509-name":
			if arg(0) == "" {
				return nil, errors.New("ovpn: verify-x509-name of the profile has no name")
			}
			p.VerifyName = arg(0)
			switch arg(1) {
			case "", "subject":
				p.VerifyNameKind = NameSubject
			case "name":
				p.VerifyNameKind = NameExact
			case "name-prefix":
				p.VerifyNameKind = NamePrefix
			default:
				err = fmt.Errorf("ovpn: verify-x509-name type %q is not known", arg(1))
			}
		case "tls-version-min":
			p.MinTLS, err = tlsVersion(arg(0))
		case "comp-lzo":
			p.Compress = FramingLZO
		case "compress":
			p.Compress = compressFraming(args)
		case "keepalive":
			p.Ping, p.PingRestart = seconds(arg(0)), seconds(arg(1))
		case "ping":
			p.Ping = seconds(arg(0))
		case "ping-restart", "ping-exit":
			p.PingRestart = seconds(arg(0))
		case "server-poll-timeout", "connect-timeout":
			p.Timeout = seconds(arg(0))
		case "reneg-sec":
			if p.Renegotiate = seconds(arg(0)); p.Renegotiate == 0 {
				p.Renegotiate = -1
			}
		case "setenv":
			if strings.HasPrefix(arg(0), "UV_") && arg(1) != "" {
				p.PeerInfo = append(p.PeerInfo, arg(0)+"="+arg(1))
			}
		default:
			p.Ignored = append(p.Ignored, name)
		}
		if err != nil {
			return nil, err
		}
	}
	for _, r := range remotes {
		network, err := remoteNetwork(cmp.Or(r.proto, proto))
		if err != nil {
			return nil, err
		}
		rport := cmp.Or(r.port, port)
		if n, err := strconv.Atoi(rport); err != nil || n < 1 || n > 65535 {
			return nil, fmt.Errorf("ovpn: %q is not a port", rport)
		}
		p.Remotes = append(p.Remotes, Remote{Network: network, Address: net.JoinHostPort(r.host, rport)})
	}
	if len(p.Remotes) == 0 {
		return nil, errors.New("ovpn: the profile names no remote")
	}
	return p, nil
}

func keyDirection(s string) (Direction, error) {
	switch s {
	case "0":
		return DirectionNormal, nil
	case "1":
		return DirectionInverse, nil
	case "bidirectional":
		return DirectionNone, nil
	}
	return 0, fmt.Errorf("ovpn: key direction %q is not known", s)
}
