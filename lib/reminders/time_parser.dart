/// 待办时间的严格解析：只接受「今天/明天/后天/周X + 时段 + 时刻」这类
/// 可核验的表述，绝不推断上下午，也不接受模型给出的日期。
library;

// Intentionally narrow grammar. Never infer AM/PM or accept a date supplied by the model.
final _clock = RegExp(
    r'^(今天|明天|后天|(?:下|本)?周[一二三四五六日天])(早上|上午|下午|晚上|中午)?(\d{1,2})(?:[:：](\d{2})|点(?:(半)|(\d{1,2})分?)?)$');

DateTime? resolveTime(String raw, DateTime now) {
  final match = _clock.firstMatch(raw);
  if (match == null) return null;
  final day = match[1]!;
  final period = match[2];
  var hour = int.parse(match[3]!);
  final minute = match[5] != null ? 30 : int.parse(match[4] ?? match[6] ?? '0');
  if (minute > 59 || hour > 23) return null;
  if (period == null) {
    if (hour >= 1 && hour <= 12 && match[4] == null) return null;
  } else {
    if (hour < 1 || hour > 12) return null;
    if (period == '中午') {
      if (hour != 12) return null;
    } else if (hour == 12) {
      return null;
    } else if (period == '下午' || period == '晚上') {
      hour += 12;
    }
  }
  var offset = ['今天', '明天', '后天'].indexOf(day);
  if (offset < 0) {
    offset = '一二三四五六日'.indexOf(day.replaceAll('天', '日').split('').last) +
        1 -
        now.weekday;
    if (day.startsWith('下')) offset += 7;
    if (day.startsWith('周') && offset < 0) offset += 7;
  }
  DateTime date(int days) =>
      DateTime(now.year, now.month, now.day + days, hour, minute);
  var at = date(offset);
  if (day.startsWith('周') && !at.isAfter(now)) at = date(offset + 7);
  return at.isAfter(now) && at.hour == hour && at.minute == minute ? at : null;
}
