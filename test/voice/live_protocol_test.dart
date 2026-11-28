import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/mic_boost.dart';

Uint8List pcm(int samples, int value) {
  final b = ByteData(samples * 2);
  for (var i = 0; i < samples; i++) {
    b.setInt16(i * 2, value, Endian.little);
  }
  return b.buffer.asUint8List();
}

void main() {
  group('parseLiveFrame', () {
    test('setupComplete, text or binary UTF-8 frames', () {
      expect(parseLiveFrame('{"setupComplete":{}}')!.setupComplete, isTrue);
      expect(parseLiveFrame(utf8.encode('{"setupComplete":{}}'))!.setupComplete, isTrue);
    });

    test('garbage and non-objects are ignored', () {
      expect(parseLiveFrame('not json'), isNull);
      expect(parseLiveFrame('[1,2]'), isNull);
      expect(parseLiveFrame(42), isNull);
      expect(parseLiveFrame([0xff, 0xfe, 0xfd]), isNull);
    });

    test('model audio, captions, turn and interruption', () {
      final audio = base64Encode(pcm(240, 1000));
      final e = parseLiveFrame(jsonEncode({
        'serverContent': {
          'modelTurn': {
            'parts': [
              {
                'inlineData': {'data': audio, 'mimeType': 'audio/pcm;rate=24000'}
              },
              {'text': 'ignored'}
            ]
          },
          'outputTranscription': {'text': 'أهلين يا بطل'},
          'inputTranscription': {'text': 'السلام عليكم'},
          'turnComplete': true,
          'interrupted': true,
        }
      }))!;
      expect(e.audio.single.length, 480);
      expect(e.outputText, 'أهلين يا بطل');
      expect(e.inputText, 'السلام عليكم');
      expect(e.turnComplete, isTrue);
      expect(e.interrupted, isTrue);
    });

    test('tool calls keep their ids, names and args (empty args stay a map)', () {
      final e = parseLiveFrame(jsonEncode({
        'toolCall': {
          'functionCalls': [
            {
              'id': 'fc1',
              'name': 'venue_slots',
              'args': {'venue_id': 3, 'date': '2026-11-29'}
            },
            {'id': 'fc2', 'name': 'end_call'},
          ]
        }
      }))!;
      expect(e.toolCalls.map((c) => c.name), ['venue_slots', 'end_call']);
      expect(e.toolCalls.first.args['venue_id'], 3);
      expect(e.toolCalls.last.args, isEmpty);
      expect(e.toolCalls.last.args, isA<Map<String, dynamic>>());
    });

    test('usage, goAway, cancellation and errors', () {
      final e = parseLiveFrame(jsonEncode({
        'usageMetadata': {'totalTokenCount': 120},
        'goAway': {'timeLeft': '10s'},
        'toolCallCancellation': {
          'ids': ['fc1']
        },
        'error': {'message': 'quota'}
      }))!;
      expect(e.usage!['totalTokenCount'], 120);
      expect(e.goAway, isTrue);
      expect(e.cancelledToolIds, ['fc1']);
      expect(e.error, 'quota');
    });
  });

  group('client messages', () {
    test('setup is sent unchanged except the models/ prefix', () {
      final setup = {
        'model': 'gemini-3.8-live',
        'generationConfig': {'responseModalities': ['AUDIO']},
        'tools': [<String, dynamic>{}],
      };
      final sent = jsonDecode(liveSetupMessage(setup)) as Map;
      expect(sent['setup']['model'], 'models/gemini-3.8-live');
      expect(sent['setup']['generationConfig'], setup['generationConfig']);
      expect(jsonDecode(liveSetupMessage({'model': 'models/x'}))['setup']['model'], 'models/x');
      expect(setup['model'], 'gemini-3.8-live', reason: 'the original map is not modified');
    });

    test('mic audio, tool response and the greeting turn', () {
      final a = jsonDecode(liveAudioMessage(Uint8List.fromList([1, 2, 3, 4])));
      expect(a['realtimeInput']['audio']['mimeType'], 'audio/pcm;rate=16000');
      expect(base64Decode(a['realtimeInput']['audio']['data']), [1, 2, 3, 4]);

      const call = LiveToolCall('fc1', 'wallet', {});
      final t = jsonDecode(liveToolResponse([
        liveFunctionResponse(call, {'ok': true, 'balance': 12.5})
      ]));
      expect(t['toolResponse']['functionResponses'][0], {
        'id': 'fc1',
        'name': 'wallet',
        'response': {'ok': true, 'balance': 12.5}
      });

      final g = jsonDecode(liveClientText('[SILENCE_1]'));
      expect(g['clientContent']['turns'][0]['role'], 'user');
      expect(g['clientContent']['turns'][0]['parts'][0]['text'], '[SILENCE_1]');
      expect(g['clientContent']['turnComplete'], isTrue);
      expect(jsonDecode(liveAudioStreamEnd())['realtimeInput']['audioStreamEnd'], isTrue);
    });

    test('socket uri gets the single-use token, once', () {
      final u = liveSocketUri('wss://generativelanguage.googleapis.com/ws/x.BidiGenerateContentConstrained', 'tok123');
      expect(u.scheme, 'wss');
      expect(u.queryParameters['access_token'], 'tok123');
      final already = liveSocketUri('wss://h/ws?access_token=abc', 'other');
      expect(already.queryParameters['access_token'], 'abc');
    });

    test('secrets never reach a log line', () {
      final s = redactSecrets('WebSocketException: wss://h/ws?access_token=SECRET123&x=1 Bearer abc.def');
      expect(s, isNot(contains('SECRET123')));
      expect(s, isNot(contains('abc.def')));
    });

    test('call ids allowed in API paths', () {
      expect(isSafeCallId('9a3c7b0e-1f2d-4c5b-8a9e-0123456789ab'), isTrue);
      expect(isSafeCallId('42'), isTrue);
      expect(isSafeCallId('../etc'), isFalse);
      expect(isSafeCallId(''), isFalse);
      expect(isSafeCallId(null), isFalse);
    });
  });

  group('echo gate and playback clock', () {
    test('quiet frames are silenced only while Captain Ayoub is audible', () {
      final quiet = pcm(640, 200); // RMS ≈ 0.006
      final loud = pcm(640, 6000); // RMS ≈ 0.18
      expect(echoGate(quiet, agentSpeaking: false), same(quiet));
      expect(echoGate(quiet, agentSpeaking: true).every((b) => b == 0), isTrue);
      expect(echoGate(quiet, agentSpeaking: true).length, quiet.length);
      expect(echoGate(loud, agentSpeaking: true), same(loud), reason: 'real speech still interrupts him');
    });

    test('clock: queued audio plays back to back; clear() stops it', () {
      final clock = PlaybackClock();
      final t0 = DateTime(2026, 11, 28, 20);
      clock.add(48000, t0); // 1 s at 24 kHz
      clock.add(24000, t0); // +0.5 s, queued after
      expect(clock.isPlaying(t0.add(const Duration(milliseconds: 1400))), isTrue);
      expect(clock.remaining(t0), const Duration(milliseconds: 1500));
      expect(clock.isPlaying(t0.add(const Duration(milliseconds: 1800))), isFalse);
      clock.clear();
      expect(clock.isPlaying(t0), isFalse);
    });

    test('silent padding is queued but never counts as audible', () {
      final clock = PlaybackClock();
      final t0 = DateTime(2026, 11, 28, 20);
      clock.add(24000, t0, level: 0.0001); // 0.5 s of padding
      clock.add(24000, t0, level: 0.2); // then 0.5 s of voice
      expect(clock.isPlaying(t0.add(const Duration(milliseconds: 100))), isTrue);
      expect(clock.isAudible(t0.add(const Duration(milliseconds: 100))), isFalse);
      expect(clock.isAudible(t0.add(const Duration(milliseconds: 700))), isTrue);
    });

    test('pcm helpers', () {
      expect(pcm16Seconds(48000, kSpeakerSampleRate), 1.0);
      expect(pcm16Rms(pcm(100, 0)), 0);
      expect(pcm16Rms(pcm(100, 16384)), closeTo(0.5, 0.001));
      expect(pcm16Samples(floatToPcm16([1, -1, 0, 2])), [32767, -32768, 0, 32767]);
    });
  });

  group('silence watch', () {
    test('nudge after 12 s, goodbye after 10 s more, hang up 12 s later', () {
      final w = SilenceWatch();
      var t = DateTime(2026, 11, 28, 20);
      expect(w.check(t, agentBusy: false, blocked: false), SilenceAction.none);
      t = t.add(const Duration(seconds: 12));
      expect(w.check(t, agentBusy: false, blocked: false), SilenceAction.nudge1);
      t = t.add(const Duration(seconds: 3));
      expect(w.check(t, agentBusy: true, blocked: false), SilenceAction.none); // he asks «ألو، انت معايا؟»
      t = t.add(const Duration(seconds: 10));
      expect(w.check(t, agentBusy: false, blocked: false), SilenceAction.nudge2);
      t = t.add(const Duration(seconds: 12));
      expect(w.check(t, agentBusy: false, blocked: false), SilenceAction.hangUp);
    });

    test('the player speaking starts over; a goodbye under way blocks nudges', () {
      final w = SilenceWatch();
      var t = DateTime(2026, 11, 28, 20);
      w.check(t, agentBusy: false, blocked: false);
      t = t.add(const Duration(seconds: 11));
      w.customerSpoke(t);
      t = t.add(const Duration(seconds: 11));
      expect(w.check(t, agentBusy: false, blocked: false), SilenceAction.none);
      t = t.add(const Duration(seconds: 30));
      expect(w.check(t, agentBusy: false, blocked: true), SilenceAction.none);
    });
  });

  test('captions join chunks per speaker and turn; tools go only to the transcript', () {
    final log = CaptionLog();
    log.add('agent', 'أهلين ');
    log.add('agent', 'يا بطل');
    log.closeTurn();
    log.add('agent', 'شن تبي؟');
    log.add('user', ' نبي نحجز');
    log.addTool('list_venues', {'query': 'سوق الجمعة'}, true);
    expect(log.lines.map((l) => l.text), ['أهلين يا بطل', 'شن تبي؟', 'نبي نحجز']);
    final t = log.toTranscript();
    expect(t.length, 4);
    expect(t.last, {
      'role': 'tool',
      'name': 'list_venues',
      'args': {'query': 'سوق الجمعة'},
      'ok': true
    });
  });

  test('mic boost lifts a far voice, never clips, leaves silence alone', () {
    final boost = MicBoost();
    final far = pcm(640, 800); // RMS ≈ 0.024
    Uint8List out = far;
    for (var i = 0; i < 80; i++) {
      out = boost.apply(far);
    }
    expect(boost.gain, greaterThan(2));
    expect(pcm16Rms(out), greaterThan(pcm16Rms(far) * 2));
    final silence = pcm(640, 0);
    expect(boost.apply(silence), same(silence));
    final loud = boost.apply(pcm(640, 30000));
    expect(pcm16Samples(loud).every((v) => v <= 32767), isTrue);
  });

  group('call tones (synthesized, 24 kHz PCM16)', () {
    test('lengths and levels', () {
      expect(pcm16Seconds(ringbackTone().length, kSpeakerSampleRate), closeTo(1.2, 0.01));
      expect(ringLoop(ringbackTone()).length, kSpeakerSampleRate * 2 * 32 ~/ 10);
      expect(pcm16Seconds(busyTone().length, kSpeakerSampleRate), closeTo(2.4, 0.01));
      expect(pickupClick().length.isEven, isTrue);
      for (final t in [ringbackTone(), busyTone(), pickupClick(), endTone()]) {
        final peak = pcm16Samples(t).map((v) => v.abs()).reduce((a, b) => a > b ? a : b);
        expect(peak, inInclusiveRange(1000, 20000));
      }
    });

    test('the incoming ring is a valid mono WAV', () {
      final wav = wavPcm16(incomingRingWav());
      expect(wav, isNotNull);
      expect(wav!.sampleRate, kSpeakerSampleRate);
      expect(pcm16Seconds(wav.pcm.length, kSpeakerSampleRate), closeTo(2.85, 0.05));
    });

    test('ring plan: 2–3 rings before the pick-up', () {
      expect(const RingPlan(2).minimumDone, const Duration(milliseconds: 700 + 3200 + 1200 + 500));
      expect(const RingPlan(3).minimumDone, const Duration(milliseconds: 700 + 6400 + 1200 + 500));
    });
  });
}
