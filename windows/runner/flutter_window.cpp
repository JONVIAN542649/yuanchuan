#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

#include <ole2.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <dwmapi.h>
#include <wtsapi32.h>
#include <vector>

namespace {

constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kMouseHotkeyMessage = WM_APP + 2;
constexpr int kHotkeyId = 0x5943;
constexpr UINT_PTR kExitTimerId = 0x5945;
constexpr UINT_PTR kTrayCheckTimerId = 0x5946;

// ── 截图“定格幕布” ──
// 截图进出时，原传窗口要在“原来大小”和“全屏”之间切换，切的那几帧画面不稳定，
// 就是看到的闪动。做法和微信一样：先用一张和屏幕一模一样的截图盖住整个屏幕
// （独立的置顶窗口，原生 GDI 直接画，不经过 Flutter），所有切换都在它后面完成，
// 准备好了再把它拿掉。用户全程只看到一张静止的画面。
HWND g_freeze = nullptr;
HBITMAP g_freeze_bmp = nullptr;
int g_freeze_w = 0;
int g_freeze_h = 0;

LRESULT CALLBACK FreezeProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
  if (msg == WM_ERASEBKGND) return 1;
  if (msg == WM_NCHITTEST) return HTTRANSPARENT;
  if (msg == WM_PAINT) {
    PAINTSTRUCT ps;
    HDC dc = ::BeginPaint(hwnd, &ps);
    if (g_freeze_bmp != nullptr) {
      HDC mem = ::CreateCompatibleDC(dc);
      HGDIOBJ old = ::SelectObject(mem, g_freeze_bmp);
      ::BitBlt(dc, 0, 0, g_freeze_w, g_freeze_h, mem, 0, 0, SRCCOPY);
      ::SelectObject(mem, old);
      ::DeleteDC(mem);
    }
    ::EndPaint(hwnd, &ps);
    return 0;
  }
  return ::DefWindowProcW(hwnd, msg, wparam, lparam);
}

void FreezeCapture() {
  if (g_freeze_bmp != nullptr) {
    ::DeleteObject(g_freeze_bmp);
    g_freeze_bmp = nullptr;
  }
  g_freeze_w = ::GetSystemMetrics(SM_CXSCREEN);
  g_freeze_h = ::GetSystemMetrics(SM_CYSCREEN);
  HDC screen = ::GetDC(nullptr);
  HDC mem = ::CreateCompatibleDC(screen);
  g_freeze_bmp = ::CreateCompatibleBitmap(screen, g_freeze_w, g_freeze_h);
  HGDIOBJ old = ::SelectObject(mem, g_freeze_bmp);
  ::BitBlt(mem, 0, 0, g_freeze_w, g_freeze_h, screen, 0, 0,
           SRCCOPY | CAPTUREBLT);
  ::SelectObject(mem, old);
  ::DeleteDC(mem);
  ::ReleaseDC(nullptr, screen);
}

void FreezeShow() {
  if (g_freeze_bmp == nullptr) return;
  if (g_freeze == nullptr) {
    WNDCLASSW wc = {};
    wc.lpfnWndProc = FreezeProc;
    wc.hInstance = ::GetModuleHandleW(nullptr);
    wc.lpszClassName = L"YuanChuanFreeze";
    ::RegisterClassW(&wc);
    g_freeze = ::CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, L"YuanChuanFreeze",
        L"", WS_POPUP, 0, 0, g_freeze_w, g_freeze_h, nullptr, nullptr,
        ::GetModuleHandleW(nullptr), nullptr);
    BOOL off = TRUE;
    ::DwmSetWindowAttribute(g_freeze, DWMWA_TRANSITIONS_FORCEDISABLED, &off,
                            sizeof(off));
  }
  ::SetWindowPos(g_freeze, HWND_TOPMOST, 0, 0, g_freeze_w, g_freeze_h,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
  ::InvalidateRect(g_freeze, nullptr, FALSE);
  ::UpdateWindow(g_freeze);
  ::DwmFlush();  // 等这张图真的显示到屏幕上
}

void FreezeHide(bool release) {
  if (g_freeze != nullptr) ::ShowWindow(g_freeze, SW_HIDE);
  if (release && g_freeze_bmp != nullptr) {
    ::DeleteObject(g_freeze_bmp);
    g_freeze_bmp = nullptr;
  }
}

HHOOK g_mouse_hook = nullptr;
HWND g_hook_target = nullptr;
int g_mouse_button = 0;  // 0 = off, 1 = XBUTTON1 (back), 2 = XBUTTON2 (forward)

LRESULT CALLBACK LowLevelMouseProc(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION && g_mouse_button != 0) {
    const UINT msg = static_cast<UINT>(wparam);
    if (msg == WM_XBUTTONDOWN || msg == WM_XBUTTONUP) {
      const auto* info = reinterpret_cast<const MSLLHOOKSTRUCT*>(lparam);
      const int button = HIWORD(info->mouseData) == XBUTTON1 ? 1 : 2;
      if (button == g_mouse_button) {
        if (msg == WM_XBUTTONDOWN && g_hook_target != nullptr) {
          ::PostMessageW(g_hook_target, kMouseHotkeyMessage, 0, 0);
        }
        return 1;  // swallow: the bound side button no longer navigates back
      }
    }
  }
  return ::CallNextHookEx(g_mouse_hook, code, wparam, lparam);
}

// 低级鼠标钩子必须放在单独的线程里：钩子回调在“装钩子的线程”上执行，
// 以前装在界面线程，截图时界面在忙着画全屏画面，每次鼠标移动都要排队等它，
// 整个系统的鼠标都会变慢、发涩。独立线程只做钩子，永远及时响应。
DWORD g_hook_thread_id = 0;
HANDLE g_hook_thread = nullptr;

DWORD WINAPI MouseHookThread(LPVOID) {
  g_mouse_hook = ::SetWindowsHookExW(WH_MOUSE_LL, LowLevelMouseProc,
                                     ::GetModuleHandleW(nullptr), 0);
  MSG msg;
  while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
  }
  if (g_mouse_hook != nullptr) {
    ::UnhookWindowsHookEx(g_mouse_hook);
    g_mouse_hook = nullptr;
  }
  return 0;
}

void SetMouseHook(int button) {
  g_mouse_button = button;
  if (button != 0 && g_hook_thread == nullptr) {
    g_hook_thread = ::CreateThread(nullptr, 0, MouseHookThread, nullptr, 0,
                                   &g_hook_thread_id);
  } else if (button == 0 && g_hook_thread != nullptr) {
    ::PostThreadMessageW(g_hook_thread_id, WM_QUIT, 0, 0);
    ::WaitForSingleObject(g_hook_thread, 2000);
    ::CloseHandle(g_hook_thread);
    g_hook_thread = nullptr;
    g_hook_thread_id = 0;
  }
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                         static_cast<int>(text.size()),
                                         nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        out.data(), size);
  return out;
}

const flutter::EncodableValue* FindArg(const flutter::EncodableValue* args,
                                       const char* key) {
  if (args == nullptr) return nullptr;
  const auto* map = std::get_if<flutter::EncodableMap>(args);
  if (map == nullptr) return nullptr;
  const auto it = map->find(flutter::EncodableValue(std::string(key)));
  return it == map->end() ? nullptr : &it->second;
}

std::string ArgString(const flutter::EncodableValue* args, const char* key) {
  const auto* value = FindArg(args, key);
  if (value == nullptr) return std::string();
  const auto* text = std::get_if<std::string>(value);
  return text == nullptr ? std::string() : *text;
}

int ArgInt(const flutter::EncodableValue* args, const char* key) {
  const auto* value = FindArg(args, key);
  if (value == nullptr) return 0;
  if (const auto* v32 = std::get_if<int32_t>(value)) return *v32;
  if (const auto* v64 = std::get_if<int64_t>(value)) {
    return static_cast<int>(*v64);
  }
  return 0;
}

bool ArgBool(const flutter::EncodableValue* args, const char* key) {
  const auto* value = FindArg(args, key);
  if (value == nullptr) return false;
  if (const auto* vb = std::get_if<bool>(value)) return *vb;
  if (const auto* v32 = std::get_if<int32_t>(value)) return *v32 != 0;
  if (const auto* v64 = std::get_if<int64_t>(value)) return *v64 != 0;
  return false;
}

void WriteClipboardDword(const wchar_t* format_name, DWORD value) {
  const UINT fmt = ::RegisterClipboardFormatW(format_name);
  if (fmt == 0) return;
  HGLOBAL mem = ::GlobalAlloc(GMEM_MOVEABLE, sizeof(DWORD));
  if (mem == nullptr) return;
  void* ptr = ::GlobalLock(mem);
  if (ptr != nullptr) {
    ::memcpy(ptr, &value, sizeof(DWORD));
    ::GlobalUnlock(mem);
    if (::SetClipboardData(fmt, mem) == nullptr) {
      ::GlobalFree(mem);
    }
  } else {
    ::GlobalFree(mem);
  }
}

// ---- 把文件拖出窗口（拖到桌面 / 微信 / 资源管理器） ----
class DropSource : public IDropSource {
 public:
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** out) override {
    if (riid == IID_IUnknown || riid == IID_IDropSource) {
      *out = static_cast<IDropSource*>(this);
      AddRef();
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG left = --refs_;
    if (left == 0) delete this;
    return left;
  }
  HRESULT STDMETHODCALLTYPE QueryContinueDrag(BOOL escape, DWORD keys) override {
    if (escape) return DRAGDROP_S_CANCEL;
    if (!(keys & MK_LBUTTON)) return DRAGDROP_S_DROP;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE GiveFeedback(DWORD) override {
    return DRAGDROP_S_USEDEFAULTCURSORS;
  }

 private:
  ULONG refs_ = 1;
};

// 用 Shell 生成文件的 IDataObject（和在资源管理器里拖文件完全一样）。
bool DragFilesOut(const std::vector<std::wstring>& paths) {
  if (paths.empty()) return false;
  // Each item keeps its own absolute path, including selections across folders.
  std::vector<PCIDLIST_ABSOLUTE> absolute;
  for (const auto& path : paths) {
    PIDLIST_ABSOLUTE pidl = ::ILCreateFromPathW(path.c_str());
    if (!pidl) break;
    absolute.push_back(pidl);
  }
  IShellItemArray* items = nullptr;
  HRESULT hr = absolute.size() == paths.size()
      ? ::SHCreateShellItemArrayFromIDLists(static_cast<UINT>(absolute.size()),
                                           absolute.data(), &items)
      : E_FAIL;
  for (auto* pidl : absolute) ::ILFree(const_cast<PIDLIST_ABSOLUTE>(pidl));
  if (FAILED(hr) || !items) return false;

  IDataObject* data = nullptr;
  hr = items->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(&data));
  items->Release();
  if (FAILED(hr) || !data) return false;
  auto* source = new DropSource();
  DWORD effect = DROPEFFECT_NONE;
  hr = ::DoDragDrop(data, source, DROPEFFECT_COPY, &effect);
  const bool ok = hr == DRAGDROP_S_DROP && (effect & DROPEFFECT_COPY) != 0;
  source->Release();
  data->Release();
  return ok;
}

HICON LoadIconFile(const std::string& path) {
  if (path.empty()) return nullptr;
  const std::wstring wide = Utf8ToWide(path);
  return static_cast<HICON>(::LoadImageW(
      nullptr, wide.c_str(), IMAGE_ICON, ::GetSystemMetrics(SM_CXSMICON),
      ::GetSystemMetrics(SM_CYSMICON), LR_LOADFROMFILE));
}

bool IsTaskbarLight() {
  DWORD value = 0;
  DWORD size = sizeof(value);
  const LONG status = ::RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
  return status == ERROR_SUCCESS && value != 0;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetupNativeChannel();

  HWND hwnd = GetHandle();
  g_hook_target = hwnd;
  taskbar_created_msg_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  activate_msg_ = ::RegisterWindowMessageW(L"YuanChuan.Activate.47653");
  if (hwnd != nullptr) {
    ::ChangeWindowMessageFilterEx(hwnd, taskbar_created_msg_, MSGFLT_ALLOW,
                                  nullptr);
    ::ChangeWindowMessageFilterEx(hwnd, activate_msg_, MSGFLT_ALLOW, nullptr);
    wts_registered_ =
        ::WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION) != FALSE;
  }

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  tray_wanted_ = false;
  RemoveTrayIcon();
  SetMouseHook(0);
  HWND hwnd = GetHandle();
  if (hwnd != nullptr) {
    ::UnregisterHotKey(hwnd, kHotkeyId);
    ::KillTimer(hwnd, kTrayCheckTimerId);
    ::RemoveClipboardFormatListener(hwnd);
    if (wts_registered_) {
      ::WTSUnRegisterSessionNotification(hwnd);
      wts_registered_ = false;
    }
  }
  if (tray_icon_ != nullptr) {
    ::DestroyIcon(tray_icon_);
    tray_icon_ = nullptr;
  }
  native_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SetupNativeChannel() {
  native_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "yuanchuan/native",
          &flutter::StandardMethodCodec::GetInstance());
  native_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleNativeCall(call, std::move(result)); });
}

void FlutterWindow::HandleNativeCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const flutter::EncodableValue* args = call.arguments();
  HWND hwnd = GetHandle();

  if (method == "freezeCapture") {
    FreezeCapture();
    result->Success();
    return;
  }
  if (method == "freezeShow") {
    FreezeShow();
    result->Success();
    return;
  }
  if (method == "freezeHide") {
    FreezeHide(ArgInt(args, "release") != 0);
    result->Success();
    return;
  }
  if (method == "raiseTop") {
    // 把原传（已画好的截图界面）放到幕布上面，再撤幕布。
    ::SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    ::DwmFlush();
    result->Success();
    return;
  }
  if (method == "isElevated") {
    result->Success(flutter::EncodableValue(::IsUserAnAdmin() != FALSE));
    return;
  }
  if (method == "runElevated") {
    // 只弹一次 UAC：直接以管理员身份运行脚本文件（不走 PowerShell 套娃）。
    const std::wstring file = Utf8ToWide(ArgString(args, "file"));
    const std::wstring params = Utf8ToWide(ArgString(args, "params"));
    SHELLEXECUTEINFOW info = {};
    info.cbSize = sizeof(info);
    info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
    info.hwnd = hwnd;
    info.lpVerb = L"runas";
    info.lpFile = file.c_str();
    info.lpParameters = params.c_str();
    info.nShow = ArgInt(args, "visible") ? SW_SHOWNORMAL : SW_HIDE;
    if (!::ShellExecuteExW(&info)) {
      const DWORD error = ::GetLastError();
      result->Success(flutter::EncodableValue(
          static_cast<int>(error == ERROR_CANCELLED ? 1223 : -2)));
      return;
    }
    if (info.hProcess != nullptr) ::CloseHandle(info.hProcess);
    result->Success(flutter::EncodableValue(0));
    return;
  }
  if (method == "trayShow") {
    HICON icon = LoadIconFile(ArgString(args, "icon"));
    if (icon != nullptr) {
      if (tray_icon_ != nullptr) ::DestroyIcon(tray_icon_);
      tray_icon_ = icon;
    }
    const std::wstring tip = Utf8ToWide(ArgString(args, "tip"));
    nid_.cbSize = static_cast<DWORD>(sizeof(NOTIFYICONDATAW));
    nid_.hWnd = hwnd;
    nid_.uID = 1;
    nid_.uCallbackMessage = kTrayMessage;
    nid_.hIcon =
        tray_icon_ != nullptr ? tray_icon_ : ::LoadIconW(nullptr, IDI_APPLICATION);
    wcsncpy_s(nid_.szTip, tip.c_str(), _TRUNCATE);
    tray_wanted_ = true;
    const bool ok = AddTrayIcon();
    // Watchdog: if Explorer drops the icon for any reason, put it back.
    if (hwnd != nullptr) ::SetTimer(hwnd, kTrayCheckTimerId, 8000, nullptr);
    result->Success(flutter::EncodableValue(ok));
    return;
  }
  if (method == "traySetIcon") {
    HICON icon = LoadIconFile(ArgString(args, "icon"));
    if (icon != nullptr) {
      HICON old = tray_icon_;
      tray_icon_ = icon;
      nid_.hIcon = icon;
      nid_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
      if (tray_wanted_ && ::Shell_NotifyIconW(NIM_MODIFY, &nid_) == FALSE) {
        AddTrayIcon();
      }
      if (old != nullptr) ::DestroyIcon(old);
    }
    result->Success();
    return;
  }
  if (method == "isTaskbarLight") {
    result->Success(flutter::EncodableValue(IsTaskbarLight()));
    return;
  }
  if (method == "traySetTip") {
    const std::wstring tip = Utf8ToWide(ArgString(args, "tip"));
    wcsncpy_s(nid_.szTip, tip.c_str(), _TRUNCATE);
    nid_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    if (tray_wanted_) ::Shell_NotifyIconW(NIM_MODIFY, &nid_);
    result->Success();
    return;
  }
  if (method == "trayBalloon") {
    const std::wstring title = Utf8ToWide(ArgString(args, "title"));
    const std::wstring text = Utf8ToWide(ArgString(args, "message"));
    wcsncpy_s(nid_.szInfoTitle, title.c_str(), _TRUNCATE);
    wcsncpy_s(nid_.szInfo, text.c_str(), _TRUNCATE);
    nid_.dwInfoFlags = NIIF_NONE;
    nid_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_INFO;
    if (tray_wanted_) ::Shell_NotifyIconW(NIM_MODIFY, &nid_);
    nid_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    result->Success();
    return;
  }
  if (method == "trayHide") {
    tray_wanted_ = false;
    RemoveTrayIcon();
    result->Success();
    return;
  }
  if (method == "setHotkey") {
    const int mods = ArgInt(args, "mods");
    const int vk = ArgInt(args, "vk");
    bool ok = true;
    if (hwnd != nullptr) {
      ::UnregisterHotKey(hwnd, kHotkeyId);
      if (vk > 0) {
        ok = ::RegisterHotKey(hwnd, kHotkeyId,
                              static_cast<UINT>(mods) | MOD_NOREPEAT,
                              static_cast<UINT>(vk)) != FALSE;
      }
    }
    result->Success(flutter::EncodableValue(ok));
    return;
  }
  if (method == "setMouseHotkey") {
    SetMouseHook(ArgInt(args, "button"));
    result->Success(
        flutter::EncodableValue(g_mouse_button == 0 || g_mouse_hook != nullptr));
    return;
  }
  if (method == "armExit") {
    // Hard fallback: whatever Dart is doing, the process ends in 4 seconds.
    if (hwnd != nullptr) ::SetTimer(hwnd, kExitTimerId, 4000, nullptr);
    result->Success();
    return;
  }
  if (method == "dragFiles") {
    // 拖出文件：args = 路径列表。拖放结束（放下或取消）后才返回。
    std::vector<std::wstring> paths;
    if (args != nullptr) {
      if (const auto* list = std::get_if<flutter::EncodableList>(args)) {
        for (const auto& value : *list) {
          if (const auto* text = std::get_if<std::string>(&value)) {
            paths.push_back(Utf8ToWide(*text));
          }
        }
      }
    }
    // DoDragDrop 需要鼠标处于按下状态，此时 Flutter 正持有捕获，先释放。
    ::ReleaseCapture();
    const bool dropped = DragFilesOut(paths);
    result->Success(flutter::EncodableValue(dropped));
    return;
  }
  if (method == "watchClipboard") {
    if (hwnd != nullptr) ::AddClipboardFormatListener(hwnd);
    result->Success();
    return;
  }
  if (method == "setCaptureProtected") {
    if (hwnd == nullptr) {
      result->Success(flutter::EncodableValue("none"));
      return;
    }
    const bool enabled = ArgBool(args, "enabled");
    if (!enabled) {
      ::SetWindowDisplayAffinity(hwnd, 0);
      result->Success(flutter::EncodableValue("none"));
      return;
    }
    if (::SetWindowDisplayAffinity(hwnd, 0x00000011) != FALSE) {
      result->Success(flutter::EncodableValue("exclude"));
    } else if (::SetWindowDisplayAffinity(hwnd, 0x00000001) != FALSE) {
      result->Success(flutter::EncodableValue("monitor"));
    } else {
      result->Success(flutter::EncodableValue("none"));
    }
    return;
  }
  if (method == "copyVaultSecret") {
    std::wstring wide = Utf8ToWide(ArgString(args, "text"));
    bool ok = false;
    if (hwnd != nullptr && ::OpenClipboard(hwnd) != FALSE) {
      ::EmptyClipboard();
      const size_t bytes = (wide.size() + 1) * sizeof(wchar_t);
      HGLOBAL mem = ::GlobalAlloc(GMEM_MOVEABLE, bytes);
      if (mem != nullptr) {
        void* ptr = ::GlobalLock(mem);
        if (ptr != nullptr) {
          ::memcpy(ptr, wide.c_str(), bytes);
          ::GlobalUnlock(mem);
          if (::SetClipboardData(CF_UNICODETEXT, mem) != nullptr) {
            ok = true;
          } else {
            ::GlobalFree(mem);
          }
        } else {
          ::GlobalFree(mem);
        }
      }
      if (ok) {
        WriteClipboardDword(L"ExcludeClipboardContentFromMonitorProcessing", 1);
        WriteClipboardDword(L"CanIncludeInClipboardHistory", 0);
        WriteClipboardDword(L"CanUploadClipboardDataToCloud", 0);
        suppress_next_clipboard_ = true;
      }
      ::CloseClipboard();
      if (ok) {
        vault_clipboard_seq_ = ::GetClipboardSequenceNumber();
      }
    }
    if (!wide.empty()) {
      ::SecureZeroMemory(&wide[0], wide.size() * sizeof(wchar_t));
    }
    result->Success(flutter::EncodableValue(ok));
    return;
  }
  if (method == "clearVaultClipboard") {
    if (hwnd != nullptr && vault_clipboard_seq_ != 0 &&
        ::GetClipboardSequenceNumber() == vault_clipboard_seq_ &&
        ::OpenClipboard(hwnd) != FALSE) {
      ::EmptyClipboard();
      suppress_next_clipboard_ = true;
      ::CloseClipboard();
      vault_clipboard_seq_ = 0;
    }
    result->Success();
    return;
  }
  if (method == "showWindow") {
    ShowMainWindow();
    result->Success();
    return;
  }
  result->NotImplemented();
}

bool FlutterWindow::AddTrayIcon() {
  if (!tray_wanted_ || nid_.hWnd == nullptr) return false;
  nid_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  ::Shell_NotifyIconW(NIM_DELETE, &nid_);
  return ::Shell_NotifyIconW(NIM_ADD, &nid_) != FALSE;
}

void FlutterWindow::RemoveTrayIcon() {
  if (nid_.hWnd != nullptr) ::Shell_NotifyIconW(NIM_DELETE, &nid_);
}

void FlutterWindow::ShowMainWindow() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  ::ShowWindow(hwnd, ::IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  HMENU menu = ::CreatePopupMenu();
  if (hwnd == nullptr || menu == nullptr) return;
  ::AppendMenuW(menu, MF_STRING, 1, L"显示主界面");
  ::AppendMenuW(menu, MF_STRING, 2, L"显示悬浮小窗");
  ::AppendMenuW(menu, MF_STRING, 4, L"截图");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, 3, L"退出");
  POINT point;
  ::GetCursorPos(&point);
  ::SetForegroundWindow(hwnd);
  const int command = static_cast<int>(::TrackPopupMenu(
      menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY, point.x, point.y,
      0, hwnd, nullptr));
  ::PostMessageW(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  switch (command) {
    case 1:
      ShowMainWindow();
      Notify("open");
      break;
    case 2:
      Notify("panel");
      break;
    case 3:
      ::SetTimer(hwnd, kExitTimerId, 4000, nullptr);
      Notify("exit");
      break;
    case 4:
      Notify("screenshot");
      break;
    default:
      break;
  }
}

void FlutterWindow::Notify(const std::string& event) {
  if (native_channel_) {
    native_channel_->InvokeMethod(
        "event", std::make_unique<flutter::EncodableValue>(event));
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kTrayMessage) {
    const UINT event = LOWORD(lparam);
    if (event == WM_LBUTTONUP || event == WM_LBUTTONDBLCLK) {
      ShowMainWindow();
      Notify("open");
    } else if (event == WM_RBUTTONUP || event == WM_CONTEXTMENU) {
      ShowTrayMenu();
    }
    return 0;
  }
  if (message == WM_HOTKEY && static_cast<int>(wparam) == kHotkeyId) {
    Notify("screenshot");
    return 0;
  }
  if (message == WM_CLIPBOARDUPDATE) {
    if (suppress_next_clipboard_) {
      suppress_next_clipboard_ = false;
      return 0;
    }
    Notify("clipboard");
    return 0;
  }
  if (message == WM_WTSSESSION_CHANGE &&
      (wparam == WTS_SESSION_LOCK || wparam == WTS_SESSION_LOGOFF)) {
    Notify("session_lock");
    return 0;
  }
  if (message == WM_POWERBROADCAST && wparam == PBT_APMSUSPEND) {
    Notify("session_lock");
    return 0;
  }
  if (message == kMouseHotkeyMessage) {
    Notify("screenshot");
    return 0;
  }
  if (message == WM_TIMER) {
    if (wparam == kExitTimerId) {
      RemoveTrayIcon();
      ::ExitProcess(0);
    }
    if (wparam == kTrayCheckTimerId) {
      if (tray_wanted_ && ::Shell_NotifyIconW(NIM_MODIFY, &nid_) == FALSE) {
        AddTrayIcon();
      }
      return 0;
    }
  }
  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_) {
    AddTrayIcon();
    return 0;
  }
  if (activate_msg_ != 0 && message == activate_msg_) {
    AddTrayIcon();
    ShowMainWindow();
    Notify("open");
    return 0;
  }
  if (message == WM_SETTINGCHANGE && lparam != 0) {
    const wchar_t* area = reinterpret_cast<const wchar_t*>(lparam);
    if (::wcscmp(area, L"ImmersiveColorSet") == 0) {
      Notify("theme");
    }
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
