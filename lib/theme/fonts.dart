import 'dart:io';

class FontChoice {
  const FontChoice(this.family, this.label);

  /// null = 默认字体。
  final String? family;
  final String label;
}

List<FontChoice> get fontChoices => Platform.isWindows
    ? const [
        FontChoice(null, '微软雅黑（默认）'),
        FontChoice('HarmonyOS Sans SC', 'HarmonyOS Sans（需已安装）'),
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
        FontChoice('serif', '衬线'),
        FontChoice('sans-serif-condensed', '窄体'),
        FontChoice('monospace', '等宽'),
      ];
