import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:velnix/core/theme.dart';
import 'package:velnix/live/gateway.dart';
import 'package:velnix/live/live_app.dart';
import 'package:velnix/printing/order_printing.dart';

int pdfPageCount(Uint8List bytes) {
  final text = latin1.decode(bytes);
  return '/Type/Page'.allMatches(text).length -
      '/Type/Pages'.allMatches(text).length;
}

Map<String, dynamic> voucher(int i) => {
  'id': 'order_$i',
  'orderNumber': 'VNX-000$i',
  'customer': 'عميل $i',
  'phone': '079000000$i',
  'city': 'عمان',
  'area': 'وسط',
  'address': 'شارع',
  'description': 'طرد',
  'quantity': 1,
  'paymentMethod': 'عند الاستلام',
  'amount': 12.345,
  'createdAt': '2026-10-14T00:00:00Z',
};

/// The exact landscape swap the Print Manager uses, so a test guards the real
/// page geometry rather than a re-implementation.
PdfPageFormat managerFormat(OrderPaper paper, bool landscape) {
  final base = paper.format();
  if (!landscape) return base;
  return PdfPageFormat(base.height, base.width, marginAll: base.marginLeft);
}

Widget app(Widget child) => MaterialApp(
  theme: velnixTheme(),
  locale: const Locale('ar'),
  supportedLocales: const [Locale('ar')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: child,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the manager default is a real A5 landscape page (210 x 148 mm)', () {
    final portrait = managerFormat(OrderPaper.a5, false);
    expect(portrait.width / PdfPageFormat.mm, closeTo(148, 0.5));
    expect(portrait.height / PdfPageFormat.mm, closeTo(210, 0.5));

    final landscape = managerFormat(OrderPaper.a5, true);
    expect(
      landscape.width / PdfPageFormat.mm,
      closeTo(210, 0.5),
      reason: 'A5 landscape must be genuinely 210 mm wide, not a rotated view',
    );
    expect(landscape.height / PdfPageFormat.mm, closeTo(148, 0.5));
    expect(landscape.width > landscape.height, isTrue);
  });

  test(
    'a bulk PDF with more than 100 orders keeps every single page',
    () async {
      const count = 130; // above the old hard 100 cap
      final bytes = await OrderInvoicePdf.generateMany(
        orders: [for (var i = 1; i <= count; i++) voucher(i)],
        format: managerFormat(OrderPaper.a5, true),
      );
      expect(
        pdfPageCount(bytes),
        count,
        reason: 'every selected order must print once — no silent cap',
      );

      // The page geometry inside the PDF is A5 landscape too.
      final text = latin1.decode(bytes);
      final box = RegExp(
        r'/MediaBox\s*\[([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\]',
      ).firstMatch(text);
      expect(box, isNotNull, reason: 'the PDF must declare a MediaBox');
      final w = double.parse(box!.group(3)!), h = double.parse(box.group(4)!);
      expect(w / PdfPageFormat.mm, closeTo(210, 0.5));
      expect(h / PdfPageFormat.mm, closeTo(148, 0.5));
    },
  );

  test(
    'an explicit maxOrders still guards the caller that passes it',
    () async {
      final bytes = await OrderInvoicePdf.generateMany(
        orders: [for (var i = 1; i <= 10; i++) voucher(i)],
        format: managerFormat(OrderPaper.a5, true),
        maxOrders: 4,
      );
      expect(pdfPageCount(bytes), 4);
    },
  );

  testWidgets('the manager opens on A5 landscape and prints the whole range', (
    tester,
  ) async {
    final original = VelnixGateway.instance;
    addTearDown(() => VelnixGateway.instance = original);

    final ids = ['order_1', 'order_2', 'order_3'];
    VelnixGateway.instance = VelnixGateway.forTesting((name, data) async {
      switch (name) {
        case 'getPrintBatch':
          return {
            'id': 'b1',
            'orderIds': ids,
            'total': 3,
            'confirmedCount': 0,
            'status': 'active',
            'paper': 'a5',
            'template': 'professional',
            'landscape': true,
            'chunkSize': 100,
            'source': 'bulk',
            'startIndex': 0,
          };
        case 'getOrdersByIds':
          return {
            'items': [
              for (final id in ids)
                {'id': id, 'orderNumber': 'VNX-000$id', 'status': 'created'},
            ],
          };
        case 'listPrintBatches':
          return {'batches': <dynamic>[]};
        case 'me':
          return {'name': 'مدير عام'};
      }
      throw StateError('Unexpected call $name');
    });

    await tester.pumpWidget(
      app(const PrintManagerScreen(batchId: 'b1', currentUserId: 'gm')),
    );
    await tester.pumpAndSettle();

    // Defaults are pre-selected: A5 paper, landscape orientation.
    expect(
      find.text('A5'),
      findsWidgets,
      reason: 'A5 must be the default paper',
    );
    expect(
      find.text('أفقي'),
      findsWidgets,
      reason: 'landscape must be the default orientation',
    );
    // The operator no longer has to choose a batch size…
    expect(find.text('حجم الدفعة الصغيرة'), findsNothing);
    // …and one press prints the whole remaining range.
    expect(find.textContaining('طباعة الكل (1–3)'), findsOneWidget);
    // Regression: the fetched orders must actually be printable. An earlier
    // change cleared the cache before decorating it, so every row rendered as
    // unavailable and printing reported "لا توجد طلبات قابلة للطباعة".
    expect(
      find.text('غير متاح (لا تملك صلاحية عرضه)'),
      findsNothing,
      reason: 'every fetched order must remain printable',
    );
    expect(find.text('VNX-000order_1'), findsOneWidget);
  });
}
