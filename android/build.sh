#!/bin/sh
# Build the Ferðabeinir app without Gradle: aapt2 (manifest only) -> javac -> d8 -> zipalign -> apksigner.
# The signing key is project/android/keys/ferdabeinir.jks (keep it: updates must be signed with the same key).
set -e
cd "$(dirname "$0")"
SDK=${ANDROID_HOME:-$HOME/Android/Sdk}
BT=$SDK/build-tools/37.0.0
JAR=$SDK/platforms/android-37.0/android.jar
rm -rf build && mkdir -p build/classes build/dex
$BT/aapt2 link -o build/base.apk -I $JAR --manifest AndroidManifest.xml
javac --release 11 -classpath $JAR -Xlint:-options -d build/classes $(find src -name '*.java')
$BT/d8 --release --lib $JAR --min-api 33 --output build/dex $(find build/classes -name '*.class')
cp build/base.apk build/unsigned.apk
(cd build/dex && zip -q ../unsigned.apk classes.dex)
$BT/zipalign -f -p 4 build/unsigned.apk build/aligned.apk
if [ ! -f keys/ferdabeinir.jks ]; then
  mkdir -p keys; chmod 700 keys
  head -c 24 /dev/urandom | base64 | tr -d '/+=' > keys/storepass; chmod 600 keys/storepass
  keytool -genkeypair -keystore keys/ferdabeinir.jks -storepass "$(cat keys/storepass)" -alias fb \
    -keyalg EC -groupname secp256r1 -validity 10000 -dname "CN=Ferdabeinir" >/dev/null 2>&1
fi
$BT/apksigner sign --ks keys/ferdabeinir.jks --ks-pass file:keys/storepass --ks-key-alias fb \
  --out build/Ferdabeinir.apk build/aligned.apk
$BT/apksigner verify build/Ferdabeinir.apk && ls -la build/Ferdabeinir.apk
