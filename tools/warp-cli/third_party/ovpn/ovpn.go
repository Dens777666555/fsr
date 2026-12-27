// Package ovpn is a client for the OpenVPN protocol that runs in user space.
package ovpn

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"crypto/aes"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Version is the version of this package, sent to the server as IV_VER.
const Version = "0.1.1"

const (
	handshakeWindow    = 60 * time.Second
	pushRetry          = 5 * time.Second
	defaultRenegotiate = time.Hour
	exitWait           = time.Second
	receiveQueue       = 256
	maxPacket          = 0x10000
	maxMessage         = 1 << 15
	datagramRetry      = 50 * time.Millisecond
	pendingLimit       = time.Hour
)

// ErrTimeout is returned when the server did not answer the handshake in time or was silent for longer than ping-restart.
var ErrTimeout = errors.New("ovpn: the server stopped answering")

// NameKind selects the part of the server certificate that Config.VerifyName is compared with.
type NameKind int

const (
	// NameExact compares the common name.
	NameExact NameKind = iota
	// NamePrefix compares the start of the common name.
	NamePrefix
	// NameSubject compares the whole subject, written as "C=US, O=Example, CN=server".
	NameSubject
)

// Config holds the settings of a connection.
type Config struct {
	// Dial opens the connection to the server; nil uses net.Dialer.
	Dial func(ctx context.Context, network, address string) (net.Conn, error)

	// CA, Cert and Key are PEM data.
	CA   []byte
	Cert []byte
	Key  []byte
	// KeyPassword decrypts Key.
	KeyPassword string
	// Fingerprints are SHA-256 fingerprints of accepted server certificates.
	Fingerprints [][sha256.Size]byte
	// VerifyName is verify-x509-name.
	VerifyName     string
	VerifyNameKind NameKind
	// ServerCert is remote-cert-tls server.
	ServerCert bool
	// MinTLS is a crypto/tls version; zero is TLS 1.2.
	MinTLS uint16
	// CipherSuites configures only the OpenVPN control channel through TLS 1.2.
	// A nil list keeps crypto/tls defaults. TLS 1.3 is unaffected.
	CipherSuites []uint16
	// Progress runs synchronously during the initial Dial, never on rekey.
	// Events contain no peer text, certificates, addresses or credentials.
	Progress func(HandshakeEvent)

	Username string
	Password string

	// TLSAuth and TLSCrypt are OpenVPN static keys, TLSCryptV2 a tls-crypt-v2 client key.
	TLSAuth      []byte
	KeyDirection Direction
	TLSCrypt     []byte
	TLSCryptV2   []byte

	// Ciphers is data-ciphers; Cipher is used when the server names none.
	Ciphers []string
	Cipher  string
	// Auth is the digest of tls-auth and of CBC data packets; empty is SHA1.
	Auth string
	// Compress is the framing of comp-lzo or compress.
	Compress Framing

	// Ping and PingRestart apply when the server pushes none.
	Ping        time.Duration
	PingRestart time.Duration
	// Renegotiate is reneg-sec; zero is one hour, negative is never.
	Renegotiate time.Duration

	// PeerInfo lists extra IV_ and UV_ variables as "NAME=value".
	PeerInfo []string

	// Info receives AUTH_PENDING, INFO and INFO_PRE messages, such as "INFO_PRE,WEB_AUTH::https://...".
	Info func(message string)
	// Update receives the options after the server changed them with PUSH_UPDATE.
	Update func(o Options)
	// Challenge answers a question the server asks while the login is pending.
	Challenge func(text string, echo bool) (string, error)
	// Log receives debug messages; it is called from several goroutines.
	Log func(format string, args ...any)

	withoutProto int
}

// HandshakeEvent indicates a completed step during the initial Dial.
type HandshakeEvent uint8

const (
	ResetReceived HandshakeEvent = iota
	TLS12Connected
	TLS12RSAConnected
	TLS13Connected
	KeyExchangeComplete
	AuthPending
	AuthChallenge
	AuthNotice
	PushReceived
)

func (c *Conn) progress(event HandshakeEvent) {
	if c.cfg.Progress != nil {
		c.cfg.Progress(event)
	}
}

type transport struct {
	conn   net.Conn
	stream bool
	r      *bufio.Reader
	buf    []byte
	mu     sync.Mutex
}

func (t *transport) read() ([]byte, error) {
	if !t.stream {
		n, err := t.conn.Read(t.buf)
		if err != nil && !errors.Is(err, net.ErrClosed) && !errors.Is(err, io.EOF) {
			time.Sleep(datagramRetry)
			return nil, nil
		}
		return t.buf[:n], err
	}
	if _, err := io.ReadFull(t.r, t.buf[:2]); err != nil {
		return nil, err
	}
	n := int(binary.BigEndian.Uint16(t.buf))
	_, err := io.ReadFull(t.r, t.buf[:n])
	return t.buf[:n], err
}

func (t *transport) write(b []byte) error {
	if len(b) > 0xffff {
		return errors.New("ovpn: packet too long")
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.stream {
		b = append(binary.BigEndian.AppendUint16(make([]byte, 0, 2+len(b)), uint16(len(b))), b...)
	}
	_, err := t.conn.Write(b)
	if err != nil && !t.stream && !errors.Is(err, net.ErrClosed) {
		return nil
	}
	return err
}

type negotiation struct {
	keyID   byte
	start   time.Time
	rel     *reliable
	tls     *tls.Conn
	control *bufio.Reader
	client  keySource
	server  keySource
}

// Conn is an OpenVPN session; Read and Write carry one IP packet per call.
type Conn struct {
	cfg  *Config
	tr   *transport
	tls  *tls.Config
	sid  sessionID
	done chan struct{}
	rx   chan []byte

	wrapMu  sync.Mutex
	later   *cryptWrap
	wrap    wrapper
	peer    sessionID
	hasPeer bool

	mu          sync.Mutex
	err         error
	negs        [8]*negotiation
	current     *negotiation
	negotiating *negotiation
	push        pushed
	spec        cipherSpec
	frame       Framing
	window      *time.Timer

	keys    [8]atomic.Pointer[dataKey]
	active  atomic.Pointer[dataKey]
	pending *dataKey
	promote time.Time
	lastRx  atomic.Int64
	lastTx  atomic.Int64
}

func (c *Conn) logf(format string, args ...any) {
	if c.cfg.Log != nil {
		c.cfg.Log(format, args...)
	}
}

func newWrapper(cfg *Config) (wrapper, error) {
	switch {
	case cfg.TLSCryptV2 != nil:
		return newCryptWrapV2(cfg.TLSCryptV2)
	case cfg.TLSCrypt != nil:
		key, err := parseStaticKey(cfg.TLSCrypt)
		if err != nil {
			return nil, err
		}
		return newCryptWrap(key)
	case cfg.TLSAuth != nil:
		key, err := parseStaticKey(cfg.TLSAuth)
		if err != nil {
			return nil, err
		}
		return newAuthWrap(key, cfg.KeyDirection, cfg.Auth)
	}
	return plainWrap{}, nil
}

func newConn(cfg *Config) (*Conn, error) {
	c := &Conn{cfg: cfg, done: make(chan struct{}), rx: make(chan []byte, receiveQueue), frame: cfg.Compress}
	var err error
	if c.wrap, err = newWrapper(cfg); err != nil {
		return nil, err
	}
	if _, err = digest(cfg.Auth); err != nil {
		return nil, err
	}
	for _, name := range cfg.allowedCiphers() {
		if _, err = findCipher(name); err != nil {
			return nil, err
		}
	}
	if c.tls, err = tlsConfig(cfg); err != nil {
		return nil, err
	}
	return c, nil
}

// Dial connects to an OpenVPN server over "udp" or "tcp" and returns when the tunnel is up.
func Dial(ctx context.Context, network, address string, cfg *Config) (*Conn, error) {
	return dial(ctx, network, address, cfg, handshakeWindow)
}

func dial(ctx context.Context, network, address string, cfg *Config, window time.Duration) (*Conn, error) {
	var stream bool
	switch network {
	case "udp", "udp4", "udp6":
	case "tcp", "tcp4", "tcp6":
		stream = true
	default:
		return nil, fmt.Errorf("ovpn: network %q is not supported", network)
	}
	c, err := newConn(cfg)
	if err != nil {
		return nil, err
	}
	_, limited := ctx.Deadline()
	dial := cfg.Dial
	if dial == nil {
		dial = (&net.Dialer{}).DialContext
	}
	dialCtx, cancel := ctx, context.CancelFunc(func() {})
	if !limited {
		dialCtx, cancel = context.WithTimeoutCause(ctx, window, ErrTimeout)
	}
	conn, err := dial(dialCtx, network, address)
	cancel()
	if err != nil {
		return nil, err
	}
	c.tr = &transport{conn: conn, stream: stream, buf: make([]byte, maxPacket)}
	if stream {
		c.tr.r = bufio.NewReaderSize(conn, maxPacket)
	}
	if !limited {
		c.mu.Lock()
		c.window = time.AfterFunc(window, func() { c.fail(ErrTimeout) })
		c.mu.Unlock()
		defer func() {
			c.mu.Lock()
			c.window.Stop()
			c.window = nil
			c.mu.Unlock()
		}()
	}
	rand.Read(c.sid[:])
	stamp := time.Now().UnixNano()
	c.lastRx.Store(stamp)
	c.lastTx.Store(stamp)

	n := c.newNegotiation(0)
	c.negs[0], c.negotiating = n, n
	go c.readLoop()
	go c.timerLoop()
	go c.watchLoop()
	stop := context.AfterFunc(ctx, func() { c.fail(context.Cause(ctx)) })
	defer stop()

	if err := c.establish(n); err != nil {
		c.fail(err)
		return nil, c.Err()
	}
	return c, nil
}

func (c *Conn) newNegotiation(keyID byte) *negotiation {
	return &negotiation{keyID: keyID, start: time.Now(), rel: newReliable(c, keyID)}
}

func (c *Conn) establish(n *negotiation) error {
	op := byte(opHardResetClientV2)
	if c.cfg.TLSCryptV2 != nil {
		op = opHardResetClientV3
	}
	if err := c.handshake(n, op); err != nil {
		return err
	}
	c.progress(KeyExchangeComplete)
	retry := time.NewTicker(pushRetry)
	defer retry.Stop()
	finished := make(chan struct{})
	defer close(finished)
	request := []byte("PUSH_REQUEST\x00")
	if _, err := n.tls.Write(request); err != nil {
		return err
	}
	go func() {
		for {
			select {
			case <-retry.C:
				n.tls.Write(request)
			case <-finished:
				return
			case <-c.done:
				return
			}
		}
	}()
	push := pushed{peerID: -1}
	for {
		msg, err := n.readMessage()
		if err != nil {
			return err
		}
		if err := messageError(msg); err != nil {
			return err
		}
		reply, ok := strings.CutPrefix(msg, "PUSH_REPLY")
		if !ok {
			// Preserve the kind of an intervening control message, never its
			// text. Config.Info would also advertise interactive web login.
			name, detail, _ := strings.Cut(msg, ",")
			switch {
			case name == "AUTH_PENDING":
				c.progress(AuthPending)
			case name == "INFO_PRE" && strings.HasPrefix(detail, "CR_TEXT:"):
				c.progress(AuthChallenge)
			default:
				c.progress(AuthNotice)
			}
			if err := c.info(n, msg); err != nil {
				return err
			}
			continue
		}
		if !push.parse(reply) {
			break
		}
	}
	c.progress(PushReceived)
	c.mu.Lock()
	c.push = push
	c.mu.Unlock()
	name := cmp.Or(c.push.cipher, c.cfg.Cipher)
	if name == "" {
		return errors.New("ovpn: the server chose no data cipher and Config.Cipher is empty")
	}
	if !slices.ContainsFunc(c.cfg.allowedCiphers(), func(s string) bool { return strings.EqualFold(s, name) }) {
		return fmt.Errorf("ovpn: the server chose the data cipher %q, which Config does not allow", name)
	}
	var err error
	if c.spec, err = findCipher(name); err != nil {
		return err
	}
	if slices.ContainsFunc(c.push.Raw, func(s string) bool { return strings.HasPrefix(s, "comp") }) {
		c.frame = c.push.framing
	}
	if err := c.install(n); err != nil {
		return err
	}
	go c.messages(n)
	return nil
}

func (c *Conn) handshake(n *negotiation, reset byte) error {
	if _, err := n.rel.send(reset, nil); err != nil {
		return err
	}
	if err := n.rel.awaitReset(); err != nil {
		return err
	}
	if reset != opSoftReset {
		c.progress(ResetReceived)
	}
	n.tls = tls.Client(n.rel, c.tls)
	if err := n.tls.Handshake(); err != nil {
		return fmt.Errorf("ovpn: TLS handshake: %w", err)
	}
	if reset != opSoftReset {
		state := n.tls.ConnectionState()
		switch state.CipherSuite {
		case tls.TLS_RSA_WITH_AES_128_GCM_SHA256, tls.TLS_RSA_WITH_AES_128_CBC_SHA, tls.TLS_RSA_WITH_AES_256_CBC_SHA:
			c.progress(TLS12RSAConnected)
		default:
			if state.Version == tls.VersionTLS13 {
				c.progress(TLS13Connected)
				break
			}
			c.progress(TLS12Connected)
		}
	}
	c.mu.Lock()
	user, pass := c.cfg.Username, c.cfg.Password
	if c.push.token != "" {
		pass = c.push.token
		user = cmp.Or(c.push.tokenUser, user)
	}
	c.mu.Unlock()
	msg, err := c.keyExchange(&n.client, user, pass)
	if err != nil {
		return err
	}
	if _, err := n.tls.Write(msg); err != nil {
		return err
	}
	buf := make([]byte, maxMessage)
	nr, err := n.tls.Read(buf)
	if err != nil {
		return err
	}
	if nr < 4 || !bytes.Equal(buf[:4], []byte{0, 0, 0, 0}) {
		text := strings.TrimRight(string(buf[:nr]), "\x00")
		if err := messageError(text); err != nil {
			return err
		}
	}
	return parseKeyExchange(buf[:nr], &n.server)
}

// TLS record boundaries need not coincide with OpenVPN control strings.
// Keep read-ahead across PUSH and subsequent messages. Never interpret a
// partial AUTH_FAILED as a complete refusal with no reason.
func (n *negotiation) readMessage() (string, error) {
	if n.control == nil {
		n.control = bufio.NewReaderSize(n.tls, maxMessage)
	}
	msg, err := n.control.ReadSlice(0)
	if err != nil {
		return "", err
	}
	return string(msg[:len(msg)-1]), nil
}

func (c *Conn) info(n *negotiation, msg string) error {
	c.logf("control message: %s", msg)
	name, rest, _ := strings.Cut(msg, ",")
	if name != "AUTH_PENDING" && name != "INFO" && name != "INFO_PRE" {
		return nil
	}
	if name == "AUTH_PENDING" {
		for field := range strings.SplitSeq(rest, ",") {
			if value, ok := strings.CutPrefix(field, "timeout "); ok {
				c.extend(seconds(value))
			}
		}
	}
	if text, ok := strings.CutPrefix(rest, "CR_TEXT:"); ok && name == "INFO_PRE" && c.cfg.Challenge != nil {
		flags, question, _ := strings.Cut(text, ":")
		echo, _ := challengeFlags(flags)
		answer, err := c.cfg.Challenge(question, echo)
		if err != nil {
			return err
		}
		_, err = n.tls.Write([]byte("CR_RESPONSE," + base64.StdEncoding.EncodeToString([]byte(answer)) + "\x00"))
		return err
	}
	if c.cfg.Info != nil {
		c.cfg.Info(msg)
	}
	return nil
}

func (c *Conn) extend(wait time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.window != nil && wait > 0 && c.err == nil {
		c.window.Reset(min(wait, pendingLimit))
	}
}

func (c *Conn) install(n *negotiation) error {
	material := make([]byte, staticKeySize)
	if c.push.exportKeys {
		state := n.tls.ConnectionState()
		exported, err := state.ExportKeyingMaterial(exportLabel, nil, len(material))
		if err != nil {
			return fmt.Errorf("ovpn: key export: %w", err)
		}
		copy(material, exported)
	} else {
		c.wrapMu.Lock()
		peer := c.peer
		c.wrapMu.Unlock()
		master := make([]byte, 48)
		prf(master, n.client.preMaster[:], "OpenVPN master secret", n.client.random1[:], n.server.random1[:])
		prf(material, master, "OpenVPN key expansion", n.client.random2[:], n.server.random2[:], c.sid[:], peer[:])
	}
	k, err := newDataKey(n.keyID, c.push.peerID, c.spec, c.cfg.auth(), material, c.push.epoch)
	if err != nil {
		return err
	}
	if n.keyID == 0 && c.push.dynCrypt {
		state := n.tls.ConnectionState()
		key, err := state.ExportKeyingMaterial(wrapLabel, nil, staticKeySize)
		if err != nil {
			return fmt.Errorf("ovpn: key export: %w", err)
		}
		switch w := c.wrap.(type) {
		case *cryptWrap:
			subtle.XORBytes(key, key, w.key)
		case *authWrap:
			subtle.XORBytes(key, key, w.key)
		}
		later, err := newCryptWrap(key)
		if err != nil {
			return err
		}
		c.wrapMu.Lock()
		c.later = later
		c.wrapMu.Unlock()
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	keep := n.keyID
	if c.current != nil {
		keep = c.current.keyID
	}
	for i, old := range c.negs {
		if old != nil && old != n {
			old.rel.close(net.ErrClosed)
			c.negs[i] = nil
		}
		if byte(i) != n.keyID && byte(i) != keep {
			c.keys[i].Store(nil)
		}
	}
	c.keys[n.keyID].Store(k)
	if c.pending != nil {
		c.active.Store(c.pending)
		c.pending = nil
	}
	if c.current == nil {
		c.active.Store(k)
	} else {
		window := handshakeWindow
		if reneg := c.renegotiateAfter(); reneg > 0 {
			window = min(window, reneg/2)
		}
		c.pending, c.promote = k, n.start.Add(window)
	}
	c.current, c.negotiating = n, nil
	c.logf("data key %d installed, cipher %s", n.keyID, c.spec.name)
	return nil
}

func nextKeyID(id byte) byte {
	if id >= 7 {
		return 1
	}
	return id + 1
}

func (c *Conn) renegotiate(n *negotiation) {
	timer := time.AfterFunc(handshakeWindow, func() { n.rel.close(ErrTimeout) })
	defer timer.Stop()
	err := c.handshake(n, opSoftReset)
	if err == nil {
		err = c.install(n)
	}
	if err == nil {
		go c.messages(n)
		return
	}
	c.logf("renegotiation of key %d failed: %v", n.keyID, err)
	c.fail(fmt.Errorf("ovpn: renegotiation: %w", err))
}

func (c *Conn) renegotiateAfter() time.Duration {
	reneg := c.cfg.Renegotiate
	if c.push.hasReneg {
		reneg = c.push.renegotiate
		if reneg == 0 {
			reneg = -1
		}
	}
	if reneg == 0 {
		reneg = defaultRenegotiate
	}
	return reneg
}

func (c *Conn) watchLoop() {
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		select {
		case <-c.done:
			return
		case now := <-tick.C:
			c.mu.Lock()
			restart := c.cfg.PingRestart
			if c.push.pingRestart > 0 || c.push.pingExit > 0 {
				restart = max(c.push.pingRestart, c.push.pingExit)
			}
			c.mu.Unlock()
			if c.active.Load() != nil && restart > 0 && now.Sub(time.Unix(0, c.lastRx.Load())) >= restart {
				c.fail(ErrTimeout)
				return
			}
		}
	}
}

func (c *Conn) messages(n *negotiation) {
	seen := map[string]bool{}
	for {
		msg, err := n.readMessage()
		c.mu.Lock()
		stale := c.current != n
		c.mu.Unlock()
		if stale {
			return
		}
		if err == nil {
			err = messageError(msg)
		}
		if err == nil && msg == "EXIT" {
			err = &ServerError{Restart: true, Message: "the server left"}
		}
		if err != nil {
			c.fail(err)
			return
		}
		if reply, ok := strings.CutPrefix(msg, "PUSH_REPLY"); ok {
			update := pushed{}
			update.parse(reply)
			if update.token != "" {
				c.mu.Lock()
				c.push.token = update.token
				c.push.tokenUser = cmp.Or(update.tokenUser, c.push.tokenUser)
				c.mu.Unlock()
			}
			continue
		}
		if update, ok := strings.CutPrefix(msg, "PUSH_UPDATE,"); ok {
			c.mu.Lock()
			more, err := c.push.update(update, seen)
			c.mu.Unlock()
			if err != nil {
				c.fail(err)
				return
			}
			if !more {
				clear(seen)
				if c.cfg.Update != nil {
					c.cfg.Update(c.Options())
				}
			}
			continue
		}
		if err := c.info(n, msg); err != nil {
			c.fail(err)
			return
		}
	}
}

func (c *Conn) sendControl(p *control) error {
	c.wrapMu.Lock()
	defer c.wrapMu.Unlock()
	p.sid = c.sid
	if len(p.acks) > 0 {
		p.remote = c.peer
	}
	if p.keyID > 0 && c.later != nil {
		return c.tr.write(c.later.seal(p))
	}
	return c.tr.write(c.wrap.seal(p))
}

func (c *Conn) readLoop() {
	for {
		b, err := c.tr.read()
		if err != nil {
			c.fail(err)
			return
		}
		if len(b) == 0 {
			select {
			case <-c.done:
				return
			default:
				continue
			}
		}
		switch b[0] >> 3 {
		case opDataV1, opDataV2:
			c.data(b)
		case opSoftReset, opControl, opAck, opHardResetClientV2, opHardResetServerV2, opHardResetClientV3, opControlWKC:
			c.control(b)
		}
	}
}

func (c *Conn) data(b []byte) {
	k := c.keys[b[0]&7].Load()
	if k == nil {
		return
	}
	plain, err := k.open(b)
	if err != nil {
		c.logf("data packet dropped: %v", err)
		return
	}
	c.lastRx.Store(time.Now().UnixNano())
	if plain, err = c.frame.unwrap(plain); err != nil {
		c.logf("data packet dropped: %v", err)
		return
	}
	if len(plain) == 0 || bytes.Equal(plain, pingMagic) || bytes.HasPrefix(plain, occMagic) {
		return
	}
	select {
	case c.rx <- plain:
	default:
	}
}

func (c *Conn) control(b []byte) {
	wrap := c.wrap
	if b[0]&7 > 0 {
		c.wrapMu.Lock()
		if c.later != nil {
			wrap = c.later
		}
		c.wrapMu.Unlock()
	}
	p, err := wrap.open(b)
	if err != nil {
		c.logf("control packet dropped: %v", err)
		return
	}
	c.wrapMu.Lock()
	if !c.hasPeer {
		if p.op != opHardResetServerV2 || p.remote != c.sid || !slices.Contains(p.acks, 0) {
			c.wrapMu.Unlock()
			return
		}
		c.peer, c.hasPeer = p.sid, true
	}
	known := p.sid == c.peer
	c.wrapMu.Unlock()
	if !known || len(p.acks) > 0 && p.remote != c.sid {
		return
	}
	c.lastRx.Store(time.Now().UnixNano())

	c.mu.Lock()
	n := c.negs[p.keyID]
	if n == nil && p.op == opSoftReset && c.current != nil && c.negotiating == nil && p.keyID == nextKeyID(c.current.keyID) {
		n = c.newNegotiation(p.keyID)
		c.negs[p.keyID], c.negotiating = n, n
		go c.renegotiate(n)
	}
	c.mu.Unlock()
	if n != nil {
		n.rel.receive(p)
	}
}

func (c *Conn) timerLoop() {
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		var now time.Time
		select {
		case <-c.done:
			return
		case now = <-tick.C:
		}
		c.mu.Lock()
		negs := c.negs
		ping := c.cfg.Ping
		if c.push.ping > 0 {
			ping = c.push.ping
		}
		reneg := c.renegotiateAfter()
		if c.pending != nil && !now.Before(c.promote) {
			c.active.Store(c.pending)
			c.pending = nil
		}
		k := c.active.Load()
		if c.current != nil {
			k = c.keys[c.current.keyID].Load()
		}
		if k != nil && c.negotiating == nil &&
			(reneg > 0 && now.Sub(k.created) >= reneg || k.worn() || c.active.Load().worn()) {
			n := c.newNegotiation(nextKeyID(k.id))
			c.negs[n.keyID], c.negotiating = n, n
			go c.renegotiate(n)
		}
		c.mu.Unlock()

		for _, n := range negs {
			if n != nil {
				n.rel.retransmit(now)
			}
		}
		if k == nil {
			continue
		}
		if ping > 0 && now.Sub(time.Unix(0, c.lastTx.Load())) >= ping {
			c.send(pingMagic)
		}
	}
}

func (c *Conn) send(b []byte) error {
	packet, err := c.active.Load().seal(c.frame.wrap(b))
	if err != nil {
		return err
	}
	c.lastTx.Store(time.Now().UnixNano())
	return c.tr.write(packet)
}

func (c *Conn) fail(err error) {
	c.mu.Lock()
	if c.err != nil {
		c.mu.Unlock()
		return
	}
	c.err = err
	negs := c.negs
	close(c.done)
	c.mu.Unlock()
	c.tr.conn.Close()
	for _, n := range negs {
		if n != nil {
			n.rel.close(err)
		}
	}
}

// Done is closed when the tunnel has ended.
func (c *Conn) Done() <-chan struct{} {
	return c.done
}

// Err returns the error that ended the tunnel, net.ErrClosed after Close, or nil while it is up.
func (c *Conn) Err() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.err
}

// Read copies the next IP packet from the tunnel into b.
func (c *Conn) Read(b []byte) (int, error) {
	select {
	case p := <-c.rx:
		if len(p) > len(b) {
			return 0, io.ErrShortBuffer
		}
		return copy(b, p), nil
	case <-c.done:
		return 0, c.Err()
	}
}

// Write sends b, one IP packet, through the tunnel.
func (c *Conn) Write(b []byte) (int, error) {
	select {
	case <-c.done:
		return 0, c.Err()
	default:
	}
	if err := c.send(b); err != nil {
		return 0, err
	}
	return len(b), nil
}

// Options returns the options pushed by the server.
func (c *Conn) Options() Options {
	c.mu.Lock()
	defer c.mu.Unlock()
	o := c.push.Options
	o.Routes, o.DNS, o.Domains = slices.Clone(o.Routes), slices.Clone(o.DNS), slices.Clone(o.Domains)
	o.RedirectFlags, o.Raw = slices.Clone(o.RedirectFlags), slices.Clone(o.Raw)
	return o
}

// Cipher returns the name of the data channel cipher.
func (c *Conn) Cipher() string {
	return c.spec.name
}

// MTU returns the largest packet whose encrypted form fits a path to the server with the given MTU.
func (c *Conn) MTU(link int) int {
	c.mu.Lock()
	limit, peerID, epoch := c.push.MTU, c.push.peerID, c.push.epoch
	c.mu.Unlock()
	room := link - 20 - 8
	if c.tr.stream {
		room = link - 20 - 20 - 2
	}
	if addr := c.tr.conn.RemoteAddr(); addr != nil {
		if ap, err := netip.ParseAddrPort(addr.String()); err == nil && !ap.Addr().Unmap().Is4() {
			room -= 20
		}
	}
	room -= 1
	if peerID >= 0 {
		room -= 3
	}
	frame := 0
	if c.frame == FramingLZO || c.frame == FramingStub {
		frame = 1
	}
	var size int
	switch {
	case epoch:
		size = room - 8 - tagSize - frame
	case c.spec.aead != nil:
		size = room - 4 - tagSize - frame
	default:
		size = (room-c.active.Load().macSize-aes.BlockSize)/aes.BlockSize*aes.BlockSize - 1 - 4 - frame
	}
	return max(min(size, limit), 0)
}

// Close tells the server the client leaves and closes the connection.
func (c *Conn) Close() error {
	c.mu.Lock()
	n, exit, open := c.current, c.push.exitNotify, c.err == nil
	c.mu.Unlock()
	if open && n != nil && !c.tr.stream {
		if exit {
			n.tls.Write([]byte("EXIT\x00"))
			for end := time.Now().Add(exitWait); !n.rel.idle() && time.Now().Before(end); {
				time.Sleep(10 * time.Millisecond)
			}
		} else {
			c.send(append(slices.Clone(occMagic), occExit))
		}
	}
	c.fail(net.ErrClosed)
	return nil
}

func tlsConfig(cfg *Config) (*tls.Config, error) {
	var roots *x509.CertPool
	if len(cfg.CA) > 0 {
		roots = x509.NewCertPool()
		if !roots.AppendCertsFromPEM(cfg.CA) {
			return nil, errors.New("ovpn: Config.CA holds no certificate")
		}
	} else if len(cfg.Fingerprints) == 0 {
		return nil, errors.New("ovpn: Config.CA or Config.Fingerprints is needed to know the server")
	}
	t := &tls.Config{
		MinVersion:             cfg.MinTLS,
		CipherSuites:           slices.Clone(cfg.CipherSuites),
		InsecureSkipVerify:     true,
		SessionTicketsDisabled: true,
	}
	if len(cfg.Cert) > 0 || len(cfg.Key) > 0 {
		key, err := decryptKey(cfg.Key, cfg.KeyPassword)
		if err != nil {
			return nil, err
		}
		pair, err := tls.X509KeyPair(cfg.Cert, key)
		if err != nil {
			return nil, fmt.Errorf("ovpn: client certificate: %w", err)
		}
		t.Certificates = []tls.Certificate{pair}
	}
	t.VerifyConnection = func(state tls.ConnectionState) error {
		if len(state.PeerCertificates) == 0 {
			return errors.New("ovpn: the server sent no certificate")
		}
		leaf := state.PeerCertificates[0]
		if len(cfg.Fingerprints) > 0 && !slices.Contains(cfg.Fingerprints, sha256.Sum256(leaf.Raw)) {
			return errors.New("ovpn: the server certificate has an unknown fingerprint")
		}
		if roots != nil {
			opts := x509.VerifyOptions{Roots: roots, Intermediates: x509.NewCertPool(), KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}}
			for _, cert := range state.PeerCertificates[1:] {
				opts.Intermediates.AddCert(cert)
			}
			if _, err := leaf.Verify(opts); err != nil {
				return err
			}
		}
		if cfg.ServerCert && !slices.Contains(leaf.ExtKeyUsage, x509.ExtKeyUsageServerAuth) {
			return errors.New("ovpn: the server certificate is not issued for a server")
		}
		return verifyName(cfg, leaf)
	}
	return t, nil
}

func verifyName(cfg *Config, leaf *x509.Certificate) error {
	if cfg.VerifyName == "" {
		return nil
	}
	ok := false
	switch cfg.VerifyNameKind {
	case NameExact:
		ok = leaf.Subject.CommonName == cfg.VerifyName
	case NamePrefix:
		ok = strings.HasPrefix(leaf.Subject.CommonName, cfg.VerifyName)
	case NameSubject:
		ok = subjectString(leaf) == cfg.VerifyName
	}
	if !ok {
		return fmt.Errorf("ovpn: the server certificate is issued to %q, not to %q", subjectString(leaf), cfg.VerifyName)
	}
	return nil
}

var attributeNames = map[string]string{
	"2.5.4.3": "CN", "2.5.4.6": "C", "2.5.4.7": "L", "2.5.4.8": "ST", "2.5.4.10": "O", "2.5.4.11": "OU",
	"2.5.4.5": "serialNumber", "1.2.840.113549.1.9.1": "emailAddress",
}

func subjectString(leaf *x509.Certificate) string {
	var parts []string
	for _, attr := range leaf.Subject.Names {
		name, ok := attributeNames[attr.Type.String()]
		if !ok {
			name = attr.Type.String()
		}
		parts = append(parts, fmt.Sprintf("%s=%v", name, attr.Value))
	}
	return strings.Join(parts, ", ")
}
