# Opt-in Android debug TDLib staging

This separate debug-only staging path accepts the reviewed artifact from run 50663851900. It does not alter ordinary debug or release builds and does not change Telegram API configuration. The stage script checks the exact archive and every member before creating a new output directory.

For a trusted isolated build, stage the verified artifact in the app build directory, then opt in when building the arm64-only debug APK:

```sh
mkdir -p build/app
python3 tool/stage_tdlib_android_debug.py /path/to/android-50663851900.zip build/app/tdlibDebugStage
CONEST_TDLIB_DEBUG=1 CON_ANDROID_TARGETS=arm64-v8a flutter build apk --debug --target-platform android-arm64
```

Gradle checks the stage inventory and digests before using the debug-only JNI and notice sources. Remove an old stage only after inspecting it; the stage script will not replace one. The reviewed binary and its TDLib, OpenSSL and Android NDK notices are pinned to this specific artifact. Updating the artifact requires a separate review and updated pins.

After building, run `tool/check_tdlib_android_debug_apk.py` with the SDK root, an independently approved debug signer digest, the reviewed ZIP and the APK. It checks the package, signer, TDLib ABI inventory, notices, the packaged library against the source or pinned NDK strip output, and its ELF exports, dependencies and alignment. The checker is static and does not prove that the app or library runs on a device.

`tool/tdlib_android_smoke.c` and `tool/check_tdlib_android_smoke.py` are a separate no-login probe for a disposable hosted ARM64 emulator. A reviewed harness must compile the probe with the pinned NDK, use only the already-checked APK library, enforce a deadline, and pass the two option responses to the checker. The probe creates no TDLib client or account. It checks library loading and version/commit responses, not application startup or sign-in. Emulator availability and this runtime path remain to be verified.
