import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:send_here/src/message_text.dart';

const _text = 'hello world from SendHere';

Future<void> _pump(
  WidgetTester tester, {
  int clearSelectionToken = 0,
  VoidCallback? onCopied,
  VoidCallback? onDelete,
}) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: MessageText(
              _text,
              clearSelectionToken: clearSelectionToken,
              onCopied: onCopied,
              onDelete: onDelete,
            ),
          ),
        ),
      ),
    );

TextSelection _selection(WidgetTester tester) => tester
    .state<EditableTextState>(find.byType(EditableText))
    .textEditingValue
    .selection;

Future<void> _rightClick(WidgetTester tester, Offset at) async {
  final gesture = await tester.startGesture(at,
      kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('right-click selects the whole message', (tester) async {
    await _pump(tester);
    final box = tester.getRect(find.byType(EditableText));
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));

    final selection = _selection(tester);
    expect(selection.start, 0);
    expect(selection.end, _text.length);
  });

  testWidgets('focusing the composer clears an old message selection',
      (tester) async {
    await _pump(tester);
    final box = tester.getRect(find.byType(EditableText));
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));
    expect(_selection(tester).isCollapsed, isFalse);

    // The conversation bumps this token when the composer takes focus back.
    await _pump(tester, clearSelectionToken: 1);
    await tester.pumpAndSettle();

    expect(_selection(tester).isCollapsed, isTrue);
  });

  testWidgets('copy clears the selection immediately', (tester) async {
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText =
              (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    var copied = 0;
    await _pump(tester, onCopied: () => copied++);
    final box = tester.getRect(find.byType(EditableText));
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));
    expect(_selection(tester).isCollapsed, isFalse);

    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();

    expect(copied, 1);
    expect(clipboardText, _text);
    expect(_selection(tester).isCollapsed, isTrue);
  });

  testWidgets('delete is a red row in the same menu list', (tester) async {
    await _pump(tester);
    final box = tester.getRect(find.byType(EditableText));
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));

    expect(find.text('复制'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    final label = tester.widget<Text>(find.text('删除'));
    expect(label.style?.color, const Color(0xFFFA5151));
  });

  testWidgets('overlay labels are regular undecorated with roomier rows',
      (tester) async {
    await _pump(tester);
    final box = tester.getRect(find.byType(EditableText));
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));

    final rows = <Rect>[];
    for (final label in ['复制', '删除']) {
      final text = find.text(label);
      final rendered = tester.renderObject<RenderParagraph>(text);
      final style = rendered.text.style!;
      expect(style.fontWeight, FontWeight.w400);
      expect(style.decoration, TextDecoration.none);
      final row = find
          .ancestor(of: text, matching: find.byType(AnimatedContainer))
          .first;
      rows.add(tester.getRect(row));
    }
    // Rows keep a 42px slot, but the hover fill is inset to 34px.
    expect(rows.first.height, 34);
    expect(rows.last.top - rows.first.bottom, 12);
  });

  testWidgets('menu rows get a rounded hover fill', (tester) async {
    await _pump(tester);
    final box = tester.getRect(find.byType(EditableText));
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));

    final region = tester.widget<MouseRegion>(find
        .ancestor(of: find.text('删除'), matching: find.byType(MouseRegion))
        .first);
    region.onEnter!(const PointerEnterEvent(position: Offset.zero));
    await tester.pumpAndSettle();

    final row = tester.widget<AnimatedContainer>(find
        .ancestor(of: find.text('删除'), matching: find.byType(AnimatedContainer))
        .first);
    final decoration = row.decoration! as BoxDecoration;
    expect(decoration.color, const Color(0xFFFA5151));
    expect(decoration.borderRadius, BorderRadius.circular(6));
  });

  testWidgets('delete menu item asks the parent to delete', (tester) async {
    var deleted = 0;
    await _pump(tester, onDelete: () => deleted++);
    final box = tester.getRect(find.byType(EditableText));
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));

    await tester.tap(find.text('删除'));
    await tester.pump();

    expect(deleted, 1);
  });

  testWidgets('right-click keeps a drag selection', (tester) async {
    await _pump(tester);
    final box = tester.getRect(find.byType(EditableText));
    final gesture = await tester.startGesture(
        box.centerLeft + const Offset(1, 0),
        kind: PointerDeviceKind.mouse);
    await tester.pump();
    await gesture.moveTo(box.center);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    final dragged = _selection(tester);
    expect(dragged.isCollapsed, isFalse);
    expect(dragged.end, lessThan(_text.length));

    await _rightClick(
        tester, box.centerLeft + Offset((box.center.dx - box.left) / 2, 0));

    final after = _selection(tester);
    expect(after.start, dragged.start);
    expect(after.end, dragged.end);
  });
}
