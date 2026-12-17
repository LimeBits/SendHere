import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// Text input backed by a real macOS `NSTextView`.
///
/// Flutter renders its own text field rather than a native control, so macOS
/// dictation and third-party speech input methods have no native responder to
/// insert into. Hosting an `NSTextView` gives the standard macOS text input
/// path: input methods, dictation, marked text and paste all behave normally.
class NativeComposeItem {
  const NativeComposeItem.text(this.text)
      : filePath = null,
        fileName = null;
  const NativeComposeItem.file(this.filePath, this.fileName) : text = null;

  final String? text;
  final String? filePath;
  final String? fileName;

  Map<String, String> toMap() => text != null
      ? {'type': 'text', 'text': text!}
      : {'type': 'file', 'path': filePath!, 'name': fileName!};
}

class NativeTextField extends StatefulWidget {
  const NativeTextField({
    super.key,
    required this.onChanged,
    required this.onSubmitted,
    required this.onFilesDropped,
    required this.onComposeChanged,
    required this.onContentHeightChanged,
    required this.initialText,
    required this.composeItems,
    this.height,
    this.onPasted,
    this.onFocused,
    this.onRemoveComposeItem,
    this.onEditComposeItem,
  });

  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<List<String>> onFilesDropped;
  final ValueChanged<List<NativeComposeItem>> onComposeChanged;
  final ValueChanged<double> onContentHeightChanged;
  final VoidCallback? onPasted;

  /// Called when the editor takes keyboard focus, so the conversation can
  /// drop a stale selection from a message bubble. The macOS native view is
  /// outside Flutter's focus tree and reports this over its method channel;
  /// the mobile field watches its `FocusNode` instead.
  final VoidCallback? onFocused;

  /// Pending attachments are drawn as chips inside the Flutter field on
  /// Windows, Android and iOS. The macOS `NSTextView` draws them itself, so
  /// these callbacks are unused there.
  final ValueChanged<int>? onRemoveComposeItem;
  final ValueChanged<int>? onEditComposeItem;
  final String initialText;
  final List<NativeComposeItem> composeItems;

  /// Fixed height for the macOS `NSTextView`. The mobile field ignores it and
  /// sizes itself from its content instead, so it can pass null.
  final double? height;

  /// Composer rhythm shared with the mobile composer's pill: 20 pt per line on
  /// top of 11 pt of vertical padding gives the familiar 42 pt single row, and
  /// five lines land at 122 pt.
  static const double composerFontSize = 13.5;
  static const double composerLineHeight = 20;
  static const int composerMaxLines = 5;
  static const double composerVerticalPadding = 11;

  static const TextStyle composerTextStyle = TextStyle(
    fontSize: composerFontSize,
    height: composerLineHeight / composerFontSize,
  );

  /// A strut rather than the font's own metrics: Chinese and Latin glyphs have
  /// different natural line heights, which made wrapped lines 18 or 23 tall
  /// depending on what the user typed.
  static const StrutStyle composerStrutStyle = StrutStyle(
    fontSize: composerFontSize,
    height: composerLineHeight / composerFontSize,
    forceStrutHeight: true,
  );

  static const viewType = 'sendhere/native_text_field';

  @override
  State<NativeTextField> createState() => NativeTextFieldState();
}

class NativeTextFieldState extends State<NativeTextField> {
  MethodChannel? _channel;
  final _mobileController = TextEditingController();
  final _mobileFocusNode = FocusNode();
  bool _skipNextComposeUpdate = false;

  @override
  void initState() {
    super.initState();
    _mobileController.text = widget.initialText;
    _mobileFocusNode.addListener(_handleMobileFocusChanged);
  }

  void _handleMobileFocusChanged() {
    if (_mobileFocusNode.hasFocus) widget.onFocused?.call();
  }

  /// Whether the Flutter field owns keyboard focus. Always false on macOS,
  /// where the editor is an AppKit view outside Flutter's focus tree.
  bool get hasFocus => _mobileFocusNode.hasFocus;

  Future<void> clear() async {
    developer.log('Clearing native text field', name: 'SendHere.Input');
    _mobileController.clear();
    await _channel?.invokeMethod<void>('setText', '');
  }

  Future<void> focus() async {
    _mobileFocusNode.requestFocus();
    await _channel?.invokeMethod<void>('focus');
  }

  Future<void> unfocus() async {
    _mobileFocusNode.unfocus();
    await _channel?.invokeMethod<void>('unfocus');
  }

  Future<void> _setCompose() =>
      _channel?.invokeMethod<void>(
        'setCompose',
        {
          'items': widget.composeItems.map((item) => item.toMap()).toList(),
          'draft': widget.initialText,
        },
      ) ??
      Future<void>.value();

  static List<NativeComposeItem> _composeItemsFrom(Object? arguments) {
    final values = (arguments as List<dynamic>? ?? const [])
        .whereType<Map<dynamic, dynamic>>();
    final items = <NativeComposeItem>[];
    for (final value in values) {
      final type = value['type'] as String?;
      if (type == 'text') {
        final text = value['text'] as String? ?? '';
        if (text.isNotEmpty) items.add(NativeComposeItem.text(text));
      } else if (type == 'file') {
        final filePath = value['path'] as String?;
        if (filePath != null) {
          items.add(NativeComposeItem.file(
            filePath,
            value['name'] as String? ?? filePath.split('/').last,
          ));
        }
      }
    }
    return items;
  }

  void _attach(int id) {
    final channel = MethodChannel('sendhere/native_text_field/$id');
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'textChanged':
          widget.onChanged(call.arguments as String? ?? '');
        case 'submit':
          // The native editor sends its current state with Return. Sync it
          // first so sending never depends on an earlier compose update that
          // may have been skipped during a rebuild after pasting.
          _skipNextComposeUpdate = true;
          widget.onComposeChanged(_composeItemsFrom(call.arguments));
          widget.onSubmitted('');
        case 'pasted':
          widget.onPasted?.call();
        case 'focused':
          widget.onFocused?.call();
        case 'filesDropped':
          final paths = (call.arguments as List<dynamic>? ?? const [])
              .whereType<String>()
              .toList();
          developer.log('Received ${paths.length} dropped file(s)',
              name: 'SendHere.Input');
          widget.onFilesDropped(paths);
        case 'contentHeightChanged':
          final height = (call.arguments as num?)?.toDouble();
          if (height != null) widget.onContentHeightChanged(height);
        case 'composeChanged':
          // Flutter stores this update for sending, but the native editor is
          // already the authoritative visual document. Do not rebuild it and
          // move the cursor to the end after every keystroke or deletion.
          _skipNextComposeUpdate = true;
          widget.onComposeChanged(_composeItemsFrom(call.arguments));
      }
      return null;
    });
    _channel = channel;
    developer.log(
        'Attached native text field with ${widget.initialText.length} characters',
        name: 'SendHere.Input');
    _setCompose();
  }

  @override
  void didUpdateWidget(covariant NativeTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final composeChanged = oldWidget.initialText != widget.initialText ||
        !_sameComposeItems(oldWidget.composeItems, widget.composeItems);
    if (_skipNextComposeUpdate) {
      _skipNextComposeUpdate = false;
      return;
    }
    if (composeChanged) {
      developer.log('Updating native text field', name: 'SendHere.Input');
      // Only replace the controller's value when the text really differs.
      // Rebuilding from the parent can pass the same draft back while the
      // user is mid-keystroke; assigning it anyway resets the selection to
      // the end and cancels any IME composition in progress.
      if (_mobileController.text != widget.initialText) {
        _mobileController.value = TextEditingValue(
          text: widget.initialText,
          selection: TextSelection.collapsed(offset: widget.initialText.length),
        );
      }
      _setCompose();
    }
  }

  @override
  void dispose() {
    _mobileFocusNode.removeListener(_handleMobileFocusChanged);
    _mobileController.dispose();
    _mobileFocusNode.dispose();
    super.dispose();
  }

  bool _sameComposeItems(
    List<NativeComposeItem> left,
    List<NativeComposeItem> right,
  ) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index].text != right[index].text ||
          left[index].filePath != right[index].filePath ||
          left[index].fileName != right[index].fileName) {
        return false;
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return SizedBox(
        height: widget.height ?? 96,
        child: AppKitView(
          viewType: NativeTextField.viewType,
          onPlatformViewCreated: _attach,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        ),
      );
    }

    // iOS, Android and Windows do not host the macOS AppKit editor. Their
    // standard Flutter input path provides IME, paste and the on-screen
    // keyboard.
    //
    // The field takes its height from its content — one line at rest, one more
    // line per soft wrap, up to five, then it scrolls internally. It used to be
    // a fixed 42 pt `expands` box, so a wrapped second line stayed hidden and
    // the box never grew.
    final field = TextField(
      controller: _mobileController,
      focusNode: _mobileFocusNode,
      minLines: 1,
      maxLines: NativeTextField.composerMaxLines,
      textAlignVertical: TextAlignVertical.top,
      keyboardType: TextInputType.multiline,
      // The return key sends, as in WeChat. iOS and Android still show a
      // separate 换行 key for multiline fields, which inserts the line break.
      textInputAction: TextInputAction.send,
      style: NativeTextField.composerTextStyle,
      strutStyle: NativeTextField.composerStrutStyle,
      decoration: const InputDecoration(
        border: InputBorder.none,
        isDense: true,
        // 11 pt each side plus one 20 pt line is the 42 pt pill that the mobile
        // composer draws around this field.
        contentPadding: EdgeInsets.symmetric(
          horizontal: 2,
          vertical: NativeTextField.composerVerticalPadding,
        ),
        hintText: '输入消息',
        hintStyle: TextStyle(
          fontSize: NativeTextField.composerFontSize,
          color: Color(0xFF9A9AA0),
        ),
      ),
      onChanged: (value) {
        widget.onChanged(value);
        // Pasting through the system menu can leave the field without focus
        // after Flutter rebuilds around the new text. `onChanged` only fires
        // for real edits, so re-requesting focus here cannot steal it from a
        // control the user deliberately tapped.
        if (!_mobileFocusNode.hasFocus) {
          widget.onPasted?.call();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                !_mobileFocusNode.hasFocus &&
                _mobileFocusNode.canRequestFocus) {
              _mobileFocusNode.requestFocus();
            }
          });
        }
      },
      onSubmitted: (value) => widget.onSubmitted(value),
    );

    if (widget.composeItems.isEmpty) return field;

    // Queued attachments and text snippets. On macOS the native editor shows
    // them inline; the Flutter field needs its own strip, otherwise files
    // picked with ＋ are queued (the send key lights up) without ever being
    // visible in the composer.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 76),
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var index = 0;
                      index < widget.composeItems.length;
                      index++)
                    _ComposeItemChip(
                      item: widget.composeItems[index],
                      onRemove: widget.onRemoveComposeItem == null
                          ? null
                          : () => widget.onRemoveComposeItem!(index),
                      onTap: widget.composeItems[index].text != null &&
                              widget.onEditComposeItem != null
                          ? () => widget.onEditComposeItem!(index)
                          : null,
                    ),
                ],
              ),
            ),
          ),
        ),
        field,
      ],
    );
  }
}

/// A queued attachment or text snippet inside the Flutter composer.
class _ComposeItemChip extends StatelessWidget {
  const _ComposeItemChip({required this.item, this.onRemove, this.onTap});

  final NativeComposeItem item;
  final VoidCallback? onRemove;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isFile = item.filePath != null;
    final raw = isFile ? (item.fileName ?? item.filePath!) : item.text!;
    final label = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    return Material(
      color: SendHereColors.card,
      shape: const StadiumBorder(
        side: BorderSide(color: SendHereColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isFile
                    ? Icons.insert_drive_file_outlined
                    : Icons.notes_rounded,
                size: 13,
                color: SendHereColors.sub,
              ),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 170),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.2,
                    color: SendHereColors.ink,
                  ),
                ),
              ),
              if (onRemove != null) ...[
                const SizedBox(width: 2),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onRemove,
                  child: const Padding(
                    padding: EdgeInsets.all(2),
                    child: Icon(Icons.close_rounded,
                        size: 13, color: SendHereColors.sub),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
