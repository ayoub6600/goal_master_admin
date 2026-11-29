import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/features/voice/caption_sanitizer.dart';

void main() {
  group('sanitizeCaption (API.md «Round 3 — Captions»)', () {
    test('Arabic stays as it is, with its spaces (chunks still join)', () {
      expect(sanitizeCaption('نبي نحجز غدوة الساعة ستة'), 'نبي نحجز غدوة الساعة ستة');
      expect(sanitizeCaption(' بكرة'), ' بكرة');
      expect(sanitizeCaption('تمام، أكّد؟ '), 'تمام، أكّد؟ ');
      expect(sanitizeCaption(''), '');
      expect(sanitizeCaption('   '), '   ');
    });

    test('Persian / Urdu letters fold to Arabic', () {
      expect(sanitizeCaption('یک'), 'يك');
      expect(sanitizeCaption('کابتن'), 'كابتن');
      expect(sanitizeCaption('گدوة'), 'قدوة');
      expect(sanitizeCaption('پیتزا'), 'بيتزا');
      expect(sanitizeCaption('چاي'), 'جاي');
      expect(sanitizeCaption('ژ'), 'ز');
      expect(sanitizeCaption('خانۀ ە'), 'خانه ه');
      expect(sanitizeCaption('ہ ھ ے ں ٹ ڈ ڑ ڤ'), 'ه ه ي ن ت د ر ف');
      expect(sanitizeCaption('۱۲:۳۰'), '١٢:٣٠');
      expect(sanitizeCaption('می‌خواهم'), 'ميخواهم');
    });

    test('plain English (ASCII) words, digits and punctuation are allowed', () {
      expect(sanitizeCaption('booking ok'), 'booking ok');
      expect(sanitizeCaption('نبي cancel للحجز'), 'نبي cancel للحجز');
      expect(sanitizeCaption('الساعة 6:30 PM!'), 'الساعة 6:30 PM!');
      expect(sanitizeCaption('«تمام»'), '«تمام»');
    });

    test('CJK, Devanagari, Cyrillic, Hebrew, Thai, Greek, Korean, Japanese → «…»', () {
      expect(sanitizeCaption('你好'), '…');
      expect(sanitizeCaption('नमस्ते'), '…');
      expect(sanitizeCaption('привет'), '…');
      expect(sanitizeCaption('שלום'), '…');
      expect(sanitizeCaption('สวัสดี'), '…');
      expect(sanitizeCaption('γεια'), '…');
      expect(sanitizeCaption('안녕'), '…');
      expect(sanitizeCaption('こんにちは'), '…');
    });

    test('only the foreign words go; a run of them is one «…»', () {
      expect(sanitizeCaption('نبي 明天 نحجز'), 'نبي … نحجز');
      expect(sanitizeCaption('نبي 明天 下午 六点 نحجز'), 'نبي … نحجز');
      expect(sanitizeCaption(' 明天'), ' …');
      expect(sanitizeCaption('ملعب明天'), '…', reason: 'a word mixing scripts is dropped whole');
    });

    test('Turkish: its letters, and then the whole Latin part of that chunk', () {
      expect(sanitizeCaption('Bugün'), '…');
      expect(sanitizeCaption('saat altıda'), '…');
      expect(sanitizeCaption('ışık'), '…');
      expect(sanitizeCaption('İyi akşamlar'), '…');
      expect(sanitizeCaption('Yarın saat yedi'), '…');
      expect(sanitizeCaption('evet tamam'), '…', reason: 'Turkish words without Turkish letters');
      expect(sanitizeCaption('نبي saat altida'), 'نبي …');
      expect(sanitizeCaption('çok güzel'), '…');
    });

    test('other accented Latin (not English) is dropped too', () {
      expect(sanitizeCaption('très'), '…');
      expect(sanitizeCaption('señor ok'), '… ok');
    });

    test('a «…» right after another adds nothing', () {
      expect(sanitizeCaptionAfter('نبي …', '你好'), '');
      expect(sanitizeCaptionAfter('نبي …', ' 你好'), '');
      expect(sanitizeCaptionAfter('نبي', ' 你好'), ' …');
      expect(sanitizeCaptionAfter('نبي …', ' نحجز'), ' نحجز');
      expect(sanitizeCaption(sanitizeCaption('نبي 你好')), 'نبي …', reason: 'idempotent');
    });
  });
}
