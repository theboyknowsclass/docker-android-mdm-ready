# No-encryption images

Emulator `/data` is unencrypted and baked into the image, so each container boots Android once instead of twice. Run them exactly like the main images (same flags, QR in `/work`, `emu.sh start|e2e|qr|ids|scan`).

| | Android 14 | Android 15 | Android 16 |
|---|---|---|---|
| start → ready, main | 95 s | 93 s | 112 s |
| start → ready, noenc | ~30 s | ~30 s | ~30 s |
| pull size vs main | +0.3 GiB | +0.3 GiB | +0.4 GiB |

Tags: `android-NN-noenc` (latest), `android-NN-noenc-<sha7>` (pinned, use these), `android-NN-noenc-X.Y.Z` once version tags exist.

## Warnings / cons

- **Not like a real phone:** `/data` is unencrypted (`ro.crypto.state=unsupported`).
- **Turn the MDM "Require encryption" policy off:** the agent enforces it, and making the device report "encrypted" stops the boot.
- **Skip-encryption is added:** QrProvisioner adds `PROVISIONING_SKIP_ENCRYPTION=true` when the device is unencrypted. A value in the QR wins, and provisioning started another way, without it, fails ("This device doesn't allow encryption").
- **No factory reset / wipe:** refused on any emulator, main images too.
- **Patched system image:** the patches match exact text per Android version. Re-check them when the base system image updates.
- **Boots only as userdebug with `-writable-system`:** verified boot shows orange.
- **Bigger image** (see table).
