import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/auto_sync.dart';

void main() {
  const root = '/storage/emulated/0/Download';

  test('普通文件和子目录里的文件会同步', () {
    expect(AutoSyncService.isExcludedDownload('$root/报告.pdf'), isFalse);
    expect(AutoSyncService.isExcludedDownload('$root/WeiXin/合同.docx'), isFalse);
    expect(AutoSyncService.isExcludedDownload('$root/QQ/照片.JPG'), isFalse);
    expect(AutoSyncService.isExcludedDownload('$root/无扩展名文件'), isFalse);
  });

  test('安装包不同步（大小写不敏感）', () {
    for (final name in ['a.apk', 'b.APK', 'c.xapk', 'd.apks', 'e.apkm', 'f.aab']) {
      expect(AutoSyncService.isExcludedDownload('$root/$name'), isTrue,
          reason: name);
    }
  });

  test('下载中的临时文件、隐藏文件不同步', () {
    expect(AutoSyncService.isExcludedDownload('$root/x.zip.crdownload'), isTrue);
    expect(AutoSyncService.isExcludedDownload('$root/x.mp4.part'), isTrue);
    expect(AutoSyncService.isExcludedDownload('$root/.pending-123.jpg'), isTrue);
  });

  test('原传自己的接收目录不回传', () {
    expect(AutoSyncService.isExcludedDownload('$root/YuanChuan/电脑发来的.png'),
        isTrue);
  });
}
