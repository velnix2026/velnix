part of 'live_app.dart';

/// Barcode scanner with a single, CONTINUOUS result list.
///
/// The camera (Code128 by default, QR when present) or an HID/typed code is
/// resolved server-side the moment it is read, and the match is APPENDED to a
/// persistent list that stays on screen: a later scan never replaces an earlier
/// one. The scan field stays focused so a whole carton can be scanned without
/// touching the screen. Resolution goes through `resolveBarcodes`, which never
/// reveals whether an order exists but is not visible to the caller. No customer
/// data is stored locally.
class BarcodeScannerScreen extends StatefulWidget {
  const BarcodeScannerScreen({super.key, required this.policy});
  final SessionPolicy policy;
  @override
  State<BarcodeScannerScreen> createState() => _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends State<BarcodeScannerScreen> {
  final manual = TextEditingController();
  final MobileScannerController controller = MobileScannerController(
    formats: const [BarcodeFormat.code128, BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  /// Orders matched so far, in scan order, de-duplicated by order id.
  final Map<String, Map<String, dynamic>> _found = {};

  /// Codes that resolved to nothing visible, with a short reason.
  final Map<String, String> _misses = {};

  /// Every code accepted this session (de-duplicated).
  final Set<String> _scanned = {};

  /// Selected order ids for the bulk actions.
  final Set<String> _selected = {};

  /// In-flight resolutions; the UI reads as busy while any is running.
  int _inFlight = 0;
  bool cameraOn = true;
  String? status;
  // Debounce so a single frame burst cannot fire dozens of resolutions.
  DateTime _lastAccept = DateTime.fromMillisecondsSinceEpoch(0);
  // A session cap keeps a runaway scan bounded. Each code is resolved on its
  // own, so this is NOT a single server batch limit (resolveBarcodes caps a
  // batch at 30); it only bounds how many items one scanning session can hold.
  static const maxCodes = 200;
  static const _bulkChunk = 50;
  static const _dispatchChunk = 10;

  bool get _processing => _inFlight > 0;
  List<Map<String, dynamic>> get _foundList => _found.values.toList();

  @override
  void dispose() {
    manual.dispose();
    controller.dispose();
    super.dispose();
  }

  /// Resolves ONE code server-side and APPENDS the outcome to the persistent
  /// list. It never clears what an earlier scan produced.
  Future<void> _accept(String raw) async {
    // Only clean control characters / surrounding whitespace / Arabic-Indic
    // digits; a valid Latin code is never rewritten (no guessing).
    final code = normalizeScannedCode(raw);
    if (code.isEmpty) {
      setState(() => status = 'لم يُقرأ أي باركود. أعد المحاولة.');
      return;
    }
    if (_scanned.contains(code)) {
      setState(() => status = 'هذا الباركود مضاف مسبقاً');
      return;
    }
    if (_scanned.length >= maxCodes) {
      setState(() => status = 'الحد الأقصى $maxCodes باركوداً');
      return;
    }
    setState(() {
      _scanned.add(code);
      status = null;
      _inFlight++;
    });
    try {
      final results = await VelnixGateway.instance.resolveBarcodes([code]);
      if (!mounted) return;
      setState(() {
        for (final r in results) {
          final kind = r['status'];
          if (kind == 'ok' && r['order'] is Map) {
            final order = Map<String, dynamic>.from(r['order'] as Map);
            final id = order['id']?.toString() ?? '';
            if (id.isNotEmpty) _found.putIfAbsent(id, () => order);
          } else if (kind == 'not_found') {
            _misses[code] = 'غير موجود';
          } else if (kind == 'invalid') {
            _misses[code] = 'غير صالح';
          }
        }
      });
    } catch (e) {
      if (mounted) {
        showError(context, e);
        setState(() => _misses[code] = 'تعذر التحقق');
      }
    } finally {
      if (mounted) setState(() => _inFlight--);
    }
  }

  void _onDetect(BarcodeCapture capture) {
    final now = DateTime.now();
    if (now.difference(_lastAccept).inMilliseconds < 900) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.trim().isNotEmpty) {
        _lastAccept = now;
        _accept(value);
        break;
      }
    }
  }

  /// A quick scan (HID/typed code + Enter): resolves the code just read.
  Future<void> _quickScan(String raw) async {
    manual.clear();
    await _accept(raw);
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('مسح القائمة'),
        content: Text('سيتم حذف ${_scanned.length} باركوداً وكل النتائج.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('مسح الكل'),
          ),
        ],
      ),
    );
    if (ok == true) {
      setState(() {
        _scanned.clear();
        _found.clear();
        _misses.clear();
        _selected.clear();
        status = null;
      });
    }
  }

  void _openDetails(String id) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => LiveOrderDetail(id: id, policy: widget.policy),
    ),
  );

  void _toggle(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  Future<void> _runChunked(
    List<String> ids,
    Future<Map<String, dynamic>> Function(List<String> chunk) call, {
    int chunkSize = _bulkChunk,
  }) async {
    if (_processing || ids.isEmpty) return;
    setState(() => _inFlight++);
    try {
      var succeeded = 0, failed = 0;
      for (var i = 0; i < ids.length; i += chunkSize) {
        final chunk = ids.sublist(
          i,
          (i + chunkSize) > ids.length ? ids.length : i + chunkSize,
        );
        final r = await call(chunk);
        succeeded += (r['succeeded'] as num?)?.toInt() ?? 0;
        failed += (r['failed'] as num?)?.toInt() ?? 0;
      }
      if (mounted) showSuccess(context, 'نجح: $succeeded • فشل: $failed');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _inFlight--);
    }
  }

  Future<void> _print() async {
    final ids = _selected.toList();
    if (ids.isEmpty || _processing) return;
    // The WEB funnels every print through the standalone Print Manager, so this
    // screen gets the same A5-landscape default and prints ALL selected orders in
    // one durable job (no in-app batch cap). Android keeps the in-app preview.
    if (kIsWeb) {
      await openPrintManager(context, orderIds: ids, source: 'barcode');
      return;
    }
    setState(() => _inFlight++);
    try {
      final orders = <Map<String, dynamic>>[];
      for (var i = 0; i < ids.length; i += 60) {
        orders.addAll(
          await VelnixGateway.instance.ordersByIds(
            ids.sublist(i, (i + 60) > ids.length ? ids.length : i + 60),
          ),
        );
      }
      final merged = await decorateOrdersForPrint(orders);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) =>
              BulkPrintScreen(orders: merged, printedBy: widget.policy.name),
        ),
      );
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _inFlight--);
    }
  }

  Future<void> _changeStatus() async {
    final target = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('تغيير حالة ${_selected.length} طلب'),
        children: [
          for (final t in ['review', 'preparing', 'ready'])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, t),
              child: Text(statusLabels[t] ?? t),
            ),
        ],
      ),
    );
    if (target == null) return;
    await _runChunked(
      _selected.toList(),
      (chunk) => VelnixGateway.instance.bulkChangeStatus(chunk, target),
    );
  }

  Future<void> _assign() async {
    final companies = (await VelnixGateway.instance.companies())
        .where((c) => c['enabled'] == true && c['archived'] != true)
        .toList();
    if (!mounted) return;
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('إسناد شركة لـ ${_selected.length} طلب'),
        children: [
          for (final c in companies)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, c['id'].toString()),
              child: Text(c['name'].toString()),
            ),
          if (companies.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('لا توجد شركات مفعّلة.'),
            ),
        ],
      ),
    );
    if (id == null) return;
    await _runChunked(
      _selected.toList(),
      (chunk) => VelnixGateway.instance.bulkAssignCompany(chunk, id),
    );
  }

  Future<void> _dispatch() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إرسال ${_selected.length} طلب إلى شركة التوصيل'),
        content: const Text(
          'سيؤدي هذا إلى إنشاء شحنات فعلية لدى شركة التوصيل للطلبات المعيّنة لشركة. '
          'يمكن إرسال الطلب من أي حالة داخلية، ولا تُغيَّر حالته الداخلية عند الإرسال. '
          'لن يُعاد إرسال أي شحنة.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إرسال'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final base =
        'bc${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
        '${Random.secure().nextInt(1 << 30).toRadixString(36)}';
    var idx = 0;
    await _runChunked(_selected.toList(), (chunk) {
      final opId = '${base}_$idx';
      idx++;
      return VelnixGateway.instance.bulkDispatch(chunk, operationId: opId);
    }, chunkSize: _dispatchChunk);
  }

  Widget _resultRow(Map<String, dynamic> o) {
    final id = o['id'].toString();
    final chip = listStatusFor(o);
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: VLivePanel(
        padding: EdgeInsets.zero,
        child: InkWell(
          onTap: () => _openDetails(id),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Checkbox(
                  value: _selected.contains(id),
                  onChanged: (_) => _toggle(id),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            orderDisplayNumber(o),
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 15,
                              color: VColors.brand,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: chip.color.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              chip.label,
                              style: TextStyle(
                                color: chip.color,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${o['customer'] ?? ''}',
                        style: const TextStyle(
                          color: VColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'فتح التفاصيل',
                  onPressed: () => _openDetails(id),
                  icon: const Icon(Icons.chevron_left),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canShowCamera = cameraOn && !kIsWeb;
    final found = _foundList;
    return Scaffold(
      appBar: AppBar(
        title: const Text('مسح باركود'),
        actions: [
          IconButton(
            tooltip: cameraOn ? 'إيقاف الكاميرا' : 'تشغيل الكاميرا',
            onPressed: () => setState(() => cameraOn = !cameraOn),
            icon: Icon(cameraOn ? Icons.videocam_off : Icons.videocam),
          ),
        ],
      ),
      body: Column(
        children: [
          if (canShowCamera)
            SizedBox(
              height: 220,
              child: MobileScanner(
                controller: controller,
                onDetect: _onDetect,
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'تعذر تشغيل الكاميرا (${error.errorCode}). أدخل الكود يدوياً.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: VColors.muted),
                    ),
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(
                kIsWeb
                    ? 'المسح بالكاميرا متاح على الهاتف. أدخل الكود يدوياً هنا.'
                    : 'الكاميرا متوقفة. أدخل الكود يدوياً.',
                style: const TextStyle(color: VColors.muted),
                textAlign: TextAlign.center,
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
            child: Text(
              'حقل المسح المخصص: يعمل مع ماسحات USB/Bluetooth التي تُدخِل الكود '
              'كلوحة مفاتيح ثم ترسل Enter. اضبط الماسح على تخطيط لاتيني (US) '
              'وأضف Enter كلاحقة. كل مسح يُضاف إلى القائمة أدناه ولا يستبدل ما قبله.',
              style: const TextStyle(color: VColors.muted, fontSize: 11.5),
              textAlign: TextAlign.center,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: manual,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    enableSuggestions: false,
                    // Enter ends the scan and resolves immediately (HID wedge).
                    onSubmitted: _quickScan,
                    decoration: const InputDecoration(
                      labelText: 'امسح أو الصق الباركود',
                      hintText: 'VNX-000039',
                      prefixIcon: Icon(Icons.keyboard),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: 'مسح',
                  onPressed: _processing ? null : () => _quickScan(manual.text),
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
          ),
          if (status != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: Text(
                status!,
                style: const TextStyle(color: VColors.warning, fontSize: 12),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'الممسوحة: ${_scanned.length} / $maxCodes  •  '
                    'المطابقة: ${found.length}  •  غير موجودة: ${_misses.length}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                if (_scanned.isNotEmpty)
                  TextButton(
                    onPressed: _clearAll,
                    child: const Text('مسح القائمة'),
                  ),
              ],
            ),
          ),
          if (found.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                children: [
                  TextButton(
                    onPressed: _processing
                        ? null
                        : () => setState(() {
                            _selected
                              ..clear()
                              ..addAll(found.map((o) => o['id'].toString()));
                          }),
                    child: const Text('تحديد الكل'),
                  ),
                  TextButton(
                    onPressed: _processing
                        ? null
                        : () => setState(_selected.clear),
                    child: const Text('إلغاء التحديد'),
                  ),
                  Text('المحدد: ${_selected.length}'),
                ],
              ),
            ),
          if (_selected.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.icon(
                    onPressed: _processing ? null : _print,
                    icon: const Icon(Icons.print_outlined, size: 18),
                    label: const Text('طباعة'),
                  ),
                  if (widget.policy.canChangeStatus)
                    OutlinedButton.icon(
                      onPressed: _processing ? null : _changeStatus,
                      icon: const Icon(Icons.sync_alt, size: 18),
                      label: const Text('تغيير الحالة'),
                    ),
                  if (widget.policy.can('sendToDelivery'))
                    OutlinedButton.icon(
                      onPressed: _processing ? null : _assign,
                      icon: const Icon(Icons.local_shipping_outlined, size: 18),
                      label: const Text('إسناد شركة'),
                    ),
                  if (widget.policy.can('sendToDelivery'))
                    OutlinedButton.icon(
                      onPressed: _processing ? null : _dispatch,
                      icon: const Icon(Icons.send_outlined, size: 18),
                      label: const Text('إرسال'),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Expanded(
            child: found.isEmpty && _misses.isEmpty
                ? VFeedbackPanel(
                    title: _processing ? 'جارٍ التحقق...' : 'لا توجد نتائج بعد',
                    message:
                        'وجّه الكاميرا نحو باركود الطلب أو QR، أو أدخل الكود. '
                        'كل مسح يُضاف إلى هذه القائمة.',
                    icon: Icons.qr_code_scanner,
                  )
                : ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      for (final o in found) _resultRow(o),
                      if (_misses.isNotEmpty)
                        VLivePanel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text(
                                'باركودات لم يتم العثور على طلب مطابق لها',
                                style: TextStyle(fontWeight: FontWeight.w900),
                              ),
                              const SizedBox(height: 6),
                              const Text(
                                'تأكد من قيمة الباركود أو من صلاحيتك لعرض الطلب. '
                                'لا تُعرض أي بيانات لطلب غير مصرّح به.',
                                style: TextStyle(
                                  color: VColors.muted,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 8),
                              for (final entry in _misses.entries)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.error_outline,
                                        size: 16,
                                        color: VColors.danger,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          entry.key,
                                          textDirection: TextDirection.ltr,
                                          style: const TextStyle(
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        entry.value,
                                        style: const TextStyle(
                                          color: VColors.danger,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 24),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// Shows the resolved orders for the scanned codes and lets the user select
/// them for bulk actions. Unauthorized/unknown codes are reported generically.
class BarcodeResultsScreen extends StatefulWidget {
  const BarcodeResultsScreen({
    super.key,
    required this.policy,
    required this.results,
  });
  final SessionPolicy policy;
  final List<Map<String, dynamic>> results;
  @override
  State<BarcodeResultsScreen> createState() => _BarcodeResultsScreenState();
}

class _BarcodeResultsScreenState extends State<BarcodeResultsScreen> {
  late final List<Map<String, dynamic>> found;
  late final List<String> unresolved;
  late final int duplicate;
  // Selected order ids from the scan results (reuses the shared bulk callables).
  final selected = <String>{};
  bool busy = false;
  static const _bulkChunk = 50;
  static const _dispatchChunk = 10;

  @override
  void initState() {
    super.initState();
    found = widget.results
        .where((r) => r['status'] == 'ok' && r['order'] is Map)
        .map((r) => Map<String, dynamic>.from(r['order'] as Map))
        .toList();
    // Codes that resolved to nothing visible. Kept as plain codes so the user
    // gets a clear per-code message, never an opaque technical symbol.
    unresolved = widget.results
        .where((r) => r['status'] == 'not_found' || r['status'] == 'invalid')
        .map((r) => r['code']?.toString() ?? '')
        .where((c) => c.isNotEmpty)
        .toList();
    duplicate = widget.results.where((r) => r['status'] == 'duplicate').length;
  }

  int get notFound => unresolved.length;

  void _openDetails(String id) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => LiveOrderDetail(id: id, policy: widget.policy),
    ),
  );

  void _toggle(String id) => setState(() {
    if (!selected.remove(id)) selected.add(id);
  });

  Future<void> _runChunked(
    List<String> ids,
    Future<Map<String, dynamic>> Function(List<String> chunk) call, {
    int chunkSize = _bulkChunk,
  }) async {
    if (busy || ids.isEmpty) return;
    setState(() => busy = true);
    try {
      var succeeded = 0, failed = 0;
      for (var i = 0; i < ids.length; i += chunkSize) {
        final chunk = ids.sublist(
          i,
          (i + chunkSize) > ids.length ? ids.length : i + chunkSize,
        );
        final r = await call(chunk);
        succeeded += (r['succeeded'] as num?)?.toInt() ?? 0;
        failed += (r['failed'] as num?)?.toInt() ?? 0;
      }
      if (mounted) {
        showSuccess(context, 'نجح: $succeeded • فشل: $failed');
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _print() async {
    final ids = selected.toList();
    if (ids.isEmpty || busy) return;
    // The WEB funnels every print through the standalone Print Manager, so this
    // screen gets the same A5-landscape default and prints ALL selected orders in
    // one durable job (no in-app batch cap). Android keeps the in-app preview.
    if (kIsWeb) {
      await openPrintManager(context, orderIds: ids, source: 'barcode');
      return;
    }
    setState(() => busy = true);
    try {
      final orders = <Map<String, dynamic>>[];
      for (var i = 0; i < ids.length; i += 60) {
        orders.addAll(
          await VelnixGateway.instance.ordersByIds(
            ids.sublist(i, (i + 60) > ids.length ? ids.length : i + 60),
          ),
        );
      }
      final merged = await decorateOrdersForPrint(orders);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) =>
              BulkPrintScreen(orders: merged, printedBy: widget.policy.name),
        ),
      );
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _changeStatus() async {
    final target = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('تغيير حالة ${selected.length} طلب'),
        children: [
          for (final t in ['review', 'preparing', 'ready'])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, t),
              child: Text(statusLabels[t] ?? t),
            ),
        ],
      ),
    );
    if (target == null) return;
    await _runChunked(
      selected.toList(),
      (chunk) => VelnixGateway.instance.bulkChangeStatus(chunk, target),
    );
  }

  Future<void> _assign() async {
    final companies = (await VelnixGateway.instance.companies())
        .where((c) => c['enabled'] == true && c['archived'] != true)
        .toList();
    if (!mounted) return;
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('إسناد شركة لـ ${selected.length} طلب'),
        children: [
          for (final c in companies)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, c['id'].toString()),
              child: Text(c['name'].toString()),
            ),
          if (companies.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('لا توجد شركات مفعّلة.'),
            ),
        ],
      ),
    );
    if (id == null) return;
    await _runChunked(
      selected.toList(),
      (chunk) => VelnixGateway.instance.bulkAssignCompany(chunk, id),
    );
  }

  Future<void> _dispatch() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إرسال ${selected.length} طلب إلى شركة التوصيل'),
        content: const Text(
          'سيؤدي هذا إلى إنشاء شحنات فعلية لدى شركة التوصيل للطلبات المعيّنة لشركة. '
          'يمكن إرسال الطلب من أي حالة داخلية، ولا تُغيَّر حالته الداخلية عند الإرسال. '
          'لن يُعاد إرسال أي شحنة.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إرسال'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final base =
        'bc${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
        '${Random.secure().nextInt(1 << 30).toRadixString(36)}';
    var idx = 0;
    await _runChunked(selected.toList(), (chunk) {
      final opId = '${base}_$idx';
      idx++;
      return VelnixGateway.instance.bulkDispatch(chunk, operationId: opId);
    }, chunkSize: _dispatchChunk);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('نتائج المسح')),
    body: LiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VLivePanel(
            child: Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                Text('المطابقة: ${found.length}'),
                Text('غير موجودة: $notFound'),
                Text('مكررة: $duplicate'),
                Text('المحدد: ${selected.length}'),
              ],
            ),
          ),
          if (found.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            selected
                              ..clear()
                              ..addAll(found.map((o) => o['id'].toString()));
                          }),
                    child: const Text('تحديد الكل'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => setState(selected.clear),
                    child: const Text('إلغاء التحديد'),
                  ),
                ],
              ),
            ),
          if (selected.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.icon(
                    onPressed: busy ? null : _print,
                    icon: const Icon(Icons.print_outlined, size: 18),
                    label: const Text('طباعة'),
                  ),
                  if (widget.policy.canChangeStatus)
                    OutlinedButton.icon(
                      onPressed: busy ? null : _changeStatus,
                      icon: const Icon(Icons.sync_alt, size: 18),
                      label: const Text('تغيير الحالة'),
                    ),
                  if (widget.policy.can('sendToDelivery'))
                    OutlinedButton.icon(
                      onPressed: busy ? null : _assign,
                      icon: const Icon(Icons.local_shipping_outlined, size: 18),
                      label: const Text('إسناد شركة'),
                    ),
                  if (widget.policy.can('sendToDelivery'))
                    OutlinedButton.icon(
                      onPressed: busy ? null : _dispatch,
                      icon: const Icon(Icons.send_outlined, size: 18),
                      label: const Text('إرسال'),
                    ),
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          if (found.isEmpty)
            const VFeedbackPanel(
              title: 'لا توجد طلبات مطابقة',
              message: 'لم يتم العثور على طلبات مرئية لهذه الباركودات.',
              icon: Icons.search_off,
            ),
          for (final o in found)
            Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: VLivePanel(
                padding: EdgeInsets.zero,
                child: InkWell(
                  onTap: () => _openDetails(o['id'].toString()),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Checkbox(
                          value: selected.contains(o['id'].toString()),
                          onChanged: (_) => _toggle(o['id'].toString()),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                orderDisplayNumber(o),
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 15,
                                  color: VColors.brand,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${o['customer'] ?? ''} • '
                                '${statusLabels[o['status']?.toString() ?? 'created'] ?? o['status']}',
                                style: const TextStyle(
                                  color: VColors.muted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'فتح التفاصيل',
                          onPressed: () => _openDetails(o['id'].toString()),
                          icon: const Icon(Icons.chevron_left),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (unresolved.isNotEmpty) ...[
            const SizedBox(height: 12),
            VLivePanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'باركودات لم يتم العثور على طلب مطابق لها',
                    style: TextStyle(fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'تأكد من قيمة الباركود أو من صلاحيتك لعرض الطلب. '
                    'لا تُعرض أي بيانات لطلب غير مصرّح به.',
                    style: TextStyle(color: VColors.muted, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  for (final c in unresolved)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline,
                            size: 16,
                            color: VColors.danger,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              c,
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                          const Text(
                            'غير موجود',
                            style: TextStyle(
                              color: VColors.danger,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    ),
  );
}
