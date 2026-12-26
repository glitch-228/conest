import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../messenger_controller.dart';
import '../transport_models.dart';
import 'localized_labels.dart';

/// Local anchors for the existing one-per-kind carrier panels. Standalone
/// clients and Matrix sessions are separate from these saved configurations.
class CarrierSettingsLinks {
  final _targets = <TransportKind, GlobalKey>{};

  GlobalKey anchor(TransportKind kind) =>
      _targets.putIfAbsent(kind, () => GlobalKey());

  // Read only when the user requests the picker, using the same typed
  // getters as the panels. Stored settings say nothing about reachability.
  bool _saved(MessengerController controller, TransportKind kind) =>
      switch (kind) {
        TransportKind.nostr => controller.nostrCarrierConfig != null,
        TransportKind.deltaChat => controller.emailCarrierConfig != null,
        TransportKind.reticulum => controller.reticulumCarrierConfig != null,
        TransportKind.meshtastic => controller.meshtasticCarrierConfig != null,
        TransportKind.meshCore => controller.meshCoreCarrierConfig != null,
        TransportKind.bitchat => controller.bitchatCarrierConfig != null,
        TransportKind.tor => controller.torCarrierConfig != null,
        TransportKind.xmpp => controller.xmppCarrierConfig != null,
        TransportKind.telegram => controller.telegramBotConfig != null,
        TransportKind.discord => controller.discordBotConfig != null,
        _ => false,
      };

  BuildContext? _target(TransportKind kind) {
    final target = _targets[kind]?.currentContext;
    final box = target?.findRenderObject();
    return box is RenderBox &&
            box.attached &&
            box.hasSize &&
            box.size.height > 0
        ? target
        : null;
  }

  Future<void> open(
    BuildContext context,
    MessengerController controller,
  ) async {
    final saved = <TransportKind>{};
    final other = <TransportKind>{};
    for (final kind in _targets.keys) {
      if (_target(kind) == null) continue;
      (_saved(controller, kind) ? saved : other).add(kind);
    }
    if (saved.isEmpty && other.isEmpty) return;
    final paused = {
      for (final kind in saved)
        if (controller.isCarrierPaused(kind)) kind,
    };
    final choice = await showDialog<TransportKind>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l10nOf(context).jumpToCarrierSettings),
        children: [
          for (final kind in saved.followedBy(other))
            SimpleDialogOption(
              key: ValueKey('carrier-jump-${kind.name}'),
              onPressed: () => Navigator.pop(context, kind),
              child: Text(
                [
                  transportKindLabel(context, kind),
                  if (saved.contains(kind))
                    l10nOf(context).savedCarrierSettings,
                  if (paused.contains(kind)) l10nOf(context).uiPausedC7DFB6,
                ].join(' · '),
              ),
            ),
        ],
      ),
    );
    if (!context.mounted || choice == null) return;
    final target = _target(choice);
    if (target != null) {
      await Scrollable.ensureVisible(target);
    }
  }
}
