import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';
import 'package:goal_master_admin/features/voice/voice_call_bubble.dart';
import 'package:goal_master_admin/features/voice/voice_call_controller.dart';
import 'package:goal_master_admin/features/voice/voice_call_screen.dart';
import 'package:goal_master_admin/features/voice/voice_session_models.dart';

import 'voice_call_controller_test.dart' show FakeAudio, FakeBackend;

void main() {
  late GlobalKey<NavigatorState> nav;
  late List<VoiceScreenAction> opened;

  setUp(() {
    nav = GlobalKey<NavigatorState>();
    opened = [];
    VoiceCallUi.reset();
  });

  tearDown(() => VoiceCallController.active.value = null);

  /// A call already picked up (the line itself is not under test here).
  VoiceCallController liveCall({int seconds = 65}) {
    final c = VoiceCallController(
      const VoiceCallRequest(purpose: 'manager_assistant'),
      backend: FakeBackend(),
      audio: FakeAudio(),
      rings: false,
      toneWaits: false,
    );
    c.debugUpdate(() {
      c.phase = VoiceCallPhase.live;
      c.seconds = seconds;
    });
    VoiceCallController.active.value = c;
    return c;
  }

  Widget app() => MaterialApp(
        navigatorKey: nav,
        builder: (context, child) => VoiceBubbleHost(navigatorKey: nav, onOpenScreen: opened.add, child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('صفحة ثانية')))),
                child: const Text('افتح'),
              ),
            ),
          ),
        ),
      );

  // A pushed route is offstage on its first frame: two pumps.
  // The bubble shows on the frame after the call screen is gone.
  Future<void> frames(WidgetTester tester, [int ms = 600]) async {
    await tester.pump();
    await tester.pump(Duration(milliseconds: ms));
    await tester.pump();
  }

  Future<void> end(WidgetTester tester, VoiceCallController c) async {
    unawaited(c.hangUp()); // no line, no audio, no session: it ends in microtasks
    await frames(tester, 3000);
    await frames(tester, 3000);
    await tester.pumpWidget(const SizedBox());
  }

  final bubble = find.byType(VoiceCallBubble);
  final screen = find.byType(VoiceCallScreen);

  testWidgets('no call, no bubble; a call without its screen floats over every route: timer, mute, hang up', (tester) async {
    await tester.pumpWidget(app());
    expect(bubble, findsNothing);

    final c = liveCall();
    await frames(tester);
    expect(bubble, findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);

    await tester.tap(find.text('افتح'));
    await frames(tester);
    expect(find.text('صفحة ثانية'), findsOneWidget);
    expect(bubble, findsOneWidget, reason: 'above the app navigator, so over every route');

    await tester.tap(find.byKey(const ValueKey('voice-bubble-mute')));
    await frames(tester, 100);
    expect(c.muted, isTrue);

    await tester.tap(find.byKey(const ValueKey('voice-bubble-hangup')));
    await frames(tester, 100);
    expect(c.isOn, isFalse);
    expect(find.text('انتهت المكالمة'), findsOneWidget, reason: 'the bubble says it a moment');
    await frames(tester, 3000);
    expect(bubble, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('«تصغير», back and a swipe down shrink the call; the call goes on; tapping the bubble brings it back', (tester) async {
    await tester.pumpWidget(app());
    final c = liveCall();
    openVoiceCallScreen(nav.currentState!, c);
    await frames(tester);
    expect(screen, findsOneWidget);
    expect(bubble, findsNothing, reason: 'no bubble over the call screen itself');

    await tester.tap(find.byKey(const ValueKey('voice-minimize')));
    await frames(tester);
    expect(screen, findsNothing);
    expect(bubble, findsOneWidget);
    expect(c.isOn, isTrue, reason: 'leaving the screen never ends the call');
    expect(VoiceCallController.active.value, same(c));

    await tester.tap(find.byKey(const ValueKey('voice-bubble-expand')));
    await frames(tester);
    expect(screen, findsOneWidget);
    expect(bubble, findsNothing);

    // Android back while the line is open: the bubble, not the end of the call.
    await tester.binding.handlePopRoute();
    await frames(tester);
    expect(screen, findsNothing);
    expect(bubble, findsOneWidget);
    expect(c.isOn, isTrue);

    await tester.tap(find.byKey(const ValueKey('voice-bubble-expand')));
    await frames(tester);
    await tester.fling(find.text('كابتن أيوب').first, const Offset(0, 300), 1200);
    await frames(tester);
    expect(screen, findsNothing);
    expect(bubble, findsOneWidget);
    await end(tester, c);
  });

  testWidgets('the bubble can be dragged and settles on the nearest side', (tester) async {
    await tester.pumpWidget(app());
    final c = liveCall();
    await frames(tester);
    final before = tester.getTopLeft(find.byKey(const ValueKey('voice-bubble-expand')));
    await tester.drag(find.text('1:05'), const Offset(-500, 300));
    await frames(tester);
    final after = tester.getTopLeft(find.byKey(const ValueKey('voice-bubble-expand')));
    expect(after.dy, greaterThan(before.dy));
    expect(after.dx, lessThan(before.dx));
    expect(VoiceCallUi.bubblePosition, isNotNull);
    expect(VoiceCallUi.bubblePosition!.dx, lessThan(20), reason: 'settled on the left side');
    await end(tester, c);
  });

  testWidgets('cards that arrive while minimized: a badge and a peek; going back marks them seen', (tester) async {
    await tester.pumpWidget(app());
    final c = liveCall();
    c.debugUpdate(() => c.displays = [ToolDisplay.parse({'type': 'booking', 'title': 'تم الحجز', 'booking_id': 1})!..id = 1]);
    openVoiceCallScreen(nav.currentState!, c);
    await frames(tester);
    await tester.tap(find.byKey(const ValueKey('voice-minimize')));
    await frames(tester);
    expect(find.byKey(const ValueKey('voice-bubble-badge')), findsNothing, reason: 'seen on the call screen');

    final schedule = ToolDisplay.parse({
      'type': 'schedule',
      'title': 'ملعب رقم 1 — الأحد 29 نوفمبر',
      'date': '2026-11-29',
      'pitches': [
        {
          'name': 'ملعب رقم 1',
          'items': [
            {'start': '17:00', 'status': 'free'}
          ]
        }
      ]
    })!
      ..id = 2;
    c.debugUpdate(() => c.displays = addDisplay(c.displays, schedule));
    await frames(tester);
    expect(find.byKey(const ValueKey('voice-bubble-badge')), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('ملعب رقم 1 — الأحد 29 نوفمبر'), findsOneWidget, reason: 'the peek');

    await tester.tap(find.byKey(const ValueKey('voice-bubble-peek')));
    await frames(tester);
    expect(screen, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('voice-minimize')));
    await frames(tester);
    expect(find.byKey(const ValueKey('voice-bubble-badge')), findsNothing);
    await frames(tester, 5000); // the peek's timer
    await end(tester, c);
  });

  testWidgets('open_screen: the call shrinks to the bubble, then the screen opens', (tester) async {
    await tester.pumpWidget(app());
    final c = liveCall();
    openVoiceCallScreen(nav.currentState!, c);
    await frames(tester);
    c.debugEmitAction(const VoiceScreenAction(screen: 'wallet'));
    await frames(tester);
    expect(opened, [const VoiceScreenAction(screen: 'wallet')]);
    expect(screen, findsNothing);
    expect(bubble, findsOneWidget);
    expect(c.isOn, isTrue);
    await end(tester, c);
  });

  testWidgets('a call that ends with its screen open leaves no bubble behind', (tester) async {
    await tester.pumpWidget(app());
    final c = liveCall();
    openVoiceCallScreen(nav.currentState!, c);
    await frames(tester);
    unawaited(c.hangUp());
    await frames(tester, 3000); // the screen closes itself after «انتهت المكالمة»
    await frames(tester, 600);
    expect(screen, findsNothing);
    expect(bubble, findsNothing);
    await frames(tester, 3000);
    await tester.pumpWidget(const SizedBox());
  });
}
