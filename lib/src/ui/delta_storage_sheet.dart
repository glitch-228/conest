import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../messenger_controller.dart';

Future<void> showDeltaStorageSheet(BuildContext context, MessengerController controller) async {
  // Resolve and deduplicate descriptors once when opening, never in row builds.
  final files = controller.deltaLocalFiles;
  await showModalBottomSheet<void>(context: context, isScrollControlled: true,
    builder: (context) => StatefulBuilder(builder: (context, setState) => SafeArea(
      child: SizedBox(height: MediaQuery.sizeOf(context).height * .7,
        child: Column(children: [
          ListTile(title: Text(l10nOf(context).deltaFreeSpace)),
          Expanded(child: ListView.builder(itemCount: files.length,
            itemBuilder: (context, index) {
              final file = files[index];
              return ListTile(title: Text(file.fileName),
                subtitle: Text('${(file.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB'),
                trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () async {
                  final confirmed = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
                    content: Text(l10nOf(dialog).deltaDeleteLocalFile),
                    actions: [TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(MaterialLocalizations.of(dialog).cancelButtonLabel)),
                      TextButton(onPressed: () => Navigator.pop(dialog, true), child: Text(MaterialLocalizations.of(dialog).deleteButtonTooltip))],
                  ));
                  if (confirmed != true) return;
                  try {
                    await controller.evictAttachment(file.id);
                    if (context.mounted) setState(() => files.remove(file));
                  } catch (error) {
                    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
                  }
                }),
              );
            })),
        ]),
      ),
    )));
}
