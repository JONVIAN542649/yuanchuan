// v0.28 M5 (T-JW-01~03) 验收测试：
// 1. assets/edu/universities.json.gz 真实全量名录（≥3,000 所，零重名，31 省，本/专科 + 高职）。
// 2. EduUniversityDirectory 异步加载、多维检索、自定义网址 SharedPreferences 持久化置顶。
// 3. EduWebViewImportPage 虚拟滚动、搜索、无域名院校辅助检索、无「恢复默认」按钮。
import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/edu_webview_import_page.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/edu_universities.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _makeAppState() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final app = AppState();
  final identity = await DeviceIdentity.generate('测试电脑');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
  await app.anyConfig.load();
  await app.anySessions.load();
  await app.draftStore.load();
  final manager = TransferManager(
    identity: identity,
    gateway: app.gateway,
    deviceStore: app.deviceStore,
    endpointFor: (_) => null,
    authorize: (_) async => false,
    readSchedule: (_) => scheduleStore.payload(),
    applySchedule: (peer, data) => scheduleStore.merge(peer, data),
  );
  final chatStore = ChatStore(transferManager: manager);
  await chatStore.load();
  app.attachTestStores(
    transferManager: manager,
    chatStore: chatStore,
    scheduleStore: scheduleStore,
  );
  return app;
}

List<Map<String, dynamic>> _readRawAsset() {
  final bytes = File(EduUniversityDirectory.assetPath).readAsBytesSync();
  final text = utf8.decode(gzip.decode(bytes));
  final decoded = jsonDecode(text) as List<dynamic>;
  return decoded
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    EduUniversityDirectory.resetCache();
  });

  group('T-JW-01: 教育部全量真实高校名录压缩索引', () {
    test('解压后 ≥3000 所、零重名、覆盖 ≥30 省市、含本专科与高职', () {
      final rows = _readRawAsset();
      expect(rows.length, greaterThanOrEqualTo(3000));

      final names = rows.map((r) => r['name'] as String).toList();
      expect(names.toSet().length, names.length, reason: '零重名');

      final provinces =
          rows.map((r) => (r['province'] ?? '') as String).where((p) => p.isNotEmpty).toSet();
      expect(provinces.length, greaterThanOrEqualTo(30));

      final levels = rows.map((r) => r['level'] as String).toSet();
      expect(levels, containsAll(<String>['本科', '专科']));
      expect(levels.every((l) => l == '本科' || l == '专科' || l == '成人'), isTrue);
      expect(rows.where((r) => (r['name'] as String).contains('职业技术学院')).length,
          greaterThan(100));

      final nameSet = names.toSet();
      expect(nameSet, contains('河南工业大学'));
      expect(nameSet, contains('黄河科技学院'));
      expect(nameSet, contains('郑州轻工业大学'));
      expect(nameSet, contains('郑州铁路职业技术学院'));
      expect(nameSet, contains('郑州大学'));
      expect(nameSet.where((n) => n.contains('职业')).length, greaterThan(100));

      // A–Z 分组：每条 letter 合法，覆盖主要字母且首尾顺序正确。
      final letters = rows.map((r) => r['letter'] as String).toSet();
      for (final letter in letters) {
        expect(RegExp(r'^[A-Z]$').hasMatch(letter), isTrue,
            reason: '非法分组字母：$letter');
      }
      expect(letters, containsAll(<String>['A', 'B', 'H', 'Z']));
      expect(letters.length, greaterThanOrEqualTo(20));

      // 已验证教务 URL 均为真实域名，非空条目必须带 http(s) 协议。
      final withUrl = rows.where((r) => (r['url'] as String).isNotEmpty).toList();
      expect(withUrl.length, greaterThanOrEqualTo(40));
      for (final row in withUrl) {
        expect((row['url'] as String).startsWith('http'), isTrue,
            reason: '${row['name']} url 非法');
      }
      // 河南工业大学种子域必须保留。
      final haut = rows.firstWhere((r) => r['name'] == '河南工业大学');
      expect(haut['url'], 'http://jwglxt.haut.edu.cn');
      expect(haut['system'], '正方');
    });

    test('EduUniversityDirectory 异步加载并多维检索命中', () async {
      final list = await EduUniversityDirectory.load();
      expect(list.length, greaterThanOrEqualTo(3000));
      expect(EduUniversityDirectory.isBaseLoaded, isTrue);

      List<String> hits(String q) =>
          list.where((u) => u.matches(q)).map((u) => u.name).toList();

      expect(hits('职业').length, greaterThan(100));
      expect(hits('专科').length, greaterThan(100));
      expect(hits('河南').length, greaterThan(100));
      expect(hits('zzuli'), contains('郑州轻工业大学'));
      expect(hits('河南工业大学'), contains('河南工业大学'));
      expect(hits('黄河科技学院'), contains('黄河科技学院'));
      expect(hits('郑州铁路职业技术学院'), contains('郑州铁路职业技术学院'));
      expect(hits('河南省'), contains('河南工业大学'));
      expect(hits('本科').length, greaterThan(1000));
      expect(hits('正方').map((n) => n), contains('河南工业大学'));

      // 种子表合并后默认项与简称保留。
      final haut = list.firstWhere((u) => u.name == '河南工业大学');
      expect(haut.isDefault, isTrue);
      expect(haut.province, '河南省');
      expect(haut.level, '本科');
    });
  });

  group('T-JW-03: 自定义网址持久化与置顶记忆', () {
    test('保存后重载置顶「常用 / 已记忆院校」，按网址去重并更新索引', () async {
      await EduUniversityDirectory.load();
      final saved = await EduUniversityDirectory.remember(
        name: '自定义测试学院',
        url: 'custom-test.edu.cn/jwxt',
      );
      expect(saved, isNotNull);
      expect(saved!.url, 'https://custom-test.edu.cn/jwxt');
      expect(saved.isRemembered, isTrue);

      EduUniversityDirectory.resetCache();
      final reloaded = await EduUniversityDirectory.load();
      expect(reloaded.first.isRemembered, isTrue);
      expect(reloaded.first.name, '自定义测试学院');
      expect(reloaded.first.url, 'https://custom-test.edu.cn/jwxt');
      expect(reloaded.where((u) => u.name == '自定义测试学院').length, 1);

      // SharedPreferences 内实际落盘。
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(EduUniversityDirectory.prefsKey) ?? '';
      expect(raw, contains('custom-test.edu.cn/jwxt'));

      // 重复保存同域更新置顶、不产生重复。
      await EduUniversityDirectory.remember(
        name: '另一名称',
        url: 'https://custom-test.edu.cn/jwxt',
      );
      final again = await EduUniversityDirectory.load(force: true);
      final matches = again
          .where((u) => u.url == 'https://custom-test.edu.cn/jwxt')
          .toList();
      expect(matches.length, 1);
      expect(matches.first.name, '另一名称');
    });

    test('rememberByUrl 自动匹配目录院校名并按域名兜底', () async {
      await EduUniversityDirectory.load();
      final known = await EduUniversityDirectory.rememberByUrl(
          'https://jwc.zzuli.edu.cn');
      expect(known, isNotNull);
      expect(known!.name, '郑州轻工业大学');
      expect(known.letter, 'Z');

      final unknown =
          await EduUniversityDirectory.rememberByUrl('https://jw.example.edu.cn');
      expect(unknown, isNotNull);
      expect(unknown!.isRemembered, isTrue);
      expect(unknown.url, 'https://jw.example.edu.cn');

      final list = await EduUniversityDirectory.load();
      expect(list.take(2).every((u) => u.isRemembered), isTrue);
    });
  });

  group('T-JW-02/T-JW-03: 虚拟滚动页面与辅助检索', () {
    testWidgets('全量目录无溢出、搜索职业/河南/zzuli、无域名辅助检索、无恢复默认', (tester) async {
      await EduUniversityDirectory.load();
      tester.view.physicalSize = const Size(520, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState();
      addTearDown(app.dispose);
      final opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: EduWebViewImportPage(
            appState: app,
            openUrlOverride: (url) async {
              opened.add(url);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('恢复默认'), findsNothing);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.byType(SliverList), findsWidgets);
      expect(tester.takeException(), isNull);

      // 虚拟滚动：只构建可见条目，远少于 3,000+ 条。
      final builtTiles = find.byType(ListTile).evaluate().length;
      expect(builtTiles, greaterThan(0));
      expect(builtTiles, lessThan(60));

      final countText0 =
          tester.widget<Text>(find.byKey(const ValueKey('edu-univ-count'))).data!;
      expect(countText0, contains('3241'));

      // 滚动到底部附近，仍不溢出、不一次性构建全部。
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(ListTile).evaluate().length, lessThan(120));

      // 回到顶部再进行搜索、回填与记忆入口校验。
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await tester.pumpAndSettle();

      int matchCount() {
        final text =
            tester.widget<Text>(find.byKey(const ValueKey('edu-univ-count'))).data!;
        final m = RegExp(r'匹配 (\d+) 所').firstMatch(text);
        return int.parse(m!.group(1)!);
      }

      // 搜索「职业」
      await tester.enterText(find.byKey(const ValueKey('edu-univ-search')), '职业');
      await tester.pumpAndSettle();
      expect(matchCount(), greaterThan(100));
      expect(find.textContaining('职业'), findsWidgets);
      expect(tester.takeException(), isNull);

      // 搜索「河南」
      await tester.enterText(find.byKey(const ValueKey('edu-univ-search')), '河南');
      await tester.pumpAndSettle();
      expect(matchCount(), greaterThan(100));
      expect(find.textContaining('河南'), findsWidgets);

      // 搜索「zzuli」
      await tester.enterText(find.byKey(const ValueKey('edu-univ-search')), 'zzuli');
      await tester.pumpAndSettle();
      expect(matchCount(), 1);
      expect(find.text('郑州轻工业大学'), findsOneWidget);

      // 搜索河南工业大学并点击回填
      await tester.enterText(
          find.byKey(const ValueKey('edu-univ-search')), '河南工业大学');
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
        of: find.byType(ListTile),
        matching: find.text('河南工业大学'),
      ));
      await tester.pump();
      final urlField = tester.widget<TextField>(find.byType(TextField).first);
      expect(urlField.controller!.text, 'http://jwglxt.haut.edu.cn');

      // 无预设域名院校：点击触发搜索引擎辅助检索 `<校名> 教务系统`
      await tester.enterText(
          find.byKey(const ValueKey('edu-univ-search')), '黄河科技学院');
      await tester.pumpAndSettle();
      final hhTile = find.descendant(
        of: find.byType(ListTile),
        matching: find.text('黄河科技学院'),
      );
      expect(hhTile, findsOneWidget);
      await tester.tap(hhTile);
      await tester.pump();
      expect(opened, isNotEmpty);
      final searchUri = Uri.parse(opened.last);
      expect(searchUri.queryParameters['q'], '黄河科技学院 教务系统');
      expect(find.byKey(const ValueKey('edu-status')), findsOneWidget);

      // 保存常用入口 → 置顶显示「常用 / 已记忆院校」
      await tester.enterText(find.byKey(const ValueKey('edu-univ-search')), '');
      await tester.enterText(find.byType(TextField).first, 'https://my-college.edu.cn/jwxt');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('edu-save-common')));
      await tester.pumpAndSettle();
      expect(find.text('常用 / 已记忆院校'), findsOneWidget);
      expect(find.text('my-college.edu.cn'), findsWidgets);
      expect(find.textContaining('恢复默认'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
