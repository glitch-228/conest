#include "wake_trace.h"

#include <powrprof.h>
#include <powerbase.h>
#include <sddl.h>
#include <shlobj.h>

#include <cstdio>
#include <string>

namespace {
HANDLE OpenWakeTraceFile() {
#ifdef CONEST_WAKE_SMOKE_TARGET
  WCHAR root[MAX_PATH]{};
  const DWORD n = GetEnvironmentVariableW(L"CONEST_WAKE_SMOKE_ROOT", root, MAX_PATH);
  if (!n || n >= MAX_PATH) return INVALID_HANDLE_VALUE;
  std::wstring path(root);
#else
  PWSTR folder = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_DONT_VERIFY,
                                  nullptr, &folder))) {
    return INVALID_HANDLE_VALUE;
  }
  std::wstring path(folder);
  CoTaskMemFree(folder);
#endif
  if (path.size() < 3 || path[1] != L':' || path[2] != L'\\' ||
      !((path[0] >= L'A' && path[0] <= L'Z') ||
        (path[0] >= L'a' && path[0] <= L'z'))) {
    return INVALID_HANDLE_VALUE;
  }
  const auto drive = path.substr(0, 3);
  DWORD flags = 0;
  if (GetDriveTypeW(drive.c_str()) != DRIVE_FIXED ||
      !GetVolumeInformationW(drive.c_str(), nullptr, 0, nullptr, nullptr,
                             &flags, nullptr, 0) ||
      !(flags & FILE_PERSISTENT_ACLS)) {
    return INVALID_HANDLE_VALUE;
  }
  // Check every existing path component before creation. Refuse ambiguous
  // or extended syntax. This is a local diagnostic, not a filesystem sandbox.
  if (path.size() <= 3 || path.size() > MAX_PATH - 64 ||
      path.find_first_of(L"/:", 3) != std::wstring::npos) {
    return INVALID_HANDLE_VALUE;
  }
  for (size_t start = 3; ; ) {
    const auto end = path.find(L'\\', start);
    const auto part = path.substr(start, end - start);
    if (part.empty() || part.back() == L'.' || part.back() == L' ') {
      return INVALID_HANDLE_VALUE;
    }
    const DWORD attributes = GetFileAttributesW(path.substr(0, end).c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES ||
        !(attributes & FILE_ATTRIBUTE_DIRECTORY) ||
        (attributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
      return INVALID_HANDLE_VALUE;
    }
    if (end == std::wstring::npos) break;
    start = end + 1;
  }
  GUID id{};
  WCHAR name[40]{};
  if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id, name, 40)) {
    return INVALID_HANDLE_VALUE;
  }
  path += L"\\Conest-wake-";
  path += name;
  path += L".txt";
  // A protected DACL granting only OWNER RIGHTS. Never inherit ACLs or
  // overwrite a preexisting file, including after an interrupted run.
  SECURITY_ATTRIBUTES security{sizeof(SECURITY_ATTRIBUTES), nullptr, FALSE};
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          L"D:P(A;;FA;;;OW)", SDDL_REVISION_1, &security.lpSecurityDescriptor,
          nullptr)) {
    return INVALID_HANDLE_VALUE;
  }
  HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                            &security, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
  LocalFree(security.lpSecurityDescriptor);
  return file;
}
}  // namespace

WakeTrace* WakeTrace::Start() {
  // Process-lifetime, at most one fixed-size block. Power notification
  // teardown has no documented callback drain guarantee. Keep this storage
  // valid through process exit even if unregister fails or races shutdown.
  auto* trace = new WakeTrace();
  if (!QueueUserWorkItem(Register, trace, WT_EXECUTEDEFAULT)) {
    delete trace;
    return nullptr;
  }
  return trace;
}

DWORD WINAPI WakeTrace::Register(void* context) {
  auto* trace = static_cast<WakeTrace*>(context);
  DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS params{Power, trace};
  HPOWERNOTIFY handle = nullptr;
  if (PowerRegisterSuspendResumeNotification(DEVICE_NOTIFY_CALLBACK, &params,
                                             &handle) == ERROR_SUCCESS) {
    trace->registration_ = handle;
    if (trace->stopped_ || trace->started_) Unregister(context);
  }
  return 0;
}

DWORD WINAPI WakeTrace::Unregister(void* context) {
  auto* trace = static_cast<WakeTrace*>(context);
  auto handle = trace->registration_.exchange(nullptr);
  if (handle) PowerUnregisterSuspendResumeNotification(handle);
  return 0;
}

void WakeTrace::Stop() {
  if (!stopped_.exchange(true) && registration_) {
    QueueUserWorkItem(Unregister, this, WT_EXECUTEDEFAULT);
  }
}

ULONG CALLBACK WakeTrace::Power(void* context, ULONG type, void*) {
  auto* trace = static_cast<WakeTrace*>(context);
  if ((type == PBT_APMRESUMEAUTOMATIC || type == PBT_APMRESUMESUSPEND) &&
      !trace->stopped_ && !trace->started_.exchange(true)) {
    trace->posted_ = PostThreadMessageW(trace->thread_, kPing, 0, 0) != FALSE;
    QueueUserWorkItem(Snapshot, context, WT_EXECUTELONGFUNCTION);
  }
  return ERROR_SUCCESS;
}

#ifdef CONEST_WAKE_SMOKE_TARGET
void WakeTrace::SyntheticResume() {
  Power(this, PBT_APMRESUMEAUTOMATIC, nullptr);
}
#endif

bool WakeTrace::Pump(Visibility visible) {
  if (!started_ || stopped_ || pump_.exchange(true)) return false;
  visible_ = visible;
  return true;
}

void WakeTrace::Dart(bool frame) {
  if (!pump_ || stopped_) return;
  if (frame) {
    frame_ = true;
  } else {
    dart_ = true;
  }
}

void WakeTrace::Record(HANDLE file) const {
  static constexpr const char* phases[] = {"idle", "dispatch", "resize",
      "focus", "tray", "menu", "show", "plugins"};
  static constexpr const char* visibility[] = {"unknown", "hidden",
      "minimized", "visible"};
  char text[128]{};
  const int count = sprintf_s(text,
      "wake=1 posted=%d pump=%d visible=%s dart=%d frame=%d phase=%s\r\n",
      posted_.load() ? 1 : 0, pump_.load() ? 1 : 0,
      visibility[static_cast<int>(visible_.load())], dart_.load() ? 1 : 0,
      frame_.load() ? 1 : 0, phases[static_cast<int>(phase_.load())]);
  DWORD written = 0;
  if (count > 0 && WriteFile(file, text, static_cast<DWORD>(count), &written,
                              nullptr) && written == static_cast<DWORD>(count)) {
    FlushFileBuffers(file);
  }
}

DWORD WINAPI WakeTrace::Snapshot(void* context) {
  auto* trace = static_cast<WakeTrace*>(context);
  if (!trace->stopped_) {
    HANDLE file = OpenWakeTraceFile();
    if (file != INVALID_HANDLE_VALUE) {
      trace->Record(file);
      Sleep(5000);
      if (!trace->stopped_) trace->Record(file);
      CloseHandle(file);
    }
  }
  return Unregister(context);
}
