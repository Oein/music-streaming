import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'update_service.dart';

/// Shows the available update. Closing it leaves a running download going.
Future<void> showUpdateDialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => const UpdateDialog(),
    );

class UpdateDialog extends StatelessWidget {
  const UpdateDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = context.watch<UpdateService>();
    final update = updates.available;
    if (update == null) {
      return AlertDialog(
        title: const Text('No update available'),
        actions: [_close(context, 'Close')],
      );
    }
    final theme = Theme.of(context);
    final downloading = updates.status == UpdateStatus.downloading;
    final installing = updates.status == UpdateStatus.installing;
    final sizeMB = update.size / (1024 * 1024);
    return AlertDialog(
      scrollable: true,
      title: Text('Version ${update.version} is available'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text([
            'You have ${updates.currentVersion}.',
            switch (updates.method) {
              UpdateMethod.install => 'Download size: '
                  '${sizeMB.toStringAsFixed(0)} MB. Playback stops while the '
                  'app restarts.',
              UpdateMethod.openPage =>
                'Download it from the release page and install it the way you '
                    'installed this app.',
              UpdateMethod.reload => 'Reload the page to use it.',
            },
          ].join(' ')),
          if (update.notes.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(update.notes, style: theme.textTheme.bodySmall),
          ],
          if (downloading || installing) ...[
            const SizedBox(height: 20),
            LinearProgressIndicator(
                value: downloading ? updates.progress : null),
            const SizedBox(height: 8),
            Text(downloading
                ? 'Downloading… ${(updates.progress * 100).round()}%'
                : 'Installing…'),
          ],
          if (updates.error != null) ...[
            const SizedBox(height: 16),
            Text(updates.error!,
                style: TextStyle(color: theme.colorScheme.error)),
          ],
        ],
      ),
      actions: [
        if (downloading)
          TextButton(
            onPressed: updates.cancelDownload,
            child: const Text('Cancel download'),
          )
        else if (!installing && updates.error != null)
          TextButton(
            onPressed: updates.openPage,
            child: const Text('Release page'),
          ),
        _close(context, updates.busy ? 'Hide' : 'Later'),
        if (!downloading && !installing)
          FilledButton(
            onPressed: updates.busy ? null : updates.apply,
            child: Text(switch (updates.method) {
              UpdateMethod.install => 'Update',
              UpdateMethod.openPage => 'Release page',
              UpdateMethod.reload => 'Reload',
            }),
          ),
      ],
    );
  }

  Widget _close(BuildContext context, String label) =>
      TextButton(onPressed: () => Navigator.pop(context), child: Text(label));
}
