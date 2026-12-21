// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';

void main() {
  testWidgets('五档滑块支持点击与拖动', (tester) async {
    int selected = 2;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: EffortTrack(index: 2, onChange: (i) => selected = i))));
    await tester.tapAt(const Offset(780, 24));
    expect(selected, 4);
    await tester.drag(find.byType(EffortTrack), const Offset(-360, 0));
    expect(selected, 0);
  });
}
