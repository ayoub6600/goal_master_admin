import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:goal_master_admin/features/voice/call_audio.dart';
import 'package:goal_master_admin/features/voice/call_quality.dart';
import 'package:goal_master_admin/features/voice/caption_sanitizer.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/mic_boost.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';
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
  static const weakLink = 'الإنترنت عندك ضعيف… نحاولوا نكمّلوا';
  static const linkBack = 'رجع الخط ✅';
  static const reconnecting = 'جاري إعادة الاتصال…';
  static const lineLost = 'انقطع الخط، حاول تتصل مرة ثانية';
  static const speakerForCards = 'شغّل السماعة باش تشوف وتسمع مع بعض';

  /// After a reconnect that resumed the conversation while a tool answer was lost with the old line.
  static String toolAfterReconnect(String name, String result) =>
      '(معلومة من النظام مش من الزبون: الخط انقطع شوية ورجع. نتيجة $name كانت: $result. كمّل معاه من وين وقفت.)';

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

/// A tool result as short text (for the note after a reconnect).
String jsonEncodeShort(Map<String, dynamic> m, {int max = 1200}) {
  final t = jsonEncode(m);
  return t.length > max ? '${t.substring(0, max)}…' : t;
}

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
    this.retryDelay = const Duration(seconds: 1),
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

  /// Between two reconnect attempts (zero in tests).
  final Duration retryDelay;

  /// The longest a dropped line is retried before «انقطع الخط».
  static const reconnectFor = Duration(seconds: 20);

  /// After a tool answer the model needs a moment to speak: no silence nudge meanwhile.
  static const toolGrace = Duration(seconds: 4);

  VoiceCallPhase phase = VoiceCallPhase.connecting;
  int seconds = 0;
  int maxSeconds = 300;
  int freeSeconds = 0;
  double pricePerMinute = 0;
  bool muted = false;

  /// The route the call starts on: the EARPIECE, like a real phone call (owner's test call: on the loudspeaker the mic
  /// took Captain Ayoub's own voice for the player's). The screen turns off at the ear (proximity, native); the
  /// loudspeaker is one tap away.
  bool speaker = false;
  bool agentSpeaking = false;

  /// The socket dropped (or Google sent goAway) and the call is reconnecting: «جاري إعادة الاتصال…», the timer stops.
  bool reconnecting = false;

  /// The link is weak right now («الإنترنت عندك ضعيف…»).
  bool weakLink = false;

  /// «رجع الخط ✅» for a moment after a weak spell or a reconnect.
  bool linkBack = false;

  /// What the tools showed (API.md «Round 2» `display`), newest first.
  List<ToolDisplay> displays = const [];

  /// The screens the tools asked the app to open (API.md «Round 3» `action: open_screen`).
  Stream<VoiceScreenAction> get actions => _actions.stream;

  /// The player's voice as it goes to Captain Ayoub, 0..1 (0 when muted, gated as echo, or not sent): the call
  /// screen's mic meter, so he sees he is heard. Updated per mic frame, without rebuilding the whole screen.
  final ValueNotifier<double> micLevel = ValueNotifier(0);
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
  late final _boost = MicBoost()..earpiece = !speaker;
  late final _gate = AdaptiveEchoGate(speaker: speaker);
  final _dedupe = ToolCallDeduper();
  final _link = LinkMonitor();
  final _log = CaptionLog();
  final _silence = SilenceWatch();
  int _lineGen = 0; // frames of an older (dropped) socket are ignored
  String? _resumeHandle;
  Completer<bool>? _reconnectSetup;
  VoiceCallStart? _reconnectStart;
  DateTime? _reconnectUntil;
  bool _goAwayPending = false;
  DateTime? _goAwayAt;
  Duration _paused = Duration.zero; // reconnect time: not talk time
  DateTime? _pausedSince;
  DateTime? _toolGraceUntil;
  DateTime? _awaitingSince; // we sent Google something to answer (a tool answer, a text turn)
  DateTime? _underrunAt; // the end of the queued audio a dry spell was counted for
  bool _turnHadAudio = false;
  DateTime? _linkBackUntil;
  DateTime? _lastVoiceSent;
  bool _streamEnded = false;
  final Set<String> _cancelledTools = {};
  final Set<Map<String, dynamic>> _shownResults = Set.identity();
  final Set<Map<String, dynamic>> _actedResults = Set.identity();
  final _actions = StreamController<VoiceScreenAction>.broadcast();
  final List<(String, Map<String, dynamic>)> _lostToolResults = [];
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

  /// How many tool calls were answered from an identical pending one (the model re-asking after an interruption).
  int get dedupedToolCalls => _dedupe.reused;

  /// Talk time at [now]: from the pick-up, without the time spent reconnecting.
  Duration _talk(DateTime now) {
    final startedAt = _startedAt;
    if (startedAt == null) return Duration.zero;
    final pausing = _pausedSince == null ? Duration.zero : now.difference(_pausedSince!);
    final d = now.difference(startedAt) - _paused - pausing;
    return d.isNegative ? Duration.zero : d;
  }

  /// Captain Ayoub's voice level right now, 0..1 (the avatar's ring follows it).
  double agentLevel() => math.min(1.0, _clock.levelAt(_now(), window: const Duration(milliseconds: 120)) / 0.22);

  /// The silence watch, for tests.
  @visibleForTesting
  SilenceWatch get silenceWatch => _silence;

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
    final gen = ++_lineGen;
    final line = _connectLine(s.socketUri);
    _line = line;
    try {
      await line.ready.timeout(const Duration(seconds: 12));
    } catch (e) {
      _trace('[voice] socket did not open: $e');
      return _notAvailable();
    }
    if (_closing) return;
    _listen(line, gen);
    _sendSetup(s.setup);
    _setupTimeout = Timer(const Duration(seconds: 15), () {
      if (!_setupDone && !_closing) _notAvailable();
    });
  }

  /// Frames, errors and the close of socket [gen] (an older, dropped socket is ignored).
  void _listen(LiveLine line, int gen) {
    _lineSub = line.stream.listen(
      (f) {
        if (gen == _lineGen) _onFrame(f);
      },
      onError: (Object e) {
        if (gen != _lineGen || _closing) return;
        _trace('[voice] socket error: $e');
        _pickedUp ? _lineLost('error') : _notAvailable();
      },
      onDone: () {
        if (gen != _lineGen || _closing) return;
        final clean = line.closeCode == null || line.closeCode == 1000;
        if (!clean) _trace('[voice] closed ${line.closeCode}: ${line.closeReason}');
        // Google refused the line before the pick-up (quota, key, model): «مش متاح», never its English reason.
        if (!_pickedUp) {
          _notAvailable();
        } else {
          // After the pick-up a closed socket is a dropped line (mobile data, goAway): reconnect, like WhatsApp.
          _lineLost('closed ${line.closeCode}');
        }
      },
    );
  }

  void _sendSetup(Map<String, dynamic> setup) {
    try {
      _line?.send(liveSetupMessage(setup));
    } catch (_) {}
  }

  // ---------- reconnect (socket dropped / goAway) ----------

  /// The line dropped after the pick-up: keep playing what already arrived, stop the talk timer, soft tone,
  /// «جاري إعادة الاتصال…», and get a new socket for the same session (resumed by Google's handle when it sent one).
  void _lineLost(String why) {
    if (_closing || reconnecting) return;
    final now = _now();
    _trace('[voice] line lost ($why): reconnecting');
    _goAwayPending = false;
    // He was already saying goodbye: the call is over anyway.
    if (_endAskedAt != null) {
      _finish();
      return;
    }
    _lineGen++; // the old socket's frames and close no longer count
    final old = _line, oldSub = _lineSub;
    _line = null;
    _lineSub = null;
    unawaited(oldSub?.cancel());
    unawaited(old?.close().catchError((Object _) {}));
    _set(() {
      reconnecting = true;
      weakLink = false;
      linkBack = false;
    });
    _pausedSince = now;
    _reconnectUntil = now.add(reconnectFor);
    _agentTurnOpen = false;
    _awaitingSince = null;
    micLevel.value = 0;
    // The soft tone starts once his last words have played.
    final wait = _clock.remaining(now);
    Timer(wait, () async {
      if (!reconnecting || _closing) return;
      _ringLooping = await _audio.startRing(reconnectLoop());
      if (!reconnecting || _closing) _stopRinging();
    });
    unawaited(_reconnect());
  }

  Future<void> _reconnect() async {
    final id = _sessionId;
    if (id == null) return _giveUp();
    // The server allows 5 reconnects per call; the tick gives up at [reconnectFor] whatever the attempts are doing.
    for (var attempt = 0; attempt < 12 && reconnecting && !_closing; attempt++) {
      if (attempt > 0) await Future.delayed(retryDelay * math.min(attempt, 3));
      if (!reconnecting || _closing) return;
      if (_reconnectUntil != null && !_now().isBefore(_reconnectUntil!)) return _giveUp();
      final res = await backend.reconnect(id, handle: _resumeHandle);
      if (!reconnecting || _closing) return;
      if (!res.ok) {
        final status = res.failure?.status;
        // 410 call_over / 429 too many reconnects / 404 / 403: nothing more to try.
        if (status == 410 || status == 429 || status == 404 || status == 403) return _giveUp();
        continue;
      }
      final s = res.data!;
      if (!s.secure) return _giveUp();
      if (await _openReconnectLine(s)) return;
    }
    // Out of attempts: the tick ends the call at the deadline (or now, if it already passed).
    if (reconnecting && !_closing && _reconnectUntil != null && !_now().isBefore(_reconnectUntil!)) await _giveUp();
  }

  /// Opens the new socket and sends the server's setup unchanged; true once Google answered setupComplete.
  Future<bool> _openReconnectLine(VoiceCallStart s) async {
    final gen = ++_lineGen;
    final line = _connectLine(s.socketUri);
    _line = line;
    try {
      await line.ready.timeout(const Duration(seconds: 8));
    } catch (e) {
      _trace('[voice] reconnect socket did not open: $e');
      if (gen == _lineGen) _line = null;
      return false;
    }
    if (_closing || gen != _lineGen || !reconnecting) {
      unawaited(line.close().catchError((Object _) {}));
      return false;
    }
    final done = _reconnectSetup = Completer<bool>();
    _reconnectStart = s;
    _lineSub = line.stream.listen(
      (f) {
        if (gen == _lineGen) _onFrame(f);
      },
      onError: (Object e) {
        if (gen != _lineGen || _closing) return;
        if (reconnecting) {
          if (!done.isCompleted) done.complete(false);
        } else {
          _lineLost('error');
        }
      },
      onDone: () {
        if (gen != _lineGen || _closing) return;
        if (reconnecting) {
          if (!done.isCompleted) done.complete(false);
        } else {
          _lineLost('closed ${line.closeCode}');
        }
      },
    );
    _sendSetup(s.setup);
    final ok = await done.future.timeout(const Duration(seconds: 8), onTimeout: () => false);
    if (!ok && gen == _lineGen) {
      unawaited(_lineSub?.cancel());
      unawaited(line.close().catchError((Object _) {}));
      _line = null;
    }
    return ok;
  }

  /// setupComplete on the new socket: the call goes on (the timer runs again, the server counts again from /started).
  void _reconnected() {
    final now = _now();
    final s = _reconnectStart;
    _set(() {
      reconnecting = false;
      linkBack = true;
    });
    _linkBackUntil = now.add(const Duration(milliseconds: 2500));
    if (_pausedSince != null) _paused += now.difference(_pausedSince!);
    _pausedSince = null;
    _reconnectUntil = null;
    _link.reset(now);
    _silence.customerSpoke(now);
    _stopRinging();
    final id = _sessionId;
    if (id != null) unawaited(backend.started(id));
    final greeting = s?.greeting;
    if (greeting != null) {
      _send(liveClientText(greeting));
    } else if (_lostToolResults.isNotEmpty) {
      // Resumed, but a tool's answer went down with the old line: tell him what it said.
      for (final (name, result) in _lostToolResults) {
        final text = jsonEncodeShort(result);
        _send(liveClientText(VoiceCallTexts.toolAfterReconnect(name, text)));
      }
    }
    _lostToolResults.clear();
    _endReconnectWait(true);
  }

  void _endReconnectWait(bool ok) {
    final w = _reconnectSetup;
    _reconnectSetup = null;
    if (w != null && !w.isCompleted) w.complete(ok);
  }

  Future<void> _giveUp() async {
    if (_closing) return;
    _endReconnectWait(false);
    await _finish(error: VoiceCallTexts.lineLost);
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
    final s = _talk(now).inSeconds;
    final speaking = _clock.isPlaying(now);
    final back = _linkBackUntil != null && now.isBefore(_linkBackUntil!);
    if (s != seconds || speaking != agentSpeaking || back != linkBack) {
      _set(() {
        seconds = s;
        agentSpeaking = speaking;
        linkBack = back;
      });
    }
    if (reconnecting) {
      if (_reconnectUntil != null && !now.isBefore(_reconnectUntil!)) unawaited(_giveUp());
      return;
    }
    _watchLink(now);
    if (reconnecting) return;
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
    // Busy = he is talking or about to: his turn is open, his voice is queued or playing, a tool is running, a tool
    // answer went out a moment ago, or we are waiting on Google. The watch never runs (nor hangs up) meanwhile.
    final busy = !_agentGreeted ||
        _agentTurnOpen ||
        _toolsRunning > 0 ||
        (_toolGraceUntil != null && now.isBefore(_toolGraceUntil!)) ||
        _awaitingSince != null ||
        _clock.isPlaying(now, tail: const Duration(milliseconds: 300));
    final blocked = _endAskedAt != null || _audioInterrupted || reconnecting || weakLink;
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

  /// Weak link (banner) and a frozen socket (reconnect), from the frames Google sends while we wait on him.
  void _watchLink(DateTime now) {
    final expecting = _toolsRunning == 0 && (_agentTurnOpen || _awaitingSince != null);
    // His voice ran dry in the middle of a turn: count it once per dry spell.
    final until = _clock.until;
    if (_agentTurnOpen && _turnHadAudio && _toolsRunning == 0 && until != null && now.difference(until) > const Duration(milliseconds: 350) && _underrunAt != until) {
      _underrunAt = until;
      _link.underrun(now);
    }
    switch (_link.update(now, expecting: expecting, playing: _clock.isPlaying(now, tail: Duration.zero))) {
      case LinkChange.becameWeak:
        _set(() => weakLink = true);
      case LinkChange.recovered:
        _linkBackUntil = now.add(const Duration(milliseconds: 2500));
        _set(() {
          weakLink = false;
          linkBack = true;
        });
      case LinkChange.none:
        break;
    }
    if (_link.dead(now, expecting: expecting)) {
      _lineLost('no frames');
      return;
    }
    // goAway: Google closes this socket soon. Move to a new one once his turn and the tools are done (5 s at most).
    if (_goAwayPending && ((!_agentTurnOpen && _toolsRunning == 0) || now.difference(_goAwayAt!) > const Duration(seconds: 5))) {
      _lineLost('goAway');
    }
  }

  void _onNative(dynamic e) {
    if (e is Uint8List) {
      // Reconnecting: frames are dropped, never queued (no growing lag once the line is back).
      if (!_ready || muted || _closing || reconnecting) {
        if (micLevel.value != 0) micLevel.value = 0;
        return;
      }
      final now = _now();
      // The echo lasts a little after his voice ends (speaker and room latency, longer on the loudspeaker).
      final audible = _clock.isAudible(now, tail: Duration(milliseconds: speaker ? 350 : 200));
      final raw = pcm16Rms(e);
      // Real speech while Captain Ayoub is quiet (a few loud frames in a row) restarts the silence watch.
      if (!audible && raw >= _speechRms) {
        if (++_loudFrames >= _speechFrames) _silence.customerSpoke(now);
      } else {
        _loudFrames = 0;
      }
      // While he is audible: the adaptive gate, and NEVER the boost (it would lift his residual echo). While he is
      // quiet: every frame, a quiet voice lifted by MicBoost.
      final out = _gate.process(e, agentAudible: audible, agentLevel: _clock.levelAt(now), now: now);
      var level = 0.0;
      for (final f in out) {
        final sent = audible ? f : _boost.apply(f);
        final rms = pcm16Rms(sent);
        if (rms > level) level = rms;
        _sendMic(sent, rms, now);
      }
      final shown = math.min(1.0, level / 0.12);
      micLevel.value = shown > micLevel.value ? shown : micLevel.value * 0.75 + shown * 0.25;
    } else if (e is Map) {
      switch (e['type']) {
        case 'interrupted': // another call / Siri took the audio: no silence nudges meanwhile
          _audioInterrupted = true;
        case 'resumed':
          _audioInterrupted = false;
        case 'route':
          // The real output now (a headset / Bluetooth wins over the loudspeaker): the gate follows the echo path.
          if (e['speaker'] is bool) {
            _gate.speaker = e['speaker'] as bool;
            _boost.earpiece = !(e['speaker'] as bool);
          }
        case 'error':
          _trace('[voice] native audio error: ${e['message']}');
      }
    }
  }

  /// One mic frame out. On a weak link only the voice goes (plus a short tail so Google hears it end), then
  /// `audioStreamEnd`: silence is not sent at all, so frames never pile up in the socket behind a slow network.
  void _sendMic(Uint8List frame, double rms, DateTime now) {
    if (weakLink) {
      if (rms >= 0.008) {
        _lastVoiceSent = now;
      } else if (_lastVoiceSent == null || now.difference(_lastVoiceSent!) > const Duration(milliseconds: 500)) {
        if (!_streamEnded) {
          _streamEnded = true;
          _send(liveAudioStreamEnd());
        }
        return;
      }
    }
    _streamEnded = false;
    _send(liveAudioMessage(frame));
  }

  void _send(String msg) {
    if (reconnecting) return; // the new socket takes nothing before its setupComplete
    try {
      _line?.send(msg);
    } catch (_) {}
  }

  void _onFrame(dynamic frame) {
    final e = parseLiveFrame(frame);
    if (e == null) return;
    final now = _now();
    _link.serverFrame(now);
    if (e.resumeHandle != null) _resumeHandle = e.resumeHandle;
    if (e.setupComplete) {
      if (reconnecting) {
        _reconnected();
      } else {
        _setupDone = true;
        _maybePickUp();
      }
    }
    if (e.inputText != null || e.outputText != null || e.audio.isNotEmpty || e.turnComplete || e.toolCalls.isNotEmpty || e.interrupted) {
      _awaitingSince = null;
    }
    _cancelledTools.addAll(e.cancelledToolIds);
    if (e.interrupted) {
      // The player spoke over him; after a goodbye, that means the call goes on.
      _endAskedAt = null;
      _endTurnDone = false;
      _agentTurnOpen = false;
      _turnHadAudio = false;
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
      _turnHadAudio = true;
      agentSpeaking = true;
      unawaited(_audio.play(chunk).catchError((Object _) {}));
    }
    if (e.turnComplete) {
      _log.closeTurn();
      _agentTurnOpen = false;
      _turnHadAudio = false;
      _agentGreeted = true;
      if (_endAskedAt != null) _endTurnDone = true;
    }
    if (e.toolCalls.isNotEmpty) _runTools(e.toolCalls);
    if (e.goAway && !_goAwayPending && !reconnecting) {
      _goAwayPending = true;
      _goAwayAt = now;
    }
    if (e.usage != null) _usage.add(e.usage!);
    if (e.error != null) _trace('[voice] server error: ${e.error}');
    notifyListeners();
  }

  void _caption(String role, String text) {
    // The player's words as Gemini heard them: Persian letters folded, other scripts «…» (API.md «Round 3»).
    if (role == 'user') {
      final last = _log.lines.isNotEmpty && _log.lines.last.role == 'user' ? _log.lines.last.text : '';
      text = sanitizeCaptionAfter(last, text);
      if (text.isEmpty) return;
    }
    _log.add(role, text);
    captions = List.of(_log.lines.length > 6 ? _log.lines.sublist(_log.lines.length - 6) : _log.lines);
  }

  Future<void> _runTools(List<LiveToolCall> calls) async {
    final id = _sessionId;
    if (id == null) return;
    final gen = _lineGen;
    _toolsRunning++;
    final List<Map<String, dynamic>> results;
    try {
      results = await Future.wait(calls.map((c) {
        // end_call is the phone's own: no server round trip before the line can close.
        if (c.name == 'end_call') {
          return Future.value(<String, dynamic>{'ok': true, 'hangup': true, 'result': 'The line closes after your last words.'});
        }
        // The same call again (re-issued after an interruption): the pending / just-finished result, never twice.
        return _dedupe.run(c.name, c.args, _now, () => backend.tool(id, c.name, c.args));
      }));
    } finally {
      _toolsRunning--;
      _toolGraceUntil = _now().add(toolGrace);
    }
    if (_closing) return;
    final responses = <Map<String, dynamic>>[];
    for (var i = 0; i < calls.length; i++) {
      final r = results[i];
      // `display` is for the screen only: Gemini gets the same facts as plain fields (API.md «Round 2»).
      final split = splitToolDisplay(r);
      final d = split.display;
      if (d != null && _shownResults.add(r)) {
        d.id = ++_displaySeq;
        displays = addDisplay(displays, d);
      }
      // «افتحلي صفحة…»: the app shrinks the call to its bubble and opens the screen (once per result).
      final action = VoiceScreenAction.parse(r['action']);
      if (action != null && _actedResults.add(r) && !_actions.isClosed) _actions.add(action);
      _log.addTool(calls[i].name, calls[i].args, r['ok'] != false);
      if (r['hangup'] == true) {
        _endAskedAt = _now();
        _endTurnDone = false;
      }
      // A call Google cancelled (he was interrupted) gets no answer; its re-issued twin does.
      if (_cancelledTools.remove(calls[i].id)) continue;
      if (gen != _lineGen || reconnecting) {
        _lostToolResults.add((calls[i].name, split.forModel));
        continue;
      }
      responses.add(liveFunctionResponse(calls[i], split.forModel));
    }
    if (responses.isNotEmpty) {
      _send(liveToolResponse(responses));
      _awaitingSince = _now();
    }
    notifyListeners();
  }

  int _displaySeq = 0;

  /// Tests: change the call's public state and tell the listeners.
  @visibleForTesting
  void debugUpdate(VoidCallback change) => _set(change);

  /// Tests: as if a tool had answered `action: open_screen`.
  @visibleForTesting
  void debugEmitAction(VoiceScreenAction a) => _actions.add(a);

  /// The player closed a card.
  void dismissDisplay(ToolDisplay d) => _set(() => displays = displays.where((x) => !identical(x, d)).toList());

  void toggleMute() {
    _set(() => muted = !muted);
    if (muted) _send(liveAudioStreamEnd());
  }

  Future<void> toggleSpeaker() async {
    _set(() => speaker = !speaker);
    _gate.speaker = speaker;
    _boost.earpiece = !speaker;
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
    final endedAt = _now();
    micLevel.value = 0;
    _endReconnectWait(false);
    _set(() {
      if (error != null) this.error = error;
      phase = VoiceCallPhase.ending;
      agentSpeaking = false;
      reconnecting = false;
      weakLink = false;
    });
    _stopRinging();
    _setupTimeout?.cancel();
    _tick?.cancel();
    _clock.clear();
    try {
      // A half-dead mobile socket may never finish its close handshake: never let it hold up /end.
      await _line?.close().timeout(const Duration(seconds: 2));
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
    // Talk time only: the seconds spent reconnecting are not the player's.
    final clientSeconds = startedAt == null ? 0 : math.min(maxSeconds, _talk(endedAt).inSeconds);
    _set(() {
      seconds = clientSeconds;
      phase = error != null && startedAt == null ? VoiceCallPhase.failed : VoiceCallPhase.ended;
    });
    if (identical(active.value, this)) active.value = null;
    unawaited(_actions.close());
    _pausedSince = null;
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
