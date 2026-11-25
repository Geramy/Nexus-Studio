/// Deterministic, self-gating repairs for two repeatable Flutter anti-patterns
/// the generator produces, both of which stall a project in the Testing phase
/// (CI convergence) on `flutter test` — and which the LLM fixer repeatedly
/// fails to resolve because they hinge on a Flutter rule it doesn't know.
///
/// Both are pure `String -> String?` transforms (no I/O), so they're
/// unit-testable: return a repaired copy when a fixable pattern is present, or
/// `null` when the file needs no change (which keeps the orchestrator from
/// committing a no-op).
///
/// ## 1. MediaQuery lifecycle
/// The generator computes responsive layout by calling `MediaQuery.of(context)`
/// (usually `.size`) from a `State` lifecycle method that runs BEFORE the
/// element is mounted (`initState`) or AFTER it is gone
/// (`didChangeMetrics` during route teardown). Flutter forbids inherited
/// lookups there, so a widget test that opens the page crashes with
/// `debugCheckHasMediaQuery` / `dependOnInheritedWidgetOfExactType` of
/// `MediaQuery` … "was called before initState() completed". A `MediaQuery.of` ->
/// `MediaQuery.maybeOf` swap does NOT help (`maybeOf` is still an inherited
/// lookup). The safe, context-free fix is to read the view size from the
/// `dart:ui` window instead — legal in every lifecycle phase.
library;

/// Replace every `MediaQuery.of(context).size` with the context-free
/// `dart:ui` window size, adding `import 'dart:ui' as ui;` after the first
/// import if a replacement was made and the import is absent. Returns `null`
/// when there is nothing to repair.
String? repairMediaQuerySizeInFile(String content) {
  final re = RegExp(r'MediaQuery\.of\(context\)\.size');
  if (!re.hasMatch(content)) return null;
  var out = content.replaceAll(
    re,
    r'(ui.window.physicalSize / ui.window.devicePixelRatio)',
  );
  if (!out.contains("import 'dart:ui' as ui;")) {
    final m = RegExp(r'^import\s+.*;', multiLine: true).firstMatch(out);
    if (m != null) {
      out = '${out.substring(0, m.end)}\nimport \'dart:ui\' as ui;'
          '${out.substring(m.end)}';
    }
  }
  return out == content ? null : out;
}

/// True when a CI log's diagnostics show the MediaQuery-lifecycle crash
/// signature (the inherited-lookup-before-mounted assertion).
bool mediaQueryCrashSignatureIn(String logText) {
  return logText.contains('debugCheckHasMediaQuery') ||
      logText.contains('dependOnInheritedWidgetOfExactType<MediaQuery') ||
      (logText.contains('MediaQuery') &&
          (logText.contains('was called before') ||
              logText.contains('before initState')));
}

/// Extract `lib/…` Dart source paths from stack-trace frames belonging to the
/// PROJECT's own package, e.g.
/// `package:my_app/features/task_1/foo/foo_page.dart:88:30`. The package path
/// in a trace omits `lib/`, so it is re-prepended.
///
/// [projectPackage] (the app's pubspec name) scopes the match to the project's
/// own frames and excludes Flutter-framework frames (`package:flutter/…`,
/// `package:flutter_test/…`). When null, a small built-in framework set is
/// skipped instead. Returns [] when none found.
List<String> extractDartPathsFromTrace(String logText,
    {String? projectPackage}) {
  const skip = {
    'flutter', 'flutter_test', 'sky_engine', 'characters', 'collection',
    'meta', 'vector_math', 'material_color_utilities',
  };
  final out = <String>{};
  final re = RegExp(r'package:([^/\s]+)/((?:lib/)?[\w.\-/]+\.dart)');
  for (final m in re.allMatches(logText)) {
    final pkg = m.group(1)!;
    if (projectPackage != null) {
      if (pkg != projectPackage) continue;
    } else if (skip.contains(pkg)) {
      continue;
    }
    var p = m.group(2)!;
    if (!p.startsWith('lib/')) p = 'lib/$p';
    out.add(p);
  }
  return out.toList()..sort();
}

/// In a generated WIDGET TEST, ensure every `tester.tap(<finder>)` is preceded
/// by `ensureVisible(<finder>)` + a settle. Generated "tap every lobby tile /
/// every list item" tests tap a scrollable grid's lower rows without scrolling
/// them into view, so `tap()` derives an off-screen offset, misses, and the
/// navigation never happens — the test then fails with "Found 0 widgets with
/// type …". `ensureVisible` is a no-op when the item is already on screen, so
/// inserting it is always safe. Returns `null` when nothing changed.
String? repairWidgetTestTapScroll(String content) {
  if (!content.contains('tester.tap(')) return null;
  final out = _insertEnsureVisibleBeforeTaps(content);
  return (out == null || out == content) ? null : out;
}

/// True when a CI log shows the off-screen-tap symptom of a widget test that
/// taps items it never scrolled into view.
bool offscreenTapSignatureIn(String logText) {
  return logText.contains('would not hit test') ||
      logText.contains('outside the bounds of the root of the render tree') ||
      (logText.contains('Found 0 widgets with type') &&
          logText.contains('tapping'));
}

/// Core of [repairWidgetTestTapScroll]: for each `tester.tap(<arg>);`
/// (paren-balanced), insert `ensureVisible(<arg>)` + a settle immediately
/// before it, unless it is already present on the preceding line.
String? _insertEnsureVisibleBeforeTaps(String content) {
  const needle = 'tester.tap(';
  final buf = StringBuffer();
  var i = 0;
  var changed = false;
  while (true) {
    final idx = content.indexOf(needle, i);
    if (idx == -1) {
      buf.write(content.substring(i));
      break;
    }
    // Include a leading `await ` so the tap keeps its own `await` and the
    // inserted lines don't double it.
    var stmtStart = idx;
    if (idx >= 6 && content.substring(idx - 6, idx) == 'await ') {
      stmtStart = idx - 6;
    }
    // Match the closing paren of the tap(...) call.
    final open = idx + needle.length - 1;
    var depth = 0;
    var close = -1;
    for (var j = open; j < content.length; j++) {
      final c = content[j];
      if (c == '(') {
        depth++;
      } else if (c == ')') {
        depth--;
        if (depth == 0) {
          close = j;
          break;
        }
      }
    }
    if (close == -1) {
      buf.write(content.substring(i));
      break;
    }
    final arg = content.substring(open + 1, close);

    // Indentation of the statement (for the inserted lines).
    var lineStart = stmtStart - 1;
    while (lineStart >= 0 && content[lineStart] != '\n') {
      lineStart--;
    }
    lineStart++;
    var indent = '';
    var k = lineStart;
    while (k < stmtStart && (content[k] == ' ' || content[k] == '\t')) {
      indent += content[k];
      k++;
    }

    // Was ensureVisible already immediately before this tap?
    final before = content.substring(0, stmtStart);
    final tail = before.substring(before.length > 220 ? before.length - 220 : 0);
    final already =
        RegExp(r'ensureVisible\(\s*' + _escapeArg(arg) + r'\)\s*;')
            .hasMatch(tail);

    buf.write(content.substring(i, stmtStart));
    if (!already) {
      buf
        ..write('await tester.ensureVisible(')
        ..write(arg)
        ..write(');\n')
        ..write(indent)
        ..write('await tester.pumpAndSettle();\n')
        ..write(indent);
      changed = true;
    }
    // Re-emit the original statement head (preserving its `await` if any).
    buf.write(content.substring(stmtStart, open + 1));
    buf
      ..write(arg)
      ..write(')');
    i = close + 1;
  }
  return changed ? buf.toString() : null;
}

/// Escape a (paren-balanced) finder expression for use inside a RegExp, by
/// prefixing each regex-special character with a literal backslash.
String _escapeArg(String arg) {
  const special = r'.*+?^${}()|[]\';
  final sb = StringBuffer();
  for (final ch in arg.split('')) {
    if (special.contains(ch)) sb.write('\\');
    sb.write(ch);
  }
  return sb.toString();
}
