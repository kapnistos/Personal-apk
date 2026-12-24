#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "desk.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|. When
  // |hidden|, it starts as only an icon beside the clock. |action| is what to
  // open first ("task", "note" or "expense"), or nullptr.
  FlutterWindow(const flutter::DartProject& project, bool hidden,
                const char* action);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Shows the window and brings it forward.
  void ComeForward();

  // Asks the app to open a quick-capture item, as soon as it can.
  void SendAction(const std::string& action);

  // Really closes Ember, whatever closing the window does.
  void Quit();

  // The icon is there while closing keeps Ember open, and while the window is
  // hidden.
  void UpdateTray();

  void HandleCall(const flutter::MethodCall<flutter::EncodableValue>& call,
                  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                      result);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  desk::TrayIcon tray_;

  // Out of sight on purpose: started that way, or closed to the icon.
  bool hidden_;
  bool maximize_ = false;
  bool close_to_tray_ = false;
  bool quitting_ = false;

  // Picked before the app was ready for it.
  std::string waiting_action_;
  bool takes_actions_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
