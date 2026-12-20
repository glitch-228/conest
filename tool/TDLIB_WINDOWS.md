# Windows TDLib developer build

The Windows Telegram client uses the TDLib JSON C API. The application looks for `tdjson.dll` beside its executable. Existing debug and release workflows do not build or package it yet.

`build_tdlib_windows.py` builds TDLib 1.8.69 from commit `4c6377aa7386c39217878a9a56d581922ad37ca4`. It also checks out vcpkg at `c3867e714dd3a51c272826eea77267876517ed99`, the revision in the upstream TDLib Windows build instructions. The helper uses fresh temporary checkouts, x64 MSVC Release, static OpenSSL and zlib with the dynamic MSVC runtime, and no vcpkg binary cache.

On an x64 Windows build host install Python 3.11 or newer, Git, CMake and Visual Studio 2022 with its Desktop development with C++ workload and Windows SDK. The first run downloads source and dependencies. From the repository root choose a **new** output directory:

```powershell
python tool/build_tdlib_windows.py C:\build\conest-tdlib
```

The parent directory must exist and the output path must not exist. The helper checks the source commits, builds `tdjson`, checks for an x64 DLL and invokes its synchronous version and commit options in an isolated subprocess using restricted Windows DLL search paths. It writes the DLL, a source, installed-port versions and SHA-256 manifest, and TDLib and dependency copyright notices to the output directory. If publication fails partway, inspect the incomplete directory before removing it. Do not copy an output without its manifest and notices.

Copy `tdjson.dll` beside the Windows app executable only as part of a separately reviewed packaging step. The app still needs its existing Telegram API configuration. The C++ runtime must be available on the target system. A successful no-login probe does not establish sign-in, session persistence or account behavior. Android packaging remains separate.

Upstream references: [TDLib build instructions](https://tdlib.github.io/td/build.html), [TDLib C# Windows prerequisites](https://github.com/tdlib/td/blob/master/example/csharp/README.md), and [synchronous getOption](https://core.telegram.org/tdlib/docs/classtd_1_1td__api_1_1get_option.html). The source pins and notices do not attest a compiler or an operator-provided host.
