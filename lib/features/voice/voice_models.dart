import 'package:goal_master_admin/features/voice/voice_session_models.dart';

/// The manager's monthly voice plan (SPEC §3): minutes this month and today.
class ManagerVoicePlan {
  final bool active;
  final DateTime? endsAt;
  final int minutesLimit;
  final int minutesUsed;
  final int minutesToday;
  final int dailyMinutes;

  const ManagerVoicePlan({
    this.active = false,
    this.endsAt,
    this.minutesLimit = 0,
    this.minutesUsed = 0,
    this.minutesToday = 0,
    this.dailyMinutes = 0,
  });

  factory ManagerVoicePlan.fromJson(Object? json) {
    final j = voiceMap(json);
    return ManagerVoicePlan(
      active: voiceBool(j['active']),
      endsAt: DateTime.tryParse(voiceStr(j['ends_at']) ?? '')?.toLocal(),
      minutesLimit: voiceInt(j['minutes_limit']),
      minutesUsed: voiceInt(j['minutes_used']),
      minutesToday: voiceInt(j['minutes_today']),
      dailyMinutes: voiceInt(j['daily_minutes']),
    );
  }

  int get minutesLeft => (minutesLimit - minutesUsed).clamp(0, 1 << 30);

  int get todayLeft => dailyMinutes <= 0 ? minutesLeft : (dailyMinutes - minutesToday).clamp(0, minutesLeft);

  /// 0..1 of the month's minutes used.
  double get usedShare => minutesLimit <= 0 ? 0 : (minutesUsed / minutesLimit).clamp(0, 1).toDouble();
}

/// `GET api/manager/voice/config`: `{enabled, plan:{…}, price, can_call, reason?}`.
class ManagerVoiceConfig {
  final bool enabled;
  final bool canCall;
  final String? reason;
  final String? reasonCode;
  final ManagerVoicePlan plan;

  /// The plan's monthly price (LYD), paid from the manager wallet.
  final double price;

  /// Minutes a month on the plan being sold (shown before subscribing).
  final int monthlyMinutes;
  final int dailyMinutes;
  final String voiceName;
  final String? avatarUrl;
  final int? branchId;

  const ManagerVoiceConfig({
    this.enabled = false,
    this.canCall = false,
    this.reason,
    this.reasonCode,
    this.plan = const ManagerVoicePlan(),
    this.price = 0,
    this.monthlyMinutes = 0,
    this.dailyMinutes = 0,
    this.voiceName = 'كابتن أيوب',
    this.avatarUrl,
    this.branchId,
  });

  /// `reason` is a machine code (`no_plan`, `daily_minutes_used`…), the Arabic sentence is in `message`.
  factory ManagerVoiceConfig.fromJson(Object? json) {
    final j = voiceData(json);
    final plan = ManagerVoicePlan.fromJson(j['plan']);
    final offer = voiceMap(j['offer'] ?? j['manager_plan']);
    final branches = j['branches'] is List ? (j['branches'] as List) : const [];
    final branch = j['branch_id'] ?? voiceMap(j['branch'])['id'] ?? (branches.isNotEmpty ? (branches.first is Map ? (branches.first as Map)['id'] : branches.first) : null);
    final rawReason = voiceStr(j['reason']), message = voiceStr(j['message']);
    return ManagerVoiceConfig(
      enabled: voiceBool(j['enabled']),
      canCall: voiceBool(j['can_call']),
      reason: _arabic(message) ? message : (_arabic(rawReason) ? rawReason : null),
      reasonCode: voiceStr(j['reason_code'] ?? j['code']) ?? (_arabic(rawReason) ? null : rawReason),
      plan: plan,
      price: voiceDouble(j['price'] ?? offer['monthly_price']),
      monthlyMinutes: voiceInt(j['monthly_minutes'] ?? offer['monthly_minutes'] ?? (plan.active ? null : plan.minutesLimit)),
      dailyMinutes: voiceInt(j['daily_minutes'] ?? offer['daily_minutes'] ?? plan.dailyMinutes),
      voiceName: voiceStr(j['voice_name']) ?? 'كابتن أيوب',
      avatarUrl: voiceStr(j['avatar_url']),
      branchId: branch == null ? null : (voiceInt(branch) > 0 ? voiceInt(branch) : null),
    );
  }

  /// The home card's line under the title.
  String get statusLine {
    if (plan.active) {
      final ends = plan.endsAt;
      final until = ends == null ? '' : ' · لحد ${ends.day}/${ends.month}';
      return 'باقي ${plan.minutesLeft} دقيقة هذا الشهر$until';
    }
    final mins = monthlyMinutes > 0 ? ' — $monthlyMinutes دقيقة' : '';
    return price > 0 ? 'اشترك بـ ${voiceMoney(price)} د.ل/شهر$mins' : 'اشترك في الباقة الشهرية$mins';
  }

  /// «اليوم 5 من 20 دقيقة».
  String? get todayLine => plan.active && plan.dailyMinutes > 0 ? 'اليوم ${plan.minutesToday} من ${plan.dailyMinutes} دقيقة' : null;

  /// The plan is the missing piece (not a daily cap or the switch).
  bool get needsPlan => !plan.active || reasonCode == 'no_plan';
}

bool _arabic(String? t) => t != null && RegExp(r'[\u0600-\u06FF]').hasMatch(t);

/// «0.25» / «1» / «30» — LYD without trailing zeros.
String voiceMoney(double v) {
  final s = v.toStringAsFixed(3);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// «الدقيقة بـ 0.25 د.ل».
String voicePriceLine(double pricePerMinute) => 'الدقيقة بـ ${voiceMoney(pricePerMinute)} د.ل';

/// The cost line during a call (managers are not charged per minute: empty unless a price is sent). Same wording as
/// the customer app: «باقي لك اليوم 45 ث مجانًا، بعدها الدقيقة بـ 0.25 د.ل».
String voiceCostLine(int freeSecondsLeft, double pricePerMinute) {
  if (pricePerMinute <= 0) return '';
  final price = voicePriceLine(pricePerMinute);
  if (freeSecondsLeft <= 0) return price;
  return 'باقي لك اليوم $freeSecondsLeft ث مجانًا، بعدها $price';
}
