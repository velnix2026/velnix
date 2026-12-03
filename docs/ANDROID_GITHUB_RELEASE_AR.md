# إصدار Android عبر GitHub Actions — دليل مختصر

هذا المستودع يُصدر نسخ **APK** و **AAB** موقّعة بمفتاح التوقيع الأصلي لـ Velnix،
يُبنى تلقائيًا على GitHub Actions ويُنشر في صفحة **Releases**.

## 1) أسرار المستودع (GitHub Secrets) — لا تُحفظ أبدًا في الكود

تُضبط مرة واحدة في: **Settings → Secrets and variables → Actions → New repository secret**

| Secret | القيمة |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | `android/velnix-release.jks` بعد ترميزه base64 في سطر واحد |
| `ANDROID_KEYSTORE_PASSWORD` | `storePassword` من `android/key.properties` |
| `ANDROID_KEY_ALIAS` | `keyAlias` (القيمة: `velnix`) |
| `ANDROID_KEY_PASSWORD` | `keyPassword` من `android/key.properties` |
| `GOOGLE_SERVICES_JSON` | محتوى `android/app/google-services.json` |
| `FIREBASE_ANDROID_PUBLIC_JSON` | محتوى `config/firebase.android.production.public.json` |

توليد قيمة الـ base64:

```bash
base64 < android/velnix-release.jks | tr -d '\n'
```

> الأسرار تُمرَّر إلى خطوة البناء فقط، ويحذفها الـ runner بانتهاء المهمة.
> لا تظهر في السجلات ولا في المستودع. الملفات المستخدمة محليًا مُستثناة في `.gitignore`.

## 2) رفع رقم الإصدار

افتح `pubspec.yaml` وارفع `versionCode` (ما بعد `+`):

```yaml
version: 0.7.0+16   # آخره = versionCode. يجب أن يكون أعلى من النسخة السابقة.
```

## 3) إنشاء الإصدار

**يدويًا:** تبويب **Actions → Android Release → Run workflow**.

**تلقائيًا عند وسم tag:**

```bash
git tag v0.7.0+16
git push origin v0.7.0+16
```

يفحص سير العمل أن الملفات موقّعة بالمفتاح الأصلي (بصمة شهادة SHA-256) قبل النشر،
ثم يُرفق `velnix-<version>.apk` و `velnix-<version>.aab` و `SHA256SUMS.txt`
في صفحة **Releases** ويُنشئ الوسم تلقائيًا.

## 4) التحقق من التوقيع

```bash
apksigner verify --print-certs velnix-<version>.apk
keytool -printcert -jarfile velnix-<version>.aab
```

يجب أن تطابق بصمة SHA-256 للشهادة المفتاح الأصلي:
`6E:57:F9:35:D4:C7:41:70:29:45:2B:2D:48:B2:D0:75:20:E8:94:5D:2E:C5:1C:54:B7:7B:B0:3D:FD:E2:16:01`
