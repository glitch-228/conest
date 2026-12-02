import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../messenger_controller.dart';
import '../models.dart';

Future<void> showDeltaStorageSheet(
  BuildContext context,
  MessengerController controller,
) async {
  // Resolve and deduplicate descriptors once when opening, never in row builds.
  final files = controller.deltaLocalFiles;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => DeltaStorageSheetContent(
      files: files,
      onEvict: controller.evictAttachment,
    ),
  );
}

/// Internal sheet body split out so its confirm/cancel flow can be tested
/// without running real filesystem work in Flutter's fake-async widget zone.
class DeltaStorageSheetContent extends StatefulWidget {
  const DeltaStorageSheetContent({
    super.key,
    required this.files,
    required this.onEvict,
  });

  final List<AttachmentDescriptor> files;
  final Future<void> Function(String id) onEvict;

  @override
  State<DeltaStorageSheetContent> createState() =>
      _DeltaStorageSheetContentState();
}

class _DeltaStorageSheetContentState extends State<DeltaStorageSheetContent> {
  late final List<AttachmentDescriptor> _files = List.of(widget.files);

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .7,
      child: Column(
        children: [
          ListTile(title: Text(l10nOf(context).deltaFreeSpace)),
          Expanded(
            child: ListView.builder(
              itemCount: _files.length,
              itemBuilder: (context, index) {
                final file = _files[index];
                return ListTile(
                  title: Text(file.fileName),
                  subtitle: Text(
                    '${(file.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (dialog) => AlertDialog(
                          content: Text(l10nOf(dialog).deltaDeleteLocalFile),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dialog, false),
                              child: Text(
                                MaterialLocalizations.of(
                                  dialog,
                                ).cancelButtonLabel,
                              ),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(dialog, true),
                              child: Text(
                                MaterialLocalizations.of(
                                  dialog,
                                ).deleteButtonTooltip,
                              ),
                            ),
                          ],
                        ),
                      );
                      if (confirmed != true) return;
                      try {
                        await widget.onEvict(file.id);
                        if (mounted) setState(() => _files.remove(file));
                      } catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text('$error')));
                        }
                      }
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
