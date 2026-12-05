import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'live/live_app.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/theme.dart';
import 'core/runtime_config.dart';
import 'core/firebase_configuration.dart';
import 'core/app_check_gate.dart';
import 'core/auth_persistence.dart';
import 'data/demo_store.dart';
import 'screens/login_screen.dart';
import 'screens/shell_screen.dart';

/// Launch the existing UI preview explicitly with --dart-define=VELNIX_MODE=demo.
/// Default launch uses Firebase Auth and live callable services.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const mode = String.fromEnvironment('VELNIX_MODE', defaultValue: 'live');
  const config = RuntimeConfig(
    mode: mode,
    environment: String.fromEnvironment(
      'VELNIX_ENVIRONMENT',
      defaultValue: 'development',
    ),
    debugAppCheck: bool.fromEnvironment('VELNIX_DEBUG_APPCHECK'),
  );
  try {
    config.validate(release: kReleaseMode);
  } catch (_) {
    runApp(const SetupFailureApp());
    return;
  }
  if (mode == 'demo') {
    runApp(const VelnixApp());
    return;
  }
  try {
    const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
    if (apiKey.isNotEmpty) {
      FirebaseConfiguration.validate(
        FirebaseConfiguration.supplied,
        web: kIsWeb,
        platform: defaultTargetPlatform,
      );
      await Firebase.initializeApp(options: FirebaseConfiguration.supplied);
    } else {
      if (kIsWeb) throw StateError('يلزم ملف إعداد Web المحلي');
      await Firebase.initializeApp();
    }
    config.validateProject(Firebase.app().options.projectId);
    // Keep the employee signed in across restarts/visits until they explicitly
    // sign out. Web only: native platforms persist the session on disk already.
    await AuthPersistence(
      isWeb: kIsWeb,
      setLocal: () => FirebaseAuth.instance.setPersistence(Persistence.LOCAL),
    ).ensure();
    const webSiteKey = String.fromEnvironment('FIREBASE_APPCHECK_SITE_KEY');
    const androidSiteKey = String.fromEnvironment(
      'VELNIX_ANDROID_APPCHECK_SITE_KEY',
      defaultValue: FirebaseConfiguration.androidReCaptchaSiteKeyDefault,
    );
    const androidProvider = String.fromEnvironment(
      'VELNIX_ANDROID_APPCHECK',
      defaultValue: 'recaptcha_enterprise',
    );
    const debugAppCheck = bool.fromEnvironment('VELNIX_DEBUG_APPCHECK');
    if (debugAppCheck && kReleaseMode) {
      throw StateError('App Check debug غير مسموح في إصدار الإنتاج');
    }
    if (kIsWeb && webSiteKey.trim().isEmpty) {
      runApp(
        const SetupFailureApp(
          message: FirebaseConfiguration.enterpriseSiteKeyRequired,
        ),
      );
      return;
    }
    if (!kIsWeb || webSiteKey.isNotEmpty) {
      AppCheckGate.configure(
        () => FirebaseAppCheck.instance.activate(
          providerAndroid: debugAppCheck
              ? const AndroidDebugProvider()
              // reCAPTCHA Enterprise on Android works for an APK installed
              // outside Google Play (no Play Console registration required).
              // Play Integrity is kept as an explicit opt-in for store builds.
              : FirebaseConfiguration.usePlayIntegrityOnAndroid(androidProvider)
              ? const AndroidPlayIntegrityProvider()
              : const AndroidReCaptchaProvider(androidSiteKey),
          providerApple: debugAppCheck
              ? const AppleDebugProvider()
              : const AppleDeviceCheckProvider(),
          providerWeb: kIsWeb
              ? FirebaseConfiguration.webAppCheckProvider(webSiteKey)
              : null,
        ),
      );
    }
    // Native builds must install the App Check provider before any Firebase
    // product (Firestore/Auth/Functions) attaches its request interceptor.
    // Activating lazily left the provider uninstalled on Android, so callable
    // requests went out with a placeholder token and were rejected. Web stays
    // lazy so the login screen does not pay for reCAPTCHA up front.
    if (!kIsWeb) {
      await AppCheckGate.wait();
    }
    // A dedicated Print Manager window is requested by `?velnixPrint=<batchId>`.
    // It must boot Firebase/Auth exactly like the main app (it shares the browser
    // session) but render ONLY the manager, so the main site stays usable in its
    // own window while a long print queue runs.
    if (kIsWeb) {
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 300),
          AppCheckGate.wait,
        ),
      );
      final printBatchId = Uri.base.queryParameters['velnixPrint'];
      if (printBatchId != null && printBatchId.isNotEmpty) {
        runApp(VelnixPrintManagerApp(batchId: printBatchId));
        return;
      }
    }
    runApp(const VelnixLiveApp());
  } catch (_) {
    runApp(const SetupFailureApp());
  }
}

class SetupFailureApp extends StatelessWidget {
  const SetupFailureApp({
    super.key,
    this.message =
        'تعذر بدء التطبيق. راجع إعدادات بيئة التشغيل وFirebase وApp Check مع مسؤول المؤسسة.',
  });
  final String message;
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: velnixTheme(),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(message, textAlign: TextAlign.center),
          ),
        ),
      ),
    ),
  );
}

class VelnixApp extends StatefulWidget {
  const VelnixApp({super.key});
  @override
  State<VelnixApp> createState() => _VelnixAppState();
}

class _VelnixAppState extends State<VelnixApp> {
  final DemoStore _store = DemoStore();
  bool _loggedIn = false;
  @override
  void dispose() {
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StoreScope(
    store: _store,
    child: MaterialApp(
      title: 'Velnix — إدارة الطلبات',
      debugShowCheckedModeBanner: false,
      theme: velnixTheme(),
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: _loggedIn
          ? ShellScreen(onLogout: () => setState(() => _loggedIn = false))
          : LoginScreen(onDemoLogin: () => setState(() => _loggedIn = true)),
    ),
  );
}
