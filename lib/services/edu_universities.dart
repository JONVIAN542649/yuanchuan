/// 高校教务系统官方入口目录（按 A–Z 字母分组，支持中文名/简称/拼音首字母/域名检索）。
class EduUniversity {
  const EduUniversity({
    required this.letter,
    required this.name,
    required this.pinyin,
    required this.url,
    required this.system,
    this.isDefault = false,
  });

  final String letter;
  final String name;
  final String pinyin;
  final String url;
  final String system;
  final bool isDefault;

  /// 去掉协议前缀的紧凑域名显示。
  String get hostLabel => url.replaceFirst(RegExp(r'^https?://'), '');

  bool matches(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return name.toLowerCase().contains(q) ||
        pinyin.toLowerCase().contains(q) ||
        url.toLowerCase().contains(q) ||
        system.toLowerCase().contains(q);
  }
}

const List<EduUniversity> eduUniversities = [
  EduUniversity(letter: 'A', name: '安徽大学', pinyin: 'ahdx ahu 安大', url: 'https://jwxt.ahu.edu.cn', system: '正方'),
  EduUniversity(letter: 'B', name: '北京大学', pinyin: 'bjdx pku 北大', url: 'https://portal.pku.edu.cn', system: '自研'),
  EduUniversity(letter: 'B', name: '北京航空航天大学', pinyin: 'bjhkhtdx buaa 北航', url: 'https://byxt.buaa.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'B', name: '北京理工大学', pinyin: 'bjlgdx bit 北理', url: 'https://jwms.bit.edu.cn', system: '强智'),
  EduUniversity(letter: 'C', name: '重庆大学', pinyin: 'cqdx cqu 重大', url: 'https://my.cqu.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'D', name: '大连理工大学', pinyin: 'dllgdx dlut 大工', url: 'https://jxgl.dlut.edu.cn', system: '树维'),
  EduUniversity(letter: 'D', name: '电子科技大学', pinyin: 'dzkjdx uestc 成电', url: 'https://eams.uestc.edu.cn', system: '树维'),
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
  EduUniversity(letter: 'H', name: '华北水利水电大学', pinyin: 'hbslsddx ncwu 华水', url: 'https://jwmis.ncwu.edu.cn', system: '正方'),
  EduUniversity(letter: 'H', name: '哈尔滨工业大学', pinyin: 'hebgydx hit 哈工大', url: 'https://jwts.hit.edu.cn', system: '自研'),
  EduUniversity(letter: 'H', name: '华南农业大学', pinyin: 'hnnydx scau 华农', url: 'https://jwc.scau.edu.cn', system: '正方'),
  EduUniversity(letter: 'H', name: '华中科技大学', pinyin: 'hzkjdx hust 华科', url: 'https://hub.hust.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'J', name: '吉林大学', pinyin: 'jldx jlu 吉大', url: 'https://iedu.jlu.edu.cn', system: '综合教务'),
  EduUniversity(letter: 'N', name: '南京大学', pinyin: 'njdx nju 南大', url: 'https://elite.nju.edu.cn', system: '自研'),
  EduUniversity(letter: 'N', name: '南开大学', pinyin: 'nkdx nankai 南开', url: 'https://eamis.nankai.edu.cn', system: '树维'),
  EduUniversity(letter: 'Q', name: '清华大学', pinyin: 'qhdx tsinghua 清华', url: 'https://zhjw.cic.tsinghua.edu.cn', system: '自研'),
  EduUniversity(letter: 'S', name: '山东大学', pinyin: 'sddx sdu 山大', url: 'https://bkjws.sdu.edu.cn', system: '强智'),
  EduUniversity(letter: 'S', name: '上海交通大学', pinyin: 'shjtdx sjtu 上交', url: 'https://i.sjtu.edu.cn', system: '自研'),
  EduUniversity(letter: 'S', name: '四川大学', pinyin: 'scdx scu 川大', url: 'https://zhjw.scu.edu.cn', system: 'URP'),
  EduUniversity(letter: 'T', name: '天津大学', pinyin: 'tjdx tju 天大', url: 'https://classes.tju.edu.cn', system: '树维'),
  EduUniversity(letter: 'T', name: '同济大学', pinyin: 'tjdx tongji 同济', url: 'https://1.tongji.edu.cn', system: '自研'),
  EduUniversity(letter: 'W', name: '武汉大学', pinyin: 'whdx whu 武大', url: 'https://bkjw.whu.edu.cn', system: '正方'),
  EduUniversity(letter: 'X', name: '西安交通大学', pinyin: 'xajtdx xjtu 西交', url: 'https://ehall.xjtu.edu.cn', system: '金智'),
  EduUniversity(letter: 'X', name: '厦门大学', pinyin: 'xmdx xmu 厦大', url: 'https://jw.xmu.edu.cn', system: '金智'),
  EduUniversity(letter: 'Z', name: '浙江大学', pinyin: 'zjdx zju 浙大', url: 'https://zdbk.zju.edu.cn', system: '正方'),
  EduUniversity(letter: 'Z', name: '郑州大学', pinyin: 'zzdx zzu 郑大', url: 'https://jw.v.zzu.edu.cn/eams/login.action', system: '树维'),
  EduUniversity(letter: 'Z', name: '郑州轻工业大学', pinyin: 'zzqgydx zzuli 轻工大', url: 'https://jwc.zzuli.edu.cn', system: '青果'),
  EduUniversity(letter: 'Z', name: '中南大学', pinyin: 'zndx csu 中南', url: 'https://csujwc.its.csu.edu.cn', system: '强智'),
  EduUniversity(letter: 'Z', name: '中山大学', pinyin: 'zsdx sysu 中大', url: 'https://jwxt.sysu.edu.cn', system: '综合教务'),
];

List<String> get eduUniversityLetters =>
    (eduUniversities.map((u) => u.letter).toSet().toList()..sort());

Map<String, List<EduUniversity>> groupEduUniversities({
  String query = '',
  String? letter,
}) {
  final grouped = <String, List<EduUniversity>>{};
  for (final u in eduUniversities) {
    if (letter != null && letter.isNotEmpty && u.letter != letter) continue;
    if (!u.matches(query)) continue;
    grouped.putIfAbsent(u.letter, () => []).add(u);
  }
  final sortedKeys = grouped.keys.toList()..sort();
  return {for (final k in sortedKeys) k: grouped[k]!};
}
