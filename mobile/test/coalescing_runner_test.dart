import 'dart:async';

import 'package:bronx_curbwatch/core/util/coalescing_runner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a single trigger runs the task once', () async {
    var runs = 0;
    final r = CoalescingRunner(() async => runs++);
    await r.trigger();
    expect(runs, 1);
    expect(r.busy, isFalse);
  });

  test('rapid triggers never overlap and coalesce to one follow-up run', () async {
    var inFlight = 0, maxInFlight = 0, runs = 0;
    final gates = <Completer<void>>[];
    final r = CoalescingRunner(() async {
      runs++;
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      final g = Completer<void>();
      gates.add(g);
      await g.future;
      inFlight--;
    });
    final futures = [for (var i = 0; i < 20; i++) r.trigger()];
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1, reason: 'first run in flight, 19 triggers queued');
    gates[0].complete();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(runs, 2, reason: '19 coalesced triggers produce exactly one follow-up');
    gates[1].complete();
    await Future.wait(futures);
    expect(runs, 2);
    expect(maxInFlight, 1);
    expect(r.busy, isFalse);
  });

  test('the follow-up run reads state when it starts, so the latest trigger wins', () async {
    var state = 0;
    final seen = <int>[];
    final gate = Completer<void>();
    var first = true;
    final r = CoalescingRunner(() async {
      seen.add(state);
      if (first) {
        first = false;
        await gate.future;
      }
    });
    final f = r.trigger();
    state = 1;
    unawaited(r.trigger());
    state = 2;
    unawaited(r.trigger());
    state = 3;
    gate.complete();
    await f;
    expect(seen, [0, 3]);
  });

  test('an error in a run is reported, does not escape, and later runs still happen', () async {
    final errors = <Object>[];
    var runs = 0;
    final r = CoalescingRunner(() async {
      runs++;
      if (runs == 1) throw StateError('boom');
    }, onError: (e, _) => errors.add(e));
    await r.trigger();
    expect(errors, hasLength(1));
    expect(r.busy, isFalse);
    await r.trigger();
    expect(runs, 2);
  });

  test('an error in a run with a queued re-run still executes the re-run', () async {
    final errors = <Object>[];
    var runs = 0;
    final gate = Completer<void>();
    final r = CoalescingRunner(() async {
      runs++;
      if (runs == 1) {
        await gate.future;
        throw StateError('boom');
      }
    }, onError: (e, _) => errors.add(e));
    final f = r.trigger();
    unawaited(r.trigger());
    gate.complete();
    await f;
    expect(runs, 2);
    expect(errors, hasLength(1));
  });

  test('without onError a failing run is swallowed by the runner (no unhandled async error)', () async {
    final r = CoalescingRunner(() async => throw StateError('x'));
    await r.trigger();
    expect(r.busy, isFalse);
  });

  test('runs are strictly ordered: each run completes before the next starts', () async {
    final log = <String>[];
    var n = 0;
    final r = CoalescingRunner(() async {
      final id = ++n;
      log.add('start$id');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      log.add('end$id');
    });
    final f = r.trigger();
    unawaited(r.trigger());
    await f;
    expect(log, ['start1', 'end1', 'start2', 'end2']);
  });

  test('dispose stops a queued re-run and ignores new triggers', () async {
    var runs = 0;
    final gate = Completer<void>();
    final r = CoalescingRunner(() async {
      runs++;
      await gate.future;
    });
    final f = r.trigger();
    unawaited(r.trigger());
    r.dispose();
    gate.complete();
    await f;
    expect(runs, 1);
    await r.trigger();
    expect(runs, 1);
  });
}
