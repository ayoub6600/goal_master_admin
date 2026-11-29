import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/call_quality.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/mic_boost.dart';

Uint8List tone(double rms, {int ms = 40}) {
  final n = 16 * ms, amp = rms * math.sqrt2;
  return floatToPcm16([for (var i = 0; i < n; i++) amp * math.sin(2 * math.pi * 300 * i / 16000)]);
}

void main() {
  final t0 = DateTime(2026, 11, 29, 20);
  DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

  group('AdaptiveEchoGate', () {
    test('passes everything untouched while the agent is quiet', () {
      final g = AdaptiveEchoGate(speaker: true);
      final f = tone(0.01);
      expect(g.process(f, agentAudible: false, agentLevel: 0, now: t0).single, same(f));
    });

    test('loudspeaker: the residual echo (louder than the old fixed 0.02) never reaches Google', () {
      final g = AdaptiveEchoGate(speaker: true);
      for (var i = 0; i < 100; i++) {
        // His voice at 0.2, the echo the canceller left at 0.05 (−12 dB), with a little variation.
        final echo = tone(0.04 + 0.02 * (i % 5) / 4);
        final out = g.process(echo, agentAudible: true, agentLevel: 0.2, now: at(i * 40));
        expect(out.every((f) => pcm16Rms(f) == 0), isTrue, reason: 'frame $i leaked');
        expect(out.fold<int>(0, (n, f) => n + f.length), anyOf(0, echo.length, echo.length * 2));
      }
      expect(g.open, isFalse);
    });

    test('a single loud bump is not a voice; two loud frames in a row are, and both go out', () {
      final g = AdaptiveEchoGate(speaker: false);
      expect(g.process(tone(0.3), agentAudible: true, agentLevel: 0.1, now: at(0)), isEmpty, reason: 'held back');
      final quiet = g.process(tone(0.002), agentAudible: true, agentLevel: 0.1, now: at(40));
      expect(quiet, hasLength(2));
      expect(quiet.every((f) => pcm16Rms(f) == 0), isTrue);
      final first = tone(0.3), second = tone(0.31);
      expect(g.process(first, agentAudible: true, agentLevel: 0.1, now: at(80)), isEmpty);
      final out = g.process(second, agentAudible: true, agentLevel: 0.1, now: at(120));
      expect(out, [same(first), same(second)]);
      expect(g.open, isTrue);
      // The hangover keeps a short dip between syllables.
      expect(pcm16Rms(g.process(tone(0.005), agentAudible: true, agentLevel: 0.1, now: at(200)).single), greaterThan(0));
      expect(pcm16Rms(g.process(tone(0.005), agentAudible: true, agentLevel: 0.1, now: at(800)).single), 0);
    });

    test('k is stricter on the loudspeaker; a route change resets to the cautious priors', () {
      final g = AdaptiveEchoGate(speaker: true);
      expect(g.k, greaterThanOrEqualTo(2.5));
      final loud = g.threshold(0.2);
      g.speaker = false;
      expect(g.k, lessThan(2.5));
      expect(g.threshold(0.2), lessThan(loud));
    });

    test('learns the real (lower) echo, so the player can barge in more easily as the call goes on', () {
      final g = AdaptiveEchoGate(speaker: true);
      final start = g.threshold(0.2);
      for (var i = 0; i < 100; i++) {
        g.process(tone(0.006), agentAudible: true, agentLevel: 0.2, now: at(i * 40));
      }
      expect(g.threshold(0.2), lessThan(start));
      expect(g.threshold(0.2), greaterThanOrEqualTo(g.floor));
    });

    test('self-corrects: open for long while he still plays = it was echo, the gate closes', () {
      final g = AdaptiveEchoGate(speaker: true);
      var t = 0;
      List<Uint8List> feed(double rms) => g.process(tone(rms), agentAudible: true, agentLevel: 0.2, now: at(t += 40));
      feed(0.5);
      feed(0.5);
      expect(g.open, isTrue);
      for (var i = 0; i < 60 && g.open; i++) {
        feed(0.5);
      }
      expect(g.open, isFalse);
      expect(g.threshold(0.2), greaterThan(0.5), reason: 'the same level no longer passes');
    });
  });

  group('MicBoost', () {
    test('earpiece: a modest pre-gain once the voice stays low', () {
      final b = MicBoost()..earpiece = true;
      expect(b.preGain, 1);
      for (var i = 0; i < 50; i++) {
        b.apply(tone(0.022));
      }
      expect(b.preGain, MicBoost.earpiecePreGain);
      expect(b.gain, greaterThanOrEqualTo(MicBoost.earpiecePreGain));
      final speaker = MicBoost();
      for (var i = 0; i < 50; i++) {
        speaker.apply(tone(0.022));
      }
      expect(speaker.preGain, 1);
    });
  });

  group('SilenceWatch', () {
    test('the stage-2 safety net never hangs up while the agent is busy (a tool in flight)', () {
      final w = SilenceWatch();
      var now = t0;
      w.check(now, agentBusy: false, blocked: false);
      now = now.add(const Duration(seconds: 12));
      expect(w.check(now, agentBusy: false, blocked: false), SilenceAction.nudge1);
      now = now.add(const Duration(seconds: 10));
      expect(w.check(now, agentBusy: false, blocked: false), SilenceAction.nudge2);
      for (var i = 0; i < 30; i++) {
        now = now.add(const Duration(seconds: 1));
        expect(w.check(now, agentBusy: true, blocked: false), SilenceAction.none);
      }
      now = now.add(const Duration(seconds: 11));
      expect(w.check(now, agentBusy: false, blocked: false), SilenceAction.none);
      now = now.add(const Duration(seconds: 1));
      expect(w.check(now, agentBusy: false, blocked: false), SilenceAction.hangUp);
    });
  });

  group('LinkMonitor', () {
    test('weak after 2.5 s without frames while waiting (and nothing left to play); back after frames flow', () {
      final m = LinkMonitor();
      m.serverFrame(t0);
      expect(m.update(at(2000), expecting: true, playing: false), LinkChange.none);
      expect(m.update(at(2600), expecting: true, playing: true), LinkChange.none, reason: 'he is still playing: not heard yet');
      expect(m.update(at(2700), expecting: true, playing: false), LinkChange.becameWeak);
      expect(m.update(at(3000), expecting: true, playing: false), LinkChange.none, reason: 'no spam');
      m.serverFrame(at(4000));
      expect(m.update(at(4200), expecting: true, playing: true), LinkChange.none);
      for (var t = 4500; t <= 7500; t += 500) {
        m.serverFrame(at(t));
      }
      expect(m.update(at(7600), expecting: true, playing: true), LinkChange.recovered);
      expect(m.weak, isFalse);
    });

    test('two dry spells mid-turn within 10 s = weak; hysteresis: not again right after recovering', () {
      final m = LinkMonitor();
      m.serverFrame(t0);
      m.underrun(at(100));
      expect(m.update(at(200), expecting: false, playing: true), LinkChange.none);
      m.underrun(at(1000));
      expect(m.update(at(1100), expecting: false, playing: true), LinkChange.becameWeak);
      m.serverFrame(at(4500));
      expect(m.update(at(4600), expecting: false, playing: true), LinkChange.recovered);
      m.underrun(at(5000));
      m.underrun(at(5100));
      expect(m.update(at(5200), expecting: false, playing: true), LinkChange.none, reason: 'min gap between banners');
    });

    test('dead after 12 s without frames while waiting', () {
      final m = LinkMonitor()..serverFrame(t0);
      expect(m.dead(at(11000), expecting: true), isFalse);
      expect(m.dead(at(12500), expecting: false), isFalse);
      expect(m.dead(at(12500), expecting: true), isTrue);
    });
  });

  group('ToolCallDeduper', () {
    test('same name + args (any key order) while pending or within 3 s: one run, the same result', () async {
      var now = t0;
      final d = ToolCallDeduper();
      var runs = 0;
      final gate = Completer<Map<String, dynamic>>();
      Future<Map<String, dynamic>> start() {
        runs++;
        return gate.future;
      }

      final a = d.run('book_slot', {'venue_id': 2, 'start': '20:00'}, () => now, start);
      final b = d.run('book_slot', {'start': '20:00', 'venue_id': 2}, () => now, start);
      expect(runs, 1);
      gate.complete({'ok': true});
      expect(await a, same(await b));
      now = now.add(const Duration(seconds: 2));
      await d.run('book_slot', {'venue_id': 2, 'start': '20:00'}, () => now, () async => {'ok': 'again'});
      expect(runs, 1);
      expect(d.reused, 2);
      now = now.add(const Duration(seconds: 4));
      final c = await d.run('book_slot', {'venue_id': 2, 'start': '20:00'}, () => now, () async => {'ok': 'later'});
      expect(c['ok'], 'later', reason: 'after the window a new call runs');
      final other = await d.run('book_slot', {'venue_id': 3, 'start': '20:00'}, () => now, () async => {'ok': 'other'});
      expect(other['ok'], 'other');
    });

    test('a failed call is not reused', () async {
      final d = ToolCallDeduper();
      final first = d.run('x', {}, () => t0, () async => throw StateError('net'));
      await expectLater(first, throwsStateError);
      final again = await d.run('x', {}, () => t0, () async => {'ok': true});
      expect(again['ok'], isTrue);
    });
  });

  group('PlaybackClock levels and resumption handles', () {
    test('levelAt follows what played in the last 250 ms', () {
      final c = PlaybackClock();
      c.add(24000 * 2 ~/ 10, t0, level: 0.2); // 100 ms at 0.2
      c.add(24000 * 2 ~/ 10, t0, level: 0.05); // then 100 ms at 0.05
      expect(c.levelAt(at(50)), 0.2);
      expect(c.levelAt(at(500)), 0);
      expect(c.until, at(200));
    });

    test('sessionResumptionUpdate: the handle only when resumable', () {
      expect(parseLiveFrame('{"sessionResumptionUpdate":{"newHandle":"h","resumable":true}}')!.resumeHandle, 'h');
      expect(parseLiveFrame('{"sessionResumptionUpdate":{"newHandle":"h","resumable":false}}')!.resumeHandle, isNull);
      expect(parseLiveFrame('{"goAway":{"timeLeft":"5s"}}')!.goAway, isTrue);
    });
  });
}
