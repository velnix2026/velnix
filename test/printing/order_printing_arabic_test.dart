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

  test('an A5-landscape single voucher shows «وادي موسى» intact', () async {
    await _expectRendered(
      orders: [
        _probeOrder(
          'VNX-000001',
          area: 'وادي موسى',
          address: 'وادي موسى حي النوافلة',
        ),
      ],
      expectPages: 1,
      single: true,
    );
  });

  test('an A5-landscape bulk file renders every voucher intact', () async {
    await _expectRendered(
      orders: [
        _probeOrder(
          'VNX-000001',
          area: 'وادي موسى',
          address: 'وادي موسى حي النوافلة',
        ),
        _probeOrder(
          'VNX-000002',
          area: 'وادي موسى',
          address: 'وادي موسى أي بي شي',
        ),
        _probeOrder(
          'VNX-000003',
          area: 'وادي موسى',
          address: 'وادي موسى ماء سماء مسؤول',
        ),
        _probeOrder(
          'VNX-000004',
          area: 'وادي موسى',
          address: 'وادي موسى دعا رضا بؤ',
        ),
      ],
      expectPages: 4,
    );
  });
}

Map<String, dynamic> _probeOrder(
  String orderNumber, {
  required String area,
  required String address,
}) => <String, dynamic>{
  'id': 'ARABICPROBE-$orderNumber',
  'orderNumber': orderNumber,
  'customer': 'محمد',
  'phone': '0772711191',
  'city': 'معان',
  'area': area,
  'address': address,
  'description': 'طقم شرعي',
  'quantity': 1,
  'paymentMethod': 'عند الاستلام',
  'createdAt': '2026-12-01T08:45:40.549279Z',
};

/// Renders [orders] (single voucher when [single], otherwise one page per
/// order) on A5 landscape and checks every page with pymupdf. Skipped only when
/// pymupdf is unavailable on this host.
Future<void> _expectRendered({
  required List<Map<String, dynamic>> orders,
  required int expectPages,
  bool single = false,
}) async {
  final python = _findPythonWithPymupdf();
  if (python == null) {
    printOnFailure('pymupdf not available — skipping rendered check');
    return;
  }
  final dir = Directory.systemTemp.createTempSync('velnix-arabic');
  addTearDown(() => dir.deleteSync(recursive: true));

  final a5 = PdfPageFormat.a5;
  final format = PdfPageFormat(a5.height, a5.width, marginAll: a5.marginLeft);
  final bytes = single
      ? await OrderInvoicePdf.generate(
          order: orders.first,
          format: format,
          printedBy: 'محمد',
        )
      : await OrderInvoicePdf.generateMany(
          orders: orders,
          format: format,
          printedBy: 'محمد',
        );
  final file = File('${dir.path}/label.pdf')..writeAsBytesSync(bytes);
  final script = File('${dir.path}/check.py')
    ..writeAsStringSync(_checkerScript);
  final res = Process.runSync(python, [script.path, file.path, '$expectPages']);
  expect(
    res.stdout.toString(),
    contains('ALL_OK'),
    reason: 'rendered output: ${res.stdout}\n${res.stderr}',
  );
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

/// Renders every page and asserts the words are present and that no Arabic
/// letter was drawn with a zero advance width (the signature of the lost «ي»).
const String _checkerScript = r'''
import sys, unicodedata
import pymupdf

DIACRITICS = set(range(0x064B, 0x0653)) | {0x0670, 0x06D6, 0x06DC}
EVERY_PAGE = ['وادي موسى']
FIRST_PAGE = ['وادي موسى حي النوافلة']

def canon(s):
    s = unicodedata.normalize('NFKC', s)
    return ''.join(c for c in s
                   if unicodedata.category(c) != 'Cf' and not c.isspace())

doc = pymupdf.open(sys.argv[1])
expected_pages = int(sys.argv[2])
problems = []
if doc.page_count != expected_pages:
    problems.append('page_count %d != %d' % (doc.page_count, expected_pages))
for index, page in enumerate(doc):
    text = canon(page.get_text())
    for needle in EVERY_PAGE + (FIRST_PAGE if index == 0 else []):
        if canon(needle) not in text:
            problems.append('page %d missing %r' % (index, needle))
    for block in page.get_text('rawdict')['blocks']:
        for line in block.get('lines', []):
            for span in line['spans']:
                for ch in span['chars']:
                    cp = ord(ch['c'])
                    if ((0x0600 <= cp <= 0x06FF or 0xFB50 <= cp <= 0xFEFF)
                            and cp not in DIACRITICS
                            and ch['bbox'][2] - ch['bbox'][0] <= 0.0001):
                        problems.append('page %d zero-width Arabic U+%04X'
                                        % (index, cp))
print('PROBLEMS: ' + '; '.join(problems) if problems else 'ALL_OK')
''';
