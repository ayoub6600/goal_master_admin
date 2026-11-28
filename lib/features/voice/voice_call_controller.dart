import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:goal_master_admin/features/voice/call_audio.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/mic_boost.dart';
import 'package:goal_master_admin/features/voice/voice_backend.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';
import 'package:record/record.dart';

/// connecting = «جاري الاتصال…», ringing = rings while the line connects, live = picked up.
enum VoiceCallPhase { connecting, ringing, live, ending, ended, failed }

/// Arabic texts of the call (Libyan, like the rest of the app).
class VoiceCallTexts {
  static const micDenied = 'اسمح لتطبيق Goal Master باستعمال المايك من الإعدادات باش تكلّم كابتن أيوب 🎙️';
  static const failed = 'ما قدرناش نوصلوا لكابتن أيوب توا، جرّب بعد شوية.';
  static const dropped = 'انقطعت المكالمة.';
  static const unavailable = 'كابتن أيوب مش متاح للمكالمات توا 📵 جرّب بعد شوية، ولا اكتبله في الدردشة.';
  static const notificationTitle = 'مكالمة مع كابتن أيوب';

  /// The hidden first turn when the server sent no greeting: Captain Ayoub speaks first, by the manager's name.
  static const defaultGreeting =
      '(معلومة من النظام: مدير الملعب فتح المكالمة توا من تطبيق Goal Master للمدراء. سلّم عليه باسمه بحماس واسأله كيف تقدر تعاونه.)';

  /// Sent once, [VoiceCallController.wrapUpBefore] before the line's limit: a short goodbye instead of a cut.
  static const wrapUp = '(معلومة من النظام مش من الزبون: باقي ثواني قليلة على نهاية المكالمة. ودّعه بجملة قصيرة وبعدها end_call.)';
}

/// Mic RMS that counts as the player speaking for the silence watch (raw frame, before the boost), held for
/// [_speechFrames] frames in a row so a bump or a click does not count.
const double _speechRms = 0.015;
const int _speechFrames = 3;

/// Debug builds only, with the call's secrets removed: a release build never writes call details to the device log.
void _trace(String message) {
  if (kDebugMode) debugPrint(redactSecrets(message));
}

/// One live voice call with «كابتن أيوب»: Gemini Live over a WebSocket straight from the phone (one-call token from
/// our server, the setup locked inside it), the tools on our server. Held in [active] while the call is on, so it
/// goes on when the player leaves the call screen or the app. Ported from Otlob's AssistantCallController / FaceCar's
/// AdvisorCallController (VOICE-CALLS-HOWTO §5–6).
class VoiceCallController extends ChangeNotifier {
  VoiceCallController(
    this.request, {
    required this.backend,
    CallAudioPort? audio,
    LiveLine Function(Uri uri)? connect,
    Future<bool> Function()? micPermission,
    DateTime Function()? clock,
    this.rings = true,
    this.pickUpDelay = const Duration(milliseconds: 220),
    this.toneWaits = true,
  })  : _audio = audio ?? const NativeCallAudio(),
        _connectLine = connect ?? WebSocketLiveLine.new,
        _micPermission = micPermission ?? _recordPermission,
        _now = clock ?? DateTime.now;

  /// The call in progress, if any.
  static final ValueNotifier<VoiceCallController?> active = ValueNotifier(null);

  static const wrapUpBefore = Duration(seconds: 20);

  final VoiceCallRequest request;
  final VoiceCallBackend backend;
  final CallAudioPort _audio;
  final LiveLine Function(Uri uri) _connectLine;
  final Future<bool> Function() _micPermission;
  final DateTime Function() _now;

  /// Ringback before the pick-up (off for an answered ring, where the player already picked up).
  final bool rings;
  final Duration pickUpDelay;

  /// Waits for the busy / hang-up tones to be heard before the audio stops (off in tests).
  final bool toneWaits;

  VoiceCallPhase phase = VoiceCallPhase.connecting;
  int seconds = 0;
  int maxSeconds = 300;
  int freeSeconds = 0;
  double pricePerMinute = 0;
  bool muted = false;
  bool speaker = true;
  bool agentSpeaking = false;
  String? error;

  /// The line could not be opened (Google refused it / limits): busy tone, «مش متاح».
  bool unavailable = false;
  List<CaptionLine> captions = const [];

  /// The server's settlement of the call (seconds, charged, balance), once `/end` answered.
  VoiceEndResult? endResult;

  String? _sessionId;
  VoiceCallStart? _start;
  LiveLine? _line;
  StreamSubscription? _lineSub;
  StreamSubscription? _audioSub;
  Timer? _tick;
  Timer? _ringTimer;
  Timer? _ringsDoneTimer;
  Timer? _setupTimeout;
  bool _audioOn = false;
  bool _ringLooping = false;
  bool _rangOnce = false;
  bool _pickedUp = false;
  bool _ready = false; // the greeting was sent: mic frames go to Captain Ayoub
  bool _setupDone = false;
  bool _ringsDone = false;
  bool _closing = false;
  bool _wrapUpSent = false;
  bool _audioInterrupted = false; // iOS audio interruption (a phone call, Siri) between began and ended
  DateTime? _startedAt;
  final _clock = PlaybackClock();
  final _boost = MicBoost();
  final _log = CaptionLog();
  final _silence = SilenceWatch();
  final List<Map<String, dynamic>> _usage = [];
  bool _agentTurnOpen = false;
  bool _agentGreeted = false;
  int _toolsRunning = 0;
  int _loudFrames = 0;

  // Captain Ayoub said goodbye and asked to hang up (end_call): the line closes once his last words are heard.
  DateTime? _endAskedAt;
  bool _endTurnDone = false;

  bool get isOn => phase == VoiceCallPhase.connecting || phase == VoiceCallPhase.ringing || phase == VoiceCallPhase.live;

  bool get isOver => phase == VoiceCallPhase.ended || phase == VoiceCallPhase.failed;

  int get secondsLeft => math.max(0, maxSeconds - seconds);

  String? get sessionId => _sessionId;

  /// The transcript sent with `/end` (captions + tool calls, in order).
  List<Map<String, dynamic>> get transcript => _log.toTranscript();

  static Future<bool> _recordPermission() async {
    final probe = AudioRecorder();
    try {
      return await probe.hasPermission();
    } finally {
      unawaited(probe.dispose());
    }
  }

  /// Starts a call, or returns the one already on.
  static VoiceCallController begin(VoiceCallRequest request, {required VoiceCallBackend backend}) {
    final current = active.value;
    if (current != null && current.isOn) return current;
    final c = VoiceCallController(request, backend: backend, rings: !request.isIncoming);
    active.value = c;
    unawaited(c.run());
    return c;
  }

  void _set(VoidCallback change) {
    change();
    notifyListeners();
  }

  /// The whole call: mic permission → native audio → (rings ‖ our server → socket → setup) → pick-up.
  Future<void> run() async {
    try {
      if (!await _micPermission()) {
        await _finish(error: VoiceCallTexts.micDenied);
        return;
      }
      if (_closing) return;
      // The audio unit opens first, so the rings play through the same echo-cancelled output as the voice.
      await _audio.start(speaker: speaker, title: VoiceCallTexts.notificationTitle, text: request.name);
      _audioOn = true;
      if (_closing) {
        await _audio.stop();
        return;
      }
      _audioSub = _audio.events.listen(_onNative, onError: (Object e) => _trace('[voice] audio: $e'));
      if (rings) {
        _startRinging();
      } else {
        _ringsDone = true;
      }
      await _connect(); // while it rings
    } catch (e) {
      _trace('[voice] call start failed: $e');
      await _finish(error: VoiceCallTexts.failed);
    }
  }

  /// Our server (limits + wallet + token) → the socket → setup. setupComplete + the planned rings = pick-up.
  Future<void> _connect() async {
    final res = request.isIncoming ? await backend.answer(request.incomingCallId!) : await backend.start(request);
    if (!res.ok) {
      final f = res.failure;
      return _notAvailable(f?.message.trim().isNotEmpty == true ? f!.message : VoiceCallTexts.failed);
    }
    final s = res.data!;
    _sessionId = s.sessionId;
    if (_closing) {
      unawaited(backend.end(s.sessionId, clientSeconds: 0));
      return;
    }
    if (!s.secure) {
      _trace('[voice] refused a non-wss socket');
      return _finish(error: VoiceCallTexts.failed);
    }
    _start = s;
    maxSeconds = s.maxSeconds;
    freeSeconds = s.freeSeconds;
    pricePerMinute = s.pricePerMinute;
    notifyListeners();
    final line = _connectLine(s.socketUri);
    _line = line;
    try {
      await line.ready.timeout(const Duration(seconds: 12));
    } catch (e) {
      _trace('[voice] socket did not open: $e');
      return _notAvailable();
    }
    if (_closing) return;
    _lineSub = line.stream.listen(
      _onFrame,
      onError: (Object e) {
        _trace('[voice] socket error: $e');
        if (!_closing) _pickedUp ? _finish(error: VoiceCallTexts.dropped) : _notAvailable();
      },
      onDone: () {
        if (_closing) return;
        final clean = line.closeCode == null || line.closeCode == 1000;
        if (!clean) _trace('[voice] closed ${line.closeCode}: ${line.closeReason}');
        // Google refused the line before the pick-up (quota, key, model): «مش متاح», never its English reason.
        if (!_pickedUp) {
          _notAvailable();
        } else {
          _finish(error: clean ? null : VoiceCallTexts.dropped);
        }
      },
    );
    _send(liveSetupMessage(s.setup));
    _setupTimeout = Timer(const Duration(seconds: 15), () {
      if (!_setupDone && !_closing) _notAvailable();
    });
  }

  // ---------- ringback (2–3 rings) ----------

  /// The rings loop natively (one ring + its pause), so the audio route change at the start of a call can't swallow
  /// them (HOWTO pitfall 2); the timers only drive the screen and the pick-up ([RingPlan]).
  void _startRinging() {
    final plan = RingPlan.random(math.Random());
    final tone = ringbackTone();
    var rang = 0;
    Future<void> ring() async {
      if (_closing || _pickedUp) return;
      if (phase == VoiceCallPhase.connecting) _set(() => phase = VoiceCallPhase.ringing);
      if (rang == 0) _ringLooping = await _audio.startRing(ringLoop(tone));
      if (_closing || _pickedUp) {
        if (_ringLooping) unawaited(_audio.stopRing());
        return;
      }
      if (!_ringLooping) unawaited(_audio.play(tone).catchError((Object e) => _trace('[voice] ring: $e')));
      rang++;
      _rangOnce = true;
      // Keeps ringing (up to the setup timeout) if the line isn't ready after the planned rings.
      _ringTimer = Timer(RingPlan.period, ring);
    }

    _ringTimer = Timer(RingPlan.firstRingAfter, ring);
    _ringsDoneTimer = Timer(plan.minimumDone, () {
      _ringsDone = true;
      _maybePickUp();
    });
  }

  void _stopRinging() {
    _ringTimer?.cancel();
    _ringTimer = null;
    _ringsDoneTimer?.cancel();
    if (_ringLooping) {
      _ringLooping = false;
      unawaited(_audio.stopRing());
    }
  }

  /// Rings over and the line ready: click, «connected», the timer, and only then the greeting, so Captain Ayoub
  /// speaks first right after the pick-up, by the player's name.
  Future<void> _maybePickUp() async {
    if (!_ringsDone || !_setupDone || _pickedUp || _closing) return;
    _pickedUp = true;
    _setupTimeout?.cancel();
    _stopRinging();
    try {
      await _audio.flush(); // cut a ring that is still sounding
      await _audio.play(pickupClick());
    } catch (_) {}
    if (pickUpDelay > Duration.zero) await Future.delayed(pickUpDelay);
    if (_closing) return;
    _startedAt = _now();
    final id = _sessionId;
    if (id != null) unawaited(backend.started(id));
    _set(() => phase = VoiceCallPhase.live);
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) => tick());
    _send(liveClientText(_start?.greeting ?? VoiceCallTexts.defaultGreeting));
    _ready = true;
  }

  /// Every 250 ms while live: the timer, the line's limit, the goodbye, the silence watch.
  @visibleForTesting
  void tick() {
    final startedAt = _startedAt;
    if (startedAt == null || _closing) return;
    final now = _now();
    final s = now.difference(startedAt).inSeconds;
    final speaking = _clock.isPlaying(now);
    if (s != seconds || speaking != agentSpeaking) {
      _set(() {
        seconds = s;
        agentSpeaking = speaking;
      });
    }
    // Our own limit too (the server's token expires anyway): a short goodbye, then the line closes.
    if (s >= maxSeconds) {
      hangUp();
      return;
    }
    if (!_wrapUpSent && maxSeconds > wrapUpBefore.inSeconds * 2 && s >= maxSeconds - wrapUpBefore.inSeconds) {
      _wrapUpSent = true;
      _send(liveClientText(VoiceCallTexts.wrapUp));
    }
    // After the goodbye: hang up when his last words have played (or 10 s after end_call at the latest).
    final asked = _endAskedAt;
    if (asked != null) {
      final heard = _endTurnDone && !_clock.isPlaying(now, tail: const Duration(milliseconds: 500));
      if (heard || now.difference(asked) > const Duration(seconds: 10)) {
        hangUp();
        return;
      }
    }
    _checkSilence(now);
  }

  /// [SilenceWatch]: «ألو، انت معايا؟» after 12 s of silence, a goodbye after 10 s more, then the phone hangs up.
  void _checkSilence(DateTime now) {
    if (phase != VoiceCallPhase.live || !_ready) return;
    final busy = !_agentGreeted || _agentTurnOpen || _toolsRunning > 0 || _clock.isPlaying(now, tail: const Duration(milliseconds: 300));
    final blocked = _endAskedAt != null || _audioInterrupted;
    switch (_silence.check(now, agentBusy: busy, blocked: blocked)) {
      case SilenceAction.nudge1:
        _send(liveClientText(SilenceWatch.nudge1Text));
      case SilenceAction.nudge2:
        _send(liveClientText(SilenceWatch.nudge2Text));
      case SilenceAction.hangUp:
        hangUp();
      case SilenceAction.none:
        break;
    }
  }

  void _onNative(dynamic e) {
    if (e is Uint8List) {
      if (!_ready || muted || _closing) return;
      final now = _now();
      final audible = _clock.isAudible(now);
      // Real speech while Captain Ayoub is quiet (a few loud frames in a row) restarts the silence watch.
      if (!audible && pcm16Rms(e) >= _speechRms) {
        if (++_loudFrames >= _speechFrames) _silence.customerSpoke(now);
      } else {
        _loudFrames = 0;
      }
      // Gate only while he is really audible, then lift a quiet voice (MicBoost) before it goes out.
      _send(liveAudioMessage(_boost.apply(echoGate(e, agentSpeaking: audible))));
    } else if (e is Map) {
      switch (e['type']) {
        case 'interrupted': // another call / Siri took the audio: no silence nudges meanwhile
          _audioInterrupted = true;
        case 'resumed':
          _audioInterrupted = false;
        case 'error':
          _trace('[voice] native audio error: ${e['message']}');
      }
    }
  }

  void _send(String msg) {
    try {
      _line?.send(msg);
    } catch (_) {}
  }

  void _onFrame(dynamic frame) {
    final e = parseLiveFrame(frame);
    if (e == null) return;
    if (e.setupComplete) {
      _setupDone = true;
      _maybePickUp();
    }
    final now = _now();
    if (e.interrupted) {
      // The player spoke over him; after a goodbye, that means the call goes on.
      _endAskedAt = null;
      _endTurnDone = false;
      _agentTurnOpen = false;
      _silence.customerSpoke(now);
      _clock.clear();
      agentSpeaking = false;
      unawaited(_audio.flush().catchError((Object _) {}));
    }
    if (e.inputText != null) {
      if (e.inputText!.trim().isNotEmpty) _silence.customerSpoke(now);
      _caption('user', e.inputText!);
    }
    if (e.outputText != null) {
      _agentTurnOpen = true;
      _caption('agent', e.outputText!);
    }
    for (final chunk in e.audio) {
      if (_closing) break;
      _clock.add(chunk.length, now, level: pcm16Rms(chunk));
      _agentTurnOpen = true;
      agentSpeaking = true;
      unawaited(_audio.play(chunk).catchError((Object _) {}));
    }
    if (e.turnComplete) {
      _log.closeTurn();
      _agentTurnOpen = false;
      _agentGreeted = true;
      if (_endAskedAt != null) _endTurnDone = true;
    }
    if (e.toolCalls.isNotEmpty) _runTools(e.toolCalls);
    if (e.usage != null) _usage.add(e.usage!);
    if (e.error != null) _trace('[voice] server error: ${e.error}');
    notifyListeners();
  }

  void _caption(String role, String text) {
    _log.add(role, text);
    captions = List.of(_log.lines.length > 6 ? _log.lines.sublist(_log.lines.length - 6) : _log.lines);
  }

  Future<void> _runTools(List<LiveToolCall> calls) async {
    final id = _sessionId;
    if (id == null) return;
    _toolsRunning++;
    final List<Map<String, dynamic>> results;
    try {
      results = await Future.wait(calls.map((c) {
        // end_call is the phone's own: no server round trip before the line can close.
        if (c.name == 'end_call') {
          return Future.value(<String, dynamic>{'ok': true, 'hangup': true, 'result': 'The line closes after your last words.'});
        }
        return backend.tool(id, c.name, c.args);
      }));
    } finally {
      _toolsRunning--;
    }
    if (_closing) return;
    final responses = <Map<String, dynamic>>[];
    for (var i = 0; i < calls.length; i++) {
      final r = results[i];
      _log.addTool(calls[i].name, calls[i].args, r['ok'] != false);
      if (r['hangup'] == true) {
        _endAskedAt = _now();
        _endTurnDone = false;
      }
      responses.add(liveFunctionResponse(calls[i], r));
    }
    _send(liveToolResponse(responses));
    notifyListeners();
  }

  void toggleMute() {
    _set(() => muted = !muted);
    if (muted) _send(liveAudioStreamEnd());
  }

  Future<void> toggleSpeaker() async {
    _set(() => speaker = !speaker);
    try {
      await _audio.setSpeaker(speaker);
    } catch (_) {}
  }

  /// Busy beeps, then «كابتن أيوب مش متاح…» (or the server's own reason).
  Future<void> _notAvailable([String? message]) async {
    if (_closing || unavailable) return;
    unavailable = true;
    _setupTimeout?.cancel();
    _stopRinging();
    if (_audioOn) {
      try {
        await _audio.flush();
        await _audio.play(busyTone());
        if (toneWaits) await Future.delayed(const Duration(milliseconds: 2500));
      } catch (_) {}
    }
    await _finish(error: message ?? VoiceCallTexts.unavailable);
  }

  Future<void> hangUp() => _finish();

  Future<void> _finish({String? error}) async {
    if (_closing) return;
    _closing = true;
    _ready = false;
    _set(() {
      if (error != null) this.error = error;
      phase = VoiceCallPhase.ending;
      agentSpeaking = false;
    });
    _stopRinging();
    _setupTimeout?.cancel();
    _tick?.cancel();
    _clock.clear();
    try {
      await _line?.close();
    } catch (_) {}
    await _lineSub?.cancel();
    await _audioSub?.cancel();
    // «Call ended» tone when a picked-up (or ringing) call closes, through the call audio before it stops.
    if (_audioOn && (_pickedUp || _rangOnce) && !unavailable) {
      try {
        final tone = endTone();
        await _audio.flush();
        await _audio.play(tone);
        if (toneWaits) await Future.delayed(Duration(milliseconds: (pcm16Seconds(tone.length, kSpeakerSampleRate) * 1000).round() + 150));
      } catch (_) {}
    }
    if (_audioOn) await _audio.stop();
    final startedAt = _startedAt;
    final clientSeconds = startedAt == null ? 0 : math.min(maxSeconds, _now().difference(startedAt).inSeconds);
    _set(() {
      seconds = clientSeconds;
      phase = error != null && startedAt == null ? VoiceCallPhase.failed : VoiceCallPhase.ended;
    });
    if (identical(active.value, this)) active.value = null;
    final id = _sessionId;
    if (id != null) {
      try {
        final r = await backend.end(id, clientSeconds: clientSeconds, usage: List.of(_usage), transcript: _log.toTranscript());
        if (r != null) _set(() => endResult = r);
      } catch (e) {
        _trace('[voice] end failed: $e');
      }
    }
  }
}
