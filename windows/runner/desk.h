#ifndef RUNNER_DESK_H_
#define RUNNER_DESK_H_

#include <windows.h>

#include <functional>
#include <string>

// What makes Ember at home on a desktop: its icon beside the clock, a window
// that opens where it was left, and starting with Windows.
namespace desk {

// Sent by a second Ember to the first. wparam is one of the commands below.
UINT CommandMessage();
constexpr WPARAM kShow = 0;
constexpr WPARAM kQuit = 1;
constexpr WPARAM kNewTask = 2;
constexpr WPARAM kNewNote = 3;
constexpr WPARAM kAddExpense = 4;

// The name the app knows a quick-capture command by ("task", "note" or
// "expense"), or nullptr for the other commands.
const char* ActionOf(WPARAM command);

// The command a --new-task, --new-note or --add-expense asks for, or kShow.
WPARAM CommandOf(const std::string& argument);

// Puts the quick-capture items in the menu of the taskbar button and the Start
// menu. They start Ember with one of the arguments above.
void SetJumpList();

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

  // Called when a quick-capture item is picked from the tray menu
  // ("task", "note", or "expense").
  void SetActionHandler(std::function<void(const std::string&)> on_action);

  // Shows the menu at the mouse. For quick-capture items, shows and foregrounds
  // the window and invokes the action handler if set. Returns kShow, kQuit,
  // kNewTask, kNewNote, kAddExpense, or -1 for none.
  int ShowMenu(HWND window) const;

  // Shows the menu at the mouse. Returns kShow, kQuit, kNewTask, kNewNote,
  // kAddExpense, or -1 for none.
  static int Menu(HWND window);

 private:
  HWND window_ = nullptr;
  bool shown_ = false;
  std::function<void(const std::string&)> on_action_;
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
