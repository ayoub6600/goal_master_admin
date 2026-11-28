import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/voice_backend.dart';
import 'package:goal_master_admin/features/voice/voice_call_controller.dart';
import 'package:goal_master_admin/features/voice/voice_call_screen.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';

/// «كابتن أيوب يتصل»: a ring Captain Ayoub placed (before a match, or to a venue manager about a pay-on-arrival
/// booking). Shown from the push (`type: voice_call`) when the app is open, from a tap on the notification, or found
/// on app open / resume (`GET voice/calls/incoming`) when the push was lost. Ported from Otlob's TeamCallRinger.
class VoiceRinger {
  static GlobalKey<NavigatorState>? _navigatorKey;
  static VoiceCallBackend Function()? _backend;
  static String? Function()? _avatarUrl;
  static bool Function()? _ready;
  static String? _showing;
  static DateTime? _lastCheck;

  /// Wired once at app start.
  /// [ready]: false while the app is still on its splash / login (a ring pushed there would be swept away).
  static void configure(
      {required GlobalKey<NavigatorState> navigatorKey,
      required VoiceCallBackend Function() backend,
      String? Function()? avatarUrl,
      bool Function()? ready}) {
    _navigatorKey = navigatorKey;
    _backend = backend;
    _avatarUrl = avatarUrl;
    _ready = ready;
  }

  static bool get _canShow => _navigatorKey?.currentState != null && (_ready?.call() ?? true);

  /// Waits (up to [max]) for the app to be past its start screens; false if it never was.
  static Future<bool> _whenReady({Duration max = const Duration(seconds: 10)}) async {
    final until = DateTime.now().add(max);
    while (!_canShow) {
      if (DateTime.now().isAfter(until)) return false;
      await Future.delayed(const Duration(milliseconds: 400));
    }
    return true;
  }

  static bool get isShowing => _showing != null;

  /// From a push's data map; true when it was a voice call (shown or not).
  static bool handlePush(Map<String, dynamic> data) {
    if (data['type']?.toString() != IncomingVoiceCall.pushType) return false;
    final call = IncomingVoiceCall.fromPush(data);
    if (call != null && !call.expired) {
      unawaited(show(call));
    } else {
      unawaited(checkIncoming(force: true));
    }
    return true;
  }

  static Future<void> show(IncomingVoiceCall call) async {
    if (!_canShow && !await _whenReady()) return;
    final nav = _navigatorKey?.currentState;
    final backend = _backend;
    if (nav == null || backend == null || call.expired || _showing == call.callId) return;
    final active = VoiceCallController.active.value;
    if (active != null && active.isOn) return; // already on a call
    _showing = call.callId;
    await nav
        .push(MaterialPageRoute<void>(
          fullscreenDialog: true,
          settings: const RouteSettings(name: IncomingVoiceCallScreen.routeName),
          builder: (_) => IncomingVoiceCallScreen(call: call, backend: backend(), avatarUrl: call.avatarUrl ?? _avatarUrl?.call()),
        ))
        .whenComplete(() => _showing = null);
  }

  /// At most every 30 s (app open / resume), unless [force]d by a push that could not be read.
  static Future<void> checkIncoming({bool force = false}) async {
    final backend = _backend;
    if (backend == null || _showing != null) return;
    if (!_canShow && !await _whenReady()) return;
    final now = DateTime.now();
    if (!force && _lastCheck != null && now.difference(_lastCheck!) < const Duration(seconds: 30)) return;
    _lastCheck = now;
    try {
      final calls = (await backend().incoming()).where((c) => !c.expired).toList();
      if (calls.isNotEmpty) await show(calls.first);
    } catch (e) {
      if (kDebugMode) debugPrint('[voice] incoming check failed: $e');
    }
  }
}

class IncomingVoiceCallScreen extends StatefulWidget {
  const IncomingVoiceCallScreen({super.key, required this.call, required this.backend, this.avatarUrl});

  static const routeName = '/voice-incoming';

  final IncomingVoiceCall call;
  final VoiceCallBackend backend;
  final String? avatarUrl;

  @override
  State<IncomingVoiceCallScreen> createState() => _IncomingVoiceCallScreenState();
}

class _IncomingVoiceCallScreenState extends State<IncomingVoiceCallScreen> with SingleTickerProviderStateMixin {
  final AudioPlayer _player = AudioPlayer();
  late final AnimationController _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat();
  Timer? _timeout;
  Timer? _buzz;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    VoiceScreenVisibility.open.value++;
    unawaited(_ring());
    _buzz = Timer.periodic(const Duration(milliseconds: 1500), (_) => HapticFeedback.heavyImpact());
    final left = widget.call.expiresAt?.difference(DateTime.now()) ?? const Duration(seconds: 45);
    _timeout = Timer(left.isNegative ? Duration.zero : left, () => _decline(timeout: true));
  }

  /// The ring is generated (no asset): written once to the temp folder, looped by the player.
  Future<void> _ring() async {
    try {
      final file = File('${Directory.systemTemp.path}/goal_master_voice_ring.wav');
      if (!await file.exists()) await file.writeAsBytes(incomingRingWav(), flush: true);
      await _player.setReleaseMode(ReleaseMode.loop);
      await _player.play(DeviceFileSource(file.path));
    } catch (e) {
      if (kDebugMode) debugPrint('[voice] ring sound failed: $e');
    }
  }

  Future<void> _stopRing() async {
    _timeout?.cancel();
    _buzz?.cancel();
    try {
      await _player.stop();
    } catch (_) {}
  }

  Future<void> _decline({bool timeout = false}) async {
    if (_done) return;
    _done = true;
    await _stopRing();
    unawaited(widget.backend.decline(widget.call.callId, timeout: timeout));
    if (mounted) Navigator.of(context).maybePop();
  }

  Future<void> _answer() async {
    if (_done) return;
    _done = true;
    await _stopRing();
    if (!mounted) return;
    final c = VoiceCallController.begin(
      VoiceCallRequest(incomingCallId: widget.call.callId, name: widget.call.title, avatarUrl: widget.avatarUrl),
      backend: widget.backend,
    );
    unawaited(openVoiceCallScreen(Navigator.of(context), c, replace: true));
  }

  @override
  void dispose() {
    VoiceScreenVisibility.open.value--;
    _timeout?.cancel();
    _buzz?.cancel();
    _shake.dispose();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.call;
    return PopScope(
      canPop: false,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: VoiceCallColors.bottom,
          body: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [VoiceCallColors.top, VoiceCallColors.bottom]),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                child: Column(children: [
                  const Text('مكالمة واردة 📞', style: TextStyle(color: Colors.white70, fontSize: 15)),
                  const Spacer(),
                  AnimatedBuilder(
                    animation: _shake,
                    builder: (_, child) {
                      final v = _shake.value;
                      final wobble = v < .3 ? (v * 10).remainder(1) - .5 : 0.0;
                      return Transform.rotate(angle: wobble * .08, child: child);
                    },
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [VoiceCallColors.accent, VoiceCallColors.gold])),
                      child: VoiceAvatar(url: widget.avatarUrl, size: 124),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(c.title, style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Text(c.subtitle, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 16, height: 1.4)),
                  const SizedBox(height: 8),
                  const Text('مساعد ذكي · Goal Master', style: TextStyle(color: Colors.white38, fontSize: 12)),
                  const Spacer(flex: 2),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    VoiceRoundButton(icon: Icons.call_end_rounded, label: 'رفض', color: VoiceCallColors.hangUp, big: true, onTap: () => _decline()),
                    VoiceRoundButton(icon: Icons.call_rounded, label: 'رد', color: VoiceCallColors.answer, big: true, onTap: _answer),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
