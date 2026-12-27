package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"strings"
	"syscall"
	"time"

	"github.com/gen2brain/ovpn"
)

// All events are synchronous startup callbacks. Only fixed codes and two
// counters reach stderr. Never use network/library text as a format argument.
type diagnostics struct {
	out     io.Writer
	start   time.Time
	attempt int
}

type stage string

const (
	ovpnParse   stage = "ovpn_parse"
	ovpnDial    stage = "ovpn_dial"
	ovpnTLS     stage = "ovpn_tls"
	ovpnPush    stage = "ovpn_push"
	ovpnFlow    stage = "ovpn_flow"
	quicDial    stage = "quic_dial"
	quicMigrate stage = "quic_migrate"
	traceExit   stage = "trace"
)

type resultCode string

func (d *diagnostics) event(s stage, code resultCode) {
	if d != nil {
		fmt.Fprintf(d.out, "stage=%s type=%s attempt=%d elapsed_ms=%d\n", s, code, d.attempt, time.Since(d.start).Milliseconds())
	}
}

func (d *diagnostics) failed(ctx context.Context, s stage, err error, fallback resultCode) {
	if d != nil {
		d.event(s, failureCode(ctx, err, fallback))
	}
}

func failureCode(ctx context.Context, err error, fallback resultCode) resultCode {
	switch {
	case errors.Is(err, errPeer):
		return "peer_mismatch"
	case errors.Is(err, errMismatch):
		return "country_mismatch"
	case errors.Is(err, errFlowIP):
		return "invalid_ip"
	case errors.Is(err, errFlowMTU):
		return "invalid_mtu"
	case errors.Is(err, context.DeadlineExceeded) || errors.Is(context.Cause(ctx), context.DeadlineExceeded) || errors.Is(err, ovpn.ErrTimeout):
		return "timeout"
	case errors.Is(err, context.Canceled) || ctx.Err() == context.Canceled:
		return "cancelled"
	case errors.Is(err, syscall.ECONNREFUSED):
		return "refused"
	case errors.Is(err, syscall.ECONNRESET):
		return "reset"
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF), errors.Is(err, net.ErrClosed):
		return "closed"
	}
	if auth, ok := errors.AsType[*ovpn.AuthError](err); ok {
		return authFailureCode(auth)
	}
	if _, ok := errors.AsType[x509.UnknownAuthorityError](err); ok {
		return "unknown_ca"
	}
	if cert, ok := errors.AsType[x509.CertificateInvalidError](err); ok {
		if cert.Reason == x509.Expired {
			return "certificate_time"
		}
		return "invalid_certificate"
	}
	if _, ok := errors.AsType[*tls.CertificateVerificationError](err); ok {
		return "invalid_certificate"
	}
	if _, ok := errors.AsType[x509.InsecureAlgorithmError](err); ok {
		return "certificate_algorithm"
	}
	if e, ok := errors.AsType[net.Error](err); ok && e.Timeout() {
		return "timeout"
	}
	// crypto/tls wraps peer alerts in net.OpError. Its internal alert type
	// is private. Match only known constants and never print e.Err.
	if e, ok := errors.AsType[*net.OpError](err); ok && e.Op == "remote error" && e.Err != nil {
		switch e.Err.Error() {
		case tls.AlertError(40).Error():
			return "handshake_failure"
		case tls.AlertError(70).Error():
			return "protocol_version"
		case tls.AlertError(42).Error(), tls.AlertError(48).Error(), tls.AlertError(116).Error():
			return "client_certificate"
		default:
			return "tls_alert"
		}
	}
	return fallback
}

// Never decode or log a challenge, username, cookie or server message.
// SoftEther can return a bare failure for both login and DHCP failure.
func authFailureCode(e *ovpn.AuthError) resultCode {
	switch {
	case e.Temporary:
		return "auth_failed_temp"
	case e.Reason == "":
		return "auth_failed_no_reason"
	case strings.HasPrefix(e.Reason, "CRV1:"):
		return "auth_failed_crv1"
	case strings.HasPrefix(e.Reason, "Data channel cipher negotiation failed"):
		return "auth_failed_cipher"
	default:
		return "auth_failed_message"
	}
}

// Advance only on completed OpenVPN protocol events. A timeout or EOF
// then names the phase that was still waiting, even inside ovpn.Dial.
type ovpnProgress struct {
	diag          *diagnostics
	waiting       stage
	fallback      resultCode
	publicLogin   bool
	awaitingReply bool
}

func (p *ovpnProgress) advance(e ovpn.HandshakeEvent) {
	switch e {
	case ovpn.ResetReceived:
		p.diag.event(ovpnDial, "reset_ok")
		p.waiting, p.fallback = ovpnTLS, "tls_failed"
	case ovpn.TLS12Connected, ovpn.TLS12RSAConnected, ovpn.TLS13Connected:
		switch e {
		case ovpn.TLS13Connected:
			p.diag.event(ovpnTLS, "tls13_ok")
		case ovpn.TLS12RSAConnected:
			p.diag.event(ovpnTLS, "tls12_rsa_ok")
		default:
			p.diag.event(ovpnTLS, "tls12_ok")
		}
		if p.publicLogin {
			p.diag.event(ovpnPush, "public_auth")
		} else {
			p.diag.event(ovpnPush, "cert_auth")
		}
		p.waiting, p.fallback = ovpnPush, "key_exchange_failed"
	case ovpn.KeyExchangeComplete:
		p.diag.event(ovpnPush, "key_exchange_ok")
		p.waiting, p.fallback = ovpnPush, "push_failed"
		p.awaitingReply = true
	case ovpn.AuthPending, ovpn.AuthChallenge, ovpn.AuthNotice:
		p.awaitingReply = false
		switch e {
		case ovpn.AuthPending:
			p.diag.event(ovpnPush, "auth_pending")
		case ovpn.AuthChallenge:
			p.diag.event(ovpnPush, "auth_challenge")
		default:
			p.diag.event(ovpnPush, "control_notice")
		}
	case ovpn.PushReceived:
		p.awaitingReply = false
		p.diag.event(ovpnPush, "reply_received")
		p.waiting, p.fallback = ovpnPush, "data_cipher_failed"
	}
}
