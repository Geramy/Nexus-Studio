// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nexus_projects_client/core/providers/database_provider.dart';
import 'package:nexus_projects_client/features/docker/launch_project_dialog.dart';
import 'package:nexus_projects_client/features/docker/platform_launch.dart'
    show openUrl;
import 'package:nexus_projects_client/infrastructure/nextify/nextify_client.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_key_store.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_models.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_providers.dart';

/// The "Nextify" half of the Hosting tab. Nextify caps hosting **per key**
/// (bot prevention), so customers keep several keys and pick which one to host
/// with. Layout: a Keys card (generate / list / select / rename / delete), the
/// selected key's account, "Host with Nextify" (uses the selected key), and the
/// selected key's instances.
class NextifyTab extends ConsumerStatefulWidget {
  final int projectPk;
  const NextifyTab({super.key, required this.projectPk});

  @override
  ConsumerState<NextifyTab> createState() => _NextifyTabState();
}

class _NextifyTabState extends ConsumerState<NextifyTab> {
  bool _busy = false;
  bool _connected = false;
  String? _error;
  NextifyAccount? _account;
  String? _limits;
  List<NextifyInstance> _instances = const [];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rec =
          await ref.read(nextifyKeyManagerProvider).selected();
      if (rec == null) {
        if (mounted) setState(() {
          _connected = false;
          _account = null;
          _limits = null;
          _instances = const [];
        });
        return;
      }
      final client = NextifyClient(rec.token.trim());
      final account = await client.me();
      final limits = await client.limitsSummary();
      final instances = await client.listInstances();
      if (!mounted) return;
      setState(() {
        _account = account;
        _limits = limits;
        _instances = instances;
        _connected = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connected = false;
        _account = null;
        _limits = null;
        _instances = const [];
        _error = 'Could not reach Nextify: $e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _invalidate() {
    ref.invalidate(nextifyKeysProvider);
    ref.invalidate(nextifySelectedKeyIdProvider);
    ref.invalidate(nextifyClientProvider);
  }

  Future<void> _addKey() async {
    final labelCtrl = TextEditingController();
    final tokenCtrl = TextEditingController();
    final added = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add a Nextify key'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Create a key in the Nextify portal, then paste it '
                  'here. Each key has its own hosting limit.',
                  style: TextStyle(fontSize: 13)),
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: () => unawaited(openUrl(kNextifyTokensUrl)),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Open Nextify to create a key'),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: labelCtrl,
                decoration: const InputDecoration(
                  labelText: 'Label (optional)',
                  hintText: 'e.g. Web, Mobile, Staging',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: tokenCtrl,
                obscureText: true,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'API key',
                  hintText: 'nxt_…',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final token = tokenCtrl.text.trim();
              if (token.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Paste a Nextify API key.')));
                return;
              }
              final mgr = ref.read(nextifyKeyManagerProvider);
              final rec =
                  await mgr.add(label: labelCtrl.text, token: token);
              await mgr.select(rec.id);
              Navigator.pop(ctx, true);
            },
            child: const Text('Add & select'),
          ),
        ],
      ),
    );
    if (added == true) {
      _invalidate();
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Key added and selected.')));
      }
    }
  }

  Future<void> _selectKey(String id) async {
    await ref.read(nextifyKeyManagerProvider).select(id);
    _invalidate();
    await _refresh();
  }

  Future<void> _renameKey(NextifyKeyRecord k) async {
    final ctrl = TextEditingController(text: k.label);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename key'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
              labelText: 'Label', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(nextifyKeyManagerProvider).rename(k.id, ctrl.text);
    ref.invalidate(nextifyKeysProvider);
  }

  Future<void> _deleteKey(NextifyKeyRecord k) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove key'),
        content: Text('Remove "${k.label}" (${k.maskedToken})? Instances '
            'running under it are not touched.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(
                  'Remove', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(nextifyKeyManagerProvider).remove(k.id);
    _invalidate();
    await _refresh();
  }

  Future<void> _deleteInstance(NextifyInstance inst) async {
    final rec = await ref.read(nextifyKeyManagerProvider).selected();
    if (rec == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete instance'),
        content: Text('Delete "${inst.name}"? This stops it and ends billing.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(
                  'Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await NextifyClient(rec.token.trim()).deleteInstance(inst.id);
      await _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Delete failed: $e')));
      }
    }
  }

  Future<void> _hostWithNextify() async {
    final db = ref.read(nexusDatabaseProvider);
    await LaunchProjectDialog.show(
      context,
      projectPk: widget.projectPk,
      db: db,
      initialNextify: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Re-pull account/instances when the active key changes (e.g. selected via
    // the launch dialog). Guarded so the initial null→value emission doesn't
    // re-fetch (initState already did).
    ref.listen(nextifySelectedKeyIdProvider, (prev, next) {
      if (prev != null && prev != next) _refresh();
    });
    final theme = Theme.of(context);
    final keysAsync = ref.watch(nextifyKeysProvider);
    final selId = ref.watch(nextifySelectedKeyIdProvider).value;

    return ListView(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
      children: [
        _Card(
          theme: theme,
          title: 'Nextify keys',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: _addKey,
                  icon: const Icon(Icons.key, size: 16),
                  label: const Text('Generate / add key'),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Each key has its own hosting limit. Select which one to host '
                'with — "Host with Nextify" uses the selected key.',
                style: TextStyle(fontSize: 12, color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 8),
              keysAsync.when(
                loading: () => const Padding(
                    padding: EdgeInsets.all(12),
                    child: Center(child: CircularProgressIndicator())),
                error: (e, _) => Text('Could not load keys: $e',
                    style: const TextStyle(color: Colors.red)),
                data: (keys) => keys.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'No keys yet. Add one to start hosting.',
                          style: TextStyle(
                              fontSize: 13, color: theme.colorScheme.outline),
                        ),
                      )
                    : Column(
                        children: [
                          for (final k in keys)
                            _KeyRow(
                              rec: k,
                              selected: k.id == selId,
                              onSelect: () => _selectKey(k.id),
                              onRename: () => _renameKey(k),
                              onDelete: () => _deleteKey(k),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(_error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
          ),
        ],
        if (_connected && _account != null) ...[
          const SizedBox(height: 14),
          _Card(
            theme: theme,
            title: 'Account',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 8),
                _kv(theme, 'Account', _account!.accountName),
                _kv(theme, 'Plan', _account!.plan),
                _kv(theme, 'Status', _account!.tenantStatus),
                if (_limits != null && _limits!.isNotEmpty)
                  _kv(theme, 'Limits', _limits!),
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        _Card(
          theme: theme,
          title: 'Host this project',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 8),
              Text(
                'Deploy this project to a Nextify VM using the selected key '
                '(or override the key in the dialog). Code is pushed over SSH '
                'and built on the box.',
                style:
                    TextStyle(fontSize: 13, color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: selId == null ? null : _hostWithNextify,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 20, vertical: 12),
                ),
                icon: const Icon(Icons.cloud_upload_outlined),
                label: const Text(
                  'Host with Nextify',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (selId == null)
                const SizedBox(height: 8),
              if (selId == null)
                Text(
                  'Add a Nextify key above first.',
                  style: TextStyle(
                      fontSize: 12, color: theme.colorScheme.outline),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Card(
          theme: theme,
          title: 'Instances (${_instances.length})',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  tooltip: 'Refresh',
                  icon: Icon(
                    Icons.refresh,
                    size: 18,
                    color: _busy ? theme.colorScheme.outline : null,
                  ),
                  onPressed: _busy ? null : _refresh,
                ),
              ),
              if (!_connected)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Select a key above to see its instances.',
                    style: TextStyle(
                        fontSize: 13, color: theme.colorScheme.outline),
                  ),
                ),
              for (final inst in _instances)
                _InstanceRow(inst: inst, onDelete: () => _deleteInstance(inst)),
            ],
          ),
        ),
      ],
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

class _KeyRow extends StatelessWidget {
  final NextifyKeyRecord rec;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  const _KeyRow({
    required this.rec,
    required this.selected,
    required this.onSelect,
    required this.onRename,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onSelect,
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primaryContainer.withValues(alpha: 0.5)
              : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
          border: Border.all(
            color: selected
                ? theme.colorScheme.primary
                : theme.colorScheme.outlineVariant,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 18,
              color: selected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outline,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    rec.label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  Text(rec.maskedToken,
                      style: TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                          color: theme.colorScheme.outline)),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Rename',
              icon: const Icon(Icons.edit_outlined, size: 18),
              onPressed: onRename,
            ),
            IconButton(
              tooltip: 'Remove',
              icon:
                  const Icon(Icons.delete_outline, size: 18, color: Colors.red),
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final ThemeData theme;
  final String title;
  final Widget child;
  const _Card({required this.theme, required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700)),
          child,
        ],
      ),
    );
  }
}

class _InstanceRow extends StatelessWidget {
  final NextifyInstance inst;
  final VoidCallback onDelete;
  const _InstanceRow({required this.inst, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ip = inst.publicIp;
    final running = inst.status == 'running';
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            running ? Icons.circle : Icons.radio_button_unchecked,
            size: 10,
            color: running ? Colors.green : theme.colorScheme.outline,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        inst.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: running
                            ? Colors.green.withValues(alpha: 0.15)
                            : theme.colorScheme.outlineVariant,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(inst.status,
                          style: const TextStyle(fontSize: 11)),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (ip != null && ip.isNotEmpty) ip,
                    inst.machineType ?? '',
                    inst.region ?? '',
                  ].where((s) => s.isNotEmpty).join('  ·  '),
                  style: TextStyle(
                      fontSize: 12, color: theme.colorScheme.outline),
                ),
              ],
            ),
          ),
          if (ip != null && ip.isNotEmpty)
            IconButton(
              tooltip: 'Open in browser',
              icon: const Icon(Icons.open_in_new, size: 18),
              onPressed: () => unawaited(openUrl('http://$ip/')),
            ),
          IconButton(
            tooltip: 'Delete',
            icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}
