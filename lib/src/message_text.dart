import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Selectable message text where a right-click selects the whole message
/// before showing the context menu. A range the user picked by dragging (or
/// double-clicking / keyboard) is kept if the right-click leaves it intact,
/// so "drag to select part, right-click → Copy" still works.
class MessageText extends StatefulWidget {
  const MessageText(
    this.text, {
    super.key,
    this.clearSelectionToken = 0,
    this.onCopied,
    this.onDelete,
  });
  final String text;

  /// Changing this token recreates the underlying selectable text, which is
  /// how `SelectableText` drops a highlight left over from copy/paste. Used
  /// when focus returns to the composer: a selection in an older message
  /// should not stay painted while the user is typing a new one.
  final int clearSelectionToken;

  /// Called after a non-empty range of this message has been copied. The
  /// conversation uses it to show a quiet confirmation toast.
  final VoidCallback? onCopied;

  /// Called when the user picks "删除" from this message's context menu.
  final VoidCallback? onDelete;

  @override
  State<MessageText> createState() => MessageTextState();
}

class MessageTextState extends State<MessageText> {
  static const _userRangeCauses = {
    SelectionChangedCause.drag,
    SelectionChangedCause.doubleTap,
    SelectionChangedCause.keyboard,
  };

  final _focusNode = FocusNode(debugLabel: 'MessageText');

  TextSelection? _currentSelection;
  TextSelection? _userRange;
  TextSelection? _rangeAtRightClick;
  bool _selectAllPending = false;
  int _copyClearToken = 0;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant MessageText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.clearSelectionToken != oldWidget.clearSelectionToken) {
      // Let `SelectableText` run its own focus-loss cleanup as well as the
      // keyed rebuild below. Some builds keep the highlight painted even
      // after the widget is recreated with a collapsed selection.
      _focusNode.unfocus();
      _userRange = null;
      _rangeAtRightClick = null;
      _selectAllPending = false;
    }
  }

  void _onSelectionChanged(
      TextSelection selection, SelectionChangedCause? cause) {
    _currentSelection = selection;
    if (_userRangeCauses.contains(cause) && !selection.isCollapsed) {
      _userRange = selection;
    } else if (cause != null && cause != SelectionChangedCause.toolbar) {
      _userRange = null;
    }
  }

  Future<void> _copyRange(TextSelection selection) async {
    if (selection.isCollapsed) return;
    final start = selection.start.clamp(0, widget.text.length);
    final end = selection.end.clamp(0, widget.text.length);
    if (start == end) return;
    await Clipboard.setData(
      ClipboardData(text: widget.text.substring(start, end)),
    );
    if (!mounted) return;
    // Clear in the same frame as the copy: the user should not have to move
    // focus somewhere else to get rid of the blue highlight.
    _focusNode.unfocus();
    setState(() {
      _copyClearToken++;
      _currentSelection = null;
      _userRange = null;
      _rangeAtRightClick = null;
      _selectAllPending = false;
    });
    widget.onCopied?.call();
  }

  void _copyShortcut() {
    final selection = _currentSelection;
    if (selection == null || selection.isCollapsed) return;
    unawaited(_copyRange(selection));
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.buttons & kSecondaryMouseButton == 0) return;
    _rangeAtRightClick = _userRange;
    _selectAllPending = true;
  }

  Widget _buildContextMenu(BuildContext context, EditableTextState state) {
    if (_selectAllPending) {
      _selectAllPending = false;
      final current = state.textEditingValue.selection;
      final keep = _rangeAtRightClick != null &&
          current.start == _rangeAtRightClick!.start &&
          current.end == _rangeAtRightClick!.end;
      final length = state.textEditingValue.text.length;
      if (!keep &&
          length > 0 &&
          !(current.start == 0 && current.end == length)) {
        // Selection can't change during build; apply it right after. The
        // toolbar rebuilds from the new selection so "Copy" copies everything.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!state.mounted) return;
          state.userUpdateTextEditingValue(
            state.textEditingValue.copyWith(
              selection: TextSelection(baseOffset: 0, extentOffset: length),
            ),
            SelectionChangedCause.toolbar,
          );
        });
      }
    }
    // A deliberately small menu: only actions this message actually has.
    // The default toolbar is wide enough for Look Up / Translate / Share and
    // looked out of place in a chat bubble.
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ContextMenuButtonItem(
          type: ContextMenuButtonType.copy,
          label: '复制',
          onPressed: () => unawaited(_copyRange(state.textEditingValue.selection)),
        ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.custom,
          label: '删除',
          onPressed: () => widget.onDelete?.call(),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: _onPointerDown,
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
                _copyShortcut,
            const SingleActivator(LogicalKeyboardKey.keyC, control: true):
                _copyShortcut,
          },
          child: SelectableText(
            widget.text,
            key: ValueKey('${widget.clearSelectionToken}-$_copyClearToken'),
            focusNode: _focusNode,
            onSelectionChanged: _onSelectionChanged,
            contextMenuBuilder: _buildContextMenu,
          ),
        ),
      );
}
