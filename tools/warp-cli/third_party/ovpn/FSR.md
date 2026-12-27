# OpenVPN client used by warp-cli

The source is [github.com/gen2brain/ovpn v0.1.1](https://github.com/gen2brain/ovpn/tree/v0.1.1), distributed under the [MIT license](LICENSE). This directory contains the upstream package's production Go files, module definition and license. The parent module uses a version-specific local `replace`. Upstream v0.1.1 exposes neither a TLS cipher-suite setting nor typed progress events inside `Dial`. The CLI needs both without logging raw protocol messages.

Two upstream files carry the FSR changes.

- `ovpn.go` clones `Config.CipherSuites` into the control channel's `tls.Config`. A nil list uses Go defaults. `Config.Progress` reports fixed initial handshake events, including pending authentication and control notices. It never receives credentials, negotiated addresses or server text. A bounded reader separates NUL-terminated control messages across TLS reads, preserving an `AUTH_FAILED` suffix and any preceding notice.
- `control.go` includes the configured cipher's key size and initial data-v1 link overhead in the options string. `IV_CIPHERS` also lists an explicitly allowed legacy cipher when missing from `data-ciphers`. `IV_VER` continues to identify this library. No change to the cipher allowlist.
- `fsr_test.go` is FSR-specific. Run `go test -mod=readonly ./... github.com/gen2brain/ovpn` in the parent module to include the wire and control-message tests.

The certificate verifier, data-channel cryptography and profile parser are unchanged. The public VPN Gate login policy lives in the parent module. Its Linux tests use temporary OpenVPN and SoftEther servers in isolated network namespaces.

## Checking the source

Run `go mod download -json github.com/gen2brain/ovpn@v0.1.1` outside this module. Check the following values and compare the files here against the reported `Dir`. On upgrade, review whether the upstream API can replace this patch.

```text
Sum      h1:Yb0ncLW5Y+AQDoj76cGyLpaiWWYBUueiO6HrFhNNHxI=
GoModSum h1:DtEPHVhrfS3Hte8qWO0hgdAO3uN5NXR36PYIS4p1U5A=
```
