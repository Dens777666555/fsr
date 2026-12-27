package ovpn

import (
	"errors"
	"net"
	"slices"
	"sync"
	"time"
)

const (
	sendWindow     = 4
	receiveWindow  = 12
	firstRetry     = 2 * time.Second
	longestRetry   = 60 * time.Second
	streamCapacity = 1 << 20
)

var errControlFlood = errors.New("ovpn: the server sent more control data than was read")

type sent struct {
	c     control
	next  time.Time
	delay time.Duration
}

type reliable struct {
	c     *Conn
	keyID byte

	mu      sync.Mutex
	cond    *sync.Cond
	sendID  uint32
	out     []*sent
	recvID  uint32
	pending map[uint32]*control
	recent  []uint32
	stream  []byte
	reset   bool
	wkc     bool
	err     error
}

func newReliable(c *Conn, keyID byte) *reliable {
	r := &reliable{c: c, keyID: keyID, pending: map[uint32]*control{}}
	r.cond = sync.NewCond(&r.mu)
	return r
}

func (r *reliable) close(err error) {
	r.mu.Lock()
	if r.err == nil {
		r.err = err
	}
	r.mu.Unlock()
	r.cond.Broadcast()
}

func (r *reliable) send(op byte, data []byte) (int, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for len(r.out) >= sendWindow && r.err == nil {
		r.cond.Wait()
	}
	if r.err != nil {
		return 0, r.err
	}
	size := maxControlSize - maxWrapOverhead
	if op == opControl && r.wkc {
		op, r.wkc = opControlWKC, false
		size -= maxWrappedKey
	}
	payload := slices.Clone(data[:min(len(data), size)])
	p := &sent{c: control{op: op, keyID: r.keyID, id: r.sendID, payload: payload}, delay: firstRetry}
	r.sendID++
	r.out = append(r.out, p)
	return len(payload), r.transmit(p)
}

func (r *reliable) transmit(p *sent) error {
	p.next = time.Now().Add(p.delay)
	p.c.acks = r.recent[:min(len(r.recent), controlAckLimit)]
	return r.c.sendControl(&p.c)
}

func (r *reliable) retransmit(now time.Time) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.err != nil {
		return
	}
	for _, p := range r.out {
		if now.Before(p.next) {
			continue
		}
		p.delay = min(p.delay*2, longestRetry)
		r.transmit(p)
	}
}

func (r *reliable) idle() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.out) == 0
}

func (r *reliable) receive(c *control) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.err != nil {
		return
	}
	if len(c.acks) > 0 {
		r.out = slices.DeleteFunc(r.out, func(p *sent) bool { return slices.Contains(c.acks, p.c.id) })
		r.cond.Broadcast()
	}
	if c.op == opAck {
		return
	}
	if c.id >= r.recvID+receiveWindow {
		return
	}
	quiet := false
	if c.id >= r.recvID && r.pending[c.id] == nil {
		c.payload = slices.Clone(c.payload)
		r.pending[c.id] = c
		for {
			p := r.pending[r.recvID]
			if p == nil {
				break
			}
			delete(r.pending, r.recvID)
			r.recvID++
			quiet = r.deliver(p) || quiet
		}
		r.cond.Broadcast()
	}
	if i := slices.Index(r.recent, c.id); i >= 0 {
		r.recent = slices.Delete(r.recent, i, i+1)
	}
	r.recent = slices.Insert(r.recent, 0, c.id)
	if len(r.recent) > ackLimit {
		r.recent = r.recent[:ackLimit]
	}
	if !quiet {
		r.c.sendControl(&control{op: opAck, keyID: r.keyID, acks: r.recent})
	}
}

func (r *reliable) deliver(p *control) (quiet bool) {
	switch p.op {
	case opHardResetServerV2:
		r.reset = true
		if resendWrappedKey(p.payload) {
			r.wkc = true
			return true
		}
	case opSoftReset:
		r.reset = true
	case opControl:
		if len(r.stream)+len(p.payload) > streamCapacity {
			r.err = errControlFlood
			return true
		}
		r.stream = append(r.stream, p.payload...)
	}
	return false
}

func (r *reliable) awaitReset() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	for !r.reset && r.err == nil {
		r.cond.Wait()
	}
	return r.err
}

func (r *reliable) Read(b []byte) (int, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for len(r.stream) == 0 && r.err == nil {
		r.cond.Wait()
	}
	if len(r.stream) == 0 {
		return 0, r.err
	}
	n := copy(b, r.stream)
	r.stream = r.stream[n:]
	return n, nil
}

func (r *reliable) Write(b []byte) (int, error) {
	n := 0
	for n < len(b) {
		size, err := r.send(opControl, b[n:])
		if err != nil {
			return n, err
		}
		n += size
	}
	return n, nil
}

func (r *reliable) Close() error {
	r.close(net.ErrClosed)
	return nil
}

func (r *reliable) LocalAddr() net.Addr                { return r.c.tr.conn.LocalAddr() }
func (r *reliable) RemoteAddr() net.Addr               { return r.c.tr.conn.RemoteAddr() }
func (r *reliable) SetDeadline(t time.Time) error      { return nil }
func (r *reliable) SetReadDeadline(t time.Time) error  { return nil }
func (r *reliable) SetWriteDeadline(t time.Time) error { return nil }
