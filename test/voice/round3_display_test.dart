import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';
import 'package:goal_master_admin/features/voice/voice_call_cards.dart';

Map<String, dynamic> scheduleJson() => {
      'type': 'schedule',
      'title': 'ملعب رقم 1 — الأحد 29 نوفمبر',
      'date': '2026-11-29',
      'pitches': [
        {
          'name': 'ملعب رقم 1',
          'items': [
            {'start': '17:00', 'end': '18:00', 'status': 'free', 'price': 140},
            {
              'start': '18:00',
              'end': '19:00',
              'status': 'booked',
              'booking_id': 11,
              'customer': 'علي أحمد',
              'phone_last3': '777',
              'price': 140,
              'paid': 50,
              'payment': 'on_arrival'
            },
            {'start': '16:00', 'end': '17:00', 'status': 'past'},
          ]
        },
        {'name': 'فاضي', 'items': []},
      ]
    };

Widget host(List<ToolDisplay> list, {double height = 420}) => MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SizedBox(height: height, child: VoiceDisplayDeck(displays: list, onDismiss: (_) {})),
        ),
      ),
    );

void main() {
  group('Round 3 displays: parsing', () {
    test('schedule: pitches with hours sorted; empty pitches dropped; counts', () {
      final d = ToolDisplay.parse(scheduleJson()) as ScheduleDisplay;
      expect(d.date, '2026-11-29');
      expect(d.pitches, hasLength(1));
      final items = d.pitches.single.items;
      expect(items.map((s) => s.start), ['16:00', '17:00', '18:00']);
      expect(items.first.isPast, isTrue);
      final booked = items.last;
      expect(booked.isBooked, isTrue);
      expect(booked.bookingId, 11);
      expect(booked.customer, 'علي أحمد');
      expect(booked.paid, 50);
      expect(d.freeCount, 1);
      expect(d.bookedCount, 1);
      expect(ToolDisplay.parse({'type': 'schedule', 'pitches': []}), isNull);
    });

    test('bookings list', () {
      final d = ToolDisplay.parse({
        'type': 'bookings',
        'title': 'حجوزات علي أحمد',
        'items': [
          {'booking_id': 11, 'date': '2026-11-30', 'start': '18:00', 'end': '19:00', 'pitch': 'ملعب رقم 1', 'customer': 'علي أحمد', 'price': 140, 'paid': 0, 'status': 'confirmed'},
          {'nothing': true},
        ]
      }) as BookingsDisplay;
      expect(d.items, hasLength(1));
      expect(d.items.single.time, '18:00 – 19:00');
      expect(d.items.single.statusLabel, 'مؤكد');
      expect(ToolDisplay.parse({'type': 'bookings', 'items': []}), isNull);
    });

    test('booking: every status of the contract', () {
      BookingDisplay b(String status) => ToolDisplay.parse({'type': 'booking', 'status': status, 'booking_id': 11, 'customer': 'علي أحمد'}) as BookingDisplay;
      for (final s in ['preview', 'cancel_preview', 'edit_preview', 'payment_preview']) {
        expect(b(s).isPreview, isTrue, reason: s);
        expect(b(s).statusLabel, 'في انتظار تأكيدك', reason: s);
        expect(b(s).isConfirmed, isFalse, reason: '$s: no confetti');
        expect(b(s).confirmHint, isNotNull, reason: s);
      }
      expect(b('confirmed').statusLabel, 'مؤكد');
      expect(b('confirmed').isConfirmed, isTrue);
      expect(b('pending').statusLabel, 'قيد المراجعة');
      expect(b('cancelled').statusLabel, 'تم الإلغاء');
      expect(b('cancelled').isCancelled, isTrue);
      expect(b('updated').statusLabel, 'تم التعديل');
      expect(b('paid').statusLabel, 'تم تسجيل الدفعة');
      expect(b('updated').isDone && b('paid').isDone, isTrue);
      expect(b('cancelled').confirmHint, isNull);
    });

    test('booking: id-only cards parse; day label, refund, paid amount, changes', () {
      final d = ToolDisplay.parse({
        'type': 'booking',
        'status': 'edit_preview',
        'booking_id': 11,
        'pitch': 'ملعب رقم 1',
        'date': '2026-11-30',
        'day_label': 'الاثنين 30 نوفمبر',
        'start': '18:00',
        'end': '19:00',
        'price': 140,
        'paid_amount': 50,
        'refund': 90,
        'changes': [
          {'label': 'الاسم', 'from': 'Ali Ahmed', 'to': 'علي أحمد'},
          {'label': 'بلا قيم'},
        ],
        'note': 'ملاحظة',
      }) as BookingDisplay;
      expect(d.when, 'الاثنين 30 نوفمبر · 2026-11-30');
      expect(d.refund, 90);
      expect(d.paidAmount, 50);
      expect(d.changes.single.to, 'علي أحمد');
      expect(d.note, 'ملاحظة');
      expect(ToolDisplay.parse({'type': 'booking', 'booking_id': 3}), isA<BookingDisplay>());
      expect(ToolDisplay.parse({'type': 'booking'}), isNull);
    });

    test('customer card: block / unblock, previews', () {
      CustomerDisplay c(String status) => ToolDisplay.parse({'type': 'customer', 'status': status, 'name': 'علي أحمد', 'phone_last3': '777', 'bookings_count': 3}) as CustomerDisplay;
      expect(c('block_preview').isPreview && c('block_preview').blocking, isTrue);
      expect(c('block_preview').statusLabel, 'في انتظار تأكيدك');
      expect(c('blocked').statusLabel, 'تم الحظر');
      expect(c('unblock_preview').blocking, isFalse);
      expect(c('unblocked').statusLabel, 'تم إلغاء الحظر');
      expect(c('blocked').bookingsCount, 3);
      expect(ToolDisplay.parse({'type': 'customer'}), isNull);
    });

    test('a cancel replaces its preview; a schedule of the same day replaces the older one', () {
      final preview = ToolDisplay.parse({'type': 'booking', 'status': 'cancel_preview', 'booking_id': 11})!;
      final done = ToolDisplay.parse({'type': 'booking', 'status': 'cancelled', 'booking_id': 11})!;
      final s1 = ToolDisplay.parse(scheduleJson())!;
      final s2 = ToolDisplay.parse(scheduleJson())!;
      var shown = addDisplay(const [], s1);
      shown = addDisplay(shown, preview);
      shown = addDisplay(shown, done);
      expect(shown, [done, s1]);
      shown = addDisplay(shown, s2);
      expect(shown, [s2, done]);
      final block = ToolDisplay.parse({'type': 'customer', 'status': 'block_preview', 'name': 'a'})!;
      final blocked = ToolDisplay.parse({'type': 'customer', 'status': 'blocked', 'name': 'a'})!;
      expect(addDisplay(addDisplay(const [], block), blocked), [blocked]);
    });

    test('open_screen action', () {
      expect(VoiceScreenAction.parse({'type': 'open_screen', 'screen': 'wallet'}), const VoiceScreenAction(screen: 'wallet'));
      expect(VoiceScreenAction.parse({'type': 'open_screen', 'screen': 'booking', 'id': '11'}), const VoiceScreenAction(screen: 'booking', id: 11));
      expect(VoiceScreenAction.parse({'type': 'open_screen', 'screen': 'booking', 'id': null}), const VoiceScreenAction(screen: 'booking'));
      expect(VoiceScreenAction.parse({'type': 'open_screen'}), isNull);
      expect(VoiceScreenAction.parse({'type': 'call', 'screen': 'wallet'}), isNull);
      expect(VoiceScreenAction.parse(null), isNull);
    });
  });

  group('Round 3 cards render', () {
    testWidgets('schedule: free green with price, booked struck with the name, past faded; tap booked → details sheet', (tester) async {
      final d = ToolDisplay.parse(scheduleJson())!..id = 1;
      await tester.pumpWidget(host([d]));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('ملعب رقم 1 — الأحد 29 نوفمبر'), findsOneWidget);
      expect(find.text('140 د.ل'), findsOneWidget, reason: 'the free hour shows its price');
      expect(find.text('علي أحمد'), findsOneWidget, reason: 'the booked hour shows the name');
      final bookedTime = tester.widget<Text>(find.text('18:00'));
      expect(bookedTime.style!.decoration, TextDecoration.lineThrough);
      final freeTime = tester.widget<Text>(find.text('17:00'));
      expect(freeTime.style!.decoration, isNull);
      final past = tester.widget<Opacity>(find.ancestor(of: find.text('16:00'), matching: find.byType(Opacity)).first);
      expect(past.opacity, lessThan(.5));

      // A free hour only hints.
      await tester.tap(find.text('17:00'));
      await tester.pump();
      expect(find.textContaining('فاضية'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));

      // A booked hour opens its details on the phone (no tool call).
      await tester.tap(find.text('علي أحمد'));
      await tester.pumpAndSettle();
      expect(find.text('تفاصيل الحجز'), findsOneWidget);
      expect(find.text('علي أحمد · ***777'), findsOneWidget);
      expect(find.text('المدفوع 50 د.ل'), findsOneWidget);
      expect(find.text('الباقي 90 د.ل'), findsOneWidget);
      expect(find.text('رقم الحجز #11'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a wide schedule of many hours fits (scrolls) on a small phone', (tester) async {
      tester.view.physicalSize = const Size(360, 640) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final d = ToolDisplay.parse({
        'type': 'schedule',
        'date': '2026-11-29',
        'pitches': [
          for (final p in ['ملعب رقم 1', 'ملعب رقم 2'])
            {
              'name': p,
              'items': [
                for (var h = 14; h < 24; h++)
                  {'start': '$h:00', 'end': '${h + 1}:00', 'status': h.isEven ? 'free' : 'booked', 'customer': 'زبون طويل الاسم جدًا جدًا', 'price': 140}
              ]
            }
        ]
      })!
        ..id = 1;
      await tester.pumpWidget(host([d], height: 300));
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
      expect(find.text('جدول اليوم'), findsOneWidget);
      expect(find.text('ملعب رقم 2'), findsOneWidget);
    });

    testWidgets('cancel preview: «في انتظار تأكيدك», refund, no confetti; cancelled; bookings; customer', (tester) async {
      final list = [
        ToolDisplay.parse({
          'type': 'booking',
          'status': 'cancel_preview',
          'title': 'نلغي الحجز؟',
          'booking_id': 11,
          'customer': 'علي أحمد',
          'day_label': 'الاثنين 30 نوفمبر',
          'start': '18:00',
          'end': '19:00',
          'price': 140,
          'refund': 90,
          'changes': [
            {'label': 'الاسم', 'from': 'Ali Ahmed', 'to': 'علي أحمد'}
          ],
        })!
          ..id = 4,
        ToolDisplay.parse({'type': 'booking', 'status': 'cancelled', 'title': 'تم الإلغاء', 'booking_id': 12, 'start': '20:00'})!..id = 3,
        ToolDisplay.parse({
          'type': 'bookings',
          'title': 'حجوزات علي أحمد',
          'items': [
            {'booking_id': 11, 'date': '2026-11-30', 'start': '18:00', 'end': '19:00', 'pitch': 'ملعب رقم 1', 'customer': 'علي أحمد', 'price': 140, 'paid': 0, 'status': 'confirmed'}
          ]
        })!
          ..id = 2,
        ToolDisplay.parse({'type': 'customer', 'status': 'block_preview', 'name': 'علي أحمد', 'phone_last3': '777', 'bookings_count': 3})!..id = 1,
      ];
      await tester.pumpWidget(host(list));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('نلغي الحجز؟'), findsOneWidget);
      expect(find.text('في انتظار تأكيدك'), findsOneWidget);
      expect(find.text('المبلغ المسترجع 90 د.ل'), findsOneWidget);
      expect(find.text('الاثنين 30 نوفمبر'), findsOneWidget);
      expect(find.textContaining('يتلغى الحجز'), findsOneWidget);
      // The other cards, one swipe each.
      for (final expected in ['تم الإلغاء', 'حجوزات علي أحمد', 'الزبون']) {
        await tester.fling(find.byType(PageView).first, const Offset(500, 0), 1500);
        await tester.pumpAndSettle();
        expect(find.text(expected), findsWidgets, reason: expected);
      }
      expect(find.text('عنده 3 حجز'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
