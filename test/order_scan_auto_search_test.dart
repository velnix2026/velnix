import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velnix/core/theme.dart';
import 'package:velnix/live/gateway.dart';
import 'package:velnix/live/live_app.dart';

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

SessionPolicy gm() =>
    SessionPolicy({'id': 'gm', 'role': 'generalManager', 'active': true});

Map<String, dynamic> order(String id, String number, String customer) => {
  'id': id,
  'orderNumber': number,
  'barcodeValue': number,
  'customer': customer,
  'status': 'created',
  'phone': '0790000000',
};

void main() {
  final original = VelnixGateway.instance;
  tearDown(() => VelnixGateway.instance = original);

  testWidgets('a finished scan searches the whole code immediately', (
    tester,
  ) async {
    final searches = <String>[];
    VelnixGateway.instance = VelnixGateway.forTesting((name, data) async {
      switch (name) {
        case 'searchOrders':
          searches.add(data['query']?.toString() ?? '');
          return {
            'items': [order('o1', 'VNX-000039', 'عميل ممسوح')],
            'nextAfterId': null,
            'limited': false,
          };
        case 'listOrders':
          return {'items': <dynamic>[], 'nextAfterId': null};
        case 'listCompanies':
        case 'listAllowedPages':
        case 'listOrderCreators':
          return {'items': <dynamic>[], 'more': false, 'afterId': null};
      }
      throw StateError('Unexpected call $name');
    });

    await tester.pumpWidget(app(LiveOrders(policy: gm())));
    await tester.pumpAndSettle();

    final dynamic s = tester.state(find.byType(LiveOrders));
    s.search.text = 'VNX-000039';
    s.webScanComplete();
    await tester.pumpAndSettle();

    expect(
      searches,
      contains('VNX-000039'),
      reason: 'a completed scan must search without an explicit Enter tap',
    );
    expect(find.text('عميل ممسوح'), findsOneWidget);
  });

  testWidgets('bulk scan adds matches once, de-duplicated, and selected', (
    tester,
  ) async {
    VelnixGateway.instance = VelnixGateway.forTesting((name, data) async {
      switch (name) {
        case 'searchOrders':
          final q = data['query']?.toString() ?? '';
          if (q == 'VNX-000001') {
            return {
              'items': [order('a', 'VNX-000001', 'طلب أ')],
              'nextAfterId': null,
              'limited': false,
            };
          }
          if (q == 'VNX-000002') {
            return {
              'items': [order('b', 'VNX-000002', 'طلب ب')],
              'nextAfterId': null,
              'limited': false,
            };
          }
          return {'items': <dynamic>[], 'nextAfterId': null, 'limited': false};
        case 'listOrders':
          return {'items': <dynamic>[], 'nextAfterId': null};
        case 'listCompanies':
        case 'listAllowedPages':
        case 'listOrderCreators':
          return {'items': <dynamic>[], 'more': false, 'afterId': null};
      }
      throw StateError('Unexpected call $name');
    });

    await tester.pumpWidget(app(LiveOrders(policy: gm())));
    await tester.pumpAndSettle();

    final dynamic s = tester.state(find.byType(LiveOrders));
    s.webScanBulk = true;
    await s.webRunScan('VNX-000001');
    await tester.pumpAndSettle();
    await s.webRunScan('VNX-000002');
    await tester.pumpAndSettle();
    await s.webRunScan('VNX-000001'); // re-scan must NOT duplicate
    await tester.pumpAndSettle();

    expect(s.rows.length, 2, reason: 'a re-scanned order is never duplicated');
    expect(s.selected.contains('a'), isTrue);
    expect(s.selected.contains('b'), isTrue);
    expect(s.selectionMode, isTrue, reason: 'scanned orders are selected');
  });

  testWidgets(
    'a scan burst empties the box for the next code, a manual search keeps it',
    (tester) async {
      VelnixGateway.instance = VelnixGateway.forTesting((name, data) async {
        switch (name) {
          case 'searchOrders':
            return {
              'items': <dynamic>[],
              'nextAfterId': null,
              'limited': false,
            };
          case 'listOrders':
            return {'items': <dynamic>[], 'nextAfterId': null};
          case 'listCompanies':
          case 'listAllowedPages':
          case 'listOrderCreators':
            return {'items': <dynamic>[], 'more': false, 'afterId': null};
        }
        throw StateError('Unexpected call $name');
      });

      await tester.pumpWidget(app(LiveOrders(policy: gm())));
      await tester.pumpAndSettle();

      final dynamic s = tester.state(find.byType(LiveOrders));
      // A scanner types the code as a fast burst of keystrokes. The field sets
      // its text then calls onChanged for each key, exactly like TextField.
      s.webScanKeystroke('V');
      s.search.text = 'V';
      s.webScanKeystroke('VN');
      s.search.text = 'VN';
      s.webScanKeystroke('VNX-000039');
      s.search.text = 'VNX-000039';
      s.webScanComplete();
      await tester.pumpAndSettle();
      expect(
        s.search.text,
        isEmpty,
        reason:
            'a scan ends with a clean box so the next code cannot concatenate',
      );

      // A slow typist pressing Enter: the typed text must survive the search.
      s.search.text = 'عميل';
      s.webScanComplete();
      await tester.pumpAndSettle();
      expect(
        s.search.text,
        'عميل',
        reason: 'a manual search must keep the operator text untouched',
      );
    },
  );

  testWidgets('an unknown scan reports clearly and does not block', (
    tester,
  ) async {
    VelnixGateway.instance = VelnixGateway.forTesting((name, data) async {
      switch (name) {
        case 'searchOrders':
          return {'items': <dynamic>[], 'nextAfterId': null, 'limited': false};
        case 'listOrders':
          return {'items': <dynamic>[], 'nextAfterId': null};
        case 'listCompanies':
        case 'listAllowedPages':
        case 'listOrderCreators':
          return {'items': <dynamic>[], 'more': false, 'afterId': null};
      }
      throw StateError('Unexpected call $name');
    });

    await tester.pumpWidget(app(LiveOrders(policy: gm())));
    await tester.pumpAndSettle();

    final dynamic s = tester.state(find.byType(LiveOrders));
    await s.webRunScan('VNX-999999');
    await tester.pumpAndSettle();

    expect(
      s.webScanStatus?.toString().contains('لم يتم العثور'),
      isTrue,
      reason: 'a not-found scan must report a clear message',
    );
  });

  testWidgets('scans accumulate by default — no «مسح متتالي» needed', (
    tester,
  ) async {
    VelnixGateway.instance = VelnixGateway.forTesting((name, data) async {
      switch (name) {
        case 'searchOrders':
          final q = data['query']?.toString() ?? '';
          if (q == 'VNX-000001') {
            return {
              'items': [order('a', 'VNX-000001', 'طلب أ')],
              'nextAfterId': null,
              'limited': false,
            };
          }
          if (q == 'VNX-000002') {
            return {
              'items': [order('b', 'VNX-000002', 'طلب ب')],
              'nextAfterId': null,
              'limited': false,
            };
          }
          return {'items': <dynamic>[], 'nextAfterId': null, 'limited': false};
        case 'listOrders':
          return {'items': <dynamic>[], 'nextAfterId': null};
        case 'listCompanies':
        case 'listAllowedPages':
        case 'listOrderCreators':
          return {'items': <dynamic>[], 'more': false, 'afterId': null};
      }
      throw StateError('Unexpected call $name');
    });

    await tester.pumpWidget(app(LiveOrders(policy: gm())));
    await tester.pumpAndSettle();

    final dynamic s = tester.state(find.byType(LiveOrders));
    await s.webRunScan('VNX-000001');
    await tester.pumpAndSettle();
    await s.webRunScan('VNX-000002');
    await tester.pumpAndSettle();

    expect(
      s.rows.length,
      2,
      reason: 'a second scan must ADD to the first, never replace it',
    );
    expect(find.text('طلب أ'), findsOneWidget);
    expect(find.text('طلب ب'), findsOneWidget);
  });
}
