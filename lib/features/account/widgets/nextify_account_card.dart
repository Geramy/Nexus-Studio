// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nexus_projects_client/core/providers/app_shell_provider.dart';
import 'package:nexus_projects_client/features/hosting/hosting_page.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_providers.dart';

/// Compact Nextify status on the Account page: how many keys are stored, the
/// selected key's account, and a shortcut to manage keys in the Hosting tab.
/// (Key create/select/delete live in the Hosting → Nextify "Keys" card.)
class NextifyAccountCard extends ConsumerWidget {
  const NextifyAccountCard({super.key});

  void _manage(WidgetRef ref) {
    ref.read(hostingTabProvider.notifier).state = 0; // Nextify tab
    ref.read(currentMainViewProvider.notifier).setView(MainView.hosting);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final keysCount =
        (ref.watch(nextifyKeysProvider).value ?? const []).length;
    final accountAsync = ref.watch(nextifyAccountProvider);
    final account = accountAsync.value;
    final connected = account != null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.cloud,
                    size: 16, color: theme.colorScheme.outline),
                const SizedBox(width: 8),
                const Text('Nextify',
                    style: TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
                const Spacer(),
                _StatusChip(
                  label: keysCount == 0
                      ? 'Not set up'
                      : '$keysCount ${keysCount == 1 ? 'key' : 'keys'}',
                  active: connected,
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (keysCount == 0)
              Text(
                'No Nextify keys yet. Add one to host projects in the cloud.',
                style: TextStyle(
                    fontSize: 13, color: theme.colorScheme.outline),
              )
            else if (accountAsync.isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (account != null) ...[
              _kv(theme, 'Account', account.accountName),
              _kv(theme, 'Plan', account.plan),
            ]
            else
              Text(
                '$keysCount ${keysCount == 1 ? 'key' : 'keys'} saved — open '
                'Hosting to check the connection.',
                style: TextStyle(
                    fontSize: 13, color: theme.colorScheme.outline),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: () => _manage(ref),
                icon: const Icon(Icons.settings, size: 16),
                label: const Text('Manage keys'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _kv(ThemeData theme, String k, String v) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        SizedBox(
          width: 72,
          child: Text(k,
              style: TextStyle(fontSize: 13, color: theme.colorScheme.outline)),
        ),
        Expanded(
          child: Text(v,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ),
      ],
    ),
  );
}

class _StatusChip extends StatelessWidget {
  final String label;
  final bool active;
  const _StatusChip({required this.label, required this.active});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = active
        ? Colors.green
        : theme.colorScheme.outline;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle,
              size: 8, color: active ? Colors.green : theme.colorScheme.outline),
          const SizedBox(width: 6),
          Text(label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }
}
