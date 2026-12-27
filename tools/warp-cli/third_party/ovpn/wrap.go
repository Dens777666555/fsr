package ovpn

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/md5"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/subtle"
	"encoding/binary"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"fmt"
	"hash"
	"strings"
	"time"
)

const (
	staticKeySize  = 256
	earlyNegStart  = 0x0f000000
	maxWrappedKey  = 1024
	tlvEarlyNeg    = 1
	earlyResendWKC = 1
)

var (
	errAuth   = errors.New("ovpn: packet failed authentication")
	errReplay = errors.New("ovpn: replayed packet")
)

// Direction is the key-direction of a tls-auth key.
type Direction int

const (
	// DirectionNone is no key-direction.
	DirectionNone Direction = iota
	// DirectionNormal is key-direction 0.
	DirectionNormal
	// DirectionInverse is key-direction 1.
	DirectionInverse
)

type wrapper interface {
	seal(c *control) []byte
	open(b []byte) (*control, error)
}

func parseStaticKey(data []byte) ([]byte, error) {
	const begin, end = "-----BEGIN OpenVPN Static key V1-----", "-----END OpenVPN Static key V1-----"
	_, rest, ok := strings.Cut(string(data), begin)
	if !ok {
		return nil, errors.New("ovpn: not an OpenVPN static key")
	}
	body, _, ok := strings.Cut(rest, end)
	if !ok {
		return nil, errors.New("ovpn: the static key has no end line")
	}
	key, err := hex.DecodeString(strings.Join(strings.Fields(body), ""))
	if err != nil || len(key) != staticKeySize {
		return nil, errors.New("ovpn: the static key is not 2048 bits of hex")
	}
	return key, nil
}

func digest(name string) (func() hash.Hash, error) {
	switch strings.ToUpper(name) {
	case "", "SHA1", "SHA-1":
		return sha1.New, nil
	case "SHA224", "SHA-224":
		return sha256.New224, nil
	case "SHA256", "SHA-256":
		return sha256.New, nil
	case "SHA384", "SHA-384":
		return sha512.New384, nil
	case "SHA512", "SHA-512":
		return sha512.New, nil
	case "MD5":
		return md5.New, nil
	}
	return nil, fmt.Errorf("ovpn: digest %q is not supported", name)
}

type wrapCounter struct {
	id   uint32
	time uint32
	seen replay
}

func (w *wrapCounter) next(b []byte) []byte {
	if w.time == 0 {
		w.time = uint32(time.Now().Unix())
	}
	w.id++
	b = binary.BigEndian.AppendUint32(b, w.id)
	return binary.BigEndian.AppendUint32(b, w.time)
}

func replayValue(b []byte) uint64 {
	return uint64(binary.BigEndian.Uint32(b[4:]))<<32 | uint64(binary.BigEndian.Uint32(b))
}

type plainWrap struct{}

func (plainWrap) seal(c *control) []byte {
	return c.appendBody(c.appendHead(make([]byte, 0, 64+len(c.payload))))
}

func (plainWrap) open(b []byte) (*control, error) {
	if len(b) < 9 {
		return nil, errShort
	}
	return parseControl(b, b[9:])
}

type authWrap struct {
	wrapCounter
	key     []byte
	hash    func() hash.Hash
	size    int
	out, in []byte
}

func newAuthWrap(key []byte, dir Direction, name string) (*authWrap, error) {
	h, err := digest(name)
	if err != nil {
		return nil, err
	}
	w := &authWrap{key: key, hash: h, size: h().Size()}
	first, second := key[64:64+w.size], key[192:192+w.size]
	switch dir {
	case DirectionNormal:
		w.out, w.in = first, second
	case DirectionInverse:
		w.out, w.in = second, first
	default:
		w.out, w.in = first, first
	}
	return w, nil
}

func (w *authWrap) sum(key, counter, head, body []byte) []byte {
	m := hmac.New(w.hash, key)
	m.Write(counter)
	m.Write(head)
	m.Write(body)
	return m.Sum(nil)
}

func (w *authWrap) seal(c *control) []byte {
	head := c.appendHead(nil)
	counter := w.next(nil)
	body := c.appendBody(nil)
	b := make([]byte, 0, len(head)+w.size+len(counter)+len(body))
	b = append(b, head...)
	b = append(b, w.sum(w.out, counter, head, body)...)
	b = append(b, counter...)
	return append(b, body...)
}

func (w *authWrap) open(b []byte) (*control, error) {
	if len(b) < 9+w.size+8 {
		return nil, errShort
	}
	head, mac, counter, body := b[:9], b[9:9+w.size], b[9+w.size:17+w.size], b[17+w.size:]
	if !hmac.Equal(mac, w.sum(w.in, counter, head, body)) {
		return nil, errAuth
	}
	if !w.seen.accept(replayValue(counter)) {
		return nil, errReplay
	}
	return parseControl(head, body)
}

type cryptWrap struct {
	wrapCounter
	key               []byte
	outBlock, inBlock cipher.Block
	outMAC, inMAC     []byte
	wrapped           []byte
}

func newCryptWrap(key []byte) (*cryptWrap, error) {
	if len(key) != staticKeySize {
		return nil, errors.New("ovpn: a tls-crypt key is 2048 bits")
	}
	w := &cryptWrap{key: key, outMAC: key[192:224], inMAC: key[64:96]}
	var err error
	if w.outBlock, err = aes.NewCipher(key[128:160]); err != nil {
		return nil, err
	}
	if w.inBlock, err = aes.NewCipher(key[0:32]); err != nil {
		return nil, err
	}
	return w, nil
}

func newCryptWrapV2(data []byte) (*cryptWrap, error) {
	block := findPEM(data, func(b *pem.Block) bool { return b.Type == "OpenVPN tls-crypt-v2 client key" })
	if block == nil {
		return nil, errors.New("ovpn: no tls-crypt-v2 client key found")
	}
	b := block.Bytes
	if len(b) < staticKeySize+32+2 || len(b)-staticKeySize > maxWrappedKey {
		return nil, errors.New("ovpn: the tls-crypt-v2 client key has a wrong size")
	}
	wrapped := b[staticKeySize:]
	if int(binary.BigEndian.Uint16(wrapped[len(wrapped)-2:])) != len(wrapped) {
		return nil, errors.New("ovpn: the tls-crypt-v2 client key is damaged")
	}
	w, err := newCryptWrap(b[:staticKeySize])
	if err != nil {
		return nil, err
	}
	w.wrapped = wrapped
	w.id = earlyNegStart - 1
	return w, nil
}

func cryptTag(key, head, body []byte) []byte {
	m := hmac.New(sha256.New, key)
	m.Write(head)
	m.Write(body)
	return m.Sum(nil)
}

func (w *cryptWrap) seal(c *control) []byte {
	head := w.next(c.appendHead(make([]byte, 0, 17)))
	body := c.appendBody(nil)
	tag := cryptTag(w.outMAC, head, body)
	b := make([]byte, len(head)+len(tag)+len(body), len(head)+len(tag)+len(body)+len(w.wrapped))
	copy(b, head)
	copy(b[len(head):], tag)
	cipher.NewCTR(w.outBlock, tag[:16]).XORKeyStream(b[len(head)+len(tag):], body)
	if c.op == opHardResetClientV3 || c.op == opControlWKC {
		b = append(b, w.wrapped...)
	}
	return b
}

func (w *cryptWrap) open(b []byte) (*control, error) {
	if len(b) < 17+32 {
		return nil, errShort
	}
	head, tag := b[:17], b[17:49]
	body := make([]byte, len(b)-49)
	cipher.NewCTR(w.inBlock, tag[:16]).XORKeyStream(body, b[49:])
	if !hmac.Equal(tag, cryptTag(w.inMAC, head, body)) {
		return nil, errAuth
	}
	if !w.seen.accept(replayValue(head[9:])) {
		return nil, errReplay
	}
	return parseControl(head, body)
}

func findPEM(data []byte, match func(b *pem.Block) bool) *pem.Block {
	for {
		var block *pem.Block
		if block, data = pem.Decode(data); block == nil || match(block) {
			return block
		}
	}
}

func resendWrappedKey(payload []byte) bool {
	for len(payload) >= 4 {
		typ := binary.BigEndian.Uint16(payload)
		n := int(binary.BigEndian.Uint16(payload[2:]))
		payload = payload[4:]
		if n > len(payload) {
			return false
		}
		if typ == tlvEarlyNeg && n >= 2 {
			return binary.BigEndian.Uint16(payload)&earlyResendWKC != 0
		}
		payload = payload[n:]
	}
	return false
}

func prf(out, secret []byte, label string, seeds ...[]byte) {
	seed := bytes.Join(append([][]byte{[]byte(label)}, seeds...), nil)
	half := (len(secret) + 1) / 2
	expand(md5.New, secret[:half], seed, out)
	other := make([]byte, len(out))
	expand(sha1.New, secret[len(secret)-half:], seed, other)
	subtle.XORBytes(out, out, other)
}

func expand(h func() hash.Hash, secret, seed, out []byte) {
	m := hmac.New(h, secret)
	m.Write(seed)
	a := m.Sum(nil)
	for len(out) > 0 {
		m.Reset()
		m.Write(a)
		m.Write(seed)
		out = out[copy(out, m.Sum(nil)):]
		m.Reset()
		m.Write(a)
		a = m.Sum(nil)
	}
}
