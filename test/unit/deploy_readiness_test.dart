// Copyright (c) 2026 Geramy Loveless DBA Nexus Projects.
// Author: Geramy Loveless <support@nexus-projects.ai>
// Licensed under the Sustainable Use License. See LICENSE.md.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_projects_client/features/projects/orchestration/deploy_readiness.dart';

void main() {
  group('analyzeDeployReadiness — Next.js', () {
    test('next + build script → deployable', () {
      final rd = analyzeDeployReadiness(
        packageJson:
            '{"scripts":{"dev":"next dev","build":"next build","start":"next start"},"dependencies":{"next":"14.0.0"}}',
        filePaths: const ['next.config.js'],
      );
      expect(rd.deployable, isTrue);
      expect(rd.stack, DeployStack.nextjs);
      expect(rd.issues, isEmpty);
    });

    test('next without build script → not deployable, hints build script', () {
      final rd = analyzeDeployReadiness(
        packageJson:
            '{"scripts":{"dev":"next dev"},"dependencies":{"next":"14.0.0"}}',
      );
      expect(rd.deployable, isFalse);
      expect(rd.stack, DeployStack.nextjs);
      expect(rd.issues.join(' '), contains('build'));
      expect(rd.hints.join(' '), contains('next build'));
    });

    test('next.config.js present counts as Next.js even without a next dep',
        () {
      final rd = analyzeDeployReadiness(
        packageJson: '{"scripts":{"build":"next build"}}',
        filePaths: const ['next.config.mjs'],
      );
      expect(rd.deployable, isTrue);
      expect(rd.stack, DeployStack.nextjs);
    });
  });

  group('analyzeDeployReadiness — plain Node', () {
    test('has start script → deployable', () {
      final rd = analyzeDeployReadiness(
        packageJson:
            '{"scripts":{"build":"tsc","start":"node dist/server.js"}}',
      );
      expect(rd.deployable, isTrue);
      expect(rd.stack, DeployStack.node);
    });

    test('has serve script → deployable', () {
      final rd = analyzeDeployReadiness(
        packageJson: '{"scripts":{"serve":"node server.js"}}',
      );
      expect(rd.deployable, isTrue);
    });

    test('only a dev script → not deployable, hints a start script', () {
      final rd = analyzeDeployReadiness(
        packageJson: '{"scripts":{"dev":"vite"}}',
      );
      expect(rd.deployable, isFalse);
      expect(rd.stack, DeployStack.node);
      expect(rd.issues.join(' '), contains('dev'));
      expect(rd.hints.join(' '), contains('start'));
    });

    test('no start/serve script → not deployable', () {
      final rd = analyzeDeployReadiness(
        packageJson: '{"scripts":{"test":"vitest"}}',
      );
      expect(rd.deployable, isFalse);
      expect(rd.issues.join(' '), contains('start'));
    });
  });

  group('analyzeDeployReadiness — non-Node', () {
    test('no package.json + pubspec.yaml → flutter', () {
      final rd = analyzeDeployReadiness(
        packageJson: '',
        filePaths: const ['pubspec.yaml', 'lib/main.dart'],
      );
      expect(rd.stack, DeployStack.flutter);
      expect(rd.deployable, isFalse);
    });

    test('no package.json + index.html → static', () {
      final rd = analyzeDeployReadiness(
        packageJson: '',
        filePaths: const ['index.html', 'styles.css'],
      );
      expect(rd.stack, DeployStack.static);
      expect(rd.deployable, isFalse);
    });

    test('nothing at all → unknown', () {
      final rd = analyzeDeployReadiness(
        packageJson: '',
        filePaths: const ['README.md'],
      );
      expect(rd.stack, DeployStack.unknown);
      expect(rd.deployable, isFalse);
    });
  });

  group('analyzeDeployReadiness — malformed package.json fallback', () {
    test('unparseable but has a start script (raw text) → deployable', () {
      final rd = analyzeDeployReadiness(
        packageJson: '{ "scripts": { "start": "node server.js" ', // truncated
      );
      expect(rd.deployable, isTrue);
      expect(rd.stack, DeployStack.node);
    });
  });
}
