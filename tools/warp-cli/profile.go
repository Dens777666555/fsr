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
	"time"

	"github.com/Diniboy1123/usque/config"
)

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
		*field.dst = netip.AddrPortFrom(ip, 443)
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
		ServerName:   "consumer-masque.cloudflareclient.com",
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
