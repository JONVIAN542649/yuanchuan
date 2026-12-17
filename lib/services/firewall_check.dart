import 'dart:convert';
import 'dart:io';

import 'windows_setup.dart';

/// Windows 入站防火墙自检。
///
/// 背景：电脑连手机热点等网络时常被 Windows 判为“公用网络”，而首次启动时的
/// 防火墙放行通常只勾了“专用网络”，结果手机 → 电脑的入站连接（TCP 47654）
/// 全被拦截，电脑 → 手机却正常（出站不受限），表现为单向不通。
///
/// 这里只做只读检测；修复需用户点按钮、经 UAC 提权添加两条 Profile=Any 规则，
/// 不在启动时弹窗（保持“零弹窗”约定）。
class FirewallStatus {
  const FirewallStatus({
    required this.publicNetworks,
    required this.hasTcpRule,
    required this.hasUdpRule,
    this.hasRemoteTcpRule = true,
    this.hasRemoteUdpRule = true,
  });

  /// 当前被判为“公用”的网络名（如手机热点名）。
  final List<String> publicNetworks;
  final bool hasTcpRule;
  final bool hasUdpRule;
  final bool hasRemoteTcpRule;
  final bool hasRemoteUdpRule;

  bool get transferRulesReady => hasTcpRule && hasUdpRule;
  bool get remoteRulesReady => hasRemoteTcpRule && hasRemoteUdpRule;
  bool get rulesReady => transferRulesReady && remoteRulesReady;

  /// 需要提示：缺少端口放行规则。已加 Profile=Any 规则时即使是公用网络也不提示。
  bool get needsAttention => !rulesReady;

  String get message {
    final buffer = StringBuffer('手机可能无法连接本机：');
    if (publicNetworks.isNotEmpty) {
      buffer.write('当前网络“${publicNetworks.join('、')}”被 Windows 识别为公用网络，');
    }
    final missing = <String>[
      if (!transferRulesReady) '文件传输端口 TCP 47654 / UDP 47653',
      if (!remoteRulesReady) '远程桌面端口 TCP 47984,47989,47990,48010 / UDP 47998-48000',
    ];
    buffer.write('${missing.join('、')} 尚未放行。');
    return buffer.toString();
  }
}

class FirewallCheck {
  FirewallCheck._();

  static const tcpRuleName = 'YuanChuan TCP';
  static const udpRuleName = 'YuanChuan UDP';
  static const remoteTcpRuleName = 'YuanChuan Remote TCP';
  static const remoteUdpRuleName = 'YuanChuan Remote UDP';

  static const _probeScript = r"""
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'
$profiles = @(Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq 'Public' } | ForEach-Object { $_.Name })
function HasRule($name, $proto, $port) {
  $rules = Get-NetFirewallRule -DisplayName $name | Where-Object { $_.Enabled -eq 'True' -and $_.Direction -eq 'Inbound' -and $_.Action -eq 'Allow' }
  foreach ($r in $rules) {
    $f = $r | Get-NetFirewallPortFilter
    $actual = (@($f.LocalPort) | ForEach-Object { "$_" } | Sort-Object) -join ','
    if ($f.Protocol -eq $proto -and $actual -eq $port) { return $true }
  }
  return $false
}
@{ public = $profiles; tcp = (HasRule 'YuanChuan TCP' 'TCP' '47654'); udp = (HasRule 'YuanChuan UDP' 'UDP' '47653'); remoteTcp = (HasRule 'YuanChuan Remote TCP' 'TCP' '47984,47989,47990,48010'); remoteUdp = (HasRule 'YuanChuan Remote UDP' 'UDP' '47998-48000') } | ConvertTo-Json -Compress
""";

  /// 非 Windows 或检测失败时返回 null（不打扰用户）。
  static Future<FirewallStatus?> probe() async {
    if (!Platform.isWindows) return null;
    try {
      final result = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', _probeScript],
        stdoutEncoding: utf8,
      ).timeout(const Duration(seconds: 15));
      if (result.exitCode != 0) return null;
      return parseProbeOutput(result.stdout as String);
    } catch (_) {
      return null;
    }
  }

  /// 解析探测脚本的 JSON 输出（独立出来便于测试）。
  static FirewallStatus? parseProbeOutput(String output) {
    final line = output
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .lastWhere((line) => line.startsWith('{'), orElse: () => '');
    if (line.isEmpty) return null;
    try {
      final json = jsonDecode(line) as Map<String, dynamic>;
      final raw = json['public'];
      final names = raw is List
          ? raw.whereType<String>().toList()
          : (raw is String && raw.isNotEmpty ? [raw] : <String>[]);
      return FirewallStatus(
        publicNetworks: names,
        hasTcpRule: json['tcp'] == true,
        hasUdpRule: json['udp'] == true,
        hasRemoteTcpRule:
            json.containsKey('remoteTcp') ? json['remoteTcp'] == true : true,
        hasRemoteUdpRule:
            json.containsKey('remoteUdp') ? json['remoteUdp'] == true : true,
      );
    } catch (_) {
      return null;
    }
  }

  /// 经 UAC 提权添加两条 Profile=Any 入站放行规则（已存在的先删除再加，避免重复）。
  /// 用户在 UAC 上点“否”时返回 false。
  static Future<bool> fix() async {
    if (!Platform.isWindows) return false;
    const inner = "Remove-NetFirewallRule -DisplayName '$tcpRuleName' -ErrorAction SilentlyContinue; "
        "Remove-NetFirewallRule -DisplayName '$udpRuleName' -ErrorAction SilentlyContinue; "
        "Remove-NetFirewallRule -DisplayName '$remoteTcpRuleName' -ErrorAction SilentlyContinue; "
        "Remove-NetFirewallRule -DisplayName '$remoteUdpRuleName' -ErrorAction SilentlyContinue; "
        "New-NetFirewallRule -DisplayName '$tcpRuleName' -Direction Inbound -Protocol TCP -LocalPort 47654 -Action Allow -Profile Any | Out-Null; "
        "New-NetFirewallRule -DisplayName '$udpRuleName' -Direction Inbound -Protocol UDP -LocalPort 47653 -Action Allow -Profile Any | Out-Null; "
        "New-NetFirewallRule -DisplayName '$remoteTcpRuleName' -Direction Inbound -Protocol TCP -LocalPort 47984,47989,47990,48010 -Action Allow -Profile Any | Out-Null; "
        "New-NetFirewallRule -DisplayName '$remoteUdpRuleName' -Direction Inbound -Protocol UDP -LocalPort 47998-48000 -Action Allow -Profile Any | Out-Null";
    try {
      return await WindowsSetup.run(
        "\$ErrorActionPreference = 'Stop'\n$inner",
      ) == 0;
    } catch (_) {
      return false;
    }
  }
}
