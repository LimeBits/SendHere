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

  /// WeChat-style narrow card: plain copy row, divider, then a full-width red
  /// delete button. Built as one child so every platform uses the same card.
  Widget _menuCard({required TextSelection selection}) {
    return Container(
      width: 178,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        boxShadow: const [
          BoxShadow(
            color: Color(0x22000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => unawaited(_copyRange(selection)),
              child: const SizedBox(
                height: 46,
                child: Center(
                  child: Text(
                    '复制',
                    style: TextStyle(fontSize: 15, color: Color(0xFF2B2B2B)),
                  ),
                ),
              ),
            ),
          ),
          const Divider(height: 1, thickness: 0.6, color: Color(0xFFE8E8E8)),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Material(
              color: const Color(0xFFFA5151),
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => widget.onDelete?.call(),
                child: const SizedBox(
                  height: 38,
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.delete_outline,
                            size: 17, color: Colors.white),
                        SizedBox(width: 6),
                        Text(
                          '删除',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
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
    final anchors = state.contextMenuAnchors;
    final card = _menuCard(selection: state.textEditingValue.selection);
    final platform = Theme.of(context).platform;

    // Position the same card with the platform's own selection-toolbar
    // delegate, but skip the platform chrome — the card supplies its own.
    if (platform == TargetPlatform.iOS ||
        platform == TargetPlatform.android ||
        platform == TargetPlatform.fuchsia) {
      // The built-in toolbars force their button rows into a 44px slot, which
      // clips a stacked card. Reuse only their positioning delegate.
      const screenPadding = 8.0;
      final mediaPadding = MediaQuery.paddingOf(context);
      final paddingAbove = mediaPadding.top + screenPadding;
      final left = 26.0 + mediaPadding.left;
      final right =
          MediaQuery.widthOf(context) - mediaPadding.right - 26.0;
      final above = anchors.primaryAnchor;
      final below = anchors.secondaryAnchor ?? anchors.primaryAnchor;
      return Padding(
        padding: EdgeInsets.fromLTRB(
            screenPadding, paddingAbove, screenPadding, screenPadding),
        child: CustomSingleChildLayout(
          delegate: TextSelectionToolbarLayoutDelegate(
            anchorAbove: Offset(
                above.dx.clamp(left, right).toDouble(),
                above.dy - 8.0 - paddingAbove),
            anchorBelow: Offset(
                below.dx.clamp(left, right).toDouble(),
                below.dy + 8.0 - paddingAbove),
          ),
          child: card,
        ),
      );
    }

    const screenPadding = 8.0;
    final topPadding = MediaQuery.paddingOf(context).top + screenPadding;
    final adjustment = Offset(screenPadding, topPadding);
    return Padding(
      padding: EdgeInsets.fromLTRB(
          screenPadding, topPadding, screenPadding, screenPadding),
      child: CustomSingleChildLayout(
        delegate: DesktopTextSelectionToolbarLayoutDelegate(
          anchor: anchors.primaryAnchor - adjustment,
        ),
        child: card,
      ),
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
