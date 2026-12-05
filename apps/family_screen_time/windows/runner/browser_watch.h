// What a child does in a browser on Windows, measured without reading the
// pages: while a browser is in front, whether it plays sound (a video, most
// likely). Every 15 seconds, and when the browser is left, a sample goes to
// the monitor, which classes it (see browser_activity.dart), as Android's
// BrowserWatch.kt does.
//
// Unlike Android, Windows tells which app plays: each app's audio sessions
// (on every speaker or headset) and their level. So only the browser's own
// sound counts as its video, whether it began before it came in front or
// not; the sound of other apps (music) is counted apart. A video played
// without sound is not seen. Scrolling is not measured on Windows (it
// would take watching the mouse): the samples say none.
#ifndef RUNNER_BROWSER_WATCH_H_
#define RUNNER_BROWSER_WATCH_H_

#include <windows.h>

#include <cstdint>
#include <functional>
#include <set>
#include <string>

// One stretch in a browser: times in milliseconds since the epoch.
struct BrowserSampleData {
  std::string package;
  int64_t start = 0;
  int64_t end = 0;
  int64_t media_ms = 0;
  int64_t other_media_ms = 0;
};

class BrowserWatch {
 public:
  // [window] gets WM_TIMER [timer] each second while a browser is in front:
  // pass it to Tick. [send] takes a sample; [media] is told at once when
  // the browser in front begins or stops playing.
  BrowserWatch(HWND window, UINT_PTR timer,
               std::function<void(const BrowserSampleData&)> send,
               std::function<void(const std::string&, bool)> media);

  // The app in front changed (empty: none, the screen off or locked).
  void Foreground(const std::string& app);

  // Each second, while a browser is in front.
  void Tick();

  // Whether [app] is a browser: a program registered as one with Windows
  // (Chrome, Edge, Firefox, Brave, Opera, Vivaldi…).
  bool IsBrowser(const std::string& app);

 private:
  void CheckMedia();
  void Flush();
  void Reset();

  HWND window_;
  UINT_PTR timer_;
  std::function<void(const BrowserSampleData&)> send_;
  std::function<void(const std::string&, bool)> media_;

  std::set<std::string> browsers_;
  ULONGLONG browsers_at_ = 0;

  // The browser in front, while one is.
  std::string current_;
  ULONGLONG sample_start_ = 0;
  int64_t media_ms_ = 0;
  int64_t other_media_ms_ = 0;

  // At the last check: whether the browser, or another app, played (with
  // a short hold, so a quiet moment of a video does not end it).
  bool playing_ = false;
  bool other_playing_ = false;
  ULONGLONG heard_at_ = 0;
  ULONGLONG other_heard_at_ = 0;
  ULONGLONG last_check_ = 0;
};

#endif  // RUNNER_BROWSER_WATCH_H_
