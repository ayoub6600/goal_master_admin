import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/core/databases/api/api_consumer.dart';
import 'package:goal_master_admin/features/voice/manager_voice_card.dart';
import 'package:goal_master_admin/features/voice/voice_api.dart';
import 'package:goal_master_admin/features/voice/voice_models.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';

class FakeApi implements ApiConsumer {
  final Map<String, dynamic> routes = {};
  final List<(String, String, dynamic)> requests = [];

  dynamic _answer(String method, String path, dynamic data) {
    requests.add((method, path, data));
    return routes['$method $path'] ?? <String, dynamic>{'data': <String, dynamic>{}};
  }

  @override
  Future get(String path, {Object? data, Map<String, dynamic>? queryParameters}) async => _answer('GET', path, data);

  @override
  Future post(String path, {dynamic data, Map<String, dynamic>? queryParameters, bool isFormData = true}) async => _answer('POST', path, data);

  @override
  Future put(String path, {dynamic data, Map<String, dynamic>? queryParameters, bool isFormData = true}) async => _answer('PUT', path, data);

  @override
  Future patch(String path, {dynamic data, Map<String, dynamic>? queryParameters, bool isFormData = true}) async => _answer('PATCH', path, data);

  @override
  Future delete(String path, {Object? data, Map<String, dynamic>? queryParameters}) async => _answer('DELETE', path, data);
}

Map<String, dynamic> activeConfig() => {
      'enabled': true,
      'can_call': true,
      'price': 30,
      'plan': {
        'active': true,
        'ends_at': '2026-12-28T00:00:00Z',
        'minutes_limit': 120,
        'minutes_used': 45,
        'minutes_today': 5,
        'daily_minutes': 20,
      },
      'branch_id': 7,
    };

void main() {
  group('ManagerVoiceConfig', () {
    test('an active plan: minutes left this month and today', () {
      final c = ManagerVoiceConfig.fromJson({'data': activeConfig()});
      expect(c.enabled, isTrue);
      expect(c.plan.active, isTrue);
      expect(c.plan.minutesLeft, 75);
      expect(c.plan.todayLeft, 15);
      expect(c.plan.usedShare, closeTo(.375, .001));
      expect(c.statusLine, startsWith('باقي 75 دقيقة هذا الشهر'));
      expect(c.todayLine, 'اليوم 5 من 20 دقيقة');
      expect(c.branchId, 7);
      expect(c.needsPlan, isFalse);
    });

    test('no plan yet: the price to subscribe', () {
      final c = ManagerVoiceConfig.fromJson({
        'enabled': true,
        'can_call': false,
        'reason': 'اشترك في الباقة باش تكلّم كابتن أيوب',
        'price': '30',
        'plan': {'active': false},
        'monthly_minutes': 120,
      });
      expect(c.needsPlan, isTrue);
      expect(c.price, 30);
      expect(c.statusLine, 'اشترك بـ 30 د.ل/شهر — 120 دقيقة');
      expect(c.todayLine, isNull);
      expect(ManagerVoiceConfig.fromJson(null).enabled, isFalse);
    });

    test('the server shape: reason code + Arabic message, branches list', () {
      final c = ManagerVoiceConfig.fromJson({
        'success': true,
        'enabled': true,
        'reason': 'no_plan',
        'message': 'اشترك في باقة المساعد الصوتي باش تكلّم كابتن أيوب.',
        'plan': {'active': false, 'minutes_limit': 120, 'daily_minutes': 20, 'minutes_used': 0, 'minutes_today': 0},
        'price': 30.0,
        'monthly_minutes': 120,
        'can_call': false,
        'branches': [12, 13],
      });
      expect(c.reasonCode, 'no_plan');
      expect(c.reason, startsWith('اشترك'));
      expect(c.needsPlan, isTrue);
      expect(c.branchId, 12);
      expect(c.dailyMinutes, 20);
      final cap = ManagerVoiceConfig.fromJson({'enabled': true, 'reason': 'daily_minutes_used', 'message': 'كمّلت دقائق اليوم', 'plan': {'active': true}, 'can_call': false});
      expect(cap.needsPlan, isFalse);
      expect(cap.reason, 'كمّلت دقائق اليوم');
    });

    test('a daily cap reached leaves at most the month', () {
      const p = ManagerVoicePlan(active: true, minutesLimit: 10, minutesUsed: 8, minutesToday: 25, dailyMinutes: 20);
      expect(p.minutesLeft, 2);
      expect(p.todayLeft, 0);
    });

    test('managers are not charged per minute: no cost line', () {
      expect(voiceCostLine(60, 0), '');
      expect(voiceMoney(30), '30');
    });
  });

  group('manager API', () {
    test('sessions go to manager/voice with the branch', () async {
      final api = FakeApi();
      api.routes['POST manager/voice/sessions'] = {
        'data': {
          'session_id': 's1',
          'call': {'token': 't', 'ws_url': 'wss://g/ws', 'setup': {'model': 'm'}, 'max_seconds': 600}
        }
      };
      final res = await VoiceApi(api).start(const VoiceCallRequest(purpose: 'manager_assistant', branchId: 7));
      expect(res.ok, isTrue);
      expect(res.data!.maxSeconds, 600);
      expect(res.data!.socketUri.queryParameters['access_token'], 't');
      final body = api.requests.single.$3 as Map;
      expect(body['purpose'], 'manager_assistant');
      expect(body['branch_id'], 7);
    });

    test('incoming venue-approval rings, answer and decline paths', () async {
      final api = FakeApi();
      api.routes['GET manager/voice/calls/incoming'] = {
        'data': [
          {'call_id': '31', 'purpose': 'venue_approval', 'title': 'كابتن أيوب'}
        ]
      };
      final voice = VoiceApi(api);
      final calls = await voice.incoming();
      expect(calls.single.purpose, 'venue_approval');
      expect(calls.single.subtitle, contains('الدفع عند الوصول'));
      await voice.decline('31', timeout: true);
      expect(api.requests.last.$2, 'manager/voice/calls/31/decline');
      expect(api.requests.last.$3, {'timeout': true});
      await voice.answer('31');
      expect(api.requests.last.$2, 'manager/voice/calls/31/answer');
    });

    test('subscribe posts plan/subscribe', () async {
      final api = FakeApi();
      expect((await VoiceApi(api).subscribe()).ok, isTrue);
      expect(api.requests.single.$2, 'manager/voice/plan/subscribe');
    });
  });

  group('home card', () {
    Future<FakeApi> pump(WidgetTester tester, Map<String, dynamic> config) async {
      final api = FakeApi()..routes['GET manager/voice/config'] = {'data': config};
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ManagerVoiceCard(api: VoiceApi(api)))));
      await tester.pump();
      await tester.pump();
      return api;
    }

    testWidgets('hidden while the assistant is off for this manager', (tester) async {
      await pump(tester, {'enabled': false});
      expect(find.textContaining('مساعدك الصوتي'), findsNothing);
    });

    testWidgets('active plan: minutes and «كلّم كابتن أيوب»', (tester) async {
      await pump(tester, activeConfig());
      expect(find.text('كابتن أيوب — مساعدك الصوتي'), findsOneWidget);
      expect(find.textContaining('باقي 75 دقيقة'), findsOneWidget);
      expect(find.text('اليوم 5 من 20 دقيقة'), findsOneWidget);
      expect(find.text('كلّم كابتن أيوب'), findsOneWidget);
    });

    testWidgets('no plan: subscribe asks to confirm the price first', (tester) async {
      final api = await pump(tester, {
        'enabled': true,
        'can_call': false,
        'price': 30,
        'monthly_minutes': 120,
        'daily_minutes': 20,
        'plan': {'active': false},
      });
      await tester.tap(find.text('اشترك بـ 30 د.ل/شهر'));
      await tester.pumpAndSettle();
      expect(find.textContaining('سعر الباقة 30 د.ل للشهر'), findsOneWidget);
      await tester.tap(find.text('مش توا'));
      await tester.pumpAndSettle();
      expect(api.requests.where((r) => r.$2 == 'manager/voice/plan/subscribe'), isEmpty);
    });
  });
}
