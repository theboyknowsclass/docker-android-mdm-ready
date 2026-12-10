# Changelog

Versions follow SemVer: major = breaking run flags or env, minor = new features, patch = fixes.
Release: add a `## X.Y.Z` section here, merge, then tag `vX.Y.Z` on main. CI publishes `android-NN-X.Y.Z` and `android-NN-X.Y` and creates the GitHub Release from this section.

## Unreleased

## 1.0.0

First versioned release. Android 14, 15 and 16 images.

- Real-phone identity by default: serial, IMEI, SSAID, model, manufacturer, build display (#2, #6)
- Android 14/15/16 from one branch, build matrix (#5); version tags (#3)
- `CA_CERTS_DIR`: CA certificates in Android's system store (#7)
- Built-in QR scanner reads dense QRs and retries larger sizes (#4, #8, #12)
- Slim images: no `/data` in the image, about half the size (#10)
- Faster start: early overlay, `EMU_CORES`, light first boot; ready only after the reset checks and Wi-Fi are back (#11, #13)
- Base image pinned by digest; IMEI patch failures are fatal (#1)
