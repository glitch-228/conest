import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../messenger_controller.dart';
import '../network_errors.dart';
import '../transport_models.dart';
import '../xmpp/xmpp_carrier.dart';
import '../xmpp/xmpp_captcha_image.dart';
import '../xmpp/xmpp_registration.dart';
import 'carrier_switch.dart';

/// The XMPP carrier in Settings → Connectivity: an account Conest creates
/// on a public server that answers here, or the user's own, and the
/// connection state.
class XmppCarrierPanel extends StatefulWidget {
  const XmppCarrierPanel({super.key, required this.controller});

  final MessengerController controller;

  @override
  State<XmppCarrierPanel> createState() => _XmppCarrierPanelState();
}

class _XmppCarrierPanelState extends State<XmppCarrierPanel> {
  // Empty: whichever public server answers first here.
  final _server = TextEditingController();
  final _jid = TextEditingController();
  final _password = TextEditingController();
  bool _ownAccount = false;
  bool _busy = false;
  bool _editing = false;
  String? _error;
  late Object _owner;
  Object _operation = Object();

  // Servers that sign people up on a website, after a failed set-up.
  List<XmppServerOutcome> _webSignups = const [];

  @override
  void initState() {
    super.initState();
    _owner = widget.controller.xmppCarrierSettingsOwner;
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(XmppCarrierPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_changed);
      _owner = widget.controller.xmppCarrierSettingsOwner;
      _operation = Object();
      _busy = _editing = _ownAccount = false;
      _error = null;
      _webSignups = const [];
      _server.clear();
      _jid.clear();
      _password.clear();
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _server.dispose();
    _jid.dispose();
    _password.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (!identical(_owner, widget.controller.xmppCarrierSettingsOwner)) {
      _owner = widget.controller.xmppCarrierSettingsOwner;
      _operation = Object();
      _busy = _editing = _ownAccount = false;
      _error = null;
      _webSignups = const [];
      _server.clear();
      _jid.clear();
      _password.clear();
    }
    setState(() {});
  }

  Future<void> _run(MessengerController controller, Object owner,
      Future<void> Function() action) async {
    if (!_current(controller, owner)) return;
    final operation = _operation = Object();
    bool current() => _current(controller, owner) && identical(_operation, operation);
    setState(() {
      _busy = true;
      _error = null;
      _webSignups = const [];
    });
    try {
      await action();
    } catch (error) {
      if (current()) {
        setState(() {
          _error = describeActionError(error);
          if (error is XmppAccountCreationException) {
            _webSignups = error.webSignups.take(5).toList();
          }
        });
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  bool _current(MessengerController controller, Object owner) => mounted &&
      identical(widget.controller, controller) &&
      identical(controller.xmppCarrierSettingsOwner, owner);

  Future<void> _setUp(MessengerController controller, Object owner) async {
    if (!_current(controller, owner)) return;
    final originalServer = _server.text;
    final originalJid = _jid.text;
    final originalPassword = _password.text;
    final ownAccount = _ownAccount;
    final server = _server.text.trim().toLowerCase();
    final String? result;
    if (ownAccount) {
      result = await controller.enableXmppCarrier(
        jid: _jid.text,
        password: _password.text,
      );
    } else {
      result = await controller.enableXmppCarrier(
        servers: server.isEmpty ? null : [server],
        captchaSolver: (challenge) => showXmppCaptcha(
          context, challenge, () => mounted && _current(controller, owner),
        ),
      );
    }
    if (result != null && _current(controller, owner) &&
        _server.text == originalServer && _jid.text == originalJid &&
        _password.text == originalPassword && _ownAccount == ownAccount) {
      setState(() {
        _editing = false;
        _password.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = l10nOf(context);
    final controller = widget.controller;
    final owner = controller.xmppCarrierSettingsOwner;
    final config = controller.xmppCarrierConfig;
    final channel = controller.xmppChannel;
    final theme = Theme.of(context);
    Widget field(
      TextEditingController text,
      String label, {
      bool obscure = false,
      Key? key,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        key: key,
        controller: text,
        enabled: !_busy,
        obscureText: obscure,
        autocorrect: false,
        decoration: InputDecoration(labelText: label, isDense: true),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CarrierSwitch(
          switchKey: const ValueKey('xmpp-carrier-switch'),
          controller: controller,
          kind: TransportKind.xmpp,
          title: 'XMPP',
          subtitle: l10n.xmppCarrierSubtitle,
          configured: config != null,
          busy: _busy,
          run: (action) => _run(controller, owner, action),
          onSetUp: () => _setUp(controller, owner),
          onRemove: controller.disableXmppCarrier,
        ),
        if (config != null)
          ListTile(
            key: const ValueKey('xmpp-carrier-status'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              Icons.circle,
              size: 12,
              color: switch (channel?.state) {
                XmppCarrierState.connected => Colors.green,
                XmppCarrierState.connecting => Colors.amber,
                _ => theme.colorScheme.error,
              },
            ),
            title: SelectableText(config.jid),
            subtitle: Text(
              [
                config.created ? l10n.xmppCreatedAccount : l10n.xmppOwnAccount,
                if (channel?.session?.endpoint case final endpoint?)
                  endpoint.label,
                ?channel?.lastError,
              ].join(' · '),
              maxLines: 3,
            ),
          ),
        if (config != null && !_editing)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('xmpp-change-account'),
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _editing = true;
                      _error = null;
                      _ownAccount = !config.created;
                      if (!config.created) _jid.text = config.jid;
                    }),
              icon: const Icon(Icons.edit_outlined),
              label: Text(l10n.xmppChangeAccount),
            ),
          ),
        if (config == null || _editing) ...[
          if (!_ownAccount)
            field(
              _server,
              l10n.xmppServerField,
              key: const ValueKey('xmpp-server-field'),
            ),
          CheckboxListTile(
            key: const ValueKey('xmpp-own-account'),
            contentPadding: EdgeInsets.zero,
            value: _ownAccount,
            onChanged: _busy
                ? null
                : (value) => setState(() => _ownAccount = value ?? false),
            title: Text(l10n.xmppUseOwnAccount),
            subtitle: Text(l10n.xmppOwnAccountNote),
          ),
          if (_ownAccount) ...[
            field(
              _jid,
              l10n.xmppAddressField,
              key: const ValueKey('xmpp-jid-field'),
            ),
            field(
              _password,
              l10n.xmppPasswordField,
              obscure: true,
              key: const ValueKey('xmpp-password-field'),
            ),
          ],
          if (_editing)
            Row(
              children: [
                FilledButton(
                  key: const ValueKey('xmpp-save-account'),
                  onPressed: _busy ? null : () => _run(controller, owner, () => _setUp(controller, owner)),
                  child: Text(l10n.actionSave),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _editing = false),
                  child: Text(l10n.actionCancel),
                ),
              ],
            ),
        ],
        if (_error != null)
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        if (_webSignups.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(l10n.xmppSignUpOnWebsite),
          for (final server in _webSignups)
            ListTile(
              key: ValueKey('xmpp-web-signup-${server.domain}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(server.domain),
              subtitle: SelectableText(server.url!),
              trailing: TextButton(
                onPressed: () =>
                    controller.openExternalUrl(Uri.parse(server.url!)),
                child: Text(l10n.xmppOpenWebsite),
              ),
            ),
        ],
      ],
    );
  }
}

/// Use the same image validation and prompt in setup and in Settings.
Future<String?> showXmppCaptcha(BuildContext context,
    XmppCaptchaChallenge challenge, bool Function() current) async {
    if (!context.mounted || !current()) return null;
    // Second layer: what the engine itself says the picture measures.
    if (!await captchaImageFitsToShow(challenge.image)) {
      throw StateError('The CAPTCHA picture is not one Conest will show.');
    }
    if (!context.mounted || !current()) return null;
    final l10n = l10nOf(context);
    final answer = TextEditingController();
    try {
      final result = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text(
            '${l10n.xmppCaptchaTitle}: ${serverText(challenge.domain, 80)}',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (challenge.instructions case final text?) ...[
                Text(text),
                const SizedBox(height: 8),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 140),
                child: Image.memory(
                  challenge.image,
                  key: const ValueKey('xmpp-captcha-image'),
                  fit: BoxFit.contain,
                  cacheWidth: 400,
                  errorBuilder: (_, _, _) => const Icon(Icons.broken_image),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('xmpp-captcha-answer'),
                controller: answer,
                autofocus: true,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: l10n.xmppCaptchaAnswerField,
                  isDense: true,
                ),
                onSubmitted: (value) => Navigator.pop(context, value),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.actionCancel),
            ),
            FilledButton(
              key: const ValueKey('xmpp-captcha-send'),
              onPressed: () => Navigator.pop(context, answer.text),
              child: Text(l10n.actionContinue),
            ),
          ],
        ),
      );
      return current() ? result : null;
    } finally {
      answer.dispose();
    }
  }
