import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

/// Desktop affordances for the same reply and message-menu actions.
class MessageQuickActions extends StatefulWidget {
  const MessageQuickActions({
    super.key,
    required this.child,
    required this.onReply,
    required this.onMenu,
    required this.replyLabel,
    required this.menuLabel,
    required this.background,
    required this.foreground,
    this.atStart = false,
    this.anchor,
  });

  final Widget child;
  final VoidCallback onReply;
  final VoidCallback onMenu;
  final String replyLabel;
  final String menuLabel;
  final Color background;
  final Color foreground;
  final bool atStart;

  /// Global bounds of the rendered message bubble, read only on interaction.
  final Rect? Function()? anchor;

  @override
  State<MessageQuickActions> createState() => _MessageQuickActionsState();
}

class _MessageQuickActionsState extends State<MessageQuickActions> {
  bool _hovered = false;
  bool _focused = false;
  final _rowKey = GlobalKey();
  double? _left;
  bool _hasRoom = true;

  void _locate() {
    final anchor = widget.anchor?.call();
    final row = _rowKey.currentContext?.findRenderObject();
    if (anchor == null || row is! RenderBox || !row.hasSize) {
      _left = null;
      _hasRoom = widget.anchor == null;
      return;
    }
    final origin = row.localToGlobal(Offset.zero);
    final bubble = anchor.shift(-origin);
    const width = 80.0;
    const gap = 4.0;
    final leftRoom = bubble.left;
    final rightRoom = row.size.width - bubble.right;
    _hasRoom = leftRoom >= width + gap || rightRoom >= width + gap;
    if (!_hasRoom) {
      _left = null;
      return;
    }
    _left = leftRoom >= rightRoom
        ? bubble.left - width - gap
        : bubble.right + gap;
    _left = _left!.clamp(0, row.size.width - width);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() {
      _locate();
      _hovered = true;
    }),
    onExit: (_) => setState(() => _hovered = false),
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      customSemanticsActions: {
        CustomSemanticsAction(label: widget.replyLabel): widget.onReply,
        CustomSemanticsAction(label: widget.menuLabel): widget.onMenu,
      },
      child: Focus(
        onFocusChange: (focused) => setState(() {
          if (focused) _locate();
          _focused = focused;
        }),
        onKeyEvent: (node, event) {
          if (node.hasPrimaryFocus &&
              event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            widget.onReply();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Stack(
          key: _rowKey,
          children: [
            widget.child,
            if ((_hovered || _focused) && _hasRoom)
              Positioned(
                top: 0,
                left:
                    _left ??
                    (widget.atStart ==
                            (Directionality.of(context) == TextDirection.ltr)
                        ? 8
                        : null),
                right:
                    _left == null &&
                        widget.atStart !=
                            (Directionality.of(context) == TextDirection.ltr)
                    ? 8
                    : null,
                child: Material(
                  color: widget.background,
                  elevation: 0,
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: widget.foreground.withValues(alpha: 0.18),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: const ValueKey('message-quick-reply'),
                        tooltip: widget.replyLabel,
                        onPressed: widget.onReply,
                        color: widget.foreground,
                        constraints: const BoxConstraints.tightFor(
                          width: 40,
                          height: 40,
                        ),
                        iconSize: 20,
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.reply_rounded),
                      ),
                      IconButton(
                        key: const ValueKey('message-quick-menu'),
                        tooltip: widget.menuLabel,
                        onPressed: widget.onMenu,
                        color: widget.foreground,
                        constraints: const BoxConstraints.tightFor(
                          width: 40,
                          height: 40,
                        ),
                        iconSize: 20,
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.more_horiz),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
