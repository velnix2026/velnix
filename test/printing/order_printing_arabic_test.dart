import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/src/pdf/font/bidi_utils.dart' as shaper;
import 'package:velnix/printing/order_printing.dart';

/// Regression for the lost «ي» — «وادي» printed as «واد».
///
/// The Flutter `pdf` package does not run OpenType GSUB shaping: it rewrites
/// every Arabic letter to its Unicode *presentation form* and then looks the
/// glyph up in the embedded font's `cmap`. The bundled Cairo font has no
/// isolated presentation forms, and the package's `basicToIsolatedMappings`
/// fallback maps yeh (U+064A) to the wrong form (U+FEEF is ALEF MAKSURA, not
/// U+FEF1). An isolated yeh — the last letter of «وادي», «أي», «بي» — was
/// therefore never drawn: `glyphMetrics` returned zero and the letter silently
/// vanished. `scripts/repair_cairo_arabic_cmap.py` adds the missing isolated
/// forms to the font, so the printed text no longer depends on that table.
///
/// These words exercise an isolated yeh / alef-maksura / hamza after a
/// non-joining letter, plus a plain isolated letter, in every field type.
const List<String> _shapedWords = [
  'وادي موسى',
  'وادي موسى حي النوافلة',
  'أي',
  'بي',
  'في',
  'شي',
  'ي',
  'ى',
  'ماء',
  'سماء',
  'مسؤول',
  'رأي',
  'دعا',
  'رضا',
  'بؤ',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('bundled Cairo font supports every rune the PDF shaper emits', () {
    for (final asset in const [
      'assets/fonts/Cairo-Regular.ttf',
      'assets/fonts/Cairo-Bold.ttf',
    ]) {
      test('$asset covers the shaped Arabic words', () async {
        final data = await rootBundle.load(asset);
        final font = PdfTtfFont(PdfDocument(), data);
        for (final word in _shapedWords) {
          for (final rune in shaper.logicalToVisual(word).runes) {
            expect(
              font.isRuneSupported(rune),
              isTrue,
              reason:
                  '"$word": U+${rune.toRadixString(16).toUpperCase()} has no '
                  'glyph in $asset',
            );
          }
        }
      });
    }

    test('an isolated yeh is covered (the exact regression)', () async {
      final data = await rootBundle.load('assets/fonts/Cairo-Regular.ttf');
      final font = PdfTtfFont(PdfDocument(), data);
      // U+FEF1 = ARABIC LETTER YEH ISOLATED FORM, the form the shaper emits for
      // the last letter of «وادي».
      expect(font.isRuneSupported(0xFEF1), isTrue);
    });
  });

  test('the printed voucher shows «وادي موسى» intact', () async {
    final python = _findPythonWithPymupdf();
    if (python == null) {
      printOnFailure('pymupdf not available — skipping rendered check');
      return;
    }
    final dir = Directory.systemTemp.createTempSync('velnix-arabic');
    addTearDown(() => dir.deleteSync(recursive: true));

    const order = <String, dynamic>{
      'id': 'ARABICPROBE',
      'orderNumber': 'VNX-000001',
      'customer': 'محمد',
      'phone': '0772711191',
      'city': 'معان',
      'area': 'وادي موسى',
      'address': 'وادي موسى حي النوافلة',
      'description': 'طقم شرعي',
      'quantity': 1,
      'paymentMethod': 'عند الاستلام',
      'createdAt': '2026-12-01T08:45:40.549279Z',
    };
    final a5 = PdfPageFormat.a5;
    final bytes = await OrderInvoicePdf.generateMany(
      orders: [order],
      format: PdfPageFormat(a5.height, a5.width, marginAll: a5.marginLeft),
      printedBy: 'محمد',
    );
    final file = File('${dir.path}/label.pdf')..writeAsBytesSync(bytes);
    final script = File('${dir.path}/check.py')
      ..writeAsStringSync(_checkerScript);
    final res = Process.runSync(python, [script.path, file.path]);
    expect(
      res.stdout.toString(),
      contains('ALL_OK'),
      reason: 'rendered output: ${res.stdout}\n${res.stderr}',
    );
  });
}

String? _findPythonWithPymupdf() {
  for (final exe in ['python3', '/usr/local/bin/python3']) {
    try {
      if (Process.runSync(exe, ['-c', 'import pymupdf']).exitCode == 0) {
        return exe;
      }
    } catch (_) {
      // keep looking
    }
  }
  return null;
}

/// Renders the label and asserts the words are present and that no Arabic
/// letter was drawn with a zero advance width (the signature of the lost «ي»).
const String _checkerScript = r'''
import sys, unicodedata
import pymupdf

DIACRITICS = set(range(0x064B, 0x0653)) | {0x0670, 0x06D6, 0x06DC}

def canon(s):
    s = unicodedata.normalize('NFKC', s)
    return ''.join(c for c in s
                   if unicodedata.category(c) != 'Cf' and not c.isspace())

doc = pymupdf.open(sys.argv[1])
page = doc[0]
text = canon(page.get_text())
problems = []
for needle in ['وادي موسى', 'وادي موسى حي النوافلة']:
    if canon(needle) not in text:
        problems.append('missing %r' % needle)
for block in page.get_text('rawdict')['blocks']:
    for line in block.get('lines', []):
        for span in line['spans']:
            for ch in span['chars']:
                cp = ord(ch['c'])
                if (0x0600 <= cp <= 0x06FF and cp not in DIACRITICS
                        and ch['bbox'][2] - ch['bbox'][0] <= 0.0001):
                    problems.append('zero-width Arabic U+%04X' % cp)
sys.stdout.write('PROBLEMS: ' + '; '.join(problems) if problems else 'ALL_OK')
''';
