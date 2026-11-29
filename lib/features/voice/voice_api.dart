import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:goal_master_admin/core/databases/api/api_consumer.dart';
import 'package:goal_master_admin/core/databases/api/dio_consumer.dart';
import 'package:goal_master_admin/core/services/service_locator.dart';
import 'package:goal_master_admin/features/voice/live_protocol.dart';
import 'package:goal_master_admin/features/voice/voice_backend.dart';
import 'package:goal_master_admin/features/voice/voice_models.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';

/// The paths of the manager's voice assistant (SPEC §3), relative to the API base (`…/api/`).
class VoicePaths {
  static const prefix = 'manager/voice';
  static const config = '$prefix/config';
  static const subscribe = '$prefix/plan/subscribe';
  static const sessions = '$prefix/sessions';
  static String started(String id) => '$sessions/$id/started';
  static String tool(String id) => '$sessions/$id/tool';
  static String reconnect(String id) => '$sessions/$id/reconnect';
  static String end(String id) => '$sessions/$id/end';
  static const incoming = '$prefix/calls/incoming';
  static String answer(String id) => '$prefix/calls/$id/answer';
  static String decline(String id) => '$prefix/calls/$id/decline';
}

/// Our server's side of the manager's calls and his monthly plan. Every answer is read defensively (voiceData).
class VoiceApi implements VoiceCallBackend {
  VoiceApi([ApiConsumer? api]) : _api = api ?? getIt<DioConsumer>();

  final ApiConsumer _api;

  /// The Arabic message (and machine reason) of a refused request.
  static VoiceFailure failureOf(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      final status = e.response?.statusCode;
      if (data is Map) {
        bool arabic(String? t) => t != null && RegExp(r'[\u0600-\u06FF]').hasMatch(t);
        String? errors;
        if (data['errors'] is Map) {
          errors = (data['errors'] as Map).values.expand((v) => v is List ? v : [v]).map((v) => '$v').join('\n');
        }
        final rawReason = voiceStr(data['reason']);
        // `reason` is the Arabic sentence in config-style refusals, or a machine code.
        final text = [errors, voiceStr(data['message']), rawReason].firstWhere(arabic, orElse: () => null);
        final code = voiceStr(data['reason_code'] ?? data['code']) ?? (arabic(rawReason) ? null : rawReason);
        return VoiceFailure(text ?? _byStatus(status), reason: code, status: status);
      }
      if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
        return const VoiceFailure('ما فيش اتصال بالإنترنت، تأكد من الشبكة وجرّب مرة ثانية.', reason: 'network');
      }
      return VoiceFailure(_byStatus(status), status: status);
    }
    return const VoiceFailure('صار خطأ، جرّب مرة ثانية.');
  }

  static String _byStatus(int? status) {
    switch (status) {
      case 402:
        return 'رصيد محفظتك ما يكفيش، اشحنها وجرّب مرة ثانية 💳';
      case 403:
        return 'المساعد الصوتي مش متاح لحسابك توا.';
      case 404:
        return 'الخدمة مش متاحة توا.';
      case 429:
        return 'خلصت دقايق اليوم، كلّم كابتن أيوب بكرة 😄';
      default:
        return 'ما قدرناش نوصلوا لكابتن أيوب توا، جرّب بعد شوية.';
    }
  }

  Future<VoiceResult<T>> _run<T>(Future<dynamic> Function() request, T? Function(dynamic) parse) async {
    try {
      final res = await request();
      final value = parse(res);
      if (value == null) return const VoiceResult.fail(VoiceFailure('صار خطأ، جرّب مرة ثانية.'));
      return VoiceResult.ok(value);
    } catch (e) {
      if (kDebugMode) debugPrint(redactSecrets('[voice] api: $e'));
      return VoiceResult.fail(failureOf(e));
    }
  }

  Future<VoiceResult<ManagerVoiceConfig>> config() => _run(() => _api.get(VoicePaths.config), ManagerVoiceConfig.fromJson);

  /// Buys a month from the manager wallet (idempotent per month on the server); answers the new config when sent.
  Future<VoiceResult<bool>> subscribe() =>
      _run(() => _api.post(VoicePaths.subscribe, isFormData: false, data: <String, dynamic>{}), (_) => true);

  // ---------------- the call ----------------

  @override
  Future<VoiceResult<VoiceCallStart>> start(VoiceCallRequest request) => _run(
        () => _api.post(VoicePaths.sessions, isFormData: false, data: {
          'purpose': request.purpose,
          if (request.bookingId != null) 'booking_id': request.bookingId,
          if (request.branchId != null) 'branch_id': request.branchId,
          'platform': defaultTargetPlatform.name,
        }),
        VoiceCallStart.fromJson,
      );

  @override
  Future<VoiceResult<VoiceCallStart>> answer(String callId) =>
      _run(() => _api.post(VoicePaths.answer(callId), isFormData: false, data: <String, dynamic>{}), VoiceCallStart.fromJson);

  @override
  Future<VoiceResult<VoiceCallStart>> reconnect(String sessionId, {String? handle}) => _run(
        () => _api.post(VoicePaths.reconnect(sessionId), isFormData: false, data: {if (handle != null) 'handle': handle}),
        VoiceCallStart.fromJson,
      );

  @override
  Future<void> started(String sessionId) async {
    try {
      await _api.post(VoicePaths.started(sessionId), isFormData: false, data: <String, dynamic>{});
    } catch (_) {}
  }

  @override
  Future<Map<String, dynamic>> tool(String sessionId, String name, Map<String, dynamic> args) async {
    try {
      final res = await _api.post(VoicePaths.tool(sessionId), isFormData: false, data: {'name': name, 'args': args});
      return toolResponseOf(res);
    } catch (e) {
      final f = failureOf(e);
      return {'ok': false, 'error': 'The lookup failed (${f.status ?? 'network'}). Say you will check and try again.'};
    }
  }

  /// What goes back to Gemini as functionResponse.response. The server's body IS that object, forwarded unchanged;
  /// only a non-object (PHP may send `[]` for `{}`, HOWTO pitfall 1) is turned into one.
  static Map<String, dynamic> toolResponseOf(Object? res) {
    if (res is Map) return Map<String, dynamic>.from(res);
    if (res is List && res.isEmpty) return <String, dynamic>{'ok': true};
    return <String, dynamic>{'result': res};
  }

  @override
  Future<VoiceEndResult?> end(String sessionId,
      {required int clientSeconds, List<Map<String, dynamic>> usage = const [], List<Map<String, dynamic>> transcript = const []}) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final res = await _api.post(VoicePaths.end(sessionId),
            isFormData: false, data: {'client_seconds': clientSeconds, 'usage': usage, 'transcript': transcript});
        return VoiceEndResult.fromJson(res);
      } on DioException catch (e) {
        // 4xx: the server already settled it (or refuses); only a network problem is worth retrying.
        if (e.response != null) return null;
        await Future.delayed(Duration(seconds: 2 * (attempt + 1)));
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  @override
  Future<void> decline(String callId, {bool timeout = false}) async {
    try {
      await _api.post(VoicePaths.decline(callId), isFormData: false, data: {'timeout': timeout});
    } catch (_) {}
  }

  @override
  Future<List<IncomingVoiceCall>> incoming() async {
    try {
      return IncomingVoiceCall.listFromJson(await _api.get(VoicePaths.incoming));
    } catch (_) {
      return const [];
    }
  }
}
