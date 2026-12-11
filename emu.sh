#!/bin/bash
# emu.sh: entrypoint of the docker-android-mdm-ready image.
#
#   bake      one-off, needs KVM: disable verity, check the system changes take, drop /data. Each
#             start redoes them on its fresh /data (one extra reboot): root, GoogleSdkSetup out, scanner app.
#   e2e       reset, scan /work/qr.png with the test scanner app, provision from the decoded text,
#             assert the DPC from the QR is Device Owner. Exit 0 = pass.
#   scan      boot, decode /work/qr.png with the test scanner, compare with /work/qr.json. Exit 0 = pass.
#   start     boot the emulator with /work/qr.png on the camera (blank without one), reset to un-set-up,
#             wait until the device is ready (/tmp/device-ready) and keep running (docker exec ... adb shell).
#   qr <png> [scan]  (docker exec, while start runs) put a QR on the camera; writes /tmp/qr-loaded.
#   ids       boot, apply the device identity below and print what Android reports. Exit 0 = all took.
#
# Device identity (any command that boots): random per container start unless set.
#   DEVICE_SERIAL      serial number (Build.getSerial / ro.serialno), 1-16 letters and digits
#   DEVICE_IMEI        15 digits; random ones get a valid Luhn check digit
#   DEVICE_IMEI_TAC    8 digits: type allocation code for random IMEIs (default 35 + 6 random digits)
#   DEVICE_SSAID_KEY   64 hex chars: the seed Android derives every app's ANDROID_ID from
#                      (same key + same app = same ANDROID_ID)
#   DEVICE_PHONE       SIM phone number (MSISDN), up to 11 digits, optional leading +
#   DEVICE_IMSI        15 digits; random ones keep the emulator's 310260 (MCC 310, MNC 260)
#   DEVICE_ICCID       SIM serial, 19-20 digits; random ones are 89 + digits + Luhn check digit
#   DEVICE_WIFI_MAC    wlan0 MAC, aa:bb:cc:dd:ee:ff; random ones are locally administered unicast
#   DEVICE_MODEL       Build.MODEL (ro.product*.model), default "Pixel 6" (the AVD is a pixel_6)
#   DEVICE_MANUFACTURER  Build.MANUFACTURER and BRAND (ro.product*.manufacturer, *.brand lower case), default Google
#   DEVICE_BUILD_DISPLAY  Build.DISPLAY (ro.build.display.id), 1-40 chars: letters, digits, space . _ -
#   DEVICE_ALLOW_UNSAFE_IDS  1 = serial/model/manufacturer/display may be up to 91 chars (see README)
#                      default <ro.build.id> (as on user builds); the stock value is 63 chars, which server
#                      schemas that cap it at 40 reject
#
# VIEW=1 (any command): show the emulator window live in a browser through noVNC on port 6080
#   docker run ... -e VIEW=1 -p 6080:6080 ... then open http://localhost:6080/vnc.html?autoconnect=1
#   Mouse clicks in the browser reach the emulator, so you can tap it yourself.
#
# /work (mount it):
#   qr.png     the QR image to scan (required for e2e)
#   qr.json    optional: the exact text the QR should decode to; e2e checks the decoded text against it
#   agent.apk  optional: served at http://10.0.2.2:8099/agent.apk for QRs that point there
#   out/       written: decoded.json, logcat.txt, screen-N.png, fail.png
set -uo pipefail

MT=${MT:-/opt/mdmtest}
AVD=${AVD:-mdmtest}
WORK=${WORK:-/work}
OUT=$WORK/out
# QR size on the camera picture, in pixels. Sizes tried in turn until one decodes: dense codes
# (version 20+) need about 1000, smaller codes also read fine at 800. CAM_SIZE pins one size.
CAM_SIZES=${CAM_SIZES:-1000 800 1200}
[ -n "${CAM_SIZE:-}" ] && CAM_SIZES=$CAM_SIZE
CAM_SIZE=${CAM_SIZES%% *}
CAM_CANVAS=${CAM_CANVAS:-2000}
CAM_CANVAS_W=${CAM_CANVAS_W:-$CAM_CANVAS}
CAM_CANVAS_H=${CAM_CANVAS_H:-$CAM_CANVAS}
CAM_XOFF=${CAM_XOFF:--447}
BUTTONS=${BUTTONS:-Next|Accept|Accept &amp; continue|Continue|Agree|I agree|OK|Done}
# extra buttons tapped on the DPC's own screens after PROVISION_FINALIZATION
DPC_BUTTONS=${DPC_BUTTONS:-NEXT|CONTINUE|Grant Permission|GRANT PERMISSION|Allow|ALLOW|CONFIRM &(amp;)? [A-Z]+|Confirm &(amp;)? [a-z]+|ENROL|Enrol|ENROLL|Enroll|FINISH|Finish}
SCANNER=dev.mdmready.qrscan
A="adb -s emulator-5554"
DPC=""
VIEW=${VIEW:-0}
EMU_DIR=${ANDROID_HOME:-/opt/android}/emulator
MODEM_PORT=${MODEM_PORT:-39555}
# virtual CPUs for the emulator: EMU_CORES, default 4 (fewer if the host has fewer)
EMU_CORES=${EMU_CORES:-$(n=$(nproc 2>/dev/null || echo 2); [ "$n" -gt 4 ] && n=4; echo "$n")}
# IMEIs built into the emulator's modem simulator; patch_imei swaps whichever is found
IMEI_DEFAULTS="867400022047199 358240051111110"
# SIM profile the modem simulator loads (IMSI, ICCID)
SYSIMG_DIR=${SYSIMG_DIR:-/opt/android/system-images/android-34/google_apis/x86_64}
ICC_PROFILE=$SYSIMG_DIR/data/misc/modem_simulator/iccprofile_for_sim0.xml

rand_hex() { head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
rand_upper() { head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Z0-9' | head -c "$1"; }
rand_digits() { od -An -tu1 -N"$1" /dev/urandom | tr -s ' ' '\n' | grep . | awk '{printf "%d", $1 % 10}'; }

luhn() {
    local n=$1 sum=0 i d
    for ((i = 0; i < ${#n}; i++)); do
        d=${n:${#n}-1-i:1}
        if (( i % 2 == 0 )); then d=$((d * 2)); (( d > 9 )) && d=$((d - 9)); fi
        sum=$((sum + d))
    done
    echo $(( (10 - sum % 10) % 10 ))
}

pick_ids() {
    # Pixel-style serial: 14 upper-case letters/digits
    if [ -z "${DEVICE_SERIAL:-}" ]; then DEVICE_SERIAL=$(rand_digits 5)FD$(rand_upper 7); fi
    if [ -z "${DEVICE_IMEI:-}" ]; then
        local body
        # TAC (first 8 digits): DEVICE_IMEI_TAC if set, else 35 + 6 random digits
        [ -z "${DEVICE_IMEI_TAC:-}" ] || [[ $DEVICE_IMEI_TAC =~ ^[0-9]{8}$ ]] || { log "DEVICE_IMEI_TAC must be 8 digits"; exit 2; }
        body=${DEVICE_IMEI_TAC:-35$(rand_digits 6)}$(rand_digits 6)
        DEVICE_IMEI=$body$(luhn "$body")
    fi
    if [ -z "${DEVICE_SSAID_KEY:-}" ]; then DEVICE_SSAID_KEY=$(rand_hex 32); fi
    if [ -z "${DEVICE_PHONE:-}" ]; then DEVICE_PHONE=1555$(rand_digits 7); fi
    if [ -z "${DEVICE_IMSI:-}" ]; then DEVICE_IMSI=310260$(rand_digits 9); fi
    if [ -z "${DEVICE_ICCID:-}" ]; then
        local ic
        ic=8901$(rand_digits 15)
        DEVICE_ICCID=$ic$(luhn "$ic")
    fi
    if [ -z "${DEVICE_WIFI_MAC:-}" ]; then
        DEVICE_WIFI_MAC=02:$(rand_hex 5 | sed 's/../&:/g; s/:$//')
    fi
    # 16 max: a DPC without an IMEI can report "S" + serial as its device id, and server schemas
    # can allow only 17 letters/digits there (T?[a-zA-Z0-9]{0,17}).
    # DEVICE_ALLOW_UNSAFE_IDS=1: let serial, model, manufacturer and display break the real-phone /
    # server-schema limits above (e.g. to test that a server rejects them). Only what Android and
    # this script can still carry is enforced: 91 characters (a system property value) and no
    # characters that would break the kernel command line or the build.prop edit.
    if [ "${DEVICE_ALLOW_UNSAFE_IDS:-0}" = 1 ]; then
        ID_SERIAL_RE='^[A-Za-z0-9._-]{1,91}$'; ID_TEXT_RE='^[A-Za-z0-9 ._()+-]{1,91}$'; ID_MAX=91
        ID_RULE="1-91 letters, digits, spaces or . _ - ( ) +"
        log "WARNING: DEVICE_ALLOW_UNSAFE_IDS=1: serial/model/manufacturer/display may break real-phone and server-schema limits"
    else
        ID_SERIAL_RE='^[A-Za-z0-9]{1,16}$'; ID_TEXT_RE='^[A-Za-z0-9 ._-]{1,40}$'; ID_MAX=40
        ID_RULE="1-40 letters, digits, spaces or . _ -"
    fi
    [[ $DEVICE_SERIAL =~ $ID_SERIAL_RE ]] || { log "DEVICE_SERIAL must be 1-16 letters/digits (or, with DEVICE_ALLOW_UNSAFE_IDS=1, 1-91 letters, digits or . _ -)"; exit 2; }
    [[ $DEVICE_IMEI =~ ^[0-9]{15}$ ]] || { log "DEVICE_IMEI must be 15 digits"; exit 2; }
    [[ $DEVICE_SSAID_KEY =~ ^[0-9A-Fa-f]{64}$ ]] || { log "DEVICE_SSAID_KEY must be 64 hex chars"; exit 2; }
    [[ $DEVICE_PHONE =~ ^\+?[0-9]{3,11}$ ]] || { log "DEVICE_PHONE must be 3-11 digits, optional + (the emulator ignores longer numbers)"; exit 2; }
    [[ $DEVICE_IMSI =~ ^[0-9]{15}$ ]] || { log "DEVICE_IMSI must be 15 digits"; exit 2; }
    [[ $DEVICE_ICCID =~ ^[0-9]{19,20}$ ]] || { log "DEVICE_ICCID must be 19-20 digits"; exit 2; }
    [[ $DEVICE_WIFI_MAC =~ ^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$ ]] || { log "DEVICE_WIFI_MAC must be aa:bb:cc:dd:ee:ff"; exit 2; }
    DEVICE_MODEL=${DEVICE_MODEL:-Pixel 6}
    DEVICE_MANUFACTURER=${DEVICE_MANUFACTURER:-Google}
    [[ $DEVICE_MODEL =~ $ID_TEXT_RE ]] || { log "DEVICE_MODEL must be $ID_RULE"; exit 2; }
    [[ $DEVICE_MANUFACTURER =~ $ID_TEXT_RE ]] || { log "DEVICE_MANUFACTURER must be $ID_RULE"; exit 2; }
    [ -z "${DEVICE_BUILD_DISPLAY:-}" ] || [[ $DEVICE_BUILD_DISPLAY =~ $ID_TEXT_RE ]] \
        || { log "DEVICE_BUILD_DISPLAY must be $ID_RULE"; exit 2; }
    DEVICE_SSAID_KEY=$(tr a-f A-F <<<"$DEVICE_SSAID_KEY")
    DEVICE_WIFI_MAC=$(tr A-F a-f <<<"$DEVICE_WIFI_MAC")
    export DEVICE_SERIAL DEVICE_IMEI DEVICE_SSAID_KEY DEVICE_PHONE DEVICE_IMSI DEVICE_ICCID DEVICE_WIFI_MAC DEVICE_BUILD_DISPLAY DEVICE_MODEL DEVICE_MANUFACTURER
    log "identity: serial=$DEVICE_SERIAL imei=$DEVICE_IMEI phone=$DEVICE_PHONE imsi=$DEVICE_IMSI iccid=$DEVICE_ICCID mac=$DEVICE_WIFI_MAC ssaid_key=${DEVICE_SSAID_KEY:0:8}..."
}

# The emulator's modem (SIM, IMEI, phone number) connects over [::1], looked up with AI_ADDRCONFIG,
# which only resolves IPv6 when the container has a non-loopback, non-link-local IPv6 address.
# Docker gives containers none by default, and then Android sees no SIM at all. Fix: IPv6 switched
# on (--sysctl net.ipv6.conf.all.disable_ipv6=0) plus a private address on lo (needs --cap-add NET_ADMIN),
# or a Docker network created with --ipv6.
ipv6_for_modem() {
    has_v6() { grep -vqE '^(0{31}1|fe80) ' /proc/net/if_inet6 2>/dev/null && grep -vE '^(0{31}1|fe80)' /proc/net/if_inet6 | grep -q .; }
    V6_OK=1
    has_v6 && return 0
    { echo 0 > /proc/sys/net/ipv6/conf/all/disable_ipv6; } 2>/dev/null
    { echo 0 > /proc/sys/net/ipv6/conf/lo/disable_ipv6; } 2>/dev/null
    ip -6 addr add fd6d:646d:7264::1/128 dev lo 2>/dev/null
    has_v6 && { log "IPv6 address added for the emulator modem"; return 0; }
    V6_OK=0
    case "$CMD" in bake*) return 0 ;; esac   # the bake needs no modem
    if [ "${ALLOW_NO_MODEM:-0}" = 1 ]; then
        log "WARNING: no usable IPv6, so no SIM, IMEI or phone number (ALLOW_NO_MODEM=1)"
        return 0
    fi
    log "no usable IPv6: the emulator modem cannot connect to [::1], so there would be no SIM, IMEI or phone"
    log "number and a DPC would see a different device id. Run with --cap-add NET_ADMIN --sysctl net.ipv6.conf.all.disable_ipv6=0"
    log "(or set ALLOW_NO_MODEM=1 to boot without them)"
    exit 2
}

# A DPC that reads the IMEI before the modem has reported it falls back to another id (e.g. "S" +
# serial) and may keep it for the life of its process. Wait until Android returns DEVICE_IMEI, then
# reset_device writes /tmp/device-ready once the reset has also passed its checks, so tests can wait
# on it (docker exec <c> test -f /tmp/device-ready).
wait_imei() {
    local i imei
    rm -f /tmp/device-ready
    if [ "${V6_OK:-0}" != 1 ]; then
        log "no modem, not waiting for the IMEI"
        return 0
    fi
    for ((i = 0; i < 60; i++)); do
        imei=$($A shell service call iphonesubinfo 1 s16 root 2>/dev/null | grep -oE "'[^']*'" | tr -d "'.[:space:]")
        if [ "$imei" = "$DEVICE_IMEI" ]; then
            log "IMEI reported: $imei"
            return 0
        fi
        sleep 2
    done
    log "Android did not report IMEI $DEVICE_IMEI within 120 s (last answer: '${imei:-none}')"
    exit 3
}

# The modem simulator has the IMEI built in, so swap it (same length) in the emulator files.
# Originals are kept as *.mdmr-orig, so every start patches from the original.
patch_imei() {
    # The modem simulator inside qemu builds its IMEI answer from two 8-byte immediates in the code
    # ("86740002" and "22047199", overlapping on the 8th digit), so those are swapped too.
    local f out
    for f in "$EMU_DIR"/qemu/linux-x86_64/qemu-system-x86_64*; do
        case $f in *.mdmr-orig) continue ;; esac
        [ -f "$f.mdmr-orig" ] || cp -p "$f" "$f.mdmr-orig"
        out=$(python3 - "$f.mdmr-orig" "$f" "$DEVICE_IMEI" <<'PY2'
import sys
src, dst, imei = sys.argv[1:4]
b = open(src, "rb").read()
counts = []
for old, new in ((b"867400022047199", imei), (b"358240051111110", imei),
                 (b"86740002", imei[:8]), (b"22047199", imei[7:])):
    counts.append("%s=%d" % (old.decode(), b.count(old)))
    b = b.replace(old, new.encode())
open(dst, "wb").write(b)
print(" ".join(counts))
PY2
) || { log "IMEI patch failed for $f"; exit 2; }
        log "IMEI patched in $(basename "$f"): $out"
    done
}

# IMSI and ICCID live in the modem simulator's SIM profile. The ICCID is there twice: plain (<CCID>)
# and as the raw EF_ICCID read, which is BCD with the digits of each byte swapped.
patch_sim() {
    local f
    [ -f "$ICC_PROFILE" ] || { log "WARNING: no SIM profile at $ICC_PROFILE; IMSI/ICCID not applied"; return 0; }
    for f in "$ICC_PROFILE" $(find "$ANDROID_AVD_HOME" -name 'iccprofile_for_sim0.xml' 2>/dev/null); do
        [ -f "$f.mdmr-orig" ] || cp -p "$f" "$f.mdmr-orig"
        python3 - "$f.mdmr-orig" "$f" "$DEVICE_IMSI" "$DEVICE_ICCID" "$DEVICE_IMEI" "$IMEI_DEFAULTS" "${SKIP_SIM_PATCH:-0}" <<'PY2' || { log "SIM profile patch failed"; exit 2; }
import re, sys
src, dst, imsi, iccid, imei, imei_defaults, skip = sys.argv[1:8]
s = open(src).read()
# the modem simulator answers AT+CGSN (IMEI) from this profile
for d in imei_defaults.split():
    s = s.replace(d, imei)
if skip == "1":
    open(dst, "w").write(s)
    sys.exit(0)
old = re.search(r"<CCID>(\d+)</CCID>", s).group(1)
def swap(d):
    d = d + "F" * (len(d) % 2)
    return "".join(d[i + 1] + d[i] for i in range(0, len(d), 2))
n = len(re.findall(re.escape(swap(old)), s))
if n != 1:
    sys.exit("EF_ICCID raw value found %d times" % n)
s = s.replace(swap(old), swap(iccid if len(iccid) == 20 else iccid + "F")[: len(swap(old))])
s = s.replace("<CCID>%s</CCID>" % old, "<CCID>%s</CCID>" % iccid)
s, k = re.subn(r"<CIMI>\d+</CIMI>", "<CIMI>%s</CIMI>" % imsi, s)
if k != 1:
    sys.exit("CIMI found %d times" % k)
open(dst, "w").write(s)
PY2
    done
    if [ "${SKIP_SIM_PATCH:-0}" = 1 ]; then log "SIM profile: imei only (SKIP_SIM_PATCH=1)"; else log "SIM profile: imei=$DEVICE_IMEI imsi=$DEVICE_IMSI iccid=$DEVICE_ICCID"; fi
}

# wlan0 MAC, set from root after each boot
# Android checks each network with an HTTP probe (generate_204 on connectivitycheck.gstatic.com). With
# no internet the Wi-Fi stays "not validated", and ManagedProvisioning then shows the Wi-Fi picker and
# provisioning fails. Answer the probe from the container (10.0.2.2:8204), so the emulator needs no
# internet. captive_portal_mode stays 1: mode 0 turns validation off and the probe never runs.
# LOCAL_VALIDATION=0 keeps Android's own probe URLs.
serve_204() {
    pgrep -f "mdmready-204" >/dev/null && return 0
    nohup python3 -c '
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()
    do_HEAD = do_GET
http.server.ThreadingHTTPServer(("0.0.0.0", 8204), H).serve_forever()
' mdmready-204 > /tmp/http204.log 2>&1 &
}

# Android 14 asks Google Play services to install or update Google's DPC (the device policy management
# role holder) before provisioning. Play services' current config does that through the Play Store,
# which on the emulator cannot install apps ("Install is not supported"), and provisioning then stops
# unless the intent has PROVISIONING_ALLOW_OFFLINE. With the role holder config empty (a runtime overlay,
# gone at the next boot), Android provisions the QR's DPC itself ("Provisioning via platform").
# NO_ROLE_HOLDER=0 keeps Google's role holder (then PROV_ALLOW_OFFLINE=1 is needed on the emulator).
no_role_holder() {
    [ "${NO_ROLE_HOLDER:-1}" = 1 ] || return 0
    $A shell 'cmd overlay fabricate --target android --name mdmready_norh android:string/config_devicePolicyManagement 0x03 "" && cmd overlay fabricate --target android --name mdmready_norhu android:string/config_devicePolicyManagementUpdater 0x03 "" && cmd overlay enable com.android.shell:mdmready_norh && cmd overlay enable com.android.shell:mdmready_norhu' >/dev/null 2>&1 \
        || log "WARNING: could not clear the device policy management role holder"
}

# Android error dialogs and the DPC's error screen. Window titles are AOSP's own:
# "Application Not Responding: <pkg>" (ANR) and "Application Error: <pkg>" (crash).
ERROR_TEXT=${ERROR_TEXT:-Something went wrong|Something Went Wrong}
DETAILS_BUTTONS=${DETAILS_BUTTONS:-View details|View Details|VIEW DETAILS|Details|DETAILS|Show details}
RETRY_BUTTONS=${RETRY_BUTTONS:-RETRY|Retry|Try again|TRY AGAIN}

# HIDE_ERROR_DIALOGS=1: Android shows no ANR/crash dialogs. A hung app is then killed instead of
# waited for (AOSP kills it when no dialog can be shown), which can stop a DPC in the middle of
# enrolment, so it is off by default and handle_dialogs taps "Wait" instead.
hide_error_dialogs() {
    $A shell settings put global hide_error_dialogs "$([ "${HIDE_ERROR_DIALOGS:-0}" = 1 ] && echo 1 || echo 0)" >/dev/null 2>&1
}

ui_dump() {
    $A shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
    $A exec-out cat /sdcard/ui.xml 2>/dev/null
}

# tap_text <regex> <ui xml>: taps the first element whose text matches; 0 if it tapped.
tap_text() {
    local b
    b=$(grep -oE "text=\"($1)\"[^>]*bounds=\"\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]\"" <<<"$2" | head -1 | grep -oE '\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]')
    [ -n "$b" ] || return 1
    set -- $(grep -oE '[0-9]+' <<<"$b")
    $A shell input tap $(( ($1 + $3) / 2 )) $(( ($2 + $4) / 2 ))
}

ui_text() { grep -oE 'text="[^"]+"' <<<"$1" | cut -d'"' -f2 | paste -sd'|' -; }

# One check: ANR dialog -> "Wait"; crash dialog -> log it and "Close app"; the DPC's
# "Something went wrong" -> log the screen, open its details, save them to $OUT, tap RETRY once
# (the watcher handles each error screen once; e2e loops come back to it on later rounds).
# Pass a fresh ui dump as $1 to skip the focus check. Returns 0 if it handled something.
handle_dialogs() {
    local ui=${1:-} focus t f
    if [ -z "$ui" ]; then
        focus=$($A shell dumpsys window displays 2>/dev/null | grep -m1 mCurrentFocus)
        case "$focus" in
            *"Application Not Responding"* | *"Application Error"*) ui=$(ui_dump) ;;
            *) [ "${2:-}" = full ] && ui=$(ui_dump) ;;
        esac
    fi
    [ -n "$ui" ] || return 1
    t=$(ui_text "$ui")
    if grep -qE "responding" <<<"$t"; then
        tap_text "Wait|WAIT" "$ui" && log "ANR dialog, tapped Wait: ${t:0:160}" && return 0
    fi
    if grep -qE "keeps stopping|has stopped" <<<"$t"; then
        log "crash dialog: ${t:0:160}"
        tap_text "Close app|Close|OK" "$ui" && return 0
    fi
    if grep -qE "$ERROR_TEXT" <<<"$t"; then
        mkdir -p "$OUT"; f=$OUT/error-$(date +%H%M%S)
        log "error screen: ${t:0:300}"
        $A exec-out screencap -p > "$f.png" 2>/dev/null
        if tap_text "$DETAILS_BUTTONS" "$ui"; then
            sleep 2; ui=$(ui_dump); t=$(ui_text "$ui")
            $A exec-out screencap -p > "$f-details.png" 2>/dev/null
            log "error details: ${t:0:600}"
        fi
        tr '|' '\n' <<<"$t" > "$f.txt"
        log "saved $f.txt"
        # then one RETRY: on the details view if it has one, else after Back (details as a dialog)
        if tap_text "$RETRY_BUTTONS" "$ui"; then
            log "error screen: tapped RETRY"
        else
            $A shell input keyevent KEYCODE_BACK; sleep 2
            tap_text "$RETRY_BUTTONS" "$(ui_dump)" && log "error screen: tapped RETRY"
        fi
        return 0
    fi
    return 1
}

# DIALOG_WATCH=1 (start): in the background, every 5 s, answer ANR/crash dialogs and record the
# DPC's error screen (its text is dumped only when the focused window changes or every 30 s).
dialog_watch() {
    [ "${DIALOG_WATCH:-1}" = 1 ] || return 0
    (
        local last="" focus n=0 seen=""
        while sleep 5; do
            focus=$($A shell dumpsys window displays 2>/dev/null | grep -m1 mCurrentFocus) || continue
            n=$((n + 1))
            case "$focus" in
                *"Application Not Responding"* | *"Application Error"*) handle_dialogs ;;
                *com.android.systemui* | *launcher* | "") ;;
                *)
                    if [ "$focus" != "$last" ] || [ $((n % 6)) = 0 ]; then
                        ui=$(ui_dump)
                        if grep -qE "$ERROR_TEXT" <<<"$ui"; then
                            [ "$seen" = "$focus" ] || { handle_dialogs "$ui"; seen=$focus; }
                        else
                            seen=""
                        fi
                    fi ;;
            esac
            last=$focus
        done
    ) &
    log "dialog watcher running (DIALOG_WATCH=1)"
}

set_local_validation() {
    [ "${LOCAL_VALIDATION:-1}" = 1 ] || return 0
    serve_204
    local u=http://10.0.2.2:8204/generate_204
    $A shell "settings put global captive_portal_http_url $u; settings put global captive_portal_https_url $u; settings put global captive_portal_fallback_url $u; settings put global captive_portal_other_fallback_urls $u; settings put global captive_portal_use_https 0; settings put global captive_portal_mode 1; settings put global private_dns_mode off" >/dev/null 2>&1
}

set_wifi_mac() {
    $A shell "svc wifi disable; sleep 2; ip link set wlan0 down; ip link set wlan0 address $DEVICE_WIFI_MAC; ip link set wlan0 up; svc wifi enable" >/dev/null 2>&1
    # Wi-Fi reconnects after the toggle; until wlan0 has an address and a route, connections from the
    # device fail (seen as the CA check dying on Android 15). Don't report ready before that.
    # Android 15 sometimes stays off the network after the toggle: ask it to connect again every 20 s.
    local i
    for ((i = 1; i <= 90; i++)); do
        $A shell 'ip -4 addr show wlan0 | grep -q "inet " && ip route get 10.0.2.2 >/dev/null 2>&1' >/dev/null 2>&1 && return 0
        if (( i % 20 == 0 )); then
            log "Wi-Fi not back after $i s, asking it to connect again"
            $A shell 'svc wifi enable; cmd wifi connect-network AndroidWifi open' >/dev/null 2>&1
        fi
        sleep 1
    done
    log "WARNING: Wi-Fi not reconnected 90 s after setting its MAC"
}

# Android 14 asks the guest radio HAL for the IMEI (DEVICE_IMEI), and the emulator's RIL libraries
# answer from a built-in value instead of asking the modem. Patch them on the (remounted) vendor
# partition; originals are kept in the container under $MT/vendor-orig. Any patch failure is fatal: a
# device that silently reports the default IMEI looks like every other device to the server.
patch_guest_imei() {
    local lib libs name out hits=0
    $A remount >/dev/null 2>&1 || { log "remount failed; cannot patch the guest IMEI"; exit 2; }
    mkdir -p "$MT/vendor-orig"
    # Android 14 keeps the default IMEI in these two; later images may move it, so also look for
    # any vendor library or HAL binary that holds one (only on the first run: the originals are kept).
    libs="/vendor/lib64/libcuttlefish-ril-2.so /vendor/lib64/libril-modem-lib.so"
    if [ ! -f "$MT/vendor-orig/.list" ]; then
        libs="$libs $($A shell "grep -rl -e 867400022047199 -e 358240051111110 /vendor/lib64 /vendor/bin /odm/lib64 /odm/bin 2>/dev/null" | tr -d '\r')"
        # files in an APEX are read-only images: log them, they cannot be patched in place
        log "default IMEI in APEX files (not patched): $($A shell "grep -rl -e 867400022047199 -e 358240051111110 /apex/*/lib64 /apex/*/bin 2>/dev/null" | tr -d '\r' | tr '\n' ' ')"
        for lib in $libs; do
            $A shell "test -f $lib" >/dev/null 2>&1 && echo "$lib"
        done | sort -u > "$MT/vendor-orig/.list"
        log "guest files to patch for the IMEI: $(tr '\n' ' ' < "$MT/vendor-orig/.list")"
    fi
    # a for loop, not "while read": adb shell would swallow the rest of the list from stdin
    for lib in $(cat "$MT/vendor-orig/.list"); do
        name=$(echo "$lib" | tr '/' '_')
        if [ ! -f "$MT/vendor-orig/$name" ]; then
            $A pull "$lib" "$MT/vendor-orig/$name" >/dev/null 2>&1 \
                || { log "cannot pull guest $lib for the IMEI patch"; exit 2; }
        fi
        out=$(python3 - "$MT/vendor-orig/$name" "/tmp/$name" "$DEVICE_IMEI" <<'PY2'
import sys
src, dst, imei = sys.argv[1:4]
b = open(src, "rb").read()
counts = []
total = 0
# Android 15's libril-modem-lib writes the first 7 digits as two overlapping 4-byte stores to the
# stack, "8674" at d and "4000" at d+3 (mov dword [rsp+d], imm32 = c7 44 24 d imm32), next to the
# "22047199" immediate. Only that exact instruction pair is patched.
import re
def split_prefix(m):
    d1, d2 = m.group(1)[0], m.group(2)[0]
    if d2 != d1 + 3:
        return m.group(0)
    return (b"\xc7\x44\x24" + bytes([d1]) + imei[0:4].encode()
            + b"\xc7\x44\x24" + bytes([d2]) + imei[3:7].encode())
b, split = re.subn(rb"\xc7\x44\x24(.)8674\xc7\x44\x24(.)4000", split_prefix, b, flags=re.S)
counts.append("split-prefix=%d" % split)
total += split
for old, new in ((b"867400022047199", imei), (b"358240051111110", imei),
                 (b"86740002", imei[:8]), (b"22047199", imei[7:])):
    n = b.count(old)
    total += n
    counts.append("%s=%d" % (old.decode(), n))
    b = b.replace(old, new.encode())
if split == 0 and b.count(imei[7:].encode()) and not b.count(imei[:7].encode()):
    # the prefix is still somewhere else: show where "8674" appears, to extend this patch
    src_b = open(src, "rb").read()
    for k in [i for i in range(len(src_b)) if src_b.startswith(b"8674", i)][:8]:
        sys.stderr.write("8674 @%x: %s\n" % (k, src_b[max(0, k - 24):k + 24].hex()))
open(dst, "wb").write(b)
print("total=%d %s" % (total, " ".join(counts)))
PY2
) || { log "IMEI patch failed for guest $lib"; exit 2; }
        case $out in total=0\ *) continue ;; *) hits=$((hits + 1)) ;; esac
        $A push "/tmp/$name" "$lib" >/dev/null 2>&1 \
            && $A shell "chmod 644 $lib; case $lib in */bin/*) chmod 755 $lib ;; esac; chown root:root $lib; restorecon $lib" \
            || { log "cannot push the patched guest $lib"; exit 2; }
        log "IMEI patched in guest $lib: $out"
    done
    # No guest file holds a known default IMEI (later images can ask the modem instead). Not fatal
    # here: wait_imei and the ids check still fail the run if Android reports another IMEI.
    [ "$hits" -gt 0 ] || log "no default IMEI in the guest RIL files; relying on the modem's IMEI (checked after boot)"
}

# Build.DISPLAY, MODEL, MANUFACTURER, BRAND: make the device look like a real phone. The stock
# ro.build.display.id is 63 characters, longer than some server schemas accept (40), and the model is
# sdk_gphone64_x86_64. Every build.prop that defines a key gets the new value; it takes effect on the
# next boot. Needs the remount done by patch_guest_imei.
set_build_props() {
    local want=${DEVICE_BUILD_DISPLAY:-} brand
    if [ -z "$want" ]; then
        want=$($A shell getprop ro.build.id | tr -d '\r')
    fi
    [ ${#want} -le "${ID_MAX:-40}" ] || { log "build display id '$want' is longer than ${ID_MAX:-40} characters"; exit 2; }
    DEVICE_BUILD_DISPLAY=$want
    export DEVICE_BUILD_DISPLAY
    brand=$(tr A-Z a-z <<<"$DEVICE_MANUFACTURER")
    # key regex -> value; ro.product.model and ro.product.<partition>.model alike
    $A shell "n=0; for f in /system/build.prop /system_ext/etc/build.prop /product/etc/build.prop /vendor/build.prop /odm/etc/build.prop /vendor/odm/etc/build.prop; do [ -f \$f ] || continue; \
        grep -q '^ro.build.display.id=' \$f && n=\$((n+1)); \
        sed -i -e 's/^ro.build.display.id=.*/ro.build.display.id=$want/' \
               -e 's/^\\(ro.product\\.\\([a-z_]*\\.\\)\\{0,1\\}model\\)=.*/\\1=$DEVICE_MODEL/' \
               -e 's/^\\(ro.product\\.\\([a-z_]*\\.\\)\\{0,1\\}manufacturer\\)=.*/\\1=$DEVICE_MANUFACTURER/' \
               -e 's/^\\(ro.product\\.\\([a-z_]*\\.\\)\\{0,1\\}brand\\)=.*/\\1=$brand/' \$f; done; echo \$n" \
        | tr -d '\r' | grep -q '^[1-9]' || { log "ro.build.display.id not found in any build.prop"; exit 2; }
    log "build props: display=$want model=$DEVICE_MODEL manufacturer=$DEVICE_MANUFACTURER brand=$brand"
}

# Android derives each app's ANDROID_ID from a per-user key in settings_ssaid.xml. Writing a new key
# (text XML; Android reads text and binary XML) and dropping the per-app entries gives new IDs.
write_ssaid() {
    $A shell "cat > /data/system/users/0/settings_ssaid.xml" <<EOF
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<settings version="-1">
<setting id="0" name="userkey" value="$DEVICE_SSAID_KEY" package="android" defaultValue="$DEVICE_SSAID_KEY" defaultSysSet="false" />
</settings>
EOF
    $A shell 'chown system:system /data/system/users/0/settings_ssaid.xml; chmod 600 /data/system/users/0/settings_ssaid.xml; restorecon /data/system/users/0/settings_ssaid.xml'
}

# Is DEVICE_SSAID_KEY the user key Android uses? system_server rewrites the file in binary XML (ABX).
ssaid_ok() {
    $A shell "f=/data/system/users/0/settings_ssaid.xml; abx2xml \$f - 2>/dev/null || cat \$f" 2>/dev/null \
        | grep -i 'name="userkey"' | grep -qi "$DEVICE_SSAID_KEY"
}

log() { echo "[$(date +%H:%M:%S)] $*"; }

fail() {
    log "FAIL: $*"
    $A exec-out screencap -p > "$OUT/fail.png" 2>/dev/null
    $A logcat -d > "$OUT/logcat.txt" 2>/dev/null
    stop_emu
    exit 1
}

wait_boot() {
    timeout 180 $A wait-for-device || return 1
    for _ in $(seq 1 90); do
        if [ "$($A shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then
            sleep 5
            return 0
        fi
        sleep 2
    done
    return 1
}

root_up() {
    $A root >/dev/null 2>&1
    # adbd restarts as root; wait until it answers as root instead of a fixed sleep
    for _ in $(seq 1 30); do
        [ "$($A shell id -u 2>/dev/null | tr -d '\r')" = 0 ] && return 0
        sleep 1
    done
    timeout 60 $A wait-for-device
}

# Virtual display + VNC + noVNC, for VIEW=1.
start_view() {
    export DISPLAY=:1
    pgrep -f "Xvfb :1" >/dev/null && return 0
    # a committed image keeps the bake's X lock files, which stop a new Xvfb :1 starting
    rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
    Xvfb :1 -screen 0 1600x1300x24 > /tmp/xvfb.log 2>&1 &
    sleep 2
    x11vnc -display :1 -forever -shared -nopw -rfbport 5901 -quiet > /tmp/x11vnc.log 2>&1 &
    sleep 1
    local web
    web=$(dirname "$(find /usr/share/novnc /opt/noVNC /opt /home -maxdepth 4 -name vnc.html 2>/dev/null | head -1)")
    if command -v websockify >/dev/null; then
        websockify --web "$web" 6080 localhost:5901 > /tmp/novnc.log 2>&1 &
    elif [ -x "$web/utils/novnc_proxy" ]; then
        "$web/utils/novnc_proxy" --vnc localhost:5901 --listen 6080 > /tmp/novnc.log 2>&1 &
    else
        log "no websockify/noVNC found (web=$web); VNC only on port 5901"
    fi
    log "live view: http://localhost:6080/vnc.html?autoconnect=1 (publish it with -p 6080:6080)"
}

start_emu() {
    [ -e /dev/kvm ] || { log "no /dev/kvm: run with --device /dev/kvm"; exit 2; }
    chmod 666 /dev/kvm
    local window=-no-window
    if [ "$VIEW" = 1 ]; then
        start_view
        window=""
    fi
    local cam=emulated
    if [ -f "$WORK/qr.png" ]; then
        java -Djava.awt.headless=true -cp "$MT" Pad "$WORK/qr.png" /tmp/qrpad.png "$CAM_SIZE" "$CAM_CANVAS_W" "$CAM_CANVAS_H" "$CAM_XOFF" || exit 2
        cam=imagefile:/tmp/qrpad.png
    elif [ "$CMD" = start ]; then
        # no QR yet: a blank picture on the camera, so `emu.sh qr <png>` can swap one in later
        [ -f /tmp/qrpad.png ] || java -Djava.awt.headless=true -cp "$MT" Pad - /tmp/qrpad.png "$CAM_SIZE" "$CAM_CANVAS_W" "$CAM_CANVAS_H" "$CAM_XOFF" >/dev/null || exit 2
        cam=imagefile:/tmp/qrpad.png
    fi
    # once per container start (restarts keep the identity); fills in whatever was not set
    [ "${IDS_PICKED:-0}" = 1 ] || { pick_ids; IDS_PICKED=1; }
    ipv6_for_modem
    # The bake needs no modem identity, and patching there would commit copies of the emulator's
    # qemu binaries (*.mdmr-orig) into the image's bake layer. Every later start patches them anyway.
    case "$CMD" in bake*) ;; *) patch_imei; patch_sim ;; esac
    adb start-server >/dev/null 2>&1
    # A fresh /data (new container) needs the system overlay set up and one reboot before system
    # changes can be made (ensure_system); do that as soon as adb answers instead of after a full boot.
    local fresh=0
    local -a noenc_args=()
    if noenc; then
        [ -n "${DEVICE_BUILD_DISPLAY:-}" ] || DEVICE_BUILD_DISPLAY=$(sed -n 's/^ro.build.id=//p' "$SYSIMG_DIR/build.prop")
        export DEVICE_BUILD_DISPLAY
        # SPIKE noenc: identity props from the bootconfig (the system_ext init hook sets them), and the
        # per-container RIL libraries (IMEI) bind-mounted from /data/mdm once prep_data put them there
        noenc_args=(-append-userspace-opt "androidboot.mdm.model=$DEVICE_MODEL"
            -append-userspace-opt "androidboot.mdm.maker=$DEVICE_MANUFACTURER"
            -append-userspace-opt "androidboot.mdm.brand=$(tr A-Z a-z <<<"$DEVICE_MANUFACTURER")"
            -append-userspace-opt "androidboot.mdm.display=$DEVICE_BUILD_DISPLAY"
            -append-userspace-opt "androidboot.mdm.ril=${NOENC_RIL:-0}"
            -append-userspace-opt "androidboot.mdm.encrypted=${DEVICE_REPORT_ENCRYPTED:-0}")
    else
        case "$CMD" in bake*|scan) ;; *) [ -z "${SYSTEM_READY:-}" ] && [ ! -e "$ANDROID_AVD_HOME/$AVD.avd/userdata-qemu.img.qcow2" ] && fresh=1 ;; esac
    fi
    log "booting $AVD, back camera $cam, $EMU_CORES cores"
    # Serial: -android-serialno aborts in emulator 37.2 (its own check regex is invalid), so it goes on
    # the kernel command line, which init reads before the emulator's bootconfig.
    setsid nohup emulator -avd "$AVD" -writable-system $window -no-audio -no-boot-anim -cores "$EMU_CORES" \
        -no-snapshot-load -no-snapshot-save -gpu swiftshader_indirect -accel on \
        -camera-back "$cam" -phone-number "${DEVICE_PHONE#+}" -modem-simulator-port "$MODEM_PORT" \
        "${noenc_args[@]}" \
        -qemu -append "androidboot.serialno=$DEVICE_SERIAL" \
        > /tmp/emulator.log 2>&1 < /dev/null &
    if [ "$fresh" = 1 ] && early_overlay; then
        SYSTEM_READY=early
        log "fresh /data: system overlay set up during boot, rebooting once"
        stop_emu
        start_emu
        return
    fi
    if ! wait_boot; then
        tail -20 /tmp/emulator.log
        # the emulator segfaults now and then on CI runners; one more go
        if [ "${EMU_RETRY:-0}" = 0 ]; then
            log "emulator did not boot, retrying once"
            stop_emu
            EMU_RETRY=1 start_emu
            return
        fi
        log "emulator did not boot"
        exit 3
    fi
    root_up
    # A light boot is followed by reset_device's restart, which loses the Wi-Fi MAC and the CA
    # tmpfs anyway, so those (and the scanner install) wait for the boot that stays up.
    if [ "${BOOT_LIGHT:-0}" = 1 ]; then
        log "booted (light: reset follows)"
        return 0
    fi
    install_test_apps
    # before the Wi-Fi toggle in set_wifi_mac, so the network is checked again against the local probe
    no_role_holder
    hide_error_dialogs
    set_local_validation
    set_wifi_mac
    inject_certs
    log "booted"
}

# System changes (adb remount) live in an overlay on /data, which the image does not ship (drop_data).
# On a fresh /data the first remount sets the overlay up and needs one reboot; after that, take
# GoogleSdkSetup (the stub that marks the emulator as set up) out of priv-app. Once per container process; takes effect at reset_device's restart.
ensure_system() {
    [ "${SYSTEM_READY:-}" = 1 ] && return 0
    if [ "${SYSTEM_READY:-}" = early ]; then
        SYSTEM_READY=1
        $A remount >/dev/null 2>&1
    elif SYSTEM_READY=1 && $A remount 2>&1 | grep -qi reboot; then
        log "fresh /data: system overlay set up, rebooting once"
        restart_emu
        $A remount >/dev/null 2>&1
    fi
    $A shell touch /system_ext/.mdmtest-rw >/dev/null 2>&1 && $A shell rm /system_ext/.mdmtest-rw \
        || { log "system is not writable after remount"; exit 3; }
    # GoogleSdkSetup has to leave priv-app entirely (a renamed folder inside priv-app is still scanned).
    $A shell 'mkdir -p /system_ext/mdmtest-disabled; for d in /system_ext/priv-app/GoogleSdkSetup /system_ext/priv-app/GoogleSdkSetup.disabled; do [ -d $d ] && mv $d /system_ext/mdmtest-disabled/; done'
}

# adb remount as soon as adbd and /data are up; 0 = the overlay is set up and waits for a reboot.
# Any other outcome falls back to ensure_system after the full boot.
early_overlay() {
    local out
    timeout 180 $A wait-for-device || return 1
    for _ in $(seq 1 40); do
        $A root >/dev/null 2>&1
        timeout 60 $A wait-for-device >/dev/null 2>&1
        out=$($A remount 2>&1)
        echo "$out" | grep -qi reboot && return 0
        sleep 2
    done
    log "early remount did not set up the overlay: $(echo "$out" | tail -1)"
    return 1
}

# The image ships no /data (see drop_data), so the scanner app and the QrProvisioner helper go in on each boot.
install_test_apps() {
    [ -f "$MT/qrscan.apk" ] || return 0
    if ! $A shell pm list packages "$SCANNER" | grep -q "package:$SCANNER\$"; then
        $A install -r -g "$MT/qrscan.apk" >/dev/null || { log "cannot install the scanner app"; exit 3; }
        log "scanner app installed"
    fi
    # always pushed (4 KB): a baked /data may hold an older one. prov.dex: the same dex under its old
    # name, for callers of "app_process / Prov" (deprecated)
    { $A push "$MT/qr-provisioner.dex" /data/local/tmp/qr-provisioner.dex >/dev/null \
        && $A shell cp /data/local/tmp/qr-provisioner.dex /data/local/tmp/prov.dex; } || { log "cannot push qr-provisioner.dex"; exit 3; }
}

# End of the bake: the image keeps the AVD with verity disabled, but not the emulator's /data disk
# (/data and /metadata). /data is encrypted, so it does not compress (3.5 GB of the 3.75 GB bake layer
# on Android 14). The emulator makes a new one on the next boot, as on a new AVD; ensure_system and
# install_test_apps set it up again.
drop_data() {
    local d="$ANDROID_AVD_HOME/$AVD.avd"
    rm -f "$d"/userdata-qemu.img "$d"/userdata-qemu.img.qcow2 "$d"/encryptionkey.img "$d"/encryptionkey.img.qcow2 \
        "$d"/cache.img "$d"/cache.img.qcow2
    rm -rf "$d"/*.lock "$d"/snapshots "$d"/tmpAdbCmds /tmp/android /tmp/_vendor_* /tmp/*.log
    unset SYSTEM_READY
    log "dropped /data from the AVD: $(du -sh "$d" | cut -f1) left"
}

# CA_CERTS_DIR (default $WORK/ca-certs, e.g. -v ./ca-certs:/work/ca-certs:ro): every *.crt/*.pem/*.cer/*.der in it
# is added to Android's SYSTEM CA store on every boot, so apps that trust only system CAs (no user CA
# opt-in) accept servers signed by it. Android 14+ reads system CAs from the conscrypt APEX, which is
# read-only: the store is copied to a tmpfs with the extra certs and bind-mounted over the APEX
# directory in every mount namespace (zygote, so apps started later see it, and those already running).
# No-op when the folder is absent or holds no certificates. Any failure is fatal.
inject_certs() {
    local dir=${CA_CERTS_DIR:-$WORK/ca-certs} f pem h n=0 stage=/tmp/cacerts-add hashes=""
    [ -d "$dir" ] || return 0
    rm -rf "$stage"; mkdir -p "$stage"
    for f in "$dir"/*; do
        [ -f "$f" ] || continue
        case ${f,,} in *.crt | *.pem | *.cer | *.der) ;; *) continue ;; esac
        pem=$(openssl x509 -in "$f" 2>/dev/null || openssl x509 -inform DER -in "$f" 2>/dev/null) \
            || { log "CA_CERTS_DIR: $f is not an X.509 certificate"; exit 2; }
        h=$(openssl x509 -noout -subject_hash_old <<<"$pem")
        n=$((n + 1))
        echo "$pem" > "$stage/$h-$n"
        hashes="$hashes $h"
    done
    [ "$n" -gt 0 ] || return 0
    $A shell 'rm -rf /data/local/tmp/cacerts-add' >/dev/null 2>&1
    $A push "$stage" /data/local/tmp/cacerts-add >/dev/null 2>&1 || { log "cannot push the trusted certs"; exit 2; }
    $A shell 'sh -s' <<'SH' | tr -d '\r' | while read -r l; do log "trusted certs: $l"; done
set -e
S=/data/local/tmp/cacerts-add; T=/data/local/tmp/cacerts-merged; A=/apex/com.android.conscrypt/cacerts
C=/system/etc/security/cacerts
rm -rf $T; mkdir -p -m 700 $T
# Android 14+ keeps the system CAs in the conscrypt APEX; older images only in /system
if [ -d $A ]; then cp $A/* $T/; else cp $C/* $T/; fi
for f in $S/*; do
    h=${f##*/}; h=${h%%-*}; i=0
    # same subject hash as another cert: next free index (unless it is the same cert)
    while [ -e $T/$h.$i ] && ! cmp -s $f $T/$h.$i; do i=$((i + 1)); done
    cp $f $T/$h.$i
    echo "added $h.$i"
done
mount -t tmpfs tmpfs $C
cp $T/* $C/
chown root:root $C/*; chmod 644 $C/*; chcon u:object_r:system_file:s0 $C/*
rm -rf $T $S
seen=""; ok=0; err=""
for p in 1 $(ls /proc | grep -E '^[0-9]+$'); do
    ns=$(readlink /proc/$p/ns/mnt 2>/dev/null) || continue
    case " $seen " in *" $ns "*) continue ;; esac
    seen="$seen $ns"
    [ -d $A ] || continue
    if e=$(nsenter --mount=/proc/$p/ns/mnt -- mount --bind $C $A 2>&1 </dev/null); then ok=$((ok + 1)); else err=${err:-"pid $p: $e"}; fi
done
echo "$(ls $A | wc -l) system CAs, bound in $ok of $(echo $seen | wc -w) mount namespaces"
[ -z "$err" ] || echo "not bound where the APEX store is absent, e.g. $err"
SH
    # check what an app started now would see: zygote's view of the APEX store
    local z
    z=$($A shell 'pidof zygote64 || pidof zygote' | tr -d '\r' | awk '{print $1}')
    local store=/apex/com.android.conscrypt/cacerts
    $A shell "test -d $store" >/dev/null 2>&1 || store=/system/etc/security/cacerts
    # listed into a variable first: with pipefail, grep -q stopping early fails the pipe (SIGPIPE)
    local listing
    listing=$($A shell "nsenter --mount=/proc/$z/ns/mnt -- ls $store" 2>/dev/null | tr -d '\r')
    for h in $hashes; do
        grep -q "^$h\.[0-9]*$" <<<"$listing" || {
                log "trusted cert $h is not in the system CA store (zygote pid ${z:-none})"
                $A shell "nsenter --mount=/proc/$z/ns/mnt -- grep cacerts /proc/self/mountinfo; ls $store | wc -l" 2>&1 | tr -d '\r' | sed 's/^/  zygote: /'
                exit 2
            }
    done
    log "trusted certs in the system CA store:$hashes"
}

# A full emulator restart. adb reboot after disable-verity can crash the emulator (seen on CI runners).
restart_emu() {
    stop_emu
    start_emu
}

stop_emu() {
    $A shell sync >/dev/null 2>&1
    $A emu kill >/dev/null 2>&1
    sleep 5
    pkill -f qemu-system >/dev/null 2>&1
    sleep 2
}

serve_agent() {
    if [ -f "$WORK/agent.apk" ] && ! pgrep -f "http.server 8099" >/dev/null; then
        (cd "$WORK" && nohup python3 -m http.server 8099 > /tmp/http.log 2>&1 &)
        sleep 2
        log "serving $WORK/agent.apk at http://10.0.2.2:8099/agent.apk"
    fi
}

# Back to "never set up": settings and device policy state deleted, DPC uninstalled.
reset_device() {
    ensure_system
    log "reset to un-set-up"
    rm -f /tmp/device-ready
    # The emulator is killed straight after (no clean shutdown). system_server can still write its
    # in-memory settings back before it dies, so mark the device un-set-up in memory too; then a late
    # write-back keeps device_provisioned=0 instead of forcing a second reset.
    # Stopping the framework first crashed the emulator on CI runners.
    $A shell 'settings put global device_provisioned 0; settings put secure user_setup_complete 0' >/dev/null 2>&1
    $A shell 'rm -f /data/system/users/0/settings_global.xml /data/system/users/0/settings_secure.xml /data/system/users/0/settings_system.xml /data/system/users/0/settings_ssaid.xml /data/system/device_policies.xml /data/system/device_policy_state.xml /data/system/device_owner_2.xml'
    write_ssaid
    patch_guest_imei
    set_build_props
    BOOT_LIGHT=0
    restart_emu
    # system_server can write its in-memory key back while the emulator is killed; one more go
    if ! ssaid_ok; then
        log "SSAID key did not take, writing it again"
        write_ssaid
        restart_emu
        ssaid_ok || log "WARNING: SSAID key still not applied"
    fi
    if [ -n "$DPC" ]; then
        $A shell pm uninstall "${DPC%%/*}" >/dev/null 2>&1
    fi
    case "$CMD" in bake*) ;; *) wait_imei ;; esac
    local p
    p=$($A shell settings get global device_provisioned | tr -d '\r')
    log "device_provisioned=$p"
    if [ "$p" != 0 ]; then
        # the emulator can die mid-reset on CI runners; one more go
        if [ "${RESET_RETRY:-0}" = 0 ]; then
            log "device still marked provisioned, resetting again"
            RESET_RETRY=1 reset_device
            return
        fi
        log "device still marked provisioned (was bake run?)"
        exit 3
    fi
    case "$CMD" in bake*) ;; *) touch /tmp/device-ready ;; esac
}

# Reads the DPC component from a QR json file into DPC, in dumpsys form (package/full.class.Name).
read_dpc() {
    DPC=$(python3 - "$1" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))["android.app.extra.PROVISIONING_DEVICE_ADMIN_COMPONENT_NAME"]
pkg, cls = c.split("/", 1)
print(pkg + "/" + (pkg + cls if cls.startswith(".") else cls))
PY
)
}

owner_ok() {
    $A shell dumpsys device_policy 2>/dev/null | grep -A1 'Device Owner:' | grep -q "admin=ComponentInfo{$DPC}"
}

# Laptop-tested against a real enrolment server: ManagedProvisioning screens, then (once it has left
# the foreground) PROVISION_FINALIZATION, then the DPC's own screens until it leaves the foreground.
# uiautomator writes "&" as "&amp;", so the patterns accept both.
finalize_provisioning() {
    local rounds=${DPC_ROUNDS:-20} r ui b top sent=0 pkg=${DPC%%/*}
    for r in $(seq 1 "$rounds"); do
        top=$($A shell dumpsys activity activities 2>/dev/null | grep -m1 topResumedActivity | grep -oE 'u0 [^ /]+' | cut -c4-)
        case "$top" in
            com.android.settings)
                # the DPC asked for "modify system settings"
                $A shell appops set "$pkg" WRITE_SETTINGS allow
                $A shell input keyevent KEYCODE_BACK
                log "granted $pkg WRITE_SETTINGS"
                sleep 5
                continue ;;
            "$pkg" | com.android.managedprovisioning) ;;
            *)
                if [ "$sent" = 0 ]; then
                    log "finalize provisioning (the Setup Wizard's last step)"
                    $A shell am start -a android.app.action.PROVISION_FINALIZATION >/dev/null 2>&1
                    sent=1
                    sleep 5
                    continue
                fi
                log "DPC setup done (top: ${top:-none})"
                return 0 ;;
        esac
        ui=$(ui_dump)
        if handle_dialogs "$ui"; then sleep 5; continue; fi
        log "${top##*.} screen $r: $(grep -oE 'text="[^"]+"' <<<"$ui" | tr '\n' ' ' | cut -c1-200)"
        $A exec-out screencap -p > "$OUT/final-$r.png" 2>/dev/null
        b=$(grep -oE "text=\"($BUTTONS|$DPC_BUTTONS)\"[^>]*bounds=\"\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]\"" <<<"$ui" | head -1 | grep -oE '\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]')
        if [ -n "$b" ]; then
            set -- $(grep -oE '[0-9]+' <<<"$b")
            $A shell input tap $(( ($1 + $3) / 2 )) $(( ($2 + $4) / 2 ))
            log "tapped $b"
        fi
        sleep 8
    done
    log "provisioning or DPC setup still in front after $rounds rounds"
    return 1
}

# KEEP_RUNNING=1: leave the emulator up after a passing e2e (the DPC can register and receive
# commands); the container then runs until it is stopped.
keep_or_stop() {
    if [ "${KEEP_RUNNING:-0}" = 1 ]; then
        touch /tmp/device-ready
        log "KEEP_RUNNING=1: emulator stays up; docker exec -it <container> adb shell"
        tail -f /tmp/emulator.log
    fi
    stop_emu
}

tap_through() {
    local rounds=$1 r ui b
    for r in $(seq 1 "$rounds"); do
        owner_ok && return 0
        ui=$(ui_dump)
        if handle_dialogs "$ui"; then sleep 5; continue; fi
        log "screen $r: $(grep -oE 'text="[^"]+"' <<<"$ui" | tr '\n' ' ' | cut -c1-200)"
        $A exec-out screencap -p > "$OUT/screen-$r.png" 2>/dev/null
        b=$(grep -oE "text=\"($BUTTONS)\"[^>]*bounds=\"\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]\"" <<<"$ui" | head -1 | grep -oE '\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]')
        if [ -n "$b" ]; then
            set -- $(grep -oE '[0-9]+' <<<"$b")
            $A shell input tap $(( ($1 + $3) / 2 )) $(( ($2 + $4) / 2 ))
            log "tapped $b"
        fi
        sleep 8
    done
    owner_ok
}

report() {
    $A logcat -d > "$OUT/logcat.txt" 2>/dev/null
    grep -E 'ManagedProvisioning' "$OUT/logcat.txt" | grep -iE 'download|checksum|install|success|complete|error|fail' | tail -8 | cut -c1-200
    grep -iE 'GET_PROVISIONING_MODE|onEnabled' "$OUT/logcat.txt" | tail -4 | cut -c1-200
}

# Scan /work/qr.png with the test scanner app (it is on the back camera since boot); the decoded text
# goes to $OUT/decoded.json. $OUT/camera-frame.png is what the camera delivered, for debugging;
# FRAME_LOG=1 also prints it base64-encoded to the log (for CI, where files are hard to reach).
scan_qr() {
    local ok=0
    log "scan with the test scanner app"
    $A shell pm grant $SCANNER android.permission.CAMERA
    $A shell am force-stop $SCANNER
    $A logcat -c
    $A shell am start -n $SCANNER/.ScanActivity >/dev/null
    for _ in $(seq 1 45); do
        sleep 2
        $A logcat -d -s QRSCAN | grep -q RESULT && { ok=1; break; }
    done
    $A logcat -d -s QRSCAN | grep -E 'preview|luma|saved' | tail -6 | cut -c1-200
    $A shell "cat /data/data/$SCANNER/files/frame.png > /data/local/tmp/frame.png" 2>/dev/null
    $A exec-out cat /data/local/tmp/frame.png > "$OUT/camera-frame.png" 2>/dev/null
    if [ "${FRAME_LOG:-0}" = 1 ] && [ -s "$OUT/camera-frame.png" ]; then
        echo "-----BEGIN CAMERA FRAME-----"
        base64 -w 0 "$OUT/camera-frame.png"
        echo
        echo "-----END CAMERA FRAME-----"
    fi
    if [ "$ok" != 1 ]; then
        log "scanner did not decode the QR at CAM_SIZE=$CAM_SIZE in 90 s (camera picture: $OUT/camera-frame.png)"
        return 1
    fi
    # files/qr.txt first; if it is gone, the logcat RESULT line. The activity can be recreated (seen on
    # Android 16 right after boot) and its onCreate deletes the qr.txt the first one wrote.
    $A exec-out "cat /data/data/$SCANNER/files/qr.txt 2>/dev/null" > "$OUT/decoded.json"
    if [ ! -s "$OUT/decoded.json" ]; then
        $A logcat -d -s QRSCAN | tr -d '\r' | sed -n 's/.*RESULT://p' | tail -1 | base64 -d > "$OUT/decoded.json" 2>/dev/null
        [ -s "$OUT/decoded.json" ] || { log "scanner reported a result but neither qr.txt nor the RESULT line could be read"; return 1; }
        log "decoded text taken from the logcat RESULT line"
    fi
    $A push "$OUT/decoded.json" /data/local/tmp/qr.json >/dev/null
    $A shell am force-stop $SCANNER
    log "decoded $(wc -c < "$OUT/decoded.json") bytes"
}

# scan_qr at each size in CAM_SIZES until one decodes; the emulator restarts to load the new picture.
scan_qr_sizes() {
    local n=0 size
    for size in $CAM_SIZES; do
        n=$((n + 1))
        if [ "$n" -gt 1 ]; then
            log "retrying with CAM_SIZE=$size"
            CAM_SIZE=$size
            restart_emu
        fi
        scan_qr && return 0
    done
    fail "scanner did not decode the QR at any of CAM_SIZES=\"$CAM_SIZES\" (camera picture: $OUT/camera-frame.png)"
}

# Scan only: boot with /work/qr.png on the camera, decode it, compare with /work/qr.json if present.
cmd_scan() {
    [ -f "$WORK/qr.png" ] || { log "need $WORK/qr.png"; exit 2; }
    mkdir -p "$OUT"
    boot_ready 0
    scan_qr_sizes
    check_decoded
    log "PASS: QR decoded"
    stop_emu
}

check_decoded() {
    [ -f "$WORK/qr.json" ] || return 0
    python3 - "$WORK/qr.json" "$OUT/decoded.json" <<'PY' || fail "decoded QR text differs from qr.json"
import json, sys
a, b = (json.load(open(p)) for p in sys.argv[1:3])
sys.exit(0 if a == b else 1)
PY
    log "decoded text matches qr.json"
}

# ---- SPIKE noenc: unencrypted /data baked into the image, one boot per container start ----
# Dockerfile.noenc patched the system image (overlay system.img.qcow2): /data unencrypted, identity
# props unset in build.prop and set from the bootconfig by an init hook in system_ext, which also
# bind-mounts /data/mdm/ril2.so + rilm.so over the vendor RIL libraries when androidboot.mdm.ril=1.
NOENC_DATA=$ANDROID_AVD_HOME/$AVD.avd/userdata-baked.qcow2
noenc() { [ -f "$MT/noenc/noenc_patch.py" ]; }

# Per container, before the only boot: the baked /data unpacked to the emulator's userdata image, with
# this container's SSAID key and IMEI-patched RIL libraries written into it offline (debugfs).
prep_data() {
    local d=$ANDROID_AVD_HOME/$AVD.avd QI=$EMU_DIR/qemu-img t=/tmp/noenc s out
    s=$(date +%s%3N)
    rm -rf "$t" "$d"/userdata-qemu.img.qcow2 "$d"/*.lock
    mkdir -p "$t"
    $QI convert -O raw "$NOENC_DATA" "$d/userdata-qemu.img" || { log "cannot unpack the baked /data"; exit 3; }
    # an empty overlay as the emulator expects; with /data present it keeps the patched system overlay
    $QI create -q -f qcow2 -o backing_file=userdata-qemu.img,backing_fmt=raw "$d/userdata-qemu.img.qcow2"
    # Android 16's vendor has no RIL library with a built-in IMEI (the modem's, patched in qemu, is used)
    local ril=0
    if [ -f "$MT/ril-orig/rilm.so" ]; then
        ril=1
        out="ril2: $(python3 "$MT/noenc/ril_imei.py" "$MT/ril-orig/ril2.so" "$t/ril2.so" "$DEVICE_IMEI") rilm: $(python3 "$MT/noenc/ril_imei.py" "$MT/ril-orig/rilm.so" "$t/rilm.so" "$DEVICE_IMEI")" \
            || { log "RIL IMEI patch failed"; exit 2; }
    else
        out="none in this image (modem IMEI)"
    fi
    printf 'u:object_r:vendor_file:s0\0' > "$t/ctx_vendor"
    printf 'u:object_r:system_data_file:s0\0' > "$t/ctx_sys"
    cat > "$t/ssaid.xml" <<EOF
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<settings version="-1">
<setting id="0" name="userkey" value="$DEVICE_SSAID_KEY" package="android" defaultValue="$DEVICE_SSAID_KEY" defaultSysSet="false" />
</settings>
EOF
    local x=/system/users/0/settings_ssaid.xml
    cat > "$t/cmds" <<EOF
rm $x
write $t/ssaid.xml $x
sif $x mode 0100600
sif $x uid 1000
sif $x gid 1000
ea_set -f $t/ctx_sys $x security.selinux
EOF
    [ "$ril" = 1 ] && cat >> "$t/cmds" <<EOF
rm /mdm/ril2.so
rm /mdm/rilm.so
write $t/ril2.so /mdm/ril2.so
write $t/rilm.so /mdm/rilm.so
sif /mdm/ril2.so mode 0100644
sif /mdm/rilm.so mode 0100644
ea_set -f $t/ctx_vendor /mdm/ril2.so security.selinux
ea_set -f $t/ctx_vendor /mdm/rilm.so security.selinux
EOF
    debugfs -w -f "$t/cmds" "$d/userdata-qemu.img" > "$t/debugfs.log" 2>&1
    debugfs -R "cat $x" "$d/userdata-qemu.img" 2>/dev/null | grep -q "$DEVICE_SSAID_KEY" \
        && { [ "$ril" = 0 ] || debugfs -R "stat /mdm/rilm.so" "$d/userdata-qemu.img" 2>/dev/null | grep -q 'vendor_file'; } \
        || { cat "$t/debugfs.log"; log "offline /data edit failed"; exit 3; }
    NOENC_RIL=$ril
    log "per-container /data ready in $(( $(date +%s%3N) - s )) ms (IMEI in RIL libs: $out)"
}

# One-off bake (needs KVM): first boot on a fresh /data, test apps in, GoogleSdkSetup disabled, settings
# reset to "never set up", second boot to check, clean power-off, /data kept as one compact qcow2.
cmd_bake_noenc() {
    local d=$ANDROID_AVD_HOME/$AVD.avd QI=$EMU_DIR/qemu-img p f
    rm -f "$d"/userdata-qemu.img* "$d"/encryptionkey.img* "$d"/cache.img* "$NOENC_DATA"
    NOENC_RIL=0
    # The emulator rebuilds every disk overlay (system.img.qcow2 too) when it creates a new /data. Let it
    # create the AVD's disks, stop it within 2 s (the guest has not written them yet), then put the
    # patched system overlay back: with /data present it keeps it.
    setsid nohup emulator -avd "$AVD" -writable-system -no-window -no-audio -no-snapshot-load -no-snapshot-save \
        -gpu swiftshader_indirect -accel on > /tmp/emulator-init.log 2>&1 < /dev/null &
    for _ in $(seq 1 60); do [ -f "$d/userdata-qemu.img.qcow2" ] && [ -f "$d/system.img.qcow2" ] && break; sleep 0.5; done
    sleep 2
    pkill -f '[q]emu-system'; sleep 2
    cp "$d/system.img.qcow2.noenc" "$d/system.img.qcow2"
    log "AVD disks made; data overlays: $(du -ch "$d"/userdata-qemu.img.qcow2 "$d"/encryptionkey.img.qcow2 | tail -1 | cut -f1)"
    start_emu
    $A shell pm disable com.google.android.googlesdksetup || { log "cannot disable GoogleSdkSetup"; exit 3; }
    $A shell mkdir -p /data/mdm
    $A shell 'rm -f /data/system/users/0/settings_global.xml /data/system/users/0/settings_secure.xml /data/system/users/0/settings_system.xml /data/system/users/0/settings_ssaid.xml /data/system/device_policies.xml /data/system/device_policy_state.xml /data/system/device_owner_2.xml; sync'
    stop_emu
    start_emu
    p=$($A shell settings get global device_provisioned | tr -d '\r')
    log "after reset: device_provisioned=$p crypto=$($A shell getprop ro.crypto.state | tr -d '\r') model=$($A shell getprop ro.product.model | tr -d '\r')"
    [ "$p" = 0 ] || { log "device still marked provisioned"; exit 3; }
    # the baked /data must hold the AndroidWifi network, or provisioning stops at its network picker
    wait_wifi
    $A shell cmd wifi list-networks | grep -q AndroidWifi || { log "no AndroidWifi network to bake in"; exit 3; }
    $A shell sync
    $A shell reboot -p >/dev/null 2>&1
    for _ in $(seq 1 60); do pgrep -f '[q]emu-system' >/dev/null || break; sleep 1; done
    pkill -f '[q]emu-system'; sleep 1
    # Android powers off without unmounting /data cleanly: replay its journal now, or the replay at the
    # next mount would undo prep_data's offline edits to the same blocks (settings_ssaid.xml)
    $QI convert -O raw "$d/userdata-qemu.img.qcow2" /tmp/userdata.raw || { log "cannot read /data"; exit 3; }
    e2fsck -fy /tmp/userdata.raw > /tmp/e2fsck.out 2>&1
    [ $? -le 1 ] || { cat /tmp/e2fsck.out; log "e2fsck failed on the baked /data"; exit 3; }
    log "baked /data checked: $(tail -1 /tmp/e2fsck.out)"
    $QI convert -O qcow2 /tmp/userdata.raw "$NOENC_DATA" || { log "cannot keep /data"; exit 3; }
    rm -f /tmp/userdata.raw /tmp/e2fsck.out "$d"/userdata-qemu.img "$d"/userdata-qemu.img.qcow2
    rm -rf "$d"/*.lock "$d"/snapshots "$d"/tmpAdbCmds /tmp/android /tmp/_vendor_* /tmp/*.log
    log "bake-noenc done: /data $(du -h "$NOENC_DATA" | cut -f1) in $NOENC_DATA; docker commit this container"
}

noenc_ready() { noenc && [ -f "$NOENC_DATA" ]; }

# A booted, never-set-up device with this container's identity. noenc: unpack the baked /data and boot
# once; otherwise the light boot + reset_device (remount, identity, restart) as before.
# $1 = 0: no reset / IMEI wait (scan only needs the camera).
boot_ready() {
    if ! noenc_ready; then
        [ "${1:-1}" = 0 ] && { start_emu; return; }
        BOOT_LIGHT=1
        start_emu
        serve_agent
        reset_device
        return
    fi
    BOOT_LIGHT=0
    pick_ids
    IDS_PICKED=1
    prep_data
    start_emu
    serve_agent
    [ "${1:-1}" = 0 ] && return
    local p
    p=$($A shell settings get global device_provisioned | tr -d '\r')
    log "device_provisioned=$p crypto=$($A shell getprop ro.crypto.state | tr -d '\r')"
    [ "$p" = 0 ] || { log "device marked provisioned"; exit 3; }
    ssaid_ok || log "WARNING: SSAID key not the one written"
    wait_imei
    wait_wifi
    touch /tmp/device-ready
}

# Provisioning shows its network picker while Wi-Fi is still coming up (seen in CI 2 s after boot), or
# when Wi-Fi is up but not validated ("Connected / No internet access", seen in CI after the MAC change):
# ready means AndroidWifi connected and validated (against the local probe, see set_local_validation).
wait_wifi() {
    local i
    for ((i = 1; i <= 90; i++)); do
        if $A shell dumpsys connectivity 2>/dev/null | grep "WIFI CONNECTED" | grep -q IS_VALIDATED; then
            log "Wi-Fi validated after $i s"
            return 0
        fi
        # a /data without the saved AndroidWifi network (seen once after a bake) never connects by itself
        if [ "$i" = 3 ] && ! $A shell cmd wifi list-networks 2>/dev/null | grep -q AndroidWifi; then
            log "no saved AndroidWifi network: adding it"
            $A shell cmd wifi connect-network AndroidWifi open >/dev/null 2>&1
        fi
        if (( i % 20 == 0 )); then
            log "Wi-Fi not validated after $i s, asking it to connect again"
            $A shell 'svc wifi enable; cmd wifi connect-network AndroidWifi open' >/dev/null 2>&1
        fi
        sleep 1
    done
    log "Wi-Fi not validated after 90 s: $($A shell cmd wifi status 2>/dev/null | tr -d '\r' | head -2 | tr '\n' ' ')"
    exit 3
}

cmd_bake() {
    start_emu
    log "disable verity"
    $A disable-verity
    restart_emu
    # proves the remount and system changes work; a container start repeats them on its fresh /data
    reset_device
    stop_emu
    drop_data
    log "bake done: docker commit this container"
}

# Boot, reset with the chosen identity and check what Android and the modem report.
# Telephony is asked as root: "service call iphonesubinfo" 1 = IMEI, 8 = IMSI (Android 14; other
# transaction numbers are tried for the IMSI if 8 does not answer).
cmd_ids() {
    mkdir -p "$OUT"
    boot_ready
    sleep 15
    local ok=0 serial mac sim imei imsi at_imei display model maker
    sub() { $A shell service call iphonesubinfo "$1" s16 root 2>/dev/null | grep -oE "'[^']*'" | tr -d "'.[:space:]"; }
    serial=$($A shell getprop ro.serialno | tr -d '\r')
    display=$($A shell getprop ro.build.display.id | tr -d '\r')
    model=$($A shell getprop ro.product.model | tr -d '\r')
    maker=$($A shell getprop ro.product.manufacturer | tr -d '\r')
    mac=$($A shell cat /sys/class/net/wlan0/address | tr -d '\r')
    sim=$($A shell content query --uri content://telephony/siminfo --projection icc_id:number 2>/dev/null | tr -d '\r')
    imei=$(sub 1)
    imsi=$(sub 8)
    # The transaction number is Android 14's; if another version moved getSubscriberId, find it.
    if [ "$imsi" != "$DEVICE_IMSI" ]; then
        local c
        for c in $(seq 2 30); do
            [ "$(sub "$c")" = "$DEVICE_IMSI" ] && { imsi=$DEVICE_IMSI; log "IMSI answered by iphonesubinfo $c"; break; }
        done
    fi
    at_imei=$(python3 - "$MODEM_PORT" <<'PY2' 2>&1
import socket, sys, time
s = socket.create_connection(("::1", int(sys.argv[1])), timeout=5)
s.sendall(b"AT+CGSN\r")
time.sleep(2)
s.settimeout(2)
buf = b""
try:
    while True:
        d = s.recv(4096)
        if not d:
            break
        buf += d
except Exception:
    pass
print(buf.decode(errors="replace").split()[0] if buf.split() else "")
PY2
)
    $A shell getprop > "$OUT/getprop.txt" 2>&1
    $A logcat -d > "$OUT/logcat.txt" 2>&1
    log "Android reports: serial=$serial display=$display model=$model manufacturer=$maker wifi_mac=$mac imei=$imei (modem: $at_imei) imsi=$imsi sim: $sim"
    check() { if [ "$2" = 1 ]; then log "$1 OK"; else log "$1 NOT applied"; ok=1; fi; }
    check serial "$([ "$serial" = "$DEVICE_SERIAL" ] && echo 1)"
    check wifi_mac "$([ "$mac" = "$DEVICE_WIFI_MAC" ] && echo 1)"
    check build_display "$([ "$display" = "$DEVICE_BUILD_DISPLAY" ] && [ ${#display} -le "$ID_MAX" ] && echo 1)"
    check model "$([ "$model" = "$DEVICE_MODEL" ] && echo 1)"
    check manufacturer "$([ "$maker" = "$DEVICE_MANUFACTURER" ] && echo 1)"
    check imei "$([ "$imei" = "$DEVICE_IMEI" ] && echo 1)"
    check imsi "$([ "$imsi" = "$DEVICE_IMSI" ] && echo 1)"
    check iccid "$(grep -q "icc_id=$DEVICE_ICCID" <<<"$sim" && echo 1)"
    check phone "$(grep -q "number=+\?${DEVICE_PHONE#+}" <<<"$sim" && echo 1)"
    check ssaid_key "$(ssaid_ok && echo 1)"
    stop_emu
    return $ok
}

# QR after boot: docker exec <c> /opt/mdmtest/emu.sh qr <png> [scan]. Puts the QR on the running
# emulator's back camera (it re-reads the picture each time the camera opens), then writes
# /tmp/qr-loaded. With "scan", the test scanner also decodes it (decoded text in $OUT/decoded.json).
cmd_qr() {
    local png=${1:-} mode=${2:-}
    [ -f "$png" ] || { log "usage: emu.sh qr <png> [scan]  (a file inside the container, e.g. /work/qr2.png)"; exit 2; }
    pgrep -f "camera-back imagefile:/tmp/qrpad.png" >/dev/null \
        || { log "no emulator with the swappable camera: start the container with 'start' first"; exit 2; }
    rm -f /tmp/qr-loaded
    java -Djava.awt.headless=true -cp "$MT" Pad "$png" /tmp/qrpad.new.png "$CAM_SIZE" "$CAM_CANVAS_W" "$CAM_CANVAS_H" "$CAM_XOFF" >/dev/null || exit 2
    mv -f /tmp/qrpad.new.png /tmp/qrpad.png
    touch /tmp/qr-loaded
    log "QR $png on the back camera (CAM_SIZE=$CAM_SIZE); /tmp/qr-loaded written"
    if [ "$mode" = scan ]; then
        mkdir -p "$OUT"
        scan_qr || exit 1
        cat "$OUT/decoded.json"; echo
    fi
}

cmd_e2e() {
    [ -f "$WORK/qr.png" ] || { log "need $WORK/qr.png"; exit 2; }
    mkdir -p "$OUT"
    [ -f "$WORK/qr.json" ] && read_dpc "$WORK/qr.json"
    boot_ready
    scan_qr_sizes
    check_decoded
    read_dpc "$OUT/decoded.json"
    log "provision, expecting Device Owner $DPC"
    $A logcat -c
    local prov
    prov=$($A shell "PROV_ALLOW_OFFLINE=${PROV_ALLOW_OFFLINE:-0} CLASSPATH=/data/local/tmp/qr-provisioner.dex app_process / QrProvisioner /data/local/tmp/qr.json" | tr -d '\r')
    log "provisioning intent: ${prov#*result=}"
    grep -q 'result=0' <<<"$prov" || fail "provisioning intent refused"
    sleep 10
    tap_through 10 || fail "$DPC is not Device Owner"
    if [ "${FINALIZE:-1}" = 1 ]; then finalize_provisioning || fail "DPC setup did not finish"; fi
    report
    log "PASS: $DPC is Device Owner"
    keep_or_stop
}

CMD=${1:-e2e}
case "$CMD" in
    bake) cmd_bake ;;
    e2e) cmd_e2e ;;
    scan) cmd_scan ;;
    ids) cmd_ids ;;
    bake-noenc) cmd_bake_noenc ;;
    qr) cmd_qr "${2:-}" "${3:-}" ;;
    start)
        # main: light boot + reset_device (IMEI, build props, restart); noenc: the one boot with the baked /data
        boot_ready
        dialog_watch
        log "running and ready after ${SECONDS} s (/tmp/device-ready); docker exec -it <container> adb shell"
        tail -f /tmp/emulator.log
        ;;
    *) echo "usage: emu.sh bake|bake-noenc|e2e|scan|start|ids|qr <png> [scan]"; exit 2 ;;
esac
