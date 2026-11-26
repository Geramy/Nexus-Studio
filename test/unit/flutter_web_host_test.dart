// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_projects_client/features/docker/flutter_web_host.dart';

void main() {
  group('flutterWebHostPackageJson', () {
    test('produces valid JSON with a start script and no build/deps', () {
      final json = flutterWebHostPackageJson('my-app');
      final map = jsonDecode(json) as Map<String, dynamic>;
      expect(map['name'], 'my-app');
      expect((map['scripts'] as Map<String, dynamic>)['start'], 'node server.js');
      // No `build` script (the web bundle is prebuilt) and no dependencies
      // (so the host's `npm install` is a no-op).
      expect(map['scripts']!.containsKey('build'), isFalse);
      expect(map.containsKey('dependencies'), isFalse);
    });

    test('falls back to a name when none given', () {
      final map = jsonDecode(flutterWebHostPackageJson('')) as Map<String, dynamic>;
      expect(map['name'], 'flutter-web-app');
    });
  });

  group('safeWebHostPkgName', () {
    test('sanitises the directory basename', () {
      expect(safeWebHostPkgName('/tmp/nexus_nextify/my App!'), 'my-app');
    });
    test('prefixes a leading digit', () {
      expect(safeWebHostPkgName('/tmp/123build'), 'app-123build');
    });
    test('falls back when nothing survives', () {
      expect(safeWebHostPkgName('/tmp/!!!'), 'flutter-web-app');
    });
  });

  group('kFlutterWebServerJs (static server)', () {
    test('serves build/web with an SPA fallback on 0.0.0.0:3000', () {
      expect(kFlutterWebServerJs, contains("path.join(__dirname, 'build', 'web')"));
      expect(kFlutterWebServerJs, contains("process.env.PORT || '3000'"));
      expect(kFlutterWebServerJs, contains("server.listen(PORT, '0.0.0.0'"));
      // SPA fallback: missing files fall back to index.html.
      expect(kFlutterWebServerJs, contains('index.html'));
      // Uses only Node core modules (no npm dependencies to install).
      expect(kFlutterWebServerJs, contains("require('http')"));
      expect(kFlutterWebServerJs, contains("require('fs')"));
      expect(kFlutterWebServerJs, contains("require('path')"));
      expect(kFlutterWebServerJs, isNot(contains("require('express')")));
    });

    test('is syntactically valid JavaScript (node --check)', () async {
      // Skip if node is not on PATH (CI or minimal envs).
      final probe = await Process.run('node', ['--version']);
      if (probe.exitCode != 0) return;
      final f = File(
        '${Directory.systemTemp.path}/nexus_fw_server_${DateTime.now().microsecondsSinceEpoch}.js',
      );
      try {
        await f.writeAsString(kFlutterWebServerJs);
        final r = await Process.run('node', ['--check', f.path]);
        expect(r.exitCode, 0, reason: 'node --check failed:\n${r.stderr}');
      } finally {
        try {
          await f.delete();
        } catch (_) {}
      }
    });

    test('server.js + package.json together make a runnable static host',
        () async {
      // Skip if node is not on PATH.
      final probe = await Process.run('node', ['--version']);
      if (probe.exitCode != 0) return;
      final root = await Directory.systemTemp.createTemp('nexus_fw_host_test_');
      try {
        final webDir = Directory('${root.path}/build/web');
        await webDir.create(recursive: true);
        await File('${webDir.path}/index.html')
            .writeAsString('<html><body>hi flutter web</body></html>');
        await File('${root.path}/package.json')
            .writeAsString(flutterWebHostPackageJson('t'));
        await File('${root.path}/server.js').writeAsString(kFlutterWebServerJs);

        // Boot the server on a random-ish port and fetch the SPA route.
        const port = 3999;
        final proc = await Process.start(
          'node',
          ['server.js'],
          workingDirectory: root.path,
          environment: {'PORT': '$port'},
        );
        // Wait for it to listen.
        var up = false;
        for (var i = 0; i < 50 && !up; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          try {
            final c = await Socket.connect('127.0.0.1', port,
                timeout: const Duration(milliseconds: 300));
            await c.close();
            up = true;
          } catch (_) {}
        }
        expect(up, isTrue, reason: 'server did not come up on $port');

        final client = await HttpClient().getUrl(
          Uri.parse('http://127.0.0.1:$port/'),
        );
        final resp = await client.close();
        final body =
            await resp.transform(const Utf8Decoder(allowMalformed: true)).join();
        expect(resp.statusCode, 200);
        expect(body, contains('hi flutter web'));

        // SPA fallback: a non-file route also serves index.html.
        final c2 = await HttpClient()
            .getUrl(Uri.parse('http://127.0.0.1:$port/some/deep/route'));
        final r2 = await c2.close();
        final b2 =
            await r2.transform(const Utf8Decoder(allowMalformed: true)).join();
        expect(r2.statusCode, 200);
        expect(b2, contains('hi flutter web'));

        proc.kill(ProcessSignal.sigkill);
      } finally {
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      }
    });
  });

  group('describeWebBuildFailure', () {
    test('recognises 64-bit integer literals and names the location', () {
      const out = '''
Compiling lib/main.dart for the Web...                             43.6s
lib/features/task_116_account_sign_up/account_sign_up_page.dart:126:14:
Error: The integer literal 0xcbf29ce484222325 can't be represented exactly in JavaScript.
    var h1 = 0xcbf29ce484222325;
Error: Compilation failed.
''';
      final msg = describeWebBuildFailure(out);
      expect(msg, contains('64-bit integer'));
      expect(msg, contains('account_sign_up_page.dart:126'));
      expect(msg, contains('Docker or Windows'));
    });

    test('recognises dart:io', () {
      const out = '''
lib/foo.dart:10:1:
Error: Target of URI doesn't exist: "dart:io".
''';
      expect(describeWebBuildFailure(out), contains('dart:io'));
    });

    test('falls back to a generic message', () {
      expect(
        describeWebBuildFailure('some other compile error'),
        contains("isn't compatible with the web"),
      );
    });
  });
}
