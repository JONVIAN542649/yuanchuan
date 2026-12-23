import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/update_service.dart';

void main() {
  test('检查更新的版本与安装包一致', () {
    final versionLine = File('pubspec.yaml')
        .readAsLinesSync()
        .singleWhere((line) => line.startsWith('version:'));
    final raw = versionLine.split(':').last.trim();
    final parts = raw.split('+');
    expect(appVersion, parts.first);
    expect(appBuildNumber, int.parse(parts.last));
  });

  test('解析 GitHub digest 字段', () {
    expect(
      UpdateService.parseAssetDigest(
          'sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'),
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    expect(UpdateService.parseAssetDigest(null), isNull);
    expect(UpdateService.parseAssetDigest('not-a-hash'), isNull);
  });

  test('解析 .sha256 文件正文', () {
    expect(
      UpdateService.parseSha256FileBody(
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  app.zip\n',
      ),
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    );
  });

  test('Release 跳转 Location 解析版本标签', () {
    expect(
      UpdateService.parseReleaseTagFromLocation(
          'https://github.com/JONVIAN542649/yuanchuan/releases/tag/v0.28.1'),
      'v0.28.1',
    );
    expect(
      UpdateService.parseReleaseTagFromLocation(
          '/JONVIAN542649/yuanchuan/releases/tag/v0.28.2?from=latest'),
      'v0.28.2',
    );
    expect(UpdateService.parseReleaseTagFromLocation(null), isNull);
    expect(
      UpdateService.parseReleaseTagFromLocation(
          'https://github.com/JONVIAN542649/yuanchuan/releases'),
      isNull,
    );
  });

  test('缺少哈希时拒绝下载', () async {
    expect(
      () => UpdateService.download(
        const ReleaseInfo(
          version: '9.9.9',
          notes: '',
          pageUrl: '',
          assetUrl: 'https://example.invalid/a.zip',
          assetName: 'a.zip',
        ),
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('SHA-256'),
        ),
      ),
    );
  });
}
