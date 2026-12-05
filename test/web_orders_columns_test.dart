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

  // Regression: when the delivery company moves a shipment, the list's «الحالة»
  // chip must show the carrier's live state — not a stale internal status the
  // store left behind. The stored internal status is never derived or changed.
  group(
    'list status chip reflects the carrier while with a delivery company',
    () {
      test('shows the live carrier state when one is known', () {
        expect(
          listStatusFor({
            'status': 'preparing',
            'shippingStatus': 'outForDelivery',
          }).label,
          'في الشحن',
        );
        expect(
          listStatusFor({
            'status': 'preparing',
            'shippingStatus': 'carrierWarehouse',
          }).label,
          'في مخزن الشحن',
        );
      });

      test('falls back to the internal status with no carrier state', () {
        expect(listStatusFor({'status': 'preparing'}).label, 'قيد التجهيز');
        // An unrecognised carrier value is never shown as a made-up state.
        expect(
          listStatusFor({
            'status': 'preparing',
            'shippingStatus': 'not-a-state',
          }).label,
          'قيد التجهيز',
        );
      });

      test('never mutates the stored internal status', () {
        final order = {
          'status': 'preparing',
          'shippingStatus': 'carrierWarehouse',
        };
        listStatusFor(order);
        expect(order['status'], 'preparing');
        expect(order['shippingStatus'], 'carrierWarehouse');
      });
    },
  );
}
