package ovpn

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"hash"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/crypto/chacha20poly1305"
)

const (
	tagSize       = 16
	gcmLimit      = 1<<36 - 1
	failLimit     = 1 << 36
	epochCounter  = 1<<48 - 1
	epochLimit    = 0xf000
	epochAhead    = 4
	packetIDLimit = 0xff000000
	packetIDEnd   = 0xfffff000
	occExit       = 6
)

var (
	pingMagic = []byte{0x2a, 0x18, 0x7b, 0xf3, 0x64, 0x1e, 0xb4, 0xcb, 0x07, 0xed, 0x2d, 0x0a, 0x98, 0x1f, 0xc7, 0x48}
	occMagic  = []byte{0x28, 0x7f, 0x34, 0x6b, 0xd4, 0xef, 0x7a, 0x81, 0x2d, 0x56, 0xb8, 0xd3, 0xaf, 0xc5, 0x45, 0x9c}
)

var (
	errCompressed = errors.New("ovpn: unknown compression of a packet")
	errKeyUsedUp  = errors.New("ovpn: the data key is used up")
)

// Framing is the compression framing of data packets; nothing is sent compressed.
type Framing int

const (
	FramingNone Framing = iota
	// FramingLZO is comp-lzo and compress lzo.
	FramingLZO
	// FramingStub is compress without argument, compress stub and compress lz4.
	FramingStub
	// FramingStubV2 is compress stub-v2 and compress lz4-v2.
	FramingStubV2
)

const (
	noCompress     = 0xfa
	noCompressSwap = 0xfb
	lzoCompress    = 0x66
	lz4Compress    = 0x69
	v2Indicator    = 0x50
)

func (f Framing) wrap(b []byte) []byte {
	switch f {
	case FramingLZO:
		return append([]byte{noCompress}, b...)
	case FramingStub:
		if len(b) == 0 {
			return []byte{noCompressSwap}
		}
		out := make([]byte, 0, len(b)+1)
		out = append(out, noCompressSwap)
		out = append(out, b[1:]...)
		return append(out, b[0])
	case FramingStubV2:
		if len(b) > 0 && b[0] == v2Indicator {
			return append([]byte{v2Indicator, 0}, b...)
		}
	}
	return b
}

func (f Framing) unwrap(b []byte) ([]byte, error) {
	switch f {
	case FramingLZO:
		if len(b) == 0 {
			return nil, errShort
		}
		switch b[0] {
		case noCompress:
			return b[1:], nil
		case lzoCompress:
			return inflateLZO(b[1:])
		}
		return nil, errCompressed
	case FramingStub:
		if len(b) == 0 {
			return nil, errShort
		}
		kind := b[0]
		if len(b) == 1 {
			b = b[1:]
		} else {
			last := len(b) - 1
			b[0] = b[last]
			b = b[:last]
		}
		switch kind {
		case noCompressSwap:
			return b, nil
		case lz4Compress:
			return inflateLZ4(b)
		}
		return nil, errCompressed
	case FramingStubV2:
		if len(b) > 0 && b[0] == v2Indicator {
			if len(b) < 2 {
				return nil, errShort
			}
			switch b[1] {
			case 0:
				return b[2:], nil
			case 1:
				return inflateLZ4(b[2:])
			}
			return nil, errCompressed
		}
	}
	return b, nil
}

type cipherSpec struct {
	name   string
	keyLen int
	aead   func(key []byte) (cipher.AEAD, error)
	limit  uint64
}

func gcm(key []byte) (cipher.AEAD, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

var ciphers = []cipherSpec{
	{"AES-256-GCM", 32, gcm, gcmLimit},
	{"AES-128-GCM", 16, gcm, gcmLimit},
	{"AES-192-GCM", 24, gcm, gcmLimit},
	{"CHACHA20-POLY1305", 32, chacha20poly1305.New, 0},
	{"AES-256-CBC", 32, nil, 0},
	{"AES-192-CBC", 24, nil, 0},
	{"AES-128-CBC", 16, nil, 0},
}

func findCipher(name string) (cipherSpec, error) {
	for _, c := range ciphers {
		if strings.EqualFold(c.name, name) {
			return c, nil
		}
	}
	return cipherSpec{}, fmt.Errorf("ovpn: data cipher %q is not supported", name)
}

type cbcMode interface {
	cipher.BlockMode
	SetIV(iv []byte)
}

type direction struct {
	aead cipher.AEAD
	iv   [8]byte

	mu   sync.Mutex
	mode cbcMode
	mac  hash.Hash
	sum  []byte
}

func (d *direction) crypt(iv, text []byte) {
	d.mode.SetIV(iv)
	d.mode.CryptBlocks(text, text)
}

func blocks(size int) uint64 {
	return uint64(size+aes.BlockSize-1) / aes.BlockSize
}

func (d *direction) digest(b []byte) []byte {
	d.mac.Reset()
	d.mac.Write(b)
	return d.mac.Sum(d.sum[:0])
}

type epochKey struct {
	epoch  uint16
	aead   cipher.AEAD
	iv     [12]byte
	seen   replay
	blocks uint64
	failed uint64
}

func expandLabel(secret []byte, label string, size int) ([]byte, error) {
	info := binary.BigEndian.AppendUint16(nil, uint16(size))
	info = append(info, byte(5+len(label)))
	info = append(info, "ovpn "+label...)
	info = append(info, 0)
	return hkdf.Expand(sha256.New, secret, string(info), size)
}

func newEpochKey(spec cipherSpec, secret []byte, epoch uint16) (*epochKey, error) {
	key, err := expandLabel(secret, "data_key", spec.keyLen)
	if err != nil {
		return nil, err
	}
	iv, err := expandLabel(secret, "data_iv", 12)
	if err != nil {
		return nil, err
	}
	e := &epochKey{epoch: epoch}
	copy(e.iv[:], iv)
	e.aead, err = spec.aead(key)
	return e, err
}

func (e *epochKey) nonce(dst, id []byte) {
	copy(dst, e.iv[:])
	for i, v := range id {
		dst[i] ^= v
	}
}

type epochs struct {
	spec   cipherSpec
	wanted atomic.Uint32

	sendMu     sync.Mutex
	sendSecret []byte
	send       *epochKey
	counter    uint64

	recvMu     sync.Mutex
	recvSecret []byte
	recvTop    uint16
	cur, old   *epochKey
	future     [epochAhead]*epochKey
}

func newEpochs(spec cipherSpec, send, recv []byte) (*epochs, error) {
	e := &epochs{spec: spec, sendSecret: bytes.Clone(send), recvSecret: bytes.Clone(recv), recvTop: 1}
	var err error
	if e.send, err = newEpochKey(spec, e.sendSecret, 1); err != nil {
		return nil, err
	}
	if e.cur, err = newEpochKey(spec, e.recvSecret, 1); err != nil {
		return nil, err
	}
	return e, e.fill()
}

func (e *epochs) fill() error {
	n := 0
	for _, k := range e.future {
		if k != nil && k.epoch > e.cur.epoch {
			e.future[n] = k
			n++
		}
	}
	for ; n < epochAhead; n++ {
		next, err := expandLabel(e.recvSecret, "datakey upd", 32)
		if err != nil {
			return err
		}
		e.recvSecret, e.recvTop = next, e.recvTop+1
		if e.future[n], err = newEpochKey(e.spec, next, e.recvTop); err != nil {
			return err
		}
	}
	return nil
}

func (e *epochs) advance(epoch uint16) error {
	secret := e.sendSecret
	for range epoch - e.send.epoch {
		var err error
		if secret, err = expandLabel(secret, "datakey upd", 32); err != nil {
			return err
		}
	}
	k, err := newEpochKey(e.spec, secret, epoch)
	if err != nil {
		return err
	}
	e.sendSecret, e.send, e.counter = secret, k, 0
	return nil
}

func (e *epochs) want(epoch uint16) {
	for {
		old := e.wanted.Load()
		if uint32(epoch) <= old || e.wanted.CompareAndSwap(old, uint32(epoch)) {
			return
		}
	}
}

func (e *epochs) next(size int) (*epochKey, uint64, error) {
	e.sendMu.Lock()
	defer e.sendMu.Unlock()
	epoch := max(e.send.epoch, uint16(e.wanted.Load()))
	if epoch < 0xffff && epoch == e.send.epoch && (e.counter == epochCounter || e.spec.limit > 0 && e.send.blocks+e.counter > e.spec.limit) {
		epoch++
	}
	if epoch != e.send.epoch {
		if err := e.advance(epoch); err != nil {
			return nil, 0, err
		}
	}
	if e.counter == epochCounter {
		return nil, 0, errKeyUsedUp
	}
	e.counter++
	e.send.blocks += blocks(size)
	return e.send, uint64(e.send.epoch)<<48 | e.counter, nil
}

func (e *epochs) seal(b, plain []byte) ([]byte, error) {
	k, id, err := e.next(len(plain))
	if err != nil {
		return nil, err
	}
	head := len(b)
	b = binary.BigEndian.AppendUint64(b, id)
	size := len(b) + len(plain) + tagSize
	nonce := b[size : size+12]
	k.nonce(nonce, b[head:])
	return k.aead.Seal(b, nonce, plain, b), nil
}

func (e *epochs) open(b []byte) ([]byte, error) {
	const head = 4
	if len(b) < head+8+tagSize {
		return nil, errShort
	}
	if b[0]>>3 != opDataV2 {
		return nil, errAuth
	}
	e.recvMu.Lock()
	defer e.recvMu.Unlock()
	id := binary.BigEndian.Uint64(b[head:])
	epoch, counter := uint16(id>>48), id&epochCounter
	var k *epochKey
	switch {
	case epoch == e.cur.epoch:
		k = e.cur
	case e.old != nil && epoch == e.old.epoch:
		k = e.old
	case epoch > e.cur.epoch && epoch <= e.cur.epoch+epochAhead && epoch < 0xffff-epochAhead:
		k = e.future[epoch-e.cur.epoch-1]
	}
	if k == nil || counter == 0 || k.failed > failLimit {
		return nil, errAuth
	}
	text := b[head+8:]
	out := make([]byte, 0, len(text)+12)
	nonce := out[len(text) : len(text)+12]
	k.nonce(nonce, b[head:head+8])
	plain, err := k.aead.Open(out, nonce, text, b[:head+8])
	if err != nil {
		k.failed++
		if k == e.cur && k.failed > failLimit/2 {
			e.want(k.epoch + 1)
		}
		return nil, errAuth
	}
	if !k.seen.accept(counter) {
		return nil, errReplay
	}
	k.blocks += blocks(len(plain))
	if k.epoch > e.cur.epoch {
		e.old, e.cur = e.cur, k
		if err := e.fill(); err != nil {
			return nil, err
		}
		e.want(k.epoch)
	}
	if k == e.cur && e.spec.limit > 0 && k.blocks+counter > e.spec.limit {
		e.want(k.epoch + 1)
	}
	return plain, nil
}

type dataKey struct {
	id      byte
	peerID  int
	macSize int
	out, in direction
	epochs  *epochs
	created time.Time

	sendID atomic.Uint32
	limit  uint64
	sealed atomic.Uint64
	opened atomic.Uint64
	mu     sync.Mutex
	seen   replay
}

func newDataKey(id byte, peerID int, spec cipherSpec, auth string, material []byte, epoch bool) (*dataKey, error) {
	k := &dataKey{id: id, peerID: peerID, created: time.Now(), limit: spec.limit}
	if epoch {
		if spec.aead == nil || peerID < 0 {
			return nil, errors.New("ovpn: the epoch data format needs an AEAD cipher and a peer id")
		}
		var err error
		k.epochs, err = newEpochs(spec, material[:32], material[128:160])
		return k, err
	}
	var h func() hash.Hash
	if spec.aead == nil {
		var err error
		if h, err = digest(auth); err != nil {
			return nil, err
		}
		k.macSize = h().Size()
	}
	zero := make([]byte, aes.BlockSize)
	for i, d := range []*direction{&k.out, &k.in} {
		key, mac := material[i*128:i*128+spec.keyLen], material[i*128+64:i*128+128]
		var err error
		if spec.aead != nil {
			d.aead, err = spec.aead(key)
			copy(d.iv[:], mac)
		} else {
			var block cipher.Block
			if block, err = aes.NewCipher(key); err == nil {
				d.mac, d.sum = hmac.New(h, mac[:k.macSize]), make([]byte, k.macSize)
				if i == 0 {
					d.mode = cipher.NewCBCEncrypter(block, zero).(cbcMode)
				} else {
					d.mode = cipher.NewCBCDecrypter(block, zero).(cbcMode)
				}
			}
		}
		if err != nil {
			return nil, err
		}
	}
	return k, nil
}

func (k *dataKey) header(b []byte) []byte {
	if k.peerID < 0 {
		return append(b, opDataV1<<3|k.id)
	}
	return binary.BigEndian.AppendUint32(b, uint32(opDataV2<<3|k.id)<<24|uint32(k.peerID)&0xffffff)
}

func (k *dataKey) worn() bool {
	if e := k.epochs; e != nil {
		e.sendMu.Lock()
		defer e.sendMu.Unlock()
		return e.send.epoch >= epochLimit
	}
	if k.limit > 0 && (k.sealed.Load() > k.limit || k.opened.Load() > k.limit) {
		return true
	}
	return k.sendID.Load() >= packetIDLimit
}

func (k *dataKey) seal(plain []byte) ([]byte, error) {
	if k.epochs != nil {
		return k.epochs.seal(k.header(make([]byte, 0, 4+8+len(plain)+tagSize+12)), plain)
	}
	id := k.sendID.Add(1)
	if id >= packetIDEnd {
		k.sendID.Store(packetIDEnd)
		return nil, errKeyUsedUp
	}
	if k.out.aead != nil {
		k.sealed.Add(1 + blocks(len(plain)))
		size := 4 + 4 + tagSize + len(plain) + tagSize
		b := make([]byte, 0, size+12)
		b = k.header(b)
		head := len(b)
		b = binary.BigEndian.AppendUint32(b, id)
		nonce := b[size : size+12]
		copy(nonce, b[head:])
		copy(nonce[4:], k.out.iv[:])
		ad := b
		if k.peerID < 0 {
			ad = b[head:]
		}
		b = k.out.aead.Seal(b[:head+4+tagSize], nonce, plain, ad)
		end := len(b) - tagSize
		copy(b[head+4:], b[end:])
		return b[:end], nil
	}
	pad := aes.BlockSize - (4+len(plain))%aes.BlockSize
	b := make([]byte, 0, 4+k.macSize+aes.BlockSize+4+len(plain)+pad)
	b = k.header(b)
	head := len(b)
	b = b[:head+k.macSize+aes.BlockSize]
	iv := b[head+k.macSize:]
	rand.Read(iv)
	b = binary.BigEndian.AppendUint32(b, id)
	b = append(b, plain...)
	for range pad {
		b = append(b, byte(pad))
	}
	k.out.mu.Lock()
	k.out.crypt(iv, b[head+k.macSize+aes.BlockSize:])
	copy(b[head:], k.out.digest(b[head+k.macSize:]))
	k.out.mu.Unlock()
	return b, nil
}

func (k *dataKey) open(b []byte) ([]byte, error) {
	if k.epochs != nil {
		return k.epochs.open(b)
	}
	if len(b) == 0 {
		return nil, errShort
	}
	head := 1
	if b[0]>>3 == opDataV2 {
		head = 4
	}
	if len(b) < head {
		return nil, errShort
	}
	var id uint32
	var plain []byte
	if k.in.aead != nil {
		if len(b) < head+4+tagSize {
			return nil, errShort
		}
		ad := b[:head+4]
		if head == 1 {
			ad = b[1:5]
		}
		id = binary.BigEndian.Uint32(b[head:])
		tag, text := b[head+4:head+4+tagSize], b[head+4+tagSize:]
		size := len(text) + tagSize
		sealed := make([]byte, 0, size+12)
		sealed = append(sealed, text...)
		sealed = append(sealed, tag...)
		nonce := sealed[size : size+12]
		copy(nonce, b[head:head+4])
		copy(nonce[4:], k.in.iv[:])
		var err error
		if plain, err = k.in.aead.Open(sealed[:0], nonce, sealed, ad); err != nil {
			return nil, errAuth
		}
		k.opened.Add(1 + blocks(len(plain)))
	} else {
		rest := b[head:]
		if len(rest) < k.macSize+2*aes.BlockSize || (len(rest)-k.macSize)%aes.BlockSize != 0 {
			return nil, errShort
		}
		iv, text := rest[k.macSize:k.macSize+aes.BlockSize], bytes.Clone(rest[k.macSize+aes.BlockSize:])
		k.in.mu.Lock()
		ok := hmac.Equal(rest[:k.macSize], k.in.digest(rest[k.macSize:]))
		if ok {
			k.in.crypt(iv, text)
		}
		k.in.mu.Unlock()
		if !ok {
			return nil, errAuth
		}
		pad := int(text[len(text)-1])
		if pad == 0 || pad > aes.BlockSize || len(text)-pad < 4 {
			return nil, errAuth
		}
		id = binary.BigEndian.Uint32(text)
		plain = text[4 : len(text)-pad]
	}
	k.mu.Lock()
	defer k.mu.Unlock()
	if !k.seen.accept(uint64(id)) {
		return nil, errReplay
	}
	return plain, nil
}
