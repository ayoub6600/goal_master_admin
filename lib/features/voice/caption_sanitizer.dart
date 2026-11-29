// The player's live captions, cleaned before they are shown (API.md «Round 3 — Captions»). Gemini's transcription of
// Libyan Arabic sometimes comes back in Persian/Urdu letters, or as Turkish, Chinese, Hindi… words. Pure Dart.

/// Shown in place of a chunk written in another script.
const String captionDropped = '…';

/// Persian / Urdu / Kurdish letters folded to the Arabic letter a Libyan means (گ is the Libyan «ق» sound).
const Map<int, String> _fold = {
  0x06A9: 'ك', // ک keheh
  0x06AA: 'ك', // ڪ
  0x06AB: 'ك', // ګ
  0x06AF: 'ق', // گ gaf
  0x06B3: 'ق', // ڳ
  0x06CC: 'ي', // ی farsi yeh
  0x06D0: 'ي', // ې
  0x06CD: 'ي', // ۍ
  0x06CE: 'ي', // ێ
  0x06D2: 'ي', // ے yeh barree
  0x06D3: 'ي', // ۓ
  0x067E: 'ب', // پ peh
  0x0686: 'ج', // چ tcheh
  0x0698: 'ز', // ژ jeh
  0x06C0: 'ه', // ۀ
  0x06D5: 'ه', // ە ae
  0x06C1: 'ه', // ہ heh goal
  0x06C2: 'ه', // ۂ
  0x06BE: 'ه', // ھ heh doachashmee
  0x06C3: 'ة', // ۃ
  0x06A4: 'ف', // ڤ veh
  0x06A5: 'ف', // ڥ
  0x0679: 'ت', // ٹ tteh
  0x0688: 'د', // ڈ ddal
  0x0691: 'ر', // ڑ rreh
  0x0695: 'ر', // ڕ
  0x06BA: 'ن', // ں noon ghunna
  0x06BB: 'ن', // ڻ
  0x06C6: 'و', // ۆ
  0x06C7: 'و', // ۇ
  0x06C8: 'و', // ۈ
  0x06CB: 'و', // ۋ
  0x06B5: 'ل', // ڵ
  0x200C: '', // zero-width non-joiner (Persian)
  0x06F0: '٠', 0x06F1: '١', 0x06F2: '٢', 0x06F3: '٣', 0x06F4: '٤', // Persian digits
  0x06F5: '٥', 0x06F6: '٦', 0x06F7: '٧', 0x06F8: '٨', 0x06F9: '٩',
};

/// Turkish-only letters: a Latin word with one of them is Turkish, not English.
final RegExp _turkishLetters = RegExp('[ğĞşŞıİçÇöÖüÜ]');

/// Common Turkish words with no Turkish-only letter (they come back for Libyan Arabic, never as English).
const Set<String> _turkishWords = {
  'bir', 've', 'bu', 'ne', 'evet', 'hayir', 'yarin', 'bugun', 'saat', 'icin', 'ile', 'yok', 'var', 'mi', 'mu',
  'sen', 'biz', 'siz', 'onlar', 'gibi', 'daha', 'cok', 'iyi', 'kac', 'nasil', 'nerede', 'simdi', 'sonra', 'lutfen',
  'tesekkur', 'tesekkurler', 'merhaba', 'abi', 'abla', 'yani', 'hadi', 'olur', 'oldu', 'degil', 'misin', 'musun',
  'istiyorum', 'geliyorum', 'burada', 'orada', 'peki', 'ama', 'cunku', 'kardesim', 'arkadas',
};

bool _isArabic(int c) =>
    (c >= 0x0600 && c <= 0x06FF) ||
    (c >= 0x0750 && c <= 0x077F) ||
    (c >= 0x08A0 && c <= 0x08FF) ||
    (c >= 0xFB50 && c <= 0xFDFF) ||
    (c >= 0xFE70 && c <= 0xFEFF);

/// Punctuation, symbols and emoji: allowed anywhere, never a script of their own.
bool _isNeutral(int c) =>
    (c < 0x80 && !_isAsciiLetter(c)) ||
    (c >= 0x00A0 && c <= 0x00BF) || // « » ° …
    c == 0x00D7 ||
    c == 0x00F7 ||
    (c >= 0x2000 && c <= 0x206F) || // general punctuation (… – ‏)
    (c >= 0x20A0 && c <= 0x20CF) || // currency
    (c >= 0x2190 && c <= 0x2BFF) || // arrows, symbols
    (c >= 0xFE00 && c <= 0xFE0F) || // variation selectors
    (c >= 0x1F000 && c <= 0x1FAFF); // emoji

bool _isAsciiLetter(int c) => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

enum _Kind { keep, latin, turkish, foreign }

_Kind _classify(String token) {
  var latin = false;
  for (final r in token.runes) {
    if (_isArabic(r) || _isNeutral(r)) continue;
    if (_isAsciiLetter(r)) {
      latin = true;
      continue;
    }
    // Any other letter (Latin with accents, Cyrillic, Greek, Hebrew, Devanagari, Thai, CJK, Hangul, Kana…).
    return _turkishLetters.hasMatch(String.fromCharCode(r)) ? _Kind.turkish : _Kind.foreign;
  }
  if (!latin) return _Kind.keep;
  final word = token.toLowerCase().replaceAll(RegExp('[^a-z]'), '');
  return _turkishWords.contains(word) ? _Kind.turkish : _Kind.latin;
}

String _foldLetters(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    final f = _fold[r];
    b.write(f ?? String.fromCharCode(r));
  }
  return b.toString();
}

/// One caption chunk of the player's voice, ready for the screen: Persian/Urdu letters folded to Arabic, words in
/// another script (and, once a chunk looks Turkish, its Latin words too) replaced by a single «…». Arabic, plain
/// English (ASCII) words, digits and punctuation stay. The whitespace around words is kept, so chunks still join.
String sanitizeCaption(String chunk) {
  if (chunk.isEmpty) return chunk;
  final folded = _foldLetters(chunk);
  final tokens = RegExp(r'\S+').allMatches(folded).toList();
  if (tokens.isEmpty) return folded;
  final kinds = [for (final t in tokens) _classify(t.group(0)!)];
  final turkish = kinds.contains(_Kind.turkish);
  final b = StringBuffer();
  var at = 0;
  var lastDropped = false;
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    final gap = folded.substring(at, t.start);
    at = t.end;
    final k = kinds[i];
    final drop = k == _Kind.foreign || k == _Kind.turkish || (turkish && k == _Kind.latin);
    if (drop) {
      if (lastDropped) continue; // one «…» for a run of dropped words
      b
        ..write(gap)
        ..write(captionDropped);
      lastDropped = true;
    } else {
      b
        ..write(gap)
        ..write(t.group(0));
      lastDropped = false;
    }
  }
  b.write(folded.substring(at));
  return b.toString();
}

/// [chunk] cleaned for the line that already reads [sofar]: a «…» right after another «…» adds nothing.
String sanitizeCaptionAfter(String sofar, String chunk) {
  final clean = sanitizeCaption(chunk);
  if (clean.trim() == captionDropped && sofar.trimRight().endsWith(captionDropped)) return '';
  return clean;
}
