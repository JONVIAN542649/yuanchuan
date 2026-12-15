#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

#include <ole2.h>
#include <shlobj.h>
#include <vector>

namespace {

constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kMouseHotkeyMessage = WM_APP + 2;
constexpr int kHotkeyId = 0x5943;
constexpr UINT_PTR kExitTimerId = 0x5945;
constexpr UINT_PTR kTrayCheckTimerId = 0x5946;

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

void SetMouseHook(int button) {
  g_mouse_button = button;
  if (button != 0 && g_mouse_hook == nullptr) {
    g_mouse_hook = ::SetWindowsHookExW(WH_MOUSE_LL, LowLevelMouseProc,
                                       ::GetModuleHandleW(nullptr), 0);
  } else if (button == 0 && g_mouse_hook != nullptr) {
    ::UnhookWindowsHookEx(g_mouse_hook);
    g_mouse_hook = nullptr;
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
  std::vector<PIDLIST_ABSOLUTE> absolute;
  for (const auto& path : paths) {
    PIDLIST_ABSOLUTE pidl = ::ILCreateFromPathW(path.c_str());
    if (pidl != nullptr) absolute.push_back(pidl);
  }
  bool ok = false;
  if (!absolute.empty()) {
    // 同一文件夹下的文件：父目录 + 子项。
    PIDLIST_ABSOLUTE parent = ::ILClone(absolute[0]);
    ::ILRemoveLastID(parent);
    std::vector<PCUITEMID_CHILD> children;
    for (auto* pidl : absolute) children.push_back(::ILFindLastID(pidl));
    IDataObject* data = nullptr;
    if (SUCCEEDED(::SHCreateDataObject(parent, static_cast<UINT>(children.size()),
                                       children.data(), nullptr, IID_PPV_ARGS(&data))) &&
        data != nullptr) {
      auto* source = new DropSource();
      DWORD effect = 0;
      const HRESULT hr = ::DoDragDrop(data, source, DROPEFFECT_COPY, &effect);
      ok = hr == DRAGDROP_S_DROP;
      source->Release();
      data->Release();
    }
    ::ILFree(parent);
  }
  for (auto* pidl : absolute) ::ILFree(pidl);
  return ok;
}

HICON LoadIconFile(const std::string& path) {
  if (path.empty()) return nullptr;
  const std::wstring wide = Utf8ToWide(path);
  return static_cast<HICON>(::LoadImageW(
      nullptr, wide.c_str(), IMAGE_ICON, ::GetSystemMetrics(SM_CXSMICON),
      ::GetSystemMetrics(SM_CYSMICON), LR_LOADFROMFILE));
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
  ::AppendMenuW(menu, MF_STRING, 2, L"显示悬浮条");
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
      Notify("bar");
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
    Notify("clipboard");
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
