import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:math';
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'notifications_service.dart';
import 'push_routing.dart';
import 'order_filters.dart';
import 'date_range_field.dart';
import 'directory_panel.dart';
import 'jordan_locations.dart';
import 'live_stores.dart';
import 'live_settings.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import '../printing/order_printing.dart';
import '../printing/bulk_printing.dart';
import '../printing/print_window.dart';
import 'file_download.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import '../core/dates.dart';
import '../core/order_paste.dart';
import '../core/page_logo.dart';
import '../models/entities.dart';
import '../models/shipping_status.dart';
import 'gateway.dart';
import 'sync_service.dart';

part 'live_dashboard.dart';
part 'live_orders.dart';
part 'live_orders_web.dart';
part 'bulk_dispatch_report.dart';
part 'live_print_manager.dart';
part 'live_order_journey.dart';
part 'live_bucket_status.dart';
part 'live_admin.dart';
part 'live_pages.dart';
part 'live_barcode.dart';
part 'live_bulk_ops.dart';
part 'live_account.dart';
part 'live_notices.dart';
part 'live_operations.dart';

/// Decides whether an authenticated workspace should end the Firebase session.
///
/// The `unauthenticated` callable code covers both a genuinely invalid session
/// and a transient App Check/transport rejection. Ending the session is only
/// correct when Firebase Auth no longer holds a user; a transient failure must
/// keep the valid session so the employee can retry. Pure so it is unit-tested.
bool shouldEndSession({required String? errorCode, required bool hasAuthUser}) {
  return errorCode == 'unauthenticated' && !hasAuthUser;
}

/// Turns a session-load failure into a clear, non-technical Arabic message.
///
/// It never prints a raw SDK string: a rejected App Check / device-attestation
/// token surfaces from the SDK as "Unauthenticated" (English) and must not be
/// shown. Our own backend messages are Arabic (they may embed a brand token
/// such as "Google"), so those are preserved.
String sessionErrorMessage(Object? error) {
  if (error is VelnixException) {
    final m = error.message.trim();
    if (_looksLikeArabicGuidance(m)) return m;
    if (error.code == 'unauthenticated') {
      return 'تعذر التحقق من أمان الجهاز أو الاتصال. تأكد من الإنترنت ثم أعد المحاولة.';
    }
    return 'تعذر تحميل بيانات الحساب. أعد المحاولة، وإذا استمر الخطأ راجع مسؤول المؤسسة.';
  }
  return 'تعذر تحميل بيانات الحساب. أعد المحاولة، وإذا استمر الخطأ راجع مسؤول المؤسسة.';
}

/// True when [value] is our backend's own guidance: mostly Arabic. A raw SDK
/// string ("Unauthenticated", "App Check token rejected") is Latin-first and is
/// rejected; a legitimate Arabic sentence that merely contains a brand name
/// (e.g. "Google") is accepted.
bool _looksLikeArabicGuidance(String value) {
  if (value.isEmpty) return false;
  final firstRune = value.runes.first;
  if (firstRune < 0x0600 || firstRune > 0x06FF) return false;
  final arabic = RegExp(r'[\u0600-\u06FF]').allMatches(value).length;
  final latin = RegExp(r'[A-Za-z]').allMatches(value).length;
  return arabic >= latin;
}

final statusLabels = <String, String>{
  for (final status in OrderStatus.values) status.name: status.label,
};
const googleEnabled =
    bool.fromEnvironment('VELNIX_GOOGLE_ENABLED') &&
    bool.fromEnvironment('VELNIX_TEST_GOOGLE_ENABLED');

final statusColors = <String, Color>{
  for (final status in OrderStatus.values) status.name: status.color,
};

/// Colour for each carrier (Click) shipping state. Colour is never the only
/// signal: the Arabic label always accompanies it. Shared by the orders list and
/// the order-details banner so both always agree.
Color shippingStatusColor(ShippingStatus? status) => switch (status) {
  ShippingStatus.awaitingPickup => const Color(0xFFB26A00),
  ShippingStatus.carrierWarehouse => const Color(0xFF5B4BC4),
  ShippingStatus.outForDelivery => const Color(0xFF176391),
  ShippingStatus.delivered => const Color(0xFF006D55),
  ShippingStatus.partiallyDelivered => const Color(0xFF00756F),
  ShippingStatus.deferred => const Color(0xFF965B10),
  ShippingStatus.cancelled => VColors.danger,
  ShippingStatus.returned => const Color(0xFF9F520E),
  ShippingStatus.partiallyReturned => const Color(0xFFB15A12),
  ShippingStatus.returnedWarehouse => const Color(0xFF7A3E0A),
  ShippingStatus.inShippingToSender => const Color(0xFF8A4A0F),
  ShippingStatus.clientReceivedReturn => const Color(0xFF6B3608),
  null => VColors.muted,
};

/// The label + colour a LIST row shows for an order. When the order is with a
/// delivery company and its live shipment state is known, the carrier state wins
/// — it is the real-world progress the store cannot change (the delivery company
/// moved it). Otherwise the internal status the store controls is shown.
///
/// This is presentation only: it is NEVER persisted, it never derives one status
/// from the other and it never writes anything. The internal status keeps its
/// own value in `status`/`internalStatus`; this only chooses what the chip says.
({String label, Color color}) listStatusFor(Map<String, dynamic> order) {
  final carrier = ShippingStatus.parse(order['shippingStatus']);
  if (carrier != null) {
    return (label: carrier.label, color: shippingStatusColor(carrier));
  }
  final status = order['status']?.toString() ?? 'created';
  return (
    label: statusLabels[status] ?? status,
    color: statusColors[status] ?? VColors.brand,
  );
}

const eventLabels = {
  'created': 'إنشاء الطلب',
  'edited': 'تعديل بيانات الطلب',
  'status_changed': 'تغيير الحالة',
  'status_corrected': 'تصحيح إداري للحالة',
  'company_assigned': 'إسناد شركة توصيل',
  'company_unassigned': 'إزالة إسناد شركة التوصيل',
  'sent_to_delivery': 'إرسال الشحنة',
  'remote_status': 'تحديث شركة التوصيل',
  'dispatch_exception_resolved': 'مراجعة نتيجة الإرسال',
  'dispatch_preparation_failed': 'تعذر تجهيز الاتصال قبل إرسال الشحنة',
  'dispatch_attempt_failed': 'نتيجة إرسال الشحنة تحتاج مراجعة',
  'click_reconciled': 'ربط شحنة Click',
  'click_status_synced': 'تحديث حالة Click',
  'click_status_stale': 'تجاهل حالة Click أقدم',
  'click_status_conflict': 'تعارض حالة Click',
  'click_sync_failed': 'فشل مزامنة Click',
  'carrier_deletion_confirmed': 'تأكيد حذف الشحنة لدى الشركة',
  'carrier_deletion_flagged': 'شحنة مشتبه بحذفها (تحتاج تحقق)',
  'carrier_deletion_cleared': 'إلغاء إشارة حذف الشحنة',
};
String eventLabel(dynamic action, [dynamic details]) {
  if (action?.toString() == 'company_assigned' &&
      details is Map &&
      details['companyId'] == null) {
    return 'إزالة إسناد شركة التوصيل';
  }
  return eventLabels[action?.toString()] ?? 'تحديث الطلب';
}

String syncSourceLabel(dynamic source) => switch (source) {
  'webhook' => 'تحديث من شركة التوصيل',
  'poll' => 'مزامنة آلية',
  _ => 'تحديث حالة الشحنة',
};

/// Arabic label for a known event-detail key, falling back to the raw key.
String eventDetailLabel(dynamic key) => switch (key?.toString()) {
  'status' => 'الحالة الجديدة',
  'from' => 'من حالة',
  'to' => 'إلى حالة',
  'companyId' => 'شركة التوصيل',
  'tracking' || 'trackingNumber' => 'رقم التتبع',
  'outcome' => 'النتيجة',
  'reason' => 'السبب',
  'rawStatus' => 'حالة الشركة',
  'statusDate' => 'تاريخ الحالة',
  'shippingStatus' => 'حالة الشحن',
  'source' => 'المصدر',
  'clickOrderId' => 'رقم شحنة Click',
  'clickOrderRef' => 'مرجع الشحنة',
  'completionSource' => 'مصدر الإكمال',
  _ => key?.toString() ?? '',
};

/// Renders a detail value in a user-friendly way (status names, sources).
String eventDetailValue(dynamic key, dynamic value) {
  final k = key?.toString();
  final v = value?.toString() ?? '';
  if (k == 'status' || k == 'shippingStatus' || k == 'rawStatus') {
    return statusLabels[v] ?? v;
  }
  if (k == 'source') return syncSourceLabel(v);
  if (k == 'outcome') {
    return v == 'shipment_exists'
        ? 'الشحنة موجودة'
        : (v == 'not_created' ? 'لم تُنشأ' : v);
  }
  return v;
}

String auditActionLabel(dynamic action, [dynamic extra]) {
  final value = action?.toString() ?? '';
  if (value.startsWith('order.')) {
    return eventLabel(value.substring(6), extra);
  }
  return const {
        'company.saved': 'حفظ بيانات شركة التوصيل',
        'company.archived': 'أرشفة شركة التوصيل',
        'company.restored': 'استعادة شركة التوصيل',
        'member.created': 'إضافة موظف',
        'join.requested': 'طلب انضمام',
        'join.approved': 'الموافقة على الانضمام',
        'join.rejected': 'رفض طلب الانضمام',
        'member.updated': 'تحديث بيانات الموظف وصلاحياته',
        'member.password_reset': 'إعادة تعيين كلمة مرور الموظف',
        'settings.updated': 'تحديث إعدادات المؤسسة',
      }[value] ??
      'عملية مسجلة';
}

/// Below this width the shell shows the phone bottom bar; tablets and
/// desktops keep the rail/drawer navigation only.
bool isPhoneShellWidth(double width) => width < 768;

final liveNavigatorKey = GlobalKey<NavigatorState>();
String displayAmount(dynamic amount) =>
    amount is num ? '${amount.toStringAsFixed(3)} د.أ' : '—';

/// Enriches an order map for printing with organization settings and the logo
/// of the ORDER'S OWN page only. It never borrows another page's logo: the page
/// is looked up by the order's immutable `pageId`. When the page is archived or
/// the logo is absent the print falls back to the page NAME (never a broken
/// image). This must not be cached across accounts.
Future<Map<String, dynamic>> withPageBranding(
  Map<String, dynamic> order,
) async {
  final merged = Map<String, dynamic>.from(order);
  try {
    final settings = await VelnixGateway.instance.call('getSettings');
    for (final key in ['organizationName', 'receiptFooter']) {
      if (!merged.containsKey(key) && settings[key] != null) {
        merged[key] = settings[key];
      }
    }
  } catch (_) {}
  final pageId = merged['pageId']?.toString();
  if (pageId != null && pageId.isNotEmpty) {
    try {
      final pages = await VelnixGateway.instance.allowedPages();
      final items = (pages['items'] as List? ?? []).map(
        (e) => Map<String, dynamic>.from(e as Map),
      );
      for (final p in items) {
        if (p['id']?.toString() == pageId) {
          if (p['logoDataUri'] != null) {
            merged['logoDataUri'] = p['logoDataUri'];
          }
          if (p['name'] != null &&
              (merged['pageName'] ?? '').toString().isEmpty) {
            merged['pageName'] = p['name'];
          }
          break;
        }
      }
    } catch (_) {}
  }
  return merged;
}

/// Batch variant for bulk printing: fetches organization settings and the
/// caller's allowed pages ONCE, then decorates each order with its OWN page's
/// logo (never another page's). Orders whose page is not in the allowed set
/// keep their stored page name and simply print without a logo.
Future<List<Map<String, dynamic>>> decorateOrdersForPrint(
  List<Map<String, dynamic>> orders,
) async {
  Map<String, dynamic> settings = const {};
  try {
    settings = await VelnixGateway.instance.call('getSettings');
  } catch (_) {}
  final logoByPage = <String, String>{};
  final nameByPage = <String, String>{};
  final phoneByPage = <String, String>{};
  final whatsappByPage = <String, String>{};
  try {
    final pages = await VelnixGateway.instance.allowedPages();
    for (final p in (pages['items'] as List? ?? []).map(
      (e) => Map<String, dynamic>.from(e as Map),
    )) {
      final id = p['id']?.toString();
      if (id == null) continue;
      if (p['logoDataUri'] != null) {
        logoByPage[id] = p['logoDataUri'].toString();
      }
      if (p['name'] != null) {
        nameByPage[id] = p['name'].toString();
      }
      if ((p['phone'] ?? '').toString().isNotEmpty) {
        phoneByPage[id] = p['phone'].toString();
      }
      if ((p['whatsapp'] ?? '').toString().isNotEmpty) {
        whatsappByPage[id] = p['whatsapp'].toString();
      }
    }
  } catch (_) {}
  return [
    for (final o in orders)
      {
        ...o,
        if (!o.containsKey('organizationName') &&
            settings['organizationName'] != null)
          'organizationName': settings['organizationName'],
        if (!o.containsKey('receiptFooter') &&
            settings['receiptFooter'] != null)
          'receiptFooter': settings['receiptFooter'],
        if (logoByPage[o['pageId']?.toString()] != null)
          'logoDataUri': logoByPage[o['pageId']?.toString()],
        if ((o['pageName'] ?? '').toString().isEmpty &&
            nameByPage[o['pageId']?.toString()] != null)
          'pageName': nameByPage[o['pageId']?.toString()],
        // Contact fallback only for active allowed pages. Archived pages are
        // intentionally absent from this list; their orders keep the snapshot
        // captured at creation and are never enriched from a closed page.
        if ((o['pagePhone'] ?? '').toString().isEmpty &&
            phoneByPage[o['pageId']?.toString()] != null)
          'pagePhone': phoneByPage[o['pageId']?.toString()],
        if ((o['pageWhatsapp'] ?? '').toString().isEmpty &&
            whatsappByPage[o['pageId']?.toString()] != null)
          'pageWhatsapp': whatsappByPage[o['pageId']?.toString()],
      },
  ];
}

class VelnixLiveApp extends StatelessWidget {
  const VelnixLiveApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Velnix — إدارة الطلبات',
    debugShowCheckedModeBanner: false,
    theme: velnixTheme(),
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: (context, child) => Directionality(
      textDirection: TextDirection.rtl,
      child: child ?? const SizedBox(),
    ),
    navigatorKey: liveNavigatorKey,
    home: StreamBuilder<User?>(
      stream: VelnixGateway.instance.auth.authStateChanges(),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return snap.data == null
            ? const LiveLogin()
            : AuthenticatedWorkspace(key: ValueKey(snap.data!.uid));
      },
    ),
  );
}

class LiveLogin extends StatefulWidget {
  const LiveLogin({super.key});
  @override
  State<LiveLogin> createState() => _LiveLoginState();
}

class _LiveLoginState extends State<LiveLogin> {
  bool busy = false;
  String? error;
  String? info;
  bool obscurePassword = true;
  final formKey = GlobalKey<FormState>();
  final email = TextEditingController();
  final password = TextEditingController();
  static Future<void>? _googleInitialization;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    super.dispose();
  }

  String? _emailValidator(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'أدخل البريد الإلكتروني';
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(text)) {
      return 'أدخل بريداً إلكترونياً صالحاً';
    }
    return null;
  }

  String _emailError(FirebaseAuthException e) => switch (e.code) {
    'invalid-email' => 'أدخل بريداً إلكترونياً صالحاً',
    'user-disabled' => 'هذا الحساب معطل؛ راجع مسؤول المؤسسة',
    'user-not-found' ||
    'wrong-password' ||
    'invalid-credential' => 'البريد الإلكتروني أو كلمة المرور غير صحيحة',
    'email-not-verified' => 'وثّق بريدك الإلكتروني قبل تسجيل الدخول',
    'too-many-requests' => 'محاولات كثيرة؛ انتظر قليلاً ثم أعد المحاولة',
    'network-request-failed' => 'تعذر الاتصال؛ تحقق من الشبكة ثم أعد المحاولة',
    'operation-not-allowed' =>
      'تسجيل الدخول بالبريد غير مفعّل؛ راجع مسؤول Firebase',
    _ => 'تعذر تسجيل الدخول. تحقق من البريد وكلمة المرور.',
  };

  Future<void> signInWithEmailPassword() async {
    if (busy || !(formKey.currentState?.validate() ?? false)) return;
    setState(() {
      busy = true;
      error = null;
      info = null;
    });
    try {
      final credential = await VelnixGateway.instance.auth
          .signInWithEmailAndPassword(
            email: email.text.trim(),
            password: password.text,
          );
      final user = credential.user;
      if (user == null || !user.emailVerified) {
        VelnixGateway.instance.clearCache();
        await VelnixGateway.instance.auth.signOut();
        throw FirebaseAuthException(
          code: 'email-not-verified',
          message: 'email not verified',
        );
      }
      // authStateChanges opens the workspace. Cloud Functions still require an
      // active members/{uid} record; login alone grants no Velnix permission.
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => error = _emailError(e));
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'تعذر تسجيل الدخول. تحقق من البريد وكلمة المرور.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> sendPasswordReset() async {
    final address = email.text.trim();
    final validation = _emailValidator(address);
    if (validation != null) {
      setState(() => error = validation);
      return;
    }
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      info = null;
    });
    try {
      await VelnixGateway.instance.auth.sendPasswordResetEmail(email: address);
      if (mounted) {
        setState(
          () => info =
              'أُرسل رابط إعادة تعيين كلمة المرور إلى بريدك الإلكتروني إن كان الحساب موجوداً.',
        );
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => error = _emailError(e));
    } catch (_) {
      if (mounted) {
        setState(() => error = 'تعذر إرسال رابط إعادة التعيين الآن.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> signInWithGoogle() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      info = null;
    });
    try {
      if (kIsWeb) {
        await VelnixGateway.instance.auth.signInWithPopup(GoogleAuthProvider());
      } else if ([
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ].contains(defaultTargetPlatform)) {
        final google = GoogleSignIn.instance;
        final initialization = _googleInitialization ??= google.initialize(
          serverClientId:
              const String.fromEnvironment(
                'GOOGLE_WEB_CLIENT_ID',
                defaultValue: '',
              ).isEmpty
              ? null
              : const String.fromEnvironment('GOOGLE_WEB_CLIENT_ID'),
        );
        try {
          await initialization;
        } catch (_) {
          if (identical(_googleInitialization, initialization)) {
            _googleInitialization = null;
          }
          rethrow;
        }
        final account = await google.authenticate();
        final auth = account.authentication;
        if (auth.idToken == null) {
          throw StateError('لم يتم استلام رمز تحقق Google');
        }
        await VelnixGateway.instance.auth.signInWithCredential(
          GoogleAuthProvider.credential(idToken: auth.idToken),
        );
      } else {
        throw UnsupportedError('افتح التطبيق في متصفح مدعوم لتسجيل Google');
      }
      // Authentication alone does not grant Velnix access; Cloud Functions
      // require an active members/{uid} profile on every request.
    } catch (e, st) {
      // Emit only a non-sensitive classification. The raw exception is never
      // printed: GoogleSignInException.details is an opaque Object, and
      // FirebaseAuthException can carry `credential`, either of which may hold
      // identity tokens or authorization codes. Codes and stack frames are
      // enough to diagnose, and no verification level is relaxed.
      if (kDebugMode) {
        final codes = <String>['${e.runtimeType}'];
        if (e is GoogleSignInException) {
          codes.add('google=${e.code}');
        }
        if (e is FirebaseAuthException) {
          codes.add('firebase=${e.code}');
        }
        debugPrint('Velnix: Google sign-in failed (${codes.join('; ')})');
        debugPrintStack(stackTrace: st, label: 'Velnix Google sign-in');
      }
      if (mounted) {
        setState(
          () => error =
              'تعذر تسجيل الدخول بجوجل. تحقق من إعدادات Firebase وربط حساب الموظف.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 470),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Image.asset(
                'assets/images/logo.png',
                width: 96,
                height: 96,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.high,
              ),
              const SizedBox(height: 15),
              const Text(
                'Velnix',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 35, fontWeight: FontWeight.w900),
              ),
              const Text(
                'إدارة الطلبات بذكاء',
                textAlign: TextAlign.center,
                style: TextStyle(color: VColors.muted, fontSize: 15),
              ),
              const SizedBox(height: 30),
              VLivePanel(
                child: Form(
                  key: formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'تسجيل الدخول',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            error!,
                            style: const TextStyle(color: VColors.danger),
                          ),
                        ),
                      if (info != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            info!,
                            style: const TextStyle(color: Color(0xFF006D55)),
                          ),
                        ),
                      TextFormField(
                        controller: email,
                        enabled: !busy,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.email],
                        textInputAction: TextInputAction.next,
                        validator: _emailValidator,
                        decoration: const InputDecoration(
                          labelText: 'البريد الإلكتروني',
                          prefixIcon: Icon(Icons.alternate_email),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: password,
                        enabled: !busy,
                        textDirection: TextDirection.ltr,
                        obscureText: obscurePassword,
                        autofillHints: const [AutofillHints.password],
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => signInWithEmailPassword(),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return 'أدخل كلمة المرور';
                          }
                          if (value.length < 6) {
                            return 'كلمة المرور يجب أن تكون 6 أحرف على الأقل';
                          }
                          return null;
                        },
                        decoration: InputDecoration(
                          labelText: 'كلمة المرور',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            tooltip: obscurePassword
                                ? 'إظهار كلمة المرور'
                                : 'إخفاء كلمة المرور',
                            onPressed: () => setState(
                              () => obscurePassword = !obscurePassword,
                            ),
                            icon: Icon(
                              obscurePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        onPressed: busy ? null : signInWithEmailPassword,
                        icon: busy
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.login),
                        label: const Text('تسجيل الدخول بالبريد'),
                      ),
                      TextButton(
                        onPressed: busy ? null : sendPasswordReset,
                        child: const Text('نسيت كلمة المرور؟'),
                      ),
                      if (googleEnabled) ...[
                        const Row(
                          children: [
                            Expanded(child: Divider()),
                            Padding(
                              padding: EdgeInsets.symmetric(horizontal: 8),
                              child: Text(
                                'أو',
                                style: TextStyle(color: VColors.muted),
                              ),
                            ),
                            Expanded(child: Divider()),
                          ],
                        ),
                        const SizedBox(height: 6),
                        FilledButton.icon(
                          onPressed: busy ? null : signInWithGoogle,
                          icon: busy
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.account_circle_outlined),
                          label: const Text('المتابعة باستخدام Google'),
                        ),
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'الحسابات الجديدة تنتظر موافقة المدير العام. لا يمنح تسجيل الدخول صلاحيات تلقائية.',
                            style: TextStyle(
                              color: VColors.muted,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 15),
              const Text(
                'الوصول للعمل متاح للحسابات المعتمدة فقط',
                textAlign: TextAlign.center,
                style: TextStyle(color: VColors.muted, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class AuthenticatedWorkspace extends StatefulWidget {
  const AuthenticatedWorkspace({super.key});
  @override
  State<AuthenticatedWorkspace> createState() => _AuthenticatedWorkspaceState();
}

class _AuthenticatedWorkspaceState extends State<AuthenticatedWorkspace> {
  late Future<Map<String, dynamic>> _session;
  Future<Map<String, dynamic>> get session => _session;
  set session(Future<Map<String, dynamic>> next) {
    // A policy refresh can fail before the next frame attaches FutureBuilder.
    // Observe it immediately, retaining the same error for the blocking UI.
    next.ignore();
    _session = next;
  }

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? joinDecision;

  Future<Map<String, dynamic>> loadSession() async {
    _prefetchWorkspace();
    try {
      final status = await VelnixGateway.instance.call('joinSession');
      if (status['status'] != 'approved') return status;
      final member = status['member'];
      if (member is Map) {
        return {
          'status': 'approved',
          'member': Map<String, dynamic>.from(member),
        };
      }
      return {
        'status': 'approved',
        'member': await VelnixGateway.instance.me(),
      };
    } on VelnixException catch (e) {
      if (e.code == 'unauthenticated') {
        final user = VelnixGateway.instance.auth.currentUser;
        // A genuinely invalid session (no Firebase user) ends and returns to
        // the login screen.
        if (shouldEndSession(errorCode: e.code, hasAuthUser: user != null)) {
          VelnixGateway.instance.clearCache();
          return {'status': 'signed_out'};
        }
        // The user IS signed in, so 'unauthenticated' means a rejected App Check
        // / device-attestation or a transient token problem. Force a fresh ID
        // token once and retry the call a single time; never loop. If it still
        // fails, keep the session and surface clear guidance so the user can
        // retry rather than being forced to log out.
        try {
          await user!.getIdToken(true);
          final status = await VelnixGateway.instance.call('joinSession');
          if (status['status'] != 'approved') return status;
          final member = status['member'];
          if (member is Map) {
            return {
              'status': 'approved',
              'member': Map<String, dynamic>.from(member),
            };
          }
          return {
            'status': 'approved',
            'member': await VelnixGateway.instance.me(),
          };
        } on VelnixException catch (retry) {
          if (retry.code == 'unauthenticated') rethrow;
          rethrow;
        }
      }
      rethrow;
    }
  }

  void _prefetchWorkspace() {
    unawaited(
      VelnixGateway.instance.dashboard().catchError((_) => <String, dynamic>{}),
    );
    unawaited(
      VelnixGateway.instance.orders().catchError((_) => <String, dynamic>{}),
    );
  }

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? membership;
  String? lastPolicy;
  bool _joinDecisionInitial = true;
  @override
  void initState() {
    super.initState();
    session = loadSession();
    final uid = VelnixGateway.instance.auth.currentUser!.uid;
    joinDecision = FirebaseFirestore.instance
        .doc('joinRequests/$uid')
        .snapshots()
        .listen(
          (snapshot) {
            if (_joinDecisionInitial) {
              _joinDecisionInitial = false;
              return;
            }
            if (mounted) {
              VelnixGateway.instance.clearCache();
              setState(() => session = loadSession());
            }
          },
          onError: (Object error) {
            if (mounted) {
              setState(
                () => session = Future.error(
                  VelnixException('تعذر متابعة قرار الانضمام؛ أعد المحاولة'),
                ),
              );
            }
          },
        );
    membership = FirebaseFirestore.instance
        .doc('members/$uid')
        .snapshots()
        .listen(
          (snap) {
            final d = snap.data();
            final policy =
                '${d?["active"]}:${d?["role"]}:${d?["permissions"]}:${d?["salesSupervisorId"]}:${d?["authorizationVersion"]}';
            if (lastPolicy != null && lastPolicy != policy && mounted) {
              VelnixGateway.instance.clearCache();
              liveNavigatorKey.currentState?.popUntil((route) => route.isFirst);
              setState(() => session = loadSession());
            }
            lastPolicy = policy;
          },
          onError: (Object e) {
            if (mounted) {
              liveNavigatorKey.currentState?.popUntil((route) => route.isFirst);
              setState(
                () => session = Future.error(
                  VelnixException(
                    'تعذر متابعة صلاحيات الحساب؛ أعد تسجيل الدخول',
                  ),
                ),
              );
            }
          },
        );
  }

  @override
  void dispose() {
    membership?.cancel();
    joinDecision?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
    future: session,
    builder: (context, snap) {
      if (snap.connectionState != ConnectionState.done) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (!snap.hasData || snap.hasError) {
        if (snap.hasError) {
          // A transient App Check / transport rejection must never look like a
          // raw "Unauthenticated" crash. The session is kept; the user can
          // retry, and sign-out stays available but is not forced.
          final message = sessionErrorMessage(snap.error);
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.shield_outlined,
                        size: 40,
                        color: VColors.warning,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'تعذر تحميل الحساب',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: VColors.ink, height: 1.5),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () =>
                            setState(() => session = loadSession()),
                        icon: const Icon(Icons.refresh),
                        label: const Text('إعادة المحاولة'),
                      ),
                      TextButton(
                        onPressed: () =>
                            NotificationsService.instance.signOut(),
                        child: const Text('تسجيل الخروج'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      final status = snap.data!['status'];
      if (status != 'approved') {
        return JoinStatusScreen(
          status: status?.toString() ?? 'disabled',
          onRefresh: () => setState(() => session = loadSession()),
          onSignOut: () => NotificationsService.instance.signOut(),
        );
      }
      return LiveShell(
        key: ValueKey(lastPolicy),
        policy: SessionPolicy(
          Map<String, dynamic>.from(snap.data!['member'] as Map),
        ),
      );
    },
  );
}

class JoinStatusScreen extends StatelessWidget {
  const JoinStatusScreen({
    super.key,
    required this.status,
    required this.onRefresh,
    required this.onSignOut,
  });
  final String status;
  final VoidCallback onRefresh, onSignOut;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.verified_user_outlined, size: 56),
            const SizedBox(height: 16),
            Text(switch (status) {
              'pending' => 'حسابك بانتظار موافقة المدير',
              'rejected' => 'تم رفض طلب انضمامك. راجع المدير العام',
              _ => 'حسابك معطل. راجع المدير العام',
            }, textAlign: TextAlign.center),
            TextButton(
              onPressed: onRefresh,
              child: const Text('تحديث حالة الحساب'),
            ),
            TextButton(onPressed: onSignOut, child: const Text('تسجيل الخروج')),
          ],
        ),
      ),
    ),
  );
}

class LiveShell extends StatefulWidget {
  const LiveShell({super.key, required this.policy});
  final SessionPolicy policy;
  @override
  State<LiveShell> createState() => _LiveShellState();
}

class _LiveShellState extends State<LiveShell> with WidgetsBindingObserver {
  final scaffoldKey = GlobalKey<ScaffoldState>();
  StreamSubscription<RemoteMessage>? foregroundPush, openedPush;
  final pushRouting = PushRouting();
  @override
  void initState() {
    super.initState();
    // Real-time sync: one listener on `sync/global` for the whole signed-in
    // session; every data screen re-reads in place when a counter changes. The
    // observer stops it while the app is backgrounded and restarts it on
    // resume, so subscriptions are never duplicated and never run unused.
    WidgetsBinding.instance.addObserver(this);
    SyncService.instance.start();
    // Foreground/opened push wiring must never take the shell down when the
    // messaging plugin or Firebase app is unavailable (e.g. widget tests, web
    // without a configured project). The shell stays usable either way.
    try {
      foregroundPush = FirebaseMessaging.onMessage.listen((message) {
        if (!pushRouting.shouldPresentForeground(message.data['noticeId'])) {
          return;
        }
        _showUpdateBanner(PushRouting.orderTarget(message.data));
      });
      openedPush = FirebaseMessaging.onMessageOpenedApp.listen(openPush);
      FirebaseMessaging.instance
          .getInitialMessage()
          .then((message) {
            if (message != null && mounted) openPush(message);
          })
          .catchError((Object e) {});
    } catch (_) {
      // Push is optional infrastructure; navigation and the rest of the shell
      // keep working without it.
    }
    // A web notification tap re-enters the app at /?order=<id> (the push worker
    // navigates the tab). Open it once this authenticated shell is mounted so the
    // order is read under the signed-in user's permissions. Native always has an
    // empty query, so this is a no-op there.
    final deepLink = PushRouting.deepLinkOrder(Uri.base);
    if (deepLink != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => openOrder(deepLink));
    }
  }

  void openPush(RemoteMessage message) =>
      openOrder(PushRouting.orderTarget(message.data));

  void openOrder(String? id) {
    if (!mounted || id == null) return;
    final navigator = tabKeys[selected]?.currentState ?? Navigator.of(context);
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => LiveOrderDetail(id: id, policy: widget.policy),
      ),
    );
  }

  /// Shows the foreground "new update" banner for an incoming push. A newer push
  /// replaces the current one instead of queuing, so the banner never piles up.
  void _showUpdateBanner(String? orderId) {
    if (!mounted) return;
    updateBannerTimer?.cancel();
    setState(() {
      updateOrderId = orderId;
      updateBannerVisible = true;
    });
    updateBannerTimer = Timer(const Duration(seconds: 12), _hideUpdateBanner);
  }

  void _hideUpdateBanner() {
    updateBannerTimer?.cancel();
    updateBannerTimer = null;
    if (mounted && updateBannerVisible) {
      setState(() => updateBannerVisible = false);
    }
  }

  void _openUpdateOrder() {
    final id = updateOrderId;
    _hideUpdateBanner();
    if (id != null && id.isNotEmpty) openOrder(id);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SyncService.instance.stop();
    foregroundPush?.cancel();
    openedPush?.cancel();
    updateBannerTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Stop the listener while the app is not visible (no needless reads, no
    // duplicate listeners) and resync on return: on resume Firestore delivers a
    // fresh server snapshot and any counter that moved during the pause is
    // applied then.
    switch (state) {
      case AppLifecycleState.resumed:
        SyncService.instance.resume();
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        SyncService.instance.pause();
    }
  }

  Map<String, dynamic> selectedFilters = {};
  bool railCollapsed = false;
  int selected = 0;
  String? selectedStatus;
  String selectedBucket = 'all';
  int refreshVersion = 0;

  // Foreground "new update" banner. It is rendered INSIDE the shell body, never
  // as an overlay, so it pushes the page down instead of covering it, and it
  // carries an explicit close button plus an auto-hide timer so it is always
  // dismissible — including on web, where a queued SnackBar could otherwise
  // linger until the page was reloaded.
  bool updateBannerVisible = false;
  String? updateOrderId;
  Timer? updateBannerTimer;

  /// One nested navigator per top-level destination so detail pages push inside
  /// the shell body. That keeps the app bar and the bottom bar mounted across
  /// orders, order details, create, companies, team and settings instead of a
  /// full-screen route replacing the whole shell.
  final tabKeys = {
    for (final index in [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
      index: GlobalKey<NavigatorState>(debugLabel: 'velnix-tab-$index'),
  };

  /// Tabs are built lazily: an unvisited destination mounts no page, so the
  /// shell keeps issuing only the selected tab's requests on first paint.
  final visitedTabs = <int>{0};
  final titles = [
    'الرئيسية',
    'الطلبات',
    'طلب جديد',
    'شركات التوصيل',
    'الفريق والصلاحيات',
    'العمليات',
    'الإشعارات',
    'التقارير',
    'المزامنة',
    'الصفحات الإلكترونية',
    'إعدادات النظام',
  ];
  final icons = [
    Icons.dashboard_outlined,
    Icons.receipt_long_outlined,
    Icons.add_circle_outline,
    Icons.local_shipping_outlined,
    Icons.groups_outlined,
    Icons.history_outlined,
    Icons.notifications_none_outlined,
    Icons.bar_chart_outlined,
    Icons.sync_outlined,
    Icons.facebook_outlined,
    Icons.settings_outlined,
  ];

  /// Returns a tab to its root page. Called when a top-level destination is
  /// (re)selected so the shell shows the requested section root instead of a
  /// previously opened detail page.
  void _resetTab(int index) {
    tabKeys[index]?.currentState?.popUntil((route) => route.isFirst);
  }

  void toOrders(String bucket, String? status) {
    _resetTab(1);
    setState(() {
      visitedTabs.add(1);
      selected = 1;
      selectedBucket = bucket;
      selectedStatus = status;
      refreshVersion++;
    });
  }

  /// Opens the order search page inside the orders tab so the bottom bar stays
  /// mounted. Reuses LiveOrders' existing searchOrders flow with the query field
  /// focused; the full orders list remains available from the drawer/cards.
  void _openSearch() {
    if (!permittedEntries.contains(1)) return;
    _resetTab(1);
    setState(() {
      visitedTabs.add(1);
      selected = 1;
      selectedBucket = 'all';
      selectedStatus = null;
      refreshVersion++;
    });
    // Push after the tab is built so its nested navigator exists.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      tabKeys[1]?.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => LiveOrderSearchPage(policy: widget.policy),
        ),
      );
    });
  }

  void go(int index) {
    if (!permittedEntries.contains(index)) return;
    // Re-tapping the create slot must never rebuild the form: that would drop
    // unsaved fields without the discard warning.
    if (index == 2 && selected == 2) return;
    // Returning to a top-level destination shows its root, not a stale detail.
    _resetTab(index);
    setState(() {
      visitedTabs.add(index);
      if (index == 1) {
        selectedBucket = 'all';
        selectedStatus = null;
      }
      selected = index;
      refreshVersion++;
    });
  }

  // Operations and audit pages stay implemented for backend/admin use but
  // are intentionally hidden from normal navigation. The order timeline and
  // its sync action remain the employee-facing surfaces.
  List<int> get permittedEntries => [
    0,
    1,
    2,
    3,
    if (widget.policy.can('managePages')) 9,
    if (widget.policy.can('manageEmployees')) 4,
    if (widget.policy.can('viewReports')) 7,
    if (widget.policy.can('manageSettings')) 10,
    6,
  ];

  // Every active role may create orders today, but the shortcut still goes
  // through the same permitted-entry list the rail and drawer use, so a role
  // that loses the entry loses the central button too.
  bool get canCreateOrder => permittedEntries.contains(2);

  // `null` marks the central create-order slot so the bar keeps it in the
  // middle of the RTL sequence: home, orders, create, notifications, menu.
  List<int?> get phoneSlots => [
    if (permittedEntries.contains(0)) 0,
    if (permittedEntries.contains(1)) 1,
    if (canCreateOrder) null,
    if (permittedEntries.contains(6)) 6,
  ];

  Widget _navEntry(int index, {required bool expanded, bool drawer = false}) {
    final active = selected == index;
    if (expanded) {
      return ListTile(
        selected: active,
        selectedTileColor: VColors.softBlue,
        selectedColor: VColors.brand,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        leading: Icon(
          icons[index],
          color: active ? VColors.brand : VColors.muted,
        ),
        title: Text(
          titles[index],
          style: TextStyle(
            fontWeight: active ? FontWeight.w900 : FontWeight.w600,
          ),
        ),
        onTap: () {
          if (drawer) Navigator.pop(context);
          go(index);
        },
      );
    }
    return Tooltip(
      message: titles[index],
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => go(index),
        child: Container(
          height: 56,
          margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          decoration: BoxDecoration(
            color: active ? VColors.softBlue : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            icons[index],
            color: active ? VColors.brand : VColors.muted,
          ),
        ),
      ),
    );
  }

  Widget _accountPanel({required bool expanded, bool drawer = false}) {
    if (!expanded) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          children: [
            Tooltip(
              message: '${widget.policy.name} • ${widget.policy.roleLabel}',
              child: const CircleAvatar(
                radius: 15,
                backgroundColor: VColors.softBlue,
                child: Icon(
                  Icons.person_outline,
                  color: VColors.brand,
                  size: 18,
                ),
              ),
            ),
            const SizedBox(height: 4),
            IconButton(
              tooltip: 'تسجيل الخروج',
              onPressed: () {
                if (drawer) Navigator.pop(context);
                NotificationsService.instance.signOut();
              },
              icon: const Icon(Icons.logout),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 10),
          Row(
            children: [
              const CircleAvatar(
                radius: 17,
                backgroundColor: VColors.softBlue,
                child: Icon(Icons.person_outline, color: VColors.brand),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.policy.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                      ),
                    ),
                    Text(
                      widget.policy.roleLabel,
                      style: const TextStyle(
                        color: VColors.muted,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.password_outlined, size: 20),
            title: const Text(
              'تغيير كلمة المرور',
              style: TextStyle(fontSize: 12.5),
            ),
            onTap: () {
              if (drawer) Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const ChangePasswordScreen(),
                ),
              );
            },
          ),
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.logout, size: 20),
            title: const Text('تسجيل الخروج', style: TextStyle(fontSize: 12.5)),
            onTap: () {
              if (drawer) Navigator.pop(context);
              NotificationsService.instance.signOut();
            },
          ),
        ],
      ),
    );
  }

  Widget _drawer(BuildContext context) => Drawer(
    child: SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
            child: Row(
              children: [
                const VBrandMark(size: 30),
                const SizedBox(width: 9),
                const Text(
                  'Velnix',
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(8),
              children: [
                for (final index in permittedEntries)
                  _navEntry(index, expanded: true, drawer: true),
              ],
            ),
          ),
          _accountPanel(expanded: true, drawer: true),
        ],
      ),
    ),
  );

  Widget _screenFor(int index, BuildContext context) => switch (index) {
    0 => LiveDashboard(
      key: ValueKey('dash$refreshVersion'),
      policy: widget.policy,
      onNavigate: toOrders,
      onOpenBucket: (bucket) => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => LiveBucketStatusGrid(
            policy: widget.policy,
            bucket: bucket,
            onOpenOrders: (b, state, facet) => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => LiveOrdersPage(
                  policy: widget.policy,
                  // The carrier-deletion control list is orthogonal to the
                  // acceptance buckets, so it always opens the store-wide scope
                  // (a deleted shipment may still be a carrier-accepted order).
                  bucket: facet == 'deleted' ? 'all' : b,
                  status: facet == 'status' ? state : null,
                  shippingStatus: facet == 'shipping' ? state : null,
                  dispatch: facet == 'dispatch' ? state : null,
                  deletion: facet == 'deleted' ? state : null,
                ),
              ),
            ),
          ),
        ),
      ),
      onOpenStores: () => Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => const LiveStores()),
      ),
      initialFilters: selectedFilters,
      onFiltersChanged: (value) => selectedFilters = value,
    ),
    1 => LiveOrders(
      key: ValueKey('orders$refreshVersion'),
      policy: widget.policy,
      bucket: selectedBucket,
      status: selectedStatus,
      initialFilters: selectedFilters,
      onFiltersChanged: (value) => selectedFilters = value,
      onCreated: () {
        VelnixGateway.instance.invalidate('dashboard');
        VelnixGateway.instance.invalidate('orders');
        go(0);
      },
    ),
    2 => LiveOrderForm(
      key: ValueKey('form$refreshVersion'),
      policy: widget.policy,
      onSaved: (id) {
        // After a successful save, land on the dashboard (per the client flow)
        // and force a dashboard/orders refresh so counts update. The saved order
        // number is shown by the form's own success message.
        VelnixGateway.instance.invalidate('dashboard');
        VelnixGateway.instance.invalidate('orders');
        go(0);
      },
      onBack: () => go(1),
    ),
    3 => LiveCompanies(
      key: ValueKey('company$refreshVersion'),
      policy: widget.policy,
    ),
    4 => LiveMembers(
      key: ValueKey('people$refreshVersion'),
      policy: widget.policy,
    ),
    6 => LiveNotices(
      key: ValueKey('notices$refreshVersion'),
      policy: widget.policy,
    ),
    5 => LiveAudit(key: ValueKey('audit$refreshVersion')),
    7 => LiveReports(
      key: ValueKey('reports$refreshVersion'),
      policy: widget.policy,
    ),
    8 => LiveSyncCenter(key: ValueKey('sync$refreshVersion')),
    9 => LivePages(
      key: ValueKey('pages$refreshVersion'),
      policy: widget.policy,
    ),
    10 => LiveSettings(key: ValueKey('settings$refreshVersion')),
    _ => LiveAudit(key: ValueKey('audit$refreshVersion')),
  };

  /// Keeps every visited destination's stack alive. Each tab owns a nested
  /// navigator so pushed detail/form pages render under the persistent shell
  /// chrome instead of a full-screen route that hides the bottom bar. Tabs that
  /// were never opened are not built, so they issue no requests.
  Widget _tabs(List<int> entries) => IndexedStack(
    index: entries.contains(selected) ? entries.indexOf(selected) : 0,
    // Expand so the nested navigators fill the shell body. Under loose sizing
    // an RTL direction can lay the active tab out beyond the viewport.
    sizing: StackFit.expand,
    children: [
      for (final index in entries)
        if (visitedTabs.contains(index))
          Semantics(
            container: true,
            explicitChildNodes: true,
            child: Navigator(
              key: tabKeys[index],
              onGenerateRoute: (settings) => MaterialPageRoute<void>(
                settings: settings,
                builder: (context) => _screenFor(index, context),
              ),
            ),
          )
        else
          const SizedBox.shrink(),
    ],
  );

  /// Android back first unwinds the active tab's nested stack, then falls back
  /// to the shell-level behaviour (drawer close / app exit).
  Future<void> _handleBack(bool didPop, Object? result) async {
    if (didPop) return;
    final navigator = tabKeys[selected]?.currentState;
    if (navigator != null && navigator.canPop()) {
      navigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width,
        wide = w >= 840,
        extended = w >= 1200;
    final entries = permittedEntries;
    if (!entries.contains(selected)) selected = 0;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _handleBack,
      child: Scaffold(
        key: scaffoldKey,
        drawer: wide ? null : _drawer(context),
        drawerEnableOpenDragGesture: !wide,
        bottomNavigationBar: isPhoneShellWidth(w)
            ? VelnixBottomBar(
                selectedIndex: selected,
                slots: phoneSlots,
                titles: titles,
                icons: icons,
                onSelect: go,
                onCreateOrder: () => go(2),
                onOpenMenu: () => scaffoldKey.currentState?.openDrawer(),
                onSearch: _openSearch,
              )
            : null,
        appBar: AppBar(
          toolbarHeight: 70,
          backgroundColor: Colors.white,
          // The phone bar owns the menu action; the automatic drawer button
          // would duplicate it. Tablets/desktops still get it.
          automaticallyImplyLeading: !isPhoneShellWidth(w),
          title: Row(
            children: [
              const VBrandMark(size: 34),
              const SizedBox(width: 9),
              const Text(
                'Velnix',
                style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900),
              ),
              const Spacer(),
              const SyncIndicator(),
              if (w >= 430) ...[
                const SizedBox(width: 12),
                Text(
                  widget.policy.roleLabel,
                  style: const TextStyle(fontSize: 12, color: VColors.muted),
                ),
              ],
            ],
          ),
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (updateBannerVisible)
              UpdateNoticeBanner(
                onOpen: _openUpdateOrder,
                onClose: _hideUpdateBanner,
              ),
            Expanded(
              child: Row(
                children: [
                  if (wide)
                    Container(
                      width: extended && !railCollapsed ? 230 : 85,
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        border: Border(left: BorderSide(color: VColors.line)),
                      ),
                      child: SafeArea(
                        child: Column(
                          children: [
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: IconButton(
                                tooltip: railCollapsed
                                    ? 'توسيع القائمة'
                                    : 'طي القائمة',
                                onPressed: () => setState(
                                  () => railCollapsed = !railCollapsed,
                                ),
                                icon: Icon(
                                  railCollapsed
                                      ? Icons.chevron_right_outlined
                                      : Icons.chevron_left_outlined,
                                ),
                              ),
                            ),
                            Expanded(
                              child: ListView(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 6,
                                ),
                                children: [
                                  for (final index in entries)
                                    _navEntry(
                                      index,
                                      expanded: extended && !railCollapsed,
                                    ),
                                ],
                              ),
                            ),
                            _accountPanel(expanded: extended && !railCollapsed),
                          ],
                        ),
                      ),
                    ),
                  Expanded(child: _tabs(entries)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Foreground "new update" notice for [LiveShell], shown as a plain in-body
/// widget rather than an overlay.
///
/// It lives in the shell body's column, so it pushes the page down and can
/// never cover the content, the bottom navigation or the platform keyboard — the
/// failure mode a floating SnackBar showed. It always offers an explicit close
/// action, so it is dismissible on every platform, including web where a queued
/// SnackBar could otherwise linger until the page was reloaded.
class UpdateNoticeBanner extends StatelessWidget {
  const UpdateNoticeBanner({
    super.key,
    required this.onOpen,
    required this.onClose,
  });

  /// Opens the notification's order.
  final VoidCallback onOpen;

  /// Dismisses the banner.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Material(
    color: VColors.navy,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      child: Row(
        children: [
          const Icon(
            Icons.notifications_active_outlined,
            color: Colors.white,
            size: 20,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'لديك تحديث جديد في Velnix',
              style: TextStyle(
                color: Colors.white,
                fontFamily: 'Cairo',
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            ),
          ),
          TextButton(
            onPressed: onOpen,
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            child: const Text('فتح'),
          ),
          IconButton(
            tooltip: 'إغلاق',
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: const Icon(Icons.close, color: Colors.white, size: 18),
          ),
        ],
      ),
    ),
  );
}

/// Phone-only bottom navigation for [LiveShell].
///
/// RTL order: home, orders, the central create-order button, notifications and
/// the drawer opener. `slots` holds the shell entry indices in display order
/// and uses `null` for the create-order slot; the menu slot is always last.
class VelnixBottomBar extends StatelessWidget {
  const VelnixBottomBar({
    super.key,
    required this.selectedIndex,
    required this.slots,
    required this.titles,
    required this.icons,
    required this.onSelect,
    required this.onCreateOrder,
    required this.onOpenMenu,
    required this.onSearch,
  });
  final int selectedIndex;
  final List<int?> slots;
  final List<String> titles;
  final List<IconData> icons;
  final ValueChanged<int> onSelect;
  final VoidCallback onCreateOrder;
  final VoidCallback onOpenMenu;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      elevation: 6,
      shadowColor: Colors.black.withValues(alpha: .2),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: VColors.line)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            child: Row(
              children: [
                for (final slot in slots)
                  Expanded(
                    child: slot == null
                        ? _createButton()
                        : slot == 1
                        ? _searchButton(selected: selectedIndex == slot)
                        : _destination(slot, selected: selectedIndex == slot),
                  ),
                Expanded(child: _menuButton()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _destination(int index, {required bool selected}) => Semantics(
    container: true,
    selected: selected,
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => onSelect(index),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icons[index],
              size: 24,
              color: selected ? VColors.brand : VColors.muted,
            ),
            const SizedBox(height: 3),
            Text(
              titles[index],
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? VColors.brand : VColors.muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// The second phone slot opens order search directly instead of the orders
  /// list. It reuses the existing LiveOrders search flow; the full orders list
  /// stays reachable from the sidebar/drawer and the dashboard cards.
  Widget _searchButton({required bool selected}) => Semantics(
    container: true,
    button: true,
    label: 'بحث',
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onSearch,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.search,
              size: 24,
              color: selected ? VColors.brand : VColors.muted,
            ),
            const SizedBox(height: 3),
            Text(
              'بحث',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? VColors.brand : VColors.muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _menuButton() => Semantics(
    container: true,
    button: true,
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onOpenMenu,
      child: const Padding(
        padding: EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu, size: 24, color: VColors.muted),
            SizedBox(height: 3),
            Text(
              'القائمة',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: VColors.muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _createButton() {
    final active = selectedIndex == 2;
    return Semantics(
      container: true,
      button: true,
      label: 'طلب جديد',
      selected: active,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onCreateOrder,
        // `heightFactor: 1` keeps the slot at the button's own height. A plain
        // Center would expand to the Scaffold's full height budget, turning
        // the whole bar into a full-screen overlay that hides the app bar and
        // page content and pushes the icons to the middle of the screen.
        child: Center(
          heightFactor: 1,
          child: Container(
            padding: EdgeInsets.all(active ? 4 : 0),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? VColors.softBlue : Colors.transparent,
            ),
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: VColors.brand,
                boxShadow: [
                  BoxShadow(
                    color: VColors.brand.withValues(alpha: .35),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: const Icon(Icons.add, color: Colors.white, size: 30),
            ),
          ),
        ),
      ),
    );
  }
}

class VLivePanel extends StatelessWidget {
  const VLivePanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
  });
  final Widget child;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => VPanel(padding: padding, child: child);
}

class LiveContent extends StatelessWidget {
  const LiveContent({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1480),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: MediaQuery.sizeOf(context).width < 430 ? 12 : 22,
          vertical: 20,
        ),
        child: child,
      ),
    ),
  );
}

void showError(BuildContext context, Object error) {
  if (ScaffoldMessenger.maybeOf(context) == null) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('$error'), backgroundColor: VColors.danger),
  );
}

void showSuccess(BuildContext context, String text) {
  if (ScaffoldMessenger.maybeOf(context) == null) return;
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(text), backgroundColor: VColors.aqua));
}

class AsyncPanel<T> extends StatelessWidget {
  const AsyncPanel({
    super.key,
    required this.future,
    required this.builder,
    required this.onRetry,
    this.loading,
  });
  final Future<T> future;
  final Widget Function(T) builder;
  final VoidCallback onRetry;
  final Widget? loading;
  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: future,
    builder: (context, snap) {
      if (!snap.hasData || snap.hasError) {
        if (snap.hasError) {
          return Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: VFeedbackPanel(
                title: 'تعذر تحميل البيانات',
                message: '${snap.error}',
                icon: Icons.error_outline,
                onRetry: onRetry,
              ),
            ),
          );
        }
        return loading ??
            const Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: VFeedbackPanel(
                  title: 'جارٍ تحميل البيانات',
                  loading: true,
                ),
              ),
            );
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          builder(snap.data as T),
          if (snap.connectionState == ConnectionState.waiting)
            const Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(),
            ),
        ],
      );
    },
  );
}
