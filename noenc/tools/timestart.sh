#!/bin/bash
# timestart.sh <image> <label> <run>: time docker run -> /tmp/device-ready, then check the identity
export MSYS_NO_PATHCONV=1
img=$1; label=$2; run=$3; base=D:/Repos/mdm-ready-spike/noenc/timing
c=mdm-noenc-run
docker rm -f $c >/dev/null 2>&1
SERIAL=4242${run}FDSPIKE0; IMEI=35123456789012${run}; SSAID=$(printf 'ab%062d' $run); MODEL="Spike Phone $run"
s=$(date +%s%3N)
docker run -d --name $c --device /dev/kvm --cap-add NET_ADMIN --sysctl net.ipv6.conf.all.disable_ipv6=0 \
  -e DEVICE_SERIAL=$SERIAL -e DEVICE_IMEI=$IMEI -e DEVICE_SSAID_KEY=$SSAID -e "DEVICE_MODEL=$MODEL" -e DEVICE_MANUFACTURER=Acme \
  $img start >/dev/null
r=timeout
for i in $(seq 1 600); do
  docker exec $c test -f /tmp/device-ready 2>/dev/null && { r=$(( $(date +%s%3N) - s )); break; }
  docker inspect -f '{{.State.Running}}' $c | grep -q true || { r=exited; break; }
  sleep 0.25
done
A="docker exec $c adb -s emulator-5554 shell"
ids="serial=$($A getprop ro.serialno | tr -d '\r') model=$($A getprop ro.product.model | tr -d '\r') maker=$($A getprop ro.product.manufacturer | tr -d '\r') brand=$($A getprop ro.product.brand | tr -d '\r') display=$($A getprop ro.build.display.id | tr -d '\r') imei=$($A service call iphonesubinfo 1 s16 root 2>/dev/null | grep -oE "'[^']*'" | tr -d "'.[:space:]") crypto=$($A getprop ro.crypto.state | tr -d '\r') provisioned=$($A settings get global device_provisioned | tr -d '\r')"
ssaid=$($A "abx2xml /data/system/users/0/settings_ssaid.xml - 2>/dev/null || cat /data/system/users/0/settings_ssaid.xml" | grep -io "userkey\" value=\"[0-9A-F]*" | head -1)
want="serial=$SERIAL model=$MODEL maker=Acme brand=acme imei=$IMEI ssaid=${SSAID^^}"
echo "$label run$run ready_ms=$r"
echo "  want: $want"
echo "  got:  $ids ssaid=${ssaid##*\"}"
docker logs $c 2>&1 | grep -E '^\[[0-9:]{8}\]' > "$base/$label-$run.log"
[ "${KEEP:-0}" = 1 ] || docker rm -f $c >/dev/null
