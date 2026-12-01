# Android native DNS bootstrap correction

- Worktree `/tmp/conest-android-context-fix`; branch `agent/android-context-bootstrap`.
- Base integration `ca744f460cc5eb0549b1fdb69833750ea9ebe5b2` (build 326).
- Lane: careful local lifecycle correction; no wire, vault or transport policy change.

## Evidence and design

Fresh lab run 20261201T132538Z preserved ndk-context-0.1.1 panic at conest_iroh_start_v2 (private crash SHA256 9a3efa8197eeb9c759590d98ffd60fdb40ae2b709866969414065889a040c91f). The process survived and produced its invite later. Locked iroh-dns 1.0.3 catches that panic and falls back to Google DNS, so this is not evidence of an app-fatal crash and does not prove the cause of the three-minute invite wait. Conest never initialized ndk-context; Dart dlopen does not initialize it. The Java load previously appeared only on voice-audio startup. Iroh 1.0.3 was already introduced in 2c97886; this is not a new dependency bump. A known last-working APK exercising this exact startup path is not yet available.

Install the JVM plus Application Context synchronously from Application.onCreate, before any activity/receiver/service Flutter engine. Retain one JNI global reference until process exit; OnceLock ensures one initialization, not an Activity-local reference or JNI_OnLoad reserved pointer. Declare ACCESS_NETWORK_STATE directly for Android's active-network DNS query. Native code still loads through the same packaged library. Missing-library installations retain existing fallback through LinkageError handling; JNI initialization failures remain visible. No timer, polling, vault migration, protocol/capability or routing change.

Validation: actual packaged Android cold starts must create invites with nonempty Iroh endpoint and no new native panic; repeat with existing data and exercise headless process start after the first launch. CI must compile the Android-only JNI module and execute an x86_64 emulator startup smoke, rather than only testing desktop cfg paths. Physical checks wait for Luna's gate/device handover and use only dev.conest.conest.debug. No local builds. Before every push, preserve a private bundle and verify base/final restoration in throwaway bare repo; journal SHA256 and exact publication/CI actions.

Known pitfalls 1–20: no inbound sends/sealing/leases/routes/queues/limit changes; no timers; the one process-lifetime global application reference is required by ndk-context's JNI contract (not controller/vault state); one-time initialization cannot recur; fixed-size reference only; old state retained, no parsing in widgets; tests use bounded startup waits. Group behavior unchanged because this is process bootstrap. Lab check needed: cold activity, second process start with existing data, headless startup, and three-device gate after a runnable build.

## Progress

- Confirmed source/dependency path and fresh incident; continuing gate untouched. Application/JNI initialization implemented; qualification scripts/CI follow. No local build/device command or publication yet.

- Qualification observes `nativeIrohStarted` from the actual registered Iroh adapter's non-null status; an invite endpoint derived from identity keys alone is insufficient. Debug report adds that boolean only. Emulator smoke fails on fresh native panic, missing context-installation log for the current PID, missing native-start status, deadline report, or missing signed invite. It repeats a cold process with persisted identity, then starts the private service headlessly. No raw invite/identity/logcat content is printed by the smoke script.
- Checked Android Application lifecycle documentation (https://developer.android.com/reference/android/app/Application): onCreate precedes activity/service/receiver creation, excluding providers. No Conest provider starts native networking. Locked jni 0.22.4 APIs/Global reference contract read from local crate sources and official docs; Rust Android code will be compiled in CI, not locally.

- Emulator CI is capped at 60 minutes and first builds an unadvertised negative APK with only the Application manifest hook removed. The smoke must fail specifically with a fresh native panic, not any arbitrary error. It then installs the corrected APK (same native library build) and requires both cold starts plus headless restore to pass. Negative APK is temporary, never uploaded. This supplies a real Android missing-context sabotage without adding runtime switches or weakening production initialization.

- Qualification at feb2d8b: Rust CI 46659100627 success; full debug 46659126360 had every existing job green (including ARM64 native-backed APK). Emulator x86_64 negative/corrected APKs compiled, but neither runtime control ran: emulator runner splits script lines, so its multiline `if` failed parsing before invoking smoke. This is a qualification harness defect, not an observed native correction failure. Moved sequence into one `bash tool/android_bootstrap_ci.sh` process. No native change required.
