import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/voice_call_bubble.dart';
import 'package:goal_master_admin/features/voice/voice_call_cards.dart';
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

/// Pushes the call screen for [call] (the call itself is already running in [VoiceCallController.active], so
/// leaving the screen never ends it: the call shrinks to [VoiceBubbleHost]'s bubble).
Future<void> openVoiceCallScreen(NavigatorState navigator, VoiceCallController call, {bool replace = false}) {
  final route = MaterialPageRoute<void>(
    fullscreenDialog: true,
    settings: const RouteSettings(name: VoiceCallScreen.routeName),
    builder: (_) => VoiceCallScreen(call: call),
  );
  VoiceCallUi.attach(route);
  final shown = replace ? navigator.pushReplacement(route) : navigator.push(route);
  return shown.whenComplete(() => VoiceCallUi.detach(route));
}

/// «كابتن أيوب على الخط»: avatar ring that follows his voice, timer, cost line, live captions, the tools' cards, the
/// player's mic meter, mute / speaker / hang up, and the link banners (weak internet, reconnecting).
class VoiceCallScreen extends StatefulWidget {
  const VoiceCallScreen({super.key, required this.call});

  static const routeName = '/voice-call';

  final VoiceCallController call;

  @override
  State<VoiceCallScreen> createState() => _VoiceCallScreenState();
}

class _VoiceCallScreenState extends State<VoiceCallScreen> {
  VoiceCallController get c => widget.call;
  bool _popped = false;
  bool _closeScheduled = false;
  double _pull = 0; // the swipe down that shrinks the call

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
    super.dispose();
  }

  /// «تصغير» / a swipe down / back: the call goes on in the bubble over the app.
  void _minimize() {
    if (_popped || !mounted) return;
    if (!VoiceCallUi.minimize()) Navigator.of(context).maybePop();
  }

  static String fmt(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  String _status() {
    switch (c.phase) {
      case VoiceCallPhase.connecting:
        return 'جاري الاتصال…';
      case VoiceCallPhase.ringing:
        return 'يرن…';
      case VoiceCallPhase.live:
        return c.reconnecting ? VoiceCallTexts.reconnecting : fmt(c.seconds);
      case VoiceCallPhase.ending:
      case VoiceCallPhase.ended:
        return c.unavailable ? 'مش متاح' : 'انتهت المكالمة';
      case VoiceCallPhase.failed:
        return 'ما تمّتش المكالمة';
    }
  }

  /// Under the timer: today's free seconds left, then the price, then the last seconds of the line.
  String? _hint() {
    if (c.phase == VoiceCallPhase.live) {
      final left = c.secondsLeft;
      if (left <= 60) return 'باقي $left ثانية على نهاية المكالمة';
      if (c.pricePerMinute > 0) {
        final free = c.freeSeconds - c.seconds;
        if (free > 0) return '🎁 باقي لك اليوم $free ث مجانًا';
        return '${voicePriceLine(c.pricePerMinute)} · باقي ${fmt(left)}';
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
    VoiceCallUi.markSeen(c);
    final hint = _hint();
    final calm = MediaQuery.of(context).disableAnimations;
    final cards = c.displays.isNotEmpty;
    final d = calm ? Duration.zero : const Duration(milliseconds: 320);
    final screen = MediaQuery.of(context).size;
    // Landscape on a phone: the call on one side, the captions / cards on the other.
    final wide = screen.width > screen.height && screen.height < 560;
    final compactHeight = screen.height < 700;
    final small = cards || compactHeight || wide;

    final header = <Widget>[
      ExcludeSemantics(
        child: VoiceLevelAvatar(
          call: c,
          size: wide ? 62 : (small ? 78 : 132),
          ringing: c.phase == VoiceCallPhase.ringing || c.phase == VoiceCallPhase.connecting || c.reconnecting,
        ),
      ),
      SizedBox(height: small ? 4 : 12),
      AnimatedDefaultTextStyle(
        duration: d,
        style: TextStyle(color: Colors.white, fontSize: small ? 20 : 30, fontWeight: FontWeight.w800, letterSpacing: .3, height: 1.15),
        child: Text(c.request.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      if (!small) ...[
        const SizedBox(height: 4),
        const Text('مساعدك الذكي في Goal Master ⚽', style: TextStyle(color: Colors.white60, fontSize: 13, letterSpacing: .2)),
      ],
      SizedBox(height: small ? 4 : 12),
      Semantics(
        liveRegion: c.phase != VoiceCallPhase.live || c.reconnecting,
        child: AnimatedSwitcher(
          duration: d,
          child: Text(_status(),
              key: ValueKey(c.reconnecting ? 'r' : c.phase.name),
              style: TextStyle(
                  color: c.reconnecting ? VoiceCallColors.gold : Colors.white,
                  fontSize: small ? 17 : 21,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      ),
      const SizedBox(height: 4),
      AnimatedSwitcher(
        duration: d,
        child: hint == null
            ? const SizedBox(height: 18)
            : Padding(
                key: ValueKey(hint),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(hint,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: c.phase == VoiceCallPhase.live && c.secondsLeft <= 60 ? VoiceCallColors.gold : Colors.white70, fontSize: 13)),
              ),
      ),
    ];

    final content = AnimatedSwitcher(
      duration: d,
      child: cards
          ? Column(key: const ValueKey('cards'), children: [
              Expanded(child: VoiceDisplayDeck(displays: c.displays, onDismiss: c.dismissDisplay)),
              if (c.captions.isNotEmpty) _LastCaption(line: c.captions.last),
            ])
          : _Captions(key: const ValueKey('captions'), lines: c.captions),
    );

    final notes = <Widget>[
      if (cards && !c.speaker && c.isOn) _SpeakerHint(onTap: c.toggleSpeaker),
      if (c.error != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
          child: Text(c.error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFFFC7A8), fontSize: 15, height: 1.4)),
        ),
    ];

    final controls = <Widget>[
      if (c.phase == VoiceCallPhase.live && !c.reconnecting) _MicMeter(level: c.micLevel, muted: c.muted),
      Padding(
        padding: EdgeInsets.fromLTRB(wide ? 8 : 28, 6, wide ? 8 : 28, compactHeight ? 12 : 24),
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
            big: !wide,
            onTap: c.isOver ? _pop : (c.phase == VoiceCallPhase.ending ? null : c.hangUp),
          ),
          VoiceRoundButton(
            icon: c.speaker ? Icons.volume_up_rounded : Icons.phone_in_talk_rounded,
            label: c.speaker ? 'السماعة' : 'سماعة الأذن',
            active: c.speaker,
            onTap: c.isOver ? null : c.toggleSpeaker,
          ),
        ]),
      ),
    ];

    final Widget body = wide
        ? Row(children: [
            SizedBox(
              width: math.min(340, screen.width * .42),
              child: SingleChildScrollView(child: Column(children: [const SizedBox(height: 6), ...header, ...controls])),
            ),
            Expanded(
              child: Column(children: [
                _LinkBanner(call: c),
                const SizedBox(height: 8),
                Expanded(child: content),
                ...notes,
                const SizedBox(height: 8),
              ]),
            ),
          ])
        : Column(children: [
            _LinkBanner(call: c),
            AnimatedContainer(duration: d, curve: Curves.easeOutCubic, height: small ? 4 : 20),
            ...header,
            SizedBox(height: small ? 8 : 12),
            Expanded(child: content),
            ...notes,
            ...controls,
          ]);

    // Back (or the swipe) while the line is open shrinks the call to its bubble; it ends only with the red button.
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: VoiceCallColors.bottom,
        body: Stack(children: [
          const Positioned.fill(child: IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _StadiumBackdrop())))),
          SafeArea(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragStart: c.isOn ? (_) => _pull = 0 : null,
              onVerticalDragUpdate: c.isOn ? (d) => _pull += d.delta.dy : null,
              onVerticalDragEnd: c.isOn
                  ? (d) {
                      if (_pull > 90 || (d.primaryVelocity ?? 0) > 700) _minimize();
                      _pull = 0;
                    }
                  : null,
              child: body,
            ),
          ),
          if (c.isOn)
            SafeArea(
              child: Align(
                alignment: AlignmentDirectional.topStart,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Semantics(
                    button: true,
                    label: 'تصغير المكالمة',
                    child: Material(
                      color: Colors.white.withValues(alpha: .12),
                      shape: const StadiumBorder(),
                      child: InkWell(
                        key: const ValueKey('voice-minimize'),
                        customBorder: const StadiumBorder(),
                        onTap: _minimize,
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          child: ExcludeSemantics(
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white, size: 22),
                              SizedBox(width: 2),
                              Text('تصغير', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                            ]),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// «الإنترنت عندك ضعيف…» / «جاري إعادة الاتصال…» / «رجع الخط ✅», calm and at the top, one at a time.
class _LinkBanner extends StatelessWidget {
  const _LinkBanner({required this.call});

  final VoiceCallController call;

  @override
  Widget build(BuildContext context) {
    final (String? text, Color color, IconData icon) = call.reconnecting
        ? (VoiceCallTexts.reconnecting, VoiceCallColors.gold, Icons.sync_rounded)
        : call.weakLink
            ? (VoiceCallTexts.weakLink, VoiceCallColors.gold, Icons.network_check_rounded)
            : call.linkBack
                ? (VoiceCallTexts.linkBack, VoiceCallColors.accent, Icons.wifi_rounded)
                : (null, Colors.transparent, Icons.wifi_rounded);
    return AnimatedSize(
      duration: MediaQuery.of(context).disableAnimations ? Duration.zero : const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      child: text == null
          ? const SizedBox(width: double.infinity)
          : Semantics(
              liveRegion: true,
              child: Container(
                margin: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .14),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: color.withValues(alpha: .45)),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, color: color, size: 17),
                  const SizedBox(width: 8),
                  Flexible(child: Text(text, style: TextStyle(color: color, fontSize: 13.5, fontWeight: FontWeight.w700))),
                ]),
              ),
            ),
    );
  }
}

/// «شغّل السماعة باش تشوف وتسمع مع بعض»: cards are on screen but the phone is at the ear.
class _SpeakerHint extends StatelessWidget {
  const _SpeakerHint({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: Colors.white.withValues(alpha: .12),
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.volume_up_rounded, color: Colors.white, size: 16),
              SizedBox(width: 6),
              Flexible(
                child: Text(VoiceCallTexts.speakerForCards,
                    maxLines: 2, textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The player's voice as Captain Ayoub gets it: seven bars that rise with it (0 when muted or gated as echo).
class _MicMeter extends StatelessWidget {
  const _MicMeter({required this.level, required this.muted});

  final ValueListenable<double> level;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: ValueListenableBuilder<double>(
          valueListenable: level,
          builder: (_, v, __) {
            final heard = !muted && v > .12;
            return Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(muted ? Icons.mic_off_rounded : Icons.mic_rounded, size: 14, color: heard ? VoiceCallColors.accent : Colors.white38),
              const SizedBox(width: 6),
              for (var i = 0; i < 7; i++)
                Builder(builder: (_) {
                  final on = !muted && v * 7 > i + .3;
                  final h = 5.0 + (i < 4 ? i : 6 - i) * 3.0;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 90),
                    margin: const EdgeInsets.symmetric(horizontal: 1.5),
                    width: 4,
                    height: on ? h + 2 : h,
                    decoration: BoxDecoration(color: on ? VoiceCallColors.accent : Colors.white24, borderRadius: BorderRadius.circular(2)),
                  );
                }),
              const SizedBox(width: 6),
              Text(muted ? 'مكتوم' : (heard ? 'نسمع فيك' : 'المايك'),
                  style: TextStyle(color: heard ? VoiceCallColors.accent : Colors.white38, fontSize: 11.5, fontWeight: FontWeight.w600)),
            ]);
          },
        ),
      ),
    );
  }
}

class _LastCaption extends StatelessWidget {
  const _LastCaption({required this.line});

  final CaptionLine line;

  @override
  Widget build(BuildContext context) {
    final text = line.text.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 0),
      child: Text(
        line.role == 'user' ? '«$text»' : text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(color: line.role == 'user' ? Colors.white60 : Colors.white, fontSize: 14, height: 1.35),
      ),
    );
  }
}

class _Captions extends StatelessWidget {
  const _Captions({super.key, required this.lines});

  final List<CaptionLine> lines;

  @override
  Widget build(BuildContext context) {
    final shown = lines.reversed.take(4).toList();
    return ShaderMask(
      // The older lines fade out at the top instead of being cut.
      shaderCallback: (r) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white, Colors.white],
        stops: [0, .25, 1],
      ).createShader(r),
      blendMode: BlendMode.dstIn,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: ListView(
          reverse: true,
          children: [
            for (var i = 0; i < shown.length; i++)
              AnimatedOpacity(
                opacity: i == 0 ? 1 : (i == 1 ? .75 : .5),
                duration: const Duration(milliseconds: 200),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Text(
                    shown[i].role == 'user' ? '«${shown[i].text.trim()}»' : shown[i].text.trim(),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: shown[i].role == 'user' ? Colors.white60 : Colors.white,
                      fontSize: shown[i].role == 'user' ? 14 : 17.5,
                      height: 1.45,
                      fontWeight: shown[i].role == 'user' ? FontWeight.w400 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Captain Ayoub's face in a ring that follows his voice: 56 soft bars around him grow with the level he is speaking
/// at (read from the playback clock every frame, smoothed), a glow breathes with it, and ripples go out while it
/// rings or reconnects. One ticker and one CustomPaint: light. With reduced motion the ring only brightens.
class VoiceLevelAvatar extends StatefulWidget {
  const VoiceLevelAvatar({super.key, required this.call, required this.size, required this.ringing});

  final VoiceCallController call;
  final double size;
  final bool ringing;

  @override
  State<VoiceLevelAvatar> createState() => _VoiceLevelAvatarState();
}

class _VoiceLevelAvatarState extends State<VoiceLevelAvatar> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _level = ValueNotifier<double>(0);
  final _phase = ValueNotifier<double>(0);
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick)..start();
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    final target = widget.call.agentSpeaking ? widget.call.agentLevel() : 0.0;
    final k = target > _level.value ? .35 : .12; // quick up, gentle down
    _level.value += (target - _level.value) * k;
    _phase.value = (_phase.value + dt * (widget.ringing ? .7 : .25)) % 1;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _level.dispose();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final calm = MediaQuery.of(context).disableAnimations;
    final size = widget.size;
    final box = size * 1.7;
    return AnimatedContainer(
      duration: calm ? Duration.zero : const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      width: box,
      height: box,
      child: Stack(alignment: Alignment.center, children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _VoiceRingPainter(level: _level, phase: _phase, ringing: widget.ringing, calm: calm, avatar: size),
            ),
          ),
        ),
        AnimatedContainer(
          duration: calm ? Duration.zero : const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.all(3.5),
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(colors: [VoiceCallColors.accent, VoiceCallColors.gold, VoiceCallColors.accent]),
          ),
          child: VoiceAvatar(url: widget.call.request.avatarUrl, size: size),
        ),
      ]),
    );
  }
}

class _VoiceRingPainter extends CustomPainter {
  _VoiceRingPainter({required this.level, required this.phase, required this.ringing, required this.calm, required this.avatar})
      : super(repaint: Listenable.merge([level, phase]));

  final ValueListenable<double> level;
  final ValueListenable<double> phase;
  final bool ringing;
  final bool calm;
  final double avatar;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = avatar / 2 + 6;
    final v = level.value.clamp(0.0, 1.0);
    final t = phase.value;
    // The glow behind him, breathing with his voice.
    final glow = Paint()
      ..shader = RadialGradient(colors: [
        VoiceCallColors.accent.withValues(alpha: .10 + .28 * v),
        VoiceCallColors.accent.withValues(alpha: 0),
      ]).createShader(Rect.fromCircle(center: c, radius: r * (1.45 + .25 * v)));
    canvas.drawCircle(c, r * (1.45 + .25 * v), glow);
    if (ringing && !calm) {
      for (var k = 0; k < 2; k++) {
        final p = (t + k / 2) % 1;
        canvas.drawCircle(
          c,
          r * (1 + p * .55),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..color = VoiceCallColors.accent.withValues(alpha: (1 - p) * .4),
        );
      }
      return;
    }
    // The bars: their length follows the level, with a slow organic wobble so the ring feels alive.
    const n = 56;
    final bar = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(2, avatar / 50);
    for (var i = 0; i < n; i++) {
      final a = i / n * math.pi * 2;
      final wobble = calm ? 1.0 : .55 + .45 * math.sin(a * 3 + t * math.pi * 2 * 2) * math.cos(a * 2 - t * math.pi * 2);
      final len = 3 + avatar * .20 * v * (.35 + .65 * wobble.abs());
      final dir = Offset(math.cos(a), math.sin(a));
      bar.color = Color.lerp(VoiceCallColors.accent, VoiceCallColors.gold, (i / n * 2 - 1).abs())!.withValues(alpha: .25 + .6 * v);
      canvas.drawLine(c + dir * (r + 3), c + dir * (r + 3 + len), bar);
    }
  }

  @override
  bool shouldRepaint(covariant _VoiceRingPainter old) => old.ringing != ringing || old.calm != calm || old.avatar != avatar;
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

/// A night stadium behind the call: the deep pitch gradient, two floodlight glows from the top corners, mown grass
/// stripes and the faint centre circle. Painted once (no animation), so it costs nothing while the call runs.
class _StadiumBackdrop extends CustomPainter {
  const _StadiumBackdrop();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0C2E1B), VoiceCallColors.top, VoiceCallColors.bottom],
          stops: [0, .45, 1],
        ).createShader(rect),
    );
    // Mown stripes.
    final stripe = Paint()..color = Colors.white.withValues(alpha: .018);
    final w = size.height / 9;
    for (var i = 0; i < 9; i += 2) {
      canvas.drawRect(Rect.fromLTWH(0, i * w, size.width, w), stripe);
    }
    // Floodlights.
    for (final x in [0.0, size.width]) {
      final at = Offset(x, -size.height * .02);
      canvas.drawCircle(
        at,
        size.width * .75,
        Paint()
          ..shader = RadialGradient(colors: [
            Colors.white.withValues(alpha: .10),
            const Color(0xFFFFF3C4).withValues(alpha: .03),
            Colors.transparent,
          ], stops: const [0, .4, 1])
              .createShader(Rect.fromCircle(center: at, radius: size.width * .75)),
      );
    }
    // Pitch markings.
    final p = Paint()
      ..color = Colors.white.withValues(alpha: .05)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final mid = size.height * .3;
    canvas.drawLine(Offset(0, mid), Offset(size.width, mid), p);
    canvas.drawCircle(Offset(size.width / 2, mid), size.width * .32, p);
    canvas.drawCircle(Offset(size.width / 2, mid), 4, p..style = PaintingStyle.fill);
    final box = Paint()
      ..color = Colors.white.withValues(alpha: .04)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(Rect.fromCenter(center: Offset(size.width / 2, size.height), width: size.width * .62, height: size.height * .26), box);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
