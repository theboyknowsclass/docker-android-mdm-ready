# docker-android-mdm-ready

Android 14/15/16/17 emulator in Docker for QR (Device Owner) enrolment tests. Scans your QR, provisions, checks your DPC is Device Owner.

## Run

Needs KVM (`/dev/kvm`; on WSL2 `modprobe kvm_intel` or `kvm_amd`, see [Troubleshooting](#troubleshooting)).

```sh
docker pull ghcr.io/theboyknowsclass/docker-android-mdm-ready:android-14-<sha>

mkdir work
cp my-qr.png work/qr.png            # required
cp my-qr.json work/qr.json          # optional: expected decoded text
cp my-dpc.apk work/agent.apk        # optional: served at http://10.0.2.2:8099/agent.apk

docker run --rm --device /dev/kvm --cap-add NET_ADMIN --sysctl net.ipv6.conf.all.disable_ipv6=0 -v "$PWD/work:/work" ghcr.io/theboyknowsclass/docker-android-mdm-ready:android-14-<sha> e2e
```

- Always pass `--cap-add NET_ADMIN --sysctl net.ipv6.conf.all.disable_ipv6=0` (no modem/SIM/IMEI without them; `ALLOW_NO_MODEM=1` overrides).
- With `start`: wait for `docker exec <c> test -f /tmp/device-ready` before provisioning (`e2e` waits itself).
- QR later: start without `qr.png` (blank camera), wait for `/tmp/device-ready`, then `docker exec <c> /opt/mdmtest/emu.sh qr /work/qr.png`.
- Boot ahead, enrol later: `start` without `qr.png`, wait for `/tmp/device-ready`, then `docker exec <c> /opt/mdmtest/emu.sh enrol /work/qr.png` (exit 0 = PASS, `/tmp/enrolled`). One enrol per container.
- Output: `work/out/` (`decoded.json`, `logcat.txt`, `screen-N.png`, `fail.png`).
- Several devices: one container + `work` folder each (~4 GB RAM each).
- Other containers: `--network <name>`, use their names in the QR. `10.0.2.2` = this container.
- Android 17: apps can't reach the emulator's own Wi-Fi subnet `10.0.2.x` (local network protection), and that includes the provisioning download of the DPC. So `http://10.0.2.2:8099/agent.apk` doesn't work there. Use another container's name, or this container's Docker IP (`start` logs it). Shell and adb aren't affected.

## Tags

| Tag | Moves? |
|---|---|
| `:android-<version>-X.Y.Z` | no, pin this (release, e.g. `android-14-1.0.0`; version 14, 15, 16, 17) |
| `:android-<version>-X.Y` | yes, with patch releases |
| `:android-<version>-<sha>` | no, every main build |
| `:<sha>` | no, Android 14 |
| `:android-<version>` | yes |
| `:latest` | yes, Android 14 |

Also on Docker Hub: `docker.io/theboyknowsclass/docker-android-mdm-ready`.

Releases follow SemVer: major = breaking run flags or env, minor = new features, patch = fixes. See [CHANGELOG.md](CHANGELOG.md).

## Commands

| Command | Does |
|---|---|
| `e2e` (default) | scan, provision, assert Device Owner, finalize |
| `start` | boot, reset, apply identity, wait for IMEI, keep running |
| `qr <png> [scan]` | with `start` running (`docker exec <c> /opt/mdmtest/emu.sh qr /work/qr2.png`): put a QR on the camera, writes `/tmp/qr-loaded`; `scan` also decodes it |
| `enrol <png>` | with `start` running: scan, provision, assert Device Owner, finalize, like `e2e` without a boot; writes `/tmp/enrolled`; on FAIL the emulator stays up |
| `ids` | apply identity, print what Android reports |
| `scan` | decode `qr.png` only (`work/out/camera-frame.png`, `work/out/scanner-screen.png`) |
| `bake` | image preparation (build only) |

Google's Setup Wizard QR reader (6 taps) is not built in; see [docs/SETUP-WIZARD.md](docs/SETUP-WIZARD.md) to add it by hand.

## Options (`-e NAME=value`)

| Name | Default | Purpose |
|---|---|---|
| `VIEW` | `0` | `1` = browser view: `-p 6080:6080`, open http://localhost:6080/vnc.html?autoconnect=1 |
| `CAM_SIZES` | `1000 800 1200` | QR sizes tried in turn until one decodes (emulator restarts between tries) |
| `CAM_SIZE` | unset | one fixed QR size; overrides `CAM_SIZES` |
| `CAM_CANVAS` | `2000` | camera canvas size |
| `CAM_XOFF` | `-447` | x offset |
| `CAM_CANVAS_W` / `CAM_CANVAS_H` | `CAM_CANVAS` | canvas width / height |
| `FRAME_LOG` | `0` | `1` = log the camera frame and the scanner screen as base64 |
| `FINALIZE` | `1` | `0` = stop at Device Owner |
| `DPC_ROUNDS` | `20` | max DPC screens tapped while finalizing |
| `DPC_BUTTONS` | common labels (NEXT, ALLOW, FINISH...) | extra DPC button labels (extended regex) |
| `TAP_WAIT` | `8` | max seconds to wait for the next screen after each set-up screen (moves on as soon as the screen changes) |
| `STEP_WAIT` | `5` | max seconds to wait for an app to leave the front after a step (settings grant, finalization) |
| `UI_POLL` | `1` | seconds between screen checks during those waits |
| `KEEP_RUNNING` | `0` | `1` = keep the device running after `e2e` passes |
| `CA_CERTS_DIR` | `/work/ca-certs` | CA certs (`.crt/.pem/.cer/.der`) added to the **system** CA store on boot. e.g. `-v ./ca-certs:/work/ca-certs:ro` |
| `PROV_ALLOW_OFFLINE` | `0` | `1` = QrProvisioner (the helper that starts provisioning from the decoded QR) adds `PROVISIONING_ALLOW_OFFLINE=true` to the provisioning intent (unless the QR sets it), so a failed role holder update does not stop provisioning. Only needed with `NO_ROLE_HOLDER=0` |
| `NO_ROLE_HOLDER` | `1` | On each boot, empty the device policy management role holder config (a runtime overlay), so Android provisions the QR's DPC itself instead of first asking Google Play services to install Google's DPC through the Play Store, which the emulator cannot do ("Install is not supported"). `0` = keep Google's role holder (then set `PROV_ALLOW_OFFLINE=1`) |
| `DIALOG_WATCH` | `1` | `start`: a background check every 5 s taps **Wait** on "… isn't responding" (ANR) dialogs, closes crash dialogs, and on the DPC's "Something went wrong" screen saves a screenshot, taps **View details** and saves the text to `/work/out/error-<time>.txt` (also in `docker logs`), then taps **Retry** once. `e2e` does the same in its tap-through loop |
| `HIDE_ERROR_DIALOGS` | `0` | `1` = Android shows no ANR/crash dialogs. A hung app is then killed instead of waited for, which can stop the DPC mid-enrolment, so prefer the default (Wait is tapped) |
| `ERROR_TEXT` / `DETAILS_BUTTONS` / `RETRY_BUTTONS` | `Something went wrong`, `unable to complete device registration` / `View details` / `Retry` (and variants) | Regexes for the DPC's error screen and its buttons |
| `NO_INTERNET` | `0` | `1` = the network has no internet and silently drops what it can't route (e.g. an office network behind a proxy). The device then refuses TCP to public addresses at once instead of waiting for timeouts. Needed for Android 17 there: its provisioning download of the DPC otherwise waits ~2.5 min behind Android's own background downloads (certificate transparency log list, config updates) until they time out. Private and emulator addresses are not affected |
| `PROV_WAIT` | `300` | `e2e`: max seconds to wait for Device Owner while provisioning is still in front (e.g. during the DPC download) |
| `LOCAL_VALIDATION` | `1` | Wi-Fi is validated against the container (`10.0.2.2:8204/generate_204`), so provisioning works with no internet. `0` = Android's own probe |

## Device identity

Random per start. Set any to fix it:

| Name | Format | Random default |
|---|---|---|
| `DEVICE_SERIAL` | 1-16 letters/digits | 14 chars, Pixel style |
| `DEVICE_IMEI` | 15 digits | `35` + 12 random + Luhn check digit |
| `DEVICE_IMEI_TAC` | 8 digits (TAC for random IMEIs) | `35` + 6 random digits |
| `DEVICE_SSAID_KEY` | 64 hex | random |
| `DEVICE_PHONE` | 3-11 digits, optional `+` | `1555` + 7 digits |
| `DEVICE_IMSI` | 15 digits | `310260` + 9 digits |
| `DEVICE_ICCID` | 19-20 digits | `8901` + 15 digits + Luhn check digit |
| `DEVICE_WIFI_MAC` | `aa:bb:cc:dd:ee:ff` | `02:` + 5 random bytes |
| `DEVICE_MODEL` | 1-40 letters, digits, spaces, `. _ -` | `Pixel 6` |
| `DEVICE_MANUFACTURER` | same as model | `Google` |
| `DEVICE_BUILD_DISPLAY` | same as model | `<ro.build.id>` |
| `DEVICE_ALLOW_UNSAFE_IDS` | `1` = serial/model/manufacturer/display up to 91 chars (to test server rejection) | `0` |

- Same `DEVICE_SSAID_KEY` + same app = same `ANDROID_ID`.
- Check: `docker run ... ids` prints what Android reports.

## Build

```sh
docker build -t mdm-emu:base .   # Android 14; 15: --build-arg API=35 --build-arg UPDATE_EMULATOR=1; 16: API=36; 17: API=37.0
docker run --device /dev/kvm --name bake mdm-emu:base bake
docker commit --change 'CMD ["e2e"]' bake mdm-emu:ready
docker rm bake
```

- CI builds every push to `main` and pushes to GHCR + Docker Hub. PRs build and test only.
- Base image pinned by digest (`emu.sh` patches emulator binaries). New base: update digest, let CI's identity check prove it.

## Troubleshooting

### `/dev/kvm: no such file or directory` (Windows/WSL)

The WSL VM booted without the KVM module loaded, so Docker has no `/dev/kvm` to pass in.

| Step | Command |
|---|---|
| Load it now | `wsl -u root modprobe kvm_intel` (AMD: `kvm_amd`) |
| Load it every boot | add `command = modprobe kvm_intel` under `[boot]` in the distro's `/etc/wsl.conf`, then `wsl --shutdown` |
| Check | `docker run --rm --device /dev/kvm alpine ls -l /dev/kvm` |

- Needs nested virtualization on (WSL default on Windows 11).

## Licences

- This repo: MIT ([LICENSE](LICENSE)).
- Base image [budtmo/docker-android](https://github.com/budtmo/docker-android): its own licence (custom Apache-2.0).
- Android SDK emulator/system image: Android SDK License. ZXing: Apache-2.0.
