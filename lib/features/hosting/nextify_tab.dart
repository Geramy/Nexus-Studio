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

/// The "Nextify" half of the Hosting tab: connect with an API key, sign in on
/// the site in your browser, host the current project, and manage existing
/// instances — all natively via the Nextify API.
class NextifyTab extends ConsumerStatefulWidget {
  final int projectPk;
  const NextifyTab({super.key, required this.projectPk});

  @override
  ConsumerState<NextifyTab> createState() => _NextifyTabState();
}

class _NextifyTabState extends ConsumerState<NextifyTab> {
  static const _siteUrl = 'https://nextifynow.com/';

  final _keyCtrl = TextEditingController();
  bool _busy = false;
  bool _connected = false;
  String? _error;
  NextifyAccount? _account;
  String? _limits;
  List<NextifyInstance> _instances = const [];
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _loadStoredKey();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _keyCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStoredKey() async {
    final stored = (await ref.read(nextifyKeyStoreProvider).read()) ?? '';
    if (!mounted) return;
    setState(() => _keyCtrl.text = stored);
    if (stored.trim().isNotEmpty) await _refresh();
  }

  NextifyClient? _client() {
    final key = _keyCtrl.text.trim();
    if (key.isEmpty) return null;
    return NextifyClient(key);
  }

  Future<void> _refresh() async {
    final client = _client();
    if (client == null) {
      if (mounted) setState(() => _connected = false);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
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
        _error = 'Could not reach Nextify: $e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveKey() async {
    final key = _keyCtrl.text.trim();
    if (key.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a Nextify API key.')),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    await ref.read(nextifyKeyStoreProvider).write(key);
    await _refresh();
  }

  Future<void> _removeKey() async {
    await ref.read(nextifyKeyStoreProvider).delete();
    setState(() {
      _keyCtrl.clear();
      _connected = false;
      _account = null;
      _instances = const [];
      _error = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Nextify key removed.')),
    );
  }

  Future<void> _deleteInstance(NextifyInstance inst) async {
    final client = _client();
    if (client == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete instance'),
        content: Text('Delete "${inst.name}"? This stops it and ends billing.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await client.deleteInstance(inst.id);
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
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
      children: [
        _Card(
          theme: theme,
          title: 'Connect to Nextify',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 8),
              TextField(
                controller: _keyCtrl,
                obscureText: true,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'API key',
                  hintText: 'nxt_…',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _saveKey,
                    icon: const Icon(Icons.link, size: 16),
                    label: const Text('Save & connect'),
                  ),
                  TextButton.icon(
                    onPressed: () => unawaited(openUrl(_siteUrl)),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('Sign in on Nextify'),
                  ),
                  if (_connected)
                    TextButton.icon(
                      onPressed: _removeKey,
                      icon: const Icon(Icons.link_off, size: 16),
                      label: const Text('Remove key'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Create or manage API keys on the Nextify site, then paste one '
                'here to connect. The key is stored in your OS keychain.',
                style: TextStyle(fontSize: 12, color: theme.colorScheme.outline),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!,
                    style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
              ],
              if (_connected && _account != null) ...[
                const SizedBox(height: 12),
                _kv(theme, 'Account', _account!.accountName),
                _kv(theme, 'Plan', _account!.plan),
                _kv(theme, 'Status', _account!.tenantStatus),
                if (_limits != null && _limits!.isNotEmpty)
                  _kv(theme, 'Limits', _limits!),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Card(
          theme: theme,
          title: 'Host this project',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 8),
              Text(
                'Deploy this project to a fresh Nextify VM (or reuse a same-'
                'named instance). Code is pushed over SSH and built on the box.',
                style:
                    TextStyle(fontSize: 13, color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _hostWithNextify,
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
                    'Connect with a Nextify key to see your instances.',
                    style:
                        TextStyle(fontSize: 13, color: theme.colorScheme.outline),
                  ),
                ),
              for (final inst in _instances) _InstanceRow(
                inst: inst,
                onDelete: () => _deleteInstance(inst),
              ),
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
                      child: Text(
                        inst.status,
                        style: const TextStyle(fontSize: 11),
                      ),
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
                  style: TextStyle(fontSize: 12, color: theme.colorScheme.outline),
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
