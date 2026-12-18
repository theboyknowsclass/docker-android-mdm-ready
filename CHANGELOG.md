# Changelog

Versions follow SemVer: major = breaking run flags or env, minor = new features, patch = fixes.
Release: add a `## X.Y.Z` section here, merge, then tag `vX.Y.Z` on main. CI publishes `android-NN-X.Y.Z` and `android-NN-X.Y` and creates the GitHub Release from this section.

## 1.6.0

- `emu.sh enrol <png>`: enrol a running `start` emulator on demand (scan, provision, assert Device Owner, finalize, like `e2e` without the boot), so emulators can be booted ahead of time. Writes `/tmp/enrolled`; on FAIL the emulator stays up. CI boots with `start`, then enrols TestDPC.

## 1.5.1

- Android 17 without internet: QR provisioning hung on "Getting ready for work setup…". The DPC download waits behind Android 17's own background downloads (certificate transparency log list, config updates), and on a network that silently drops traffic each of those takes ~2.5 min to time out. New `NO_INTERNET=1` (opt-in) makes the device refuse TCP to public addresses at once, so the DPC downloads straight away. `e2e` also keeps waiting while provisioning is in front (`PROV_WAIT`, default 300 s) instead of giving up after 10 screens.
- Android 17: documented that apps, including the DPC download during QR provisioning, can't reach the emulator's own Wi-Fi subnet `10.0.2.x` (Android 17 local network protection). `http://10.0.2.2:8099/agent.apk` therefore fails on 17. With an `agent.apk`, `start`/`e2e` also log the container-IP URL to use instead. Downloads from other containers are not affected.
- CI: device-side HTTP download check. 22 MB comes from another container, fetched as shell and as the system download service's uid, on every Android version.

## 1.5.0

- Android 17 image (API 37.0): `android-17-X.Y.Z`. Later 17 builds (37.1+) only ship 16 KB-page system images, so 37.0 is used.

## 1.4.0

- Scanner app looks like a phone's own QR scanner (it shows in e2e recordings): no title bar, camera picture at its real aspect ratio (no longer stretched), dimmed surround with a viewfinder frame, "Scan QR code" title and hint, and a green frame with a tick and "QR code scanned" once read. The decoded JSON is no longer shown on screen (still in `files/qr.txt` and logcat). No animation, so scanning is as fast as before.
- `scan` also saves the scanner's screen to `work/out/scanner-screen.png`; `FRAME_LOG=1` logs it as base64 too.

## 1.3.0

- Faster set-up: after each provisioning/DPC screen, the next one is handled as soon as it shows (poll every `UI_POLL` s, default 1) instead of after a fixed 8 s / 5 s sleep. The limits are configurable: `TAP_WAIT` (default 8) and `STEP_WAIT` (default 5).
- `ERROR_TEXT` default also matches the Becrypt agent's "… unable to complete device registration." screen (seen on a real enrolment with an empty OTP).

## 1.2.1

- Fix: on Android 14 the dialog watcher read a stale focused window and never answered "isn't responding" dialogs; it now reads `dumpsys window displays` (tested on 14/15/16 with forced crash and ANR dialogs, incl. System UI).
- Fix: on the DPC's error screen, Retry is tapped on the details view when it shows one, before pressing Back (Back could leave the DPC).

## 1.2.0

- Dialog watcher (`DIALOG_WATCH=1`, default): taps Wait on ANR dialogs (e.g. "System UI isn't responding"), closes crash dialogs, and records the DPC's "Something went wrong" details to `/work/out/error-*.txt`, then taps Retry once.
- `HIDE_ERROR_DIALOGS=1` (opt-in) sets Android's `hide_error_dialogs`.
- Docs: README troubleshooting for `/dev/kvm` missing on Windows/WSL.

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
