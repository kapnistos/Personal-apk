#include "desk.h"

#include <objectarray.h>
#include <propsys.h>
#include <shellapi.h>
#include <shlobj.h>
#include <strsafe.h>

#include <algorithm>
#include <string>
#include <utility>

#include "resource.h"

namespace desk {

namespace {

constexpr wchar_t kKey[] = L"Software\\app.hub.personal\\Ember";
constexpr UINT kIconId = 1;

NOTIFYICONDATA IconData(HWND window) {
  NOTIFYICONDATA data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = kIconId;
  return data;
}

bool ReadNumber(const wchar_t* name, DWORD* value) {
  DWORD size = sizeof(*value);
  return ::RegGetValue(HKEY_CURRENT_USER, kKey, name, RRF_RT_REG_DWORD, nullptr,
                       value, &size) == ERROR_SUCCESS;
}

void WriteNumber(const wchar_t* name, DWORD value) {
  ::RegSetKeyValue(HKEY_CURRENT_USER, kKey, name, REG_DWORD, &value,
                   sizeof(value));
}

// The screen's free area in the coordinates of WINDOWPLACEMENT, which count
// from the corner of that area rather than of the screen.
bool WorkArea(const RECT& near_rect, RECT* area) {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  HMONITOR monitor = ::MonitorFromRect(&near_rect, MONITOR_DEFAULTTONEAREST);
  if (!::GetMonitorInfo(monitor, &info)) {
    return false;
  }
  *area = info.rcWork;
  ::OffsetRect(area, info.rcMonitor.left - info.rcWork.left,
               info.rcMonitor.top - info.rcWork.top);
  return true;
}

std::wstring StartupLink() {
  PWSTR folder = nullptr;
  std::wstring path;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_Startup, 0, nullptr, &folder))) {
    path = std::wstring(folder) + L"\\Ember.lnk";
  }
  ::CoTaskMemFree(folder);
  return path;
}

struct QuickItem {
  WPARAM command;
  const char* action;
  const char* argument;
  const wchar_t* wide_argument;
  const wchar_t* title;
};

constexpr QuickItem kQuickItems[] = {
    {kNewTask, "task", "--new-task", L"--new-task", L"New task"},
    {kNewNote, "note", "--new-note", L"--new-note", L"New note"},
    {kAddExpense, "expense", "--add-expense", L"--add-expense", L"Add expense"},
};

// A shortcut to |exe| that shows as |item| in the jump list, or nullptr.
IShellLink* QuickLink(const wchar_t* exe, const QuickItem& item) {
  IShellLink* link = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&link)))) {
    return nullptr;
  }
  // PKEY_Title, which is where a jump list reads the name.
  static const PROPERTYKEY title_key = {
      {0xF29F85E0,
       0x4FF9,
       0x1068,
       {0xAB, 0x91, 0x08, 0x00, 0x2B, 0x27, 0xB3, 0xD9}},
      2};
  bool done = false;
  IPropertyStore* store = nullptr;
  if (SUCCEEDED(link->SetPath(exe)) &&
      SUCCEEDED(link->SetArguments(item.wide_argument)) &&
      SUCCEEDED(link->SetIconLocation(exe, 0)) &&
      SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&store)))) {
    // The store makes its own copy of the text.
    PROPVARIANT title{};
    title.vt = VT_LPWSTR;
    title.pwszVal = const_cast<wchar_t*>(item.title);
    done = SUCCEEDED(store->SetValue(title_key, title)) &&
           SUCCEEDED(store->Commit());
    store->Release();
  }
  if (!done) {
    link->Release();
    return nullptr;
  }
  return link;
}

}  // namespace

const char* ActionOf(WPARAM command) {
  for (const QuickItem& item : kQuickItems) {
    if (item.command == command) {
      return item.action;
    }
  }
  return nullptr;
}

WPARAM CommandOf(const std::string& argument) {
  for (const QuickItem& item : kQuickItems) {
    if (argument == item.argument) {
      return item.command;
    }
  }
  return kShow;
}

void SetJumpList() {
  wchar_t exe[MAX_PATH] = L"";
  const DWORD length = ::GetModuleFileName(nullptr, exe, MAX_PATH);
  if (length == 0 || length == MAX_PATH) {
    return;
  }
  ICustomDestinationList* list = nullptr;
  if (FAILED(::CoCreateInstance(__uuidof(DestinationList), nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&list)))) {
    return;
  }
  UINT slots = 0;
  IObjectArray* removed = nullptr;
  IObjectCollection* tasks = nullptr;
  if (SUCCEEDED(list->BeginList(&slots, IID_PPV_ARGS(&removed)))) {
    removed->Release();
    if (SUCCEEDED(::CoCreateInstance(__uuidof(EnumerableObjectCollection),
                                     nullptr, CLSCTX_INPROC_SERVER,
                                     IID_PPV_ARGS(&tasks)))) {
      for (const QuickItem& item : kQuickItems) {
        if (IShellLink* link = QuickLink(exe, item)) {
          tasks->AddObject(link);
          link->Release();
        }
      }
      if (SUCCEEDED(list->AddUserTasks(tasks))) {
        list->CommitList();
      }
      tasks->Release();
    }
  }
  list->Release();
}

UINT CommandMessage() {
  static const UINT message =
      ::RegisterWindowMessage(L"app.hub.personal.Ember.command");
  return message;
}

bool TrayIcon::Add(HWND window) {
  window_ = window;
  NOTIFYICONDATA data = IconData(window);
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kMessage;
  data.hIcon = static_cast<HICON>(::LoadImage(
      ::GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON),
      LR_SHARED));
  ::StringCchCopy(data.szTip, ARRAYSIZE(data.szTip), L"Ember");
  // Already there counts as added.
  shown_ = ::Shell_NotifyIcon(NIM_ADD, &data) ||
           ::Shell_NotifyIcon(NIM_MODIFY, &data);
  return shown_;
}

void TrayIcon::Remove() {
  if (!shown_) {
    return;
  }
  NOTIFYICONDATA data = IconData(window_);
  ::Shell_NotifyIcon(NIM_DELETE, &data);
  shown_ = false;
}

void TrayIcon::ExplainOnce() {
  DWORD told = 0;
  if (!shown_ || (ReadNumber(L"TrayTold", &told) && told)) {
    return;
  }
  WriteNumber(L"TrayTold", 1);
  NOTIFYICONDATA data = IconData(window_);
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_NONE;
  ::StringCchCopy(data.szInfoTitle, ARRAYSIZE(data.szInfoTitle),
                  L"Ember is still open");
  ::StringCchCopy(data.szInfo, ARRAYSIZE(data.szInfo),
                  L"It keeps syncing here, beside the clock. Right-click the "
                  L"icon to quit.");
  ::Shell_NotifyIcon(NIM_MODIFY, &data);
}

void TrayIcon::SetActionHandler(
    std::function<void(const std::string&)> on_action) {
  on_action_ = std::move(on_action);
}

int TrayIcon::ShowMenu(HWND window) const {
  const int picked = Menu(window);
  const char* action =
      picked < 0 ? nullptr : ActionOf(static_cast<WPARAM>(picked));
  if (action) {
    ::ShowWindow(window, ::IsIconic(window) ? SW_RESTORE : SW_SHOW);
    ::SetForegroundWindow(window);
    if (on_action_) {
      on_action_(action);
    }
  }
  return picked;
}

int TrayIcon::Menu(HWND window) {
  HMENU menu = ::CreatePopupMenu();
  if (!menu) {
    return -1;
  }
  ::AppendMenu(menu, MF_STRING, kShow + 1, L"Open Ember");
  ::AppendMenu(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenu(menu, MF_STRING, kNewTask + 1, L"New task");
  ::AppendMenu(menu, MF_STRING, kNewNote + 1, L"New note");
  ::AppendMenu(menu, MF_STRING, kAddExpense + 1, L"Add expense");
  ::AppendMenu(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenu(menu, MF_STRING, kQuit + 1, L"Quit Ember");
  ::SetMenuDefaultItem(menu, kShow + 1, FALSE);
  POINT mouse{};
  ::GetCursorPos(&mouse);
  // Without these two the menu stays when you click beside it.
  ::SetForegroundWindow(window);
  const int picked =
      ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                       mouse.x, mouse.y, 0, window, nullptr);
  ::PostMessage(window, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  return picked - 1;
}

void SavePlacement(HWND window) {
  WINDOWPLACEMENT place{};
  place.length = sizeof(place);
  if (!::IsWindowVisible(window) || !::GetWindowPlacement(window, &place)) {
    return;
  }
  const bool full =
      ::IsZoomed(window) ||
      (::IsIconic(window) && (place.flags & WPF_RESTORETOMAXIMIZED));
  const RECT& rect = place.rcNormalPosition;
  WriteNumber(L"Left", static_cast<DWORD>(rect.left));
  WriteNumber(L"Top", static_cast<DWORD>(rect.top));
  WriteNumber(L"Right", static_cast<DWORD>(rect.right));
  WriteNumber(L"Bottom", static_cast<DWORD>(rect.bottom));
  WriteNumber(L"Maximized", full ? 1 : 0);
}

bool RestorePlacement(HWND window) {
  DWORD left, top, right, bottom;
  if (!ReadNumber(L"Left", &left) || !ReadNumber(L"Top", &top) ||
      !ReadNumber(L"Right", &right) || !ReadNumber(L"Bottom", &bottom)) {
    return false;
  }
  RECT rect{static_cast<LONG>(left), static_cast<LONG>(top),
            static_cast<LONG>(right), static_cast<LONG>(bottom)};
  RECT area;
  if (rect.right - rect.left < 200 || rect.bottom - rect.top < 200 ||
      !WorkArea(rect, &area)) {
    return false;
  }
  // The screen it was on may be gone or smaller now.
  const LONG width = std::min(rect.right - rect.left, area.right - area.left);
  const LONG height = std::min(rect.bottom - rect.top, area.bottom - area.top);
  rect.left = std::clamp(rect.left, area.left, area.right - width);
  rect.top = std::clamp(rect.top, area.top, area.bottom - height);
  rect.right = rect.left + width;
  rect.bottom = rect.top + height;

  WINDOWPLACEMENT place{};
  place.length = sizeof(place);
  place.showCmd = SW_HIDE;
  place.rcNormalPosition = rect;
  // Twice: moving to a screen with another scale resizes the window the first
  // time.
  ::SetWindowPlacement(window, &place);
  ::SetWindowPlacement(window, &place);
  DWORD full = 0;
  return ReadNumber(L"Maximized", &full) && full;
}

Startup GetStartup() {
  const std::wstring path = StartupLink();
  if (path.empty() ||
      ::GetFileAttributes(path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return Startup::kOff;
  }
  Startup result = Startup::kShown;
  IShellLink* link = nullptr;
  if (SUCCEEDED(::CoCreateInstance(CLSID_ShellLink, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&link)))) {
    IPersistFile* file = nullptr;
    if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&file)))) {
      wchar_t arguments[256] = L"";
      if (SUCCEEDED(file->Load(path.c_str(), STGM_READ)) &&
          SUCCEEDED(link->GetArguments(arguments, ARRAYSIZE(arguments))) &&
          std::wstring(arguments).find(L"--hidden") != std::wstring::npos) {
        result = Startup::kHidden;
      }
      file->Release();
    }
    link->Release();
  }
  return result;
}

bool SetStartup(Startup startup) {
  const std::wstring path = StartupLink();
  if (path.empty()) {
    return false;
  }
  if (startup == Startup::kOff) {
    return ::DeleteFile(path.c_str()) ||
           ::GetLastError() == ERROR_FILE_NOT_FOUND;
  }
  wchar_t exe[MAX_PATH] = L"";
  const DWORD length = ::GetModuleFileName(nullptr, exe, MAX_PATH);
  if (length == 0 || length == MAX_PATH) {
    return false;
  }
  const std::wstring target(exe);
  const std::wstring folder = target.substr(0, target.find_last_of(L'\\'));
  bool saved = false;
  IShellLink* link = nullptr;
  if (SUCCEEDED(::CoCreateInstance(CLSID_ShellLink, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&link)))) {
    IPersistFile* file = nullptr;
    if (SUCCEEDED(link->SetPath(target.c_str())) &&
        SUCCEEDED(link->SetWorkingDirectory(folder.c_str())) &&
        SUCCEEDED(link->SetArguments(
            startup == Startup::kHidden ? L"--hidden" : L"")) &&
        SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&file)))) {
      saved = SUCCEEDED(file->Save(path.c_str(), TRUE));
      file->Release();
    }
    link->Release();
  }
  return saved;
}

}  // namespace desk
