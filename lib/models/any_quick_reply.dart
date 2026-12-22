import 'dart:convert';

const quickReplyProtocol =
    '仅在追问时间、方案或枚举确认时，可在末尾附加 <quick_replies>{"prompt":"何时？","multiSelect":false,"options":[{"id":"a","label":"明早","value":"明早","kind":"time","allowCustomInput":false}]}</quick_replies>。kind 选 time/single/multi/confirm，自填入口设 allowCustomInput 为 true。';

class AnyQuickReplyOption {
  const AnyQuickReplyOption(
      {required this.id,
      required this.label,
      required this.value,
      this.kind = 'single',
      this.allowCustomInput = false});
  final String id, label, value, kind;
  final bool allowCustomInput;
  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'value': value,
        'kind': kind,
        'allowCustomInput': allowCustomInput
      };
}

class AnyQuickReplyBlock {
  const AnyQuickReplyBlock(
      {required this.prompt, required this.options, this.multiSelect = false});
  final String prompt;
  final List<AnyQuickReplyOption> options;
  final bool multiSelect;
  Map<String, dynamic> toJson() => {
        'prompt': prompt,
        'options': options.map((o) => o.toJson()).toList(),
        'multiSelect': multiSelect
      };

  static AnyQuickReplyBlock? fromJson(Object? data) {
    if (data is! Map || data['options'] is! List) return null;
    String field(Object? v) => v is String ? v.trim() : '';
    final options = <AnyQuickReplyOption>[];
    final ids = <String>{};
    for (final o in data['options'] as List) {
      if (o is! Map) continue;
      final label = field(o['label']);
      final id = field(o['id'] ?? label);
      final value = field(o['value'] ?? label);
      final kind = field(o['kind'] ?? 'single');
      final custom = o['allowCustomInput'] == true;
      if (label.isEmpty ||
          id.isEmpty ||
          (!custom && value.isEmpty) ||
          !const {'time', 'single', 'multi', 'confirm'}.contains(kind) ||
          !ids.add(id)) {
        continue;
      }
      options.add(AnyQuickReplyOption(
          id: id,
          label: label,
          value: value,
          kind: kind,
          allowCustomInput: custom));
    }
    if (options.isEmpty) return null;
    return AnyQuickReplyBlock(
        prompt: field(data['prompt']),
        options: options,
        multiSelect: data['multiSelect'] == true ||
            options.any((o) => o.kind == 'multi'));
  }
}

final _blocks = RegExp(
    r'```quick_replies\b(.*?)(?:```|$)|<quick_replies>(.*?)(?:</quick_replies>|$)',
    dotAll: true,
    caseSensitive: false);

({String cleanText, AnyQuickReplyBlock? block}) parseQuickReplies(String raw) {
  AnyQuickReplyBlock? block;
  if (!raw.toLowerCase().contains('quick_replies')) {
    return (cleanText: raw, block: null);
  }
  final clean = raw.replaceAllMapped(_blocks, (m) {
    if (m[0]!.endsWith('```') ||
        m[0]!.toLowerCase().endsWith('</quick_replies>')) {
      try {
        block ??=
            AnyQuickReplyBlock.fromJson(jsonDecode((m[1] ?? m[2]!).trim()));
      } on FormatException {
        // Discard malformed metadata without losing surrounding prose.
      }
    }
    return '';
  });
  return (cleanText: clean == raw ? raw : clean.trim(), block: block);
}
