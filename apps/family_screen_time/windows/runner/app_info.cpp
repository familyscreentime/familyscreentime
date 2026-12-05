#include "app_info.h"

// clang-format off
#include <windows.h>
#include <winternl.h>
#include <appmodel.h>
#include <propsys.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <tlhelp32.h>
#include <wincodec.h>
// clang-format on

#include <algorithm>
#include <cctype>
#include <cwctype>
#include <fstream>
#include <iterator>
#include <sstream>
#include <vector>

#include "ipc.h"

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int length = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                     static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        out.data(), length);
  return out;
}

std::string Utf8(const std::wstring& utf16) {
  if (utf16.empty()) return std::string();
  int length = ::WideCharToMultiByte(CP_UTF8, 0, utf16.data(),
                                     static_cast<int>(utf16.size()), nullptr, 0,
                                     nullptr, nullptr);
  if (length <= 0) return std::string();
  std::string out(static_cast<size_t>(length), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, utf16.data(),
                        static_cast<int>(utf16.size()), out.data(), length,
                        nullptr, nullptr);
  return out;
}

namespace {

std::wstring Lower(std::wstring s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(std::towlower(c)); });
  return s;
}

bool EndsWith(const std::wstring& s, const std::wstring& end) {
  return s.size() >= end.size() &&
         s.compare(s.size() - end.size(), end.size(), end) == 0;
}

std::wstring FileName(const std::wstring& path) {
  size_t slash = path.find_last_of(L"\\/");
  return slash == std::wstring::npos ? path : path.substr(slash + 1);
}

std::wstring Stem(const std::wstring& path) {
  std::wstring name = FileName(path);
  size_t dot = name.find_last_of(L'.');
  return dot == std::wstring::npos ? name : name.substr(0, dot);
}

std::wstring KnownFolder(REFKNOWNFOLDERID id) {
  PWSTR path = nullptr;
  std::wstring out;
  if (SUCCEEDED(::SHGetKnownFolderPath(id, 0, nullptr, &path))) out = path;
  ::CoTaskMemFree(path);
  return out;
}

// The file of the known apps: one per line, "id\tpath\tlabel", in UTF-8.
std::wstring KnownAppsFile() {
  std::wstring dir = KnownFolder(FOLDERID_LocalAppData);
  if (dir.empty()) return std::wstring();
  dir += L"\\FamilyScreenTime";
  ::CreateDirectoryW(dir.c_str(), nullptr);
  return dir + L"\\apps.tsv";
}

void SaveKnownApps(const std::map<std::string, KnownApp>& apps) {
  std::wstring file = KnownAppsFile();
  if (file.empty()) return;
  std::wstring temp = file + L".new";
  {
    std::ofstream out(temp, std::ios::binary | std::ios::trunc);
    if (!out) return;
    for (const auto& [id, app] : apps) {
      out << id << '\t' << Utf8(app.path) << '\t' << Utf8(app.label) << '\n';
    }
  }
  ::MoveFileExW(temp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING);
}

// The command line of process [pid] (Windows 8.1 and later), or an empty
// string.
std::wstring ProcessCommandLine(DWORD pid) {
  using Query = LONG(NTAPI*)(HANDLE, PROCESSINFOCLASS, PVOID, ULONG, PULONG);
  static Query query = reinterpret_cast<Query>(::GetProcAddress(
      ::GetModuleHandleW(L"ntdll.dll"), "NtQueryInformationProcess"));
  if (!query) return std::wstring();
  HANDLE process =
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return std::wstring();
  // ProcessCommandLineInformation.
  const auto kCommandLine = static_cast<PROCESSINFOCLASS>(60);
  std::wstring line;
  ULONG size = 0;
  query(process, kCommandLine, nullptr, 0, &size);
  if (size >= sizeof(UNICODE_STRING) && size < (1u << 20)) {
    std::vector<BYTE> buffer(size);
    if (query(process, kCommandLine, buffer.data(), size, &size) >= 0) {
      auto* text = reinterpret_cast<UNICODE_STRING*>(buffer.data());
      if (text->Buffer && text->Length > 0) {
        line.assign(text->Buffer, text->Length / sizeof(wchar_t));
      }
    }
  }
  ::CloseHandle(process);
  return line;
}

// [name] as an app id part: lower case, letters, digits, '.', '_', '-'.
std::string IdPart(const std::wstring& name) {
  std::string out;
  for (wchar_t c : Lower(name)) {
    if ((c >= L'a' && c <= L'z') || (c >= L'0' && c <= L'9') || c == L'.' ||
        c == L'_' || c == L'-') {
      out += static_cast<char>(c);
    } else if (!out.empty() && out.back() != '-') {
      out += '-';
    }
  }
  while (!out.empty() && out.back() == '-') out.pop_back();
  return out;
}

// [stem] without a trailing version ("geogebra-5.2.1" is "geogebra"), so
// that the app stays the same across versions.
std::wstring WithoutVersion(std::wstring stem) {
  for (size_t i = 1; i + 1 < stem.size(); i++) {
    if ((stem[i] == L'-' || stem[i] == L'_' || stem[i] == L' ') &&
        std::iswdigit(stem[i + 1])) {
      return stem.substr(0, i);
    }
  }
  return stem;
}

}  // namespace

JavaApp JavaAppOf(const std::wstring& command_line) {
  JavaApp app;
  std::wstring lower = Lower(command_line);
  // Minecraft, from any launcher (Mojang's, CurseForge, Prism...) and with
  // any mod loader (Forge, NeoForge, Fabric, Quilt): its own arguments.
  for (const wchar_t* mark :
       {L"net.minecraft.", L"-dminecraft.launcher", L"--accesstoken",
        L"--assetindex"}) {
    if (lower.find(mark) != std::wstring::npos) {
      app.key = "minecraft";
      app.label = L"Minecraft";
      return app;
    }
  }
  int count = 0;
  LPWSTR* args = ::CommandLineToArgvW(command_line.c_str(), &count);
  if (!args) return app;
  // The options followed by a value.
  static const wchar_t* kWithValue[] = {
      L"-cp", L"-classpath", L"--class-path", L"-p", L"--module-path",
      L"--upgrade-module-path", L"--add-modules", L"--add-opens",
      L"--add-exports", L"--add-reads", L"--patch-module",
      L"--limit-modules"};
  for (int i = 1; i < count; i++) {
    std::wstring arg = args[i];
    if (arg == L"-jar" && i + 1 < count) {
      std::wstring jar = Stem(args[i + 1]);
      std::wstring name = WithoutVersion(jar);
      app.key = IdPart(name);
      app.label = name;
      break;
    }
    if ((arg == L"-m" || arg == L"--module") && i + 1 < count) {
      // module/main.Class, or just the module.
      std::wstring target = args[i + 1];
      size_t slash = target.find(L'/');
      std::wstring main =
          slash == std::wstring::npos ? target : target.substr(slash + 1);
      size_t dot = main.find_last_of(L'.');
      app.key = IdPart(main);
      app.label = dot == std::wstring::npos ? main : main.substr(dot + 1);
      break;
    }
    if (std::find_if(std::begin(kWithValue), std::end(kWithValue),
                     [&](const wchar_t* o) { return arg == o; }) !=
        std::end(kWithValue)) {
      i++;
      continue;
    }
    if (arg.empty() || arg[0] == L'-' || arg[0] == L'@') continue;
    // The main class: what the program runs.
    size_t dot = arg.find_last_of(L'.');
    app.key = IdPart(arg);
    app.label = dot == std::wstring::npos ? arg : arg.substr(dot + 1);
    break;
  }
  ::LocalFree(args);
  if (app.key.empty()) app.label.clear();
  return app;
}

namespace {

// What is known of processes, by process id, for a short while: a
// window's process is asked for often.
struct CachedProcess {
  std::wstring path;
  std::string id;
  std::wstring label;
  ULONGLONG at;
};
std::map<DWORD, CachedProcess>& ProcessCache() {
  static std::map<DWORD, CachedProcess> cache;
  return cache;
}

bool IsJava(const std::string& id) {
  return id == "java.exe" || id == "javaw.exe";
}

const CachedProcess& CachedProcessInfo(DWORD pid) {
  auto& cache = ProcessCache();
  ULONGLONG now = ::GetTickCount64();
  auto it = cache.find(pid);
  if (it != cache.end() && now - it->second.at < 30000) return it->second;
  if (cache.size() > 512) cache.clear();
  CachedProcess info{ProcessPath(pid), std::string(), std::wstring(), now};
  info.id = AppIdOfPath(info.path);
  if (IsJava(info.id)) {
    JavaApp java = JavaAppOf(ProcessCommandLine(pid));
    if (!java.key.empty()) {
      info.id = "java/" + java.key;
      info.label = java.label;
    }
  }
  return cache[pid] = info;
}

DWORD CurrentSession() {
  DWORD session = 0;
  ::ProcessIdToSessionId(::GetCurrentProcessId(), &session);
  return session;
}

// The target of shortcut [lnk], when a program.
std::wstring ShortcutTarget(const std::wstring& lnk) {
  IShellLinkW* link = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&link)))) {
    return std::wstring();
  }
  std::wstring target;
  IPersistFile* file = nullptr;
  if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&file)))) {
    if (SUCCEEDED(file->Load(lnk.c_str(), STGM_READ))) {
      wchar_t raw[MAX_PATH] = {};
      if (SUCCEEDED(link->GetPath(raw, MAX_PATH, nullptr, SLGP_RAWPATH)) &&
          raw[0]) {
        wchar_t expanded[MAX_PATH] = {};
        if (::ExpandEnvironmentStringsW(raw, expanded, MAX_PATH) > 0) {
          target = expanded;
        }
      }
    }
    file->Release();
  }
  link->Release();
  return target;
}

bool IsUninstaller(const std::wstring& name) {
  std::wstring n = Lower(name);
  for (const wchar_t* word : {L"unins", L"uninstall", L"d\u00e9sinstall",
                              L"desinstall", L"verwijder", L"remove"}) {
    if (n.find(word) != std::wstring::npos) return true;
  }
  return false;
}

void ScanShortcuts(const std::wstring& dir, int depth,
                   std::map<std::string, KnownApp>& apps) {
  if (dir.empty() || depth > 4) return;
  WIN32_FIND_DATAW data;
  HANDLE find = ::FindFirstFileW((dir + L"\\*").c_str(), &data);
  if (find == INVALID_HANDLE_VALUE) return;
  do {
    std::wstring name = data.cFileName;
    if (name == L"." || name == L"..") continue;
    std::wstring path = dir + L"\\" + name;
    if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
      ScanShortcuts(path, depth + 1, apps);
      continue;
    }
    if (!EndsWith(Lower(name), L".lnk") || IsUninstaller(name)) continue;
    std::wstring target = ShortcutTarget(path);
    std::wstring lower = Lower(target);
    if (!EndsWith(lower, L".exe") || IsUninstaller(FileName(target)) ||
        lower.find(L"\\installer\\") != std::wstring::npos ||
        ::GetFileAttributesW(target.c_str()) == INVALID_FILE_ATTRIBUTES) {
      continue;
    }
    std::string id = AppIdOfPath(target);
    if (id == kSelfAppId) continue;
    std::wstring label = Stem(name);
    auto it = apps.find(id);
    // Several shortcuts to one program: the shortest name.
    if (it == apps.end() || label.size() < it->second.label.size()) {
      apps[id] = {target, label};
    }
  } while (::FindNextFileW(find, &data));
  ::FindClose(find);
}

// --- Apps of the Store ------------------------------------------------------
//
// They have no shortcut in the Start menu folders (Notepad, Paint and the
// Calculator on Windows 11, apps installed from the Store). The Start
// menu's own list (the Applications folder) names them by their
// application user model id, "<package family>!<app>": their program is in
// their package's manifest.

// System.AppUserModel.ID.
const PROPERTYKEY kAppUserModelId = {
    {0x9F4C2855, 0x9F79, 0x4B39, {0xA8, 0xD0, 0xE1, 0xD4, 0x2D, 0xE1, 0xD5, 0xF3}},
    5};

// The folder of the installed package of [family], or an empty string.
std::wstring PackageFolder(const std::wstring& family) {
  UINT32 count = 0;
  UINT32 length = 0;
  if (::GetPackagesByPackageFamily(family.c_str(), &count, nullptr, &length,
                                   nullptr) != ERROR_INSUFFICIENT_BUFFER ||
      count == 0 || length == 0) {
    return std::wstring();
  }
  std::vector<PWSTR> names(count);
  std::vector<wchar_t> buffer(length);
  if (::GetPackagesByPackageFamily(family.c_str(), &count, names.data(),
                                   &length, buffer.data()) != ERROR_SUCCESS ||
      count == 0) {
    return std::wstring();
  }
  UINT32 path_length = 0;
  if (::GetPackagePathByFullName(names[0], &path_length, nullptr) !=
          ERROR_INSUFFICIENT_BUFFER ||
      path_length == 0) {
    return std::wstring();
  }
  std::vector<wchar_t> path(path_length);
  if (::GetPackagePathByFullName(names[0], &path_length, path.data()) !=
      ERROR_SUCCESS) {
    return std::wstring();
  }
  return std::wstring(path.data());
}

std::string ReadAll(const std::wstring& path) {
  std::ifstream in(path, std::ios::binary);
  if (!in) return std::string();
  return std::string(std::istreambuf_iterator<char>(in),
                     std::istreambuf_iterator<char>());
}

// The value of attribute [name] in the start tag [tag], or an empty string.
std::string Attribute(const std::string& tag, const std::string& name) {
  std::string key = name + "=\"";
  size_t at = 0;
  while ((at = tag.find(key, at)) != std::string::npos) {
    // A whole attribute name, not the end of another ("AppId").
    if (at > 0 && std::isspace(static_cast<unsigned char>(tag[at - 1]))) {
      size_t start = at + key.size();
      size_t end = tag.find('"', start);
      if (end == std::string::npos) return std::string();
      return tag.substr(start, end - start);
    }
    at += key.size();
  }
  return std::string();
}

// The program of application [app] in a package's [manifest]: its
// Executable, relative to the package's folder.
std::wstring ManifestProgram(const std::string& manifest,
                             const std::string& app) {
  std::string first;
  size_t at = 0;
  while ((at = manifest.find("<Application ", at)) != std::string::npos) {
    size_t end = manifest.find('>', at);
    if (end == std::string::npos) break;
    std::string tag = manifest.substr(at, end - at);
    std::string program = Attribute(tag, "Executable");
    if (!program.empty()) {
      if (Attribute(tag, "Id") == app) return Utf16FromUtf8(program);
      if (first.empty()) first = program;
    }
    at = end;
  }
  // A package with one application only: that one.
  return Utf16FromUtf8(first);
}

// Adds the Start menu's app [item], when an app of the Store.
void AddStoreApp(IShellItem* item, std::map<std::wstring, std::wstring>& folders,
                 std::map<std::string, KnownApp>& apps) {
  IShellItem2* item2 = nullptr;
  if (FAILED(item->QueryInterface(IID_PPV_ARGS(&item2)))) return;
  PWSTR aumid = nullptr;
  if (SUCCEEDED(item2->GetString(kAppUserModelId, &aumid)) && aumid) {
    std::wstring id = aumid;
    size_t bang = id.find(L'!');
    if (bang != std::wstring::npos) {
      std::wstring family = id.substr(0, bang);
      auto known = folders.find(family);
      if (known == folders.end()) {
        known = folders.emplace(family, PackageFolder(family)).first;
      }
      const std::wstring& folder = known->second;
      if (!folder.empty()) {
        std::wstring program = ManifestProgram(
            ReadAll(folder + L"\\AppxManifest.xml"), Utf8(id.substr(bang + 1)));
        std::replace(program.begin(), program.end(), L'/', L'\\');
        if (!program.empty() && program.find(L'$') == std::wstring::npos) {
          std::wstring path = folder + L"\\" + program;
          std::string app_id = AppIdOfPath(path);
          PWSTR name = nullptr;
          if (app_id != kSelfAppId && apps.find(app_id) == apps.end() &&
              SUCCEEDED(item->GetDisplayName(SIGDN_NORMALDISPLAY, &name)) &&
              name) {
            apps[app_id] = {path, name};
          }
          ::CoTaskMemFree(name);
        }
      }
    }
  }
  ::CoTaskMemFree(aumid);
  item2->Release();
}

// Adds the apps of the Store in the Start menu not already in [apps].
void ScanStoreApps(std::map<std::string, KnownApp>& apps) {
  IShellItem* folder = nullptr;
  if (FAILED(::SHGetKnownFolderItem(FOLDERID_AppsFolder, KF_FLAG_DEFAULT,
                                    nullptr, IID_PPV_ARGS(&folder)))) {
    return;
  }
  IEnumShellItems* items = nullptr;
  if (SUCCEEDED(folder->BindToHandler(nullptr, BHID_EnumItems,
                                      IID_PPV_ARGS(&items)))) {
    std::map<std::wstring, std::wstring> folders;
    IShellItem* item = nullptr;
    while (items->Next(1, &item, nullptr) == S_OK) {
      AddStoreApp(item, folders, apps);
      item->Release();
    }
    items->Release();
  }
  folder->Release();
}

}  // namespace

std::string AppIdOfPath(const std::wstring& path) {
  if (path.empty()) return std::string();
  return Utf8(Lower(FileName(path)));
}

std::wstring ProcessPath(DWORD pid) {
  HANDLE process =
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return std::wstring();
  wchar_t buffer[MAX_PATH * 2];
  DWORD size = static_cast<DWORD>(std::size(buffer));
  std::wstring path;
  if (::QueryFullProcessImageNameW(process, 0, buffer, &size)) {
    path.assign(buffer, size);
  }
  ::CloseHandle(process);
  return path;
}

namespace {

// The AppUserModelID of [hwnd] ("Microsoft.MinecraftUWP_8wekyb3d8bbwe!App"
// for a Store app's frame), or an empty string.
std::wstring WindowAppUserModelId(HWND hwnd) {
  // PKEY_AppUserModel_ID.
  static const PROPERTYKEY kAppUserModelIdKey = {
      {0x9F4C2855, 0x9F79, 0x4B39, {0xA8, 0xD0, 0xE1, 0xD4, 0x2D, 0xE1, 0xD5,
                                    0xF3}},
      5};
  IPropertyStore* store = nullptr;
  if (FAILED(::SHGetPropertyStoreForWindow(hwnd, IID_PPV_ARGS(&store)))) {
    return std::wstring();
  }
  std::wstring id;
  PROPVARIANT value;
  ::PropVariantInit(&value);
  if (SUCCEEDED(store->GetValue(kAppUserModelIdKey, &value)) &&
      value.vt == VT_LPWSTR && value.pwszVal) {
    id = value.pwszVal;
  }
  ::PropVariantClear(&value);
  store->Release();
  return id;
}

// The process of this session running the Store app [aumid], or 0.
DWORD ProcessOfAppUserModelId(const std::wstring& aumid, DWORD frame) {
  if (aumid.empty()) return 0;
  DWORD session = CurrentSession();
  HANDLE snapshot = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return 0;
  PROCESSENTRY32W entry = {sizeof(entry)};
  DWORD found = 0;
  if (::Process32FirstW(snapshot, &entry)) {
    do {
      DWORD pid = entry.th32ProcessID;
      DWORD in = 0;
      if (pid == frame || !::ProcessIdToSessionId(pid, &in) || in != session) {
        continue;
      }
      HANDLE process =
          ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
      if (!process) continue;
      wchar_t id[APPLICATION_USER_MODEL_ID_MAX_LENGTH];
      UINT32 length = APPLICATION_USER_MODEL_ID_MAX_LENGTH;
      bool match = ::GetApplicationUserModelId(process, &length, id) ==
                       ERROR_SUCCESS &&
                   _wcsicmp(id, aumid.c_str()) == 0;
      ::CloseHandle(process);
      if (match) {
        found = pid;
        break;
      }
    } while (::Process32NextW(snapshot, &entry));
  }
  ::CloseHandle(snapshot);
  return found;
}

}  // namespace

WindowApp AppOfWindow(HWND hwnd) {
  WindowApp app;
  if (!hwnd) return app;
  ::GetWindowThreadProcessId(hwnd, &app.pid);
  {
    const CachedProcess& info = CachedProcessInfo(app.pid);
    app.path = info.path;
    app.id = info.id;
    app.label = info.label;
  }
  if (app.id == "applicationframehost.exe") {
    // A Store app: its own window is inside the frame, in its process.
    struct Search {
      DWORD frame;
      DWORD found;
    } search{app.pid, 0};
    ::EnumChildWindows(
        hwnd,
        [](HWND child, LPARAM param) -> BOOL {
          auto* s = reinterpret_cast<Search*>(param);
          DWORD pid = 0;
          ::GetWindowThreadProcessId(child, &pid);
          if (pid != 0 && pid != s->frame) {
            s->found = pid;
            return FALSE;
          }
          return TRUE;
        },
        reinterpret_cast<LPARAM>(&search));
    // Not inside yet (the app starting, or coming back from the taskbar):
    // the process running the app the frame is for.
    if (!search.found) {
      search.found =
          ProcessOfAppUserModelId(WindowAppUserModelId(hwnd), search.frame);
    }
    if (search.found) {
      app.pid = search.found;
      const CachedProcess& info = CachedProcessInfo(app.pid);
      app.path = info.path;
      app.id = info.id;
      app.label = info.label;
    }
  }
  return app;
}

std::map<std::string, KnownApp> LoadKnownApps() {
  std::map<std::string, KnownApp> apps;
  std::wstring file = KnownAppsFile();
  if (file.empty()) return apps;
  std::ifstream in(file, std::ios::binary);
  std::string line;
  while (std::getline(in, line)) {
    std::istringstream fields(line);
    std::string id, path, label;
    if (!std::getline(fields, id, '\t') || !std::getline(fields, path, '\t')) {
      continue;
    }
    std::getline(fields, label);
    if (!id.empty()) apps[id] = {Utf16FromUtf8(path), Utf16FromUtf8(label)};
  }
  return apps;
}

void RememberApp(const std::string& id, const std::wstring& path,
                 const std::wstring& label) {
  if (id.empty() || path.empty()) return;
  // What this process already wrote: the file is only written for news.
  static std::map<std::string, KnownApp> written;
  auto known = written.find(id);
  if (known != written.end() && known->second.path == path &&
      (label.empty() || known->second.label == label)) {
    return;
  }
  auto apps = LoadKnownApps();
  KnownApp& app = apps[id];
  bool changed = app.path != path || (!label.empty() && app.label != label);
  app.path = path;
  if (!label.empty()) app.label = label;
  written[id] = app;
  if (changed) SaveKnownApps(apps);
}

std::map<std::string, KnownApp> InstalledApps() {
  std::map<std::string, KnownApp> shortcuts;
  ScanShortcuts(KnownFolder(FOLDERID_CommonPrograms), 0, shortcuts);
  ScanShortcuts(KnownFolder(FOLDERID_Programs), 0, shortcuts);
  ScanStoreApps(shortcuts);
  auto known = LoadKnownApps();
  bool changed = false;
  for (const auto& [id, app] : shortcuts) {
    KnownApp& k = known[id];
    if (k.path != app.path || k.label != app.label) {
      k = app;
      changed = true;
    }
  }
  if (changed) SaveKnownApps(known);
  // Those used here, without a shortcut (apps of the Store, say), too.
  std::map<std::string, KnownApp> apps = known;
  for (auto& [id, app] : apps) {
    if (app.label.empty()) app.label = ProgramLabel(app.path);
  }
  apps.erase(kSelfAppId);
  return apps;
}

std::wstring ProgramLabel(const std::wstring& path) {
  DWORD handle = 0;
  DWORD size = ::GetFileVersionInfoSizeW(path.c_str(), &handle);
  if (size > 0) {
    std::vector<BYTE> data(size);
    if (::GetFileVersionInfoW(path.c_str(), 0, size, data.data())) {
      struct Translation {
        WORD language;
        WORD codepage;
      }* translations = nullptr;
      UINT length = 0;
      if (::VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation",
                           reinterpret_cast<LPVOID*>(&translations),
                           &length) &&
          length >= sizeof(Translation)) {
        for (const wchar_t* field : {L"FileDescription", L"ProductName"}) {
          wchar_t key[128];
          swprintf_s(key, L"\\StringFileInfo\\%04x%04x\\%s",
                     translations[0].language, translations[0].codepage,
                     field);
          wchar_t* value = nullptr;
          UINT value_length = 0;
          if (::VerQueryValueW(data.data(), key,
                               reinterpret_cast<LPVOID*>(&value),
                               &value_length) &&
              value && value_length > 1) {
            std::wstring label(value);
            while (!label.empty() && label.back() == L' ') label.pop_back();
            if (!label.empty()) return label;
          }
        }
      }
    }
  }
  return Stem(path);
}

std::wstring AppLabel(const std::string& id) {
  auto apps = LoadKnownApps();
  auto it = apps.find(id);
  if (it == apps.end()) return Utf16FromUtf8(id);
  if (!it->second.label.empty()) return it->second.label;
  return ProgramLabel(it->second.path);
}

namespace {

// The folder of [path] (without its last part).
std::wstring Parent(const std::wstring& path) {
  size_t slash = path.find_last_of(L"\\/");
  return slash == std::wstring::npos ? std::wstring() : path.substr(0, slash);
}

// The number after [mark] in [name] ("targetsize-48", "scale-200"), or -1.
int Qualifier(const std::wstring& name, const wchar_t* mark) {
  size_t at = name.find(mark);
  if (at == std::wstring::npos) return -1;
  at += wcslen(mark);
  int n = 0;
  bool any = false;
  while (at < name.size() && std::iswdigit(name[at])) {
    n = n * 10 + (name[at++] - L'0');
    any = true;
  }
  return any ? n : -1;
}

// The logo of an app of the Store, whose program [path] has no icon of its
// own (WhatsApp, say): the PNG its package's manifest names, in the size
// closest to [size]. Empty for other programs.
std::vector<uint8_t> PackagedLogoPng(const std::wstring& path, int size) {
  std::vector<uint8_t> png;
  if (Lower(path).find(L"\\windowsapps\\") == std::wstring::npos) return png;
  // The package's folder: the program's, or one above.
  std::wstring folder = Parent(path);
  std::string manifest;
  for (int up = 0; up < 4 && !folder.empty(); up++) {
    manifest = ReadAll(folder + L"\\AppxManifest.xml");
    if (!manifest.empty()) break;
    folder = Parent(folder);
  }
  if (manifest.empty()) return png;
  std::wstring program = Lower(path.substr(folder.size() + 1));

  // The program's application, or the first; then its logo.
  std::string logo;
  size_t at = 0;
  while ((at = manifest.find("<Application ", at)) != std::string::npos) {
    size_t end = manifest.find("</Application>", at);
    if (end == std::string::npos) end = manifest.size();
    std::string app = manifest.substr(at, end - at);
    std::string tag = app.substr(0, app.find('>'));
    std::wstring executable = Lower(Utf16FromUtf8(Attribute(tag, "Executable")));
    std::replace(executable.begin(), executable.end(), L'/', L'\\');
    size_t visual = app.find("VisualElements ");
    std::string found;
    if (visual != std::string::npos) {
      std::string elements = app.substr(visual, app.find('>', visual) - visual);
      found = Attribute(elements, "Square44x44Logo");
      if (found.empty()) found = Attribute(elements, "Square150x150Logo");
    }
    if (logo.empty() || executable == program) logo = found;
    if (executable == program) break;
    at = end;
  }
  if (logo.empty()) {
    size_t start = manifest.find("<Logo>");
    size_t end = manifest.find("</Logo>");
    if (start != std::string::npos && end != std::string::npos && end > start) {
      logo = manifest.substr(start + 6, end - start - 6);
    }
  }
  if (logo.empty()) return png;
  std::wstring file = Utf16FromUtf8(logo);
  std::replace(file.begin(), file.end(), L'/', L'\\');
  file = folder + L"\\" + file;
  std::wstring dir = Parent(file);
  std::wstring stem = Lower(Stem(file));

  // Its versions: "Logo.targetsize-48_altform-unplated.png",
  // "Logo.scale-200.png"… The smallest target size not under [size] (one
  // without a plate behind if any), else the largest one.
  std::wstring best;
  int best_score = -1;
  WIN32_FIND_DATAW data;
  HANDLE find = ::FindFirstFileW((dir + L"\\" + stem + L"*.png").c_str(), &data);
  if (find != INVALID_HANDLE_VALUE) {
    do {
      std::wstring name = Lower(data.cFileName);
      if (name.compare(0, stem.size() + 1, stem + L".") != 0) continue;
      if (name.find(L"contrast-") != std::wstring::npos ||
          name.find(L"lightunplated") != std::wstring::npos) {
        continue;
      }
      int target = Qualifier(name, L"targetsize-");
      int scale = Qualifier(name, L"scale-");
      int score;
      if (target > 0) {
        // Not under the size: the closer the better; under: the larger.
        score = target >= size ? 200000 - target : 100000 + target;
        if (name.find(L"unplated") != std::wstring::npos) score += 1;
      } else if (scale > 0) {
        score = scale;
      } else {
        score = 1;
      }
      if (score > best_score) {
        best_score = score;
        best = dir + L"\\" + data.cFileName;
      }
    } while (::FindNextFileW(find, &data));
    ::FindClose(find);
  }
  if (best.empty()) best = file;
  std::string bytes = ReadAll(best);
  static const char kSignature[] = "\x89PNG";
  if (bytes.size() < 8 || bytes.compare(0, 4, kSignature) != 0) return png;
  png.assign(bytes.begin(), bytes.end());
  return png;
}

}  // namespace

std::vector<uint8_t> IconPng(const std::wstring& path, int size) {
  std::vector<uint8_t> png = PackagedLogoPng(path, size);
  if (!png.empty()) return png;
  HICON icon = nullptr;
  HRESULT found = ::SHDefExtractIconW(path.c_str(), 0, 0, &icon, nullptr,
                                      static_cast<UINT>(size));
  if (found != S_OK || !icon) {
    SHFILEINFOW info = {};
    if (::SHGetFileInfoW(path.c_str(), 0, &info, sizeof(info),
                         SHGFI_ICON | SHGFI_LARGEICON)) {
      icon = info.hIcon;
    }
  }
  if (!icon) return png;

  IWICImagingFactory* factory = nullptr;
  IWICBitmap* bitmap = nullptr;
  IStream* stream = nullptr;
  IWICBitmapEncoder* encoder = nullptr;
  IWICBitmapFrameEncode* frame = nullptr;
  bool ok =
      SUCCEEDED(::CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&factory))) &&
      SUCCEEDED(factory->CreateBitmapFromHICON(icon, &bitmap)) &&
      (stream = ::SHCreateMemStream(nullptr, 0)) != nullptr &&
      SUCCEEDED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr,
                                       &encoder)) &&
      SUCCEEDED(encoder->Initialize(stream, WICBitmapEncoderNoCache)) &&
      SUCCEEDED(encoder->CreateNewFrame(&frame, nullptr)) &&
      SUCCEEDED(frame->Initialize(nullptr));
  if (ok) {
    UINT width = 0, height = 0;
    bitmap->GetSize(&width, &height);
    WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
    ok = SUCCEEDED(frame->SetSize(width, height)) &&
         SUCCEEDED(frame->SetPixelFormat(&format)) &&
         SUCCEEDED(frame->WriteSource(bitmap, nullptr)) &&
         SUCCEEDED(frame->Commit()) && SUCCEEDED(encoder->Commit());
  }
  if (ok) {
    STATSTG stat = {};
    LARGE_INTEGER start = {};
    if (SUCCEEDED(stream->Stat(&stat, STATFLAG_NONAME)) &&
        SUCCEEDED(stream->Seek(start, STREAM_SEEK_SET, nullptr))) {
      png.resize(static_cast<size_t>(stat.cbSize.QuadPart));
      ULONG read = 0;
      stream->Read(png.data(), static_cast<ULONG>(png.size()), &read);
      png.resize(read);
    }
  }
  if (frame) frame->Release();
  if (encoder) encoder->Release();
  if (stream) stream->Release();
  if (bitmap) bitmap->Release();
  if (factory) factory->Release();
  ::DestroyIcon(icon);
  return png;
}

std::vector<DWORD> ProcessesOf(const std::string& id) {
  std::vector<DWORD> pids;
  bool java = id.rfind("java/", 0) == 0;
  HANDLE snapshot = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return pids;
  DWORD session = CurrentSession();
  PROCESSENTRY32W entry = {};
  entry.dwSize = sizeof(entry);
  if (::Process32FirstW(snapshot, &entry)) {
    do {
      std::string exe = Utf8(Lower(entry.szExeFile));
      // A Java program: among the Java processes, those running it.
      if (java ? !IsJava(exe) ||
                     CachedProcessInfo(entry.th32ProcessID).id != id
               : exe != id) {
        continue;
      }
      DWORD their = 0;
      if (::ProcessIdToSessionId(entry.th32ProcessID, &their) &&
          their == session) {
        pids.push_back(entry.th32ProcessID);
      }
    } while (::Process32NextW(snapshot, &entry));
  }
  ::CloseHandle(snapshot);
  return pids;
}

std::vector<HWND> WindowsOf(const std::string& id) {
  struct Search {
    const std::string* id;
    std::vector<HWND> found;
  } search{&id, {}};
  ::EnumWindows(
      [](HWND hwnd, LPARAM param) -> BOOL {
        auto* s = reinterpret_cast<Search*>(param);
        if (::IsWindowVisible(hwnd) && AppOfWindow(hwnd).id == *s->id) {
          s->found.push_back(hwnd);
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&search));
  return search.found;
}

std::wstring SelfPath() {
  wchar_t buffer[MAX_PATH * 2];
  DWORD length = ::GetModuleFileNameW(nullptr, buffer,
                                      static_cast<DWORD>(std::size(buffer)));
  return std::wstring(buffer, length);
}
