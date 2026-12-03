import 'package:flutter_test/flutter_test.dart';
import 'package:velnix/live/live_app.dart';

void main() {
  // Guards the exact client-reference order of the web orders grid (RTL: the
  // first entry sits at the far right). Any accidental reorder fails CI.
  test(
    'the web orders grid lists the reference columns in exact RTL order',
    () {
      expect(webOrderGridColumnKeys(), const [
        'select', // مربع تحديد الطلب
        'serial', // #
        'orderNumber', // رقم الطلب
        'product', // المنتج
        'note', // الملاحظات
        'status', // الحالة
        'source', // المصدر
        'customer', // الاسم
        'phone', // رقم الهاتف
        'creator', // المنشئ
        'city', // المحافظة
        'area', // المنطقة
        'amount', // السعر
        'company', // شركة التوصيل
      ]);
    },
  );
}
