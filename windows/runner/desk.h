#ifndef RUNNER_DESK_H_
#define RUNNER_DESK_H_

#include <windows.h>

// What makes Ember at home on a desktop: its icon beside the clock, a window
// that opens where it was left, and starting with Windows.
namespace desk {

// Sent by a second Ember to the first. wparam is one of the commands below.
UINT CommandMessage();
constexpr WPARAM kShow = 0;
constexpr WPARAM kQuit = 1;

// The icon beside the clock.
class TrayIcon {
 public:
  // Sent to the window for clicks on the icon; the mouse message is in lparam.
  static constexpr UINT kMessage = WM_APP + 1;

  ~TrayIcon() { Remove(); }

  // False when Windows has no place for it (yet).
  bool Add(HWND window);
  void Remove();
  bool shown() const { return shown_; }

  // Says where the window went, the first time it is closed to the icon.
  void ExplainOnce();

  // Shows the menu at the mouse. Returns kShow, kQuit, or -1 for neither.
  static int Menu(HWND window);

 private:
  HWND window_ = nullptr;
  bool shown_ = false;
};

// Remembers where the window is, unless it is hidden.
void SavePlacement(HWND window);

// Puts a window that is not shown yet back where it was, on a screen that is
// still there. Returns whether it filled the screen.
bool RestorePlacement(HWND window);

// How Ember starts with Windows, through its shortcut in the Startup folder.
enum class Startup { kOff = 0, kShown = 1, kHidden = 2 };
Startup GetStartup();
bool SetStartup(Startup startup);

}  // namespace desk

#endif  // RUNNER_DESK_H_
