// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nexus_projects_client/core/providers/app_shell_provider.dart';
import 'package:nexus_projects_client/features/projects/exploration/task_generator.dart';
import 'package:nexus_projects_client/infrastructure/build/workspace_materializer.dart';
import 'package:nexus_projects_client/infrastructure/database/nexus_database.dart'
    show NexusDatabase;
import 'package:nexus_projects_client/infrastructure/docker/docker_context_tar.dart';
import 'package:nexus_projects_client/infrastructure/docker/docker_models.dart';
import 'package:nexus_projects_client/infrastructure/docker/docker_providers.dart';
import 'package:nexus_projects_client/infrastructure/exec/captured_run.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_client.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_deploy.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_key_store.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_models.dart';
import 'package:nexus_projects_client/infrastructure/nextify/nextify_providers.dart';
import 'package:nexus_projects_client/infrastructure/workspace/workspace_provider.dart';

import 'dockerfile_templates.dart';
import 'flutter_web_host.dart';
import 'platform_launch.dart';

/// Launch a green project. The target is chosen at the top: a **web** build runs
/// as a local Docker container (and opens in the browser); a **Windows** build
/// compiles the desktop app and launches the `.exe`. Which targets are offered
/// depends on the platforms picked for the project at setup (its `platforms`
/// tags), so a Windows app offers a Windows launch, a web app a container, etc.
class LaunchProjectDialog extends ConsumerStatefulWidget {
  final int projectPk;
  final NexusDatabase db;
  final bool initialNextify;
  const LaunchProjectDialog({
    super.key,
    required this.projectPk,
    required this.db,
    this.initialNextify = false,
  });

  static Future<void> show(
    BuildContext context, {
    required int projectPk,
    required NexusDatabase db,
    bool initialNextify = false,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => LaunchProjectDialog(
          projectPk: projectPk, db: db, initialNextify: initialNextify),
    );
  }

  @override
  ConsumerState<LaunchProjectDialog> createState() =>
      _LaunchProjectDialogState();
}

enum _Target { dockerWeb, nextify, windowsExe }

String _targetLabel(_Target t) => switch (t) {
  _Target.dockerWeb => 'Web — Docker container',
  _Target.nextify => 'Nextify — cloud host (API key)',
  _Target.windowsExe => 'Windows app — .exe',
};

/// Fallback machine list when the catalog can't be fetched (no key / offline).
const _defaultNextifyMachines = [
  NextifyMachine(code: 'sm1.s1-1', vcpu: 1, ramGb: 1, priceMonthCents: 630),
  NextifyMachine(code: 'sm1.s1-2', vcpu: 1, ramGb: 2, priceMonthCents: 1260),
  NextifyMachine(code: 'sm1.s2-2', vcpu: 2, ramGb: 2, priceMonthCents: 1890),
  NextifyMachine(code: 'sm1.s2-4', vcpu: 2, ramGb: 4, priceMonthCents: 2520),
];

enum _Phase { preparing, ready, working, building, done, error }

class _LaunchProjectDialogState extends ConsumerState<LaunchProjectDialog> {
  final _tag = TextEditingController();
  final _dockerfileName = TextEditingController(text: 'Dockerfile');
  final _dockerfile = TextEditingController();
  final _containerName = TextEditingController();
  final _containerPort = TextEditingController(text: '80');
  final _hostPort = TextEditingController();
  final _saveName = TextEditingController(); // windows: output folder/app name
  final _saveLocation = TextEditingController(); // windows: where to save it
  final _scroll = ScrollController();

  final List<DockerBuildEvent> _log = [];
  StreamSubscription<DockerBuildEvent>? _sub;
  _Phase _phase = _Phase.preparing;
  bool _billingNeeded = false; // Nextify 402 -> show the "add a card" pointer
  String _kind = '';
  String _subdir = ''; // project folder holding the manifest ('' = repo root)
  List<_Target> _targets = const [_Target.dockerWeb];
  _Target _target = _Target.dockerWeb;

  // Nextify (cloud hosting) launch state.
  final _nextifyKey = TextEditingController();
  final _nextifyName = TextEditingController();
  List<NextifyMachine> _nextifyMachines = _defaultNextifyMachines;
  String _nextifyMachine = 'sm1.s1-2';
  final String _nextifyRegion = 'us-west-1';

  // Post-launch actions.
  String? _openUrl; // web container → open in browser
  String? _exePath; // windows build → reveal the .exe

  bool get _busy => _phase == _Phase.working || _phase == _Phase.building;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tag.dispose();
    _dockerfileName.dispose();
    _dockerfile.dispose();
    _containerName.dispose();
    _containerPort.dispose();
    _hostPort.dispose();
    _saveName.dispose();
    _saveLocation.dispose();
    _nextifyKey.dispose();
    _nextifyName.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _sanitize(String s) {
    final out = s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_.-]'), '-');
    final trimmed = out.replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');
    return trimmed.isEmpty ? 'app' : trimmed;
  }

  /// The host port Docker binds to [cport] is published a beat AFTER the container
  /// starts, so a single read right after `runContainer` usually comes back null —
  /// which is why the launch found "no port" and never opened the browser even
  /// though the container was up (`0.0.0.0:63986->80/tcp`). Poll briefly for it.
  Future<String?> _hostPortWithRetry(String id, String cport) async {
    final client = ref.read(dockerEngineClientProvider);
    for (var i = 0; i < 15; i++) {
      final hp = await client.containerHostPort(id, cport);
      if (hp != null && hp.isNotEmpty) return hp;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    return null;
  }

  Future<void> _prepare() async {
    try {
      final project = await widget.db.getProjectById(widget.projectPk);
      final base = _sanitize(project?.name ?? 'app');
      _tag.text = '$base:latest';
      _containerName.text = '$base-app';
      // Windows save: default the app/folder name to the project name (folder-safe)
      // and the location to the Desktop.
      final folderName = (project?.name ?? 'app')
          .replaceAll(RegExp(r'[<>:"/\\|?*]'), '')
          .trim();
      _saveName.text = folderName.isEmpty ? 'app' : folderName;
      _saveLocation.text = await desktopDir();

      // Offered targets come from the project's platform tags.
      final tags = await widget.db.getTagsForProject(widget.projectPk);
      final platforms = tags
          .where((t) => t.category == 'platforms' && t.status != 'rejected')
          .map((t) => t.value.toLowerCase())
          .toList();
      final hasWindows = platforms.any((p) => p.contains('windows'));
      final hasWeb =
          platforms.any((p) => p.contains('web')) || platforms.isEmpty;

      final targets = <_Target>[];
      if (Platform.isWindows && hasWindows) targets.add(_Target.windowsExe);
      if (hasWeb || targets.isEmpty) targets.add(_Target.dockerWeb);
      if (hasWeb) targets.add(_Target.nextify);
      _targets = targets;
      _target = targets.first;
      // "Host with Nextify" opens straight onto the Nextify target.
      if (widget.initialNextify && _targets.contains(_Target.nextify)) {
        _target = _Target.nextify;
      }

      final ws = await ref.read(
        workspaceFsProvider(widget.projectPk).future,
      );
      final info = await detectDockerProject(ws);
      final tpl = dockerLaunchTemplate(
        info.kind,
        subdir: info.subdir,
        dotnetAssembly: info.dotnetAssembly,
      );
      _kind = info.kind;
      _subdir = info.subdir;
      _containerPort.text = '${tpl.containerPort}';
      _dockerfile.text = tpl.dockerfile.trim();

      // Nextify: prefill the SELECTED key + default instance name + machines.
      _nextifyName.text = base;
      _nextifyKey.text =
          (await ref.read(nextifyKeyManagerProvider).selected())?.token ?? '';
      if (_nextifyKey.text.trim().isNotEmpty) {
        try {
          final m = await NextifyClient(_nextifyKey.text.trim())
              .machines(region: _nextifyRegion);
          if (m.isNotEmpty) _nextifyMachines = m;
        } catch (_) {}
      }
      if (!_nextifyMachines.any((m) => m.code == _nextifyMachine)) {
        _nextifyMachine = _nextifyMachines.first.code;
      }
      if (!mounted) return;

      if (mounted) setState(() => _phase = _Phase.ready);
    } catch (e) {
      _append(DockerBuildEvent('Could not prepare launch: $e', isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
    }
  }

  void _append(DockerBuildEvent e) {
    if (!mounted) return;
    setState(() => _log.add(e));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _launch() async {
    _openUrl = null;
    _exePath = null;
    setState(() {
      _phase = _Phase.working;
      _log.clear();
    });
    switch (_target) {
      case _Target.dockerWeb:
        await _launchDocker();
      case _Target.nextify:
        await _launchNextify();
      case _Target.windowsExe:
        await _launchWindows();
    }
  }

  // ── Web → Docker container ──────────────────────────────────────────────
  Future<void> _launchDocker() async {
    final tag = _tag.text.trim();
    final dfName = _dockerfileName.text.trim().isEmpty
        ? 'Dockerfile'
        : _dockerfileName.text.trim();
    if (tag.isEmpty) {
      _append(
        const DockerBuildEvent('An image tag is required.', isError: true),
      );
      setState(() => _phase = _Phase.error);
      return;
    }

    // REUSE vs REBUILD: a container named the same already exists on most
    // re-launches. If it was created AFTER the latest CI run, the code hasn't
    // changed since — just (re)start and open it (no rebuild). If it's OLDER
    // than the last CI run, the code moved on: remove it and rebuild fresh.
    final containerName = _containerName.text.trim();
    final cport = _containerPort.text.trim().isEmpty
        ? '80'
        : _containerPort.text.trim();
    debugPrint(
      '[Launch p${widget.projectPk}] launch docker: tag="${_tag.text.trim()}" '
      'kind=$_kind container="$containerName" cport=$cport',
    );
    if (containerName.isNotEmpty) {
      try {
        final client = ref.read(dockerEngineClientProvider);
        final existing = (await client.listContainers()).firstWhere(
          (c) => c.names.contains(containerName),
          orElse: () => const DockerContainer(
            id: '',
            names: [],
            image: '',
            state: '',
            status: '',
          ),
        );
        if (existing.id.isNotEmpty) {
          final ciRun = await widget.db.getLatestCiRunForProject(
            widget.projectPk,
          );
          final ciTime = ciRun?.completedAt ?? ciRun?.createdAt;
          var upToDate =
              existing.created != null &&
              ciTime != null &&
              existing.created!.isAfter(ciTime);
          // A container that has EXITED with a non-zero code crashed (e.g. a
          // broken image: Next.js started without `next build` dies in a second).
          // Re-starting it just crashes it again — rebuild instead so the user
          // isn't pointed at a dead port with no explanation.
          if (upToDate && !existing.isRunning) {
            try {
              final st = await client.containerState(existing.id);
              if (!st.running && (st.exitCode ?? 0) != 0) {
                upToDate = false;
                _append(
                  DockerBuildEvent(
                    '"$containerName" has exited (crashed, code ${st.exitCode}) '
                    '— rebuilding rather than re-starting a broken container.',
                  ),
                );
              }
            } catch (_) {}
          }
          if (upToDate) {
            _append(
              DockerBuildEvent(
                'Reusing "$containerName" — it was built after the last CI run.',
              ),
            );
            if (!existing.isRunning) await client.startContainer(existing.id);
            ref.invalidate(dockerContainersProvider);
            final hp = await _hostPortWithRetry(existing.id, cport);
            if (hp != null && hp.isNotEmpty) {
              final url = 'http://localhost:$hp';
              _openUrl = url;
              _append(DockerBuildEvent('Opening $url'));
              unawaited(openUrl(url));
            } else {
              _append(const DockerBuildEvent('Container is running.'));
            }
            if (mounted) setState(() => _phase = _Phase.done);
            return;
          }
          _append(
            DockerBuildEvent(
              'Replacing "$containerName" — it predates the last CI run.',
            ),
          );
          await client.removeContainer(existing.id, force: true);
          ref.invalidate(dockerContainersProvider);
        }
      } catch (e) {
        // Reuse is best-effort; fall through to a fresh build+run.
        _append(DockerBuildEvent('(reuse check skipped: $e)'));
      }
    }

    _append(DockerBuildEvent('Saving $dfName and building "$tag"…'));
    try {
      final ws = await ref.read(
        workspaceFsProvider(widget.projectPk).future,
      );
      final dfPath = dfName.startsWith('/') ? dfName : '/$dfName';
      await ws.writeString(dfPath, '${_dockerfile.text.trimRight()}\n');
      ref.read(workspaceRevisionProvider(widget.projectPk).notifier).state++;

      final tar = await const DockerContextTar().fromWorkspace(ws);
      final client = ref.read(dockerEngineClientProvider);

      _sub = client
          .buildImage(
            contextTar: tar,
            imageTag: tag,
            dockerfile: dfPath.substring(1),
          )
          .listen(
            _append,
            onError: (e) {
              _append(DockerBuildEvent('$e', isError: true));
              if (mounted) setState(() => _phase = _Phase.error);
            },
            onDone: () {
              ref.invalidate(dockerImagesProvider);
              unawaited(_runContainer(tag));
            },
          );
    } catch (e) {
      _append(DockerBuildEvent('Build failed to start: $e', isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
    }
  }

  Future<void> _runContainer(String tag) async {
    if (!mounted) return;
    if (_log.any((e) => e.isError)) {
      setState(() => _phase = _Phase.error);
      return;
    }
    _append(const DockerBuildEvent('Image built — starting container…'));
    final cport = _containerPort.text.trim().isEmpty
        ? '80'
        : _containerPort.text.trim();
    final requestedHost = _hostPort.text.trim(); // '' → Docker auto-assigns
    try {
      final client = ref.read(dockerEngineClientProvider);
      String id;
      try {
        id = await client.runContainer(
          imageTag: tag,
          name: _containerName.text.trim().isEmpty
              ? null
              : _containerName.text.trim(),
          portBindings: {cport: requestedHost},
        );
      } catch (e) {
        // Host port already taken (e.g. another service on 8080) — retry with an
        // auto-assigned free port so a collision never blocks the launch.
        final msg = '$e'.toLowerCase();
        if (requestedHost.isNotEmpty &&
            (msg.contains('already allocated') ||
                msg.contains('already in use') ||
                msg.contains('port is already'))) {
          _append(
            DockerBuildEvent(
              'Host port $requestedHost is in use — picking a free port…',
            ),
          );
          id = await client.runContainer(
            imageTag: tag,
            name: _containerName.text.trim().isEmpty
                ? null
                : _containerName.text.trim(),
            portBindings: {cport: ''},
          );
        } else {
          rethrow;
        }
      }
      ref.invalidate(dockerContainersProvider);

      // Discover the port Docker actually bound (polling — it publishes a beat
      // after start), then open it in the browser.
      final hostPort = (await _hostPortWithRetry(id, cport)) ?? requestedHost;
      final shortId = id.length > 12 ? id.substring(0, 12) : id;
      final launchUrl = hostPort.isNotEmpty ? 'http://localhost:$hostPort' : '';
      debugPrint(
        '[Launch p${widget.projectPk}] container started: id=$shortId '
        'name="${_containerName.text.trim()}" image=$tag '
        'url=${launchUrl.isEmpty ? '(no host port)' : launchUrl}',
      );
      if (hostPort.isNotEmpty) {
        final url = 'http://localhost:$hostPort';
        _openUrl = url;
        // `next start` (and most web servers) bind a moment AFTER the container
        // starts. Opening the browser immediately makes it hit the port before
        // the server is listening → "This site can't be reached" — even though
        // the site comes up a fraction of a second later and works fine. Wait
        // for a real HTTP answer first, then open the browser.
        _append(DockerBuildEvent('Container started — waiting for $url…'));
        final ready = await _waitForHttp(url, timeoutMs: 25000);
        if (ready) {
          _append(DockerBuildEvent('Site is up — opening $url'));
          unawaited(openUrl(url));
        } else {
          _append(
            DockerBuildEvent(
              'Container is up but the site did not answer HTTP within 25s. '
              'It may still be starting — open $url in a browser in a moment.',
              isError: true,
            ),
          );
          debugPrint(
            '[Launch p${widget.projectPk}] $url not answering HTTP after 25s',
          );
        }
      } else {
        _append(
          DockerBuildEvent('Container started (id $shortId).'),
        );
      }
      // A broken image (e.g. a Next.js app launched without `next build`) starts
      // and crashes within a second, so the browser opens on a dead port with
      // nothing to explain why. Verify the container actually stayed up; if it
      // exited, surface the last lines of its log.
      unawaited(_verifyContainerUp(id));
      if (mounted) setState(() => _phase = _Phase.done);
    } catch (e) {
      _append(DockerBuildEvent('Could not start container: $e', isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
    }
  }

  /// Verify a just-started launch container stayed up. A broken image (e.g. a
  /// Next.js app started without `next build`) crashes within a second, leaving
  /// the browser on a dead port with no explanation. Poll once after a short
  /// grace period; if it exited, tail its log so the real error is visible in
  /// both the dialog and the console.
  Future<void> _verifyContainerUp(String id) async {
    await Future<void>.delayed(const Duration(seconds: 3));
    try {
      final client = ref.read(dockerEngineClientProvider);
      final st = await client.containerState(id);
      if (st.running) {
        debugPrint(
          '[Launch p${widget.projectPk}] container $id still up after 3s ✓',
        );
        return;
      }
      final logs = await client.containerLogs(id, tail: 50);
      final tail = _tailLines(logs, 14);
      _append(
        DockerBuildEvent(
          'Container exited (code ${st.exitCode}) shortly after start — the '
          'site may not work. Last log lines:\n$tail',
          isError: true,
        ),
      );
      debugPrint(
        '[Launch p${widget.projectPk}] container $id EXITED (code '
        '${st.exitCode}, status ${st.status}). Last log lines:\n$tail',
      );
    } catch (e) {
      debugPrint('[Launch p${widget.projectPk}] post-launch check failed: $e');
    }
  }

  /// The last [n] non-empty lines of [s] (compact error tailing).
  String _tailLines(String s, int n) {
    final lines =
        s.split('\n').where((l) => l.trim().isNotEmpty).toList(growable: false);
    if (lines.length <= n) return lines.join('\n');
    return lines.sublist(lines.length - n).join('\n');
  }

  /// Poll [url] until it answers HTTP (2xx–4xx) or [timeoutMs] elapses. A web
  /// server inside a fresh container (e.g. `next start`) binds a moment after
  /// the container starts, so we wait for a real answer before opening the
  /// browser — otherwise it hits the port first and shows "can't be reached".
  Future<bool> _waitForHttp(String url, {int timeoutMs = 25000}) async {
    final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
    final http = HttpClient();
    http.connectionTimeout = const Duration(seconds: 2);
    try {
      while (DateTime.now().isBefore(deadline)) {
        try {
          final req = await http.getUrl(Uri.parse(url));
          final resp = await req.close();
          await resp.drain();
          if (resp.statusCode >= 200 && resp.statusCode < 500) return true;
        } catch (_) {
          // Connection refused / not listening yet — retry.
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    } finally {
      http.close(force: true);
    }
    return false;
  }

  // ── Windows → native .exe ───────────────────────────────────────────────
  Future<void> _launchWindows() async {
    _append(
      const DockerBuildEvent(
        'Building the Windows app (flutter build windows --release)… '
        'the first build can take a few minutes.',
      ),
    );
    MaterializedWorkspace? mat;
    try {
      final ws = await ref.read(
        workspaceFsProvider(widget.projectPk).future,
      );
      mat = await const WorkspaceMaterializer().materialize(ws, tag: 'winlaunch');
      // Build in the app directory (the folder holding pubspec.yaml — often a
      // nested `client/`), not the materialized root, or `flutter create .` would
      // scaffold a default app at the root instead of building the real project.
      final appDir = _subdir.isEmpty
          ? mat.path
          : '${mat.path}${Platform.pathSeparator}'
                '${_subdir.replaceAll('/', Platform.pathSeparator)}';
      // Ensure the Windows platform files exist, then build. `flutter create`
      // only adds the missing windows/ shell — it never touches lib/ source.
      final res = await runCaptured(
        'flutter create . --platforms windows && '
        'flutter pub get && '
        'flutter build windows --release',
        workingDirectory: appDir,
      );
      // Persist the FULL build output to a stable file so a failure stays
      // diagnosable after the (ephemeral) dialog log closes.
      String? logPath;
      try {
        logPath =
            '${Directory.systemTemp.path}${Platform.pathSeparator}nexus_windows_launch.log';
        await File(logPath).writeAsString(res.output);
      } catch (_) {
        logPath = null;
      }
      if (logPath != null) {
        _append(DockerBuildEvent('Full build log saved: $logPath'));
      }
      for (final line in res.output.split('\n')) {
        if (line.trim().isEmpty) continue;
        _append(DockerBuildEvent(line, isError: false));
      }
      if (res.exitCode != 0) {
        _append(
          const DockerBuildEvent('Build failed (see log above).', isError: true),
        );
        if (mounted) setState(() => _phase = _Phase.error);
        await mat.dispose();
        return;
      }

      final exe = await _findWindowsExe(Directory(appDir));
      if (exe == null) {
        _append(
          const DockerBuildEvent(
            'Build succeeded but no .exe was found under build/windows.',
            isError: true,
          ),
        );
        if (mounted) setState(() => _phase = _Phase.error);
        await mat.dispose();
        return;
      }
      // A Flutter Windows app is the WHOLE Release folder (exe + DLLs + data/),
      // not a lone .exe. SAVE that bundle out of the temp build dir into the
      // user's chosen location, named after the app — permanent + clickable —
      // then add a Desktop shortcut. Do NOT auto-launch: the user runs it.
      final releaseDir = File(exe).parent; // <build>/…/Release
      final exeName = exe.split(Platform.pathSeparator).last;
      final name = _saveName.text.trim().isEmpty ? 'app' : _saveName.text.trim();
      final loc = _saveLocation.text.trim().isEmpty
          ? await desktopDir()
          : _saveLocation.text.trim();
      final destDir = '$loc${Platform.pathSeparator}$name';
      _append(DockerBuildEvent('Saving the app to "$destDir"…'));
      try {
        await copyDirectory(releaseDir, Directory(destDir));
      } catch (e) {
        _append(
          DockerBuildEvent('Could not save to "$destDir": $e', isError: true),
        );
        if (mounted) setState(() => _phase = _Phase.error);
        await mat.dispose();
        return;
      }
      final savedExe = '$destDir${Platform.pathSeparator}$exeName';
      // Best-effort Desktop shortcut named after the app.
      try {
        final desk = await desktopDir();
        if (desk.isNotEmpty) {
          await createShortcut(
            '$desk${Platform.pathSeparator}$name.lnk',
            savedExe,
            workingDir: destDir,
          );
          _append(DockerBuildEvent('Desktop shortcut created: $name'));
        }
      } catch (_) {}
      // The saved copy is self-contained, so the temp build dir can be removed.
      await mat.dispose();
      _exePath = savedExe;
      _append(
        const DockerBuildEvent(
          'Done — the app is saved and NOT running. Double-click the Desktop '
          'shortcut (or the .exe in the folder) to launch it.',
        ),
      );
      if (mounted) setState(() => _phase = _Phase.done);
    } catch (e) {
      _append(DockerBuildEvent('Windows build failed: $e', isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
      await mat?.dispose();
    }
  }

  /// Find the built runner .exe under `<dir>/build/windows/**/Release/*.exe`.
  Future<String?> _findWindowsExe(Directory dir) async {
    final buildWin = Directory(
      '${dir.path}${Platform.pathSeparator}build'
      '${Platform.pathSeparator}windows',
    );
    if (!await buildWin.exists()) return null;
    String? candidate;
    await for (final e in buildWin.list(recursive: true, followLinks: false)) {
      if (e is! File || !e.path.toLowerCase().endsWith('.exe')) continue;
      final lower = e.path.toLowerCase();
      // Prefer a Release runner exe; skip plugin/CMake helper exes.
      if (lower.contains('${Platform.pathSeparator}release${Platform.pathSeparator}')) {
        return e.path;
      }
      candidate ??= e.path;
    }
    return candidate;
  }

  // ── Web → Nextify cloud host (API key) ────────────────────────────
  Future<void> _launchNextify() async {
    _billingNeeded = false;
    final key = _nextifyKey.text.trim();
    if (key.isEmpty) {
      _append(const DockerBuildEvent('Enter your Nextify API key first.', isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
      return;
    }
    // Make the key used for this launch the selected one (add it if new), so
    // the Hosting tab reflects it afterwards.
    final mgr = ref.read(nextifyKeyManagerProvider);
    NextifyKeyRecord? existingKey;
    for (final k in await mgr.list()) {
      if (k.token.trim() == key) {
        existingKey = k;
        break;
      }
    }
    if (existingKey != null) {
      await mgr.select(existingKey.id);
    } else {
      final rec = await mgr.add(label: 'Key', token: key);
      await mgr.select(rec.id);
    }
    ref.invalidate(nextifyKeysProvider);
    ref.invalidate(nextifySelectedKeyIdProvider);
    final client = NextifyClient(key);
    final deployer = NextifyDeployer(client);
    final rawName = _nextifyName.text.trim().isEmpty ? 'app' : _nextifyName.text.trim();
    final name = rawName.length > 64 ? rawName.substring(0, 64) : rawName;

    // Reuse a live instance with the same name (names are unique among live
    // resources, so a same-named create would 409).
    NextifyInstance? existing;
    try {
      existing = await deployer.findByName(name);
    } catch (_) {}
    if (existing != null) {
      _append(DockerBuildEvent('Found existing instance "${existing.name}" '
          '(status ${existing.status}, ip ${existing.publicIp ?? '…'}). Reusing it — '
          'delete it first to redeploy fresh code.'));
      if (existing.publicIp != null && existing.publicIp!.isNotEmpty) {
        final url = 'http://${existing.publicIp}/';
        _openUrl = url;
        _append(DockerBuildEvent('Opening $url'));
        unawaited(openUrl(url));
      }
      if (mounted) setState(() => _phase = _Phase.done);
      return;
    }

    // Materialize the current project to a temp dir, then push it over SSH.
    _append(const DockerBuildEvent('Packaging the project (working tree) for upload…'));
    MaterializedWorkspace? mat;
    try {
      final ws = await ref.read(workspaceFsProvider(widget.projectPk).future);
      mat = await WorkspaceMaterializer().materialize(
        ws,
        from: _subdir.isEmpty ? '/' : '/$_subdir',
        tag: 'nextify',
      );

      // If the workspace has no app code yet (never built), run the FULL build
      // pipeline first — generate tasks from the stories, code it, CI — wait
      // for it to finish, then re-materialise the finished app. No "run the
      // build first" dead-end: one click builds AND deploys. If the project is
      // already built, this is skipped and we deploy straight away.
      if (!File('${mat.dir.path}/package.json').existsSync()) {
        final built = await _buildThenRematerialize(mat);
        if (built == null) return; // error already surfaced + phase set
        mat = built;
      }

      _append(DockerBuildEvent('Creating Nextify instance "$name" ($_nextifyMachine, '
          '$_nextifyRegion) and pushing the files over SSH (no Git needed)…'));
      final res = await deployer.launchLocal(
        localDir: mat.dir.path,
        instanceName: name,
        machineType: _nextifyMachine,
        region: _nextifyRegion,
        onProgress: (j) => _append(DockerBuildEvent('Provisioning: ${j.status} '
            '${j.progress?.percent ?? 0}% ${j.progress?.stage ?? ''}')),
      );

      _append(DockerBuildEvent('Instance ${res.instance.id} up (status ${res.instance.status}, '
          'ip ${res.instance.publicIp ?? '…'}).'));
      if (res.url == null) {
        _append(const DockerBuildEvent('Instance is up but no public IP is available yet — '
            'check the Nextify portal.', isError: true));
        if (mounted) setState(() => _phase = _Phase.error);
        return;
      }
      _append(DockerBuildEvent('Building on the VM + waiting for the site at ${res.url}… '
          '(a Next.js build takes a few minutes.)'));
      final ok = await deployer.waitForHttp(res.url!, timeout: const Duration(minutes: 8));
      _openUrl = res.url;
      if (ok) {
        _append(DockerBuildEvent('Site is live — ${res.url}'));
        unawaited(openUrl(res.url!));
      } else {
        _append(DockerBuildEvent('Instance is up but the site has not answered HTTP yet.', isError: true));
        _append(const DockerBuildEvent('Fetching the build log to diagnose…'));
        try {
          final log = await deployer.fetchDeployLog(res.instance.publicIp!);
          _append(DockerBuildEvent(log.isEmpty ? '(log was empty)' : log,
              isError: true));
        } catch (e) {
          _append(DockerBuildEvent('Could not fetch the build log: $e', isError: true));
        }
      }
      if (mounted) setState(() => _phase = _Phase.done);
    } on NextifyApiException catch (e) {
      if (e.isPaymentRequired) {
        _append(const DockerBuildEvent(
            'Nextify needs a payment method on file before it can rent a '
            'server. This is a Nextify requirement, not a Nexus issue. Your '
            'card is only charged for what you actually use. Add one in '
            'Nextify Billing (button below), then try again.',
            isError: true));
        if (mounted) {
          setState(() {
            _phase = _Phase.error;
            _billingNeeded = true;
          });
        }
      } else {
        _append(DockerBuildEvent('Nextify error: $e', isError: true));
        if (mounted) setState(() => _phase = _Phase.error);
      }
    } catch (e) {
      _append(DockerBuildEvent('Launch failed: $e', isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
    } finally {
      await mat?.dispose();
    }
  }

  /// The project's workspace has no app code yet (no package.json) — run the
  /// FULL build pipeline (generate tasks from the stories → orchestrate → CI),
  /// wait for it to reach completion, then re-materialise the finished app.
  /// Takes ownership of [oldMat] (the empty materialisation) and disposes it.
  /// Returns a freshly-materialised, built app to push, or null on failure (a
  /// clear error is appended to the log and [_phase] is set to error).
  Future<MaterializedWorkspace?> _buildThenRematerialize(
      MaterializedWorkspace oldMat) async {
    final db = widget.db;
    final pk = widget.projectPk;
    await oldMat.dispose();

    // Make sure this project is the FOCUSED one so its orchestrator (driven by
    // the main shell) actually runs the build. A no-op in the normal case —
    // every launch entry point already targets the current project.
    if (ref.read(currentProjectIdProvider) != pk) {
      ref.read(currentProjectIdProvider.notifier).selectProject(pk);
    }

    final project = await db.getProjectById(pk);
    final state = project?.orchestrationState ?? 'stopped';
    final tasks = await db.getTasksForProject(pk);
    final stories = await db.getUserStoriesForProject(pk);

    if (stories.isEmpty && tasks.isEmpty) {
      _append(const DockerBuildEvent(
          'This project has no user stories to build from yet. Add some '
          '(Explore/Chat), then launch again.',
          isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
      return null;
    }
    // A build needs an AI server to drive the worker agents — fail fast with a
    // clear pointer instead of a 90-minute stall.
    if (project != null &&
        (await db.getInferenceServersForClient(project.client_fk)).isEmpty) {
      _append(const DockerBuildEvent(
          'No AI server is configured for this project, so it can\u2019t be '
          'built automatically. Configure an AI server (Agents \u2192 Servers), '
          'then launch again.',
          isError: true));
      if (mounted) setState(() => _phase = _Phase.error);
      return null;
    }
    // Built to completion but produced no web app (package.json). Don't
    // dead-end: if it is a Flutter app, build the Flutter WEB version locally
    // and wrap it in a static Node server so the Nextify (Node) host can serve
    // it. Only a genuinely non-Flutter, non-web build falls through to the
    // Docker/Windows guidance.
    if (state == 'completed') {
      ref.invalidate(workspaceFsProvider(pk));
      final ws = await ref.read(workspaceFsProvider(pk).future);
      final fresh = await WorkspaceMaterializer().materialize(
          ws,
          from: _subdir.isEmpty ? '/' : '/$_subdir',
          tag: 'nextify_flutterweb');
      final isFlutter = File('${fresh.dir.path}/pubspec.yaml').existsSync();
      if (!isFlutter) {
        await fresh.dispose();
        _append(const DockerBuildEvent(
            'This project is built but has no web app (package.json), so it '
            'cannot be hosted on Nextify. Use the Docker or Windows launch '
            'for non-web apps.',
            isError: true));
        if (mounted) setState(() => _phase = _Phase.error);
        return null;
      }
      _append(const DockerBuildEvent(
          'This is a Flutter app. Building the Flutter WEB version so it can '
          'be hosted (flutter build web; this can take a few minutes)…'));
      if (mounted) setState(() => _phase = _Phase.building);
      final ok = await buildAndWrapFlutterWeb(
          appDir: fresh.dir.path,
          onLog: (s) {
            if (mounted) _append(DockerBuildEvent(s));
          });
      if (!ok || !File('${fresh.dir.path}/package.json').existsSync()) {
        await fresh.dispose();
        _append(const DockerBuildEvent(
            'The Flutter web build failed, so this project cannot be hosted '
            'on Nextify right now. See the log above, or use the Docker/'
            'Windows launch.',
            isError: true));
        if (mounted) setState(() => _phase = _Phase.error);
        return null;
      }
      _append(DockerBuildEvent('Flutter web build ready — hosting it…'));
      return fresh;
    }

    if (mounted) setState(() => _phase = _Phase.building);
    _append(const DockerBuildEvent(
        'No built app yet \u2014 running the full build first (task generation, '
        'coding, CI). This can take several minutes\u2026'));

    // Kick the pipeline off: generate tasks (if none) and/or set the project
    // running so the (focused) orchestrator picks it up.
    if (tasks.isEmpty) {
      _append(DockerBuildEvent(
          'Generating tasks from ${stories.length} user story(ies)\u2026'));
      await ref.read(taskGeneratorProvider(pk)).run();
    } else if (state != 'running' && state != 'editing') {
      _append(const DockerBuildEvent('Resuming the build\u2026'));
      await db.setProjectOrchestrationState(pk, 'running');
    } else {
      _append(const DockerBuildEvent('Build already running \u2014 waiting\u2026'));
    }

    // Watch until the pipeline reaches 'completed' (or stalls / times out).
    final deadline = DateTime.now().add(const Duration(minutes: 90));
    String? lastSig;
    var notRunningSince = DateTime.fromMillisecondsSinceEpoch(0);
    while (mounted) {
      if (DateTime.now().isAfter(deadline)) {
        _append(const DockerBuildEvent(
            'The build did not finish in time. Close this dialog and launch '
            'again once the build is done.',
            isError: true));
        if (mounted) setState(() => _phase = _Phase.error);
        return null;
      }
      final p = await db.getProjectById(pk);
      final t = await db.getTasksForProject(pk);
      final st = p?.orchestrationState ?? 'stopped';
      final done = t.where((x) => x.status == 'Done').length;
      final sig = '$st:$done/${t.length}';
      if (sig != lastSig) {
        lastSig = sig;
        _append(DockerBuildEvent('Building\u2026 $done/${t.length} tasks done '
            '(state: $st).'));
      }
      if (st == 'completed') {
        _append(const DockerBuildEvent('Build complete \u2014 deploying\u2026'));
        break;
      }
      if (st != 'running' && st != 'editing') {
        if (notRunningSince.microsecondsSinceEpoch == 0) {
          notRunningSince = DateTime.now();
        } else if (DateTime.now().difference(notRunningSince) >
            const Duration(seconds: 45)) {
          _append(DockerBuildEvent(
              'The build stopped (state: $st) before finishing. Open the '
              'project to inspect/resume it, then launch again.',
              isError: true));
          if (mounted) setState(() => _phase = _Phase.error);
          return null;
        }
      } else {
        notRunningSince = DateTime.fromMillisecondsSinceEpoch(0);
      }
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    if (!mounted) return null;

    // Fresh read of the now-built virtual disk (drop the cached handle so the
    // finished files are picked up).
    ref.invalidate(workspaceFsProvider(pk));
    final ws = await ref.read(workspaceFsProvider(pk).future);
    final fresh = await WorkspaceMaterializer().materialize(
      ws,
      from: _subdir.isEmpty ? '/' : '/$_subdir',
      tag: 'nextify_built',
    );
    if (!File('${fresh.dir.path}/package.json').existsSync()) {
      // A completed Flutter app has no package.json. Don't dead-end — build
      // the Flutter WEB version + wrap it so the Node host can serve it.
      final isFlutter = File('${fresh.dir.path}/pubspec.yaml').existsSync();
      if (isFlutter) {
        _append(const DockerBuildEvent(
            'This is a Flutter app. Building the Flutter WEB version so it can '
            'be hosted (flutter build web; this can take a few minutes)…'));
        if (mounted) setState(() => _phase = _Phase.building);
        final ok = await buildAndWrapFlutterWeb(
            appDir: fresh.dir.path,
            onLog: (s) {
              if (mounted) _append(DockerBuildEvent(s));
            });
        if (ok && File('${fresh.dir.path}/package.json').existsSync()) {
          _append(DockerBuildEvent('Flutter web build ready — hosting it…'));
          return fresh;
        }
      }
      _append(const DockerBuildEvent(
          'The build finished but produced no deployable web app '
          '(package.json). See the log above, or use the Docker/Windows '
          'launch.',
          isError: true));
      await fresh.dispose();
      if (mounted) setState(() => _phase = _Phase.error);
      return null;
    }
    _append(DockerBuildEvent(
        'Built app ready (${fresh.fileCount} file(s)). Continuing with the '
        'Nextify launch…'));
    return fresh;
  }

  Future<void> _testNextify() async {
    final key = _nextifyKey.text.trim();
    if (key.isEmpty) {
      _append(const DockerBuildEvent('Enter your key, then test the connection.', isError: true));
      return;
    }
    _append(const DockerBuildEvent('Testing Nextify connection…'));
    try {
      final client = NextifyClient(key);
      final acct = await client.me();
      final limits = await client.limitsSummary();
      _append(DockerBuildEvent('Connected as ${acct.accountName} (plan ${acct.plan}) — $limits'));
    } on NextifyApiException catch (e) {
      _append(DockerBuildEvent('Connection failed: $e', isError: true));
    } catch (e) {
      _append(DockerBuildEvent('Connection failed: $e', isError: true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final preparing = _phase == _Phase.preparing;
    final isDocker = _target == _Target.dockerWeb;
    final isNextify = _target == _Target.nextify;
    return AlertDialog(
      title: const Text('Launch'),
      content: SizedBox(
        width: 640,
        child: preparing
            ? const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Target: ',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        DropdownButton<_Target>(
                          value: _target,
                          onChanged: _busy
                              ? null
                              : (t) => setState(() {
                                  if (t != null) _target = t;
                                }),
                          items: [
                            for (final t in _targets)
                              DropdownMenuItem(
                                value: t,
                                child: Text(_targetLabel(t)),
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (isDocker) ..._dockerFields()
                    else if (isNextify) ..._nextifyFields()
                    else ..._windowsFields(),
                    if (_log.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        height: 200,
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E1E1E),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        // Per-line SelectableText — NOT a SelectionArea wrapping a
                        // lazy ListView: that combination crashes on paragraph
                        // selection (dart:ui/math.dart assertion in
                        // selectable_region.dart) when the user drags to copy the
                        // log. Each line is independently selectable/copyable.
                        child: ListView.builder(
                          controller: _scroll,
                          itemCount: _log.length,
                          itemBuilder: (c, i) {
                            final e = _log[i];
                            return SelectableText(
                              e.text,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                color: e.isError
                                    ? const Color(0xFFFF6B6B)
                                    : const Color(0xFFD4D4D4),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        if (_phase == _Phase.done && _openUrl != null)
          TextButton.icon(
            icon: const Icon(Icons.open_in_browser, size: 16),
            label: const Text('Open in browser'),
            onPressed: () => openUrl(_openUrl!),
          ),
        if (_phase == _Phase.done && _exePath != null)
          TextButton.icon(
            icon: const Icon(Icons.folder_open, size: 16),
            label: const Text('Show saved app'),
            onPressed: () => revealInFileManager(_exePath!),
          ),
        if (_billingNeeded)
          FilledButton.icon(
            icon: const Icon(Icons.credit_card, size: 16),
            label: const Text('Open Nextify Billing'),
            onPressed: () => openUrl(kNextifyBillingUrl),
          ),
        TextButton(
          // Cancel is allowed while the (long) build runs — the build keeps going
          // in the background and re-launching resumes the wait — but is locked
          // during the short deploy so a half-provisioned VM isn't abandoned.
          onPressed: _phase == _Phase.working
              ? null
              : () => Navigator.of(context).pop(),
          child: Text(_phase == _Phase.done ? 'Close' : 'Cancel'),
        ),
        FilledButton.icon(
          onPressed: (_busy || preparing || _phase == _Phase.done)
              ? null
              : _launch,
          icon: _busy
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.rocket_launch, size: 16),
          label: Text(
            switch (_phase) {
              _Phase.working => 'Working…',
              _Phase.building => 'Building…',
              _Phase.done => isDocker ? 'Launched' : 'Saved',
              _Phase.error => 'Retry',
              _ => (isDocker || isNextify) ? 'Launch' : 'Build & save',
            },
          ),
        ),
      ],
    );
  }

  List<Widget> _dockerFields() {
    return [
      if (_kind.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'Detected stack: $_kind — a starter Dockerfile is prefilled. Leave '
            'the host port blank to auto-pick a free one.',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
        ),
      Row(
        children: [
          Expanded(
            flex: 3,
            child: TextField(
              controller: _tag,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Image tag',
                hintText: 'myapp:latest',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: TextField(
              controller: _dockerfileName,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Dockerfile',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            flex: 3,
            child: TextField(
              controller: _containerName,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Container name',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _containerPort,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Port',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Text(':'),
          ),
          Expanded(
            child: TextField(
              controller: _hostPort,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Host',
                hintText: 'auto',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      const Text(
        'Dockerfile',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Colors.grey,
        ),
      ),
      const SizedBox(height: 4),
      TextField(
        controller: _dockerfile,
        enabled: !_busy,
        maxLines: 9,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          isDense: true,
        ),
      ),
    ];
  }

  List<Widget> _windowsFields() {
    return [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'Compiles the Windows desktop app (flutter build windows --release), '
          'SAVES it to the folder below (it is NOT auto-launched), and adds a '
          'Desktop shortcut you can double-click. Requires the Flutter Windows '
          'toolchain (Visual Studio) on this machine.',
          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
        ),
      ),
      TextField(
        controller: _saveName,
        enabled: !_busy,
        decoration: const InputDecoration(
          labelText: 'App name (folder + Desktop shortcut)',
          hintText: 'My App',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _saveLocation,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Save location',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () async {
                    final picked = await pickFolder('Save the app to…');
                    if (picked != null && picked.isNotEmpty && mounted) {
                      setState(() => _saveLocation.text = picked);
                    }
                  },
            icon: const Icon(Icons.folder_open, size: 16),
            label: const Text('Browse'),
          ),
          const SizedBox(width: 4),
          OutlinedButton(
            onPressed: _busy
                ? null
                : () async {
                    final d = await desktopDir();
                    if (d.isNotEmpty && mounted) {
                      setState(() => _saveLocation.text = d);
                    }
                  },
            child: const Text('Desktop'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _nextifyFields() {
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          'Hosts this project on Nextify (cloud). Provisions a fresh Ubuntu VM, '
          'pushes this project\u2019s files to it over SSH (no Git repo needed), builds it '
          'there, and serves it on port 80. You pay Nextify only while the VM runs.',
          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
        ),
      ),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _nextifyKey,
              enabled: !_busy,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Nextify API key',
                hintText: 'nxt_…',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: _busy ? null : _testNextify,
            child: const Text('Test'),
          ),
        ],
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _nextifyName,
        enabled: !_busy,
        decoration: const InputDecoration(
          labelText: 'Instance name',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 10),
      DropdownButtonFormField<String>(
        initialValue: _nextifyMachine,
        isDense: true,
        decoration: const InputDecoration(
          labelText: 'Machine',
          border: OutlineInputBorder(),
        ),
        onChanged: _busy
            ? null
            : (v) => setState(() {
                if (v != null) _nextifyMachine = v;
              }),
        items: [
          for (final m in _nextifyMachines)
            DropdownMenuItem(
              value: m.code,
              child: Text('${m.code} — ${m.vcpu} vCPU / ${m.ramGb} GB · ${m.priceLabel}'),
            ),
        ],
      ),
    ];
  }
}
