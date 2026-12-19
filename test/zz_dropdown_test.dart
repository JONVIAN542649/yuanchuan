import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 复现「父级不监听 ChangeNotifier，DropdownButton 选中后标签不变」的模式。
class FakeState extends ChangeNotifier {
  String sound = 'dew';
  Future<void> setSound(String v) async {
    sound = v;
    notifyListeners();
  }
}

void main() {
  testWidgets('DropdownButton 值来自无监听的状态对象', (tester) async {
    final state = FakeState();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) {
          // 关键：这里没有 AnimatedBuilder/ListenableBuilder 包裹，和 settings_page.dart 一致
          return Row(children: [
            DropdownButton<String>(
              value: state.sound,
              items: const [
                DropdownMenuItem(value: 'dew', child: Text('晨露')),
                DropdownMenuItem(value: 'mute', child: Text('静音')),
              ],
              onChanged: (v) {
                if (v != null) state.setSound(v); // 没有 setState
              },
            ),
          ]);
        }),
      ),
    ));
    print('BEFORE=${find.text('晨露').evaluate().length} 静音=${find.text('静音').evaluate().length}');
    await tester.tap(find.text('晨露'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('静音').last);
    await tester.pumpAndSettle();
    print('state.sound=${state.sound}');
    print('AFTER 显示「晨露」次数=${find.text('晨露').evaluate().length} 显示「静音」次数=${find.text('静音').evaluate().length}');
  });
}
