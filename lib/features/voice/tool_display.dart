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

/// A booking: `status` preview (manager `book_for` before «أكد»), pending, or confirmed.
class BookingDisplay extends ToolDisplay {
  BookingDisplay({
    super.title,
    this.bookingId,
    this.venue,
    this.customer,
    this.phoneLast3,
    this.date,
    this.start,
    this.end,
    this.price,
    this.payment,
    this.paidAmount,
    this.status = 'confirmed',
  });

  final int? bookingId;
  final String? venue;
  final String? customer;
  final String? phoneLast3;
  final String? date;
  final String? start;
  final String? end;
  final num? price;
  final String? payment; // wallet | on_arrival | paid | partial
  final num? paidAmount;
  final String status; // preview | pending | confirmed

  static BookingDisplay? fromJson(Map<String, dynamic> j, String? title) {
    final venue = voiceStr(j['venue']), date = voiceStr(j['date']), start = voiceStr(j['start']);
    if (venue == null && date == null && start == null) return null;
    return BookingDisplay(
      title: title,
      bookingId: j['booking_id'] == null ? null : voiceInt(j['booking_id']),
      venue: venue,
      customer: voiceStr(j['customer']),
      phoneLast3: voiceStr(j['phone_last3']),
      date: date,
      start: start,
      end: voiceStr(j['end']),
      price: _num(j['price']),
      payment: voiceStr(j['payment']),
      paidAmount: _num(j['paid_amount']),
      status: voiceStr(j['status']) ?? 'confirmed',
    );
  }

  bool get isPreview => status == 'preview';

  bool get isConfirmed => status == 'confirmed';

  String? get time => start == null ? null : (end == null ? start : '$start – $end');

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

  String get statusLabel => isPreview ? 'في انتظار التأكيد' : (isConfirmed ? 'مؤكد' : 'قيد المراجعة');
}

/// The tool result split in two: what goes to Gemini (without `display`) and what the screen shows.
({Map<String, dynamic> forModel, ToolDisplay? display}) splitToolDisplay(Map<String, dynamic> result) {
  if (!result.containsKey('display')) return (forModel: result, display: null);
  final forModel = Map<String, dynamic>.from(result)..remove('display');
  return (forModel: forModel, display: ToolDisplay.parse(result['display']));
}

/// The cards on screen, newest first: a booking replaces the earlier booking card (the preview the manager just
/// confirmed, or the same booking), and at most [max] stay.
List<ToolDisplay> addDisplay(List<ToolDisplay> shown, ToolDisplay d, {int max = 6}) {
  final rest = shown.where((s) {
    if (d is BookingDisplay && s is BookingDisplay) {
      return !(s.isPreview || (d.bookingId != null && s.bookingId == d.bookingId));
    }
    return true;
  });
  return [d, ...rest].take(max).toList();
}
