// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:nexus_projects_client/core/providers/app_shell_provider.dart';
import 'package:nexus_projects_client/features/ai_providers/ai_providers_page.dart';
import 'package:nexus_projects_client/features/hosting/custom_servers_tab.dart';
import 'package:nexus_projects_client/features/hosting/nextify_tab.dart';

/// Top-level "Hosting" tab. Replaces the old "AI Providers" destination.
///
/// Three sections:
///  * **Nextify** — connect + host + manage instances on our managed cloud.
///  * **Custom Servers** — your own servers (host / port / key) to deploy to.
///  * **AI Servers** — the original Lemonade inference-server management.
class HostingPage extends ConsumerWidget {
  const HostingPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Hosting',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                'Where your app runs — locally, on Nextify, or on your own '
                'servers.',
                style: TextStyle(fontSize: 13, color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 12),
              const _HostingTabBar(),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: const _HostingBody(),
        ),
      ],
    );
  }
}

class _HostingTabBar extends ConsumerWidget {
  const _HostingTabBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(hostingTabProvider);
    final theme = Theme.of(context);
    Widget tab(int value, String label, IconData icon) {
      final isSel = selected == value;
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () =>
              ref.read(hostingTabProvider.notifier).state = value,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            margin: const EdgeInsets.only(right: 4),
            decoration: BoxDecoration(
              color: isSel
                  ? theme.colorScheme.primary.withValues(alpha: 0.12)
                  : null,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isSel
                    ? theme.colorScheme.primary.withValues(alpha: 0.4)
                    : theme.colorScheme.outlineVariant,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: isSel ? theme.colorScheme.primary : theme.colorScheme.outline,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isSel ? FontWeight.w600 : FontWeight.w500,
                    color: isSel
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        tab(0, 'Nextify', Icons.cloud_outlined),
        tab(1, 'Custom Servers', Icons.dns_outlined),
        tab(2, 'AI Servers', Icons.memory_outlined),
      ],
    );
  }
}

class _HostingBody extends ConsumerWidget {
  const _HostingBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(hostingTabProvider);
    final projectId = ref.watch(currentProjectIdProvider);
    // IndexedStack keeps all three mounted so a Nextify refresh or server list
    // isn't lost when you flip tabs.
    return IndexedStack(
      index: selected,
      children: [
        NextifyTab(projectPk: projectId),
        const CustomServersTab(),
        const AiProvidersPage(),
      ],
    );
  }
}

/// Selected Hosting sub-tab (0 = Nextify, 1 = Custom Servers, 2 = AI Servers).
final hostingTabProvider = StateProvider<int>((ref) => 0);
