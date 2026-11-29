import 'dart:async';

import 'package:goal_master_admin/features/voice/voice_session_models.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A refusal or a failure of our API, with the Arabic message to show (the server's own when it sent one).
class VoiceFailure {
  final String message;

  /// The server's machine reason when it sent one (e.g. `balance`, `daily_limit`, `not_allowed`).
  final String? reason;
  final int? status;

  const VoiceFailure(this.message, {this.reason, this.status});

  @override
  String toString() => message;
}

/// Either the value or a [VoiceFailure].
class VoiceResult<T> {
  final T? data;
  final VoiceFailure? failure;

  const VoiceResult.ok(T this.data) : failure = null;

  const VoiceResult.fail(VoiceFailure this.failure) : data = null;

  bool get ok => failure == null && data != null;
}

/// What the call needs from our server (SPEC §2/§3). The app's VoiceApi implements it; tests use a fake.
abstract class VoiceCallBackend {
  /// `POST sessions {purpose, booking_id?, branch_id?}`.
  Future<VoiceResult<VoiceCallStart>> start(VoiceCallRequest request);

  /// `POST calls/{id}/answer` → the same shape as [start].
  Future<VoiceResult<VoiceCallStart>> answer(String callId);

  /// `POST sessions/{id}/reconnect {handle?}` after the socket dropped or Google sent goAway (API.md «Round 2»): a new
  /// token + setup (with `sessionResumption.handle` inside) for the same session. 410 call_over / 429 = give up.
  Future<VoiceResult<VoiceCallStart>> reconnect(String sessionId, {String? handle});

  /// `POST sessions/{id}/started` after setupComplete (the server's clock for billing starts here).
  Future<void> started(String sessionId);

  /// `POST sessions/{id}/tool {name, args}` → the JSON to forward as functionResponse.response.
  Future<Map<String, dynamic>> tool(String sessionId, String name, Map<String, dynamic> args);

  /// `POST sessions/{id}/end {client_seconds, usage, transcript}`.
  Future<VoiceEndResult?> end(String sessionId,
      {required int clientSeconds, List<Map<String, dynamic>> usage = const [], List<Map<String, dynamic>> transcript = const []});

  /// `POST calls/{id}/decline {timeout}`.
  Future<void> decline(String callId, {bool timeout = false});

  /// `GET calls/incoming`.
  Future<List<IncomingVoiceCall>> incoming();
}

/// The Live socket, behind a small seam so the call's logic is tested without a network.
abstract class LiveLine {
  Future<void> get ready;
  Stream<dynamic> get stream;
  void send(String message);
  Future<void> close();
  int? get closeCode;
  String? get closeReason;
}

class WebSocketLiveLine implements LiveLine {
  WebSocketLiveLine(Uri uri) : _ws = WebSocketChannel.connect(uri);

  final WebSocketChannel _ws;

  @override
  Future<void> get ready => _ws.ready;

  @override
  Stream<dynamic> get stream => _ws.stream;

  @override
  void send(String message) => _ws.sink.add(message);

  @override
  Future<void> close() async {
    await _ws.sink.close(1000);
  }

  @override
  int? get closeCode => _ws.closeCode;

  @override
  String? get closeReason => _ws.closeReason;
}
