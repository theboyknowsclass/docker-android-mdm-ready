# boot.sh "<extra emulator args>": boot mdmtest headless, print boot time; leaves it running
A=adb
s=$(date +%s%3N)
setsid nohup emulator -avd mdmtest -no-window -no-audio -no-boot-anim -no-snapshot-load -no-snapshot-save \
  -gpu swiftshader_indirect -accel on -cores 4 "$@" > /tmp/emu.log 2>&1 < /dev/null &
timeout 200 $A wait-for-device || { echo "never online"; tail -30 /tmp/emu.log; exit 1; }
for i in $(seq 1 400); do [ "$($A shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 0.5; done
echo "boot_completed after $(( $(date +%s%3N) - s ))ms"
$A root >/dev/null 2>&1; for i in $(seq 1 30); do [ "$($A shell id -u 2>/dev/null | tr -d '\r')" = 0 ] && break; sleep 0.5; done
