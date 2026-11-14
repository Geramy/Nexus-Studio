// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'dart:convert';

/// The stack a project looks like from a *server-deploy* standpoint.
///
/// The Nextify deploy target is a **Node** app: a systemd service starts it
/// with `npm start` (for Next.js the deploy runs `next start`, which needs a
/// prior `next build`), and nginx on :80 reverse-proxies it. Flutter/Dart and
/// plain-static projects are NOT Nextify-Node targets — they use a different
/// hosting path, so they are reported but not auto-"fixed" into a Node app.
enum DeployStack { nextjs, node, flutter, static, unknown }

/// The verdict of [analyzeDeployReadiness]: can this project actually start as
/// a real web server on a port (the thing the deploy script does)?
class DeployReadiness {
  final DeployStack stack;
  final bool deployable;
  /// Human-readable problems (empty when [deployable]).
  final List<String> issues;
  /// Concrete suggested fixes (may be present even when deployable=false).
  final List<String> hints;

  const DeployReadiness({
    required this.stack,
    required this.deployable,
    this.issues = const [],
    this.hints = const [],
  });

  static DeployReadiness _of(
    DeployStack stack,
    bool deployable,
    List<String> issues,
    List<String> hints,
  ) =>
      DeployReadiness(
        stack: stack,
        deployable: deployable,
        issues: issues,
        hints: hints,
      );

  @override
  String toString() => 'DeployReadiness(stack: $stack, deployable: $deployable'
      '${issues.isEmpty ? '' : ', issues: $issues'})';
}

/// Best-effort parse of a `package.json` string into a map (empty on failure,
/// so callers fall back to raw-text detection for slightly malformed files).
Map<String, Object?> _tryParse(String raw) {
  try {
    final d = jsonDecode(raw);
    if (d is Map<String, Object?>) return d;
  } catch (_) {
    // malformed — fall through to raw-text detection.
  }
  return const {};
}

bool _scriptIn(Map<String, Object?> pkg, String name) {
  final s = pkg['scripts'];
  return s is Map && s.containsKey(name);
}

/// Raw-text fallback used only when the JSON did not parse. JSON keys are
/// always double-quoted, so a plain substring check is exact and can't
/// false-positive (e.g. `"restart":` does not match `"start":`).
bool _rawHasScript(String raw, String name) =>
    raw.contains('"$name":') || raw.contains('"$name" :');

Set<String> _depNames(Map<String, Object?> pkg) {
  final out = <String>{};
  for (final k in const ['dependencies', 'devDependencies']) {
    final d = pkg[k];
    if (d is Map) out.addAll(d.keys.cast<String>());
  }
  return out;
}

/// Pure, unit-testable check of whether a project can be **deployed to a
/// Nextify-style server** (nginx → app bound to a port, started by `npm start`
/// / `next start`). Mirrors [nextifyNodeDeployScript] in
/// `infrastructure/nextify/nextify_deploy.dart`, so the Testing phase can catch
/// a project that builds fine locally but would silently serve the nginx
/// default page when deployed.
///
/// [packageJson] is the raw `package.json` content (empty string if the project
/// has none). [filePaths] are the relative paths present in the app (used to
/// detect `pubspec.yaml`, `index.html`, `next.config.*`).
DeployReadiness analyzeDeployReadiness({
  required String packageJson,
  List<String> filePaths = const [],
}) {
  String base(String p) =>
      p.contains('/') ? p.substring(p.lastIndexOf('/') + 1) : p;
  final bases =
      filePaths.map((p) => base(p.toLowerCase().replaceAll('\\', '/'))).toSet();

  final raw = packageJson.trim();

  // ── No package.json → not a Node app at all. ─────────────────────────────
  if (raw.isEmpty) {
    if (bases.contains('pubspec.yaml')) {
      return DeployReadiness._of(
        DeployStack.flutter,
        false,
        ['This is a Flutter/Dart project (pubspec.yaml), not a Node web app — '
            'Nextify\u2019s Node deploy has nothing to run.'],
        ['Flutter ships as a static web build (build/web); deploy that as static '
            'hosting, not via the Nextify Node server.'],
      );
    }
    if (bases.contains('index.html')) {
      return DeployReadiness._of(
        DeployStack.static,
        false,
        ['Static site (index.html, no package.json) — the Nextify Node deploy '
            'expects a Node app to start.'],
        ['Add a package.json with a start script that serves the static files '
            '(e.g. "start": "npx serve .") or deploy as a static site.'],
      );
    }
    return DeployReadiness._of(
      DeployStack.unknown,
      false,
      ['No package.json found — this does not look like a Node web app, so a '
          'Nextify Node deploy has nothing to run.'],
      ['Add a package.json with a production "start" script, or build the app '
          'as Next.js.'],
    );
  }

  final pkg = _tryParse(raw);
  final parsed = pkg.isNotEmpty;
  // Trust the parsed map when we have one; only sniff the raw text for a
  // package.json that didn't parse (agent-scaffolded files are occasionally
  // slightly malformed).
  bool hasScript(String n) =>
      parsed ? _scriptIn(pkg, n) : _rawHasScript(raw, n);
  final isNext = (parsed
          ? _depNames(pkg).contains('next')
          : _rawHasScript(raw, 'next')) ||
      bases.contains('next.config.js') ||
      bases.contains('next.config.mjs');

  // ── Next.js: `next start` needs a production build. ───────────────────────
  if (isNext) {
    if (hasScript('build')) {
      return DeployReadiness._of(DeployStack.nextjs, true, const [], const []);
    }
    return DeployReadiness._of(
      DeployStack.nextjs,
      false,
      ['Next.js app has no "build" script — the deploy runs `next start`, which '
          'requires a prior `next build` (without it there is no production '
          'bundle to serve).'],
      ['Add "build": "next build" to the scripts in package.json.'],
    );
  }

  // ── Plain Node app: needs a production start/serve path. ──────────────────
  final hasStart = hasScript('start');
  final hasServe = hasScript('serve');
  if (hasStart || hasServe) {
    return DeployReadiness._of(DeployStack.node, true, const [], const []);
  }
  if (hasScript('dev')) {
    return DeployReadiness._of(
      DeployStack.node,
      false,
      ['Node app only has a "dev" script — no production "start"/"serve", so '
          'the server (which runs `npm start`) cannot start it.'],
      ['Add a production start script, e.g. "start": "node server.js", with the '
          'server binding to 0.0.0.0:3000.'],
    );
  }
  return DeployReadiness._of(
    DeployStack.node,
    false,
    ['Node app has no "start" or "serve" script — the server runs `npm start`, '
        'which will fail.'],
    ['Add "start": "node server.js" (or a "serve" script) that starts a web '
        'server binding to 0.0.0.0:3000.'],
  );
}
