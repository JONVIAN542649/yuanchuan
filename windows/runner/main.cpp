#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <ole2.h>

#include <cstdlib>
#include <cwchar>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // After an in-app update the new copy starts while the old one is still
  // exiting. Wait for it, otherwise the single-instance check below would see
  // the old mutex, hand off to the dying process and quit.
  if (command_line != nullptr) {
    const wchar_t* flag = wcsstr(command_line, L"--wait-pid=");
    if (flag != nullptr) {
      const DWORD old_pid = static_cast<DWORD>(_wtol(flag + 11));
      HANDLE old_process = ::OpenProcess(SYNCHRONIZE, FALSE, old_pid);
      if (old_process != nullptr) {
        ::WaitForSingleObject(old_process, 10000);
        ::CloseHandle(old_process);
      }
    }
  }

  // Single instance: a second launch (shortcut double-click) asks the running
  // one to show itself and re-add its tray icon, then quits.
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, FALSE, L"Local\\YuanChuan_SingleInstance_47653");
  if (instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    const UINT activate = ::RegisterWindowMessageW(L"YuanChuan.Activate.47653");
    ::AllowSetForegroundWindow(ASFW_ANY);
    ::PostMessageW(HWND_BROADCAST, activate, 0, 0);
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  // OLE（拖出文件需要）；它内部会以 STA 方式初始化 COM。
  ::OleInitialize(nullptr);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"原传", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::OleUninitialize();
  return EXIT_SUCCESS;
}
