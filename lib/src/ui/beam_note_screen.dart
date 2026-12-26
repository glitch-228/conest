import 'dart:convert';

import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../beam_note_picker.dart';
import '../messenger_controller.dart';
import 'route_visibility.dart';

/// Manual file exchange only. The local note never enters chat history.
class BeamNoteScreen extends StatefulWidget {
  const BeamNoteScreen({super.key, required this.peer, required this.picker});

  final BeamNotePeer peer;
  final BeamNotePicker picker;

  @override
  State<BeamNoteScreen> createState() => _BeamNoteScreenState();
}

class _BeamNoteScreenState extends State<BeamNoteScreen> {
  final _draft = TextEditingController();
  Listenable? _ownerChanges;
  bool _busy = false;
  bool _retired = false;
  bool _savePending = false;
  String? _opened;
  bool _openError = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _retired = !widget.peer.current;
    if (!_retired) {
      _ownerChanges = widget.peer.changes..addListener(_checkOwner);
    }
  }

  @override
  void didUpdateWidget(BeamNoteScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.peer, oldWidget.peer) ||
        !identical(widget.picker, oldWidget.picker)) {
      _ownerChanges?.removeListener(_checkOwner);
      _ownerChanges = null;
      _retire();
    }
  }

  void _retire() {
    _retired = true;
    _draft.clear();
    _opened = _status = null;
  }

  void _checkOwner() {
    if (mounted && !_retired && !widget.peer.current) setState(_retire);
  }

  @override
  void dispose() {
    _ownerChanges?.removeListener(_checkOwner);
    _draft.dispose();
    super.dispose();
  }

  bool _foreground() =>
      mounted &&
      !_retired &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      allContainingRoutesCurrent(context);

  Future<void> _exchange({required bool save}) async {
    if (_busy || !_foreground() || !widget.peer.current) return;
    final text = _draft.text;
    if (save && !BeamNotePeer.validText(text)) return;
    final strings = l10nOf(context);
    final peer = widget.peer;
    final picker = widget.picker;
    bool wanted() => _foreground() && (!save || text == _draft.text);
    setState(() => _busy = true);
    void failed() {
      if (!mounted || _retired) return;
      if (save) {
        if (!_savePending) _status = strings.beamNoteError;
      } else {
        _opened = null;
        _openError = true;
      }
    }

    BeamNoteDestination? destination;
    try {
      if (!save) {
        final bytes = await picker.chooseSource(() => wanted() && peer.current);
        if (bytes == null || !wanted()) return;
        final clear = await peer.open(bytes, wanted);
        if (wanted() && peer.current) {
          _opened = clear;
          _openError = false;
        }
        return;
      }
      destination = await picker.chooseDestination();
      if (destination == null || !mounted || !wanted() || !peer.current) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(strings.beamNoteConfirm),
          content: Text(strings.beamNoteEmpty),
          actions: [
            TextButton(
              onPressed: () {
                if (context.mounted && allContainingRoutesCurrent(context)) {
                  Navigator.of(context).pop(false);
                }
              },
              child: Text(strings.actionCancel),
            ),
            FilledButton(
              onPressed: () {
                if (context.mounted && allContainingRoutesCurrent(context)) {
                  Navigator.of(context).pop(true);
                }
              },
              child: Text(strings.actionSave),
            ),
          ],
        ),
      );
      if (approved != true || !wanted()) return;
      _status = null;
      _savePending = true;
      await peer.save(text, destination, wanted);
      if (wanted() && peer.current) {
        _savePending = false;
        _draft.clear();
        _status = strings.beamNoteSaved;
      }
    } catch (_) {
      failed();
    } finally {
      try {
        await destination?.discard();
      } catch (_) {
        failed();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = l10nOf(context);
    final peer = widget.peer.contact;
    return Scaffold(
      appBar: AppBar(title: Text(t.beamNoteTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (_retired) ...[
              Text(t.beamNoteRetired),
              Text(t.beamNoteEmpty),
            ] else ...[
              Text(peer.alias, style: Theme.of(context).textTheme.titleLarge),
              Text(t.uiPinnedValue834309(peer.shortSafetyNumber.toString())),
              const SizedBox(height: 16),
              Text(t.beamNoteIntro),
              const SizedBox(height: 8),
              Text(t.beamNotePrivacy),
              Text(t.beamNoteEmpty),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _exchange(save: false),
                icon: const Icon(Icons.file_open_outlined),
                label: Text(t.beamNoteOpen),
              ),
              if (_openError) Text(t.beamNoteError),
              if (_opened case final note?)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(note),
                  ),
                ),
              const Divider(height: 32),
              TextField(
                controller: _draft,
                enabled: !_busy,
                minLines: 3,
                maxLines: 6,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                maxLength: BeamNotePeer.maxBytes,
                onChanged: (_) {
                  if (_status != null) setState(() => _status = null);
                },
                buildCounter:
                    (
                      context, {
                      required currentLength,
                      required isFocused,
                      required maxLength,
                    }) {
                      final count = utf8.encode(_draft.text).length;
                      final overflow = count > BeamNotePeer.maxBytes;
                      return Text(
                        '$count / ${BeamNotePeer.maxBytes}',
                        style: overflow
                            ? TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              )
                            : null,
                      );
                    },
                decoration: InputDecoration(labelText: t.beamNoteText),
              ),
              ValueListenableBuilder(
                valueListenable: _draft,
                builder: (context, value, child) => FilledButton.icon(
                  onPressed: _busy || !BeamNotePeer.validText(value.text)
                      ? null
                      : () => _exchange(save: true),
                  icon: const Icon(Icons.save_outlined),
                  label: child!,
                ),
                child: Text(t.beamNoteChoose),
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_status case final status?) Text(status),
            ],
            if (_savePending && !_busy) Text(t.beamNoteUncertain),
          ],
        ),
      ),
    );
  }
}

class BeamNoteDialog extends StatelessWidget {
  const BeamNoteDialog({
    super.key,
    required this.choices,
    required this.sameView,
  });

  final BeamNoteChoices choices;
  final bool Function() sameView;

  @override
  Widget build(BuildContext context) {
    final strings = l10nOf(context);
    return AlertDialog(
      title: Text(strings.beamNoteTitle),
      content: SizedBox(
        width: 440,
        height: 360,
        child: !sameView() || !choices.current
            ? Text(strings.beamNoteRetired)
            : ListenableBuilder(
                listenable: choices.changes,
                builder: (context, _) {
                  if (!sameView() || !choices.current) {
                    return Text(strings.beamNoteRetired);
                  }
                  if (choices.peers.isEmpty) {
                    return Text(strings.beamNoteNoContacts);
                  }
                  return ListView.builder(
                    itemCount: choices.peers.length,
                    itemBuilder: (context, index) {
                      final peer = choices.peers[index];
                      final contact = peer.contact;
                      return ListTile(
                        title: Text(contact.alias),
                        subtitle: Text(
                          strings.uiPinnedValue834309(
                            contact.shortSafetyNumber.toString(),
                          ),
                        ),
                        onTap: () {
                          if (context.mounted &&
                              sameView() &&
                              allContainingRoutesCurrent(context) &&
                              choices.current &&
                              peer.current) {
                            Navigator.of(context).pop(peer);
                          }
                        },
                      );
                    },
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (context.mounted && allContainingRoutesCurrent(context)) {
              Navigator.of(context).pop();
            }
          },
          child: Text(strings.actionCancel),
        ),
      ],
    );
  }
}
