import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:goal_master_admin/features/voice/live_protocol.dart';

// «كابتن أيوب على الخط», round 2 (owner's test call: the agent heard himself, «Ahlul», and stopped after one word):
// the adaptive echo gate, the link monitor (weak internet like WhatsApp) and the tool-call de-duplication.
// Pure Dart (no Flutter), unit-tested.

/// The second line of defence against the agent hearing himself, after the native echo canceller (iOS VoiceProcessingIO,
/// Android VOICE_COMMUNICATION + AcousticEchoCanceler). The canceller leaves a residual echo, much louder on the
/// loudspeaker; the old fixed 0.02 gate let it through and the boost then lifted it 4×, so Google heard Captain Ayoub's
/// own «أهلين» as the player and cut him off.
///
/// While his voice is audible, every mic frame is compared with the echo expected right now:
///   expected = max(running echo RMS, coupling × his current playback level)
/// learned from the frames that are echo (he talks, the player is quiet). A frame goes to Google only when it is
/// clearly the player: RMS > max([floor], [k] × expected), on two frames in a row (a click or a bump is not a voice);
/// the first of the two is held back and sent with the second, so no syllable is lost. Once open, a short [hangover]
/// keeps the words between syllables. Everything else becomes silence of the same length (comfort silence: the
/// stream stays continuous for Google's voice detection). While he is quiet every frame passes untouched.
///
/// Safety net: Google cuts him off within ~0.5 s of a real barge-in (`interrupted`); if the gate has been open for
/// [selfCorrectAfter] while he still plays, it was echo after all: the coupling jumps to what was measured and the
/// gate closes.
class AdaptiveEchoGate {
  AdaptiveEchoGate({bool speaker = false}) : _speaker = speaker {
    _reset();
  }

  static const hangover = Duration(milliseconds: 300);
  static const selfCorrectAfter = Duration(milliseconds: 1800);

  bool _speaker;
  double _echo = 0; // running RMS of the residual echo
  double _coupling = 0; // residual echo RMS / playback RMS
  Uint8List? _held; // a first loud frame, waiting for the next one to confirm it
  DateTime? _openSince;
  DateTime? _lastLoud;

  /// Loudspeaker (k ≈ 3, a high floor) or earpiece / headset (k = 2, a low floor).
  bool get speaker => _speaker;

  set speaker(bool on) {
    if (on == _speaker) return;
    _speaker = on;
    _reset(); // another route, another echo path: start from the cautious priors again
  }

  double get k => _speaker ? 3.0 : 2.0;

  /// Below this nothing passes while he talks (raw RMS, before any boost).
  double get floor => _speaker ? 0.035 : 0.014;

  double get echoEstimate => _echo;

  double get coupling => _coupling;

  /// True while frames are passing as the player's voice over the agent's.
  bool get open => _openSince != null;

  // Cautious priors: the canceller needs a second or two to converge at the start of each call, exactly when he
  // greets the player; the estimates then fall to the real residual within ~1 s.
  void _reset() {
    _echo = _speaker ? 0.012 : 0.004;
    _coupling = _speaker ? 0.3 : 0.08;
    _maxCoupling = _speaker ? 0.8 : 0.3;
    _held = null;
    _openSince = null;
    _lastLoud = null;
  }

  double _maxCoupling = 0.8;

  /// The threshold a frame must beat while he plays at [agentLevel] (his RMS of the last ~250 ms).
  double threshold(double agentLevel) => math.max(floor, k * math.max(_echo, _coupling * agentLevel));

  /// The frames to send for [frame]: none (held back), one, or two (the held frame + this one, a confirmed voice).
  List<Uint8List> process(Uint8List frame, {required bool agentAudible, required double agentLevel, required DateTime now}) {
    if (!agentAudible) {
      final held = _held;
      _held = null;
      _openSince = null;
      _lastLoud = null;
      return [if (held != null) held, frame];
    }
    final rms = pcm16Rms(frame);
    final loud = rms > threshold(agentLevel);
    if (_openSince != null) {
      if (loud) _lastLoud = now;
      if (now.difference(_openSince!) >= selfCorrectAfter) {
        // Open for this long and he still plays: Google did not take it as a barge-in, so it was his echo.
        if (agentLevel > 0.005) _coupling = math.min(_maxCoupling, math.max(_coupling, rms / agentLevel * 1.1));
        _echo = math.max(_echo, rms * 0.9);
        _openSince = null;
        _lastLoud = null;
        return [Uint8List(frame.length)];
      }
      if (loud || now.difference(_lastLoud ?? now) < hangover) return [frame];
      _openSince = null;
      _lastLoud = null;
      _learn(rms, agentLevel);
      return [Uint8List(frame.length)];
    }
    if (loud) {
      final held = _held;
      if (held == null) {
        _held = frame;
        return const [];
      }
      // Two loud frames in a row: that is the player. Both go out.
      _held = null;
      _openSince = now;
      _lastLoud = now;
      return [held, frame];
    }
    final held = _held;
    _held = null;
    _learn(rms, agentLevel);
    return [if (held != null) Uint8List(held.length), Uint8List(frame.length)];
  }

  /// A frame that is echo: the estimates follow it (up quickly, down slowly).
  void _learn(double rms, double agentLevel) {
    _echo += (rms - _echo) * (rms > _echo ? 0.25 : 0.06);
    if (agentLevel > 0.01) {
      final ratio = math.min(_maxCoupling, rms / agentLevel);
      _coupling += (ratio - _coupling) * (ratio > _coupling ? 0.15 : 0.06);
    }
  }
}

/// Weak internet during a call, like WhatsApp: «الإنترنت عندك ضعيف… نحاولوا نكمّلوا» while the line stalls, «رجع الخط ✅»
/// when it is back. The link counts as weak when, while we wait on Google (his turn is open, or we sent something he
/// must answer), nothing has arrived for [stallAfter] and his voice has run dry, or when his voice ran dry mid-turn
/// twice within [underrunWindow]. It is healthy again after [recoverAfter] of frames flowing with no new stall.
/// Hysteresis: one banner per stall, never more often than [minGap].
class LinkMonitor {
  LinkMonitor({
    this.stallAfter = const Duration(milliseconds: 2500),
    this.recoverAfter = const Duration(seconds: 3),
    this.underrunWindow = const Duration(seconds: 10),
    this.minGap = const Duration(seconds: 8),
    this.deadAfter = const Duration(seconds: 12),
  });

  final Duration stallAfter, recoverAfter, underrunWindow, minGap, deadAfter;

  DateTime? _lastFrame;
  DateTime? _weakSince;
  DateTime? _weakEndedAt;
  DateTime? _lastBadAt;
  final List<DateTime> _underruns = [];
  bool _weak = false;

  bool get weak => _weak;

  /// Any frame from Google.
  void serverFrame(DateTime now) => _lastFrame = now;

  /// His audio ran out in the middle of a turn (the network did not keep up).
  void underrun(DateTime now) {
    _underruns.add(now);
    _lastBadAt = now;
  }

  /// A new line (reconnected): the history no longer applies.
  void reset(DateTime now) {
    _lastFrame = now;
    _underruns.clear();
    _lastBadAt = null;
  }

  /// True when nothing came from Google for [deadAfter] while we were waiting on him: the socket is probably dead
  /// without having closed (a frozen mobile link), the call reconnects.
  bool dead(DateTime now, {required bool expecting}) =>
      expecting && _lastFrame != null && now.difference(_lastFrame!) >= deadAfter;

  /// Called on every tick. [expecting] = we are waiting on Google; [playing] = his queued voice is still playing (a
  /// stall the player cannot hear yet is not shown). Returns the change, if any.
  LinkChange update(DateTime now, {required bool expecting, required bool playing}) {
    _underruns.removeWhere((t) => now.difference(t) > underrunWindow);
    final stalled = expecting && !playing && _lastFrame != null && now.difference(_lastFrame!) >= stallAfter;
    if (stalled) _lastBadAt = now;
    final bad = stalled || _underruns.length >= 2;
    if (!_weak) {
      if (bad && (_weakEndedAt == null || now.difference(_weakEndedAt!) >= minGap)) {
        _weak = true;
        _weakSince = now;
        return LinkChange.becameWeak;
      }
      return LinkChange.none;
    }
    final flowing = _lastFrame != null && now.difference(_lastFrame!) < const Duration(seconds: 1);
    final calm = _lastBadAt == null || now.difference(_lastBadAt!) >= recoverAfter;
    if (!stalled && calm && (flowing || !expecting) && now.difference(_weakSince!) >= recoverAfter) {
      _weak = false;
      _weakEndedAt = now;
      _underruns.clear();
      return LinkChange.recovered;
    }
    return LinkChange.none;
  }
}

enum LinkChange { none, becameWeak, recovered }

/// The model re-issues the same tool call when it is interrupted (owner's call: the same lookup 4×). The same name +
/// arguments while the first is still pending, or within [window] of it finishing, reuse that result instead of running
/// again; above all, a booking is never made twice.
class ToolCallDeduper {
  ToolCallDeduper({this.window = const Duration(seconds: 3)});

  final Duration window;
  final Map<String, _ToolRun> _runs = {};

  /// How many calls were answered from another call's result.
  int reused = 0;

  static String keyOf(String name, Map<String, dynamic> args) => '$name|${jsonEncode(_canonical(args))}';

  static Object? _canonical(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: _canonical(v[k])};
    }
    if (v is List) return v.map(_canonical).toList();
    return v;
  }

  /// The result of [name]+[args]: the pending / just-finished one, or a new [start]. [clock] stamps the finish.
  Future<Map<String, dynamic>> run(String name, Map<String, dynamic> args, DateTime Function() clock, Future<Map<String, dynamic>> Function() start) {
    final now = clock();
    _runs.removeWhere((_, r) => r.doneAt != null && now.difference(r.doneAt!) > window);
    final key = keyOf(name, args);
    final hit = _runs[key];
    if (hit != null) {
      reused++;
      return hit.future;
    }
    final run = _ToolRun(start());
    _runs[key] = run;
    unawaited(run.future.then<void>((_) {
      run.doneAt = clock();
    }, onError: (Object _) {
      _runs.remove(key);
    }));
    return run.future;
  }
}

class _ToolRun {
  _ToolRun(this.future);

  final Future<Map<String, dynamic>> future;
  DateTime? doneAt;
}
