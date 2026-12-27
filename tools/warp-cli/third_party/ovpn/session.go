package ovpn

import (
	"cmp"
	"context"
	"errors"
	"math/rand/v2"
	"slices"
	"strings"
	"time"
)

const (
	retryWait    = time.Second
	retryWaitMax = time.Minute
)

// Session keeps a tunnel up: it dials the remotes in turn and dials again when a tunnel ends.
type Session struct {
	Config  *Config
	Remotes []Remote
	// Random shuffles the remotes before the first dial.
	Random bool
	// Timeout bounds one dial unless ctx has a deadline; zero is a minute, and a pending login extends it.
	Timeout time.Duration
	// Retry is the wait before the next dial; zero is a second. It doubles up to a minute while dials fail.
	Retry time.Duration
	// Up receives every new tunnel.
	Up func(c *Conn)
	// Down receives the error that ended a tunnel or a dial, before the next dial.
	Down func(err error)
}

// Session returns a Session for the remotes of the profile.
func (p *Profile) Session() *Session {
	return &Session{Config: &p.Config, Remotes: p.Remotes, Random: p.RemoteRandom, Timeout: p.Timeout}
}

func (s *Session) final(err error) bool {
	if auth, ok := errors.AsType[*AuthError](err); ok {
		return !auth.Temporary && !strings.HasPrefix(auth.Reason, "SESSION:")
	}
	if server, ok := errors.AsType[*ServerError](err); ok {
		return !server.Restart || strings.Contains(server.Flags, "P") && s.Config.Username != ""
	}
	return errors.Is(err, ErrPassword)
}

// Run keeps the tunnel up until ctx is done, the server refuses the login or halts the session, or the Config cannot be used.
func (s *Session) Run(ctx context.Context) error {
	if len(s.Remotes) == 0 {
		return errors.New("ovpn: the session has no remote")
	}
	if _, err := newConn(s.Config); err != nil {
		return err
	}
	remotes := slices.Clone(s.Remotes)
	if s.Random {
		rand.Shuffle(len(remotes), func(i, j int) { remotes[i], remotes[j] = remotes[j], remotes[i] })
	}
	first := cmp.Or(s.Retry, retryWait)
	wait := first
	for i := 0; ; {
		remote := remotes[i%len(remotes)]
		c, err := dial(ctx, remote.Network, remote.Address, s.Config, cmp.Or(s.Timeout, handshakeWindow))
		if err == nil {
			wait = first
			if s.Up != nil {
				s.Up(c)
			}
			select {
			case <-c.Done():
				err = c.Err()
			case <-ctx.Done():
				c.Close()
				return context.Cause(ctx)
			}
		}
		if ctx.Err() != nil {
			return context.Cause(ctx)
		}
		if s.Down != nil {
			s.Down(err)
		}
		if s.final(err) {
			return err
		}
		if server, ok := errors.AsType[*ServerError](err); !ok || !strings.Contains(server.Flags, "N") {
			i++
		}
		select {
		case <-time.After(wait):
		case <-ctx.Done():
			return context.Cause(ctx)
		}
		wait = min(wait*2, max(first, retryWaitMax))
	}
}
