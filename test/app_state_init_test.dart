import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AppState.init 正常完成且不抛出空值断言或启动错误', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final tmp = await Directory.systemTemp.createTemp('yuanchuan_init_test_');
    addTearDown(() => tmp.delete(recursive: true));

    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    const sysChannel = MethodChannel('local_file_drop/system');
    const nativeChannel = MethodChannel('yuanchuan/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (call) async => tmp.path);
    messenger.setMockMethodCallHandler(sysChannel, (call) async => null);
    messenger.setMockMethodCallHandler(nativeChannel, (call) async => false);
    addTearDown(() {
      messenger.setMockMethodCallHandler(pathChannel, null);
      messenger.setMockMethodCallHandler(sysChannel, null);
      messenger.setMockMethodCallHandler(nativeChannel, null);
    });

    final appState = AppState();
    addTearDown(appState.dispose);
    await appState.init();

    expect(appState.startupError, isNull);
    expect(appState.initialized, isTrue);
    expect(appState.chatStore.onFavoritesChanged, isNotNull);
  });
}
