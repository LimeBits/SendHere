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

  testWidgets('clearing message selection must not unfocus the composer itself',
      (tester) async {
    final fieldKey = GlobalKey<NativeTextFieldState>();

    // Mirrors _ConversationPanelState._clearMessageSelection: it runs from
    // the composer's own pointer-down listener and from onFocused, so it must
    // leave the field focused once the field owns focus.
    void clearMessageSelection() {
      if (fieldKey.currentState?.hasFocus != true) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => clearMessageSelection(),
            child: NativeTextField(
              key: fieldKey,
              initialText: '',
              composeItems: const [],
              height: null,
              onChanged: (_) {},
              onSubmitted: (_) {},
              onFilesDropped: (_) {},
              onComposeChanged: (_) {},
              onContentHeightChanged: (_) {},
              onPasted: clearMessageSelection,
              onFocused: clearMessageSelection,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    expect(editable.widget.focusNode.hasFocus, isTrue);

    // A second click inside the field must keep focus as well.
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(editable.widget.focusNode.hasFocus, isTrue);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    expect(editable.widget.controller.text, 'hello');
  });

  testWidgets('pending attachments render as removable chips in the Flutter field',
      (tester) async {
    final removed = <int>[];
    final edited = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NativeTextField(
            initialText: '',
            composeItems: const [
              NativeComposeItem.file('/tmp/report.pdf', 'report.pdf'),
              NativeComposeItem.text('queued text'),
            ],
            height: null,
            onChanged: (_) {},
            onSubmitted: (_) {},
            onFilesDropped: (_) {},
            onComposeChanged: (_) {},
            onContentHeightChanged: (_) {},
            onRemoveComposeItem: removed.add,
            onEditComposeItem: edited.add,
          ),
        ),
      ),
    );

    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('queued text'), findsOneWidget);

    await tester.tap(find.text('queued text'));
    expect(edited, [1]);

    await tester.tap(find.byIcon(Icons.close_rounded).first);
    expect(removed, [0]);
  });
}
