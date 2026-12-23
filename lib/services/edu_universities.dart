import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

/// 高校教务系统官方入口目录（按 A–Z 字母分组，支持中文名/简称/拼音首字母/域名检索）。
class EduUniversity {
  const EduUniversity({
    required this.letter,
    required this.name,
    required this.pinyin,
    required this.url,
    required this.system,
    this.isDefault = false,
    this.province = '',
    this.level = '',
    this.alias = '',
    this.isRemembered = false,
  });

  final String letter;
  final String name;
  final String pinyin;
  final String url;
  final String system;
  final bool isDefault;

  /// 省份（如「河南省」），全量目录加载后填充。
  final String province;

  /// 层次：本科 / 专科 / 成人。
  final String level;

  /// 曾用名/别名（如旧校名），参与检索。
  final String alias;

  /// 是否来自用户「常用 / 已记忆院校」。
  final bool isRemembered;

  bool get hasUrl => url.trim().isNotEmpty;

  /// 去掉协议前缀的紧凑域名显示。
  String get hostLabel => url.replaceFirst(RegExp(r'^https?://'), '');

  /// 内置 WebView 辅助检索地址：`<校名> 教务系统`。
  String get auxiliarySearchUrl =>
      EduUniversityDirectory.auxiliarySearchUrl(name);

  bool matches(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return name.toLowerCase().contains(q) ||
        pinyin.toLowerCase().contains(q) ||
        url.toLowerCase().contains(q) ||
        system.toLowerCase().contains(q) ||
        province.toLowerCase().contains(q) ||
        level.toLowerCase().contains(q) ||
        alias.toLowerCase().contains(q);
  }
}

const List<EduUniversity> eduUniversities = [
  EduUniversity(letter: 'A', name: '安徽大学', pinyin: 'ahdx ahu 安大', url: 'https://jwxt.ahu.edu.cn', system: '正方'),
  EduUniversity(letter: 'B', name: '北京大学', pinyin: 'bjdx pku 北大', url: 'https://portal.pku.edu.cn', system: '自研'),
  EduUniversity(letter: 'B', name: '北京航空航天大学', pinyin: 'bjhkhtdx buaa 北航', url: 'https://byxt.buaa.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'B', name: '北京理工大学', pinyin: 'bjlgdx bit 北理', url: 'https://jwms.bit.edu.cn', system: '强智'),
  EduUniversity(letter: 'B', name: '北京师范大学', pinyin: 'bjsfdx bnu 北师大', url: 'https://ss.bnu.edu.cn', system: '自研'),
  EduUniversity(letter: 'C', name: '重庆大学', pinyin: 'cqdx cqu 重大', url: 'https://my.cqu.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'D', name: '大连理工大学', pinyin: 'dllgdx dlut 大工', url: 'https://jxgl.dlut.edu.cn', system: '树维'),
  EduUniversity(letter: 'D', name: '电子科技大学', pinyin: 'dzkjdx uestc 成电', url: 'https://eams.uestc.edu.cn', system: '树维'),
  EduUniversity(letter: 'D', name: '东北大学', pinyin: 'dbdx neu 东大', url: 'https://jwxt.neu.edu.cn', system: ''),
  EduUniversity(letter: 'D', name: '东南大学', pinyin: 'dndx seu 东大', url: 'https://ehall.seu.edu.cn', system: '金智'),
  EduUniversity(letter: 'F', name: '复旦大学', pinyin: 'fddx fudan 复旦', url: 'https://jwfw.fudan.edu.cn', system: '树维'),
  EduUniversity(letter: 'G', name: '广州大学', pinyin: 'gzdx gzhu 广大', url: 'https://jwxt.gzhu.edu.cn', system: '正方'),
  EduUniversity(letter: 'H', name: '河南工业大学', pinyin: 'hngydx haut 河工大', url: 'http://jwglxt.haut.edu.cn', system: '正方', isDefault: true),
  EduUniversity(letter: 'H', name: '河南大学', pinyin: 'hndx henu 河大', url: 'http://jwc.henu.edu.cn', system: '青果'),
  EduUniversity(letter: 'H', name: '河南科技大学', pinyin: 'hnkjdx haust 河科大', url: 'https://jwc.haust.edu.cn', system: '正方'),
  EduUniversity(letter: 'H', name: '河南理工大学', pinyin: 'hnlgdx hpu 河理工', url: 'https://jwc.hpu.edu.cn', system: '正方'),
  EduUniversity(letter: 'H', name: '河南农业大学', pinyin: 'hnnydx henau 河农大', url: 'https://jw.henau.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'H', name: '河南师范大学', pinyin: 'hnsfdx htu 河师大', url: 'https://jwc.htu.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'H', name: '河南财经政法大学', pinyin: 'hncjzfdx huel 河财大', url: 'https://xk.huel.edu.cn/jwglxt', system: '正方'),
  EduUniversity(letter: 'H', name: '湖南大学', pinyin: 'hndx hnu 湖大', url: 'http://hdjw.hnu.edu.cn', system: '自研'),
  EduUniversity(letter: 'H', name: '华北水利水电大学', pinyin: 'hbslsddx ncwu 华水', url: 'https://jwmis.ncwu.edu.cn', system: '正方'),
  EduUniversity(letter: 'H', name: '哈尔滨工业大学', pinyin: 'hebgydx hit 哈工大', url: 'https://jwts.hit.edu.cn', system: '自研'),
  EduUniversity(letter: 'H', name: '华南农业大学', pinyin: 'hnnydx scau 华农', url: 'https://jwc.scau.edu.cn', system: '正方'),
  EduUniversity(letter: 'H', name: '华中科技大学', pinyin: 'hzkjdx hust 华科', url: 'https://hub.hust.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'J', name: '吉林大学', pinyin: 'jldx jlu 吉大', url: 'https://iedu.jlu.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'L', name: '兰州大学', pinyin: 'lzdx lzu 兰大', url: 'http://jwk.lzu.edu.cn', system: 'URP'),
  EduUniversity(letter: 'N', name: '南京大学', pinyin: 'njdx nju 南大', url: 'https://elite.nju.edu.cn', system: '自研'),
  EduUniversity(letter: 'N', name: '南开大学', pinyin: 'nkdx nankai 南开', url: 'https://eamis.nankai.edu.cn', system: '树维'),
  EduUniversity(letter: 'Q', name: '清华大学', pinyin: 'qhdx tsinghua 清华', url: 'https://zhjw.cic.tsinghua.edu.cn', system: '自研'),
  EduUniversity(letter: 'S', name: '山东大学', pinyin: 'sddx sdu 山大', url: 'https://bkjws.sdu.edu.cn', system: '强智'),
  EduUniversity(letter: 'S', name: '上海交通大学', pinyin: 'shjtdx sjtu 上交', url: 'https://i.sjtu.edu.cn', system: '自研'),
  EduUniversity(letter: 'S', name: '四川大学', pinyin: 'scdx scu 川大', url: 'https://zhjw.scu.edu.cn', system: 'URP'),
  EduUniversity(letter: 'T', name: '天津大学', pinyin: 'tjdx tju 天大', url: 'https://classes.tju.edu.cn', system: '树维'),
  EduUniversity(letter: 'T', name: '同济大学', pinyin: 'tjdx tongji 同济', url: 'https://1.tongji.edu.cn', system: '自研'),
  EduUniversity(letter: 'W', name: '武汉大学', pinyin: 'whdx whu 武大', url: 'https://bkjw.whu.edu.cn', system: '正方'),
  EduUniversity(letter: 'X', name: '西北农林科技大学', pinyin: 'xbnlkjdx nwsuaf 西农', url: 'http://jwgl.nwsuaf.edu.cn', system: 'URP'),
  EduUniversity(letter: 'X', name: '西安交通大学', pinyin: 'xajtdx xjtu 西交', url: 'https://ehall.xjtu.edu.cn', system: '金智'),
  EduUniversity(letter: 'X', name: '厦门大学', pinyin: 'xmdx xmu 厦大', url: 'https://jw.xmu.edu.cn', system: '金智'),
  EduUniversity(letter: 'Z', name: '浙江大学', pinyin: 'zjdx zju 浙大', url: 'https://zdbk.zju.edu.cn', system: '正方'),
  EduUniversity(letter: 'Z', name: '中国海洋大学', pinyin: 'zghydx ouc 海大', url: 'http://jwgl.ouc.edu.cn', system: '自研'),
  EduUniversity(letter: 'Z', name: '中国科学技术大学', pinyin: 'zgkxjsdx ustc 中科大', url: 'https://jw.ustc.edu.cn', system: '自研'),
  EduUniversity(letter: 'Z', name: '中国人民大学', pinyin: 'zgrmdx ruc 人大', url: 'https://jw.ruc.edu.cn', system: '自研'),
  EduUniversity(letter: 'Z', name: '郑州大学', pinyin: 'zzdx zzu 郑大', url: 'https://jw.v.zzu.edu.cn/eams/login.action', system: '树维'),
  EduUniversity(letter: 'Z', name: '郑州航空工业管理学院', pinyin: 'zzhkgyglxy zua 郑航', url: 'https://jwglxt.zua.edu.cn', system: '正方'),
  EduUniversity(letter: 'Z', name: '郑州轻工业大学', pinyin: 'zzqgydx zzuli 轻工大', url: 'https://jwc.zzuli.edu.cn', system: '青果'),
  EduUniversity(letter: 'Z', name: '中南大学', pinyin: 'zndx csu 中南', url: 'https://csujwc.its.csu.edu.cn', system: '强智'),
  EduUniversity(letter: 'Z', name: '中山大学', pinyin: 'zsdx sysu 中大', url: 'https://jwxt.sysu.edu.cn', system: '综合教务'),
];

List<String> get eduUniversityLetters =>
    (eduUniversities.map((u) => u.letter).toSet().toList()..sort());

Map<String, List<EduUniversity>> groupEduUniversities({
  String query = '',
  String? letter,
  List<EduUniversity>? source,
}) {
  final grouped = <String, List<EduUniversity>>{};
  for (final u in source ?? eduUniversities) {
    if (letter != null && letter.isNotEmpty && u.letter != letter) continue;
    if (!u.matches(query)) continue;
    grouped.putIfAbsent(u.letter, () => []).add(u);
  }
  final sortedKeys = grouped.keys.toList()..sort();
  return {for (final k in sortedKeys) k: grouped[k]!};
}

/// 全量高校目录加载器：压缩索引资源 + 种子表 + 用户自定义「已记忆」入口。
class EduUniversityDirectory {
  EduUniversityDirectory._();

  static const String assetPath = 'assets/edu/universities.json.gz';
  static const String prefsKey = 'yuanchuan.edu.remembered_entries.v1';
  static const String _searchBase = 'https://www.bing.com/search?q=';
  static const int _maxRemembered = 60;

  static List<EduUniversity> _base = List.unmodifiable(eduUniversities);
  static List<EduUniversity>? _cache;
  static Future<List<EduUniversity>>? _loading;
  static bool _baseLoaded = false;

  /// 同步可用的当前目录（未加载完成时返回种子表或上次加载结果）。
  static List<EduUniversity> get cached => _cache ?? _base;

  /// 压缩全量资源是否已成功加载。
  static bool get isBaseLoaded => _baseLoaded;

  /// 辅助检索地址：在内置 WebView 中搜索 `<校名> 教务系统`。
  static String auxiliarySearchUrl(String schoolName) =>
      '$_searchBase${Uri.encodeQueryComponent('${schoolName.trim()} 教务系统')}';

  /// 清空内存缓存（测试用）。
  static void resetCache() {
    _cache = null;
    _loading = null;
    _base = List.unmodifiable(eduUniversities);
    _baseLoaded = false;
  }

  /// 异步加载全量目录（rootBundle + gzip 解压 + 内存缓存 + 合并种子表与自定义记忆表）。
  static Future<List<EduUniversity>> load({bool force = false}) async {
    if (!force && _cache != null) return _cache!;
    if (!force && _loading != null) return _loading!;
    final future = _loadInternal();
    _loading = future;
    try {
      final result = await future;
      _cache = result;
      return result;
    } finally {
      if (identical(_loading, future)) _loading = null;
    }
  }

  static Future<List<EduUniversity>> _loadInternal() async {
    final base = await _loadBase();
    final remembered = await loadRemembered();
    return _merge(base, remembered);
  }

  static Future<List<EduUniversity>> _loadBase() async {
    if (_baseLoaded) return _base;
    final parsed = <EduUniversity>[];
    try {
      final data = await rootBundle.load(assetPath);
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final text = utf8.decode(gzip.decode(bytes));
      final decoded = jsonDecode(text);
      if (decoded is List) {
        for (final item in decoded) {
          final entry = _parseEntry(item, isRemembered: false);
          if (entry != null) parsed.add(entry);
        }
      }
    } catch (_) {
      parsed.clear();
    }
    if (parsed.isNotEmpty) {
      _base = _mergeSeedAndAsset(parsed);
      _baseLoaded = true;
    }
    return _base;
  }

  static EduUniversity? _parseEntry(Object? item, {required bool isRemembered}) {
    if (item is! Map) return null;
    final name = (item['name'] ?? '').toString().trim();
    final url = _normalizeUrl((item['url'] ?? '').toString());
    if (name.isEmpty) return null;
    final letterRaw = (item['letter'] ?? '').toString().trim().toUpperCase();
    final letter = (letterRaw.length == 1 && _isLetter(letterRaw))
        ? letterRaw
        : _letterFromPinyin((item['pinyin'] ?? '').toString());
    return EduUniversity(
      letter: letter,
      name: name,
      pinyin: (item['pinyin'] ?? '').toString(),
      url: url,
      system: (item['system'] ?? '').toString(),
      province: (item['province'] ?? '').toString(),
      level: (item['level'] ?? '').toString(),
      alias: (item['alias'] ?? '').toString(),
      isRemembered: isRemembered,
    );
  }

  static bool _isLetter(String c) {
    final code = c.codeUnitAt(0);
    return code >= 65 && code <= 90;
  }

  static String _letterFromPinyin(String pinyin) {
    final token = pinyin.trim().split(RegExp(r'\s+')).first;
    if (token.isEmpty) return 'Z';
    final c = token[0].toUpperCase();
    return (c.codeUnitAt(0) >= 65 && c.codeUnitAt(0) <= 90) ? c : 'Z';
  }

  static List<EduUniversity> _mergeSeedAndAsset(
      List<EduUniversity> assetList) {
    final byName = <String, EduUniversity>{};
    for (final u in assetList) {
      byName[u.name] = u;
    }
    for (final seed in eduUniversities) {
      final full = byName[seed.name];
      final pinyin = _mergePinyin(seed.pinyin, full?.pinyin ?? '');
      byName[seed.name] = EduUniversity(
        letter: seed.letter,
        name: seed.name,
        pinyin: pinyin,
        url: seed.url.isNotEmpty ? seed.url : (full?.url ?? ''),
        system: seed.system.isNotEmpty ? seed.system : (full?.system ?? ''),
        isDefault: seed.isDefault,
        province: full?.province ?? seed.province,
        level: full?.level ?? seed.level,
        alias: full?.alias ?? seed.alias,
      );
    }
    final list = byName.values.toList()
      ..sort((a, b) {
        final c = a.letter.compareTo(b.letter);
        if (c != 0) return c;
        final p = a.pinyin.compareTo(b.pinyin);
        return p != 0 ? p : a.name.compareTo(b.name);
      });
    return List.unmodifiable(list);
  }

  static String _mergePinyin(String a, String b) {
    final tokens = <String>{};
    for (final token in '$a $b'.split(RegExp(r'\s+'))) {
      if (token.isNotEmpty) tokens.add(token);
    }
    return tokens.join(' ');
  }

  static List<EduUniversity> _merge(
    List<EduUniversity> base,
    List<EduUniversity> remembered,
  ) {
    final names = remembered.map((u) => u.name).toSet();
    final urls = remembered
        .map((u) => _urlKey(u.url))
        .where((u) => u.isNotEmpty)
        .toSet();
    final rest = base
        .where((u) =>
            !names.contains(u.name) &&
            !(u.url.isNotEmpty && urls.contains(_urlKey(u.url))))
        .toList();
    return List.unmodifiable([...remembered, ...rest]);
  }

  static Future<List<EduUniversity>> loadRemembered() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final out = <EduUniversity>[];
      for (final item in decoded) {
        final entry = _parseEntry(item, isRemembered: true);
        if (entry != null && entry.url.isNotEmpty) out.add(entry);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 保存常用教务入口（置顶 + 本地持久化）。
  static Future<EduUniversity?> remember({
    required String name,
    required String url,
    String system = '',
    String pinyin = '',
    String province = '',
    String level = '',
    String letter = '',
  }) async {
    final cleanUrl = _normalizeUrl(url);
    if (cleanUrl.isEmpty) return null;
    EduUniversity? match;
    for (final u in cached) {
      if (_urlKey(u.url) == _urlKey(cleanUrl) ||
          (name.trim().isNotEmpty && u.name == name.trim())) {
        match = u;
        break;
      }
    }
    var cleanName = name.trim();
    if (cleanName.isEmpty) {
      cleanName = match?.name ?? _hostFromUrl(cleanUrl);
    }
    final finalPinyin = _mergePinyin(
      match?.pinyin ?? '',
      pinyin,
    );
    final finalLetter = letter.trim().isNotEmpty
        ? letter.trim().toUpperCase()
        : (match?.letter ?? _letterFromPinyin(finalPinyin));
    final entry = EduUniversity(
      letter: finalLetter,
      name: cleanName,
      pinyin: finalPinyin,
      url: cleanUrl,
      system: system.isNotEmpty ? system : (match?.system ?? ''),
      province: province.isNotEmpty ? province : (match?.province ?? ''),
      level: level.isNotEmpty ? level : (match?.level ?? ''),
      alias: match?.alias ?? '',
      isRemembered: true,
    );
    final existing = [...await loadRemembered()];
    existing.removeWhere((u) =>
        u.name == entry.name || _urlKey(u.url) == _urlKey(entry.url));
    existing.insert(0, entry);
    final trimmed = existing.take(_maxRemembered).toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        prefsKey,
        jsonEncode([
          for (final u in trimmed)
            {
              'name': u.name,
              'url': u.url,
              'system': u.system,
              'pinyin': u.pinyin,
              'province': u.province,
              'level': u.level,
              'letter': u.letter,
              'alias': u.alias,
            }
        ]),
      );
    } catch (_) {
      // 持久化失败时仍保留本次会话的内存置顶条目。
    }
    final base = await _loadBase();
    _cache = _merge(base, trimmed);
    return entry;
  }

  /// 按网址记忆：优先匹配目录中的院校名，否则用域名兜底。
  static Future<EduUniversity?> rememberByUrl(String rawUrl,
      {String? preferredName}) async {
    final cleanUrl = _normalizeUrl(rawUrl);
    if (cleanUrl.isEmpty) return null;
    EduUniversity? match;
    for (final u in cached) {
      if (_urlKey(u.url) == _urlKey(cleanUrl)) {
        match = u;
        break;
      }
    }
    final name = (preferredName != null && preferredName.trim().isNotEmpty)
        ? preferredName.trim()
        : (match?.name ?? _hostFromUrl(cleanUrl));
    return remember(name: name, url: cleanUrl);
  }

  static String _normalizeUrl(String raw) {
    var u = raw.trim();
    if (u.isEmpty) return '';
    if (!u.contains('://')) u = 'https://$u';
    return u;
  }

  static String _urlKey(String url) {
    final u = _normalizeUrl(url).toLowerCase();
    return u.endsWith('/') ? u.substring(0, u.length - 1) : u;
  }

  static String _hostFromUrl(String url) {
    try {
      final uri = Uri.parse(url);
      return uri.host.isEmpty ? url : uri.host;
    } catch (_) {
      return url;
    }
  }
}
