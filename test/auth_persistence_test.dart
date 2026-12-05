import 'package:flutter_test/flutter_test.dart';
import 'package:velnix/core/auth_persistence.dart';

void main() {
  test('web pins local (durable) persistence exactly once', () async {
    var calls = 0;
    await AuthPersistence(isWeb: true, setLocal: () async => calls++).ensure();
    expect(calls, 1);
  });

  test('native platforms rely on the SDK default and never touch it', () async {
    var calls = 0;
    await AuthPersistence(isWeb: false, setLocal: () async => calls++).ensure();
    expect(calls, 0);
  });

  test('a persistence failure never blocks launch', () async {
    await expectLater(
      AuthPersistence(
        isWeb: true,
        setLocal: () async => throw StateError('localStorage unavailable'),
      ).ensure(),
      completes,
    );
  });
}
