// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nexus_projects_client/core/providers/app_shell_provider.dart';
import 'package:nexus_projects_client/features/hosting/hosting_page.dart'
    show hostingTabProvider;
import 'package:nexus_projects_client/infrastructure/nextify/nextify_key_store.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_models.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_providers.dart';

/// Whether a Nextify API key is stored on this machine.
final nextifyKeyPresentProvider = FutureProvider<bool>((ref) async {
  final token = await ref.watch(nextifyKeyStoreProvider).read();
  return token != null && token.trim().isNotEmpty;
});

/// A small Account-page card for the Nextify (sister-company) connection:
/// shows whether an API key is stored and lets you connect / disconnect, with
/// a shortcut to the full Nextify management in the Hosting tab.
class NextifyAccountCard extends ConsumerWidget {
  const NextifyAccountCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasKey = ref.watch(nextifyKeyPresentProvider);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: hasKey.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(16),
            child: Row(children: [
              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              SizedBox(width: 8),
              Text('Nextify'),
            ]),
          ),
          error: (e, _) => _row(context, 'Nextify', 'Could not read Nextify key: $e'),
          data: (present) => present
              ? _row(
                  context,
                  'Nextify',
                  'Nextify key saved. Manage instances and hosting from the '
                  'Hosting tab.',
                  actions: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton.tonal(
                        onPressed: () => _openHostingTab(ref),
                        child: const Text('Manage'),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () => _disconnect(context, ref),
                        child: const Text('Disconnect'),
                      ),
                    ],
                  ),
                )
              : _row(
                  context,
                  'Nextify',
                  'Connect a Nextify API key to host projects on Nextify '
                  '(sister company) cloud VMs.',
                  actions: FilledButton(
                    onPressed: () => _connect(context, ref),
                    child: const Text('Connect'),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String title, String subtitle,
      {Widget? actions}) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.cloud_outlined, size: 18),
            const SizedBox(width: 8),
            Text(title,
                style: const TextStyle(
                    fontWeight: FontWeight.w600, fontSize: 15)),
            const Spacer(),
            if (actions != null) actions,
          ],
        ),
        const SizedBox(height: 8),
        Text(subtitle,
            style: TextStyle(fontSize: 13, color: theme.colorScheme.outline)),
      ],
    );
  }

  void _openHostingTab(WidgetRef ref) {
    ref.read(hostingTabProvider.notifier).state = 0; // Nextify tab
    ref.read(currentMainViewProvider.notifier).setView(MainView.hosting);
  }

  Future<void> _connect(BuildContext context, WidgetRef ref) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Connect to Nextify'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Paste your Nextify API key (nxt_…). You can get one '
                'from the Nextify dashboard.',
                style: TextStyle(fontSize: 13)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'API key',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final k = ctrl.text.trim();
              if (k.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Enter your API key.')));
                return;
              }
              await ref.read(nextifyKeyStoreProvider).write(k);
              ref.invalidate(nextifyClientProvider);
              ref.invalidate(nextifyKeyPresentProvider);
              Navigator.pop(ctx, true);
            },
            child: const Text('Save & connect'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    // Best-effort: verify the key + surface the account, or warn if it's bad.
    try {
      final client = await ref.read(nextifyClientProvider.future);
      final me = await client?.me();
      if (me != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Connected as ${me.accountName} (${me.plan.toUpperCase()}).')));
      }
    } on NextifyApiException catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Key saved, but the API said: ${e.message}'),
        backgroundColor: Colors.red,
      ));
    } catch (_) {}
  }

  Future<void> _disconnect(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect Nextify?'),
        content: const Text(
            'This clears the stored Nextify API key. Running instances are '
            'not touched — only your local connection is removed.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child:
                  const Text('Disconnect', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await ref.read(nextifyKeyStoreProvider).delete();
    ref.invalidate(nextifyClientProvider);
    ref.invalidate(nextifyKeyPresentProvider);
  }
}
