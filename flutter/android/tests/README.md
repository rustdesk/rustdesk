# Touchpad input regression test

Run from the repository root with a JDK, Kotlin compiler, Android SDK
(platform 35 and build-tools on PATH), and an Android device connected to ADB.
Attach a touchpad that Android reports as supporting `SOURCE_TOUCHPAD`.
The test builds Android motion events directly and needs no remote session.
The two-finger scroll case requires Android 15 or newer to construct a classified event.

```sh
(
sdk_jar="$ANDROID_HOME/platforms/android-35/android.jar"
src=flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb
out="$(mktemp -d)"
kotlinc -classpath "$sdk_jar" -Xno-param-assertions -Xno-call-assertions \
  -d "$out/normalizers.jar" "$src/TouchpadHover.kt" "$src/TouchpadPress.kt"
javac --release 8 -cp "$sdk_jar:$out/normalizers.jar" -d "$out" \
  flutter/android/tests/TouchpadRegression.java
d8 --lib "$sdk_jar" --min-api 23 --output "$out/touchpad-regression.zip" \
  "$out/normalizers.jar" "$out/TouchpadRegression.class"
adb push "$out/touchpad-regression.zip" /data/local/tmp/rustdesk-touchpad-regression.zip
adb shell chmod 444 /data/local/tmp/rustdesk-touchpad-regression.zip
status=0
adb shell CLASSPATH=/data/local/tmp/rustdesk-touchpad-regression.zip \
  app_process /system/bin TouchpadRegression || status=$?
adb shell rm /data/local/tmp/rustdesk-touchpad-regression.zip || true
exit "$status"
)
```
