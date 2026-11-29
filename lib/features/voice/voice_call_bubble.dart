import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';
import 'package:goal_master_admin/features/voice/voice_call_controller.dart';
import 'package:goal_master_admin/features/voice/voice_call_screen.dart';

/// The call screen ↔ the floating bubble (API.md «Round 3»). The call itself lives in [VoiceCallController.active],
/// never in a route: leaving the call screen (the «تصغير» button, a swipe down, back, or `open_screen`) only removes
/// the screen, and [VoiceBubbleHost] — above the app's navigator, so over every route — shows the bubble instead.
class VoiceCallUi {
  VoiceCallUi._();

  static Route<void>? _route;
  static VoiceCallController? _seenFor;
  static int _seenId = 0;

  /// Where the bubble was left (its top-left), kept for the next time it shows.
  static Offset? bubblePosition;

  /// The call screen route on the navigator now (set by [openVoiceCallScreen]).
  static void attach(Route<void> route) => _route = route;

  static void detach(Route<void> route) {
    if (identical(_route, route)) _route = null;
  }

  static bool get screenShowing => _route?.isActive ?? false;

  /// Shrinks the call to the bubble: removes the call screen (the call goes on). False when it was not showing.
  static bool minimize() {
    final r = _route;
    final nav = r?.navigator;
    if (r == null || nav == null || !r.isActive) return false;
    if (r.isCurrent) {
      nav.pop();
    } else {
      nav.removeRoute(r);
    }
    return true;
  }

  /// Cards the manager has not seen yet: they arrived while the call was a bubble.
  static int unseen(VoiceCallController c) =>
      c.displays.where((d) => !identical(_seenFor, c) || d.id > _seenId).length;

  /// The newest card that arrived while minimized, if any.
  static ToolDisplay? newestUnseen(VoiceCallController c) {
    if (c.displays.isEmpty) return null;
    final d = c.displays.first;
    return !identical(_seenFor, c) || d.id > _seenId ? d : null;
  }

  /// The call screen shows [c]'s cards: all seen.
  static void markSeen(VoiceCallController c) {
    final top = c.displays.fold<int>(0, (m, d) => math.max(m, d.id));
    if (!identical(_seenFor, c) || top > _seenId) {
      _seenFor = c;
      _seenId = top;
    }
  }

  @visibleForTesting
  static void reset() {
    _route = null;
    _seenFor = null;
    _seenId = 0;
    bubblePosition = null;
  }
}

/// The short name of a card for the bubble's peek.
String voiceDisplayPeek(ToolDisplay d) {
  final t = d.title;
  if (t != null && t.trim().isNotEmpty) return t;
  return switch (d) {
    VenuesDisplay() => 'ملاعب',
    PhotosDisplay() => 'صور الملعب',
    SlotsDisplay() => 'الأوقات المتاحة',
    BookingDisplay() => 'الحجز',
    ScheduleDisplay() => 'جدول اليوم',
    BookingsDisplay() => 'الحجوزات',
    CustomerDisplay() => 'الزبون',
  };
}

/// Wraps the whole app (MaterialApp `builder`): the app, and over it — over every route, sheet and dialog — the
/// call's bubble while a call is on and its screen is not showing. Also runs the tools' `open_screen`: the call
/// shrinks to the bubble, then [onOpenScreen] opens the screen.
class VoiceBubbleHost extends StatefulWidget {
  const VoiceBubbleHost({super.key, required this.child, required this.navigatorKey, this.onOpenScreen});

  final Widget child;

  /// The navigator the call screen is pushed on when the bubble is tapped.
  final GlobalKey<NavigatorState> navigatorKey;
  final void Function(VoiceScreenAction action)? onOpenScreen;

  @override
  State<VoiceBubbleHost> createState() => _VoiceBubbleHostState();
}

class _VoiceBubbleHostState extends State<VoiceBubbleHost> {
  VoiceCallController? _call;
  StreamSubscription<VoiceScreenAction>? _actions;
  Timer? _gone;
  bool _endedMinimized = false;
  bool _wasOn = false;

  @override
  void initState() {
    super.initState();
    VoiceCallController.active.addListener(_onActive);
    VoiceScreenVisibility.open.addListener(_refresh);
    _onActive();
  }

  @override
  void dispose() {
    VoiceCallController.active.removeListener(_onActive);
    VoiceScreenVisibility.open.removeListener(_refresh);
    _detach();
    super.dispose();
  }

  void _onActive() {
    final c = VoiceCallController.active.value;
    if (c != null && !identical(c, _call)) {
      _detach();
      _call = c;
      _wasOn = c.isOn;
      _endedMinimized = false;
      c.addListener(_onCall);
      _actions = c.actions.listen(_onAction);
    }
    _refresh();
  }

  void _detach() {
    _gone?.cancel();
    _gone = null;
    _actions?.cancel();
    _actions = null;
    _call?.removeListener(_onCall);
    _call = null;
  }

  void _onCall() {
    final c = _call;
    if (c == null) return;
    if (_wasOn && !c.isOn) {
      // The call ended: as a bubble, it shows «انتهت المكالمة» (or the reason) a moment; with the screen open, the
      // screen says it.
      _endedMinimized = VoiceScreenVisibility.open.value == 0;
      _gone ??= Timer(Duration(milliseconds: c.error != null ? 4500 : 2600), () {
        _detach();
        _refresh();
      });
    }
    _wasOn = c.isOn;
    _refresh();
  }

  void _onAction(VoiceScreenAction a) {
    VoiceCallUi.minimize();
    final open = widget.onOpenScreen;
    if (open == null) return;
    // After the call screen's route is gone from the navigator.
    WidgetsBinding.instance.addPostFrameCallback((_) => open(a));
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// setState, but never in the middle of a build (the call screen counts itself open from its initState).
  void _refresh() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _expand() {
    final c = _call;
    final nav = widget.navigatorKey.currentState;
    if (c == null || nav == null || !c.isOn) return;
    unawaited(openVoiceCallScreen(nav, c));
  }

  @override
  Widget build(BuildContext context) {
    final c = _call;
    final show = c != null && VoiceScreenVisibility.open.value == 0 && (c.isOn || _endedMinimized);
    return Stack(fit: StackFit.expand, children: [
      widget.child,
      if (show) VoiceCallBubble(key: ValueKey(c), call: c, onExpand: _expand),
    ]);
  }
}

/// The call as a small window over the app: Captain Ayoub's face (glowing while he speaks), the timer, mute,
/// hang up; tap to go back to the call. Drag it anywhere; it settles on the nearest side. A card that arrives
/// meanwhile shows as a badge and a short peek above it.
class VoiceCallBubble extends StatefulWidget {
  const VoiceCallBubble({super.key, required this.call, required this.onExpand});

  final VoiceCallController call;
  final VoidCallback onExpand;

  static const width = 216.0;
  static const height = 64.0;

  @override
  State<VoiceCallBubble> createState() => _VoiceCallBubbleState();
}

class _VoiceCallBubbleState extends State<VoiceCallBubble> with SingleTickerProviderStateMixin {
  VoiceCallController get c => widget.call;
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  Offset? _pos;
  bool _dragging = false;
  int _peekId = -1;
  String? _peek;
  Timer? _peekTimer;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChange);
    _sync();
  }

  @override
  void dispose() {
    c.removeListener(_onChange);
    _peekTimer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    _sync();
    setState(() {});
  }

  /// The pulse follows his voice; a card that arrived while minimized peeks for a few seconds.
  void _sync() {
    final speaking = c.agentSpeaking && c.isOn;
    if (speaking && !_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    } else if (!speaking && _pulse.isAnimating) {
      _pulse
        ..stop()
        ..value = 0;
    }
    final d = VoiceCallUi.newestUnseen(c);
    if (d != null && d.id != _peekId) {
      _peekId = d.id;
      _peek = voiceDisplayPeek(d);
      _peekTimer?.cancel();
      _peekTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _peek = null);
      });
    }
  }

  static String _fmt(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  String get _status {
    switch (c.phase) {
      case VoiceCallPhase.connecting:
        return 'جاري الاتصال…';
      case VoiceCallPhase.ringing:
        return 'يرن…';
      case VoiceCallPhase.live:
        return c.reconnecting ? 'إعادة الاتصال…' : _fmt(c.seconds);
      case VoiceCallPhase.ending:
      case VoiceCallPhase.ended:
        return 'انتهت المكالمة';
      case VoiceCallPhase.failed:
        return 'ما تمّتش المكالمة';
    }
  }

  Rect _bounds(MediaQueryData mq) {
    final p = mq.padding;
    return Rect.fromLTRB(8 + p.left, p.top + 8, mq.size.width - p.right - 8 - VoiceCallBubble.width,
        mq.size.height - p.bottom - 8 - VoiceCallBubble.height - 72 /* clear of the bottom bar */);
  }

  Offset _clamp(Offset o, Rect b) => Offset(
        o.dx.clamp(b.left, math.max(b.left, b.right)),
        o.dy.clamp(b.top, math.max(b.top, b.bottom)),
      );

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final b = _bounds(mq);
    // First time: top-right (the start side in Arabic), under the status bar and the app bar.
    final pos = _clamp(_pos ?? VoiceCallUi.bubblePosition ?? Offset(b.right, b.top + 56), b);
    final calm = mq.disableAnimations;
    final unseen = VoiceCallUi.unseen(c);
    final over = !c.isOn;
    final peekBelow = pos.dy < b.top + 60;
    final peek = _peek == null || over
        ? (over && c.error != null ? c.error : null)
        : _peek;

    final pill = Material(
      type: MaterialType.transparency,
      child: Container(
        width: VoiceCallBubble.width,
        height: VoiceCallBubble.height,
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [VoiceCallColors.top, VoiceCallColors.bottom]),
          borderRadius: BorderRadius.circular(VoiceCallBubble.height / 2),
          border: Border.all(color: (over ? Colors.white24 : VoiceCallColors.accent).withValues(alpha: .55)),
          boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 18, offset: Offset(0, 6))],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(children: [
          Expanded(
            child: Semantics(
              button: true,
              label: 'رجوع للمكالمة مع ${c.request.name}',
              child: InkWell(
                key: const ValueKey('voice-bubble-expand'),
                borderRadius: BorderRadius.circular(28),
                onTap: over ? null : widget.onExpand,
                child: Row(children: [
                  _BubbleAvatar(call: c, pulse: _pulse, calm: calm, unseen: unseen),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(_status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.reconnecting ? VoiceCallColors.gold : Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            )),
                        Text(over ? c.request.name : 'اضغط للرجوع',
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white60, fontSize: 11)),
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          _BubbleButton(
            key: const ValueKey('voice-bubble-mute'),
            icon: c.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
            label: c.muted ? 'إلغاء الكتم' : 'كتم',
            color: c.muted ? Colors.white : Colors.white.withValues(alpha: .14),
            iconColor: c.muted ? VoiceCallColors.bottom : Colors.white,
            onTap: over ? null : c.toggleMute,
          ),
          const SizedBox(width: 6),
          _BubbleButton(
            key: const ValueKey('voice-bubble-hangup'),
            icon: Icons.call_end_rounded,
            label: 'إنهاء المكالمة',
            color: VoiceCallColors.hangUp,
            iconColor: Colors.white,
            onTap: over || c.phase == VoiceCallPhase.ending ? null : c.hangUp,
          ),
        ]),
      ),
    );

    final peekChip = peek == null
        ? null
        : GestureDetector(
            key: const ValueKey('voice-bubble-peek'),
            onTap: over ? null : widget.onExpand,
            child: Container(
              constraints: const BoxConstraints(maxWidth: VoiceCallBubble.width),
              margin: EdgeInsets.only(top: peekBelow ? 6 : 0, bottom: peekBelow ? 0 : 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: over ? const Color(0xF2401A1A) : const Color(0xF20C2A18),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: (over ? VoiceCallColors.hangUp : VoiceCallColors.gold).withValues(alpha: .6)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(over ? Icons.info_outline_rounded : Icons.style_rounded, color: over ? Colors.white : VoiceCallColors.gold, size: 15),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(peek,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700, height: 1.3)),
                ),
              ]),
            ),
          );

    return AnimatedPositioned(
      duration: _dragging || calm ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      left: pos.dx,
      top: peekBelow || peekChip == null ? pos.dy : null,
      bottom: peekBelow || peekChip == null ? null : mq.size.height - pos.dy - VoiceCallBubble.height,
      child: GestureDetector(
        onPanStart: (_) => setState(() {
          _dragging = true;
          _pos = pos;
        }),
        onPanUpdate: (d) => setState(() => _pos = _clamp((_pos ?? pos) + d.delta, b)),
        onPanEnd: (_) => setState(() {
          _dragging = false;
          final p = _pos ?? pos;
          // Settles on the nearest side.
          final mid = (b.left + b.right) / 2;
          _pos = _clamp(Offset(p.dx < mid ? b.left : b.right, p.dy), b);
          VoiceCallUi.bubblePosition = _pos;
        }),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (peekChip != null && !peekBelow) peekChip,
          pill,
          if (peekChip != null && peekBelow) peekChip,
        ]),
      ),
    );
  }
}

class _BubbleAvatar extends StatelessWidget {
  const _BubbleAvatar({required this.call, required this.pulse, required this.calm, required this.unseen});

  final VoiceCallController call;
  final Animation<double> pulse;
  final bool calm;
  final int unseen;

  @override
  Widget build(BuildContext context) {
    const size = 44.0;
    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
        // The ring that breathes while he speaks (steady glow with reduced motion).
        AnimatedBuilder(
          animation: pulse,
          builder: (_, __) {
            final v = calm ? (call.agentSpeaking ? 1.0 : 0.0) : pulse.value;
            return Container(
              width: size + 4 + 6 * v,
              height: size + 4 + 6 * v,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: VoiceCallColors.accent.withValues(alpha: call.agentSpeaking ? .25 + .25 * v : 0),
              ),
            );
          },
        ),
        Container(
          padding: const EdgeInsets.all(2),
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(colors: [VoiceCallColors.accent, VoiceCallColors.gold, VoiceCallColors.accent]),
          ),
          child: VoiceAvatar(url: call.request.avatarUrl, size: size - 4),
        ),
        if (unseen > 0)
          PositionedDirectional(
            top: -3,
            end: -3,
            child: Semantics(
              label: '$unseen بطاقة جديدة',
              child: Container(
                key: const ValueKey('voice-bubble-badge'),
                constraints: const BoxConstraints(minWidth: 20),
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: VoiceCallColors.gold,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: VoiceCallColors.bottom, width: 2),
                ),
                child: Text('$unseen', style: const TextStyle(color: VoiceCallColors.bottom, fontSize: 11, fontWeight: FontWeight.w900)),
              ),
            ),
          ),
      ]),
    );
  }
}

class _BubbleButton extends StatelessWidget {
  const _BubbleButton({super.key, required this.icon, required this.label, required this.color, required this.iconColor, this.onTap});

  final IconData icon;
  final String label;
  final Color color;
  final Color iconColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      child: Opacity(
        opacity: onTap == null ? .45 : 1,
        child: Material(
          color: color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(width: 42, height: 42, child: Icon(icon, color: iconColor, size: 21)),
          ),
        ),
      ),
    );
  }
}
