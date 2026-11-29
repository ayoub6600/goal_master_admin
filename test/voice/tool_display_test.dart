import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';
import 'package:goal_master_admin/features/voice/voice_call_cards.dart';

void main() {
  group('display parsing (API.md «Round 2»)', () {
    test('venues', () {
      final d = ToolDisplay.parse({
        'type': 'venues',
        'title': 'ملاعب قريبة منك',
        'items': [
          {'id': 2, 'name': 'الجدار الرياضي', 'image': 'https://x/a.jpg', 'sports': ['كرة قدم', 'بادل'], 'price_from': '120', 'area': 'تاجوراء'},
          {'name': ''},
          {'id': 3, 'name': 'بلا صورة', 'image': 'javascript:alert(1)'},
        ]
      }) as VenuesDisplay;
      expect(d.title, 'ملاعب قريبة منك');
      expect(d.items, hasLength(2));
      expect(d.items.first.priceFrom, 120);
      expect(d.items.first.sports, ['كرة قدم', 'بادل']);
      expect(d.items.last.image, isNull, reason: 'only http(s) images load');
    });

    test('photos, slots, booking; unknown or empty is null', () {
      final p = ToolDisplay.parse({'type': 'photos', 'images': ['https://x/1.jpg', 'file:///etc/passwd', {'url': 'https://x/2.jpg'}]}) as PhotosDisplay;
      expect(p.images, ['https://x/1.jpg', 'https://x/2.jpg']);
      final s = ToolDisplay.parse({
        'type': 'slots',
        'date': '2026-11-30',
        'items': [
          {'start': '20:00', 'end': '21:00', 'price': 140, 'service': 'ملعب رقم 1'}
        ]
      }) as SlotsDisplay;
      expect(s.items.single.time, '20:00 – 21:00');
      final b = ToolDisplay.parse({
        'type': 'booking',
        'title': 'تم الحجز ✅',
        'booking_id': 123,
        'venue': 'الجدار الرياضي',
        'date': '2026-11-30',
        'start': '20:00',
        'end': '21:00',
        'price': 140,
        'payment': 'on_arrival',
        'status': 'confirmed'
      }) as BookingDisplay;
      expect(b.isConfirmed, isTrue);
      expect(b.paymentLabel, 'الدفع عند الوصول');
      expect(ToolDisplay.parse({'type': 'weather'}), isNull);
      expect(ToolDisplay.parse({'type': 'venues', 'items': []}), isNull);
      expect(ToolDisplay.parse(null), isNull);
    });

    test('manager preview: details, «في انتظار التأكيد», partial payment', () {
      final b = ToolDisplay.parse({
        'type': 'booking',
        'status': 'preview',
        'title': 'تفاصيل الحجز — نأكد؟',
        'venue': 'الجدار',
        'customer': 'أحمد',
        'phone_last3': '456',
        'date': '2026-12-01',
        'start': '19:00',
        'end': '20:00',
        'price': 150,
        'payment': 'partial',
        'paid_amount': 50,
      }) as BookingDisplay;
      expect(b.isPreview, isTrue);
      expect(b.statusLabel, 'في انتظار التأكيد');
      expect(b.paymentLabel, 'مدفوع 50 د.ل');
      expect(b.customer, 'أحمد');
    });
  });

  test('splitToolDisplay strips display for Gemini and keeps every other field', () {
    final r = {'ok': true, 'venues': [1], 'display': {'type': 'photos', 'images': ['https://x/1.jpg']}};
    final split = splitToolDisplay(r);
    expect(split.forModel, {'ok': true, 'venues': [1]});
    expect(split.display, isA<PhotosDisplay>());
    expect(r.containsKey('display'), isTrue, reason: 'the original is not mutated');
    final plain = splitToolDisplay({'ok': true});
    expect(plain.display, isNull);
    expect(plain.forModel, {'ok': true});
  });

  test('a confirmed booking replaces its preview; newest first; at most 6', () {
    final venues = ToolDisplay.parse({'type': 'venues', 'items': [{'name': 'a'}]})!;
    final preview = ToolDisplay.parse({'type': 'booking', 'status': 'preview', 'venue': 'a'})!;
    final confirmed = ToolDisplay.parse({'type': 'booking', 'status': 'confirmed', 'venue': 'a', 'booking_id': 5})!;
    var shown = addDisplay(const [], venues);
    shown = addDisplay(shown, preview);
    expect(shown, [preview, venues]);
    shown = addDisplay(shown, confirmed);
    expect(shown, [confirmed, venues]);
    for (var i = 0; i < 10; i++) {
      shown = addDisplay(shown, ToolDisplay.parse({'type': 'photos', 'images': ['https://x/$i.jpg']})!);
    }
    expect(shown, hasLength(6));
  });

  testWidgets('the cards render (venues, slots, preview + confirmed booking) without overflow', (tester) async {
    final list = [
      ToolDisplay.parse({'type': 'booking', 'status': 'confirmed', 'title': 'تم الحجز ✅', 'venue': 'الجدار', 'date': '2026-11-30', 'start': '20:00', 'end': '21:00', 'price': 140, 'payment': 'wallet', 'booking_id': 9})!..id = 3,
      ToolDisplay.parse({'type': 'slots', 'title': 'الجدار — غدوة', 'date': '2026-11-30', 'items': [for (var i = 0; i < 8; i++) {'start': '${10 + i}:00', 'end': '${11 + i}:00', 'price': 140}]})!..id = 2,
      ToolDisplay.parse({'type': 'venues', 'items': [{'id': 1, 'name': 'الجدار', 'sports': ['كرة قدم'], 'price_from': 120}]})!..id = 1,
    ];
    ToolDisplay? dismissed;
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SizedBox(height: 300, child: VoiceDisplayDeck(displays: list, onDismiss: (d) => dismissed = d)),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('تم الحجز ✅'), findsOneWidget);
    expect(find.text('مؤكد'), findsOneWidget);
    expect(find.textContaining('رقم الحجز #9'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2)); // the confetti ends
    await tester.drag(find.byType(PageView).first, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(find.text('الجدار — غدوة'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    expect(dismissed, isNotNull);
  });
}
