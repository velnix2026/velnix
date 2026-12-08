import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velnix/core/theme.dart';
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
  home: Scaffold(body: child),
);

void main() {
  testWidgets('the update notice offers an open action and a close action', (
    tester,
  ) async {
    var opened = 0;
    var closed = 0;
    await tester.pumpWidget(
      app(UpdateNoticeBanner(onOpen: () => opened++, onClose: () => closed++)),
    );
    await tester.pumpAndSettle();

    expect(find.text('لديك تحديث جديد في Velnix'), findsOneWidget);
    expect(find.text('فتح'), findsOneWidget);
    // The close control is what lets the user dismiss the notice on web, where
    // an overlay SnackBar previously lingered with no way out.
    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(closed, 0);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the notice is a thin bar that never fills the screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      app(
        Column(
          children: [
            UpdateNoticeBanner(onOpen: () {}, onClose: () {}),
            const Expanded(child: Center(child: Text('محتوى الصفحة'))),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final banner = tester.getRect(find.byType(UpdateNoticeBanner));
    final content = tester.getRect(find.text('محتوى الصفحة'));
    // The banner is a compact strip at the top; the page starts BELOW it, so the
    // in-body notice can never cover half the screen the way the old overlay did.
    expect(banner.height, lessThan(90));
    expect(banner.top, lessThan(content.top));
    expect(content.top, greaterThanOrEqualTo(banner.bottom));
    expect(content.bottom, lessThanOrEqualTo(844));
    expect(tester.takeException(), isNull);
  });
}
