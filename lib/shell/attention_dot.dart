import 'package:flutter/material.dart';

import '../core/sync/sync_service.dart';
import '../core/theme.dart';

/// The quiet dot on the profile picture: sync keeps failing, or another device deleted a lot at once.
/// Nothing at all when everything is fine.
class AttentionDot extends StatelessWidget {
  const AttentionDot({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sync = SyncService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([sync.failures, sync.bigDeletion]),
      builder: (context, _) {
        final failing = sync.failures.value >= SyncService.failuresToShow;
        if (!failing && sync.bigDeletion.value == null) return const SizedBox.shrink();
        return Semantics(
          label: failing ? 'Sync is failing' : 'Many things were deleted',
          child: Container(
            key: ValueKey(failing ? 'sync-failing-dot' : 'big-deletion-dot'),
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: p.accent,
              shape: BoxShape.circle,
              border: Border.all(color: p.background, width: 2),
            ),
          ),
        );
      },
    );
  }
}
