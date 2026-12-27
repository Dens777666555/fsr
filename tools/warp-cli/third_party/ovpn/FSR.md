# OpenVPN client used by warp-cli

The source is [github.com/gen2brain/ovpn v0.1.1](https://github.com/gen2brain/ovpn/tree/v0.1.1), distributed under the [MIT license](LICENSE). This directory contains the upstream package's production Go files, module definition and license. The parent module uses a version-specific local `replace`. Upstream v0.1.1 exposes neither a TLS cipher-suite setting nor typed progress events inside `Dial`. The CLI needs both without logging raw protocol messages.

Only `ovpn.go` differs from the corresponding upstream file.

- `Config.CipherSuites` is cloned into the control channel's `tls.Config`. A nil list uses Go defaults. The CLI owns the opt-in policy.
- `Config.Progress` reports fixed initial handshake events after the reset reply, TLS handshake, OpenVPN key exchange and complete push. It never receives credentials, negotiated addresses or server messages. It is not called during renegotiation.

The certificate verifier, data-channel cryptography, framing and option parsing are unchanged. The parent module tests the modified package against OpenVPN and SoftEther in isolated Linux namespaces.

## Checking the source

Run `go mod download -json github.com/gen2brain/ovpn@v0.1.1` outside this module. Check the following values and compare the files here against the reported `Dir`. On upgrade, review whether the upstream API can replace this patch.

```text
Sum      h1:Yb0ncLW5Y+AQDoj76cGyLpaiWWYBUueiO6HrFhNNHxI=
GoModSum h1:DtEPHVhrfS3Hte8qWO0hgdAO3uN5NXR36PYIS4p1U5A=
```
