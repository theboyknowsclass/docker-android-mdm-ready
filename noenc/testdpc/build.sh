#!/bin/bash
# build.sh <out dir>: test DPC (agent.apk) + qr.json + qr.png for an e2e run. Runs inside an mdm image.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); out=$1; t=/tmp/testdpc
rm -rf $t; mkdir -p $t/obj $t/dex $t/res "$out"
AJ=/opt/android/platforms/android-34/android.jar
BT=$(ls -d /opt/android/build-tools/* | sort -V | tail -1)
$BT/aapt2 compile --dir "$here/res" -o $t/res.zip
$BT/aapt2 link -o $t/unsigned.apk -I $AJ --manifest "$here/AndroidManifest.xml" $t/res.zip
javac --release 11 -nowarn -cp $AJ -d $t/obj $(find "$here/src" -name '*.java')
$BT/d8 --lib $AJ --min-api 30 --output $t/dex $(find $t/obj -name '*.class')
(cd $t/dex && jar uMf ../unsigned.apk classes.dex)
$BT/zipalign -f 4 $t/unsigned.apk $t/aligned.apk
keytool -genkeypair -keystore $t/k.jks -storepass android -keypass android -alias dpc -keyalg RSA -keysize 2048 \
    -validity 10000 -dname CN=testdpc >/dev/null 2>&1
$BT/apksigner sign --ks $t/k.jks --ks-pass pass:android --out "$out/agent.apk" $t/aligned.apk
sum=$(python3 -c "import base64,hashlib,sys;print(base64.urlsafe_b64encode(hashlib.sha256(open(sys.argv[1],'rb').read()).digest()).decode().rstrip('='))" "$out/agent.apk")
cat > "$out/qr.json" <<EOF
{
  "android.app.extra.PROVISIONING_DEVICE_ADMIN_COMPONENT_NAME": "com.example.dpc/.AdminReceiver",
  "android.app.extra.PROVISIONING_DEVICE_ADMIN_PACKAGE_DOWNLOAD_LOCATION": "http://10.0.2.2:8099/agent.apk",
  "android.app.extra.PROVISIONING_DEVICE_ADMIN_PACKAGE_CHECKSUM": "$sum",
  "android.app.extra.PROVISIONING_LEAVE_ALL_SYSTEM_APPS_ENABLED": true
}
EOF
mkdir -p $t/q; javac -nowarn -cp /opt/mdmtest/zxing-qr.jar -d $t/q "$here/QrGen.java"
java -Djava.awt.headless=true -cp /opt/mdmtest/zxing-qr.jar:$t/q QrGen "$out/qr.json" "$out/qr.png"
ls -la "$out"
