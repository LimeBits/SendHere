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

String _selected(WidgetTester tester) =>
    tester.state<MessageTextState>(find.byType(MessageText)).debugSelectedText;

Rect _textRect(WidgetTester tester) => tester.getRect(find.text(_text));

Future<void> _rightClick(WidgetTester tester, Offset at) async {
  final gesture = await tester.startGesture(at,
      kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
  await gesture.up();
  await tester.pumpAndSettle();
}

/// Captures what SendHere writes to the system clipboard.
String? Function() _mockClipboard(WidgetTester tester) {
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
  return () => clipboardText;
}

void main() {
  testWidgets('message text is a plain selection area, not a text field',
      (tester) async {
    // SelectableText exposes a read-only text field node, which aborts the
    // macOS engine on a value change while an accessibility client is
    // attached (flutter/flutter#196761).
    await _pump(tester);

    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    expect(find.byType(EditableText), findsNothing);
    expect(find.text(_text), findsOneWidget);
  });

  testWidgets('right-click selects the whole message', (tester) async {
    await _pump(tester);
    final box = _textRect(tester);
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));

    expect(_selected(tester), _text);
  });

  testWidgets('focusing the composer clears an old message selection',
      (tester) async {
    await _pump(tester);
    final box = _textRect(tester);
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));
    expect(_selected(tester), isNotEmpty);

    // The conversation bumps this token when the composer takes focus back.
    await _pump(tester, clearSelectionToken: 1);
    await tester.pumpAndSettle();

    expect(_selected(tester), isEmpty);
  });

  testWidgets('copy clears the selection immediately', (tester) async {
    final clipboard = _mockClipboard(tester);

    var copied = 0;
    await _pump(tester, onCopied: () => copied++);
    final box = _textRect(tester);
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));
    expect(_selected(tester), isNotEmpty);

    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();

    expect(copied, 1);
    expect(clipboard(), _text);
    expect(_selected(tester), isEmpty);
  });

  testWidgets('delete is a red row in the same menu list', (tester) async {
    await _pump(tester);
    final box = _textRect(tester);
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
    final box = _textRect(tester);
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
    final box = _textRect(tester);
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
    final box = _textRect(tester);
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));

    await tester.tap(find.text('删除'));
    await tester.pump();

    expect(deleted, 1);
  });

  testWidgets('a click outside the menu closes it', (tester) async {
    await _pump(tester);
    final box = _textRect(tester);
    await _rightClick(tester, box.centerLeft + const Offset(4, 0));
    expect(find.text('复制'), findsOneWidget);

    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsNothing);
  });

  testWidgets('right-click keeps a drag selection', (tester) async {
    await _pump(tester);
    final box = _textRect(tester);
    final gesture = await tester.startGesture(
        box.centerLeft + const Offset(1, 0),
        kind: PointerDeviceKind.mouse);
    await tester.pump();
    await gesture.moveTo(box.center);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    final dragged = _selected(tester);
    expect(dragged, isNotEmpty);
    expect(dragged.length, lessThan(_text.length));

    await _rightClick(
        tester, box.centerLeft + Offset((box.center.dx - box.left) / 2, 0));

    expect(_selected(tester), dragged);
  });

  testWidgets('copy from a dragged range copies just that range',
      (tester) async {
    final clipboard = _mockClipboard(tester);
    await _pump(tester);
    final box = _textRect(tester);
    final gesture = await tester.startGesture(
        box.centerLeft + const Offset(1, 0),
        kind: PointerDeviceKind.mouse);
    await tester.pump();
    await gesture.moveTo(box.center);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    final dragged = _selected(tester);
    expect(dragged.length, lessThan(_text.length));

    await _rightClick(
        tester, box.centerLeft + Offset((box.center.dx - box.left) / 2, 0));
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();

    expect(clipboard(), dragged);
  });
}
