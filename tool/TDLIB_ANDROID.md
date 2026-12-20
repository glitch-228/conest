# Android TDLib developer build

`build_tdlib_android.py` builds the TDLib JSON library for Android arm64. It does not package or activate the library in the app. Existing app workflows remain unchanged.

The helper checks out TDLib 1.8.69 at `4c6377aa7386c39217878a9a56d581922ad37ca4`, verifies the SHA-256 of the official OpenSSL 3.5.10 source archive, and uses Android NDK `28.2.13676358`. It uses the upstream Android build helper with API 24 and static C++ and OpenSSL libraries. The source and dependency notices accompany the output.

On a trusted Linux x64 build host, install Python 3.11 with `tarfile.data_filter`, Git, Java, Perl, Make, Ninja, gperf, CMake, and host OpenSSL and zlib development packages. Install Android SDK platform 34, CMake 3.22.1, and the pinned NDK. Choose a new output directory whose parent exists:

```sh
python3 tool/build_tdlib_android.py --sdk "$ANDROID_HOME" /path/to/new-output
```

The upstream script requires SDK and temporary paths without spaces or shell metacharacters. The helper validates the arm64 ELF type, required C exports, system dependencies, and 16 KiB load-segment alignment before writing `libtdjson.so`, a digest and source manifest, and notices. If output creation fails, inspect the incomplete directory before removing it. Do not copy an output without its manifest and notices.

These static checks do not establish device runtime compatibility, account behavior, or packaging compatibility. Other Android ABIs require separate builds and validation. Integrating the library into an APK is a separate step.

References: [TDLib Android build instructions](https://github.com/tdlib/td/blob/master/example/android/README.md), [OpenSSL releases](https://openssl-library.org/source/), and [Android NDK r28 changes](https://github.com/android/ndk/wiki/Changelog-r28). The source pins do not attest the build host or compiler.
