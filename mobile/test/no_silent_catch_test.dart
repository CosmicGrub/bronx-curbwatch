// Grep-style guard (audit item A3): no new silent catch blocks in lib/.
//
// A catch block is acceptable when it does at least one of: records the error (CrashLog), rethrows, or carries an explicit
// `silent-ok: <reason>` comment saying why swallowing is the designed behaviour. Everything else fails this test.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

class CatchViolation {
  CatchViolation(this.file, this.line, this.why);
  final String file;
  final int line;
  final String why;
  @override
  String toString() => '$file:$line  $why';
}

/// Returns the violations found in [source] (exposed for the self-test below).
List<CatchViolation> findSilentCatches(String file, String source) {
  final out = <CatchViolation>[];
  final re = RegExp(r'\bcatch\s*\(\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:,\s*([A-Za-z_][A-Za-z0-9_]*)\s*)?\)\s*\{');
  // `on SomeType { ... }` handlers have no variable at all, so they can never use the error: they must log or be documented.
  final onRe = RegExp(r'\bon\s+[A-Za-z_][A-Za-z0-9_<>?.]*\s*\{');
  final onMatches = onRe.allMatches(source).where((m) {
    final ls = source.lastIndexOf('\n', m.start) + 1;
    final before = source.substring(ls, m.start);
    return !RegExp(r'\b(extension|mixin)\b').hasMatch(before) && !before.contains('//');
  });
  for (final m in [...re.allMatches(source), ...onMatches]) {
    final isOn = m.groupCount == 0;
    final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
    final bodyStart = m.end;
    var depth = 1, i = bodyStart;
    String? quote;
    while (i < source.length && depth > 0) {
      final ch = source[i];
      if (quote != null) {
        if (ch == r'\') {
          i++;
        } else if (ch == quote || ch == '\n') {
          quote = null;
        }
      } else if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '/' && i + 1 < source.length && source[i + 1] == '/') {
        while (i < source.length && source[i] != '\n') {
          i++;
        }
        continue;
      } else if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
      }
      i++;
    }
    final body = source.substring(bodyStart, i - 1);
    final documented = body.contains('silent-ok:');
    final handles = body.contains('CrashLog') || body.contains('rethrow') || body.contains('throw ');
    final code = body.replaceAll(RegExp(r'//[^\n]*'), '').replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '').trim();
    if (documented || handles) continue;
    if (code.isEmpty) {
      out.add(CatchViolation(file, line, 'empty catch block (log with CrashLog.recordError or add "// silent-ok: reason")'));
    } else if (isOn) {
      out.add(CatchViolation(file, line, '`on Type { ... }` handler never sees the error; log it with CrashLog.recordError or add "// silent-ok: reason"'));
    } else if (m.group(1) == '_') {
      out.add(CatchViolation(file, line, 'catch (_) discards the error (use catch (e, st) + CrashLog.recordError, or "// silent-ok: reason")'));
    } else if (![m.group(1), m.group(2)].whereType<String>().any((v) => RegExp('\\b$v\\b').hasMatch(code))) {
      out.add(CatchViolation(file, line, 'catch (${m.group(1)}) never uses the error (e.g. "return null"); log it with CrashLog.recordError or add "// silent-ok: reason"'));
    }
  }
  final ce = RegExp(r'\.catchError\(');
  final lines = source.split('\n');
  for (var n = 0; n < lines.length; n++) {
    if (!ce.hasMatch(lines[n])) continue;
    final ctx = '${n > 0 ? lines[n - 1] : ''}\n${lines[n]}\n${n + 1 < lines.length ? lines[n + 1] : ''}\n${n + 2 < lines.length ? lines[n + 2] : ''}';
    if (!ctx.contains('silent-ok:') && !ctx.contains('CrashLog')) out.add(CatchViolation(file, n + 1, '.catchError swallows errors without CrashLog or "silent-ok:"'));
  }
  return out;
}

void main() {
  test('the checker flags empty, discarding and undocumented catchError forms', () {
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (_) {} }'), hasLength(1));
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (e) { /* nothing */ } }'), hasLength(1));
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (_) { return null; } }'), hasLength(1));
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (e) { return null; } }'), hasLength(1), reason: 'named but unused');
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (e, st) { return const []; } }'), hasLength(1));
    expect(findSilentCatches('x.dart', 'void f(){ a().catchError((_) => 1); }'), hasLength(1));
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (e) { print("}\$e"); } }'), isEmpty, reason: 'braces inside strings, error is used');
  });

  test('the checker accepts logged, rethrown and documented catches', () {
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (e, st) { CrashLog.recordError("k", e, st); } }'), isEmpty);
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (_) { cleanup(); rethrow; } }'), isEmpty);
    expect(findSilentCatches('x.dart', 'void f(){ try { a(); } catch (_) {\n // silent-ok: routine\n } }'), isEmpty);
    expect(findSilentCatches('x.dart', 'void f(){ a().catchError((_) => 1); // silent-ok: cleanup\n }'), isEmpty);
  });

  test('mobile/lib has no silent catch blocks', () {
    final root = Directory('lib');
    expect(root.existsSync(), isTrue, reason: 'run from the mobile/ directory');
    final bad = <CatchViolation>[];
    for (final f in root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      bad.addAll(findSilentCatches(f.path, f.readAsStringSync()));
    }
    expect(bad, isEmpty, reason: 'Silent catches found:\n${bad.join('\n')}');
  });
}
