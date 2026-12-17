import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/recent_files.dart';
import 'package:local_file_drop/services/netdisk/baidu.dart';
import 'package:local_file_drop/services/netdisk/common.dart';
import 'package:local_file_drop/services/netdisk/xunlei.dart';

void main() {
  test('最新覆盖所有类型，按时间排序、路径去重，整一小时移出', () {
    final now = DateTime(2026, 12, 17, 12);
    RecentFile file(String name, int seconds) => (
          path: name,
          size: 123,
          time: now.subtract(Duration(seconds: seconds)),
        );
    final latest = recentFiles([
      file('a.jpg', 3599),
      file('b.mp4', 120),
      file('c.xyz', 0),
      file('a.jpg', 300),
      file('deleted.zip', 3600),
      file('future', -1),
      file('other/a.jpg', 3599),
      file('文档.pdf', 25),
    ], now);
    expect(latest.map((f) => f.path),
        ['c.xyz', '文档.pdf', 'b.mp4', 'a.jpg', 'other/a.jpg']);
  });

  test('百度入口指向原分享，手动转存必须匹配目录、名称与大小', () {
    expect(BaiduProvider.sharePage('x-Y_9'), 'https://pan.baidu.com/s/1x-Y_9');
    expect(() => BaiduProvider.sharePage('../bad'),
        throwsA(isA<NetdiskException>()));
    const source = NetdiskFile(id: '123', name: 'a.zip', size: 7, isDir: false);
    NetdiskFile saved(String path, int size) =>
        NetdiskFile(id: path, name: 'a.zip', size: size, isDir: false);
    expect(BaiduProvider.matchesSavedFile(source, saved('/原传临时转存/a.zip', 7)),
        isTrue);
    expect(
        BaiduProvider.matchesSavedFile(source, saved('/其他/a.zip', 7)), isFalse);
    expect(BaiduProvider.matchesSavedFile(source, saved('/原传临时转存/a.zip', 1)),
        isFalse);
  });

  test('迅雷全选跳过系统目录，未标记的受保护目录不影响其余项目', () async {
    expect(
        XunleiProvider.protectedFolder({
          'kind': 'drive#folder',
          'params': {'is_system': '1'}
        }),
        isTrue);
    final requests = <String>[];
    final skipped = await XunleiProvider.deleteSelection(const [
      NetdiskFile(id: 'A', name: '系统', size: 0, isDir: true, protected: true),
      NetdiskFile(id: 'B', name: '保留', size: 0, isDir: true),
      NetdiskFile(id: 'C', name: '目录', size: 0, isDir: true),
      NetdiskFile(id: 'D', name: '文件', size: 1, isDir: false),
    ], (ids) async {
      requests.addAll(ids);
      if (ids.contains('B')) throw NetdiskException('不允许操作系统文件夹');
    });
    expect(requests, ['D', 'B', 'C']);
    expect(skipped, ['系统', '保留']);
  });

  test('迅雷遇到其他异常停止删除', () async {
    var attempts = 0;
    await expectLater(
        XunleiProvider.deleteSelection(const [
          NetdiskFile(id: 'B', name: 'B', size: 0, isDir: true),
          NetdiskFile(id: 'C', name: 'C', size: 0, isDir: true),
        ], (_) async {
          attempts++;
          throw NetdiskException('登录已过期');
        }),
        throwsA(isA<NetdiskException>()));
    expect(attempts, 1);
  });
}
