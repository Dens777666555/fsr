package main

import (
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/netip"
	"os"
	"strings"
	"time"

	"github.com/Diniboy1123/usque/config"
)

const (
	defaultSNI  = "consumer-masque.cloudflareclient.com"
	defaultPort = 443
)

func validDomain(s string) bool {
	if len(s) > 253 || !strings.Contains(s, ".") {
		return false
	}
	// Match fsr_valid_sni, including the restriction on numeric TLDs.
	tld := s[strings.LastIndexByte(s, '.')+1:]
	if !strings.HasPrefix(tld, "xn--") && strings.Trim(tld, "abcdefghijklmnopqrstuvwxyz") != "" {
		return false
	}
	for _, label := range strings.Split(s, ".") {
		if len(label) < 1 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, ch := range label {
			if !(ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' || ch == '-') {
				return false
			}
		}
	}
	return true
}

// IsGlobalUnicast also includes private, shared, benchmark and documentation networks.
func publicIPv4(ip netip.Addr) bool {
	if !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return false
	}
	for _, block := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4"} {
		if netip.MustParsePrefix(block).Contains(ip) {
			return false
		}
	}
	return true
}

func (p profile) withOptions(o options) profile {
	if o.sni != "" {
		p.tls = p.tls.Clone()
		p.tls.ServerName = o.sni
	}
	for _, addr := range []*netip.AddrPort{&p.h3, &p.h2} {
		ip, port := addr.Addr(), addr.Port()
		if o.endpoint.IsValid() {
			ip = o.endpoint
		}
		if o.port != 0 {
			port = uint16(o.port)
		}
		*addr = netip.AddrPortFrom(ip, port)
	}
	return p
}

var errPeer = errors.New("WARP endpoint public key does not match the profile")

type profile struct {
	local      netip.Addr
	h3, h2     netip.AddrPort
	tls        *tls.Config
	traceRoots *x509.CertPool // nil uses the system roots, independently of the WARP pin
}

func loadProfile(path string) (profile, error) {
	f, err := os.Open(path)
	if err != nil {
		return profile{}, err
	}
	defer f.Close()
	const limit = 64 << 10
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return profile{}, err
	}
	var cfg config.Config
	if len(data) > limit || json.Unmarshal(data, &cfg) != nil {
		return profile{}, errors.New("expected a usque JSON profile up to 64 KiB")
	}
	if cfg.EndpointH2V4 == "" {
		cfg.EndpointH2V4 = config.DefaultEndpointH2V4
	}
	var p profile
	for _, field := range []struct {
		name, value string
		dst         *netip.AddrPort
	}{
		{"endpoint_v4", cfg.EndpointV4, &p.h3},
		{"endpoint_h2_v4", cfg.EndpointH2V4, &p.h2},
	} {
		ip, err := netip.ParseAddr(field.value)
		if err != nil || !ip.Is4() || !ip.IsGlobalUnicast() {
			return profile{}, fmt.Errorf("invalid IPv4 address in %s", field.name)
		}
		*field.dst = netip.AddrPortFrom(ip, defaultPort)
	}
	p.local, err = netip.ParseAddr(cfg.IPv4)
	if err != nil || !p.local.Is4() || !p.local.IsGlobalUnicast() {
		return profile{}, errors.New("invalid assigned ipv4")
	}
	key, err := cfg.GetEcPrivateKey()
	if err != nil {
		return profile{}, errors.New("invalid private_key")
	}
	peer, err := cfg.GetEcEndpointPublicKey()
	if err != nil {
		return profile{}, errors.New("invalid endpoint_pub_key")
	}

	now := time.Now()
	cert := &x509.Certificate{SerialNumber: big.NewInt(1), NotBefore: now.Add(-time.Minute), NotAfter: now.Add(24 * time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, &key.PublicKey, key)
	if err != nil {
		return profile{}, fmt.Errorf("creating client certificate: %w", err)
	}
	p.tls = &tls.Config{
		ServerName:   defaultSNI,
		MinVersion:   tls.VersionTLS13,
		Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}},
		// WARP authenticates the endpoint by its enrolled key, not a Web PKI name.
		InsecureSkipVerify: true,
		VerifyConnection: func(cs tls.ConnectionState) error {
			if len(cs.PeerCertificates) == 0 || !peer.Equal(cs.PeerCertificates[0].PublicKey) {
				return errPeer
			}
			return nil
		},
	}
	return p, nil
}
