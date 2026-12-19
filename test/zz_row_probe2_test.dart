import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('窄屏 320 下同一行是否溢出', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SizedBox(
            height: 48,
            child: Row(
              children: [
                const Icon(Icons.chat_bubble_outline, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Row(children: const [Flexible(child: Text('消息音效'))]),
                ),
                const SizedBox(width: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButton<String>(
                        value: 'dew',
                        underline: const SizedBox.shrink(),
                        isDense: true,
                        items: const [
                          DropdownMenuItem(value: 'dew', child: Text('晨露')),
                          DropdownMenuItem(value: 'mute', child: Text('静音')),
                        ],
                        onChanged: (_) {},
                      ),
                      IconButton(
                        icon: const Icon(Icons.volume_up_rounded, size: 19),
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    print('EXCEPTION=${tester.takeException()}');
    // 点一下下拉，看是否真的能展开并选中
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    print('menu items visible: ${find.text('静音').evaluate().length}');
    await tester.tap(find.text('静音').last);
    await tester.pumpAndSettle();
    print('AFTER TAP EXCEPTION=${tester.takeException()}');
  });
}
