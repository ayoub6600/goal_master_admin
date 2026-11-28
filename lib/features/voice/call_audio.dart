import 'dart:async';

import 'package:flutter/services.dart';

/// The live call's audio, native on both platforms (ios/Runner/CallAudio.swift, android CallAudio.kt), the same
/// design as Otlob's «فريق أطلب» and FaceCar:
/// - ONE voice-processing unit records the mic (16 kHz mono PCM16, echo cancellation + noise suppression) and plays
///   Captain Ayoub (24 kHz mono PCM16), so the echo canceller hears exactly what is played and the player can
///   interrupt by just speaking, even on the loudspeaker;
/// - iOS: AVAudioSession playAndRecord / voiceChat (+ Bluetooth), kept alive in the background (UIBackgroundModes audio);
/// - Android: MODE_IN_COMMUNICATION + a microphone foreground service with an ongoing notification during the call.
class CallAudio {
  static const _methods = MethodChannel('goal_master/call_audio');
  static const _events = EventChannel('goal_master/call_audio/events');

  static Stream<dynamic>? _stream;

  /// Mic frames (Uint8List PCM16 16 kHz) and native notices (Map: {type: interrupted|resumed|route|error}).
  static Stream<dynamic> get events => _stream ??= _events.receiveBroadcastStream();

  static Future<void> start({required bool speaker, required String notificationTitle, required String notificationText}) =>
      _methods.invokeMethod('start', {'speaker': speaker, 'title': notificationTitle, 'text': notificationText});

  /// Queue the assistant's audio (PCM16 little-endian, 24 kHz mono).
  static Future<void> play(Uint8List pcm24k) => _methods.invokeMethod('play', {'bytes': pcm24k});

  /// Drop everything queued and stop the voice now (the player interrupted).
  static Future<void> flush() => _methods.invokeMethod('flush');

  /// Loops [pcm24k] (one ring + its pause) until [stopRing], in the SAME output as the voice; survives the engine
  /// restarting on a route change. False where the platform has no ring loop (then the rings are played one by one).
  static Future<bool> startRing(Uint8List pcm24k) async {
    try {
      await _methods.invokeMethod('startRing', {'bytes': pcm24k});
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopRing() async {
    try {
      await _methods.invokeMethod('stopRing');
    } catch (_) {
      // no ring loop on this platform / audio already stopped
    }
  }

  static Future<void> setSpeaker(bool on) => _methods.invokeMethod('setSpeaker', {'on': on});

  static Future<void> stop() async {
    try {
      await _methods.invokeMethod('stop');
    } catch (_) {}
  }
}

/// The call's audio behind a seam (the controller is unit-tested with a fake one).
abstract class CallAudioPort {
  Stream<dynamic> get events;
  Future<void> start({required bool speaker, required String title, required String text});
  Future<void> play(Uint8List pcm24k);
  Future<void> flush();
  Future<bool> startRing(Uint8List pcm24k);
  Future<void> stopRing();
  Future<void> setSpeaker(bool on);
  Future<void> stop();
}

class NativeCallAudio implements CallAudioPort {
  const NativeCallAudio();

  @override
  Stream<dynamic> get events => CallAudio.events;

  @override
  Future<void> start({required bool speaker, required String title, required String text}) =>
      CallAudio.start(speaker: speaker, notificationTitle: title, notificationText: text);

  @override
  Future<void> play(Uint8List pcm24k) => CallAudio.play(pcm24k);

  @override
  Future<void> flush() => CallAudio.flush();

  @override
  Future<bool> startRing(Uint8List pcm24k) => CallAudio.startRing(pcm24k);

  @override
  Future<void> stopRing() => CallAudio.stopRing();

  @override
  Future<void> setSpeaker(bool on) => CallAudio.setSpeaker(on);

  @override
  Future<void> stop() => CallAudio.stop();
}
