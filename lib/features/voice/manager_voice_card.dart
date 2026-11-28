import 'dart:async';

import 'package:flutter/material.dart';
import 'package:goal_master_admin/core/components/custom_failure_toast.dart';
import 'package:goal_master_admin/core/components/custom_success_toast.dart';
import 'package:goal_master_admin/core/routing/app_router.dart';
import 'package:goal_master_admin/core/routing/routes_keys.dart';
import 'package:goal_master_admin/features/voice/voice_api.dart';
import 'package:goal_master_admin/features/voice/voice_call_controller.dart';
import 'package:goal_master_admin/features/voice/voice_call_screen.dart';
import 'package:goal_master_admin/features/voice/voice_models.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';

/// «كابتن أيوب — مساعدك الصوتي» on the manager's home: the plan's minutes, «اشترك», and the call (book by voice for a
/// named customer, today's schedule, who hasn't paid on monthly bookings). Hidden while the assistant is off for him.
class ManagerVoiceCard extends StatefulWidget {
  const ManagerVoiceCard({super.key, this.api});

  final VoiceApi? api;

  @override
  State<ManagerVoiceCard> createState() => _ManagerVoiceCardState();
}

class _ManagerVoiceCardState extends State<ManagerVoiceCard> {
  late final VoiceApi _api = widget.api ?? VoiceApi();
  ManagerVoiceConfig? _config;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await _api.config();
    if (!mounted) return;
    setState(() => _config = res.ok ? res.data : null);
  }

  Future<void> _subscribe(ManagerVoiceConfig cfg) async {
    final minutes = cfg.monthlyMinutes > 0 ? '${cfg.monthlyMinutes} دقيقة في الشهر' : 'دقايق شهرية';
    final daily = cfg.dailyMinutes > 0 ? ' (لحد ${cfg.dailyMinutes} دقيقة في اليوم)' : '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('باقة كابتن أيوب الصوتية'),
          content: Text(
            'سعر الباقة ${voiceMoney(cfg.price)} د.ل للشهر، تنخصم من محفظتك.\n'
            'فيها $minutes$daily: احجز بالصوت لزبائنك، جدول اليوم، ومين ما خلّصش في الحجوزات الشهرية.',
            style: const TextStyle(height: 1.5),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('مش توا')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: VoiceCallColors.answer),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('اشترك بـ ${voiceMoney(cfg.price)} د.ل'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final res = await _api.subscribe();
    if (!mounted) return;
    setState(() => _busy = false);
    if (res.ok) {
      showCustomSuccessToast('تم الاشتراك 🎉 كابتن أيوب جاهز على الخط');
      await _load();
    } else {
      showCustomFailureToast(res.failure!.message);
      final f = res.failure!;
      if (f.status == 402 || f.reason == 'balance' || f.message.contains('محفظ')) {
        if (AppRouter.hasRouter) unawaited(AppRouter.router.push(RoutesKeys.kManagerWallet));
      }
    }
  }

  Future<void> _call(ManagerVoiceConfig cfg) async {
    final nav = parentKey.currentState ?? Navigator.of(context);
    final current = VoiceCallController.active.value;
    final call = current != null && current.isOn
        ? current
        : VoiceCallController.begin(
            VoiceCallRequest(purpose: 'manager_assistant', branchId: cfg.branchId, name: cfg.voiceName, avatarUrl: cfg.avatarUrl),
            backend: _api,
          );
    await openVoiceCallScreen(nav, call);
    if (mounted) unawaited(_load()); // the minutes used
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _config;
    if (cfg == null || !cfg.enabled) return const SizedBox.shrink();
    final plan = cfg.plan;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [VoiceCallColors.top, VoiceCallColors.bottom]),
            boxShadow: [BoxShadow(color: VoiceCallColors.top.withValues(alpha: .25), blurRadius: 16, offset: const Offset(0, 6))],
          ),
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                padding: const EdgeInsets.all(3),
                decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [VoiceCallColors.accent, VoiceCallColors.gold])),
                child: VoiceAvatar(url: cfg.avatarUrl, size: 52),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${cfg.voiceName} — مساعدك الصوتي', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text(cfg.statusLine, style: const TextStyle(color: VoiceCallColors.gold, fontSize: 13, fontWeight: FontWeight.w600)),
                  if (cfg.todayLine != null) Text(cfg.todayLine!, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ]),
              ),
            ]),
            if (plan.active && plan.minutesLimit > 0) ...[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: plan.usedShare,
                  minHeight: 6,
                  backgroundColor: Colors.white12,
                  valueColor: const AlwaysStoppedAnimation(VoiceCallColors.accent),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Text(
              plan.active ? 'احجز بالصوت لزبونك، اسأل على جدول اليوم، ومين ما خلّصش 📋' : 'احجز بالصوت، جدول اليوم، والمتأخرين في الدفع — كله بمكالمة',
              style: const TextStyle(color: Colors.white70, fontSize: 12, height: 1.4),
            ),
            if (!cfg.canCall && cfg.reason != null && !cfg.needsPlan) ...[
              const SizedBox(height: 8),
              Text(cfg.reason!, style: const TextStyle(color: Color(0xFFFFC7A8), fontSize: 13)),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: _busy
                  ? const Center(child: CircularProgressIndicator(color: VoiceCallColors.accent))
                  : cfg.needsPlan
                      ? FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: VoiceCallColors.gold, foregroundColor: VoiceCallColors.bottom, shape: const StadiumBorder()),
                          onPressed: () => _subscribe(cfg),
                          icon: const Icon(Icons.workspace_premium_rounded),
                          label: Text(cfg.price > 0 ? 'اشترك بـ ${voiceMoney(cfg.price)} د.ل/شهر' : 'اشترك',
                              style: const TextStyle(fontWeight: FontWeight.w800)),
                        )
                      : FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: VoiceCallColors.answer, foregroundColor: Colors.white, shape: const StadiumBorder()),
                          onPressed: cfg.canCall ? () => _call(cfg) : null,
                          icon: const Icon(Icons.call_rounded),
                          label: const Text('كلّم كابتن أيوب', style: TextStyle(fontWeight: FontWeight.w800)),
                        ),
            ),
          ]),
        ),
      ),
    );
  }
}
