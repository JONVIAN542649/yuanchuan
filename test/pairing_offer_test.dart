import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('换网更新二维码中的新旧地址字段，保留设备码、令牌、端口和截止时间', () {
    const old = PairingOffer(
      qrPayload:
          '{"host":"192.0.2.1","hosts":["192.0.2.1"],"port":12345,"token":"test","expires":"later"}',
      deviceCode: '123456',
      hosts: ['192.0.2.1'],
      port: 12345,
    );
    expect(old.withHosts(old.hosts), same(old));
    final next = old.withHosts(['192.0.2.2', '192.0.2.3']);
    expect(next.deviceCode, old.deviceCode);
    expect(jsonDecode(next.qrPayload), {
      'host': '192.0.2.2',
      'hosts': next.hosts,
      'port': old.port,
      'token': 'test',
      'expires': 'later',
    });
  });

  test('修改昵称后已有服务持有的身份同步更新', () async {
    SharedPreferences.setMockInitialValues({});
    final service = IdentityService()
      ..identity = await DeviceIdentity.generate('旧名');
    final before = service.identity;
    await service.rename('新名');
    expect(before.name, '新名');
    expect(service.identity.publicKey, before.publicKey);
  });
}
