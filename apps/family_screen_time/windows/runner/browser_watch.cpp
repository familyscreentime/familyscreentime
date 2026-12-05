#include "browser_watch.h"

// clang-format off
#include <windows.h>
#include <mmdeviceapi.h>
#include <audiopolicy.h>
#include <endpointvolume.h>
#include <shellapi.h>
// clang-format on

#include <algorithm>
#include <chrono>
#include <iterator>
#include <utility>

#include "app_info.h"
#include "ipc.h"

namespace {

// A sample every 15 seconds, as on Android.
constexpr ULONGLONG kSampleMs = 15000;
constexpr ULONGLONG kMinSampleMs = 1000;
constexpr UINT kTickMs = 1000;

// The browsers registered with Windows, looked up again now and then.
constexpr ULONGLONG kBrowsersTtlMs = 10 * 60 * 1000;

// Sound below this level (0 to 1) is silence.
constexpr float kAudible = 0.0005f;

// A pause in the sound shorter than this does not end what plays (a quiet
// moment of a video).
constexpr ULONGLONG kHoldMs = 4000;

int64_t NowEpochMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

// The program of a registered browser's "shell\open\command": its first
// argument.
std::wstring CommandProgram(const std::wstring& command) {
  int count = 0;
  LPWSTR* args = ::CommandLineToArgvW(command.c_str(), &count);
  std::wstring program;
  if (args && count > 0) program = args[0];
  if (args) ::LocalFree(args);
  return program;
}

// Adds the browsers registered under [root]\[key] (StartMenuInternet).
void AddRegisteredBrowsers(HKEY root, const wchar_t* key,
                           std::set<std::string>& out) {
  HKEY clients = nullptr;
  if (::RegOpenKeyExW(root, key, 0, KEY_READ, &clients) != ERROR_SUCCESS) {
    return;
  }
  wchar_t name[256];
  for (DWORD i = 0;; i++) {
    DWORD length = static_cast<DWORD>(std::size(name));
    if (::RegEnumKeyExW(clients, i, name, &length, nullptr, nullptr, nullptr,
                        nullptr) != ERROR_SUCCESS) {
      break;
    }
    std::wstring sub = std::wstring(name) + L"\\shell\\open\\command";
    wchar_t value[1024];
    DWORD size = sizeof(value);
    if (::RegGetValueW(clients, sub.c_str(), nullptr,
                       RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ, nullptr, value,
                       &size) != ERROR_SUCCESS) {
      continue;
    }
    std::string id = AppIdOfPath(CommandProgram(value));
    if (!id.empty()) out.insert(id);
  }
  ::RegCloseKey(clients);
}

struct Heard {
  bool app = false;
  bool other = false;
};

// Whether [app], and any other app, plays sound now: their audio sessions
// on every active output (speakers, headset…), with their level.
Heard Listen(const std::string& app) {
  Heard heard;
  IMMDeviceEnumerator* devices = nullptr;
  if (FAILED(::CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&devices)))) {
    return heard;
  }
  IMMDeviceCollection* outputs = nullptr;
  if (SUCCEEDED(devices->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE,
                                            &outputs))) {
    UINT count = 0;
    outputs->GetCount(&count);
    for (UINT d = 0; d < count; d++) {
      IMMDevice* device = nullptr;
      if (FAILED(outputs->Item(d, &device))) continue;
      IAudioSessionManager2* manager = nullptr;
      IAudioSessionEnumerator* sessions = nullptr;
      if (SUCCEEDED(device->Activate(__uuidof(IAudioSessionManager2),
                                     CLSCTX_ALL, nullptr,
                                     reinterpret_cast<void**>(&manager))) &&
          SUCCEEDED(manager->GetSessionEnumerator(&sessions))) {
        int n = 0;
        sessions->GetCount(&n);
        for (int s = 0; s < n; s++) {
          IAudioSessionControl* control = nullptr;
          if (FAILED(sessions->GetSession(s, &control))) continue;
          AudioSessionState state = AudioSessionStateInactive;
          IAudioSessionControl2* control2 = nullptr;
          IAudioMeterInformation* meter = nullptr;
          float peak = 0.0f;
          DWORD pid = 0;
          if (SUCCEEDED(control->GetState(&state)) &&
              state == AudioSessionStateActive &&
              SUCCEEDED(control->QueryInterface(IID_PPV_ARGS(&control2))) &&
              control2->IsSystemSoundsSession() != S_OK &&
              SUCCEEDED(control2->GetProcessId(&pid)) && pid != 0 &&
              SUCCEEDED(control->QueryInterface(IID_PPV_ARGS(&meter))) &&
              SUCCEEDED(meter->GetPeakValue(&peak)) && peak > kAudible) {
            // A Chromium browser plays from its audio process: the same
            // program, so the same app.
            if (AppIdOfPath(ProcessPath(pid)) == app) {
              heard.app = true;
            } else {
              heard.other = true;
            }
          }
          if (meter) meter->Release();
          if (control2) control2->Release();
          control->Release();
        }
      }
      if (sessions) sessions->Release();
      if (manager) manager->Release();
      device->Release();
    }
    outputs->Release();
  }
  devices->Release();
  return heard;
}

}  // namespace

BrowserWatch::BrowserWatch(HWND window, UINT_PTR timer,
                           std::function<void(const BrowserSampleData&)> send,
                           std::function<void(const std::string&, bool)> media)
    : window_(window),
      timer_(timer),
      send_(std::move(send)),
      media_(std::move(media)) {}

bool BrowserWatch::IsBrowser(const std::string& app) {
  if (app.empty()) return false;
  ULONGLONG now = ::GetTickCount64();
  if (browsers_at_ == 0 || now - browsers_at_ >= kBrowsersTtlMs) {
    browsers_at_ = now;
    // The usual ones, should one not be registered.
    browsers_ = {"chrome.exe", "msedge.exe", "firefox.exe", "brave.exe",
                 "opera.exe", "vivaldi.exe"};
    AddRegisteredBrowsers(HKEY_LOCAL_MACHINE,
                          L"SOFTWARE\\Clients\\StartMenuInternet", browsers_);
    AddRegisteredBrowsers(HKEY_LOCAL_MACHINE,
                          L"SOFTWARE\\WOW6432Node\\Clients\\StartMenuInternet",
                          browsers_);
    AddRegisteredBrowsers(HKEY_CURRENT_USER,
                          L"SOFTWARE\\Clients\\StartMenuInternet", browsers_);
    // Internet Explorer's entry opens Edge nowadays; this app is no browser.
    browsers_.erase("iexplore.exe");
    browsers_.erase(kSelfAppId);
  }
  return browsers_.count(app) > 0;
}

void BrowserWatch::Foreground(const std::string& app) {
  std::string browser = IsBrowser(app) ? app : std::string();
  if (browser == current_) return;
  if (!current_.empty()) {
    Flush();
    // Left while playing: no longer the video in front.
    if (playing_) media_(current_, false);
    ::KillTimer(window_, timer_);
  }
  current_ = browser;
  playing_ = false;
  other_playing_ = false;
  if (current_.empty()) return;
  Reset();
  last_check_ = ::GetTickCount64();
  heard_at_ = 0;
  other_heard_at_ = 0;
  // First listened to in a second, once the monitor knows the browser is in
  // front (it takes "playing" only for the app in front).
  ::SetTimer(window_, timer_, kTickMs, nullptr);
}

void BrowserWatch::Tick() {
  if (current_.empty()) {
    ::KillTimer(window_, timer_);
    return;
  }
  CheckMedia();
  if (::GetTickCount64() - sample_start_ >= kSampleMs) Flush();
}

void BrowserWatch::CheckMedia() {
  ULONGLONG now = ::GetTickCount64();
  ULONGLONG elapsed = now - last_check_;
  last_check_ = now;
  if (playing_) media_ms_ += static_cast<int64_t>(elapsed);
  if (other_playing_) other_media_ms_ += static_cast<int64_t>(elapsed);

  Heard heard = Listen(current_);
  if (heard.app) heard_at_ = now;
  if (heard.other) other_heard_at_ = now;
  bool before = playing_;
  playing_ = heard_at_ != 0 && now - heard_at_ < kHoldMs;
  other_playing_ = other_heard_at_ != 0 && now - other_heard_at_ < kHoldMs;
  if (playing_ != before) media_(current_, playing_);
}

void BrowserWatch::Flush() {
  if (current_.empty()) return;
  CheckMedia();
  ULONGLONG length = ::GetTickCount64() - sample_start_;
  if (length >= kMinSampleMs) {
    BrowserSampleData sample;
    sample.package = current_;
    sample.end = NowEpochMs();
    sample.start = sample.end - static_cast<int64_t>(length);
    sample.media_ms = (std::min)(media_ms_, static_cast<int64_t>(length));
    sample.other_media_ms =
        (std::min)(other_media_ms_, static_cast<int64_t>(length));
    send_(sample);
  }
  Reset();
}

void BrowserWatch::Reset() {
  sample_start_ = ::GetTickCount64();
  media_ms_ = 0;
  other_media_ms_ = 0;
}
