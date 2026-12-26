import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Selectable message text where a right-click selects the whole message
/// before showing the context menu. A range the user picked by dragging (or
/// double-clicking / keyboard) is kept if the right-click leaves it intact,
/// so "drag to select part, right-click → Copy" still works.
///
/// The text lives in a [SelectionArea] over a plain [Text] rather than in a
/// [SelectableText]. A [SelectableText] is a read-only text field in the
/// semantics tree, and Flutter's macOS embedder aborts when such a node's
/// value changes while an accessibility client is attached (see
/// flutter/flutter#196761, fixed upstream after 3.50.4). A [SelectionArea]
/// only exposes static text, so that crash path cannot be reached.
class MessageText extends StatefulWidget {
  const MessageText(
    this.text, {
    super.key,
    this.clearSelectionToken = 0,
    this.onCopied,
    this.onDelete,
  });
  final String text;

  /// Changing this token recreates the selection area, which drops a
  /// highlight left over from copy/paste. Used when focus returns to the
  /// composer: a selection in an older message should not stay painted while
  /// the user is typing a new one.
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
  final _focusNode = FocusNode(debugLabel: 'MessageText');
  final _areaKey = GlobalKey<SelectionAreaState>();
  OverlayEntry? _menuEntry;
  int _copyClearToken = 0;

  /// Mirrors the region's selection; the region state keeps its selected
  /// content behind a private delegate, so the public callback is the only
  /// way to read it back.
  String _selectedText = '';

  /// Exposed so widget tests can assert what is currently highlighted.
  @visibleForTesting
  String get debugSelectedText => _selectedText;

  @override
  void dispose() {
    _removeMenu();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant MessageText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.clearSelectionToken != oldWidget.clearSelectionToken) {
      _removeMenu();
      _selectedText = '';
      // The keyed rebuild below replaces the selection region with a clean
      // one; unfocusing also drops the caret the old one left behind.
      _focusNode.unfocus();
    }
  }

  void _removeMenu() {
    final entry = _menuEntry;
    if (entry == null) return;
    _menuEntry = null;
    if (entry.mounted) {
      entry.remove();
    }
  }

  SelectableRegionState? get _region =>
      _areaKey.currentState?.selectableRegion;

  Future<void> _copySelected() async {
    final text = _selectedText;
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    // Clear in the same frame as the copy: the user should not have to move
    // focus somewhere else to get rid of the blue highlight.
    _removeMenu();
    _focusNode.unfocus();
    setState(() {
      _copyClearToken++;
      _selectedText = '';
    });
    widget.onCopied?.call();
  }

  void _copyShortcut() {
    if (_selectedText.isEmpty) return;
    unawaited(_copySelected());
  }

  void _deleteMessage() {
    _removeMenu();
    widget.onDelete?.call();
  }

  /// Desktop right-click handler. [_RightClickRecognizer] claims the pointer
  /// on the way down, so the selection region never replaces the highlighted
  /// range with the word under the pointer nor opens its own toolbar.
  void _handleRightClickDown(TapDownDetails details) {
    final region = _region;
    if (region == null) return;
    _focusNode.requestFocus();
    // Keep a range the user picked; otherwise select the whole message so
    // the menu's "复制" copies everything. No cause is passed: that would make
    // the region open its own toolbar on top of our panel.
    if (_selectedText.isEmpty) {
      region.selectAll();
    }
    _showDesktopMenu(details.globalPosition);
  }

  /// A single continuous menu, like the native selection toolbar it replaces:
  /// every entry is just a row inside one card, with a rounded hover fill.
  Widget _menuPanel() {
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
            onPressed: () => unawaited(_copySelected()),
          ),
          const SizedBox(height: 4),
          _ContextMenuItem(
            label: '删除',
            destructive: true,
            onPressed: _deleteMessage,
          ),
        ],
      ),
    );
  }

  /// Right-click menu for pointer platforms, anchored at the pointer. An
  /// opaque barrier under the card closes the menu on the next click anywhere
  /// else, like a native context menu.
  void _showDesktopMenu(Offset globalPosition) {
    _removeMenu();
    final overlay = Overlay.of(context);
    final entry = OverlayEntry(
      builder: (overlayContext) {
        const screenPadding = 8.0;
        final topPadding =
            MediaQuery.paddingOf(overlayContext).top + screenPadding;
        final adjustment = Offset(screenPadding, topPadding);
        return Stack(
          children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _removeMenu(),
              ),
            ),
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                    screenPadding, topPadding, screenPadding, screenPadding),
                child: CustomSingleChildLayout(
                  delegate: DesktopTextSelectionToolbarLayoutDelegate(
                    anchor: globalPosition - adjustment,
                  ),
                  child: _menuPanel(),
                ),
              ),
            ),
          ],
        );
      },
    );
    _menuEntry = entry;
    overlay.insert(entry);
  }

  /// Touch platforms have no secondary click: a long press selects a word in
  /// the selection region, which then asks for this panel itself.
  Widget _buildLongPressMenu(
      BuildContext context, SelectableRegionState region) {
    final anchors = region.contextMenuAnchors;
    final card = _menuPanel();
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
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
              _copyShortcut,
          const SingleActivator(LogicalKeyboardKey.keyC, control: true):
              _copyShortcut,
        },
        child: KeyedSubtree(
          // A new key discards the old region together with its highlight.
          key: ValueKey('${widget.clearSelectionToken}-$_copyClearToken'),
          child: SelectionArea(
            key: _areaKey,
            focusNode: _focusNode,
            onSelectionChanged: (SelectedContent? content) {
              _selectedText = content?.plainText ?? '';
            },
            contextMenuBuilder: _buildLongPressMenu,
            child: RawGestureDetector(
              gestures: <Type, GestureRecognizerFactory>{
                _RightClickRecognizer: GestureRecognizerFactoryWithHandlers<
                    _RightClickRecognizer>(
                  () => _RightClickRecognizer(debugOwner: this),
                  (_RightClickRecognizer instance) {
                    instance.onSecondaryTapDown = _handleRightClickDown;
                  },
                ),
              },
              child: Text(widget.text),
            ),
          ),
        ),
      );
}

/// Claims secondary-button presses for [MessageText] before the enclosing
/// [SelectableRegion] can turn them into a word selection.
class _RightClickRecognizer extends TapGestureRecognizer {
  _RightClickRecognizer({super.debugOwner});

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    // Primary clicks and drags belong to the selection region.
    if (event.buttons != kSecondaryMouseButton) return false;
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    // Winning on the way down keeps the selection region out of the gesture
    // entirely, including its press-timeout path that would otherwise select
    // the word under the pointer and open its own toolbar.
    resolve(GestureDisposition.accepted);
  }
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
