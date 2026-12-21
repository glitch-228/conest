// CI control only. Keep the runner source intact and intercept its calls at
// the Win32 boundary. No desktop, HWND creation or Flutter engine is needed.
#include "win32_window.h"
#include <dwmapi.h>
#include <cstdio>

namespace {
int calls = 0;
HWND target = nullptr;
HWND Focus(HWND window) {
  ++calls;
  target = window;
  return nullptr;
}
HWND Parent(HWND, HWND) { return nullptr; }
BOOL Rect(HWND, LPRECT area) {
  *area = {0, 0, 800, 600};
  return TRUE;
}
BOOL Move(HWND, int, int, int, int, BOOL) { return TRUE; }
BOOL Unregister(LPCWSTR, HINSTANCE) { return TRUE; }
}  // namespace

#define SetFocus Focus
#define SetParent Parent
#define GetClientRect Rect
#define MoveWindow Move
#undef UnregisterClass
#define UnregisterClass Unregister
#include "subject.cpp"

class Probe : public Win32Window {
 public:
  bool Check(WORD state, WORD minimized, HWND expected) {
    calls = 0;
    target = nullptr;
    auto result = MessageHandler(nullptr, WM_ACTIVATE,
                                 MAKEWPARAM(state, minimized), 0);
    return result == 0 && calls == (expected ? 1 : 0) && target == expected;
  }
};

int main() {
  Probe window;
  auto child = reinterpret_cast<HWND>(&window);
  if (!window.Check(WA_ACTIVE, 0, nullptr)) return 1;
  window.SetChildContent(child);
  if (calls != 1 || target != child) return 2;
  if (!window.Check(WA_ACTIVE, 0, child) ||
      !window.Check(WA_CLICKACTIVE, 0, child)) return 3;
  HWND unexpected = BASELINE ? child : nullptr;
  if (!window.Check(WA_INACTIVE, 0, unexpected) ||
      !window.Check(WA_INACTIVE, 1, unexpected) ||
      !window.Check(WA_ACTIVE, 1, unexpected) ||
      !window.Check(WA_CLICKACTIVE, 1, unexpected)) return 4;
  if (!window.Check(WA_ACTIVE, 0, child)) return 5;
  std::puts(BASELINE ? "BASELINE: reproduced four inappropriate focus calls"
                     : "PATCHED: four suppressed, ordinary activation retained");
  return 0;
}
