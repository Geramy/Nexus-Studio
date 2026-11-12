// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nexus_projects_client/core/providers/app_shell_provider.dart';
import 'package:nexus_projects_client/core/providers/database_provider.dart';
import 'package:nexus_projects_client/infrastructure/build/workspace_materializer.dart';
import 'package:nexus_projects_client/infrastructure/database/nexus_database.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_deploy.dart'
    show nextifyNodeDeployScript;
import 'package:nexus_projects_client/infrastructure/nextify/nextify_ssh.dart';
import 'package:nexus_projects_client/infrastructure/workspace/workspace_provider.dart';

/// Lists custom servers for the focused client.
final customServersProvider =
    FutureProvider.family<List<CustomServer>, int>((ref, clientPk) async {
  final db = ref.watch(nexusDatabaseProvider);
  return db.getCustomServersForClient(clientPk);
});

/// The "Custom Servers" half of Hosting: a registry of the user's own boxes
/// (host / port / SSH key) so they can deploy without relying on Nextify.
class CustomServersTab extends ConsumerWidget {
  const CustomServersTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final clientId = ref.watch(currentClientIdProvider);
    final servers = ref.watch(customServersProvider(clientId));

    return servers.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
          child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Could not load servers: $e',
                  style: const TextStyle(color: Colors.red)))),
      data: (list) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  list.isEmpty
                      ? 'No custom servers yet'
                      : '${list.length} server${list.length == 1 ? '' : 's'}',
                  style: TextStyle(
                      fontSize: 13, color: theme.colorScheme.outline),
                ),
              ),
              FilledButton.icon(
                onPressed: () => _editServer(context, ref,
                    clientId: clientId, existing: null),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add server'),
              ),
            ],
          ),
          if (list.isEmpty) ...[
            const SizedBox(height: 24),
            Center(
              child: Text(
                'Add your own box (host, port, SSH key) to deploy to '
                'directly — no reliance on Nextify. Local Docker hosting '
                'stays the default; this is the self-hosted option.',
                textAlign: TextAlign.center,
                style:
                    TextStyle(fontSize: 13, color: theme.colorScheme.outline),
              ),
            ),
          ],
          const SizedBox(height: 12),
          for (final s in list)
            _ServerCard(
              server: s,
              onEdit: () => _editServer(context, ref,
                  clientId: clientId, existing: s),
              onDelete: () => _deleteServer(context, ref, s),
              onTest: () => _test(context, ref, s),
              onDeploy: () => _deploy(context, ref, s),
            ),
        ],
      ),
    );
  }

  Future<void> _deleteServer(
      BuildContext context, WidgetRef ref, CustomServer s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete server'),
        content: Text('Remove "${s.name}"? This only deletes the saved '
            'record — it does not touch the server itself.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child:
                  const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (ok != true) return;
    final db = ref.read(nexusDatabaseProvider);
    await db.deleteCustomServer(s.server_pk);
    ref.invalidate(customServersProvider(
        ref.read(currentClientIdProvider)));
  }

  String _keyPath(CustomServer s) {
    if (s.sshKeyPath.isNotEmpty) return s.sshKeyPath;
    return '${defaultSshKeyBaseDir()}/id_ed25519';
  }

  Future<void> _test(BuildContext context, WidgetRef ref, CustomServer s) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
        const SnackBar(content: Text('Testing connection…')));
    try {
      final r = await sshRun(
        privPath: _keyPath(s),
        host: s.host,
        user: s.sshUser,
        command: 'echo nexus-ok',
        timeoutSeconds: 20,
      );
      final ok = r.exitCode == 0 && '$r'.contains('nexus-ok');
      messenger.showSnackBar(SnackBar(
        content: Text(ok
            ? 'Connected to ${s.host} as ${s.sshUser}.'
            : 'SSH failed: ${(r.stderr as String).toString().trim()}'),
        backgroundColor: ok ? null : Colors.red,
      ));
    } catch (e) {
      messenger.showSnackBar(
          SnackBar(content: Text('SSH error: $e'), backgroundColor: Colors.red));
    }
  }

  Future<void> _deploy(
      BuildContext context, WidgetRef ref, CustomServer s) async {
    final projectPk = ref.read(currentProjectIdProvider);
    final messenger = ScaffoldMessenger.of(context);
    final log = <String>[];
    void append(String t) => log.add(t);

    // Build a cancellable log dialog up front so progress is visible.
    await showDialog<void>(
      context: context,
      builder: (ctx) => _DeployProgressDialog(
        lines: log,
        title: 'Deploying to ${s.host}',
        onDone: () async {
          try {
            final ws = await ref.read(workspaceFsProvider(projectPk).future);
            append('Packaging the project (working tree)…');
            final mat = await WorkspaceMaterializer().materialize(
                ws, from: '/', tag: 'customdeploy');
            append('Pushing files to ${s.host}:/opt/app over SSH…');
            await pushDirectory(
              localDir: mat.path,
              privPath: _keyPath(s),
              host: s.host,
              user: s.sshUser,
              remoteDir: '/opt/app',
            );
            await mat.dispose();
            append('Uploading deploy script…');
            final script = nextifyNodeDeployScript(local: true);
            final local = File(
                '${Directory.systemTemp.path}/nexus_custom_deploy.sh');
            local.writeAsStringSync(script);
            await scpFile(
              localPath: local.path,
              privPath: _keyPath(s),
              host: s.host,
              user: s.sshUser,
              remotePath: '/opt/app/nexus_deploy.sh',
            );
            append('Starting build in the background (a few minutes)…');
            final run = await sshRun(
              privPath: _keyPath(s),
              host: s.host,
              user: s.sshUser,
              command:
                  'cd /opt/app && (nohup bash nexus_deploy.sh >/dev/null 2>&1 &) && echo launched',
              timeoutSeconds: 60,
            );
            append('${run.stdout}'.trim());
            if (run.exitCode != 0) {
              append('launch failed: ${run.stderr}');
            }
            append('');
            append('When done, the app is served at http://${s.host}/');
            append('(the script installs Node 20, builds, and sets up nginx).');
          } catch (e) {
            append('ERROR: $e');
          } finally {
            await Future<void>.delayed(const Duration(milliseconds: 600));
            if (ctx.mounted) Navigator.pop(ctx);
          }
          messenger.showSnackBar(SnackBar(
            content: Text('Deploy started on ${s.host} — check the site at '
                'http://${s.host}/ in a few minutes.'),
          ));
        },
      ),
    );
  }
}

class _DeployProgressDialog extends StatefulWidget {
  final List<String> lines;
  final String title;
  final Future<void> Function() onDone;
  const _DeployProgressDialog(
      {required this.lines, required this.title, required this.onDone});

  @override
  State<_DeployProgressDialog> createState() => _DeployProgressDialogState();
}

class _DeployProgressDialogState extends State<_DeployProgressDialog> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Fire the (long) deploy in the background; the dialog streams [lines].
    widget.onDone();
    _timer = Timer.periodic(const Duration(milliseconds: 400), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 520,
        height: 280,
        child: SelectableText(
          widget.lines.isEmpty ? 'Starting…' : widget.lines.join('\n'),
          style: const TextStyle(
              fontFamily: 'monospace', fontSize: 12, height: 1.4),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}

class _ServerCard extends StatelessWidget {
  final CustomServer server;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onTest;
  final VoidCallback onDeploy;
  const _ServerCard({
    required this.server,
    required this.onEdit,
    required this.onDelete,
    required this.onTest,
    required this.onDeploy,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Icons.dns_outlined, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(server.name,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 14)),
                const SizedBox(height: 2),
                Text(
                  [
                    '${server.sshUser}@${server.host}:${server.port}',
                    if (server.sshKeyPath.isNotEmpty) 'key: ${server.sshKeyPath}',
                    if (server.notes.isNotEmpty) server.notes,
                  ].where((x) => x.isNotEmpty).join('   ·   '),
                  style:
                      TextStyle(fontSize: 12, color: theme.colorScheme.outline),
                ),
              ],
            ),
          ),
          IconButton(
              tooltip: 'Test connection',
              icon: const Icon(Icons.network_check, size: 18),
              onPressed: onTest),
          IconButton(
              tooltip: 'Deploy current project here',
              icon: const Icon(Icons.rocket_launch, size: 18),
              onPressed: onDeploy),
          IconButton(
              tooltip: 'Edit',
              icon: const Icon(Icons.edit_outlined, size: 18),
              onPressed: onEdit),
          IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline, size: 18,
                  color: Colors.red),
              onPressed: onDelete),
        ],
      ),
    );
  }
}

Future<void> _editServer(BuildContext context, WidgetRef ref,
    {required int clientId, CustomServer? existing}) async {
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final hostCtrl = TextEditingController(text: existing?.host ?? '');
  final portCtrl =
      TextEditingController(text: (existing?.port ?? 22).toString());
  final userCtrl = TextEditingController(text: existing?.sshUser ?? 'root');
  final keyCtrl = TextEditingController(text: existing?.sshKeyPath ?? '');
  final notesCtrl = TextEditingController(text: existing?.notes ?? '');

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(existing == null ? 'Add custom server' : 'Edit ${existing.name}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(
                  labelText: 'Name', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: hostCtrl,
              decoration: const InputDecoration(
                  labelText: 'Host / IP', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: portCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'SSH port', border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: userCtrl,
                    decoration: const InputDecoration(
                        labelText: 'SSH user', border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: keyCtrl,
              decoration: const InputDecoration(
                labelText: 'Private key path',
                hintText: '~/.ssh/id_ed25519 (blank = Nexus deploy key)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: notesCtrl,
              decoration: const InputDecoration(
                  labelText: 'Notes (optional)', border: OutlineInputBorder()),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final name = nameCtrl.text.trim();
            final host = hostCtrl.text.trim();
            final port = int.tryParse(portCtrl.text.trim()) ?? 22;
            if (name.isEmpty || host.isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text('Name and host are required.')));
              return;
            }
            final db = ref.read(nexusDatabaseProvider);
            final keyPath = keyCtrl.text.trim().replaceAll(r'~',
                '${Platform.environment['HOME'] ?? ''}');
            if (existing == null) {
              await db.createCustomServer(CustomServersCompanion.insert(
                client_fk: clientId,
                name: name,
                host: host,
                port: Value(port),
                sshUser: Value(userCtrl.text.trim().isEmpty
                    ? 'root'
                    : userCtrl.text.trim()),
                sshKeyPath: Value(keyPath),
                notes: Value(notesCtrl.text.trim()),
              ));
            } else {
              await db.updateCustomServer(CustomServersCompanion(
                server_pk: Value(existing.server_pk),
                client_fk: Value(existing.client_fk),
                name: Value(name),
                host: Value(host),
                port: Value(port),
                sshUser: Value(userCtrl.text.trim().isEmpty
                    ? 'root'
                    : userCtrl.text.trim()),
                sshKeyPath: Value(keyPath),
                notes: Value(notesCtrl.text.trim()),
              ));
            }
            ref.invalidate(customServersProvider(ref.read(currentClientIdProvider)));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(
                    '${existing == null ? 'Added' : 'Updated'} "$name".')));
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
}
