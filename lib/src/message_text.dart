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

  /// A single continuous menu, like the native selection toolbar it replaces:
  /// every entry is just a row inside one card, with a rounded hover fill.
  Widget _menuPanel({required TextSelection selection}) {
    return Container(
      width: 178,
      padding: const EdgeInsets.all(4),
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ContextMenuItem(
            label: '复制',
            onPressed: () => unawaited(_copyRange(selection)),
          ),
          const SizedBox(height: 4),
          _ContextMenuItem(
            label: '删除',
            destructive: true,
            onPressed: () => widget.onDelete?.call(),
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
    final card = _menuPanel(selection: state.textEditingValue.selection);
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
      final right = MediaQuery.widthOf(context) - mediaPadding.right - 26.0;
      final above = anchors.primaryAnchor;
      final below = anchors.secondaryAnchor ?? anchors.primaryAnchor;
      return Padding(
        padding: EdgeInsets.fromLTRB(
            screenPadding, paddingAbove, screenPadding, screenPadding),
        child: CustomSingleChildLayout(
          delegate: TextSelectionToolbarLayoutDelegate(
            anchorAbove: Offset(above.dx.clamp(left, right).toDouble(),
                above.dy - 8.0 - paddingAbove),
            anchorBelow: Offset(below.dx.clamp(left, right).toDouble(),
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

/// One row of the context menu. The rounded highlight follows the pointer,
/// matching the native macOS selection toolbar rather than splitting the
/// destructive action into its own block.
class _ContextMenuItem extends StatefulWidget {
  const _ContextMenuItem({
    required this.label,
    required this.onPressed,
    this.destructive = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool destructive;

  @override
  State<_ContextMenuItem> createState() => _ContextMenuItemState();
}

class _ContextMenuItemState extends State<_ContextMenuItem> {
  static const _deleteRed = Color(0xFFFA5151);
  static const _hoverBlue = Color(0xFF007AFF);

  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.destructive ? _deleteRed : _hoverBlue;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        // The 42px slot keeps the roomy row spacing; the hover fill is
        // inset inside it so the highlight itself stays compact.
        child: Container(
          height: 42,
          color: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 80),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: _hovered ? accent : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              widget.label,
              // This toolbar is built in an Overlay, outside the page's
              // Material text defaults. Never inherit Flutter's fallback
              // style (bold text with yellow double underlines).
              style: TextStyle(
                inherit: false,
                fontSize: 15,
                fontWeight: FontWeight.w400,
                fontStyle: FontStyle.normal,
                decoration: TextDecoration.none,
                height: 1.3,
                color: _hovered
                    ? Colors.white
                    : (widget.destructive
                        ? _deleteRed
                        : const Color(0xFF2B2B2B)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
