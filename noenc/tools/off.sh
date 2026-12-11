# off.sh: stop the emulator (clean power-off first, then kill)
adb shell sync >/dev/null 2>&1
adb shell reboot -p >/dev/null 2>&1
for i in $(seq 1 30); do pgrep -f qemu-system >/dev/null || break; sleep 1; done
pkill -f "[q]emu-system"; sleep 1
true
