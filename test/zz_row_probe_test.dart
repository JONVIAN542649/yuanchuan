import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('_Row 高度 48 内放 DropdownButton + IconButton 是否溢出', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: SizedBox(
                height: 48,
                child: Row(
                  children: [
                    const Icon(Icons.chat_bubble_outline, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Row(children: const [
                        Flexible(child: Text('消息音效')),
                      ]),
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
                            borderRadius: BorderRadius.circular(14),
                            isDense: true,
                            items: const [
                              DropdownMenuItem(value: 'dew', child: Text('晨露')),
                              DropdownMenuItem(value: 'mute', child: Text('静音')),
                            ],
                            onChanged: (_) {},
                          ),
                          IconButton(
                            tooltip: '试听',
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
        ),
      ),
    ));
    final ex = tester.takeException();
    print('EXCEPTION=$ex');
  });
}
