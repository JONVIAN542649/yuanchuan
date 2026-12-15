import 'dart:io';

class FontChoice {
  const FontChoice(this.family, this.label);

  /// null = 默认字体。
  final String? family;
  final String label;
}

List<FontChoice> get fontChoices => Platform.isWindows
    ? const [
        FontChoice(null, '衬线（默认）'),
        FontChoice('YuanHarmony', 'HarmonyOS Sans'),
        FontChoice('Microsoft YaHei UI', '微软雅黑'),
        FontChoice('MiSans', 'MiSans（需已安装）'),
        FontChoice('DengXian', '等线'),
        FontChoice('SimHei', '黑体'),
        FontChoice('SimSun', '宋体'),
        FontChoice('KaiTi', '楷体'),
        FontChoice('FangSong', '仿宋'),
        FontChoice('Segoe UI', 'Segoe UI'),
      ]
    : const [
        FontChoice(null, '系统默认'),
        FontChoice('YuanHarmony', 'HarmonyOS Sans'),
        FontChoice('YuanSerif', '衬线（思源宋体）'),
        FontChoice('serif', '衬线'),
        FontChoice('sans-serif-condensed', '窄体'),
        FontChoice('monospace', '等宽'),
      ];
