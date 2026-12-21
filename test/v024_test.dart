import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/schedule_models.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/edu_import.dart';
import 'package:local_file_drop/services/firewall_check.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('防火墙忽略跨重启生效，复查缺少规则仍不显示', () async {
    const status = FirewallStatus(
        publicNetworks: [], hasTcpRule: false, hasUdpRule: false);
    final first = AppState()..firewallStatus = status;
    addTearDown(first.dispose);
    expect(first.showFirewallWarning, true);
    await first.dismissFirewallWarning();
    final second = AppState();
    addTearDown(second.dispose);
    await second.restoreFirewallHint();
    second.firewallStatus = status;
    expect(second.showFirewallWarning, false);
  });
  test('工作会话标题、置顶、查找、折叠状态与删除跨重启', () async {
    final s = AnySessionStore();
    await s.load();
    final first = await s.createWorkSession();
    await s.appendMessage(
        first.id,
        AnyChatMessage(
            id: 'u',
            role: 'user',
            content: '周一会议\n议程',
            timestamp: DateTime.now()));
    expect(s.workSessions.single.title, '周一会议 议程');
    await s.renameSession(first.id, '发布日程');
    await s.togglePin(first.id);
    await s.createWorkSession();
    await s.setExpanded(false);
    final next = AnySessionStore();
    await next.load();
    expect(next.expanded, false);
    expect(next.workSessions.first.pinned, true);
    expect(next.searchWorkSessions('会议').single.title, '发布日程');
    await next.deleteSession(first.id);
    await s.load();
    expect(s.workSessions, hasLength(1));
    expect(s.hasHistory, false);
  });
  test('同一节课按教师及教室分别保留，实践课只出现在对应周', () {
    final bundle = parseScheduleJson(
        """{"courses":[{"name":"示例","weekday":1,"start":510,"end":720,"room":"A","teacher":"甲","weeks":"1-2周"},{"name":"示例","weekday":1,"start":510,"end":720,"room":"A","teacher":"乙","weeks":"3-7周"},{"name":"示例","weekday":1,"start":510,"end":720,"room":"B","teacher":"乙","weeks":"8-14周"}]}""");
    expect(bundle.courses.length, 3);
    expect(bundle.courses.where((c) => c.inWeek(7)).single.teacher, '乙');
    expect(bundle.courses.where((c) => c.inWeek(8)).single.room, 'B');
    expect(courseLabel('【调】示例★○(1-2节)3-7周'), '示例');
    for (int i = 1; i <= 19; i++) {
      expect(practicesForWeek(['集中实训 / 第14周', '实习 / 17-19周'], i).length,
          i == 14 || i >= 17 ? 1 : 0);
    }
  });
}
