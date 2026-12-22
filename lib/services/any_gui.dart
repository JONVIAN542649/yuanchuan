import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

import 'any_harness.dart';
import 'any_security.dart';

/// Bug 3 [2] Windows GUI 自动化：
/// - 优先 Windows UIA 控件树定位（Per-Monitor DPI 感知）；
/// - 像素坐标兜底（SetCursorPos + SendInput）；
/// - 内置全局急停开关（[emergencyStop] / Esc 键 / 屏幕左上角 Failsafe (0,0)）。
class AnyGuiAutomation {
  AnyGuiAutomation._();

  static bool emergencyStop = false;

  /// PowerShell UIA 脚本头部：启用 Per-Monitor DPI v2，保证高分屏缩放下控件坐标与 SetCursorPos 物理像素一致。
  static const String _dpiAwarenessPrelude = r'''
try {
  Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class YcDpi { [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx); }' -ErrorAction Stop
  [YcDpi]::SetProcessDpiAwarenessContext([IntPtr]::new(-4)) | Out-Null
} catch {}
''';

  static bool checkFailSafeTriggered() {
    if (emergencyStop) return true;
    if (!Platform.isWindows) return false;
    try {
      // Esc 按下视为急停
      if ((win32.GetAsyncKeyState(win32.VK_ESCAPE) & 0x8000) != 0) {
        return true;
      }
      final pt = calloc<win32.POINT>();
      try {
        if (win32.GetCursorPos(pt) != 0 && pt.ref.x <= 2 && pt.ref.y <= 2) {
          return true;
        }
      } finally {
        calloc.free(pt);
      }
    } catch (_) {}
    return false;
  }

  static Future<String> inspect({
    String? windowTitle,
    int maxDepth = 3,
    AnyCancellation? cancellation,
  }) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('GUI 自动化仅支持 Windows');
    }
    if (checkFailSafeTriggered()) {
      return '已触发全局急停，GUI 检查已中止。';
    }
    final titleFilter = (windowTitle ?? '').replaceAll("'", "''");
    final depth = maxDepth.clamp(1, 5);
    final script = '''
\$ErrorActionPreference = 'Stop'
$_dpiAwarenessPrelude
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
\$root = [System.Windows.Automation.AutomationElement]::RootElement
\$cond = [System.Windows.Automation.Condition]::TrueCondition
\$wins = \$root.FindAll([System.Windows.Automation.TreeScope]::Children, \$cond)
\$out = @()
if ('$titleFilter' -eq '') {
  foreach (\$w in \$wins) {
    \$n = \$w.Current.Name
    if ([string]::IsNullOrWhiteSpace(\$n)) { continue }
    \$r = \$w.Current.BoundingRectangle
    \$out += @{ name = \$n; type = \$w.Current.ControlType.ProgrammaticName; rect = "\$([int]\$r.X),\$([int]\$r.Y),\$([int]\$r.Width)x\$([int]\$r.Height)" }
    if (\$out.Count -ge 40) { break }
  }
} else {
  \$target = \$null
  foreach (\$w in \$wins) {
    if (\$w.Current.Name -like '*$titleFilter*') { \$target = \$w; break }
  }
  if (\$null -ne \$target) {
    function Walk(\$el, \$d) {
      if (\$d -gt $depth -or \$out.Count -ge 60) { return }
      \$c = \$el.Current
      if (-not [string]::IsNullOrWhiteSpace(\$c.Name) -or -not [string]::IsNullOrWhiteSpace(\$c.AutomationId)) {
        \$r = \$c.BoundingRectangle
        \$script:out += @{ name = \$c.Name; id = \$c.AutomationId; type = \$c.ControlType.ProgrammaticName; rect = "\$([int]\$r.X),\$([int]\$r.Y),\$([int]\$r.Width)x\$([int]\$r.Height)" }
      }
      \$children = \$el.FindAll([System.Windows.Automation.TreeScope]::Children, \$cond)
      foreach (\$ch in \$children) { Walk \$ch (\$d + 1) }
    }
    Walk \$target 0
  }
}
\$out | ConvertTo-Json -Compress -Depth 3
''';
    return _runPowerShell(script, cancellation: cancellation);
  }

  static Future<String> perform({
    required String action,
    String? windowTitle,
    String? controlName,
    String? automationId,
    double? x,
    double? y,
    String? text,
    AnyCancellation? cancellation,
  }) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('GUI 自动化仅支持 Windows');
    }
    if (checkFailSafeTriggered()) {
      return '已触发全局急停，GUI 操作已中止。';
    }
    final act = action.trim().toLowerCase();
    if (act == 'click' && x != null && y != null && (controlName ?? '').isEmpty) {
      return _clickPixel(x.round(), y.round());
    }
    final titleFilter = (windowTitle ?? '').replaceAll("'", "''");
    final ctrlName = (controlName ?? '').replaceAll("'", "''");
    final autoId = (automationId ?? '').replaceAll("'", "''");
    final inputText = (text ?? '').replaceAll("'", "''");
    final script = '''
\$ErrorActionPreference = 'Stop'
$_dpiAwarenessPrelude
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
\$root = [System.Windows.Automation.AutomationElement]::RootElement
\$scope = \$root
if ('$titleFilter' -ne '') {
  foreach (\$w in \$root.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
    if (\$w.Current.Name -like '*$titleFilter*') { \$scope = \$w; break }
  }
}
\$el = \$null
if ('$autoId' -ne '') {
  \$c = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, '$autoId')
  \$el = \$scope.FindFirst([System.Windows.Automation.TreeScope]::Descendants, \$c)
}
if (\$null -eq \$el -and '$ctrlName' -ne '') {
  \$c = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, '$ctrlName')
  \$el = \$scope.FindFirst([System.Windows.Automation.TreeScope]::Descendants, \$c)
}
if (\$null -eq \$el) {
  Write-Output '未找到匹配 UIA 控件'
  exit 1
}
if ('$act' -eq 'invoke' -or '$act' -eq 'click') {
  \$p = \$null
  if (\$el.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]\$p)) {
    \$p.Invoke()
    Write-Output '已通过 UIA Invoke 触发控件'
  } else {
    \$r = \$el.Current.BoundingRectangle
    Write-Output "UIA_FALLBACK_CLICK:\$([int](\$r.X + \$r.Width / 2)),\$([int](\$r.Y + \$r.Height / 2))"
  }
} elseif ('$act' -eq 'set_text') {
  \$p = \$null
  if (\$el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]\$p)) {
    \$p.SetValue('$inputText')
    Write-Output '已通过 UIA ValuePattern 写入文本'
  } else {
    Write-Output '控件不支持 ValuePattern'
    exit 2
  }
} else {
  Write-Output '不支持的 GUI 动作：$act'
  exit 3
}
''';
    final res = await _runPowerShell(script, cancellation: cancellation);
    final match = RegExp(r'UIA_FALLBACK_CLICK:(\d+),(\d+)').firstMatch(res);
    if (match != null) {
      return _clickPixel(int.parse(match[1]!), int.parse(match[2]!));
    }
    return res;
  }

  static String _clickPixel(int x, int y) {
    if (checkFailSafeTriggered()) {
      return '已触发全局急停，GUI 点击已中止。';
    }
    win32.SetCursorPos(x, y);
    final inputs = calloc<win32.INPUT>(2);
    try {
      inputs[0].type = win32.INPUT_MOUSE;
      inputs[0].mi.dwFlags = win32.MOUSEEVENTF_LEFTDOWN;
      inputs[1].type = win32.INPUT_MOUSE;
      inputs[1].mi.dwFlags = win32.MOUSEEVENTF_LEFTUP;
      win32.SendInput(2, inputs, sizeOf<win32.INPUT>());
    } finally {
      calloc.free(inputs);
    }
    return '已点击坐标 ($x, $y)';
  }

  static Future<String> _runPowerShell(
    String script, {
    AnyCancellation? cancellation,
  }) async {
    final proc = await Process.start(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-Command', script],
      includeParentEnvironment: false,
      environment: AnySecurity.sanitizeChildEnvironment(Platform.environment),
    );
    cancellation?.command = proc;
    final outFuture =
        proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    final errFuture =
        proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
    final code = await proc.exitCode.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        proc.kill();
        return -1;
      },
    );
    cancellation?.command = null;
    final out = '${await outFuture}${await errFuture}'.trim();
    return code == 0 ? (out.isEmpty ? '[]' : out) : 'GUI 执行失败($code)：$out';
  }
}
