import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/firewall_check.dart';

void main() {
  test('公用网络且缺规则：需要提示，并带出网络名', () {
    final status = FirewallCheck.parseProbeOutput(
        '{"public":["VIVO X100"],"tcp":false,"udp":false}');
    expect(status, isNotNull);
    expect(status!.needsAttention, isTrue);
    expect(status.message, contains('VIVO X100'));
  });

  test('已有 Profile=Any 规则：即使公用网络也不提示', () {
    final status = FirewallCheck.parseProbeOutput(
        '{"public":["VIVO X100"],"tcp":true,"udp":true}');
    expect(status!.needsAttention, isFalse);
  });

  test('PowerShell 单元素数组被压成字符串、前面有杂行也能解析', () {
    final status = FirewallCheck.parseProbeOutput(
        'WARNING: something\r\n{"public":"Home","tcp":true,"udp":false}\r\n');
    expect(status!.publicNetworks, ['Home']);
    expect(status.needsAttention, isTrue);
  });

  test('空 public 与无效输出', () {
    expect(
        FirewallCheck.parseProbeOutput('{"public":null,"tcp":true,"udp":true}')!
            .publicNetworks,
        isEmpty);
    expect(FirewallCheck.parseProbeOutput('not json'), isNull);
  });

  test('缺少远程桌面端口规则时需提示并包含远控端口', () {
    final missing = FirewallCheck.parseProbeOutput(
        '{"public":["Hotspot"],"tcp":true,"udp":true,"remoteTcp":false,"remoteUdp":true}');
    expect(missing!.needsAttention, isTrue);
    expect(missing.message, contains('47990'));

    final ready = FirewallCheck.parseProbeOutput(
        '{"public":["Hotspot"],"tcp":true,"udp":true,"remoteTcp":true,"remoteUdp":true}');
    expect(ready!.needsAttention, isFalse);
  });
}
