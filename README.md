# Velnix

نظام لإدارة طلبات المتاجر ومتابعة توصيلها، مبني بـ **Flutter** و**Firebase**،
بواجهة عربية كاملة من اليمين إلى اليسار تعمل على الويب والأندرويد وiOS من كود واحد.

## المزايا

- إدارة الطلبات: الإنشاء والمراجعة وتغيير الحالة والطباعة.
- بحث سريع بالباركود وقراءة صور متعددة الجودة بوصول مباشر للنتيجة.
- طباعة القسائم والفواتير بصيغة PDF (مقاس A5 أفقي)، لمجموعة طلبات دفعة واحدة.
- إدارة المستخدمين والأدوار والصلاحيات، مع صفحات بحث للإدارة.
- تقارير وعدّادات ولوحة متابعة وتنبيهات.
- واجهة عربية بخط محلي تعمل دون اتصال.

## المتطلبات

| الأداة  | الإصدار |
| ------- | ------- |
| Flutter | 3.47.7  |
| Dart    | 3.12+   |
| Node    | 22.23.3 |
| Java    | 21      |

## التشغيل محليًا

وضع `demo` يعمل دون أي إعداد Firebase، وهو المناسب للتجربة والعرض:

```bash
flutter pub get
flutter run -d chrome --dart-define=VELNIX_MODE=demo
```

الوضع الحي `live` يحتاج ملف إعداد Firebase عامًا لكل منصة. النماذج موجودة في
`config/*.example.json`، وملفات الإعداد الفعلية تبقى محليًا ومستثناة من المستودع:

```bash
flutter run --dart-define-from-file=config/firebase.android.production.public.json
```

## البناء

```bash
# الويب
flutter build web --release --no-web-resources-cdn --no-wasm-dry-run \
  --dart-define-from-file=config/firebase.stage3.production.public.json

# أندرويد
flutter build apk --release --dart-define-from-file=config/firebase.android.production.public.json
flutter build appbundle --release --dart-define-from-file=config/firebase.android.production.public.json
```

## الإصدارات

يتولّى GitHub Actions بناء **APK** و**AAB** بنوع Release وتوقيعهما ورفعهما إلى
صفحة **Releases** في هذا المستودع. مفتاح التوقيع وكلماته محفوظة في
GitHub Secrets فقط ولا تظهر في الكود.

لإصدار نسخة جديدة:

1. ارفع رقم `versionCode` في `pubspec.yaml` (ما بعد `+`).
2. شغّل سير العمل **Android Release** من تبويب Actions، أو ادفع وسمًا بالصيغة
   `v<version>`.

## الاختبارات

```bash
flutter analyze
flutter test
```

## بنية المشروع

| المجلد              | المحتوى                                  |
| ------------------- | ---------------------------------------- |
| `lib/live`          | واجهات التطبيق الحي (الطلبات، المستخدمون، التقارير...) |
| `lib/core`          | الثيم والعناصر المشتركة والإعدادات         |
| `lib/data`          | طبقة البيانات والاتصال بـ Firebase         |
| `lib/models`        | نماذج البيانات                            |
| `lib/printing`      | طباعة القسائم والفواتير PDF                |
| `lib/screens`       | الشاشات العامة                            |
| `functions`         | دوال Firebase الخلفية                     |
| `scripts`           | أدوات البناء والتحقق                       |
| `config`            | نماذج إعداد عامة (بدون قيم فعلية)          |
| `docs`              | التوثيق                                   |
