import 'package:bronx_curbwatch/core/voice/speech_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime t;
  late SpeechPolicy p;
  setUp(() {
    t = DateTime.utc(2026, 12, 3, 12);
    p = SpeechPolicy(clock: () => t);
  });
  void advance(int s) => t = t.add(Duration(seconds: s));

  test('idle: speak now', () => expect(p.request('Turn left'), SpeechAction.speakNow));

  test('a prompt arriving mid-sentence is held, not allowed to cut the speaker off', () {
    expect(p.request('Head north on Grand Concourse, then turn left'), SpeechAction.speakNow);
    advance(1);
    expect(p.request('In 800 feet, turn left'), SpeechAction.hold);
    expect(p.finished(), 'In 800 feet, turn left');
  });

  test('only the newest held prompt survives', () {
    p.request('first');
    advance(1);
    p.request('second');
    advance(1);
    p.request('third');
    expect(p.finished(), 'third');
    expect(p.finished(), isNull);
  });

  test('a held prompt that went stale is dropped', () {
    p.request('long one');
    advance(1);
    p.request('late');
    advance(20);
    expect(p.finished(), isNull);
  });

  test('the same prompt repeated within 4 s is ignored, later it is allowed', () {
    expect(p.request('Turn left'), SpeechAction.speakNow);
    p.finished();
    advance(2);
    expect(p.request('Turn left'), SpeechAction.drop);
    advance(5);
    expect(p.request('Turn left'), SpeechAction.speakNow);
  });

  test('a missed completion callback never silences guidance for good', () {
    p.request('stuck forever');
    advance(16);
    expect(p.request('Turn right'), SpeechAction.speakNow);
  });

  test('reset clears a held prompt', () {
    p.request('a');
    p.request('b');
    p.reset();
    expect(p.finished(), isNull);
    expect(p.isPlaying, isFalse);
  });
}
