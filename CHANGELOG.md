# Changelog

Versions follow SemVer: major = breaking run flags or env, minor = new features, patch = fixes.
Release: add a `## X.Y.Z` section here, merge, then tag `vX.Y.Z` on main. CI publishes `android-NN-X.Y.Z` and `android-NN-X.Y` and creates the GitHub Release from this section.

## Unreleased

- Docs: README troubleshooting for `/dev/kvm` missing on Windows/WSL.
- Fix: an "isn't responding" (ANR) dialog during provisioning is answered with Wait instead of staying up until the run fails.
- The DPC's "Something went wrong" screen is retried once (RETRY); what View Details shows is logged (`agent error: ...`, `out/agent-error.png`), and a second error fails the run with it.

## 1.1.0

- Provisioning skips Google's role holder (`NO_ROLE_HOLDER`, on by default): Android provisions the QR's DPC itself, as the old images did, without `PROVISIONING_ALLOW_OFFLINE`
- Changed: `PROV_ALLOW_OFFLINE` is now opt-in (default `0`), so the provisioning intent is the QR's own; only needed with `NO_ROLE_HOLDER=0`
- The provisioning helper is now `QrProvisioner` (`src/QrProvisioner.java`, `/opt/mdmtest/qr-provisioner.dex`). `Prov` and `prov.dex` still work and are deprecated.

## 1.0.0

First versioned release. Android 14, 15 and 16 images.

- Real-phone identity by default: serial, IMEI, SSAID, model, manufacturer, build display (#2, #6)
- Android 14/15/16 from one branch, build matrix (#5); version tags (#3)
- `CA_CERTS_DIR`: CA certificates in Android's system store (#7)
- Built-in QR scanner reads dense QRs and retries larger sizes (#4, #8, #12)
- Slim images: no `/data` in the image, about half the size (#10)
- Faster start: early overlay, `EMU_CORES`, light first boot; ready only after the reset checks and Wi-Fi are back (#11, #13)
- Base image pinned by digest; IMEI patch failures are fatal (#1)
- Provisioning works without internet: Wi-Fi validated against the container (`LOCAL_VALIDATION`), `PROVISIONING_ALLOW_OFFLINE` for Android 14's role holder update (`PROV_ALLOW_OFFLINE`) (#14)
- `emu.sh qr <png> [scan]`: put a QR on a running emulator; `start` without a QR boots with a blank camera (#17)
- Removed the Setup Wizard variant (`bake-sw`, `bake-builtin`, `e2e-sw`); manual guide in docs/SETUP-WIZARD.md (#15)
- SemVer releases and this changelog (#16)
