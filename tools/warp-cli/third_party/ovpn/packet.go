package ovpn

import (
	"encoding/binary"
	"errors"
)

const (
	opSoftReset         = 3
	opControl           = 4
	opAck               = 5
	opDataV1            = 6
	opHardResetClientV2 = 7
	opHardResetServerV2 = 8
	opDataV2            = 9
	opHardResetClientV3 = 10
	opControlWKC        = 11
)

const (
	ackLimit        = 8
	controlAckLimit = 4
	maxControlSize  = 1250
	maxWrapOverhead = 110
)

var errShort = errors.New("ovpn: short packet")

type sessionID [8]byte

type control struct {
	op      byte
	keyID   byte
	sid     sessionID
	acks    []uint32
	remote  sessionID
	id      uint32
	payload []byte
}

func parseControl(head, body []byte) (*control, error) {
	c := &control{op: head[0] >> 3, keyID: head[0] & 7}
	copy(c.sid[:], head[1:9])
	return c, c.parseBody(body)
}

func (c *control) appendHead(b []byte) []byte {
	b = append(b, c.op<<3|c.keyID)
	return append(b, c.sid[:]...)
}

func (c *control) appendBody(b []byte) []byte {
	b = append(b, byte(len(c.acks)))
	for _, id := range c.acks {
		b = binary.BigEndian.AppendUint32(b, id)
	}
	if len(c.acks) > 0 {
		b = append(b, c.remote[:]...)
	}
	if c.op != opAck {
		b = binary.BigEndian.AppendUint32(b, c.id)
	}
	return append(b, c.payload...)
}

func (c *control) parseBody(b []byte) error {
	if len(b) < 1 {
		return errShort
	}
	n := int(b[0])
	b = b[1:]
	if n > ackLimit {
		return errors.New("ovpn: too many acknowledgements in a packet")
	}
	if n > 0 {
		if len(b) < n*4+8 {
			return errShort
		}
		c.acks = make([]uint32, n)
		for i := range c.acks {
			c.acks[i] = binary.BigEndian.Uint32(b[i*4:])
		}
		copy(c.remote[:], b[n*4:])
		b = b[n*4+8:]
	}
	if c.op == opAck {
		return nil
	}
	if len(b) < 4 {
		return errShort
	}
	c.id = binary.BigEndian.Uint32(b)
	c.payload = b[4:]
	return nil
}

type replay struct {
	top  uint64
	mask uint64
	any  bool
}

func (r *replay) ok(id uint64) bool {
	if !r.any || id > r.top {
		return true
	}
	d := r.top - id
	return d < 64 && r.mask&(1<<d) == 0
}

func (r *replay) accept(id uint64) bool {
	if !r.ok(id) {
		return false
	}
	r.mark(id)
	return true
}

func (r *replay) mark(id uint64) {
	if !r.any {
		r.any, r.top, r.mask = true, id, 1
		return
	}
	if id > r.top {
		d := id - r.top
		if d >= 64 {
			r.mask = 0
		} else {
			r.mask <<= d
		}
		r.mask |= 1
		r.top = id
		return
	}
	if d := r.top - id; d < 64 {
		r.mask |= 1 << d
	}
}
