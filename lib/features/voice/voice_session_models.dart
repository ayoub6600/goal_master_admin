import 'package:goal_master_admin/features/voice/live_protocol.dart';

// What the server hands the phone for one live call with «كابتن أيوب» (SPEC §2): the same shape for a call the
// player starts (POST sessions) and a ring he answers (POST calls/{id}/answer). Pure Dart, unit-tested.

Map<String, dynamic> voiceMap(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

String? voiceStr(Object? v) {
  if (v == null) return null;
  final s = v.toString();
  return s.isEmpty ? null : s;
}

int voiceInt(Object? v, [int fallback = 0]) {
  if (v is num) return v.toInt();
  return int.tryParse('${v ?? ''}') ?? double.tryParse('${v ?? ''}')?.toInt() ?? fallback;
}

double voiceDouble(Object? v, [double fallback = 0]) {
  if (v is num) return v.toDouble();
  return double.tryParse('${v ?? ''}') ?? fallback;
}

bool voiceBool(Object? v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  final s = '${v ?? ''}'.toLowerCase();
  if (s == 'true' || s == '1') return true;
  if (s == 'false' || s == '0') return false;
  return fallback;
}

/// Laravel answers `{data: {...}}` (sometimes `{status, data}`); older handlers answer the object itself.
Map<String, dynamic> voiceData(Object? response) {
  final m = voiceMap(response);
  return m['data'] is Map ? voiceMap(m['data']) : m;
}

/// `{session_id, call:{token, ws_url, setup, max_seconds}, greeting, free_seconds, price_per_minute}` (also the
/// `/reconnect` answer, with `resumed` and a greeting only when the context is fresh).
class VoiceCallStart {
  final String sessionId;
  final String token;
  final String wsUrl;

  /// `call.socket_url` = ws_url + `?access_token=` + urlencoded token (API.md §1.2), when the server sends it.
  final String? socketUrl;
  final Map<String, dynamic> setup;
  final int maxSeconds;
  final String? greeting;
  /// The free seconds LEFT TODAY (Round 2: once a day, not per call); max_seconds already accounts for them.
  final int freeSeconds;
  final double pricePerMinute;

  /// `/reconnect` only: Google resumed the same conversation (false = a fresh context, told to pick up by [greeting]).
  final bool resumed;

  const VoiceCallStart({
    required this.sessionId,
    required this.token,
    required this.wsUrl,
    this.socketUrl,
    required this.setup,
    required this.maxSeconds,
    this.greeting,
    this.freeSeconds = 0,
    this.pricePerMinute = 0,
    this.resumed = false,
  });

  /// Null when the answer has no usable session/socket (the call can't go on).
  static VoiceCallStart? fromJson(Object? json) {
    final j = voiceData(json);
    final call = voiceMap(j['call']);
    final id = voiceStr(j['session_id'] ?? j['id']);
    final ws = voiceStr(call['ws_url']);
    if (id == null || !isSafeCallId(id) || ws == null || call['setup'] is! Map) return null;
    return VoiceCallStart(
      sessionId: id,
      token: voiceStr(call['token']) ?? '',
      wsUrl: ws,
      socketUrl: voiceStr(call['socket_url']),
      setup: voiceMap(call['setup']),
      maxSeconds: voiceInt(call['max_seconds'] ?? j['max_seconds'], 300).clamp(10, 3600),
      greeting: voiceStr(j['greeting']),
      freeSeconds: voiceInt(j['free_seconds_left_today'] ?? j['free_seconds']),
      pricePerMinute: voiceDouble(j['price_per_minute']),
      resumed: voiceBool(j['resumed']),
    );
  }

  Uri get socketUri {
    final s = socketUrl == null ? null : Uri.tryParse(socketUrl!);
    if (s != null && s.scheme == 'wss' && s.queryParameters.containsKey('access_token')) return s;
    return liveSocketUri(wsUrl, token);
  }

  /// The token and the player's voice never go over an unencrypted socket.
  bool get secure => socketUri.scheme == 'wss';
}

/// `/end` → `{seconds, charged, balance}` (the server measures the seconds and charges once).
class VoiceEndResult {
  final int seconds;
  final double charged;
  final double? balance;

  const VoiceEndResult({required this.seconds, required this.charged, this.balance});

  factory VoiceEndResult.fromJson(Object? json) {
    final j = voiceData(json);
    return VoiceEndResult(
      seconds: voiceInt(j['seconds']),
      charged: voiceDouble(j['charged'] ?? j['charge_amount']),
      balance: j['balance'] == null ? null : voiceDouble(j['balance']),
    );
  }
}

/// A ring Captain Ayoub placed (FCM `type: voice_call`, or `GET voice/calls/incoming` when the push was lost).
class IncomingVoiceCall {
  static const pushType = 'voice_call';

  final String callId;
  final String purpose; // match_call | venue_approval
  final String title;
  final String body;
  final DateTime? expiresAt;
  final String? avatarUrl;

  const IncomingVoiceCall(
      {required this.callId, required this.purpose, required this.title, required this.body, this.expiresAt, this.avatarUrl});

  /// Null for anything without a plain call id (it goes into API paths).
  static IncomingVoiceCall? fromJson(Object? json) {
    final j = voiceMap(json);
    final id = voiceStr(j['call_id'] ?? j['id']);
    if (!isSafeCallId(id)) return null;
    return IncomingVoiceCall(
      callId: id!,
      purpose: voiceStr(j['purpose']) ?? 'match_call',
      title: voiceStr(j['title']) ?? 'كابتن أيوب',
      body: voiceStr(j['body'] ?? j['subtitle']) ?? '',
      expiresAt: DateTime.tryParse(voiceStr(j['expires_at']) ?? '')?.toLocal(),
      avatarUrl: voiceStr(j['avatar_url']),
    );
  }

  /// From a push's data map (all values are strings).
  static IncomingVoiceCall? fromPush(Map<String, dynamic> data) => data['type']?.toString() == pushType ? fromJson(data) : null;

  static List<IncomingVoiceCall> listFromJson(Object? json) {
    final raw = json is List ? json : voiceMap(json)['data'] ?? voiceMap(json)['calls'];
    final list = raw is List ? raw : (raw is Map && raw['calls'] is List ? raw['calls'] as List : const []);
    return list.map(fromJson).whereType<IncomingVoiceCall>().toList();
  }

  bool expiredAt(DateTime now) => expiresAt != null && now.isAfter(expiresAt!);

  bool get expired => expiredAt(DateTime.now());

  /// What the ring screen says under the name.
  String get subtitle {
    if (body.isNotEmpty) return body;
    switch (purpose) {
      case 'venue_approval':
        return 'يبي يسألك على حجز الدفع عند الوصول';
      case 'match_call':
        return 'يكلمك قبل المباراة ⚽';
      default:
        return 'مكالمة من Goal Master';
    }
  }
}

/// What a call is for, and where it is placed.
class VoiceCallRequest {
  /// support | manager_assistant (a call the user starts); ignored for an answered ring.
  final String purpose;
  final int? bookingId;
  final int? branchId;

  /// Set when the user answered a ring: the session comes from `calls/{id}/answer`.
  final String? incomingCallId;

  /// Shown on the call screen.
  final String name;
  final String? avatarUrl;

  const VoiceCallRequest({
    this.purpose = 'support',
    this.bookingId,
    this.branchId,
    this.incomingCallId,
    this.name = 'كابتن أيوب',
    this.avatarUrl,
  });

  bool get isIncoming => incomingCallId != null;
}
