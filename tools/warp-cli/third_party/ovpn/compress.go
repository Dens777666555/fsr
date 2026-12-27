package ovpn

import (
	"encoding/binary"
	"errors"
)

const maxInflated = 0x10000

var errInflate = errors.New("ovpn: damaged compressed packet")

func copyBack(out []byte, distance, length int) ([]byte, error) {
	if distance <= 0 || distance > len(out) || len(out)+length > maxInflated {
		return nil, errInflate
	}
	for i := len(out) - distance; length > 0; length-- {
		out = append(out, out[i])
		i++
	}
	return out, nil
}

func runLength(in []byte, pos, base int) (int, int, error) {
	n := 0
	for {
		if pos >= len(in) || n > maxInflated {
			return 0, 0, errInflate
		}
		b := in[pos]
		pos++
		if b != 0 {
			return base + n + int(b), pos, nil
		}
		n += 255
	}
}

func inflateLZO(in []byte) ([]byte, error) {
	out := make([]byte, 0, 2048)
	pos, state := 0, 0
	literals := func(n int) error {
		if n < 0 || pos+n > len(in) || len(out)+n > maxInflated {
			return errInflate
		}
		out = append(out, in[pos:pos+n]...)
		pos += n
		return nil
	}
	if len(in) > 0 && in[0] > 17 {
		n := int(in[0]) - 17
		pos = 1
		if err := literals(n); err != nil {
			return nil, err
		}
		state = min(n, 4)
	}
	for {
		if pos >= len(in) {
			return nil, errInflate
		}
		t := int(in[pos])
		pos++
		var length, distance, trail int
		var err error
		switch {
		case t < 16 && state == 0:
			length = t + 3
			if t == 0 {
				if length, pos, err = runLength(in, pos, 18); err != nil {
					return nil, err
				}
			}
			if err := literals(length); err != nil {
				return nil, err
			}
			state = 4
			continue
		case t < 16:
			if pos >= len(in) {
				return nil, errInflate
			}
			distance = int(in[pos])<<2 + t>>2 + 1
			length = 2
			if state == 4 {
				distance += 2048
				length = 3
			}
			pos++
			trail = t & 3
		case t >= 64:
			if pos >= len(in) {
				return nil, errInflate
			}
			length = t>>5 + 1
			distance = int(in[pos])<<3 + (t>>2)&7 + 1
			pos++
			trail = t & 3
		default:
			mask := 31
			if t < 32 {
				mask = 7
			}
			length = t&mask + 2
			if t&mask == 0 {
				if length, pos, err = runLength(in, pos, mask+2); err != nil {
					return nil, err
				}
			}
			if pos+2 > len(in) {
				return nil, errInflate
			}
			v := int(binary.LittleEndian.Uint16(in[pos:]))
			pos += 2
			distance = v>>2 + 1
			if t < 32 {
				distance = 16384 + (t&8)<<11 + v>>2
				if distance == 16384 {
					if pos != len(in) {
						return nil, errInflate
					}
					return out, nil
				}
			}
			trail = v & 3
		}
		if out, err = copyBack(out, distance, length); err != nil {
			return nil, err
		}
		if err := literals(trail); err != nil {
			return nil, err
		}
		state = trail
	}
}

func inflateLZ4(in []byte) ([]byte, error) {
	out := make([]byte, 0, 2048)
	pos := 0
	extend := func(n int) (int, error) {
		if n != 15 {
			return n, nil
		}
		for {
			if pos >= len(in) || n > maxInflated {
				return 0, errInflate
			}
			b := int(in[pos])
			pos++
			n += b
			if b != 255 {
				return n, nil
			}
		}
	}
	for {
		if pos >= len(in) {
			return nil, errInflate
		}
		token := int(in[pos])
		pos++
		n, err := extend(token >> 4)
		if err != nil {
			return nil, err
		}
		if pos+n > len(in) || len(out)+n > maxInflated {
			return nil, errInflate
		}
		out = append(out, in[pos:pos+n]...)
		pos += n
		if pos == len(in) {
			return out, nil
		}
		if pos+2 > len(in) {
			return nil, errInflate
		}
		distance := int(binary.LittleEndian.Uint16(in[pos:]))
		pos += 2
		if n, err = extend(token & 15); err != nil {
			return nil, err
		}
		if out, err = copyBack(out, distance, n+4); err != nil {
			return nil, err
		}
	}
}
