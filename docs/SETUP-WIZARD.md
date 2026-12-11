# Google Setup Wizard QR reader (manual)

Scan the QR with Google's own Setup Wizard (6 taps on the welcome screen) instead of the built-in scanner. Not automated: the APK is Google's and is not shipped here.

| Step | Command |
|---|---|
| 1. Get the APK | From a Pixel factory image: `product.img` → `priv-app/SetupWizardPrebuilt/SetupWizardPrebuilt.apk` (open with 7-Zip) |
| 2. Start | `docker run -d --name emu --device /dev/kvm --cap-add NET_ADMIN --sysctl net.ipv6.conf.all.disable_ipv6=0 -e VIEW=1 -p 6080:6080 -v ./work:/work <image> start` |
| 3. Wait | `docker exec emu test -f /tmp/device-ready` |
| 4. Install | `docker exec emu sh -c 'adb root && adb remount && adb shell mkdir -p /system_ext/priv-app/SetupWizard && adb push /work/SetupWizardPrebuilt.apk /system_ext/priv-app/SetupWizard/'` |
| 5. Allowlist | Put the phone's `privapp-permissions` entries for `com.google.android.setupwizard` in `/work/privapp-sw.xml`, then `docker exec emu adb push /work/privapp-sw.xml /system_ext/etc/permissions/` |
| 6. Props | `docker exec emu adb shell 'echo ro.setupwizard.mode=OPTIONAL >> /system_ext/etc/build.prop; echo ro.test_harness=0 >> /system_ext/etc/build.prop'` |
| 7. Reboot | `docker exec emu adb reboot` |
| 8. Open it | `docker exec emu sh -c 'adb wait-for-device; adb root; adb shell pm enable com.google.android.setupwizard/.SetupWizardActivity; adb shell pm grant com.google.android.setupwizard android.permission.CAMERA; adb shell am start -n com.google.android.setupwizard/.SetupWizardActivity'` |
| 9. Scan | Tap the welcome screen 6 times in noVNC (http://localhost:6080/vnc.html). The camera shows `/work/qr.png`. |

- Redo steps 4-8 after every container start (system changes live on the container's fresh /data).
- No boot after step 7 = allowlist missing an entry: check `adb logcat | grep privapp`.
- `ro.test_harness=0` is needed: in a test harness the Setup Wizard finishes itself at once.
