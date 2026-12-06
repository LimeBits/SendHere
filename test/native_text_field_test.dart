import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:send_here/src/native_text_field.dart';

void main() {
  testWidgets('mobile composer reports focus so old message selection can be cleared',
      (tester) async {
    // The Flutter test binding runs with a non-macOS target platform, which
    // is the mobile TextField branch that owns a Flutter FocusNode.
    var focused = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NativeTextField(
            initialText: '',
            composeItems: const [],
            height: null,
            onChanged: (_) {},
            onSubmitted: (_) {},
            onFilesDropped: (_) {},
            onComposeChanged: (_) {},
            onContentHeightChanged: (_) {},
            onFocused: () => focused++,
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pump();

    expect(focused, 1);
  });
}
