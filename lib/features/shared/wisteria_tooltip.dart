import 'package:flutter/material.dart';

/// Each overlay needs a distinct traversal parent. Merging sibling tooltip
/// anchors into one row can leave Windows AXTree updates with orphan nodes.
/// https://github.com/flutter/flutter/issues/182444
class WisteriaTooltip extends StatelessWidget {
  final String message;
  final Widget child;
  final Duration? waitDuration;

  const WisteriaTooltip({
    super.key,
    required this.message,
    required this.child,
    this.waitDuration,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    child: Tooltip(message: message, waitDuration: waitDuration, child: child),
  );
}
