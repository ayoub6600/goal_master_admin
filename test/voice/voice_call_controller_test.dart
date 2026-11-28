import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/call_audio.dart';
import 'package:goal_master_admin/features/voice/voice_backend.dart';
import 'package:goal_master_admin/features/voice/voice_call_controller.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';

class FakeBackend implements VoiceCallBackend {
  VoiceResult<VoiceCallStart> startResult = VoiceResult.ok(session());
  final List<String> calls = [];
  final List<Map<String, dynamic>> ends = [];
  final List<(String, Map<String, dynamic>)> tools = [];
  Map<String, dynamic> Function(String name, Map<String, dynamic> args) toolAnswer = (_, __) => {'ok': true};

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
    calls.add('start:${request.purpose}:${request.branchId}');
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
  Future<Map<String, dynamic>> tool(String sessionId, String name, Map<String, dynamic> args) async {
    tools.add((name, args));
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

  @override
  Stream<dynamic> get events => events$.stream;

  @override
  Future<void> start({required bool speaker, required String title, required String text}) async {
    if (throwOnStart) throw Exception('no mic');
    log.add('start');
  }

  @override
  Future<void> play(Uint8List pcm24k) async => played++;

  @override
  Future<void> flush() async => log.add('flush');

  @override
  Future<bool> startRing(Uint8List pcm24k) async => true;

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

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late FakeBackend backend;
  late FakeAudio audio;
  FakeLine? line;
  late DateTime now;
  var micAllowed = true;

  VoiceCallController make({VoiceCallRequest request = const VoiceCallRequest(purpose: 'manager_assistant', branchId: 7)}) {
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
    expect(backend.calls, ['start:manager_assistant:7']);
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

  test('speaker toggles natively', () async {
    final c = await live();
    await c.toggleSpeaker();
    expect(c.speaker, isFalse);
    expect(audio.log, contains('speaker:false'));
    await c.hangUp();
  });
}
