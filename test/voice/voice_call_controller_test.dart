import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/call_audio.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/voice_backend.dart';
import 'package:flutter/material.dart';
import 'package:goal_master_admin/features/voice/voice_call_controller.dart';
import 'package:goal_master_admin/features/voice/voice_call_screen.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';

class FakeBackend implements VoiceCallBackend {
  VoiceResult<VoiceCallStart> startResult = VoiceResult.ok(session());
  final List<String> calls = [];
  final List<Map<String, dynamic>> ends = [];
  final List<(String, Map<String, dynamic>)> tools = [];
  Map<String, dynamic> Function(String name, Map<String, dynamic> args) toolAnswer = (_, __) => {'ok': true};

  /// When set, tool calls wait on it (a slow tool).
  Completer<void>? toolGate;
  final List<String?> reconnects = [];
  VoiceResult<VoiceCallStart> Function() reconnectResult = () => VoiceResult.ok(session(greeting: null));

  static VoiceCallStart session({String ws = 'wss://g/ws', int maxSeconds = 120, String? greeting = 'GREETING'}) => VoiceCallStart(
        sessionId: 'sess-1',
        token: 'tok',
        wsUrl: ws,
        setup: const {'model': 'gemini-3.8-live'},
        maxSeconds: maxSeconds,
        greeting: greeting,
        freeSeconds: 60,
        pricePerMinute: 0.25,
      );

  @override
  Future<VoiceResult<VoiceCallStart>> start(VoiceCallRequest request) async {
    calls.add('start:${request.purpose}:${request.bookingId}');
    return startResult;
  }

  @override
  Future<VoiceResult<VoiceCallStart>> answer(String callId) async {
    calls.add('answer:$callId');
    return startResult;
  }

  @override
  Future<void> started(String sessionId) async => calls.add('started:$sessionId');

  @override
  Future<VoiceResult<VoiceCallStart>> reconnect(String sessionId, {String? handle}) async {
    reconnects.add(handle);
    return reconnectResult();
  }

  @override
  Future<Map<String, dynamic>> tool(String sessionId, String name, Map<String, dynamic> args) async {
    tools.add((name, args));
    if (toolGate != null) await toolGate!.future;
    return toolAnswer(name, args);
  }

  @override
  Future<VoiceEndResult?> end(String sessionId,
      {required int clientSeconds, List<Map<String, dynamic>> usage = const [], List<Map<String, dynamic>> transcript = const []}) async {
    ends.add({'session': sessionId, 'client_seconds': clientSeconds, 'usage': usage, 'transcript': transcript});
    return VoiceEndResult(seconds: clientSeconds, charged: clientSeconds > 60 ? 0.25 : 0, balance: 9.75);
  }

  @override
  Future<void> decline(String callId, {bool timeout = false}) async => calls.add('decline:$callId:$timeout');

  @override
  Future<List<IncomingVoiceCall>> incoming() async => const [];
}

class FakeAudio implements CallAudioPort {
  final events$ = StreamController<dynamic>.broadcast();
  final List<String> log = [];
  int played = 0;
  bool throwOnStart = false;
  bool? startedOnSpeaker;
  final List<Uint8List> rings = [];

  @override
  Stream<dynamic> get events => events$.stream;

  @override
  Future<void> start({required bool speaker, required String title, required String text}) async {
    if (throwOnStart) throw Exception('no mic');
    startedOnSpeaker = speaker;
    log.add('start');
  }

  @override
  Future<void> play(Uint8List pcm24k) async => played++;

  @override
  Future<void> flush() async => log.add('flush');

  @override
  Future<bool> startRing(Uint8List pcm24k) async {
    rings.add(pcm24k);
    return true;
  }

  @override
  Future<void> stopRing() async {}

  @override
  Future<void> setSpeaker(bool on) async => log.add('speaker:$on');

  @override
  Future<void> stop() async => log.add('stop');
}

class FakeLine implements LiveLine {
  FakeLine(this.uri);

  final Uri uri;
  final incoming = StreamController<dynamic>();
  final List<Map<String, dynamic>> sent = [];
  bool closed = false;
  int? code;

  @override
  Future<void> get ready async {}

  @override
  Stream<dynamic> get stream => incoming.stream;

  @override
  void send(String message) => sent.add(jsonDecode(message) as Map<String, dynamic>);

  @override
  Future<void> close() async {
    closed = true;
    await incoming.close();
  }

  @override
  int? get closeCode => code;

  @override
  String? get closeReason => null;

  void server(Map<String, dynamic> frame) => incoming.add(utf8.encode(jsonEncode(frame)));

  Iterable<Map<String, dynamic>> of(String key) => sent.where((m) => m.containsKey(key));
}

/// A 440 Hz tone of [rms] (0..1) as PCM16, [ms] long at [rate].
Uint8List tone(double rms, {int ms = 40, int rate = 16000}) {
  final n = rate * ms ~/ 1000, amp = rms * math.sqrt2;
  return floatToPcm16([for (var i = 0; i < n; i++) amp * math.sin(2 * math.pi * 440 * i / rate)]);
}

Map<String, dynamic> agentAudio(double rms, {int ms = 1000}) => {
      'serverContent': {
        'modelTurn': {
          'parts': [
            {
              'inlineData': {'data': base64Encode(tone(rms, ms: ms, rate: 24000))}
            }
          ]
        }
      }
    };

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late FakeBackend backend;
  late FakeAudio audio;
  FakeLine? line;
  late DateTime now;
  var micAllowed = true;

  VoiceCallController make({VoiceCallRequest request = const VoiceCallRequest(bookingId: 77)}) {
    line = null;
    return VoiceCallController(
      request,
      backend: backend,
      audio: audio,
      connect: (u) => line = FakeLine(u),
      micPermission: () async => micAllowed,
      clock: () => now,
      rings: false,
      pickUpDelay: Duration.zero,
      toneWaits: false,
      retryDelay: Duration.zero,
    );
  }

  setUp(() {
    backend = FakeBackend();
    audio = FakeAudio();
    now = DateTime(2026, 11, 28, 20);
    micAllowed = true;
  });

  Future<VoiceCallController> live() async {
    final c = make();
    unawaited(c.run());
    await settle();
    line!.server({'setupComplete': {}});
    await settle();
    return c;
  }

  test('happy path: setup first, pick-up on setupComplete, /started, greeting as a user turn', () async {
    final c = make();
    unawaited(c.run());
    await settle();
    expect(backend.calls, ['start:support:77']);
    expect(line!.uri.queryParameters['access_token'], 'tok');
    expect(line!.sent.first['setup']['model'], 'models/gemini-3.8-live');
    expect(c.phase, isNot(VoiceCallPhase.live));

    line!.server({'setupComplete': {}});
    await settle();
    expect(c.phase, VoiceCallPhase.live);
    expect(backend.calls, contains('started:sess-1'));
    final greeting = line!.of('clientContent').single;
    expect(greeting['clientContent']['turns'][0]['parts'][0]['text'], 'GREETING');
    expect(c.maxSeconds, 120);
    expect(c.pricePerMinute, 0.25);
    await c.hangUp();
  });

  test('mic frames go out only after the greeting, and not while muted', () async {
    final c = make();
    unawaited(c.run());
    await settle();
    audio.events$.add(Uint8List(640));
    await settle();
    expect(line!.of('realtimeInput'), isEmpty, reason: 'nothing before the pick-up');
    line!.server({'setupComplete': {}});
    await settle();
    audio.events$.add(Uint8List(640));
    await settle();
    expect(line!.of('realtimeInput').length, 1);
    c.toggleMute();
    audio.events$.add(Uint8List(640));
    await settle();
    final inputs = line!.of('realtimeInput').toList();
    expect(inputs.length, 2);
    expect(inputs.last['realtimeInput']['audioStreamEnd'], isTrue);
    await c.hangUp();
  });

  test('his audio is played; an interruption flushes it and clears the captions turn', () async {
    final c = await live();
    line!.server({
      'serverContent': {
        'modelTurn': {
          'parts': [
            {
              'inlineData': {'data': base64Encode(Uint8List(4800))}
            }
          ]
        },
        'outputTranscription': {'text': 'أهلين يا أيوب'}
      }
    });
    await settle();
    expect(audio.played, greaterThanOrEqualTo(2)); // pick-up click + voice
    expect(c.captions.single.text, 'أهلين يا أيوب');
    final before = audio.log.where((l) => l == 'flush').length;
    line!.server({
      'serverContent': {'interrupted': true}
    });
    await settle();
    expect(audio.log.where((l) => l == 'flush').length, before + 1);
    expect(c.agentSpeaking, isFalse);
    await c.hangUp();
  });

  test('tool calls go to our server and back to Gemini as functionResponses', () async {
    backend.toolAnswer = (name, args) => {'ok': true, 'slots': ['18:00']};
    final c = await live();
    line!.server({
      'toolCall': {
        'functionCalls': [
          {
            'id': 'fc1',
            'name': 'venue_slots',
            'args': {'venue_id': 3}
          }
        ]
      }
    });
    await settle();
    expect(backend.tools.single.$1, 'venue_slots');
    expect(backend.tools.single.$2, {'venue_id': 3});
    final resp = line!.of('toolResponse').single['toolResponse']['functionResponses'][0];
    expect(resp, {
      'id': 'fc1',
      'name': 'venue_slots',
      'response': {
        'ok': true,
        'slots': ['18:00']
      }
    });
    await c.hangUp();
    expect(backend.ends.single['transcript'].last, containsPair('name', 'venue_slots'));
  });

  test('open_screen: the action goes to the app once (and to Gemini as is); display stays on the phone', () async {
    backend.toolAnswer = (name, args) => {
          'ok': true,
          'say': 'فتحتلك المحفظة',
          'action': {'type': 'open_screen', 'screen': 'booking', 'id': 11},
          'display': {'type': 'booking', 'status': 'confirmed', 'booking_id': 11, 'customer': 'علي'},
        };
    final c = await live();
    final got = <VoiceScreenAction>[];
    final sub = c.actions.listen(got.add);
    for (final id in ['o1', 'o2']) {
      line!.server({
        'toolCall': {
          'functionCalls': [
            {'id': id, 'name': 'open_screen', 'args': {'screen': 'booking', 'id': 11}}
          ]
        }
      });
      await settle();
    }
    expect(got, [const VoiceScreenAction(screen: 'booking', id: 11)], reason: 'the same call re-asked: opened once');
    final resp = line!.of('toolResponse').first['toolResponse']['functionResponses'][0]['response'] as Map;
    expect(resp.containsKey('display'), isFalse);
    expect(resp['action'], {'type': 'open_screen', 'screen': 'booking', 'id': 11});
    expect(c.displays.single, isA<BookingDisplay>());
    await sub.cancel();
    await c.hangUp();
  });

  test('captions: the player\'s words are cleaned (Persian folded, other scripts «…»); his own are not', () async {
    final c = await live();
    for (final t in ['نبي ', 'یک ', '明天', ' 下午', ' ساعة']) {
      line!.server({
        'serverContent': {
          'inputTranscription': {'text': t}
        }
      });
      await settle();
    }
    expect(c.captions.single.role, 'user');
    expect(c.captions.single.text, 'نبي يك … ساعة');
    await c.hangUp();
    final said = (backend.ends.single['transcript'] as List).first as Map;
    expect(said['text'], 'نبي يك … ساعة', reason: 'the transcript gets the cleaned words too');
  });

  test('end_call is handled on the phone: hang up once the goodbye has played', () async {
    final c = await live();
    line!.server({
      'toolCall': {
        'functionCalls': [
          {'id': 'fc9', 'name': 'end_call'}
        ]
      }
    });
    await settle();
    expect(backend.tools, isEmpty, reason: 'no server round trip');
    expect(line!.of('toolResponse').single['toolResponse']['functionResponses'][0]['response']['ok'], isTrue);
    c.tick();
    expect(c.isOn, isTrue, reason: 'his last words have not finished');
    line!.server({
      'serverContent': {'turnComplete': true}
    });
    await settle();
    now = now.add(const Duration(seconds: 2));
    c.tick();
    await settle();
    expect(c.phase, VoiceCallPhase.ended);
    expect(audio.log.last, 'stop');
    expect(backend.ends.single['session'], 'sess-1');
  });

  test('end_call: 10 s at the latest even without turnComplete', () async {
    final c = await live();
    line!.server({
      'toolCall': {
        'functionCalls': [
          {'id': 'fc9', 'name': 'end_call'}
        ]
      }
    });
    await settle();
    now = now.add(const Duration(seconds: 11));
    c.tick();
    await settle();
    expect(c.isOver, isTrue);
  });

  test('our own max_seconds: a wrap-up note before, then the phone hangs up; client seconds are reported', () async {
    final c = await live();
    now = now.add(const Duration(seconds: 101));
    c.tick();
    expect(line!.of('clientContent').last['clientContent']['turns'][0]['parts'][0]['text'], VoiceCallTexts.wrapUp);
    now = now.add(const Duration(seconds: 20));
    c.tick();
    await settle();
    expect(c.isOver, isTrue);
    expect(backend.ends.single['client_seconds'], 120);
    expect(c.endResult!.charged, 0.25);
    expect(c.endResult!.balance, 9.75);
  });

  test('silence: [SILENCE_1] after 12 s quiet, [SILENCE_2] 10 s later', () async {
    final c = await live();
    line!.server({
      'serverContent': {'turnComplete': true}
    });
    await settle();
    c.tick();
    now = now.add(const Duration(seconds: 12));
    c.tick();
    expect(line!.of('clientContent').last['clientContent']['turns'][0]['parts'][0]['text'], '[SILENCE_1]');
    now = now.add(const Duration(seconds: 10));
    c.tick();
    expect(line!.of('clientContent').last['clientContent']['turns'][0]['parts'][0]['text'], '[SILENCE_2]');
    now = now.add(const Duration(seconds: 12));
    c.tick();
    await settle();
    expect(c.isOver, isTrue);
  });

  test('microphone refused: an Arabic reason, no session, no audio', () async {
    micAllowed = false;
    final c = make();
    await c.run();
    expect(c.phase, VoiceCallPhase.failed);
    expect(c.error, VoiceCallTexts.micDenied);
    expect(backend.calls, isEmpty);
    expect(audio.log, isEmpty);
  });

  test('server refusal (no Google key on QA, limits, wallet): its Arabic message, graceful', () async {
    backend.startResult = const VoiceResult.fail(VoiceFailure('رصيدك ما يكفيش للمكالمة', reason: 'balance', status: 402));
    final c = make();
    await c.run();
    expect(c.phase, VoiceCallPhase.failed);
    expect(c.unavailable, isTrue);
    expect(c.error, 'رصيدك ما يكفيش للمكالمة');
    expect(audio.log.last, 'stop');
    expect(backend.ends, isEmpty);
  });

  test('Google closes the line before the pick-up: «مش متاح», the session is still closed on our server', () async {
    final c = make();
    unawaited(c.run());
    await settle();
    line!.code = 1008;
    await line!.incoming.close();
    await settle();
    expect(c.phase, VoiceCallPhase.failed);
    expect(c.error, VoiceCallTexts.unavailable);
    expect(backend.ends.single['client_seconds'], 0);
  });

  test('a non-wss socket is refused', () async {
    backend.startResult = VoiceResult.ok(FakeBackend.session(ws: 'ws://plain/ws'));
    final c = make();
    await c.run();
    expect(line, isNull);
    expect(c.error, VoiceCallTexts.failed);
  });

  test('the native audio failing to start fails the call gracefully', () async {
    audio.throwOnStart = true;
    final c = make();
    await c.run();
    expect(c.phase, VoiceCallPhase.failed);
    expect(c.error, VoiceCallTexts.failed);
  });

  test('an answered ring uses calls/{id}/answer and the default greeting when none is sent', () async {
    backend.startResult = VoiceResult.ok(FakeBackend.session(greeting: null));
    final c = make(request: const VoiceCallRequest(incomingCallId: '42'));
    unawaited(c.run());
    await settle();
    expect(backend.calls.first, 'answer:42');
    line!.server({'setupComplete': {}});
    await settle();
    expect(line!.of('clientContent').single['clientContent']['turns'][0]['parts'][0]['text'], VoiceCallTexts.defaultGreeting);
    await c.hangUp();
  });

  test('speaker toggles natively (the call starts on the earpiece)', () async {
    final c = await live();
    expect(audio.startedOnSpeaker, isFalse);
    await c.toggleSpeaker();
    expect(c.speaker, isTrue);
    expect(audio.log, contains('speaker:true'));
    await c.hangUp();
  });

  // ---------------- round 2 ----------------

  group('echo (owner\'s call: the agent heard himself)', () {
    List<Uint8List> micSent() => [
          for (final m in line!.of('realtimeInput'))
            if (m['realtimeInput']['audio'] != null) base64Decode(m['realtimeInput']['audio']['data'] as String)
        ];

    test('while he talks, residual echo goes out as silence and is never boosted; a real voice still barges in', () async {
      final c = await live();
      line!.server(agentAudio(0.2));
      await settle();
      final before = micSent().length;
      // Echo-level frames (louder than the old fixed 0.02 gate): silence, same length.
      for (var i = 0; i < 10; i++) {
        audio.events$.add(tone(0.03));
      }
      await settle();
      final echo = micSent().sublist(before);
      expect(echo, hasLength(10));
      expect(echo.every((f) => f.length == 1280 && pcm16Rms(f) == 0), isTrue, reason: 'comfort silence, nothing of his echo');
      expect(c.micLevel.value, 0);
      // The player really speaks over him: two loud frames → both go out, untouched (no boost while he plays).
      final voice = tone(0.3);
      audio.events$.add(voice);
      audio.events$.add(voice);
      await settle();
      final barge = micSent().sublist(before + 10);
      expect(barge, hasLength(2));
      expect(pcm16Rms(barge.last), closeTo(pcm16Rms(voice), 0.001));
      expect(c.micLevel.value, greaterThan(0));
      await c.hangUp();
    });

    test('when he is quiet a low voice is lifted (MicBoost) and the meter shows it', () async {
      final c = await live();
      for (var i = 0; i < 40; i++) {
        audio.events$.add(tone(0.02));
      }
      await settle();
      final sent = micSent();
      expect(pcm16Rms(sent.last), greaterThan(0.03));
      expect(c.micLevel.value, greaterThan(0));
      await c.hangUp();
    });
  });

  group('silence watch with tools in flight', () {
    test('no nudge and no hang-up while a tool is running, nor in the few seconds after its answer', () async {
      backend.toolGate = Completer<void>();
      final c = await live();
      line!.server({
        'serverContent': {'turnComplete': true}
      });
      line!.server({
        'toolCall': {
          'functionCalls': [
            {'id': 'a', 'name': 'venue_slots', 'args': {'venue_id': 2}}
          ]
        }
      });
      await settle();
      for (var i = 0; i < 160; i++) {
        now = now.add(const Duration(milliseconds: 250));
        c.tick();
      }
      expect(line!.of('clientContent').where((m) => '${m['clientContent']['turns'][0]['parts'][0]['text']}'.startsWith('[SILENCE')), isEmpty);
      expect(c.isOn, isTrue);
      backend.toolGate!.complete();
      await settle();
      expect(line!.of('toolResponse'), hasLength(1));
      now = now.add(const Duration(seconds: 3));
      c.tick();
      expect(line!.of('clientContent').where((m) => '${m['clientContent']['turns'][0]['parts'][0]['text']}' == '[SILENCE_1]'), isEmpty);
      await c.hangUp();
    });

    test('the [SILENCE_2] safety net waits while a tool runs', () async {
      backend.toolGate = Completer<void>();
      final c = await live();
      line!.server({
        'serverContent': {'turnComplete': true}
      });
      await settle();
      c.tick();
      now = now.add(const Duration(seconds: 12));
      c.tick();
      now = now.add(const Duration(seconds: 10));
      c.tick();
      expect(c.silenceWatch.stage, 2);
      line!.server({
        'toolCall': {
          'functionCalls': [
            {'id': 'b', 'name': 'list_venues', 'args': {}}
          ]
        }
      });
      await settle();
      for (var i = 0; i < 30; i++) {
        now = now.add(const Duration(seconds: 1));
        c.tick();
      }
      await settle();
      expect(c.isOn, isTrue, reason: 'never hangs up on a pending tool');
      backend.toolGate!.complete();
      await settle();
      await c.hangUp();
    });
  });

  group('tools', () {
    test('the same call re-issued (after an interruption) runs once; every id gets the answer', () async {
      backend.toolAnswer = (_, __) => {'ok': true, 'booking_id': 9};
      backend.toolGate = Completer<void>();
      final c = await live();
      for (final id in ['x1', 'x2']) {
        line!.server({
          'toolCall': {
            'functionCalls': [
              {'id': id, 'name': 'book_slot', 'args': {'venue_id': 2, 'start': '20:00'}}
            ]
          }
        });
      }
      await settle();
      backend.toolGate!.complete();
      await settle();
      expect(backend.tools, hasLength(1), reason: 'never booked twice');
      expect(c.dedupedToolCalls, 1);
      final ids = [for (final m in line!.of('toolResponse')) m['toolResponse']['functionResponses'][0]['id']];
      expect(ids, unorderedEquals(['x1', 'x2']));
      await c.hangUp();
    });

    test('a call Google cancelled gets no answer', () async {
      backend.toolGate = Completer<void>();
      final c = await live();
      line!.server({
        'toolCall': {
          'functionCalls': [
            {'id': 'c1', 'name': 'list_venues', 'args': {}}
          ]
        }
      });
      line!.server({
        'toolCallCancellation': {'ids': ['c1']}
      });
      await settle();
      backend.toolGate!.complete();
      await settle();
      expect(line!.of('toolResponse'), isEmpty);
      await c.hangUp();
    });

    test('display goes to the screen and is stripped from what Gemini gets', () async {
      backend.toolAnswer = (_, __) => {
            'ok': true,
            'venues': [{'id': 2, 'name': 'الجدار'}],
            'display': {
              'type': 'venues',
              'title': 'ملاعب قريبة منك',
              'items': [
                {'id': 2, 'name': 'الجدار', 'image': 'https://x/y.jpg', 'sports': ['كرة قدم'], 'price_from': 120}
              ]
            }
          };
      final c = await live();
      line!.server({
        'toolCall': {
          'functionCalls': [
            {'id': 'v', 'name': 'list_venues', 'args': {}}
          ]
        }
      });
      await settle();
      final resp = line!.of('toolResponse').single['toolResponse']['functionResponses'][0]['response'] as Map;
      expect(resp.containsKey('display'), isFalse);
      expect(resp['venues'], isNotEmpty);
      expect(c.displays.single, isA<VenuesDisplay>());
      expect((c.displays.single as VenuesDisplay).items.single.priceFrom, 120);
      c.dismissDisplay(c.displays.single);
      expect(c.displays, isEmpty);
      await c.hangUp();
    });
  });

  group('weak internet and reconnect', () {
    test('a dropped line reconnects with the resumption handle, sends the setup unchanged, /started again, no talk time lost', () async {
      final c = await live();
      final first = line!;
      first.server({
        'sessionResumptionUpdate': {'newHandle': 'h-1', 'resumable': true}
      });
      await settle();
      now = now.add(const Duration(seconds: 10));
      c.tick();
      expect(c.seconds, 10);
      first.code = 1006;
      await first.incoming.close();
      await settle();
      expect(backend.reconnects, ['h-1']);
      expect(c.reconnecting, isTrue);
      expect(audio.rings, isNotEmpty, reason: 'the soft reconnect tone');
      final second = line!;
      expect(identical(second, first), isFalse);
      expect(second.sent.first['setup']['model'], 'models/gemini-3.8-live');
      // Mic frames while reconnecting are dropped, never queued.
      audio.events$.add(tone(0.1));
      await settle();
      expect(second.of('realtimeInput'), isEmpty);
      now = now.add(const Duration(seconds: 5)); // the gap
      c.tick();
      expect(c.seconds, 10, reason: 'the timer stops while reconnecting');
      second.server({'setupComplete': {}});
      await settle();
      expect(c.reconnecting, isFalse);
      expect(c.linkBack, isTrue);
      expect(backend.calls.where((x) => x == 'started:sess-1'), hasLength(2));
      expect(second.of('clientContent'), isEmpty, reason: 'resumed: no greeting');
      now = now.add(const Duration(seconds: 2));
      c.tick();
      expect(c.seconds, 12);
      await c.hangUp();
      expect(backend.ends.single['client_seconds'], 12);
    });

    test('a fresh context after reconnect gets the server\'s greeting', () async {
      backend.reconnectResult = () => VoiceResult.ok(FakeBackend.session(greeting: 'PICK UP'));
      final c = await live();
      line!.code = 1006;
      await line!.incoming.close();
      await settle();
      line!.server({'setupComplete': {}});
      await settle();
      expect(line!.of('clientContent').single['clientContent']['turns'][0]['parts'][0]['text'], 'PICK UP');
      await c.hangUp();
    });

    test('goAway moves to a new socket once his turn is done', () async {
      final c = await live();
      line!.server({'goAway': {'timeLeft': '10s'}});
      await settle();
      c.tick();
      await settle();
      expect(backend.reconnects, hasLength(1));
      await c.hangUp();
    });

    test('gives up after 20 s: «انقطع الخط…», the session is ended normally', () async {
      backend.reconnectResult = () => const VoiceResult.fail(VoiceFailure('x', status: 424));
      final c = await live();
      now = now.add(const Duration(seconds: 30));
      c.tick();
      line!.code = 1006;
      await line!.incoming.close();
      await settle();
      expect(c.reconnecting, isTrue);
      now = now.add(const Duration(seconds: 21));
      c.tick();
      await settle();
      await settle();
      expect(c.isOver, isTrue);
      expect(c.error, VoiceCallTexts.lineLost);
      expect(backend.ends.single['client_seconds'], 30);
    });

    test('410 call_over stops at once', () async {
      backend.reconnectResult = () => const VoiceResult.fail(VoiceFailure('x', status: 410));
      final c = await live();
      line!.code = 1006;
      await line!.incoming.close();
      await settle();
      await settle();
      expect(c.isOver, isTrue);
      expect(c.error, VoiceCallTexts.lineLost);
    });

    test('weak link banner while Google is silent after a tool answer, «رجع الخط» when frames flow again', () async {
      final c = await live();
      line!.server({
        'toolCall': {
          'functionCalls': [
            {'id': 't', 'name': 'list_venues', 'args': {}}
          ]
        }
      });
      await settle();
      expect(line!.of('toolResponse'), hasLength(1));
      now = now.add(const Duration(seconds: 3));
      c.tick();
      expect(c.weakLink, isTrue);
      // On a weak link the silence is not sent at all (no backlog), only an audioStreamEnd.
      final before = line!.of('realtimeInput').length;
      for (var i = 0; i < 5; i++) {
        audio.events$.add(Uint8List(1280));
      }
      await settle();
      final weakSent = line!.of('realtimeInput').skip(before).toList();
      expect(weakSent.where((m) => m['realtimeInput']['audio'] != null), isEmpty);
      expect(weakSent.where((m) => m['realtimeInput']['audioStreamEnd'] == true), hasLength(1));
      for (var i = 0; i < 4; i++) {
        now = now.add(const Duration(seconds: 1));
        line!.server(agentAudio(0.1, ms: 900));
        await settle();
        c.tick();
      }
      expect(c.weakLink, isFalse);
      expect(c.linkBack, isTrue);
      await c.hangUp();
    });
  });

  group('call screen', () {
    Future<VoiceCallController> liveIn(WidgetTester tester) async {
      late VoiceCallController c;
      await tester.runAsync(() async {
        c = await live();
      });
      return c;
    }

    for (final size in [const Size(390, 844), const Size(360, 640), const Size(844, 390)]) {
      testWidgets('cards over the call, the earpiece hint, the mic meter; controls still there (${size.width}×${size.height})', (tester) async {
        tester.view.physicalSize = size * 3;
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        backend.toolAnswer = (_, __) => {
              'ok': true,
              'display': {
                'type': 'booking',
                'status': 'preview',
                'title': 'تفاصيل الحجز — نأكد؟',
                'venue': 'الجدار',
                'customer': 'أحمد',
                'phone_last3': '456',
                'date': '2026-12-01',
                'start': '19:00',
                'end': '20:00',
                'price': 150,
                'payment': 'on_arrival'
              }
            };
        final c = await liveIn(tester);
        await tester.pumpWidget(MaterialApp(home: VoiceCallScreen(call: c)));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('نسمع فيك'), findsNothing);
        expect(find.text('المايك'), findsOneWidget);
        await tester.runAsync(() async {
          line!.server({
            'toolCall': {
              'functionCalls': [
                {'id': 'p', 'name': 'book_for', 'args': {}}
              ]
            }
          });
          await settle();
        });
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('تفاصيل الحجز — نأكد؟'), findsOneWidget);
        expect(find.text('في انتظار تأكيدك'), findsOneWidget);
        expect(find.text(VoiceCallTexts.speakerForCards), findsOneWidget);
        expect(find.byIcon(Icons.call_end_rounded), findsOneWidget);
        await tester.tap(find.text(VoiceCallTexts.speakerForCards));
        await tester.pump(const Duration(milliseconds: 400));
        expect(c.speaker, isTrue);
        expect(find.text(VoiceCallTexts.speakerForCards), findsNothing);
        await tester.runAsync(() => c.hangUp());
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}
