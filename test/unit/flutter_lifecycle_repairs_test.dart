import 'package:flutter_test/flutter_test.dart';

import 'package:nexus_projects_client/features/projects/orchestration/flutter_lifecycle_repairs.dart';

void main() {
  group('repairMediaQuerySizeInFile', () {
    test('replaces MediaQuery.of(context).size with the window size + adds import',
        () {
      const in_ = """
import 'package:flutter/material.dart';

class S extends StatefulWidget {
  const S({super.key});
  @override
  State<S> createState() => _SState();
}

class _SState extends State<S> {
  void _layout() {
    final size = MediaQuery.of(context).size;
    print(size);
  }
}
""";
      final out = repairMediaQuerySizeInFile(in_)!;
      expect(out, isNotNull);
      expect(out, isNot(contains('MediaQuery.of(context).size')));
      expect(
        out,
        contains(
          'ui.window.physicalSize / ui.window.devicePixelRatio',
        ),
      );
      expect(out, contains("import 'dart:ui' as ui;"));
    });

    test('returns null when there is no MediaQuery.of(context).size', () {
      const in_ = "final x = 1;\n";
      expect(repairMediaQuerySizeInFile(in_), isNull);
    });

    test('is idempotent (second pass returns null)', () {
      const in_ = "final size = MediaQuery.of(context).size;\n";
      final once = repairMediaQuerySizeInFile(in_)!;
      expect(repairMediaQuerySizeInFile(once), isNull);
    });

    test('task_107-shaped file: every MediaQuery.of(context).size is removed',
        () {
      // Self-contained stand-in for Project 15's real task_107 page: a
      // context-free size read in initState plus a (legit) one in build, a
      // `context` identifier present, and no dart:ui import yet.
      const real = '''
import 'package:flutter/material.dart';

class _S extends State<P> {
  late final Size _size;

  @override
  void initState() {
    super.initState();
    final size = MediaQuery.of(context).size;
    _size = size;
  }

  @override
  Widget build(BuildContext context) {
    final s = MediaQuery.of(context).size;
    return Container(width: s.width);
  }
}
''';
      expect(real, contains('MediaQuery.of(context).size'));
      final out = repairMediaQuerySizeInFile(real)!;
      expect(out, isNot(contains('MediaQuery.of(context).size')));
      expect(out, contains('(ui.window.physicalSize / ui.window.devicePixelRatio)'));
      expect(out, contains("import 'dart:ui' as ui;"));
    });
  });

  group('repairWidgetTestTapScroll', () {
    test('inserts ensureVisible + settle before each tester.tap', () {
      const in_ = """
      expect(find.text(title), findsOneWidget);

      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
""";
      final out = repairWidgetTestTapScroll(in_)!;
      expect(out, contains('await tester.ensureVisible(find.text(title));'));
      // ensureVisible comes before the tap.
      expect(
        out.indexOf('ensureVisible(find.text(title))'),
        lessThan(out.indexOf('tester.tap(find.text(title))')),
      );
    });

    test('paren-balanced argument (nested parens) is captured whole', () {
      const in_ = "await tester.tap(find.byType(Navigator));\n";
      final out = repairWidgetTestTapScroll(in_)!;
      expect(out, contains('await tester.ensureVisible(find.byType(Navigator));'));
      expect(out, contains('await tester.tap(find.byType(Navigator));'));
    });

    test('is idempotent (already-ensured taps are not duplicated)', () {
      const in_ = "await tester.tap(find.text(title));\n";
      final once = repairWidgetTestTapScroll(in_)!;
      expect(repairWidgetTestTapScroll(once), isNull);
    });

    test('returns null when there is no tester.tap', () {
      expect(repairWidgetTestTapScroll("final x = 1;\n"), isNull);
    });

    test('feature_wiring_test-shaped file: tap is preceded by ensureVisible',
        () {
      // Self-contained stand-in for Project 15's real wiring test: a loop that
      // taps lobby tiles rendered in a scroll view, no ensureVisible yet.
      const real = '''
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('lobby tiles open pages', (tester) async {
    const titles = ['Alpha', 'Beta', 'Gamma', 'Delta'];
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    for (final title in titles) {
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }
  });
}
''';
      expect(real, contains('tester.tap('));
      expect(real, isNot(contains('ensureVisible')));
      final out = repairWidgetTestTapScroll(real)!;
      expect(out, contains('await tester.ensureVisible(find.text(title));'));
      expect(
        out.indexOf('ensureVisible(find.text(title))'),
        lessThan(out.indexOf('tester.tap(find.text(title))')),
      );
    });
  });

  group('signatures + trace paths', () {
    test('mediaQueryCrashSignatureIn', () {
      expect(mediaQueryCrashSignatureIn('... debugCheckHasMediaQuery ...'), true);
      expect(
        mediaQueryCrashSignatureIn(
          'dependOnInheritedWidgetOfExactType<MediaQuery> ... was called before',
        ),
        true,
      );
      expect(mediaQueryCrashSignatureIn('some unrelated error'), false);
    });

    test('offscreenTapSignatureIn', () {
      expect(offscreenTapSignatureIn('... would not hit test ...'), true);
      expect(
        offscreenTapSignatureIn(
          'Found 0 widgets with type "XPage"\ntapping "X" must open XPage',
        ),
        true,
      );
      expect(offscreenTapSignatureIn('an unrelated failure'), false);
    });

    test('extractDartPathsFromTrace normalizes package: to lib/ and skips framework frames', () {
      const log = '''
#6 _FooPageState._computeLayout (package:my_app/features/task_1/foo/foo_page.dart:88:30)
#5 Something else (package:flutter/src/widgets/framework.dart:10:5)
#4 more (package:flutter_test/src/widget_tester.dart:1:0:5)
''';
      final paths = extractDartPathsFromTrace(log, projectPackage: 'my_app');
      expect(paths, ['lib/features/task_1/foo/foo_page.dart']);
      // Without a project package, the built-in framework set is skipped.
      final paths2 = extractDartPathsFromTrace(log);
      expect(paths2, ['lib/features/task_1/foo/foo_page.dart']);
    });
  });
}
