part of 'live_app.dart';

/// Web-only orders view: a wide, compact, Excel-style RTL Data Grid that mirrors
/// the client's reference (one order per row, sticky light-blue header, thin
/// cell borders, hover highlight, row checkboxes, toolbar and filters).
///
/// This is presentation only. It renders the SAME orders the Android card list
/// renders, over the SAME gateway/state methods (search, filters, pagination,
/// bulk status/assign/dispatch/print, detail, scanner). Android never mounts
/// this file: `_LiveOrdersState.build` returns the card list when `!kIsWeb`.
///
/// The widget reads/mutates `_LiveOrdersState` (same library) but never calls
/// the protected `setState` directly — it goes through [webSetState].
class _WebOrdersView extends StatelessWidget {
  const _WebOrdersView({required this.state});
  final _LiveOrdersState state;

  // Light-blue header + thin grid lines, matching the reference density.
  static const _headerBlue = Color(0xFFD7E6F7);
  static const _headerBlue2 = Color(0xFFCDE0F5);
  static const _cellLine = Color(0xFFD9E1EC);
  static const _rowHeight = 44.0;
  static const _headerHeight = 42.0;

  // The web filter bar is ONE non-wrapping, ultra-compact row. The standalone
  // facets sit inline and share the available width through explicit flex
  // weights ([Expanded]); the logically-related facets (governorate+area,
  // amount min/max, the two date ranges, phone/barcode/product/notes) are
  // gathered into small pop-up groups. The bar therefore always fits the
  // viewport exactly — there is deliberately NO horizontal scroll anywhere.
  static const double _labelH = 18;
  static const double _fieldH = 36;
  static const double _facetGap = 5;
  static const double _rowGap = 4;

  /// The shared compact text style for filter fields and their labels.
  static const _labelStyle = TextStyle(fontSize: 12.5);

  /// The static label above each filter field: dark (Velnix ink only, never a
  /// decorative colour), bold and uniform across every facet.
  static const _aboveLabelStyle = TextStyle(
    fontFamily: 'Cairo',
    fontSize: 12.5,
    fontWeight: FontWeight.w800,
    color: VColors.ink,
  );

  /// Fixed pixel widths, listed in the client reference's EXACT right-to-left
  /// order. A Row in the app's RTL directionality lays the first entry at the far
  /// right, so the visual order matches the reference literally:
  ///   (تحديد) · # · رقم الطلب · المنتج · الملاحظات · الحالة · المصدر · الاسم ·
  ///   رقم الهاتف · المنشئ · المحافظة · المنطقة · السعر · شركة التوصيل
  /// Columns are sized to their real header/content, never a uniform width:
  /// short columns (#, الحالة, المحافظة, المنشئ, السعر) stay narrow while «المنتج»
  /// gets the flexible remainder so a full product name is never clipped.
  static const _columns = <_WebCol>[
    _WebCol(key: 'select', label: '', width: 34, sortable: false),
    _WebCol(key: 'serial', label: '#', width: 30, sortable: false, ltr: true),
    _WebCol(key: 'orderNumber', label: 'رقم الطلب', width: 106, ltr: true),
    // Flexible: this is the ONLY column that grows to fill the leftover width and
    // its text wraps to extra lines (so the row height grows) instead of clipping.
    _WebCol(key: 'product', label: 'المنتج', width: 180),
    _WebCol(key: 'note', label: 'الملاحظات', width: 116),
    _WebCol(key: 'status', label: 'الحالة', width: 84),
    _WebCol(key: 'source', label: 'المصدر', width: 68),
    _WebCol(key: 'customer', label: 'الاسم', width: 96),
    _WebCol(key: 'phone', label: 'رقم الهاتف', width: 100, ltr: true),
    _WebCol(key: 'creator', label: 'المنشئ', width: 68),
    _WebCol(key: 'city', label: 'المحافظة', width: 74),
    _WebCol(key: 'area', label: 'المنطقة', width: 74),
    _WebCol(key: 'amount', label: 'السعر', width: 106, ltr: true),
    _WebCol(key: 'company', label: 'شركة التوصيل', width: 102),
  ];

  /// The flexible column that absorbs all leftover width, keyed by [key].
  static const String _flexColumn = 'product';

  /// The columns whose text is allowed to wrap onto extra lines (and therefore
  /// grow the row height). Everything else is a fixed-format value shown on one
  /// line (order number, phone, amount, status, serial) sized to never clip.
  static const Set<String> _wrapColumns = {
    'product',
    'note',
    'source',
    'customer',
    'area',
    'amount',
    'company',
  };

  /// The visible columns: the standard grid plus, in the carrier-deletion
  /// monitoring view, the audit columns the control list must show. The audit
  /// columns are APPENDED at the far left so the reference's 14-column order is
  /// never disturbed.
  List<_WebCol> get _activeColumns => state._deletion == null
      ? _columns
      : [
          ..._columns,
          const _WebCol(
            key: 'carrierState',
            label: 'آخر حالة معروفة',
            width: 118,
          ),
          const _WebCol(
            key: 'deletionDetected',
            label: 'تاريخ اكتشاف الحذف',
            width: 128,
            ltr: true,
          ),
          const _WebCol(
            key: 'tracking',
            label: 'رقم التتبع',
            width: 104,
            ltr: true,
          ),
          const _WebCol(
            key: 'shipmentRef',
            label: 'مرجع الشحنة',
            width: 104,
            ltr: true,
          ),
        ];

  /// Widths where the flexible column sits at its minimum — the table's minimum
  /// width (below it, the grid scrolls horizontally rather than clipping).
  double get _minTotalWidth =>
      _activeColumns.fold<double>(0, (acc, c) => acc + c.width);

  /// The concrete columns for a viewport [available] px wide: every column keeps
  /// its content width except the flexible «المنتج», which takes the whole
  /// leftover space (min its own width) so there is never trailing empty space
  /// and a full product name sits on one line on wide screens.
  List<_WebCol> _columnsFor(double available) {
    final others = _activeColumns
        .where((c) => c.key != _flexColumn)
        .fold<double>(0, (acc, c) => acc + c.width);
    final flex = (available - others).clamp(_minFlexWidth, double.infinity);
    return [
      for (final c in _activeColumns)
        if (c.key == _flexColumn)
          _WebCol(
            key: c.key,
            label: c.label,
            width: flex,
            ltr: c.ltr,
            sortable: c.sortable,
          )
        else
          c,
    ];
  }

  static const double _minFlexWidth = 180;

  // ---------------------------------------------------------------- helpers

  String _text(Map<String, dynamic> o, String key) => switch (key) {
    // The full human/scannable reference: the sequential `VNX-000031` when
    // present, otherwise the legacy `VNX-<id>`. Drives both the cell and the
    // grid's client-side sort, so sorting by «رقم الطلب» also orders by the
    // printed barcode — they are the same value for current orders.
    'orderNumber' => orderDisplayNumber(o),
    'barcode' => orderBarcodeLabel(o),
    'source' => o['pageName']?.toString() ?? '—',
    'customer' => o['customer']?.toString() ?? '—',
    'phone' => o['phone']?.toString() ?? '—',
    'product' => o['description']?.toString() ?? '—',
    'creator' => o['createdByName']?.toString() ?? '—',
    'city' => o['city']?.toString() ?? '—',
    'area' => o['area']?.toString() ?? '—',
    'company' => _companyName(o),
    'note' => o['note']?.toString() ?? '—',
    'amount' => displayAmount(o['amount']),
    'createdAt' => _dateTime(o['createdAt']),
    // Carrier-deletion monitoring columns (control list only).
    'carrierState' => _carrierStateLabel(o),
    'deletionDetected' => _dateTime(_deletionField(o, 'detectedAt')),
    'tracking' => _deletionField(o, 'trackingNumber')?.toString() ?? '—',
    'shipmentRef' => _deletionField(o, 'shipmentReference')?.toString() ?? '—',
    _ => '—',
  };

  /// The order's carrier-deletion record, or null. Read-only.
  static Map<String, dynamic>? _deletionRecord(Map<String, dynamic> o) {
    final raw = o['carrierDeletion'];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  static dynamic _deletionField(Map<String, dynamic> o, String key) =>
      _deletionRecord(o)?[key];

  /// The last known carrier state snapshotted at detection, in Arabic when it
  /// matches a known [ShippingStatus], otherwise the raw value.
  static String _carrierStateLabel(Map<String, dynamic> o) {
    final raw = _deletionField(o, 'lastKnownShippingStatus')?.toString();
    if (raw == null || raw.isEmpty) return '—';
    for (final s in ShippingStatus.values) {
      if (s.name == raw) return s.label;
    }
    return raw;
  }

  String _companyName(Map<String, dynamic> o) {
    final id = o['companyId']?.toString();
    if (id == null || id.isEmpty) return '—';
    final name = state.webCompanyNames[id];
    return (name == null || name.isEmpty) ? '—' : name;
  }

  static String _dateTime(dynamic value) {
    final parsed = value is DateTime
        ? value
        : DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return '—';
    final d = businessTime(parsed);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)} ${d.year}-${two(d.month)}-${two(d.day)}';
  }

  static num _num(dynamic v) =>
      v is num ? v : (num.tryParse(v?.toString() ?? '') ?? 0);

  static DateTime _dt(dynamic v) {
    if (v is DateTime) return v;
    return DateTime.tryParse(v?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// Digit-aware comparison so "10" sorts after "2" in numeric-looking columns.
  static int _natural(String a, String b) {
    final re = RegExp(r'\d+|\D+');
    final ta = re.allMatches(a).map((m) => m.group(0)!).toList();
    final tb = re.allMatches(b).map((m) => m.group(0)!).toList();
    for (var i = 0; i < ta.length && i < tb.length; i++) {
      final x = ta[i], y = tb[i];
      final nx = num.tryParse(x), ny = num.tryParse(y);
      final c = (nx != null && ny != null)
          ? nx.compareTo(ny)
          : x.toLowerCase().compareTo(y.toLowerCase());
      if (c != 0) return c;
    }
    return ta.length.compareTo(tb.length);
  }

  List<Map<String, dynamic>> _sorted() {
    final rows = List<Map<String, dynamic>>.of(state.rows);
    final key = state.webSortKey;
    if (key == null) return rows;
    int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
      int c;
      if (key == 'amount') {
        c = _num(a['amount']).compareTo(_num(b['amount']));
      } else if (key == 'createdAt') {
        c = _dt(a['createdAt']).compareTo(_dt(b['createdAt']));
      } else {
        c = _natural(_text(a, key), _text(b, key));
      }
      return state.webSortAsc ? c : -c;
    }

    rows.sort(cmp);
    return rows;
  }

  void _toggleSort(String key) => state.webSetState(() {
    if (state.webSortKey == key) {
      state.webSortAsc = !state.webSortAsc;
    } else {
      state.webSortKey = key;
      state.webSortAsc = true;
    }
  });

  void _openDetail(BuildContext context, String id) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => LiveOrderDetail(id: id, policy: state.widget.policy),
      ),
    ).then((_) {
      // Refresh the visible rows in place so filters, search, sort, loaded pages
      // and scroll position all survive the round-trip to the order details.
      if (state.mounted) state.webRefreshPreservingView();
    });
  }

  void _create(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => LiveOrderForm(
          policy: state.widget.policy,
          onSaved: (_) {
            Navigator.pop(context);
            state.load(reset: true);
            state.widget.onCreated?.call();
          },
        ),
      ),
    );
  }

  void _selectAllVisible(bool allSelected) {
    if (allSelected) {
      state._exitSelection();
    } else {
      state._selectAllVisible();
    }
  }

  // ---------------------------------------------------------------- layout

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1) one header bar: title • store • counters • tools
        _headerBar(context),
        // 2) the global search on its own row, directly above the filters
        _searchRow(context),
        // 3) every filter facet on ONE non-wrapping, horizontally scrollable row
        _filtersBar(context),
        if (state._deletion != null) state._deletionBanner(),
        // 3) one pinned bulk-operations row (print / status / send / log)
        _operationsBar(context),
        // 4) the data grid takes everything that is left
        Expanded(child: _table(context)),
      ],
    );
  }

  // ------------------------------------------------------------- header bar

  /// The single top bar: the section title, the store identity and the counters
  /// on the right (RTL), the essential tools on the left — scan, refresh, add,
  /// and (for a dashboard section) the carrier statement reconciliation. It
  /// merges what used to be two stacked header rows plus a counters strip and
  /// drops the duplicated «تحديث» / «إضافة». The global search lives on its own
  /// row underneath (see [_searchRow]).
  Widget _headerBar(BuildContext context) {
    final total = state.widget.sectionTotal;
    final matching = '${state.rows.length}${state.more ? '+' : ''}';
    final info = <Widget>[
      Text(
        'قائمة الطلبات',
        style: Theme.of(context).textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w900,
          color: VColors.ink,
        ),
      ),
      const Text('•', style: TextStyle(color: VColors.muted)),
      Text(
        _sectionLabel(),
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w900,
          color: VColors.ink,
        ),
      ),
      const Text('•', style: TextStyle(color: VColors.muted)),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.storefront_outlined, color: VColors.brand, size: 20),
          const SizedBox(width: 6),
          Text(
            state.webStoreName ?? 'Velnix',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w900,
              color: VColors.brand,
            ),
          ),
        ],
      ),
      if (total != null)
        _statChip(
          icon: Icons.receipt_long_outlined,
          label: 'إجمالي المتجر',
          value: '$total',
          strong: true,
        ),
      _statChip(
        icon: Icons.filter_alt_outlined,
        label: 'المطابق',
        value: matching,
      ),
      if (state.busy)
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
    ];
    final tools = <Widget>[
      _qrButton(),
      const SizedBox(width: 8),
      _refreshButton(),
      if (state.widget.sectionMode) ...[
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => _CarrierReconciliationDialog(
              rows: state.rows,
              companyNames: state.webCompanyNames,
            ),
          ),
          icon: const Icon(Icons.rule_folder_outlined, size: 18),
          label: const Text('مطابقة كشوف الشركة'),
        ),
      ],
      const SizedBox(width: 8),
      FilledButton.icon(
        onPressed: () => _create(context),
        icon: const Icon(Icons.add, size: 18),
        label: const Text('إضافة طلب'),
      ),
    ];
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: info,
          ),
          Wrap(
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: tools,
          ),
        ],
      ),
    );
  }

  /// The one refresh control (it used to appear twice: «تحديث البيانات» in the
  /// top bar and «تحديث» in the toolbar). It reloads the first page freshly,
  /// exactly as before.
  Widget _refreshButton() => IconButton.filledTonal(
    tooltip: 'تحديث',
    onPressed: state.busy ? null : () => state.load(reset: true, fresh: true),
    icon: const Icon(Icons.refresh, size: 20),
  );

  /// The global search on its own row, directly above the filter strip, with the
  /// «مسح متتالي» scan toggle and «مسح الفلاتر» beside it. The search box is
  /// scan-aware (see [_searchBox]); the toggle switches between a single scan
  /// (replace results) and a scan run (add + select matches for a bulk action),
  /// and the transient scan feedback line sits directly under the box.
  Widget _searchRow(BuildContext context) => Container(
    color: Colors.white,
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            final search = _searchBox(context);
            final scan = _scanModeToggle();
            final clear = _filterActionButton(
              icon: Icons.filter_alt_off_outlined,
              label: 'مسح الفلاتر',
              onPressed: state.busy ? null : state.webClearFilters,
            );
            if (box.maxWidth >= 720) {
              return Row(
                children: [
                  Expanded(child: search),
                  const SizedBox(width: 8),
                  scan,
                  const SizedBox(width: 8),
                  clear,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                search,
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [scan, const SizedBox(width: 8), clear],
                  ),
                ),
              ],
            );
          },
        ),
        if (state.webScanStatus != null) _scanStatusBanner(),
      ],
    ),
  );

  /// «مسح متتالي» toggle: when ON, scanned barcodes accumulate in the list
  /// (de-duplicated) and are selected, so a scanned run is ready for a bulk
  /// action. Off keeps the ordinary single-result search.
  Widget _scanModeToggle() {
    final on = state.webScanBulk;
    final style = OutlinedButton.styleFrom(
      minimumSize: const Size(0, _fieldH),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(
        fontFamily: 'Cairo',
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
    final label = Text(on ? 'مسح متتالي: مُفعّل' : 'مسح متتالي');
    if (on) {
      return FilledButton.tonalIcon(
        onPressed: state.bulkBusy ? null : () => state.webToggleScanBulk(false),
        icon: const Icon(Icons.playlist_add_check, size: 17),
        label: label,
        style: style,
      );
    }
    return OutlinedButton.icon(
      onPressed: state.bulkBusy ? null : () => state.webToggleScanBulk(true),
      icon: const Icon(Icons.playlist_add, size: 17),
      label: label,
      style: style,
    );
  }

  /// The transient scan feedback line: an added count, a not-found warning or
  /// the bulk-mode hint. Informational only — never blocks the next scan.
  Widget _scanStatusBanner() {
    final message = state.webScanStatus!;
    final notFound = message.contains('لم يتم العثور');
    final color = notFound ? const Color(0xFF8A1F2B) : VColors.brand;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsetsDirectional.fromSTEB(10, 4, 4, 4),
      decoration: BoxDecoration(
        color: notFound ? const Color(0xFFFDECEE) : VColors.softBlue,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: .35)),
      ),
      child: Row(
        children: [
          Icon(
            notFound ? Icons.error_outline : Icons.qr_code_scanner,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 12.5, color: VColors.ink),
            ),
          ),
          IconButton(
            tooltip: 'إخفاء',
            onPressed: () =>
                state.webSetState(() => state.webScanStatus = null),
            icon: const Icon(Icons.close, size: 14),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          ),
        ],
      ),
    );
  }

  /// A compact counter pill for the header bar: the store-wide total (dashboard
  /// sections only) and the number of orders matching the current filters. The
  /// matching value is the loaded set; a trailing "+" marks that more pages
  /// exist, so it is never shown as an exact total it is not.
  Widget _statChip({
    required IconData icon,
    required String label,
    required String value,
    bool strong = false,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: strong ? VColors.softBlue : Colors.white,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(
        color: strong
            ? VColors.brand.withValues(alpha: .35)
            : const Color(0xFFD9E1EC),
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: VColors.brand),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: VColors.muted,
          ),
        ),
        const SizedBox(width: 5),
        Text(
          value,
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w900,
            color: VColors.ink,
          ),
        ),
      ],
    ),
  );

  String _sectionLabel() {
    if (state.widget.sectionMode) return state.groupLabel;
    if (state.status != null) {
      return statusLabels[state.status] ?? state.status!;
    }
    if (state.shippingStatus != null) return 'حالة الشحنة';
    if (state.filters['dispatch'] != null) return 'حالة الإرسال';
    return switch (state.bucket) {
      'delivery' => 'طلبات شركة التوصيل',
      'internal' => 'الطلبات الداخلية',
      _ => 'كل الطلبات',
    };
  }

  /// Barcode scanning stays available on the web grid; it now lives in the top
  /// bar so the operations bar holds only the four bulk actions.
  Widget _qrButton() => IconButton.filledTonal(
    tooltip: 'مسح باركود',
    onPressed: state._openBarcodeScanner,
    icon: const Icon(Icons.qr_code_scanner, size: 20),
  );

  // ---------------------------------------------------------------- filters

  /// Every filter facet at once, in TWO ultra-compact rows as the reference
  /// shows: the primary dropdowns fill the first row, and the date ranges plus
  /// the remaining fields fill a tight second row. Each row is laid out by flex
  /// (no Wrap and no horizontal [SingleChildScrollView]): every entry is an
  /// [Expanded] with an explicit weight, so the rows always fit the viewport
  /// exactly and the page never scrolls sideways. Nothing is hidden behind a
  /// «المزيد» button and nothing is tucked into a pop-up — every condition the
  /// server supports is visible at once, each with a small caption above it.
  Widget _filtersBar(BuildContext context) => Container(
    color: Colors.white,
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
    child: LayoutBuilder(
      builder: (context, box) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _facetRow(_primaryFacets(context)),
          const SizedBox(height: _rowGap),
          _facetRow(_secondaryFacets(context)),
        ],
      ),
    ),
  );

  /// Lays one flexible row of facets across the full width. Each entry is an
  /// [Expanded] with its own weight, so the row always fits and never scrolls.
  Widget _facetRow(List<_Facet> facets) {
    final children = <Widget>[];
    for (var i = 0; i < facets.length; i++) {
      if (i > 0) children.add(const SizedBox(width: _facetGap));
      children.add(Expanded(flex: facets[i].flex, child: facets[i].child));
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  /// One compact square-ish action button used in the filter bar (clear/refresh).
  Widget _filterActionButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: 17),
    label: Text(label),
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(0, _fieldH),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(
        fontFamily: 'Cairo',
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
  );

  /// One filter cell: the short caption directly above its field, so every facet
  /// in the row shares the same label height and lines up cleanly. The caption is
  /// deliberately abbreviated to keep the single row compact; [fullLabel], when
  /// given, is the full facet name — it is what the field announces to assistive
  /// tech and what the caption shows on hover, so an abbreviated caption never
  /// hides the real condition.
  Widget _fieldCell(
    String label, {
    String? fullLabel,
    required Widget field,
  }) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: _labelH,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          // The name is carried to assistive tech by the field below, not by
          // this visible caption, so it is announced exactly once.
          child: Tooltip(
            message: fullLabel ?? label,
            waitDuration: const Duration(milliseconds: 350),
            excludeFromSemantics: true,
            child: ExcludeSemantics(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _aboveLabelStyle,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 2),
      // The visible caption *is* the field's accessible name (the decoration
      // no longer carries a floating label), so screen readers still hear it.
      Semantics(label: fullLabel ?? label, container: true, child: field),
    ],
  );

  /// One date-range cell (order period / carrier send period). The caption above
  /// the field carries the name, so the widget's own floating label is
  /// suppressed (the placeholder still names the empty state). Tapping opens the
  /// same calendar as Android.
  Widget _dateCell({
    required String label,
    String? fullLabel,
    required DateTime? from,
    required DateTime? to,
    required void Function(DateTime? from, DateTime? to) onChanged,
  }) => _fieldCell(
    label,
    fullLabel: fullLabel,
    field: VDateRangeField(
      key: ValueKey(
        '${fullLabel ?? label}-${from?.toIso8601String() ?? ''}-${to?.toIso8601String() ?? ''}',
      ),
      label: fullLabel ?? label,
      from: from,
      to: to,
      dense: true,
      showFloatingLabel: false,
      // The web filter cells are narrow, so the custom-range actions shrink to
      // the cell instead of overflowing it (Android keeps the default).
      compactActions: true,
      onChanged: onChanged,
    ),
  );

  /// The web global search. On top of the ordinary debounced search it is
  /// SCAN-AWARE: a hardware barcode scanner types the code as a rapid keystroke
  /// burst, and the field detects the code's end — a quiet settle, Enter, or Tab
  /// — then searches immediately, so the operator never presses Enter or clicks
  /// the field again between scans. Manual typing is untouched: it keeps the
  /// normal debounce and only searches once writing pauses.
  Widget _searchBox(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) {
      // Tab is a common scanner terminator; handle it only during a real scan
      // burst so ordinary keyboard Tab navigation keeps working.
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.tab &&
          state.webScanArmed) {
        state.webScanComplete();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: SizedBox(
      height: _fieldH,
      child: TextField(
        controller: state.search,
        focusNode: state.searchFocus,
        textInputAction: TextInputAction.search,
        onChanged: state.webScanKeystroke,
        // An EMPTY onEditingComplete suppresses EditableText's default unfocus on
        // submit, so Enter — a very common HID-scanner terminator — keeps the DOM
        // focus on the box and the next scan lands with no click at all.
        onEditingComplete: () {},
        onSubmitted: (_) => state.webScanComplete(),
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(Icons.search, size: 18),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 36,
            minHeight: 36,
          ),
          hintText:
              'بحث شامل أو امسح باركود (رقم الطلب، الباركود، الاسم، الهاتف، المنتج، المنطقة، العنوان، المصدر، المنشئ، مرجع الشحنة، الملاحظات...)',
          hintStyle: _labelStyle,
          suffixIcon: state.search.text.trim().isEmpty
              ? null
              : IconButton(
                  tooltip: 'مسح البحث',
                  onPressed: () {
                    state.webSetState(() {
                      state.search.clear();
                      state.webScanStatus = null;
                    });
                    state.load(reset: true);
                  },
                  icon: const Icon(Icons.close, size: 18),
                ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
        style: _fieldStyle,
      ),
    ),
  );

  Widget _dropdown({
    required String label,
    String? fullLabel,
    required String value,
    required Map<String, String> items,
    required ValueChanged<String?> onChanged,
    Map<String, String>? shortValues,
  }) => _fieldCell(
    label,
    fullLabel: fullLabel,
    field: SizedBox(
      height: _fieldH,
      child: DropdownButtonFormField<String>(
        key: ValueKey('$label-$value-${items.length}'),
        isExpanded: true,
        isDense: true,
        iconSize: 18,
        initialValue: items.containsKey(value) ? value : 'all',
        decoration: _fieldDecoration(),
        style: _fieldStyle,
        // When [shortValues] is given, the CLOSED field shows the compact form
        // (e.g. «الكل» / «الداخلية» / «التوصيل») while the open list keeps the
        // full wording — the long option never has to be squeezed into the
        // narrow single row.
        selectedItemBuilder: shortValues == null
            ? null
            : (context) => [
                for (final e in items.entries)
                  _option(shortValues[e.key] ?? e.value),
              ],
        items: [
          for (final e in items.entries)
            DropdownMenuItem(value: e.key, child: _option(e.value)),
        ],
        onChanged: onChanged,
      ),
    ),
  );

  /// One dropdown option / selected value: a single, non-wrapping line that
  /// ellipsises rather than clipping when a dynamic value (a store or carrier
  /// name) is longer than the cell. The hover tooltip still reveals the full
  /// value, so nothing is ever hidden.
  Widget _option(String text) => Tooltip(
    message: text,
    waitDuration: const Duration(milliseconds: 500),
    excludeFromSemantics: true,
    child: Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
    ),
  );

  /// The filter bar's FIRST row: the dropdown facets, in the reference's order
  /// (المجموعة، الحالة الداخلية، حالة الشحنة، شركة التوصيل، المحافظة، المنشئ،
  /// مصدر الطلب، نوع الطلب، حالة الإرسال، ترتيب الإنشاء). Every entry carries an
  /// explicit flex weight, so the row shares the width precisely and never
  /// overflows or wraps — no horizontal scroll and no hidden condition.
  List<_Facet> _primaryFacets(BuildContext context) {
    // The internal status vocabulary the section's own cards use: every internal
    // status INCLUDING «مرتجع», but never the carrier-driven «تم الإرسال» /
    // «قيد التوصيل» — those live in the independent «حالة الشحنة» facet.
    final internalStatuses = OrderStatus.values.where(
      (s) => s != OrderStatus.dispatched && s != OrderStatus.inTransit,
    );
    final statusItems = <String, String>{
      'all': 'الكل',
      for (final s in internalStatuses) s.name: s.label,
    };
    final shippingItems = <String, String>{
      'all': 'الكل',
      for (final s in ShippingStatus.values) s.name: s.label,
    };
    const groupItems = <String, String>{
      'all': 'جميع طلبات المتجر',
      'internal': 'الطلبات الداخلية',
      'delivery': 'طلبات شركة التوصيل',
    };
    const groupShort = <String, String>{
      'all': 'الكل',
      'internal': 'الداخلية',
      'delivery': 'التوصيل',
    };
    final companyItems = <String, String>{
      'all': 'الكل',
      for (final e in state.webCompanyNames.entries)
        if (e.value.isNotEmpty) e.key: e.value,
    };
    final cityItems = <String, String>{
      'all': 'الكل',
      for (final g in jordanGovernorates) g: g,
    };
    final creatorItems = <String, String>{
      'all': 'الكل',
      for (final e in state.webCreators.entries)
        if (e.value.isNotEmpty) e.key: e.value,
    };
    final sourceItems = <String, String>{
      'all': 'الكل',
      for (final e in state.webPages.entries)
        if (e.value.isNotEmpty) e.key: e.value,
    };
    return [
      _Facet(
        11,
        _dropdown(
          label: 'المجموعة',
          value: state.bucket,
          items: groupItems,
          shortValues: groupShort,
          onChanged: state.webSetBucket,
        ),
      ),
      _Facet(
        9,
        _dropdown(
          label: 'الحالة',
          fullLabel: 'الحالة الداخلية',
          value: state.status ?? 'all',
          items: statusItems,
          onChanged: state.webSetStatus,
        ),
      ),
      _Facet(
        9,
        _dropdown(
          label: 'الشحنة',
          fullLabel: 'حالة الشحنة',
          value: state.shippingStatus ?? 'all',
          items: shippingItems,
          onChanged: state.webSetShippingStatus,
        ),
      ),
      _Facet(
        12,
        _dropdown(
          label: 'التوصيل',
          fullLabel: 'شركة التوصيل',
          value: state.filters['companyId']?.toString() ?? 'all',
          items: companyItems,
          onChanged: (v) => state.webSetFilter('companyId', v),
        ),
      ),
      _Facet(
        10,
        _dropdown(
          label: 'المحافظة',
          value: state.filters['city']?.toString() ?? 'all',
          items: cityItems,
          onChanged: (v) => state.webSetFilter('city', v),
        ),
      ),
      _Facet(
        10,
        _dropdown(
          label: 'المنشئ',
          value: state.filters['createdBy']?.toString() ?? 'all',
          items: creatorItems,
          onChanged: (v) => state.webSetFilter('createdBy', v),
        ),
      ),
      _Facet(
        10,
        _dropdown(
          label: 'المصدر',
          fullLabel: 'مصدر الطلب',
          value: state.filters['pageId']?.toString() ?? 'all',
          items: sourceItems,
          onChanged: (v) => state.webSetFilter('pageId', v),
        ),
      ),
      _Facet(9, _typeDropdown()),
      _Facet(9, _dispatchDropdown()),
      _Facet(9, _sortDropdown()),
    ];
  }

  /// The filter bar's SECOND row: the two date ranges plus the free-text and
  /// numeric fields (الفترة الزمنية، تاريخ الإرسال، المنطقة، الهاتف،
  /// الباركود/رقم الطلب، المنتج، الملاحظات، المبلغ من/إلى). Same flex layout as
  /// the first row, so this compact line also fits the viewport exactly with no
  /// horizontal scroll and nothing hidden.
  List<_Facet> _secondaryFacets(BuildContext context) {
    final period = _periodDays();
    final sent = _sentPeriodDays();
    return [
      _Facet(
        16,
        _dateCell(
          label: 'الفترة الزمنية',
          from: period.from,
          to: period.to,
          onChanged: state.webSetPeriod,
        ),
      ),
      _Facet(
        16,
        _dateCell(
          label: 'تاريخ الإرسال',
          from: sent.from,
          to: sent.to,
          onChanged: state.webSetSentPeriod,
        ),
      ),
      _Facet(
        10,
        _textFilter(
          label: 'المنطقة',
          filterKey: 'area',
          controller: state.webArea,
        ),
      ),
      _Facet(
        10,
        _textFilter(
          label: 'الهاتف',
          fullLabel: 'الهاتف (أرقام)',
          filterKey: 'phone',
          controller: state.webPhone,
          numbers: true,
        ),
      ),
      _Facet(
        11,
        _textFilter(
          label: 'الباركود',
          fullLabel: 'الباركود / رقم الطلب',
          filterKey: 'barcode',
          controller: state.webBarcode,
          ltr: true,
        ),
      ),
      _Facet(
        10,
        _textFilter(
          label: 'المنتج',
          fullLabel: 'المنتج / المحتويات',
          filterKey: 'product',
          controller: state.webProduct,
        ),
      ),
      _Facet(
        10,
        _textFilter(
          label: 'الملاحظات',
          filterKey: 'note',
          controller: state.webNote,
        ),
      ),
      if (state.widget.policy.viewAmounts)
        _Facet(
          10,
          _textFilter(
            label: 'المبلغ من',
            filterKey: 'amountMin',
            controller: state.webAmountMin,
            numbers: true,
          ),
        ),
      if (state.widget.policy.viewAmounts)
        _Facet(
          10,
          _textFilter(
            label: 'المبلغ إلى',
            filterKey: 'amountMax',
            controller: state.webAmountMax,
            numbers: true,
          ),
        ),
    ];
  }

  /// The operational dispatch-state dropdown, using the same group vocabulary
  /// the server accepts (idle/sending/sent/review).
  static const _dispatchItems = <String, String>{
    'all': 'الكل',
    'idle': 'غير مرسل',
    'sending': 'جاري الإرسال',
    'sent': 'تم الإرسال',
    'review': 'يحتاج مراجعة',
  };

  Widget _dispatchDropdown() => _fieldCell(
    'الإرسال',
    fullLabel: 'حالة الإرسال',
    field: SizedBox(
      height: _fieldH,
      child: DropdownButtonFormField<String>(
        key: ValueKey('dispatch-${state.filters['dispatch'] ?? 'all'}'),
        isExpanded: true,
        isDense: true,
        iconSize: 18,
        initialValue:
            _dispatchItems.containsKey(state.filters['dispatch']?.toString())
            ? state.filters['dispatch'].toString()
            : 'all',
        decoration: _fieldDecoration(),
        style: _fieldStyle,
        items: [
          for (final e in _dispatchItems.entries)
            DropdownMenuItem(value: e.key, child: _option(e.value)),
        ],
        onChanged: state.webSetDispatch,
      ),
    ),
  );

  Widget _typeDropdown() => _fieldCell(
    'النوع',
    fullLabel: 'نوع الطلب',
    field: SizedBox(
      height: _fieldH,
      child: DropdownButtonFormField<String>(
        key: ValueKey('type-${state.filters['orderType'] ?? 'all'}'),
        isExpanded: true,
        isDense: true,
        iconSize: 18,
        initialValue: state.filters['orderType']?.toString() ?? 'all',
        decoration: _fieldDecoration(),
        style: _fieldStyle,
        items: [
          DropdownMenuItem(value: 'all', child: _option('الكل')),
          for (final t in OrderType.values)
            DropdownMenuItem(value: t.wire, child: _option(t.label)),
        ],
        onChanged: (v) => state.webSetFilter('orderType', v),
      ),
    ),
  );

  Widget _sortDropdown() {
    // The server pins the sort while a global search is active, so the control
    // is disabled (match that contract) instead of silently doing nothing.
    final searching = state.appliedQuery.trim().length >= 2;
    return _fieldCell(
      'الترتيب',
      fullLabel: 'ترتيب الإنشاء',
      field: SizedBox(
        height: _fieldH,
        child: DropdownButtonFormField<String>(
          key: ValueKey('sort-${state.sort}'),
          isExpanded: true,
          isDense: true,
          iconSize: 18,
          initialValue: state.sort,
          decoration: _fieldDecoration(),
          style: _fieldStyle,
          // The closed cell shows the short form; the open list keeps the full
          // wording, so the narrow cell never truncates a phrase.
          selectedItemBuilder: (context) => [
            _option('الأحدث'),
            _option('الأقدم'),
          ],
          items: [
            DropdownMenuItem(value: 'desc', child: _option('الأحدث أولاً')),
            DropdownMenuItem(value: 'asc', child: _option('الأقدم أولاً')),
          ],
          onChanged: searching
              ? null
              : (v) {
                  state.webSetState(() => state.sort = v ?? 'desc');
                  state.load(reset: true);
                },
        ),
      ),
    );
  }

  /// The shared field chrome for the strip: dense, rounded, no floating label —
  /// the facet name sits above the field (see [_fieldCell]).
  InputDecoration _fieldDecoration() => InputDecoration(
    isDense: true,
    // Ultra-compact chrome: the single row has many cells, so each one keeps its
    // inner padding to the minimum that stays readable.
    contentPadding: const EdgeInsets.symmetric(horizontal: 7, vertical: 8),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
  );

  static const _fieldStyle = TextStyle(
    fontFamily: 'Cairo',
    fontSize: 12.5,
    color: VColors.ink,
  );

  /// One free-text filter box (المنطقة/الهاتف/الباركود/المنتج/الملاحظات/المبلغ).
  /// The server matches area/phone/barcode/product/note as substrings and the
  /// amount boxes as a numeric range; both commit on Enter or when the box loses
  /// focus, so typing does not fire a query on every keystroke.
  Widget _textFilter({
    required String label,
    String? fullLabel,
    required String filterKey,
    required TextEditingController controller,
    bool ltr = false,
    bool numbers = false,
  }) => _fieldCell(
    label,
    fullLabel: fullLabel,
    field: SizedBox(
      height: _fieldH,
      child: TextField(
        controller: controller,
        textInputAction: TextInputAction.search,
        keyboardType: numbers
            ? const TextInputType.numberWithOptions(decimal: true)
            : null,
        textDirection: ltr ? TextDirection.ltr : null,
        onSubmitted: (v) => state.webSetText(filterKey, v),
        onTapOutside: (_) => state.webSetText(filterKey, controller.text),
        decoration: _fieldDecoration(),
        style: _fieldStyle,
      ),
    ),
  );

  /// The applied order-created period as inclusive local days.
  ({DateTime? from, DateTime? to}) _periodDays() =>
      _daysFromFilters('from', 'to');

  /// The applied carrier send-date period as inclusive local days.
  ({DateTime? from, DateTime? to}) _sentPeriodDays() =>
      _daysFromFilters('sentFrom', 'sentTo');

  /// Converts the exclusive UTC+03:00 boundaries stored in [filters] back to the
  /// inclusive local calendar days the date field displays.
  ({DateTime? from, DateTime? to}) _daysFromFilters(
    String fromKey,
    String toKey,
  ) {
    final rawFrom = DateTime.tryParse(state.filters[fromKey]?.toString() ?? '');
    final rawTo = DateTime.tryParse(state.filters[toKey]?.toString() ?? '');
    if (rawFrom == null || rawTo == null) return (from: null, to: null);
    final from = businessTime(rawFrom);
    final to = businessTime(rawTo).subtract(const Duration(microseconds: 1));
    return (
      from: DateTime(from.year, from.month, from.day),
      to: DateTime(to.year, to.month, to.day),
    );
  }

  // ---------------------------------------------------------------- selection

  /// The always-visible bulk operations bar, pinned directly under the filters
  /// with the table header below it. It never disappears: with no selection the
  /// selection-dependent actions are disabled instead of hidden, so the toolbar
  /// keeps its place and nothing ever jumps. The four actions are the single
  /// print / status / «إرسال إلى شركة التوصيل» / dispatch-log set, matching the
  /// reference — there is deliberately NO separate «إرسال» button.
  Widget _operationsBar(BuildContext context) {
    final selected = state.selected.length;
    final canManage = state.widget.policy.canChangeStatus;
    final canSend = state.widget.policy.can('sendToDelivery');
    final none = selected == 0;
    final busy = state.bulkBusy;
    final allVisible = state.rows.isNotEmpty && selected == state.rows.length;
    final actions = <Widget>[
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            none ? Icons.check_box_outline_blank : Icons.check_circle,
            color: VColors.brand,
            size: 18,
          ),
          const SizedBox(width: 6),
          Text(
            'المحدد: $selected',
            style: const TextStyle(fontWeight: FontWeight.w900),
          ),
        ],
      ),
      TextButton(
        onPressed: state.rows.isEmpty || allVisible
            ? null
            : () => _selectAllVisible(false),
        child: const Text('تحديد الظاهر'),
      ),
      TextButton(
        onPressed: busy ? null : state._selectAllMatching,
        child: const Text('تحديد كل النتائج'),
      ),
      TextButton(
        onPressed: none ? null : state._exitSelection,
        child: const Text('إلغاء التحديد'),
      ),
      Tooltip(
        message: none
            ? 'حدّد طلباً واحداً أو أكثر لتفعيل الطباعة'
            : 'طباعة $selected طلب',
        child: FilledButton.icon(
          onPressed: none || busy ? null : state._bulkPrint,
          icon: const Icon(Icons.print_outlined, size: 18),
          label: Text(none ? 'طباعة' : 'طباعة ($selected)'),
        ),
      ),
      if (canManage)
        OutlinedButton.icon(
          onPressed: none || busy ? null : state._bulkChangeStatus,
          icon: const Icon(Icons.sync_alt, size: 18),
          label: const Text('تغيير الحالة'),
        ),
      if (canSend)
        FilledButton.tonalIcon(
          onPressed: none || busy ? null : () => _sendToCompany(context),
          icon: const Icon(Icons.local_shipping_outlined, size: 18),
          label: const Text('إرسال إلى شركة التوصيل'),
        ),
      if (canSend)
        OutlinedButton.icon(
          onPressed: busy ? null : () => _openDispatchLog(context),
          icon: const Icon(Icons.history, size: 18),
          label: const Text('سجل عمليات الإرسال'),
        ),
      if (busy)
        const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
    ];
    return Theme(
      data: Theme.of(context).copyWith(
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Container(
        color: VColors.softBlue,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        // ONE row, never wrapped and never scrolled: the whole action set stays
        // on a single line, scaling down just enough at the narrowest desktop
        // instead of spilling onto a second row or a scrollbar.
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: actions,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openDispatchLog(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => BulkOperationsScreen(policy: state.widget.policy),
    ),
  );

  /// One clear «إرسال إلى شركة التوصيل» action: pick/confirm the carrier, assign
  /// every selected order that still needs it, then REALLY send ONLY the orders
  /// whose assignment is confirmed, through the existing durable bulk-dispatch
  /// path. Already-sent / needs-review orders are blocked by the backend and are
  /// never re-sent; an order whose assignment failed or was not confirmed is
  /// never sent. The internal status is never changed by this action.
  Future<void> _sendToCompany(BuildContext context) async {
    if (state.bulkBusy || state.selected.isEmpty) return;
    if (!state.widget.policy.can('sendToDelivery')) {
      showError(context, 'لا تملك صلاحية الإرسال إلى شركة التوصيل.');
      return;
    }
    final companies = (await state.gateway.companies())
        .where((c) => c['enabled'] == true && c['archived'] != true)
        .toList();
    if (!context.mounted) return;
    if (companies.isEmpty) {
      showError(context, 'لا توجد شركات توصيل مفعّلة.');
      return;
    }
    final ids = state.selected.toList();
    final byId = {for (final o in state.rows) o['id'].toString(): o};
    final companyIds = {for (final c in companies) c['id'].toString()};
    // Pre-select the carrier when every selected order already shares one.
    final current = {
      for (final id in ids) byId[id]?['companyId']?.toString() ?? '',
    };
    final preset = current.length == 1 && companyIds.contains(current.first)
        ? current.first
        : null;
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) => _SendToCompanyDialog(
        count: ids.length,
        companies: companies,
        presetCompanyId: preset,
      ),
    );
    if (chosen == null || !context.mounted) return;

    // 1) Assign (only) the orders not already assigned to the chosen carrier.
    final needAssign = [
      for (final id in ids)
        if ((byId[id]?['companyId']?.toString() ?? '') != chosen) id,
    ];
    final assignFailed = <String, String>{};
    if (needAssign.isNotEmpty) {
      state.webSetState(() => state.bulkBusy = true);
      try {
        for (
          var i = 0;
          i < needAssign.length;
          i += _LiveOrdersState._bulkChunk
        ) {
          final end = (i + _LiveOrdersState._bulkChunk) > needAssign.length
              ? needAssign.length
              : i + _LiveOrdersState._bulkChunk;
          final chunk = needAssign.sublist(i, end);
          final res = await state.gateway.bulkAssignCompany(chunk, chosen);
          for (final raw in (res['results'] as List? ?? const [])) {
            final m = Map<String, dynamic>.from(raw as Map);
            if (m['ok'] != true) {
              final msg = (m['message'] as String?)?.trim() ?? '';
              assignFailed[m['id'].toString()] = msg.isEmpty
                  ? 'تعذّر الإسناد'
                  : msg;
            }
          }
        }
      } catch (_) {
        // A transport failure means the remaining assignments are UNCONFIRMED:
        // never send an order whose assignment we could not confirm.
        for (final id in needAssign) {
          assignFailed.putIfAbsent(id, () => 'تعذّر تأكيد الإسناد');
        }
      } finally {
        if (state.mounted) state.webSetState(() => state.bulkBusy = false);
      }
    }
    if (!context.mounted) return;
    final toSend = [
      for (final id in ids)
        if (!assignFailed.containsKey(id)) id,
    ];
    if (toSend.isEmpty) {
      showError(context, 'تعذّر إسناد الطلبات المحددة؛ لم يبدأ أي إرسال.');
      return;
    }
    // 2) Really send the confirmed orders through the durable bulk path. Each
    // chunk gets its own stable operation id so results survive a drop and a
    // chunk is never re-sent with different content.
    final base =
        'op${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
        '${Random.secure().nextInt(1 << 30).toRadixString(36)}';
    var chunkIndex = 0;
    final opIds = <String>[];
    await state._runBulkChunked(
      toSend,
      (chunk) {
        final opId = '${base}_$chunkIndex';
        chunkIndex++;
        opIds.add(opId);
        return state.gateway.bulkDispatch(chunk, operationId: opId);
      },
      chunkSize: _LiveOrdersState._dispatchChunk,
      // Web-only: a live progress window plus a per-order final report that
      // distinguishes a confirmed acceptance from a definite failure from a
      // result that still needs review. A failed row opens its order; the
      // uncertain rows can be safely reconciled (read-only, never resent).
      dispatchReport: true,
      operationIds: opIds,
      onOpenOrder: (id) => _openDetail(context, id),
      onVerifyUncertain: state._verifyUncertainDispatch,
    );
    if (!context.mounted) return;
    if (assignFailed.isNotEmpty) {
      showError(
        context,
        'تعذّر إسناد ${assignFailed.length} طلب فلم يُرسل؛ الطلبات المرسلة أو قيد المراجعة لا يُعاد إرسالها.',
      );
    }
  }

  // ---------------------------------------------------------------- table

  Widget _table(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: _cellLine),
          borderRadius: BorderRadius.circular(10),
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, box) {
            // The flexible «المنتج» takes all leftover width on wide screens;
            // below the minimum the grid scrolls horizontally so no column is
            // ever squeezed or clipped.
            final width = _minTotalWidth < box.maxWidth
                ? box.maxWidth
                : _minTotalWidth;
            final cols = _columnsFor(width);
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _headerRow(context, cols),
                    Expanded(child: _body(context, cols)),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _headerRow(BuildContext context, List<_WebCol> cols) {
    final allSelected =
        state.rows.isNotEmpty && state.selected.length == state.rows.length;
    return Container(
      height: _headerHeight,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [_headerBlue2, _headerBlue],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
        border: Border(bottom: BorderSide(color: _cellLine)),
      ),
      child: Row(
        children: [for (final c in cols) _headerCell(context, c, allSelected)],
      ),
    );
  }

  Widget _headerCell(BuildContext context, _WebCol c, bool allSelected) {
    if (!c.sortable) {
      return _cellFrame(
        c.width,
        child: c.key == 'select'
            ? Center(
                child: Checkbox(
                  value: allSelected,
                  tristate: false,
                  onChanged: (_) => _selectAllVisible(allSelected),
                  visualDensity: VisualDensity.compact,
                ),
              )
            : Center(
                child: Text(
                  c.label,
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    color: VColors.ink,
                  ),
                ),
              ),
      );
    }
    final active = state.webSortKey == c.key;
    return _cellFrame(
      c.width,
      child: InkWell(
        onTap: () => _toggleSort(c.key),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  c.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    color: active ? VColors.brand : VColors.ink,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                active
                    ? (state.webSortAsc
                          ? Icons.arrow_upward
                          : Icons.arrow_downward)
                    : Icons.unfold_more,
                size: 13,
                color: active ? VColors.brand : VColors.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, List<_WebCol> cols) {
    if (state.error != null) {
      return VFeedbackPanel(
        title: 'تعذر تحميل الطلبات',
        message: state.error,
        icon: Icons.error_outline,
        onRetry: () => state.load(reset: true, fresh: true),
      );
    }
    if (state.rows.isEmpty) {
      if (state.busy) {
        return const VFeedbackPanel(title: 'جارٍ تحميل الطلبات', loading: true);
      }
      return const VFeedbackPanel(
        title: 'لا توجد طلبات مطابقة',
        message: 'جرّب تغيير البحث أو الفلاتر، أو أنشئ طلباً جديداً.',
        icon: Icons.receipt_long_outlined,
      );
    }
    final sorted = _sorted();
    final extra = (state.more ? 1 : 0) + (state.busy ? 1 : 0);
    return ListView.builder(
      controller: state.webScroll,
      primary: false,
      itemCount: sorted.length + extra,
      itemBuilder: (context, index) {
        if (index >= sorted.length) {
          final slot = index - sorted.length;
          if (state.more && slot == 0) return _loadMore(context);
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return _row(context, sorted[index], index + 1, cols);
      },
    );
  }

  Widget _loadMore(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'معروض ${state.rows.length} طلب',
            style: const TextStyle(color: VColors.muted, fontSize: 12),
          ),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: () => state.load(),
            icon: const Icon(Icons.expand_more),
            label: const Text('تحميل المزيد'),
          ),
        ],
      ),
    ),
  );

  Widget _row(
    BuildContext context,
    Map<String, dynamic> o,
    int serial,
    List<_WebCol> cols,
  ) {
    final id = o['id'].toString();
    final selected = state.selected.contains(id);
    final hovered = state.webHover == serial;
    // A deleted shipment is flagged on its row so the control list reads at a
    // glance, while the order itself keeps its normal status and amounts.
    final deletion = _deletionRecord(o)?['state']?.toString();
    final deleted = deletion == 'confirmed';
    final suspected = deletion == 'needs_review';
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => state.webSetState(() => state.webHover = serial),
      onExit: (_) {
        if (state.webHover == serial) {
          state.webSetState(() => state.webHover = null);
        }
      },
      child: InkWell(
        onTap: () => _openDetail(context, id),
        child: Container(
          decoration: BoxDecoration(
            color: selected
                ? VColors.softBlue
                : (hovered
                      ? const Color(0xFFF2F6FC)
                      : (deleted
                            ? const Color(0xFFFDECEE)
                            : (suspected
                                  ? const Color(0xFFFFF8E6)
                                  : Colors.white))),
            border: Border(
              bottom: const BorderSide(color: _cellLine, width: .7),
              right: deleted
                  ? const BorderSide(color: Color(0xFF8A1F2B), width: 3)
                  : suspected
                  ? const BorderSide(color: Color(0xFFB26A00), width: 3)
                  : BorderSide.none,
            ),
          ),
          // The row grows to fit the wrapped product/notes text; every cell then
          // stretches to that height so the vertical grid rules stay unbroken.
          child: IntrinsicHeight(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: _rowHeight),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final c in cols) _bodyCell(context, c, o, serial, id),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _bodyCell(
    BuildContext context,
    _WebCol c,
    Map<String, dynamic> o,
    int serial,
    String id,
  ) {
    if (c.key == 'select') {
      return _cellFrame(
        c.width,
        child: Center(
          child: Checkbox(
            value: state.selected.contains(id),
            visualDensity: VisualDensity.compact,
            onChanged: (_) => state._toggle(id),
          ),
        ),
      );
    }
    if (c.key == 'serial') {
      return _cellFrame(
        c.width,
        child: Center(
          child: Text(
            '$serial',
            style: const TextStyle(color: VColors.muted, fontSize: 12),
          ),
        ),
      );
    }
    if (c.key == 'orderNumber') {
      // The merged reference column. The full `VNX-000031` is always shown on
      // one line. Only when a legacy order's stored barcode actually differs
      // from the serial do we add a small second line with that barcode, so the
      // old value stays visible (and the tooltip still carries whichever value
      // the cell could not fit).
      final display = orderDisplayNumber(o);
      final barcode = orderBarcodeLabel(o);
      final legacy = barcode != '—' && barcode != display;
      return _cellFrame(
        c.width,
        child: Tooltip(
          message: legacy ? '$display\n$barcode' : display,
          waitDuration: const Duration(milliseconds: 500),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    display,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (legacy)
                    Text(
                      barcode,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: VColors.muted,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (c.key == 'status') {
      // Show the carrier's live shipment state when the order is with a delivery
      // company, otherwise the internal status. The delivery company moves the
      // shipment, so the list must reflect that, not a stale internal value.
      // Display-only (see [listStatusFor]); the internal status the store set is
      // kept visible in the tooltip so nothing is hidden.
      final internal = o['status']?.toString() ?? 'created';
      final internalLabel = statusLabels[internal] ?? internal;
      final s = listStatusFor(o);
      final tip = s.label == internalLabel
          ? s.label
          : 'حالة الشحنة: ${s.label}\nالحالة الداخلية: $internalLabel';
      return _cellFrame(
        c.width,
        child: Center(
          child: Tooltip(message: tip, child: _statusPill(s.label, s.color)),
        ),
      );
    }
    final text = _text(o, c.key);
    final wrap = _wrapColumns.contains(c.key);
    return _cellFrame(
      c.width,
      child: Tooltip(
        message: text,
        waitDuration: const Duration(milliseconds: 500),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
          child: Align(
            alignment: c.ltr
                ? Alignment.centerLeft
                : AlignmentDirectional.centerStart,
            child: Text(
              text,
              // Wrapping columns show the FULL value and grow the row; the rest
              // are fixed-format values sized to fit on one line. Nothing is
              // ever truncated to an ellipsis on the wrapping columns.
              maxLines: wrap ? null : 1,
              softWrap: wrap,
              overflow: wrap ? TextOverflow.visible : TextOverflow.ellipsis,
              textDirection: c.ltr ? TextDirection.ltr : null,
              style: const TextStyle(fontSize: 12.5, height: 1.25),
            ),
          ),
        ),
      ),
    );
  }

  Widget _statusPill(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 12),
    ),
  );

  /// A fixed-width cell with the thin left rule that draws the grid's vertical
  /// lines (RTL rows lay the first column at the right, so the left border is
  /// the separator seen between neighbours).
  Widget _cellFrame(double width, {required Widget child}) => SizedBox(
    width: width,
    child: DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: _cellLine, width: .7)),
      ),
      child: child,
    ),
  );
}

/// The exact right-to-left column order of the web orders grid, exposed for
/// regression tests and documentation. It mirrors `_WebOrdersView._columns`, so
/// a change to the grid's order that is not matched here fails CI.
@visibleForTesting
List<String> webOrderGridColumnKeys() =>
    _WebOrdersView._columns.map((c) => c.key).toList();

/// One entry of the two-row filter bar: the widget plus the relative share of
/// its row it should occupy. Because every entry is laid out as an [Expanded]
/// with an explicit flex, each row always fits the viewport exactly and never
/// needs a horizontal scroll.
class _Facet {
  const _Facet(this.flex, this.child);
  final int flex;
  final Widget child;
}

/// One column of the web grid: stable sort key, Arabic label, fixed width and
/// whether it holds LTR data (numbers, barcode, phone, date).
class _WebCol {
  const _WebCol({
    required this.key,
    required this.label,
    required this.width,
    this.ltr = false,
    this.sortable = true,
  });
  final String key;
  final String label;
  final double width;
  final bool ltr;
  final bool sortable;
}

/// Carrier picker for the unified web «إرسال إلى شركة التوصيل» action. Returns
/// the chosen company id, or null when cancelled. The dialog states plainly that
/// the action assigns THEN really sends, that the internal status is not changed,
/// and that sent / needs-review orders are never re-sent.
class _SendToCompanyDialog extends StatefulWidget {
  const _SendToCompanyDialog({
    required this.count,
    required this.companies,
    this.presetCompanyId,
  });
  final int count;
  final List<Map<String, dynamic>> companies;
  final String? presetCompanyId;
  @override
  State<_SendToCompanyDialog> createState() => _SendToCompanyDialogState();
}

class _SendToCompanyDialogState extends State<_SendToCompanyDialog> {
  late String _selected;

  @override
  void initState() {
    super.initState();
    _selected =
        widget.presetCompanyId ?? widget.companies.first['id'].toString();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('إرسال إلى شركة التوصيل'),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'سيُسند ${widget.count} طلب إلى الشركة المختارة ثم يُرسل فعلياً إليها. '
            'لا تُغيَّر الحالة الداخلية عند الإرسال، والطلبات المرسلة أو التي تحتاج '
            'مراجعة لن تُعاد، والطلبات التي يتعذّر إسنادها لن تُرسل.',
            style: const TextStyle(fontSize: 12.5, color: VColors.muted),
          ),
          const SizedBox(height: 10),
          for (final c in widget.companies)
            ListTile(
              dense: true,
              selected: c['id'].toString() == _selected,
              leading: Icon(
                c['id'].toString() == _selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: c['id'].toString() == _selected
                    ? VColors.brand
                    : VColors.muted,
              ),
              title: Text(c['name'].toString()),
              onTap: () => setState(() => _selected = c['id'].toString()),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton.icon(
        onPressed: () => Navigator.pop(context, _selected),
        icon: const Icon(Icons.send_outlined, size: 18),
        label: const Text('إسناد وإرسال'),
      ),
    ],
  );
}

/// Web-only statement-review confirmation for «تم التسليم». Collects the optional
/// statement reference, note and financial difference (in JOD); the server adds
/// the confirmer and time. Returns null when cancelled.
class _DeliveryConfirmationDialog extends StatefulWidget {
  const _DeliveryConfirmationDialog({required this.count});
  final int count;
  @override
  State<_DeliveryConfirmationDialog> createState() =>
      _DeliveryConfirmationDialogState();
}

class _DeliveryConfirmationDialogState
    extends State<_DeliveryConfirmationDialog> {
  final _statementRef = TextEditingController();
  final _note = TextEditingController();
  final _difference = TextEditingController();

  @override
  void dispose() {
    _statementRef.dispose();
    _note.dispose();
    _difference.dispose();
    super.dispose();
  }

  int? _differenceMinor() {
    final raw = _difference.text.trim().replaceAll(',', '');
    if (raw.isEmpty) return null;
    final value = double.tryParse(raw);
    if (value == null || !value.isFinite) return null;
    return (value * 1000).round();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('تأكيد تسليم ${widget.count} طلب محاسبيًا'),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'تأكيد داخلي محاسبي: استلمتَ كشف شركة التوصيل وراجعته. لا يُغيَّر '
              'أي حالة شحنة أو إرسال، ولا يعني تلقائيًا قبض المبلغ؛ القبض '
              'يُعتمد فقط إن أكّدته صراحةً. الحقول التالية اختيارية ويُسجَّل '
              'مَن أكّد ومتى.',
              style: TextStyle(fontSize: 12.5, color: VColors.muted),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _statementRef,
              maxLength: 80,
              decoration: const InputDecoration(
                labelText: 'مرجع كشف الشركة (اختياري)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              maxLength: 300,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'ملاحظة (اختياري)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _difference,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              decoration: const InputDecoration(
                labelText:
                    'فرق مالي عن الكشف (اختياري، بالدينار؛ قد يكون سالباً)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton.icon(
        onPressed: () => Navigator.pop(context, <String, dynamic>{
          if (_statementRef.text.trim().isNotEmpty)
            'statementRef': _statementRef.text.trim(),
          if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
          if (_differenceMinor() != null) 'differenceMinor': _differenceMinor(),
        }),
        icon: const Icon(Icons.verified, size: 18),
        label: const Text('تأكيد التسليم'),
      ),
    ],
  );
}

/// Web-only, read-only carrier-statement reconciliation over the currently loaded
/// orders. It compares the carrier's own confirmed state against the internal
/// accounting confirmation using ONLY existing fields, and never treats a
/// shipping-status change as settlement or proof of cash.
class _CarrierReconciliationDialog extends StatelessWidget {
  const _CarrierReconciliationDialog({
    required this.rows,
    required this.companyNames,
  });
  final List<Map<String, dynamic>> rows;
  final Map<String, String> companyNames;

  static const _carrierDelivered = {'delivered', 'partiallyDelivered'};

  static bool _carrierSaysDelivered(Map<String, dynamic> o) =>
      _carrierDelivered.contains(o['shippingStatus']?.toString());

  static bool _internallyConfirmed(Map<String, dynamic> o) =>
      (o['internalStatus'] ?? o['status'])?.toString() == 'delivered';

  static double _amount(Map<String, dynamic> o) {
    final a = o['amount'];
    return a is num ? a.toDouble() : 0;
  }

  @override
  Widget build(BuildContext context) {
    final carrier = rows.where(_carrierSaysDelivered).toList();
    final matched = carrier.where(_internallyConfirmed).toList();
    final unmatched = carrier.where((o) => !_internallyConfirmed(o)).toList();
    final needsReview = rows
        .where((o) => o['dispatchState']?.toString() == 'needs_review')
        .toList();
    final due = carrier.fold<double>(0, (acc, o) => acc + _amount(o));
    final confirmedAmount = matched.fold<double>(
      0,
      (acc, o) => acc + _amount(o),
    );
    var differenceTotal = 0.0;
    var differenceKnown = false;
    for (final o in rows) {
      final c = o['internalCompletion'];
      if (c is Map && c['differenceMinor'] is int) {
        differenceTotal += (c['differenceMinor'] as int) / 1000;
        differenceKnown = true;
      }
    }
    return AlertDialog(
      title: const Text('مطابقة كشوف شركة التوصيل'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'مقارنة بين ما أكّدته شركة التوصيل وما تم تأكيده محاسبيًا داخل '
                'Velnix. تغيير حالة الشحنة وحده لا يُعتبر تسوية ولا إثبات قبض؛ '
                'التأكيد المحاسبي إجراء بشري منفصل.',
                style: TextStyle(fontSize: 12.5, color: VColors.muted),
              ),
              const SizedBox(height: 4),
              Text(
                'يشمل ${rows.length} طلباً محمّلاً حالياً حسب الفلاتر المطبّقة.',
                style: const TextStyle(fontSize: 11.5, color: VColors.muted),
              ),
              const SizedBox(height: 14),
              _row(
                'مؤكدة من الشركة (تم التسليم/تسليم جزئي)',
                '${carrier.length}',
              ),
              _row('منها مؤكدة محاسبيًا داخليًا', '${matched.length}'),
              _row(
                'غير مطابقة — بحاجة تأكيد محاسبي',
                '${unmatched.length}',
                strong: unmatched.isNotEmpty,
              ),
              _row(
                'قيد مراجعة الإرسال (نتيجة غير مؤكدة)',
                '${needsReview.length}',
              ),
              const Divider(height: 22),
              _row('إجمالي المستحق حسب الشركة (المبالغ المتاحة)', _money(due)),
              _row('إجمالي المؤكد محاسبيًا', _money(confirmedAmount)),
              _row(
                'مجموع الفروقات المسجلة (تأكيد محاسبي)',
                differenceKnown ? _money(differenceTotal) : '—',
              ),
              const SizedBox(height: 12),
              const Text(
                'المبالغ تظهر فقط لمن لديه صلاحية عرض المبالغ؛ وإن كانت مخفية '
                'تبقى العدّادات صحيحة.',
                style: TextStyle(fontSize: 11, color: VColors.muted),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إغلاق'),
        ),
      ],
    );
  }

  static String _money(double v) {
    final s = v.toStringAsFixed(3);
    return s.endsWith('.000') ? s.substring(0, s.length - 4) : s;
  }

  Widget _row(String label, String value, {bool strong = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
              color: strong ? const Color(0xFFB52B3F) : VColors.ink,
            ),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w900,
            color: strong ? const Color(0xFFB52B3F) : VColors.ink,
          ),
        ),
      ],
    ),
  );
}
