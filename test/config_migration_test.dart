import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/edu_extract.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('旧预设回退到自定义，现有预设不变', () {
    for (final id in ['old-unknown', 'sparkdesk', 'openaicompat']) {
      if (!anyProviderPresets.any((p) => p.id == id)) {
        expect(presetById(id).id, 'custom');
      }
    }
    expect(presetById('contextual').id, 'contextual');
  });
  test('应用和工具使用同一份抓取脚本', () {
    expect(
        File('tools/edu_extract.js')
            .readAsStringSync()
            .replaceAll('\r\n', '\n')
            .trim(),
        eduPageExtractorScript.trim());
  });
  test('助手默认模型优先，其次为旧快模型、旧思考模型', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final data = <String, dynamic>{};
    for (final key in ['thinkingModel', 'fastModel', 'assistantDefaultModel']) {
      data[key] = {'providerId': 'p', 'modelId': key};
      SharedPreferences.setMockInitialValues(
          {'local_file_drop.any.config.v1': jsonEncode(data)});
      final store = AnyConfigStore();
      await store.load();
      expect(store.assistantDefaultModel?.modelId, key);
      store.dispose();
    }
  });
}
