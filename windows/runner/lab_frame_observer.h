#ifndef RUNNER_LAB_FRAME_OBSERVER_H_
#define RUNNER_LAB_FRAME_OBSERVER_H_

#include <cstddef>
#include <cstdio>

// Only fixed categories leave this observer: never paths, IDs, logs or pixels.
struct LabFrameState {
  bool session_known;
  bool session_zero;
  bool top_visible;
  bool child_visible;
  bool minimized;
  bool top_nonempty;
  bool child_nonempty;
};

enum class LabFrameEvent { kCreated, kTick, kNativeCallback };

class LabFrameObserver {
 public:
  explicit LabFrameObserver(bool enabled) : enabled_(enabled) {}

  bool Format(LabFrameEvent event, const LabFrameState& state, char* output,
              std::size_t capacity) {
    if (!enabled_ || count_ >= 8) return false;
    const char* label = event == LabFrameEvent::kCreated
                            ? "created"
                            : event == LabFrameEvent::kTick ? "tick" : "native_callback";
    if (event == LabFrameEvent::kNativeCallback) native_callback_ = true;
    const char* session = !state.session_known
                              ? "unknown"
                              : state.session_zero ? "zero" : "nonzero";
    const auto flag = [](bool value) { return value ? "true" : "false"; };
    const int written = std::snprintf(
        output, capacity,
        "{\"kind\":\"conest_native_frame_observer_v1\",\"event\":\"%s\","
        "\"session\":\"%s\",\"topVisible\":%s,"
        "\"childVisible\":%s,\"minimized\":%s,\"topNonempty\":%s,"
        "\"childNonempty\":%s,\"nativeCallback\":%s}\n",
        label, session, flag(state.top_visible), flag(state.child_visible),
        flag(state.minimized), flag(state.top_nonempty),
        flag(state.child_nonempty), flag(native_callback_));
    if (written < 0 || static_cast<std::size_t>(written) >= capacity) return false;
    ++count_;
    return true;
  }

 private:
  bool enabled_;
  bool native_callback_ = false;
  unsigned count_ = 0;
};

#endif  // RUNNER_LAB_FRAME_OBSERVER_H_
