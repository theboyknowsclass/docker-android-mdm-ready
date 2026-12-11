# Spike: unencrypted /data, one emulator boot per container start (Android 14)

Workstation-local spike on top of PR #13 (trim-waits, 4af36f8). Not for merge as is.

| Step | Result | Numbers |
|---|---|---|
| fstab patch (vendor copy in super, same-length filler) | /data unencrypted (ro.crypto.state=unsupported, ext4 on vdc); the ramdisk patch is not needed | boot 15-20 s |
| Build-time system edits (noenc_patch.py) | build.prop identity keys commented out, ro.build.fingerprint made explicit, init hook appended to system_ext init.system_ext.rc (in its own 4 KiB block), vbmeta hashtree off | patched blocks as a 1 MB system.img.qcow2 overlay (qemu-img rebase diff); system.img untouched |
| Bake (emu.sh bake-noenc) | first boot, scanner + prov.dex in, GoogleSdkSetup disabled, settings reset, check boot, power off, e2fsck (journal replay), /data kept as qcow2 | /data 830 MB; bake layer 964 MB; image 12.92 GB vs 11.62 GB (+1.30 GB) |
| Per-container identity, before the only boot | serial (cmdline), model/manufacturer/brand/display (bootconfig -> init hook setprop), IMEI (RIL libs patched, written to /data/mdm by debugfs, bind-mounted by the hook via exec u:r:su:s0), SSAID (debugfs into settings_ssaid.xml) | prep 0.7 s; all ids matched in every run |
| start -> /tmp/device-ready | 31.3 / 31.8 / 28.3 s (mean 30.5 s) | same script: main 95.3 s, PR #13 92.8 s |
| QR scanner | decodes examples/qr-dense.png, matches qr.json | |

Gotchas found
- vendor .rc files run as vendor_init: may not set build props or mount. Hooks must be system side (system_ext).
- init itself has no mounton on vendor_file; exec u:r:su:s0 mount works (userdebug only).
- The emulator rebuilds every disk overlay, system.img.qcow2 included, when it creates a new /data; the
  bake lets it create the disks, kills it within 2 s, then puts the patched system overlay back.
- Edited /system needs verifiedbootstate=orange: only given with -writable-system (kept).
- Android powers off without a clean /data unmount: without e2fsck at bake the journal replay undid the offline SSAID edit.
- -prop goes to vendor.* via qemu-props (SELinux blocks most); -append-userspace-opt androidboot.x=... lands in bootconfig (spaces fine).

Not done: e2e / e2e-sw / ids / scan commands still use the old reset path; Android 15/16 not tried.

## Phase 2 (2026-12-10)

| Android | main start→ready | noenc start→ready | gzip -1 main → noenc | uncompressed main → noenc |
|---|---|---|---|---|
| 14 | 95.3 s | 28.3-31.8 s | 3058 → 3381 MiB | 11.6 → 12.9 GB |
| 15 | 92.5-94.1 s | 29.6-30.9 s | 4706 → 5037 MiB | 17.1 → 18.5 GB |
| 16 | 110.1-114.0 s | 30.1-30.8 s | 4854 → 5263 MiB | 18.1 → 19.7 GB |

- Full QR Device Owner e2e with noenc/testdpc passes on 14/15/16 (CI run 48672490165); the QR needs
  PROVISIONING_ALLOW_OFFLINE, and ready waits for Wi-Fi (else provisioning stops at its network picker).
- Android 16 has no default IMEI in its vendor RIL libraries: the modem's IMEI (patched in qemu) is used.
- QR later: the emulator re-reads imagefile:/tmp/qrpad.png when the camera opens (emu.sh qr <png> [scan]).
- Factory reset is refused on the emulator (uncrypt fails, "Reboot failed"), whatever the encryption.
- ro.crypto.state=encrypted from early-init stops the boot: the report-encrypted hook stays off by default.
- CI tags: android-NN-noenc, android-NN-noenc-<sha7>; vX.Y.Z tags give android-NN-noenc-X.Y.Z / -X.Y.
