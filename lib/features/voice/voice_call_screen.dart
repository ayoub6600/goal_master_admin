import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/voice_call_controller.dart';
import 'package:goal_master_admin/features/voice/voice_models.dart';

/// The pitch at night: the call screen's colours (own palette, so it reads the same in both apps).
class VoiceCallColors {
  static const top = Color(0xFF0F3D22);
  static const bottom = Color(0xFF061A10);
  static const accent = Color(0xFF5BD16A);
  static const gold = Color(0xFFFFD166);
  static const hangUp = Color(0xFFE53935);
  static const answer = Color(0xFF2BB673);
}

/// How many voice screens (call / ring) are open: an app hides its floating overlays over them.
class VoiceScreenVisibility {
  static final ValueNotifier<int> open = ValueNotifier(0);
}

/// Pushes the call screen for [call] (the call itself is already running in [VoiceCallController.active]).
Future<void> openVoiceCallScreen(NavigatorState navigator, VoiceCallController call, {bool replace = false}) {
  final route = MaterialPageRoute<void>(
    fullscreenDialog: true,
    settings: const RouteSettings(name: VoiceCallScreen.routeName),
    builder: (_) => VoiceCallScreen(call: call),
  );
  return replace ? navigator.pushReplacement(route) : navigator.push(route);
}

/// «كابتن أيوب على الخط»: avatar, timer, remaining time, cost line, live captions, mute / speaker / hang up.
class VoiceCallScreen extends StatefulWidget {
  const VoiceCallScreen({super.key, required this.call});

  static const routeName = '/voice-call';

  final VoiceCallController call;

  @override
  State<VoiceCallScreen> createState() => _VoiceCallScreenState();
}

class _VoiceCallScreenState extends State<VoiceCallScreen> with SingleTickerProviderStateMixin {
  VoiceCallController get c => widget.call;
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();
  bool _popped = false;
  bool _closeScheduled = false;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChange);
    VoiceScreenVisibility.open.value++;
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    // A normal end closes the screen after a short «انتهت المكالمة» (with the charge); a failure stays until closed.
    if (c.phase == VoiceCallPhase.ended && c.error == null && !_closeScheduled) {
      _closeScheduled = true;
      Future.delayed(const Duration(milliseconds: 2600), _pop);
    }
  }

  void _pop() {
    if (_popped || !mounted) return;
    _popped = true;
    Navigator.of(context).maybePop();
  }

  @override
  void dispose() {
    c.removeListener(_onChange);
    VoiceScreenVisibility.open.value--;
    _pulse.dispose();
    super.dispose();
  }

  static String fmt(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  String _status() {
    switch (c.phase) {
      case VoiceCallPhase.connecting:
        return 'جاري الاتصال…';
      case VoiceCallPhase.ringing:
        return 'يرن…';
      case VoiceCallPhase.live:
        return fmt(c.seconds);
      case VoiceCallPhase.ending:
      case VoiceCallPhase.ended:
        return c.unavailable ? 'مش متاح' : 'انتهت المكالمة';
      case VoiceCallPhase.failed:
        return 'ما تمّتش المكالمة';
    }
  }

  /// Under the timer: the free minute, then the price, then the last seconds of the line.
  String? _hint() {
    if (c.phase == VoiceCallPhase.live) {
      final left = c.secondsLeft;
      if (left <= 60) return 'باقي $left ثانية على نهاية المكالمة';
      if (c.pricePerMinute > 0) {
        if (c.freeSeconds > 0 && c.seconds < c.freeSeconds) return '🎁 مجاني لحد ${fmt(c.freeSeconds)} · بعدها ${voiceMoney(c.pricePerMinute)} د.ل/دقيقة';
        return '${voiceMoney(c.pricePerMinute)} د.ل/دقيقة · باقي ${fmt(left)}';
      }
      return 'باقي ${fmt(left)}';
    }
    if (c.isOver && c.error == null) {
      final r = c.endResult;
      if (r == null) return c.seconds > 0 ? 'مدة المكالمة ${fmt(c.seconds)}' : null;
      if (r.charged > 0) return 'تم خصم ${voiceMoney(r.charged)} د.ل من محفظتك';
      return c.pricePerMinute > 0 ? 'المكالمة كانت مجانية 🎁' : 'مدة المكالمة ${fmt(r.seconds)}';
    }
    if (!c.isOver && c.pricePerMinute > 0) return voiceCostLine(c.freeSeconds, c.pricePerMinute);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final hint = _hint();
    return PopScope(
      // While the line is open, back does nothing: the call ends only with the red button (or from Captain Ayoub).
      canPop: !c.isOn,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: VoiceCallColors.bottom,
          body: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [VoiceCallColors.top, VoiceCallColors.bottom]),
            ),
            child: Stack(children: [
              const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _PitchLines()))),
              SafeArea(
                child: Column(children: [
                  const SizedBox(height: 28),
                  ExcludeSemantics(
                    child: AnimatedBuilder(
                      animation: _pulse,
                      builder: (_, __) => _PulsingAvatar(
                        url: c.request.avatarUrl,
                        speaking: c.agentSpeaking,
                        ringing: c.phase == VoiceCallPhase.ringing || c.phase == VoiceCallPhase.connecting,
                        t: _pulse.value,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(c.request.name, style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  const Text('مساعدك الذكي في Goal Master ⚽', style: TextStyle(color: Colors.white60, fontSize: 13)),
                  const SizedBox(height: 14),
                  Semantics(
                    liveRegion: c.phase != VoiceCallPhase.live,
                    child: Text(_status(),
                        style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
                  ),
                  const SizedBox(height: 6),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: hint == null
                        ? const SizedBox(height: 18)
                        : Text(hint,
                            key: ValueKey(hint),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: c.phase == VoiceCallPhase.live && c.secondsLeft <= 60 ? VoiceCallColors.gold : Colors.white70, fontSize: 13)),
                  ),
                  const SizedBox(height: 12),
                  Expanded(child: _Captions(lines: c.captions)),
                  if (c.error != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                      child: Text(c.error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFFFC7A8), fontSize: 15, height: 1.4)),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 6, 28, 26),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                      VoiceRoundButton(
                        icon: c.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                        label: c.muted ? 'إلغاء الكتم' : 'كتم',
                        active: c.muted,
                        onTap: c.isOver ? null : c.toggleMute,
                      ),
                      VoiceRoundButton(
                        icon: c.isOver ? Icons.close_rounded : Icons.call_end_rounded,
                        label: c.isOver ? 'إغلاق' : 'إنهاء',
                        color: c.isOver ? Colors.white24 : VoiceCallColors.hangUp,
                        big: true,
                        onTap: c.isOver ? _pop : (c.phase == VoiceCallPhase.ending ? null : c.hangUp),
                      ),
                      VoiceRoundButton(
                        icon: c.speaker ? Icons.volume_up_rounded : Icons.phone_in_talk_rounded,
                        label: 'السماعة',
                        active: c.speaker,
                        onTap: c.isOver ? null : c.toggleSpeaker,
                      ),
                    ]),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Captions extends StatelessWidget {
  const _Captions({required this.lines});

  final List<CaptionLine> lines;

  @override
  Widget build(BuildContext context) {
    final shown = lines.reversed.take(4).toList();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: ListView(
        reverse: true,
        children: [
          for (var i = 0; i < shown.length; i++)
            AnimatedOpacity(
              opacity: i == 0 ? 1 : (i == 1 ? .75 : .5),
              duration: const Duration(milliseconds: 200),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  shown[i].role == 'user' ? '«${shown[i].text.trim()}»' : shown[i].text.trim(),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: shown[i].role == 'user' ? Colors.white60 : Colors.white,
                    fontSize: shown[i].role == 'user' ? 14 : 17,
                    height: 1.4,
                    fontWeight: shown[i].role == 'user' ? FontWeight.w400 : FontWeight.w500,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Captain Ayoub's face in rings that breathe while he talks (and ripple while it rings).
class _PulsingAvatar extends StatelessWidget {
  const _PulsingAvatar({required this.url, required this.speaking, required this.ringing, required this.t});

  final String? url;
  final bool speaking;
  final bool ringing;
  final double t;

  @override
  Widget build(BuildContext context) {
    const size = 136.0;
    return SizedBox(
      width: size + 90,
      height: size + 90,
      child: Stack(alignment: Alignment.center, children: [
        if (speaking || ringing)
          for (var k = 0; k < 2; k++)
            Builder(builder: (_) {
              final p = (t + k / 2) % 1;
              final scale = 1 + p * (speaking ? .55 : .4);
              return Container(
                width: size * scale,
                height: size * scale,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: VoiceCallColors.accent.withValues(alpha: (1 - p) * (speaking ? .55 : .3)), width: 3),
                ),
              );
            }),
        AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          padding: EdgeInsets.all(speaking ? 5 + 3 * math.sin(t * math.pi * 2).abs() : 4),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const LinearGradient(colors: [VoiceCallColors.accent, VoiceCallColors.gold]),
            boxShadow: [BoxShadow(color: VoiceCallColors.accent.withValues(alpha: speaking ? .45 : .2), blurRadius: speaking ? 30 : 16)],
          ),
          child: VoiceAvatar(url: url, size: size),
        ),
      ]),
    );
  }
}

class VoiceAvatar extends StatelessWidget {
  const VoiceAvatar({super.key, required this.url, required this.size});

  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: size,
      height: size,
      color: const Color(0xFF1C5A33),
      child: Icon(Icons.sports_soccer_rounded, color: Colors.white, size: size * .5),
    );
    return ClipOval(
      child: url == null || url!.isEmpty
          ? fallback
          : CachedNetworkImage(
              imageUrl: url!,
              width: size,
              height: size,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              memCacheWidth: (size * 3).round(),
              fadeInDuration: Duration.zero,
              placeholder: (_, __) => fallback,
              errorWidget: (_, __, ___) => fallback,
            ),
    );
  }
}

class VoiceRoundButton extends StatelessWidget {
  const VoiceRoundButton({super.key, required this.icon, required this.label, this.onTap, this.active = false, this.color, this.big = false});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;
  final Color? color;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final size = big ? 76.0 : 62.0;
    final bg = color ?? (active ? Colors.white : Colors.white.withValues(alpha: .14));
    final fg = color != null ? Colors.white : (active ? VoiceCallColors.bottom : Colors.white);
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      child: ExcludeSemantics(
        child: Opacity(
          opacity: onTap == null ? .45 : 1,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Material(
              color: bg,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: SizedBox(width: size, height: size, child: Icon(icon, color: fg, size: big ? 34 : 26)),
              ),
            ),
            const SizedBox(height: 6),
            Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

/// Faint pitch markings behind the call (centre circle + halfway line).
class _PitchLines extends CustomPainter {
  const _PitchLines();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: .05)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final mid = size.height * .3;
    canvas.drawLine(Offset(0, mid), Offset(size.width, mid), p);
    canvas.drawCircle(Offset(size.width / 2, mid), size.width * .32, p);
    canvas.drawCircle(Offset(size.width / 2, mid), 4, p..style = PaintingStyle.fill);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
