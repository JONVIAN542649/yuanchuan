#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <windows.h>
#include <shellapi.h>

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that hosts a Flutter view, plus the tray icon and the global
// screenshot hotkey (keyboard RegisterHotKey only; the mouse side-button
// hook was removed entirely). All of these live on the main UI thread:
// Dart isolates are not pinned to an OS thread, so creating windows /
// hooks inside an isolate made the tray vanish and hotkeys flaky.
class FlutterWindow : public Win32Window {
 public:
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupNativeChannel();
  void HandleNativeCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  bool AddTrayIcon();
  void RemoveTrayIcon();
  void ShowTrayMenu();
  void ShowMainWindow();
  void Notify(const std::string& event);

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      native_channel_;
  NOTIFYICONDATAW nid_ = {};
  bool tray_wanted_ = false;
  HICON tray_icon_ = nullptr;
  UINT taskbar_created_msg_ = 0;
  UINT activate_msg_ = 0;
  bool wts_registered_ = false;
  bool suppress_next_clipboard_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
