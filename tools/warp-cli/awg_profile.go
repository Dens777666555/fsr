package main

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"time"
)

const registerURL = "https://api.cloudflareclient.com/v0a5641/reg"

var (
	errRegistration = errors.New("WARP registration failed")
	errAWGProfile   = errors.New("invalid or inaccessible AWG profile")
)

// Store only what the WireGuard device needs. Never persist or print the
// registration response, licence, account token, or a remote endpoint.
type awgConfig struct {
	Private string     `json:"private_key"`
	Public  string     `json:"peer_public_key"`
	Address netip.Addr `json:"address"`
}

func (c awgConfig) profile() (wgProfile, error) {
	priv, e1 := keyHex(c.Private)
	pub, e2 := keyHex(c.Public)
	if e1 != nil || e2 != nil || !c.Address.Is4() || !c.Address.IsPrivate() {
		return wgProfile{}, errAWGProfile
	}
	return wgProfile{private: priv, public: pub, local: c.Address, mtu: mtu}, nil
}

func registerAWG(ctx context.Context, client *http.Client) (awgConfig, error) {
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return awgConfig{}, errRegistration
	}
	public := base64.StdEncoding.EncodeToString(key.PublicKey().Bytes())
	// The explicit -awg operation opts in to the free consumer service.
	// No device identifiers, config paths or private material go on the wire.
	body, err := json.Marshal(map[string]string{
		"key": public, "key_type": "curve25519", "tunnel_type": "wireguard",
		"fcm_token": "", "install_id": "", "serial_number": "", "locale": "en_US",
		"os_version": "16.0.0", "model": "FSR", "tos": time.Now().UTC().Format(time.RFC3339Nano),
	})
	if err != nil {
		return awgConfig{}, errRegistration
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, registerURL, bytes.NewReader(body))
	if err != nil {
		return awgConfig{}, errRegistration
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "1.1.1.1/6.38.9-5641 (Android 16.0.0)")
	req.Header.Set("CF-Client-Version", "a-6.38.9-5641")
	resp, err := client.Do(req)
	if err != nil {
		return awgConfig{}, errRegistration
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusCreated {
		return awgConfig{}, errRegistration
	}
	var r struct {
		Key    string `json:"key"`
		Tunnel string `json:"tunnel_type"`
		Config struct {
			Interface struct {
				Addresses struct {
					V4 string `json:"v4"`
				} `json:"addresses"`
			} `json:"interface"`
			Peers []struct {
				Public string `json:"public_key"`
			} `json:"peers"`
		} `json:"config"`
	}
	const maxReply = 64 << 10
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxReply+1))
	if err != nil || len(data) > maxReply || json.Unmarshal(data, &r) != nil || len(r.Config.Peers) == 0 ||
		(r.Key != "" && r.Key != public) || (r.Tunnel != "" && r.Tunnel != "wireguard") {
		return awgConfig{}, errRegistration
	}
	ip, err := netip.ParseAddr(r.Config.Interface.Addresses.V4)
	if err != nil {
		return awgConfig{}, errRegistration
	}
	c := awgConfig{Private: base64.StdEncoding.EncodeToString(key.Bytes()), Public: r.Config.Peers[0].Public, Address: ip}
	if _, err = c.profile(); err != nil {
		return awgConfig{}, errRegistration
	}
	return c, nil
}

func registrationClient() *http.Client {
	return &http.Client{Timeout: 9 * time.Second, CheckRedirect: noRedirect, Transport: &http.Transport{
		TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12},
		DisableKeepAlives: true, DisableCompression: true,
	}}
}

// A missing file is the only reason to register. Never overwrite an invalid
// file, a symlink, an existing MASQUE profile, or a concurrent writer.
func awgProfile(ctx context.Context, path string, client *http.Client) (wgProfile, error) {
	dir := filepath.Dir(path)
	parent, err := os.Lstat(dir)
	if err != nil || !parent.IsDir() || (runtime.GOOS != "windows" && parent.Mode().Perm()&0022 != 0) {
		return wgProfile{}, errAWGProfile
	}
	st, err := os.Lstat(path)
	if err == nil {
		if !st.Mode().IsRegular() || st.Size() > 4096 || (runtime.GOOS != "windows" && st.Mode().Perm() != 0600) {
			return wgProfile{}, errAWGProfile
		}
		f, err := os.Open(path)
		if err != nil {
			return wgProfile{}, errAWGProfile
		}
		defer f.Close()
		opened, err := f.Stat()
		if err != nil || !os.SameFile(st, opened) {
			return wgProfile{}, errAWGProfile
		}
		var cfg awgConfig
		data, err := io.ReadAll(io.LimitReader(f, 4097))
		if err != nil || len(data) > 4096 || json.Unmarshal(data, &cfg) != nil {
			return wgProfile{}, errAWGProfile
		}
		return cfg.profile()
	}
	if !errors.Is(err, os.ErrNotExist) {
		return wgProfile{}, errAWGProfile
	}
	tmp, err := os.CreateTemp(dir, ".awg-*")
	if err != nil {
		return wgProfile{}, errAWGProfile
	}
	defer os.Remove(tmp.Name())
	cfg, err := registerAWG(ctx, client)
	if err != nil {
		tmp.Close()
		return wgProfile{}, err
	}
	err = tmp.Chmod(0600)
	if err == nil {
		err = json.NewEncoder(tmp).Encode(cfg)
	}
	if err == nil {
		err = tmp.Sync()
	}
	if tmp.Close() != nil || err != nil || os.Link(tmp.Name(), path) != nil {
		return wgProfile{}, errAWGProfile
	}
	return cfg.profile()
}
