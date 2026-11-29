import 'package:goal_master_admin/features/voice/voice_session_models.dart';

// What the call screen shows while Captain Ayoub talks (API.md «Round 2»): a tool result MAY carry a `display` object;
// the phone renders it as cards and removes it before the result goes to Gemini. Pure Dart, unit-tested.

/// One card set over the call screen. [id] grows with every display of the call (newest = highest).
sealed class ToolDisplay {
  ToolDisplay({required this.title});

  final String? title;
  int id = 0;

  /// The display from a tool result's `display` object; null for anything unknown or empty.
  static ToolDisplay? parse(Object? raw) {
    final j = voiceMap(raw);
    final title = voiceStr(j['title']);
    switch (voiceStr(j['type'])) {
      case 'venues':
        final items = _list(j['items']).map(VenueCard.fromJson).whereType<VenueCard>().toList();
        return items.isEmpty ? null : VenuesDisplay(title: title, items: items);
      case 'photos':
        final images = _list(j['images']).map((e) => e is Map ? displayImageUrl(e['url'] ?? e['image']) : displayImageUrl(e)).whereType<String>().toList();
        return images.isEmpty ? null : PhotosDisplay(title: title, images: images);
      case 'slots':
        final items = _list(j['items']).map(SlotCard.fromJson).whereType<SlotCard>().toList();
        return items.isEmpty ? null : SlotsDisplay(title: title, date: voiceStr(j['date']), items: items);
      case 'booking':
        return BookingDisplay.fromJson(j, title);
      case 'schedule':
        return ScheduleDisplay.fromJson(j, title);
      case 'bookings':
        final items = _list(j['items']).map(BookingRow.fromJson).whereType<BookingRow>().toList();
        return items.isEmpty ? null : BookingsDisplay(title: title, items: items);
      case 'customer':
        return CustomerDisplay.fromJson(j, title);
    }
    return null;
  }
}

List<Object?> _list(Object? v) => v is List ? v : const [];

/// An image the card may load: http(s) only (never file:, data: or a bare path).
String? displayImageUrl(Object? v) {
  final s = voiceStr(v)?.trim();
  if (s == null) return null;
  final u = Uri.tryParse(s);
  if (u == null || !(u.scheme == 'https' || u.scheme == 'http') || u.host.isEmpty) return null;
  return s;
}

/// «140» / «12.5» — prices without trailing zeros.
String displayMoney(num v) {
  final s = v.toStringAsFixed(2);
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}

num? _num(Object? v) => v is num ? v : num.tryParse('${v ?? ''}');

class VenueCard {
  final int? id;
  final String name;
  final String? image;
  final List<String> sports;
  final num? priceFrom;
  final String? area;

  const VenueCard({this.id, required this.name, this.image, this.sports = const [], this.priceFrom, this.area});

  static VenueCard? fromJson(Object? raw) {
    final j = voiceMap(raw);
    final name = voiceStr(j['name']);
    if (name == null) return null;
    return VenueCard(
      id: j['id'] == null ? null : voiceInt(j['id']),
      name: name,
      image: displayImageUrl(j['image']),
      sports: _list(j['sports']).map(voiceStr).whereType<String>().toList(),
      priceFrom: _num(j['price_from']),
      area: voiceStr(j['area']),
    );
  }
}

class VenuesDisplay extends ToolDisplay {
  VenuesDisplay({super.title, required this.items});

  final List<VenueCard> items;
}

class PhotosDisplay extends ToolDisplay {
  PhotosDisplay({super.title, required this.images});

  final List<String> images;
}

class SlotCard {
  final String start;
  final String? end;
  final num? price;
  final String? service;

  const SlotCard({required this.start, this.end, this.price, this.service});

  static SlotCard? fromJson(Object? raw) {
    final j = voiceMap(raw);
    final start = voiceStr(j['start']);
    if (start == null) return null;
    return SlotCard(start: start, end: voiceStr(j['end']), price: _num(j['price']), service: voiceStr(j['service']));
  }

  String get time => end == null ? start : '$start – $end';
}

class SlotsDisplay extends ToolDisplay {
  SlotsDisplay({super.title, this.date, required this.items});

  final String? date;
  final List<SlotCard> items;
}

/// A booking (API.md «Round 2» + «Round 3»). `status`: confirmed | pending | preview (before «أكد») | cancel_preview |
/// cancelled | edit_preview | updated | payment_preview | paid. Every `*_preview` waits for «نأكد؟» and changes nothing.
class BookingDisplay extends ToolDisplay {
  BookingDisplay({
    super.title,
    this.bookingId,
    this.venue,
    this.pitch,
    this.customer,
    this.phoneLast3,
    this.date,
    this.dayLabel,
    this.start,
    this.end,
    this.price,
    this.payment,
    this.paidAmount,
    this.refund,
    this.changes = const [],
    this.note,
    this.status = 'confirmed',
  });

  final int? bookingId;
  final String? venue;
  final String? pitch;
  final String? customer;
  final String? phoneLast3;
  final String? date;
  final String? dayLabel; // «الاثنين 30 نوفمبر»
  final String? start;
  final String? end;
  final num? price;
  final String? payment; // wallet | on_arrival | paid | partial
  final num? paidAmount;
  final num? refund;
  final List<BookingChange> changes;
  final String? note;
  final String status;

  static BookingDisplay? fromJson(Map<String, dynamic> j, String? title) {
    final venue = voiceStr(j['venue']), date = voiceStr(j['date']), start = voiceStr(j['start']);
    final id = j['booking_id'] == null ? null : voiceInt(j['booking_id']);
    final customer = voiceStr(j['customer']);
    if (venue == null && date == null && start == null && id == null && customer == null) return null;
    return BookingDisplay(
      title: title,
      bookingId: id,
      venue: venue,
      pitch: voiceStr(j['pitch']),
      customer: customer,
      phoneLast3: voiceStr(j['phone_last3']),
      date: date,
      dayLabel: voiceStr(j['day_label']),
      start: start,
      end: voiceStr(j['end']),
      price: _num(j['price']),
      payment: voiceStr(j['payment']),
      paidAmount: _num(j['paid_amount']),
      refund: _num(j['refund']),
      changes: _list(j['changes']).map(BookingChange.fromJson).whereType<BookingChange>().toList(),
      note: voiceStr(j['note']),
      status: voiceStr(j['status']) ?? 'confirmed',
    );
  }

  /// Waiting for «أكد»: `preview` and every `*_preview`.
  bool get isPreview => status == 'preview' || status.endsWith('_preview');

  /// A new booking that just went through: the only state with confetti.
  bool get isConfirmed => status == 'confirmed';

  bool get isCancelled => status == 'cancelled';

  /// Done and fine: confirmed, updated, paid.
  bool get isDone => status == 'confirmed' || status == 'updated' || status == 'paid';

  String? get time => start == null ? null : (end == null ? start : '$start – $end');

  /// «الاثنين 30 نوفمبر · 2026-11-30» (the weekday is what the manager checks after midnight), or the date alone.
  String? get when {
    if (dayLabel == null) return date;
    if (date == null || dayLabel!.contains(date!)) return dayLabel;
    return '$dayLabel · $date';
  }

  /// The payment in words.
  String? get paymentLabel {
    switch (payment) {
      case 'wallet':
        return 'من المحفظة';
      case 'on_arrival':
        return 'الدفع عند الوصول';
      case 'paid':
        return 'مدفوع';
      case 'partial':
        return paidAmount == null ? 'مدفوع جزئيًا' : 'مدفوع ${displayMoney(paidAmount!)} د.ل';
    }
    return null;
  }

  String get statusLabel {
    if (isPreview) return voiceAwaitingConfirm;
    switch (status) {
      case 'confirmed':
        return 'مؤكد';
      case 'cancelled':
        return 'تم الإلغاء';
      case 'updated':
        return 'تم التعديل';
      case 'paid':
        return 'تم تسجيل الدفعة';
    }
    return 'قيد المراجعة';
  }

  /// Under a preview: what saying «أكّد» will do.
  String? get confirmHint {
    switch (status) {
      case 'preview':
        return 'قول «أكّد» لكابتن أيوب باش يتم الحجز';
      case 'cancel_preview':
        return 'قول «أكّد» لكابتن أيوب باش يتلغى الحجز';
      case 'edit_preview':
        return 'قول «أكّد» لكابتن أيوب باش يتم التعديل';
      case 'payment_preview':
        return 'قول «أكّد» لكابتن أيوب باش تتسجل الدفعة';
    }
    return isPreview ? 'قول «أكّد» لكابتن أيوب باش يتم' : null;
  }
}

/// «في انتظار تأكيدك»: every `*_preview` card (API.md «Round 3»).
const voiceAwaitingConfirm = 'في انتظار تأكيدك';

/// One field an edit changes: «الاسم: Ali Ahmed → علي أحمد».
class BookingChange {
  final String label;
  final String? from;
  final String? to;

  const BookingChange({required this.label, this.from, this.to});

  static BookingChange? fromJson(Object? raw) {
    final j = voiceMap(raw);
    final label = voiceStr(j['label']);
    final from = voiceStr(j['from']), to = voiceStr(j['to']);
    if (label == null || (from == null && to == null)) return null;
    return BookingChange(label: label, from: from, to: to);
  }
}

/// One hour of the day's grid: free (green), booked (struck through, with the name), past (faded).
class ScheduleSlot {
  final String start;
  final String? end;
  final String status; // free | booked | past
  final int? bookingId;
  final String? customer;
  final String? phoneLast3;
  final num? price;
  final num? paid;
  final String? payment;

  const ScheduleSlot({
    required this.start,
    this.end,
    this.status = 'free',
    this.bookingId,
    this.customer,
    this.phoneLast3,
    this.price,
    this.paid,
    this.payment,
  });

  static ScheduleSlot? fromJson(Object? raw) {
    final j = voiceMap(raw);
    final start = voiceStr(j['start']);
    if (start == null) return null;
    return ScheduleSlot(
      start: start,
      end: voiceStr(j['end']),
      status: voiceStr(j['status']) ?? 'free',
      bookingId: j['booking_id'] == null ? null : voiceInt(j['booking_id']),
      customer: voiceStr(j['customer']),
      phoneLast3: voiceStr(j['phone_last3']),
      price: _num(j['price']),
      paid: _num(j['paid']),
      payment: voiceStr(j['payment']),
    );
  }

  bool get isFree => status == 'free';
  bool get isBooked => status == 'booked';
  bool get isPast => status == 'past';

  String get time => end == null ? start : '$start – $end';
}

class SchedulePitch {
  final String name;
  final List<ScheduleSlot> items;

  const SchedulePitch({required this.name, required this.items});

  static SchedulePitch? fromJson(Object? raw) {
    final j = voiceMap(raw);
    final items = _list(j['items']).map(ScheduleSlot.fromJson).whereType<ScheduleSlot>().toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    if (items.isEmpty) return null;
    return SchedulePitch(name: voiceStr(j['name']) ?? 'الملعب', items: items);
  }
}

/// `show_schedule`: the day's hour grid per pitch.
class ScheduleDisplay extends ToolDisplay {
  ScheduleDisplay({super.title, this.date, required this.pitches});

  final String? date;
  final List<SchedulePitch> pitches;

  static ScheduleDisplay? fromJson(Map<String, dynamic> j, String? title) {
    final pitches = _list(j['pitches']).map(SchedulePitch.fromJson).whereType<SchedulePitch>().toList();
    if (pitches.isEmpty) return null;
    return ScheduleDisplay(title: title, date: voiceStr(j['date']), pitches: pitches);
  }

  int get freeCount => pitches.fold(0, (n, p) => n + p.items.where((s) => s.isFree).length);
  int get bookedCount => pitches.fold(0, (n, p) => n + p.items.where((s) => s.isBooked).length);
}

/// One line of `find_booking`'s matches.
class BookingRow {
  final int? bookingId;
  final String? date;
  final String? start;
  final String? end;
  final String? pitch;
  final String? customer;
  final num? price;
  final num? paid;
  final String? status;

  const BookingRow({this.bookingId, this.date, this.start, this.end, this.pitch, this.customer, this.price, this.paid, this.status});

  static BookingRow? fromJson(Object? raw) {
    final j = voiceMap(raw);
    final id = j['booking_id'] == null ? null : voiceInt(j['booking_id']);
    final date = voiceStr(j['date']), start = voiceStr(j['start']);
    if (id == null && date == null && start == null) return null;
    return BookingRow(
      bookingId: id,
      date: date,
      start: start,
      end: voiceStr(j['end']),
      pitch: voiceStr(j['pitch']),
      customer: voiceStr(j['customer']),
      price: _num(j['price']),
      paid: _num(j['paid']),
      status: voiceStr(j['status']),
    );
  }

  String? get time => start == null ? null : (end == null ? start : '$start – $end');

  bool get isCancelled => status == 'cancelled' || status == 'canceled';

  String? get statusLabel {
    switch (status) {
      case null:
        return null;
      case 'confirmed':
        return 'مؤكد';
      case 'cancelled':
      case 'canceled':
        return 'ملغي';
      case 'waiting_your_decision':
      case 'pending':
      case 'waiting_venue':
        return 'في انتظار القرار';
      case 'done':
        return 'خلص';
    }
    return null;
  }
}

/// `find_booking`: the bookings that match.
class BookingsDisplay extends ToolDisplay {
  BookingsDisplay({super.title, required this.items});

  final List<BookingRow> items;
}

/// `block_customer` / `unblock_customer`: status block_preview | blocked | unblock_preview | unblocked.
class CustomerDisplay extends ToolDisplay {
  CustomerDisplay({super.title, required this.name, this.phoneLast3, this.bookingsCount, this.reason, this.status = 'blocked'});

  final String name;
  final String? phoneLast3;
  final int? bookingsCount;
  final String? reason;
  final String status;

  static CustomerDisplay? fromJson(Map<String, dynamic> j, String? title) {
    final name = voiceStr(j['name']);
    if (name == null) return null;
    return CustomerDisplay(
      title: title,
      name: name,
      phoneLast3: voiceStr(j['phone_last3']),
      bookingsCount: j['bookings_count'] == null ? null : voiceInt(j['bookings_count']),
      reason: voiceStr(j['reason']),
      status: voiceStr(j['status']) ?? 'blocked',
    );
  }

  bool get isPreview => status.endsWith('_preview');

  /// Blocked (or about to be).
  bool get blocking => status.startsWith('block');

  String get statusLabel {
    if (isPreview) return voiceAwaitingConfirm;
    return blocking ? 'تم الحظر' : 'تم إلغاء الحظر';
  }

  String? get confirmHint => !isPreview
      ? null
      : (blocking ? 'قول «أكّد» لكابتن أيوب باش ينحظر الزبون' : 'قول «أكّد» لكابتن أيوب باش ينفك الحظر');
}

/// `action: {type: "open_screen", screen, id?}` in a tool result (API.md «Round 3»): the phone shrinks the call to a
/// bubble and opens that screen of the app.
class VoiceScreenAction {
  const VoiceScreenAction({required this.screen, this.id});

  final String screen;
  final int? id;

  static VoiceScreenAction? parse(Object? raw) {
    final j = voiceMap(raw);
    if (voiceStr(j['type']) != 'open_screen') return null;
    final screen = voiceStr(j['screen'])?.trim();
    if (screen == null || screen.isEmpty) return null;
    final id = j['id'] == null ? null : voiceInt(j['id'], -1);
    return VoiceScreenAction(screen: screen, id: id == null || id < 0 ? null : id);
  }

  @override
  bool operator ==(Object other) => other is VoiceScreenAction && other.screen == screen && other.id == id;

  @override
  int get hashCode => Object.hash(screen, id);

  @override
  String toString() => 'open_screen($screen${id == null ? '' : ', $id'})';
}

/// The tool result split in two: what goes to Gemini (without `display`) and what the screen shows.
({Map<String, dynamic> forModel, ToolDisplay? display}) splitToolDisplay(Map<String, dynamic> result) {
  if (!result.containsKey('display')) return (forModel: result, display: null);
  final forModel = Map<String, dynamic>.from(result)..remove('display');
  return (forModel: forModel, display: ToolDisplay.parse(result['display']));
}

/// The cards on screen, newest first: a booking replaces the earlier booking card (the preview the manager just
/// confirmed, or the same booking), a schedule replaces the same day's schedule, a customer card the same customer's
/// card or a preview, and at most [max] stay.
List<ToolDisplay> addDisplay(List<ToolDisplay> shown, ToolDisplay d, {int max = 6}) {
  final rest = shown.where((s) {
    if (d is BookingDisplay && s is BookingDisplay) {
      return !(s.isPreview || (d.bookingId != null && s.bookingId == d.bookingId));
    }
    if (d is ScheduleDisplay && s is ScheduleDisplay) return !(s.date == d.date && s.title == d.title);
    if (d is CustomerDisplay && s is CustomerDisplay) return !(s.isPreview || (s.name == d.name && s.phoneLast3 == d.phoneLast3));
    return true;
  });
  return [d, ...rest].take(max).toList();
}
