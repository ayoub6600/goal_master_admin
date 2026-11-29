import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';

/// The colours of the cards over the call (the call screen's night pitch).
class VoiceCardColors {
  static const glass = Color(0x1FFFFFFF);
  static const glassBorder = Color(0x33FFFFFF);
  static const accent = Color(0xFF5BD16A);
  static const gold = Color(0xFFFFD166);
  static const pending = Color(0xFFFFB74D);
  static const danger = Color(0xFFFF6B6B);
  static const sheet = Color(0xFF0C2A18);
  static const text = Colors.white;
  static const muted = Color(0xB3FFFFFF);
}

/// The cards the tools showed (newest first), one at a time, swipeable, with dots. A new card slides in on top.
class VoiceDisplayDeck extends StatefulWidget {
  const VoiceDisplayDeck({super.key, required this.displays, required this.onDismiss});

  final List<ToolDisplay> displays;
  final ValueChanged<ToolDisplay> onDismiss;

  @override
  State<VoiceDisplayDeck> createState() => _VoiceDisplayDeckState();
}

class _VoiceDisplayDeckState extends State<VoiceDisplayDeck> {
  final _pages = PageController();
  int _page = 0;
  int? _newest;

  @override
  void didUpdateWidget(covariant VoiceDisplayDeck old) {
    super.didUpdateWidget(old);
    final newest = widget.displays.isEmpty ? null : widget.displays.first.id;
    if (newest != _newest) {
      _newest = newest;
      // The newest card comes to the front.
      if (_pages.hasClients && _page != 0) {
        _page = 0;
        _pages.jumpToPage(0);
      }
    }
    if (_page >= widget.displays.length) _page = math.max(0, widget.displays.length - 1);
  }

  @override
  void initState() {
    super.initState();
    _newest = widget.displays.isEmpty ? null : widget.displays.first.id;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.displays;
    if (list.isEmpty) return const SizedBox.shrink();
    final calm = MediaQuery.of(context).disableAnimations;
    return Column(children: [
      Expanded(
        child: AnimatedSwitcher(
          duration: calm ? Duration.zero : const Duration(milliseconds: 380),
          switchInCurve: Curves.easeOutCubic,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(position: Tween(begin: const Offset(0, .08), end: Offset.zero).animate(a), child: child),
          ),
          child: PageView.builder(
            key: ValueKey(list.first.id),
            controller: _pages,
            itemCount: list.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: VoiceDisplayCard(display: list[i], onDismiss: () => widget.onDismiss(list[i])),
            ),
          ),
        ),
      ),
      if (list.length > 1)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < list.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == _page ? 18 : 6,
                height: 6,
                decoration: BoxDecoration(color: i == _page ? VoiceCardColors.accent : Colors.white30, borderRadius: BorderRadius.circular(3)),
              ),
          ]),
        ),
    ]);
  }
}

/// One card: its title, a close button and the body for its type.
class VoiceDisplayCard extends StatelessWidget {
  const VoiceDisplayCard({super.key, required this.display, this.onDismiss});

  final ToolDisplay display;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final d = display;
    final body = switch (d) {
      VenuesDisplay() => _VenuesBody(d),
      PhotosDisplay() => _PhotosBody(d),
      SlotsDisplay() => _SlotsBody(d),
      BookingDisplay() => _BookingBody(d),
      ScheduleDisplay() => _ScheduleBody(d),
      BookingsDisplay() => _BookingsBody(d),
      CustomerDisplay() => _CustomerBody(d),
    };
    final title = d.title ??
        switch (d) {
          VenuesDisplay() => 'ملاعب',
          PhotosDisplay() => 'صور الملعب',
          SlotsDisplay() => 'الأوقات المتاحة',
          BookingDisplay() => 'الحجز',
          ScheduleDisplay() => 'جدول اليوم',
          BookingsDisplay() => 'الحجوزات',
          CustomerDisplay() => 'الزبون',
        };
    return Container(
      decoration: BoxDecoration(
        color: VoiceCardColors.glass,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: VoiceCardColors.glassBorder),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 10))],
      ),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: VoiceCardColors.text, fontSize: 16, fontWeight: FontWeight.w800, letterSpacing: .2)),
          ),
          if (onDismiss != null)
            Semantics(
              button: true,
              label: 'إخفاء',
              child: InkResponse(
                onTap: onDismiss,
                radius: 22,
                child: const Padding(padding: EdgeInsets.all(6), child: Icon(Icons.close_rounded, color: VoiceCardColors.muted, size: 20)),
              ),
            ),
        ]),
        const SizedBox(height: 8),
        Expanded(child: body),
      ]),
    );
  }
}

/// A network image with a soft placeholder (CachedNetworkImage, sized for its box).
class VoiceNetImage extends StatelessWidget {
  const VoiceNetImage({super.key, required this.url, this.fit = BoxFit.cover, this.width, this.height, this.cacheWidth});

  final String url;
  final BoxFit fit;
  final double? width, height;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    const box = ColoredBox(color: Color(0x22FFFFFF), child: Center(child: Icon(Icons.sports_soccer_rounded, color: Colors.white24, size: 34)));
    return CachedNetworkImage(
      imageUrl: url,
      fit: fit,
      width: width,
      height: height,
      memCacheWidth: cacheWidth,
      fadeInDuration: const Duration(milliseconds: 180),
      placeholder: (_, __) => box,
      errorWidget: (_, __, ___) => box,
    );
  }
}

class _VenuesBody extends StatelessWidget {
  const _VenuesBody(this.d);

  final VenuesDisplay d;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: d.items.length,
      separatorBuilder: (_, __) => const SizedBox(width: 10),
      itemBuilder: (context, i) {
        final v = d.items[i];
        return SizedBox(
          width: 190,
          child: DecoratedBox(
            decoration: BoxDecoration(color: const Color(0x14FFFFFF), borderRadius: BorderRadius.circular(18)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
                  child: v.image == null
                      ? const ColoredBox(color: Color(0x22FFFFFF), child: Center(child: Icon(Icons.stadium_rounded, color: Colors.white38, size: 40)))
                      : GestureDetector(
                          onTap: () => openVoicePhotos(context, [v.image!], 0, title: v.name),
                          child: Hero(tag: 'venue-${d.id}-$i', child: VoiceNetImage(url: v.image!, width: 190, cacheWidth: 570)),
                        ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(v.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
                  if (v.area != null)
                    Text(v.area!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: VoiceCardColors.muted, fontSize: 12)),
                  const SizedBox(height: 6),
                  Row(children: [
                    Expanded(
                      child: Text(v.sports.take(2).join(' · '),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: VoiceCardColors.accent, fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                    if (v.priceFrom != null)
                      Text('من ${displayMoney(v.priceFrom!)} د.ل', style: const TextStyle(color: VoiceCardColors.gold, fontSize: 12, fontWeight: FontWeight.w800)),
                  ]),
                ]),
              ),
            ]),
          ),
        );
      },
    );
  }
}

class _PhotosBody extends StatefulWidget {
  const _PhotosBody(this.d);

  final PhotosDisplay d;

  @override
  State<_PhotosBody> createState() => _PhotosBodyState();
}

class _PhotosBodyState extends State<_PhotosBody> {
  int _i = 0;

  @override
  Widget build(BuildContext context) {
    final images = widget.d.images;
    return Stack(children: [
      Positioned.fill(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: PageView.builder(
            itemCount: images.length,
            onPageChanged: (i) => setState(() => _i = i),
            itemBuilder: (_, i) => GestureDetector(
              onTap: () => openVoicePhotos(context, images, i, title: widget.d.title),
              child: VoiceNetImage(url: images[i], cacheWidth: 1080),
            ),
          ),
        ),
      ),
      Positioned(
        left: 10,
        bottom: 10,
        child: DecoratedBox(
          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.zoom_in_rounded, color: Colors.white, size: 14),
              const SizedBox(width: 4),
              Text('${_i + 1}/${images.length}', style: const TextStyle(color: Colors.white, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()])),
            ]),
          ),
        ),
      ),
    ]);
  }
}

/// Full screen photos: swipe between them, pinch / double-tap to zoom.
Future<void> openVoicePhotos(BuildContext context, List<String> images, int start, {String? title}) {
  return Navigator.of(context).push(PageRouteBuilder<void>(
    opaque: false,
    barrierColor: Colors.black,
    transitionDuration: MediaQuery.of(context).disableAnimations ? Duration.zero : const Duration(milliseconds: 220),
    pageBuilder: (_, __, ___) => _PhotoViewer(images: images, start: start, title: title),
    transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
  ));
}

class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({required this.images, required this.start, this.title});

  final List<String> images;
  final int start;
  final String? title;

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  late final _pages = PageController(initialPage: widget.start);
  late int _i = widget.start;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
          PageView.builder(
            controller: _pages,
            itemCount: widget.images.length,
            onPageChanged: (i) => setState(() => _i = i),
            itemBuilder: (_, i) => InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: Center(child: VoiceNetImage(url: widget.images[i], fit: BoxFit.contain)),
            ),
          ),
          SafeArea(
            child: Row(children: [
              IconButton(
                tooltip: 'إغلاق',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, color: Colors.white, size: 28),
              ),
              Expanded(
                child: Text(widget.title ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('${_i + 1}/${widget.images.length}', style: const TextStyle(color: Colors.white70, fontFeatures: [FontFeature.tabularFigures()])),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _SlotsBody extends StatelessWidget {
  const _SlotsBody(this.d);

  final SlotsDisplay d;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (d.date != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(children: [
              const Icon(Icons.event_rounded, color: VoiceCardColors.muted, size: 16),
              const SizedBox(width: 6),
              Text(d.date!, style: const TextStyle(color: VoiceCardColors.muted, fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
            ]),
          ),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in d.items)
            DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0x1A5BD16A),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0x665BD16A)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(s.time, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800, fontFeatures: [FontFeature.tabularFigures()])),
                  ),
                  if (s.price != null || s.service != null)
                    Text(
                      [if (s.price != null) '${displayMoney(s.price!)} د.ل', if (s.service != null) s.service!].join(' · '),
                      style: const TextStyle(color: VoiceCardColors.muted, fontSize: 11),
                    ),
                ]),
              ),
            ),
        ]),
      ]),
    );
  }
}

/// The booking: a details card. A preview (the manager has to say «أكد») waits in amber; the confirmed booking
/// replaces it with a green check and a short burst of confetti (none with reduced motion).
class _BookingBody extends StatefulWidget {
  const _BookingBody(this.d);

  final BookingDisplay d;

  @override
  State<_BookingBody> createState() => _BookingBodyState();
}

class _BookingBodyState extends State<_BookingBody> with SingleTickerProviderStateMixin {
  late final _burst = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started && widget.d.isConfirmed && !MediaQuery.of(context).disableAnimations) {
      _started = true;
      _burst.forward();
    }
  }

  @override
  void dispose() {
    _burst.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final color = d.isCancelled ? VoiceCardColors.danger : (d.isDone ? VoiceCardColors.accent : VoiceCardColors.pending);
    final icon = d.isCancelled
        ? Icons.cancel_rounded
        : d.isDone
            ? Icons.check_circle_rounded
            : Icons.hourglass_top_rounded;
    final rows = <(IconData, String)>[
      if (d.venue != null) (Icons.stadium_rounded, d.venue!),
      if (d.pitch != null) (Icons.grass_rounded, d.pitch!),
      if (d.customer != null) (Icons.person_rounded, d.phoneLast3 == null ? d.customer! : '${d.customer!} · ***${d.phoneLast3!}'),
      if (d.when != null) (Icons.event_rounded, d.when!),
      if (d.time != null) (Icons.schedule_rounded, d.time!),
      if (d.price != null) (Icons.payments_rounded, '${displayMoney(d.price!)} د.ل${d.paymentLabel == null ? '' : ' · ${d.paymentLabel}'}'),
      if (d.price == null && d.paymentLabel != null) (Icons.payments_rounded, d.paymentLabel!),
      if (d.paidAmount != null && d.payment != 'partial') (Icons.account_balance_wallet_rounded, 'المدفوع ${displayMoney(d.paidAmount!)} د.ل'),
      if (d.refund != null) (Icons.undo_rounded, 'المبلغ المسترجع ${displayMoney(d.refund!)} د.ل'),
      if (d.bookingId != null) (Icons.confirmation_number_rounded, 'رقم الحجز #${d.bookingId}'),
    ];
    final hint = d.confirmHint;
    return Stack(clipBehavior: Clip.none, children: [
      SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, color: color, size: 30),
            const SizedBox(width: 8),
            VoiceStatusChip(label: d.statusLabel, color: color),
          ]),
          const SizedBox(height: 10),
          for (final (icon, text) in rows) VoiceInfoRow(icon: icon, text: text, struck: d.isCancelled && icon == Icons.schedule_rounded),
          if (d.changes.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final ch in d.changes) _ChangeRow(ch),
          ],
          if (d.note != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(d.note!, style: const TextStyle(color: VoiceCardColors.muted, fontSize: 12.5, height: 1.35)),
            ),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(hint, style: const TextStyle(color: VoiceCardColors.pending, fontSize: 12.5, fontWeight: FontWeight.w600)),
            ),
        ]),
      ),
      if (_started)
        Positioned.fill(
          child: IgnorePointer(child: CustomPaint(painter: _Confetti(_burst, seed: d.id))),
        ),
    ]);
  }
}

/// «مؤكد» / «في انتظار تأكيدك» / «تم الإلغاء»: the small coloured pill of a card.
class VoiceStatusChip extends StatelessWidget {
  const VoiceStatusChip({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: color.withValues(alpha: .18), borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w800)),
      ),
    );
  }
}

/// One detail line of a card: an icon and its text.
class VoiceInfoRow extends StatelessWidget {
  const VoiceInfoRow({super.key, required this.icon, required this.text, this.struck = false});

  final IconData icon;
  final String text;
  final bool struck;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Icon(icon, color: VoiceCardColors.muted, size: 17),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: TextStyle(
                color: Colors.white,
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                height: 1.3,
                decoration: struck ? TextDecoration.lineThrough : null,
                decorationColor: Colors.white70,
              )),
        ),
      ]),
    );
  }
}

/// «الاسم: ~~Ali Ahmed~~ ← علي أحمد» (RTL: the new value reads last, after the arrow).
class _ChangeRow extends StatelessWidget {
  const _ChangeRow(this.c);

  final BookingChange c;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.edit_rounded, color: VoiceCardColors.gold, size: 16),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: '${c.label}: ', style: const TextStyle(color: VoiceCardColors.muted, fontWeight: FontWeight.w600)),
              if (c.from != null)
                TextSpan(
                  text: c.from,
                  style: const TextStyle(color: Colors.white60, decoration: TextDecoration.lineThrough, decorationColor: Colors.white60),
                ),
              if (c.from != null && c.to != null) const TextSpan(text: '  ←  ', style: TextStyle(color: VoiceCardColors.gold)),
              if (c.to != null) TextSpan(text: c.to, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
            ]),
            style: const TextStyle(fontSize: 14, height: 1.35),
          ),
        ),
      ]),
    );
  }
}

/// `show_schedule`: per pitch, the day's hours as tiles. Free = green with its price, booked = grey and struck
/// through with the customer's name (tap = its details, on the phone), past = faded. Tapping a free hour only hints.
class _ScheduleBody extends StatelessWidget {
  const _ScheduleBody(this.d);

  final ScheduleDisplay d;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (d.date != null)
              Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.event_rounded, color: VoiceCardColors.muted, size: 15),
                const SizedBox(width: 4),
                Text(d.date!, style: const TextStyle(color: VoiceCardColors.muted, fontSize: 12.5, fontFeatures: [FontFeature.tabularFigures()])),
              ]),
            _Legend(color: VoiceCardColors.accent, label: 'فاضي ${d.freeCount}'),
            _Legend(color: Colors.white38, label: 'محجوز ${d.bookedCount}'),
          ]),
        ),
        for (final p in d.pitches) ...[
          if (d.pitches.length > 1 || d.title == null || !d.title!.contains(p.name))
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 6),
              child: Text(p.name, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
            ),
          LayoutBuilder(builder: (context, box) {
            final cols = box.maxWidth >= 520 ? 4 : 3;
            final w = (box.maxWidth - (cols - 1) * 6) / cols;
            return Wrap(spacing: 6, runSpacing: 6, children: [
              for (final s in p.items) SizedBox(width: w, child: _HourTile(slot: s, pitch: p.name, date: d.date)),
            ]);
          }),
          const SizedBox(height: 8),
        ],
      ]),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 9, height: 9, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      const SizedBox(width: 4),
      Text(label, style: const TextStyle(color: VoiceCardColors.muted, fontSize: 12)),
    ]);
  }
}

class _HourTile extends StatelessWidget {
  const _HourTile({required this.slot, required this.pitch, this.date});

  final ScheduleSlot slot;
  final String pitch;
  final String? date;

  @override
  Widget build(BuildContext context) {
    final s = slot;
    final booked = s.isBooked;
    final free = s.isFree;
    final bg = free ? const Color(0x1A5BD16A) : const Color(0x14FFFFFF);
    final border = free ? const Color(0x665BD16A) : const Color(0x26FFFFFF);
    final sub = booked ? (s.customer ?? 'محجوز') : (free ? (s.price == null ? 'فاضي' : '${displayMoney(s.price!)} د.ل') : 'فات');
    final tile = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12), border: Border.all(color: border)),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Directionality(
          textDirection: TextDirection.ltr,
          child: Text(
            s.start,
            maxLines: 1,
            style: TextStyle(
              color: booked ? Colors.white54 : Colors.white,
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              decoration: booked ? TextDecoration.lineThrough : null,
              decorationColor: Colors.white54,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: free ? VoiceCardColors.accent : VoiceCardColors.muted, fontSize: 11.5, fontWeight: booked ? FontWeight.w700 : FontWeight.w500)),
      ]),
    );
    final label = booked ? 'الساعة ${s.start} محجوزة لـ ${s.customer ?? 'زبون'}' : (free ? 'الساعة ${s.start} فاضية' : 'الساعة ${s.start} فاتت');
    return Semantics(
      button: booked,
      label: label,
      child: ExcludeSemantics(
        child: Opacity(
          opacity: s.isPast ? .35 : 1,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: booked
                  ? () => showVoiceBookingSheet(context, VoiceBookingDetails.fromSlot(s, pitch: pitch, date: date))
                  : free
                      ? () => _hint(context, 'الساعة ${s.start} فاضية — قول لكابتن أيوب يحجزها')
                      : null,
              child: tile,
            ),
          ),
        ),
      ),
    );
  }
}

void _hint(BuildContext context, String text) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(text, textAlign: TextAlign.center),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 2),
      backgroundColor: const Color(0xE61C5A33),
    ));
}

/// `find_booking`: one row per booking (tap = its details, on the phone).
class _BookingsBody extends StatelessWidget {
  const _BookingsBody(this.d);

  final BookingsDisplay d;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      padding: EdgeInsets.zero,
      itemCount: d.items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (context, i) {
        final b = d.items[i];
        final label = b.statusLabel;
        final color = b.isCancelled ? VoiceCardColors.danger : (b.status == 'confirmed' ? VoiceCardColors.accent : VoiceCardColors.pending);
        final money = [
          if (b.price != null) '${displayMoney(b.price!)} د.ل',
          if (b.paid != null) 'مدفوع ${displayMoney(b.paid!)}',
        ].join(' · ');
        return Material(
          color: const Color(0x14FFFFFF),
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => showVoiceBookingSheet(context, VoiceBookingDetails.fromRow(b)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(b.customer ?? (b.bookingId == null ? 'حجز' : 'حجز #${b.bookingId}'),
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(
                      [if (b.date != null) b.date!, if (b.time != null) b.time!, if (b.pitch != null) b.pitch!].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: VoiceCardColors.muted,
                        fontSize: 12.5,
                        decoration: b.isCancelled ? TextDecoration.lineThrough : null,
                        decorationColor: VoiceCardColors.muted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (money.isNotEmpty) Text(money, style: const TextStyle(color: VoiceCardColors.gold, fontSize: 12, fontWeight: FontWeight.w700)),
                  ]),
                ),
                if (label != null) ...[const SizedBox(width: 8), VoiceStatusChip(label: label, color: color)],
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// `block_customer` / `unblock_customer`: the customer, and what the block does (or did).
class _CustomerBody extends StatelessWidget {
  const _CustomerBody(this.d);

  final CustomerDisplay d;

  @override
  Widget build(BuildContext context) {
    final color = d.isPreview ? VoiceCardColors.pending : (d.blocking ? VoiceCardColors.danger : VoiceCardColors.accent);
    final hint = d.confirmHint;
    return SingleChildScrollView(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(d.isPreview ? Icons.hourglass_top_rounded : (d.blocking ? Icons.block_rounded : Icons.lock_open_rounded), color: color, size: 30),
          const SizedBox(width: 8),
          VoiceStatusChip(label: d.statusLabel, color: color),
        ]),
        const SizedBox(height: 10),
        VoiceInfoRow(icon: Icons.person_rounded, text: d.phoneLast3 == null ? d.name : '${d.name} · ***${d.phoneLast3}'),
        if (d.bookingsCount != null) VoiceInfoRow(icon: Icons.event_note_rounded, text: 'عنده ${d.bookingsCount} حجز'),
        if (d.reason != null) VoiceInfoRow(icon: Icons.info_outline_rounded, text: 'السبب: ${d.reason}'),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            d.blocking ? 'المحظور ما يقدرش يحجز في ملعبك من التطبيق.' : 'يقدر يرجع يحجز في ملعبك من التطبيق.',
            style: const TextStyle(color: VoiceCardColors.muted, fontSize: 12.5, height: 1.35),
          ),
        ),
        if (hint != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(hint, style: const TextStyle(color: VoiceCardColors.pending, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
      ]),
    );
  }
}

/// What the details sheet of a booked hour / a found booking shows (all on the phone, no tool call).
class VoiceBookingDetails {
  const VoiceBookingDetails({this.bookingId, this.customer, this.phoneLast3, this.pitch, this.date, this.time, this.price, this.paid, this.payment, this.status});

  final int? bookingId;
  final String? customer;
  final String? phoneLast3;
  final String? pitch;
  final String? date;
  final String? time;
  final num? price;
  final num? paid;
  final String? payment;
  final String? status;

  factory VoiceBookingDetails.fromSlot(ScheduleSlot s, {String? pitch, String? date}) => VoiceBookingDetails(
        bookingId: s.bookingId,
        customer: s.customer,
        phoneLast3: s.phoneLast3,
        pitch: pitch,
        date: date,
        time: s.time,
        price: s.price,
        paid: s.paid,
        payment: s.payment,
      );

  factory VoiceBookingDetails.fromRow(BookingRow b) => VoiceBookingDetails(
        bookingId: b.bookingId,
        customer: b.customer,
        pitch: b.pitch,
        date: b.date,
        time: b.time,
        price: b.price,
        paid: b.paid,
        status: b.statusLabel,
      );

  num? get remaining => price == null || paid == null ? null : (price! - paid!).clamp(0, price!);

  List<(IconData, String)> get rows => [
        if (customer != null) (Icons.person_rounded, phoneLast3 == null ? customer! : '${customer!} · ***${phoneLast3!}'),
        if (pitch != null) (Icons.grass_rounded, pitch!),
        if (date != null) (Icons.event_rounded, date!),
        if (time != null) (Icons.schedule_rounded, time!),
        if (price != null) (Icons.payments_rounded, 'السعر ${displayMoney(price!)} د.ل'),
        if (paid != null) (Icons.account_balance_wallet_rounded, 'المدفوع ${displayMoney(paid!)} د.ل'),
        if (remaining != null && remaining! > 0) (Icons.pending_actions_rounded, 'الباقي ${displayMoney(remaining!)} د.ل'),
        if (payment == 'on_arrival') (Icons.storefront_rounded, 'الدفع عند الوصول'),
        if (status != null) (Icons.flag_rounded, status!),
        if (bookingId != null) (Icons.confirmation_number_rounded, 'رقم الحجز #$bookingId'),
      ];
}

/// The details of one booking, in a sheet over the call (the call goes on underneath).
Future<void> showVoiceBookingSheet(BuildContext context, VoiceBookingDetails b) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: VoiceCardColors.sheet,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) => Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('تفاصيل الحجز', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            for (final (icon, text) in b.rows) VoiceInfoRow(icon: icon, text: text),
            const SizedBox(height: 10),
            const Text('تبي تلغيه ولا تعدّله ولا تسجّل دفعة؟ قولها لكابتن أيوب.',
                style: TextStyle(color: VoiceCardColors.muted, fontSize: 12.5, height: 1.4)),
          ]),
        ),
      ),
    ),
  );
}

/// A short celebratory burst: ~36 little pieces in the pitch colours, falling and fading out.
class _Confetti extends CustomPainter {
  _Confetti(this.t, {required this.seed}) : super(repaint: t);

  final Animation<double> t;
  final int seed;

  static const _colors = [Color(0xFF5BD16A), Color(0xFFFFD166), Colors.white, Color(0xFF4FC3F7), Color(0xFFFF8A65)];

  @override
  void paint(Canvas canvas, Size size) {
    final v = t.value;
    if (v <= 0 || v >= 1) return;
    final rnd = math.Random(seed);
    final p = Paint();
    for (var i = 0; i < 36; i++) {
      final x0 = size.width * (.2 + rnd.nextDouble() * .6), vx = (rnd.nextDouble() - .5) * size.width * .9;
      final vy = -size.height * (.4 + rnd.nextDouble() * .5), spin = rnd.nextDouble() * 8;
      final x = x0 + vx * v, y = size.height * .25 + vy * v + size.height * 1.4 * v * v;
      p.color = _colors[i % _colors.length].withValues(alpha: (1 - v).clamp(0, 1));
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(spin * v * math.pi);
      canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-4, -2, 8, 4), const Radius.circular(1)), p);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _Confetti old) => false;
}
