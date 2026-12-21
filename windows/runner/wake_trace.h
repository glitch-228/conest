#ifndef RUNNER_WAKE_TRACE_H_
#define RUNNER_WAKE_TRACE_H_

#include <windows.h>
#include <atomic>

// One diagnostic per explicitly requested process. Only the UI thread touches
// the HWND, engine and messenger. The independent power callback has none.
class WakeTrace {
 public:
  enum class Phase { idle, dispatch, resize, focus, tray, menu, show, plugins };
  enum class Visibility { unknown, hidden, minimized, visible };
  static constexpr UINT kPing = WM_APP + 23;

  class Step {
   public:
    Step(WakeTrace* trace, Phase phase) : trace_(trace) {
      if (trace_) previous_ = trace_->phase_.exchange(phase);
    }
    ~Step() {
      if (trace_) trace_->phase_ = previous_;
    }

   private:
    WakeTrace* trace_;
    Phase previous_ = Phase::idle;
  };

  static WakeTrace* Start();
  void Stop();
  bool Pump(Visibility visible);
  void Dart(bool frame);

#ifdef CONEST_WAKE_SMOKE_TARGET
  void SyntheticResume();
#endif

 private:
  WakeTrace() = default;
  static DWORD WINAPI Register(void* context);
  static DWORD WINAPI Unregister(void* context);
  static DWORD WINAPI Snapshot(void* context);
  static ULONG CALLBACK Power(void* context, ULONG type, void* setting);
  void Record(HANDLE file) const;

  const DWORD thread_ = GetCurrentThreadId();
  std::atomic<HPOWERNOTIFY> registration_{nullptr};
  std::atomic<bool> stopped_{false};
  std::atomic<bool> started_{false};
  std::atomic<bool> posted_{false};
  std::atomic<bool> pump_{false};
  std::atomic<bool> dart_{false};
  std::atomic<bool> frame_{false};
  std::atomic<Visibility> visible_{Visibility::unknown};
  std::atomic<Phase> phase_{Phase::idle};
};

#endif  // RUNNER_WAKE_TRACE_H_
