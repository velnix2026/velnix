part of 'live_app.dart';

/// `YYYY-MM-DD HH:mm` in the store's business timezone, or `—`.
String _formatDateTime(dynamic value) {
  final parsed = value is DateTime
      ? value
      : DateTime.tryParse(value?.toString() ?? '');
  if (parsed == null) return '—';
  final d = businessTime(parsed);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

class LiveOrders extends StatefulWidget {
  const LiveOrders({
    super.key,
    required this.policy,
    this.bucket = 'all',
    this.status,
    this.shippingStatus,
    this.dispatch,
    this.deletion,
    this.companyId,
    this.initialFilters = const {},
    this.onFiltersChanged,
    this.autoSearchFocus = false,
    this.onCreated,
    this.sectionMode = false,
    this.sectionTotal,
    this.webBulkUx = kIsWeb,
    this.onMutated,
  });
  final SessionPolicy policy;
  final String bucket;
  final String? status;

  /// A delivery-company state ([ShippingStatus]); never an internal status. The
  /// two filters are independent and may be combined with search and the rest.
  final String? shippingStatus;

  /// Operational dispatch lifecycle within the delivery bucket: 'unshipped',
  /// 'sending', 'review' or 'sent'. Kept separate from [shippingStatus].
  final String? dispatch;

  /// Carrier-deletion monitoring scope ('confirmed' or 'needs_review'). Set only
  /// by the internal section's «المحذوف» control tile; it is orthogonal to the
  /// bucket/status filters and never mixes their vocabulary. Null keeps the
  /// ordinary order list.
  final String? deletion;
  final String? companyId;
  final Map<String, dynamic> initialFilters;
  final ValueChanged<Map<String, dynamic>>? onFiltersChanged;

  /// When true the search field is focused on open, so the phone bar's search
  /// shortcut lands directly in the query box.
  final bool autoSearchFocus;

  /// Called after a NEW order is saved from the orders list. The shell uses it
  /// to land on the dashboard exactly like the dedicated create tab, so every
  /// entry point has one post-create destination.
  final VoidCallback? onCreated;

  /// Web-only section mode (kIsWeb + the dashboard's «جميع طلبات المتجر»
  /// bucket). It reuses this exact list/grid component but adds the compact
  /// counters strip and the group + shipping-status + clear filters on top.
  /// The orders page never sets it, so that page's toolbar and behaviour are
  /// unchanged.
  final bool sectionMode;

  /// Store-wide order total (every status, from the dashboard aggregate the
  /// section already loaded) for the counters strip. Null shows a dash.
  final int? sectionTotal;

  /// Web-only bulk UX. When true a bulk status change uses two steps (choose a
  /// status, then a confirmation dialog that echoes the chosen status and the
  /// order count and offers the optional print step) and a finished bulk
  /// operation refreshes the loaded rows IN PLACE, so the search, the filters,
  /// the loaded pages and the scroll position all survive. Defaults to [kIsWeb];
  /// Android keeps its single-dialog flow and first-page reload unchanged.
  /// Exposed as a constructor flag so the VM tests can cover the web path.
  final bool webBulkUx;

  /// Called after a bulk operation finished so the parent can refresh its own
  /// counters (the store-wide section grid re-reads `dashboardStats`), while this
  /// list refreshes its rows IN PLACE — so the filters, search, loaded pages and
  /// scroll position all survive. Null when the list is not mounted inside a
  /// counters strip (the orders page, Android cards).
  final VoidCallback? onMutated;

  @override
  State<LiveOrders> createState() => _LiveOrdersState();
}

class _LiveOrdersState extends State<LiveOrders> {
  final gateway = VelnixGateway.instance;
  final search = TextEditingController();
  final searchFocus = FocusNode();
  // Scrolls only the results list, so the pinned header stays put.
  final _listController = ScrollController();
  List<Map<String, dynamic>> rows = [];
  Map<String, dynamic> filters = {};
  String sort = 'desc';
  String? after, status, shippingStatus;
  // Active operational dispatch group (idle/sending/sent/review), if any.
  String? _dispatch;
  // Active carrier-deletion monitoring scope (confirmed/needs_review), if any.
  String? _deletion;
  // Cursor for search pagination (keyword search), separate from list `after`.
  String? searchCursor;
  late String bucket;
  bool busy = false, more = true, limited = false;
  String? error;
  int generation = 0;
  String appliedQuery = '';

  // ---- Multi-selection (Phase 2) ----
  bool selectionMode = false;
  // Selected order ids (stable identifiers), never positional indices.
  final Set<String> selected = {};
  bool bulkBusy = false;
  // Hard cap on how many results "select all matching" may select. Bulk calls
  // are chunked to the server's per-call limit (50); dispatch is chunked to its
  // own smaller limit (10) with an explicit warning in the confirm dialog.
  static const int _maxSelectable = 200;
  static const int _bulkChunk = 50;
  static const int _dispatchChunk = 10;

  // ---- Web-only Data Grid state (see live_orders_web.dart, kIsWeb only) ----
  // Header-click sorting of the loaded rows; a null key keeps the server's
  // createdAt order. `_webCompanyNames`/`_webStoreName` are display lookups
  // fetched once for the grid header/cells and never mutate order data.
  String? webSortKey;
  bool webSortAsc = true;
  String? webStoreName;
  bool webMetaLoaded = false;
  Map<String, String> webCompanyNames = const {};
  // Display-only lookups for the always-visible filter bar: the employees the
  // caller may filter by (المنشئ) and the electronic pages that are the order
  // source (مصدر الطلب). Both are read once and never mutate order data.
  Map<String, String> webCreators = const {};
  Map<String, String> webPages = const {};
  // The free-text boxes of the always-visible web filter bar (المنطقة، الهاتف،
  // الباركود، المنتج، الملاحظات، المبلغ من/إلى). Kept as controllers so typing
  // survives rebuilds and can be cleared together by «مسح الفلاتر». The bar no
  // longer hides any of them behind a «المزيد من الفلاتر» button.
  final webArea = TextEditingController();
  final webPhone = TextEditingController();
  final webBarcode = TextEditingController();
  final webProduct = TextEditingController();
  final webNote = TextEditingController();
  final webAmountMin = TextEditingController();
  final webAmountMax = TextEditingController();
  final webScroll = ScrollController();
  // Desktop web loads a wider first page; Android keeps its 30-row default.
  static const int webPageSize = 50;
  // Row currently under the mouse (hover highlight), or null.
  int? webHover;

  // ---- Web-only barcode-scan state (driven by live_orders_web.dart) ----
  // «مسح متتالي»: when ON, each finished scan ADDS its matches to the current
  // results (de-duplicated) and selects them, so a run of scanned orders is
  // ready for a bulk action. Default OFF keeps the normal replace semantics.
  // Android never sets or reads these; its search field is untouched.
  bool webScanBulk = false;
  // Transient feedback shown under the search box after a scan (added count /
  // not-found / bulk hint). Informational only — it never blocks the next scan.
  String? webScanStatus;
  // Scanner keystroke burst detection. A HID scanner types the code far faster
  // than a human, so a run of near-instant keystrokes followed by a short pause
  // is a completed code. Manual typing (slower gaps) keeps the ordinary
  // debounce, and that same debounce is the fallback if a scanner is slow.
  Timer? _scanSettle;
  int _scanLastMs = 0;
  int _scanRun = 0;
  String _scanLastCode = '';
  static const int _scanFastMs = 45; // inter-key gap that still counts as scan
  static const int _scanSettleMs = 70; // quiet time that ends a code
  static const int _scanMinChars = 3;

  /// True while a scan burst is being typed (arms the Tab terminator).
  bool get webScanArmed => _scanRun >= _scanMinChars;

  /// Single bridge for the web-only grid (live_orders_web.dart, same library)
  /// to mutate this state: a sibling declaration cannot call the protected
  /// [State.setState] directly.
  void webSetState(VoidCallback fn) => setState(fn);

  /// Applies a single top-toolbar filter (company/city/...) from the web grid.
  /// `null`/`all`/empty removes the key; every change re-runs the query.
  void webSetFilter(String key, String? value) {
    setState(() {
      final next = {...filters};
      if (value == null || value.isEmpty || value == 'all') {
        next.remove(key);
      } else {
        next[key] = value;
      }
      filters = next;
      webTextController(key)?.text = next[key]?.toString() ?? '';
    });
    load(reset: true);
  }

  /// The controller that backs a free-text filter box, or null for the dropdown
  /// facets (company/city/source/creator/status) which have no text box.
  TextEditingController? webTextController(String key) => switch (key) {
    'area' => webArea,
    'phone' => webPhone,
    'barcode' => webBarcode,
    'product' => webProduct,
    'note' => webNote,
    'amountMin' => webAmountMin,
    'amountMax' => webAmountMax,
    _ => null,
  };

  /// Applies one free-text filter box (server does a partial/substring match for
  /// area/phone/barcode/product/note; amount boxes are a numeric range). An
  /// empty value removes the key so a box can never pin an empty condition.
  void webSetText(String key, String value) {
    final text = value.trim();
    if ((filters[key]?.toString() ?? '') == text) return;
    setState(() {
      final next = {...filters};
      if (text.isEmpty) {
        next.remove(key);
      } else {
        next[key] = text;
      }
      filters = next;
    });
    load(reset: true);
  }

  /// Web «حالة الإرسال» dropdown: the operational dispatch group, mirrored into
  /// [filters] under the existing server contract and into [_dispatch] so the
  /// Android chips/count stay consistent if the same state is reused.
  void webSetDispatch(String? value) {
    final group = (value == null || value == 'all') ? null : value;
    setState(() {
      _dispatch = group;
      final next = {...filters}..remove('dispatch');
      if (group != null) next['dispatch'] = group;
      filters = next;
    });
    load(reset: true);
  }

  /// Sets the internal-status filter (web grid "الحالة" dropdown).
  void webSetStatus(String? value) {
    setState(() => status = (value == null || value == 'all') ? null : value);
    load(reset: true);
  }

  /// Web section "المجموعة" dropdown: switches between the store-wide book, the
  /// internal (not-yet-accepted) queue and the accepted delivery queue. Mirrors
  /// the orders form: an internal status is meaningless on the carrier facet and
  /// vice versa, so switching scope clears the other vocabulary rather than
  /// mixing the two in one query.
  void webSetBucket(String? value) {
    final next = (value == null || value.isEmpty) ? 'all' : value;
    setState(() {
      bucket = next;
      if (bucket == 'delivery') {
        status = null;
      } else {
        shippingStatus = null;
        _dispatch = null;
        if (filters.containsKey('dispatch')) {
          filters = {...filters}..remove('dispatch');
        }
      }
    });
    load(reset: true);
  }

  /// Web section "حالة الشحنة" dropdown: the delivery-company vocabulary, kept
  /// fully independent of the internal order status.
  void webSetShippingStatus(String? value) {
    setState(
      () => shippingStatus = (value == null || value == 'all') ? null : value,
    );
    load(reset: true);
  }

  /// Web "مسح الفلاتر": returns to the default store-wide list — group,
  /// internal status, shipping status, company, governorate, area, period,
  /// dispatch, source, creator and the search box are all cleared in one action.
  ///
  /// It never removes the list's own identity: a company-scoped list keeps its
  /// fixed [companyId], and the carrier-deletion control list keeps its
  /// [deletion] scope, so clearing can only ever widen within what the server
  /// already permits for the signed-in employee.
  void webClearFilters() {
    setState(() {
      bucket = 'all';
      status = null;
      shippingStatus = null;
      _dispatch = null;
      filters = {};
      sort = 'desc';
      appliedQuery = '';
      search.clear();
      webArea.clear();
      webPhone.clear();
      webBarcode.clear();
      webProduct.clear();
      webNote.clear();
      webAmountMin.clear();
      webAmountMax.clear();
      webScanStatus = null;
      _scanSettle?.cancel();
      _scanLastCode = '';
      _scanRun = 0;
      _scanLastMs = 0;
    });
    load(reset: true);
  }

  /// Web-only: the barcode scanner finished reading [code] in the global search
  /// box, so the search runs immediately — no Enter and no «بحث» tap.
  ///
  /// Single mode replaces the list with the code's match, identical to a typed
  /// search, so the exact same permissions/filters the page already applies
  /// decide what is visible. Bulk mode («مسح متتالي») instead ADDS the code's
  /// matches to the current results without duplicates and selects them, ready
  /// for a bulk action. Neither path widens access: both go through the same
  /// `searchOrders` the page always uses.
  Future<void> webRunScan(String code) async {
    final needle = normalizeScannedCode(code);
    if (needle.length < 2) return;
    if (!webScanBulk) {
      if (search.text != needle) setState(() => search.text = needle);
      setState(() => webScanStatus = null);
      await load(reset: true);
      if (!mounted) return;
      setState(() {
        webScanStatus = rows.isEmpty
            ? 'لم يتم العثور على طلب مطابق للباركود «$needle». '
                  'تأكد منه أو من صلاحيتك، ثم امسح التالي.'
            : null;
      });
      return;
    }
    List<Map<String, dynamic>> found;
    try {
      final result = await gateway.searchOrders(
        needle,
        status: status,
        shippingStatus: shippingStatus,
        bucket: bucket,
        companyId: widget.companyId,
        filters: filters,
        deletion: _deletion,
        pageSize: 20,
        cursor: null,
      );
      found = gateway.listResult(result);
    } catch (e) {
      if (mounted) {
        setState(() => webScanStatus = 'تعذر البحث عن «$needle»: $e');
      }
      return;
    }
    if (!mounted) return;
    final scanned = <Map<String, dynamic>>[
      for (final o in found)
        if (o['id'] != null) o,
    ];
    if (scanned.isEmpty) {
      setState(() {
        webScanStatus =
            'لم يتم العثور على طلب مطابق للباركود «$needle». '
            'امسح التالي.';
      });
      return;
    }
    setState(() {
      final freshById = {for (final o in scanned) o['id'].toString(): o};
      final added = <Map<String, dynamic>>[
        for (final o in scanned)
          if (!rows.any((r) => r['id'].toString() == o['id'].toString())) o,
      ];
      // Never duplicate: an already-present order keeps its position but takes
      // the freshly fetched data; a newly scanned order is inserted at the top.
      rows = [
        ...added.reversed,
        for (final o in rows) freshById[o['id'].toString()] ?? o,
      ];
      selectionMode = true;
      for (final o in scanned) {
        selected.add(o['id'].toString());
      }
      webScanStatus = added.isEmpty
          ? 'الباركود «$needle» مُضاف مسبقاً بلا تكرار. امسح التالي.'
          : 'أُضيف ${added.length} طلب بالمسح — جاهز للمسح التالي.';
    });
    if (webScroll.hasClients) webScroll.jumpTo(0);
  }

  /// Web-only: feeds one keystroke (the search field's `onChanged`) to the scan
  /// detector, in addition to the ordinary manual debounce. It never triggers a
  /// search on its own — only a completed code does.
  void webScanKeystroke(String value) {
    _onQueryChanged(value);
    final now = DateTime.now().millisecondsSinceEpoch;
    final gap = _scanLastMs == 0 ? 1 << 30 : now - _scanLastMs;
    _scanLastMs = now;
    if (gap <= _scanFastMs) {
      _scanRun++;
    } else {
      // A human-speed gap starts a fresh run and clears the last-code guard.
      _scanRun = 1;
      _scanLastCode = '';
    }
    _scanSettle?.cancel();
    if (_scanRun >= _scanMinChars) {
      _scanSettle = Timer(
        const Duration(milliseconds: _scanSettleMs),
        webScanComplete,
      );
    }
  }

  /// Web-only: a scan is complete (quiet settle, Enter or Tab). Runs the search
  /// once for the whole code, then empties the box and keeps the focus so the
  /// NEXT scan types into a clean field with no click at all.
  void webScanComplete() {
    _scanSettle?.cancel();
    // A fast burst (>= _scanMinChars keys) is a scanner; a lone Enter after slow
    // typing is a manual search and must keep the operator's text untouched.
    final wasScan = webScanArmed;
    final code = normalizeScannedCode(search.text);
    if (code.length < 2) return;
    if (code == _scanLastCode) return; // collapse the Enter/settle pair
    _scanLastCode = code;
    _scanRun = 0; // the run is over: stop treating a later Tab as a terminator
    _debounce?.cancel(); // stop the manual debounce re-querying mid-scan
    webRunScan(code); // snapshots the query synchronously, before any await
    if (!wasScan) return;
    // After a real scan, empty the box so the NEXT scan types into a clean field
    // instead of appending to this code. The results are already loaded and stay.
    // The focus itself is retained by the field's no-op onEditingComplete, so a
    // run of consecutive scans needs zero extra presses.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (search.text.isNotEmpty) search.clear();
    });
  }

  /// Web-only: toggles «مسح متتالي». When enabled the search box takes focus so
  /// a scanner types straight into it.
  void webToggleScanBulk(bool on) {
    setState(() {
      webScanBulk = on;
      _scanLastCode = '';
      _scanRun = 0;
      _scanLastMs = 0;
      webScanStatus = on
          ? 'وضع المسح المتتالي مُفعّل — امسح الطلبات بالتتابع؛ '
                'تُضاف نتائجها وتُحدَّد تلقائياً.'
          : null;
    });
    if (on) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) searchFocus.requestFocus();
      });
    }
  }

  /// Refreshes the already-loaded rows IN PLACE, so returning from an order's
  /// details never resets the filters, the search, the sort, the loaded pages or
  /// the scroll position. Re-fetches the visible ids (chunked to the server's
  /// 60-id limit) and swaps each row's data, keeping the row order and count.
  ///
  /// When [dropBucketMismatch] is true (bulk dispatch), a row whose fresh data
  /// no longer matches this list's bucket is removed: an order the carrier just
  /// confirmed leaves the internal list and joins the delivery list, exactly as
  /// the server-side filter would place it. The store-wide (`all`) list keeps
  /// every row, so an accepted order never disappears from the grand total.
  Future<void> webRefreshPreservingView({
    bool dropBucketMismatch = false,
  }) async {
    if (rows.isEmpty) {
      load(reset: true);
      return;
    }
    final ids = rows.map((o) => o['id'].toString()).toList();
    final freshById = <String, Map<String, dynamic>>{};
    try {
      for (var i = 0; i < ids.length; i += 60) {
        final chunk = ids.sublist(i, (i + 60).clamp(0, ids.length));
        final items = await gateway.ordersByIds(chunk);
        for (final o in items) {
          freshById[o['id'].toString()] = o;
        }
      }
    } catch (_) {
      // A failed soft refresh must never disturb the preserved view.
      return;
    }
    if (!mounted) return;
    setState(() {
      var next = [for (final o in rows) freshById[o['id'].toString()] ?? o];
      if (dropBucketMismatch) {
        // An order that stopped matching the open card/list must leave it — this
        // is what keeps each order in EXACTLY ONE status card and moves it
        // immediately after a change. Mirrors the server's in-memory filter for
        // every dimension a card/list exposes.
        next = next.where(_matchesCurrentView).toList();
      }
      rows = next;
    });
  }

  /// Whether [o] still belongs to the open view: the acceptance bucket plus the
  /// status / carrier-state / dispatch-group / company / carrier-deletion
  /// filters. Mirrors the server's `matchingFilters` for the fields a card or
  /// list exposes, so movement between cards is exact and an order never lingers
  /// in a card it no longer matches. Advanced free-text filters cannot change
  /// because of an operation, so a row that already matched keeps matching.
  bool _matchesCurrentView(Map<String, dynamic> o) {
    // `dispatchState == 'sent'` is the client-visible proof of a confirmed
    // acceptance (the server keeps `deliveryAccepted` private).
    final sent = o['dispatchState'] == 'sent';
    if (bucket == 'delivery' && !sent) return false;
    if (bucket == 'internal' && sent) return false;
    if (status != null && o['status'] != status) return false;
    if (shippingStatus != null && o['shippingStatus'] != shippingStatus) {
      return false;
    }
    if (_dispatch != null) {
      const groups = {
        'idle': ['idle'],
        'sending': ['sending'],
        'sent': ['sent'],
        'review': ['needs_review'],
      };
      final allowed = groups[_dispatch] ?? const <String>[];
      if (!allowed.contains(o['dispatchState'] ?? 'idle')) return false;
    }
    final companyFilter = filters['companyId'];
    if (companyFilter != null && o['companyId'] != companyFilter) return false;
    if (_deletion != null) {
      final state = (o['carrierDeletion'] as Map?)?['state'];
      if (_deletion == 'any') {
        if (!const ['confirmed', 'needs_review'].contains(state)) return false;
      } else if (state != _deletion) {
        return false;
      }
    }
    return true;
  }

  /// Sets the period filter from inclusive local days, converted to the store's
  /// UTC+03:00 exclusive-next-day boundaries (same contract as OrderFilters).
  void webSetPeriod(DateTime? from, DateTime? to) {
    DateTime boundary(DateTime d) =>
        DateTime.utc(d.year, d.month, d.day).subtract(const Duration(hours: 3));
    setState(() {
      final next = {...filters}
        ..remove('from')
        ..remove('to');
      if (from != null && to != null) {
        next['from'] = boundary(from).toIso8601String();
        next['to'] = boundary(
          to.add(const Duration(days: 1)),
        ).toIso8601String();
      }
      filters = next;
    });
    load(reset: true);
  }

  /// Sets the carrier send-date filter («تاريخ الإرسال»), same UTC+03:00
  /// exclusive-next-day boundary contract as [webSetPeriod].
  void webSetSentPeriod(DateTime? from, DateTime? to) {
    DateTime boundary(DateTime d) =>
        DateTime.utc(d.year, d.month, d.day).subtract(const Duration(hours: 3));
    setState(() {
      final next = {...filters}
        ..remove('sentFrom')
        ..remove('sentTo');
      if (from != null && to != null) {
        next['sentFrom'] = boundary(from).toIso8601String();
        next['sentTo'] = boundary(
          to.add(const Duration(days: 1)),
        ).toIso8601String();
      }
      filters = next;
    });
    load(reset: true);
  }

  /// Loads the display-only lookups the web grid header/cells need: the store
  /// (organization) name and the delivery-company id→name map. Read once; a
  /// failure just leaves the grid showing em dashes, never blocking the list.
  Future<void> _loadWebMeta() async {
    String? storeName;
    var companyNames = const <String, String>{};
    var creators = const <String, String>{};
    var pages = const <String, String>{};
    try {
      final settings = await gateway.call('getSettings');
      final name = settings['organizationName']?.toString();
      if (name != null && name.trim().isNotEmpty) storeName = name.trim();
    } catch (_) {}
    try {
      final companies = await gateway.companies();
      companyNames = {
        for (final c in companies)
          if (c['id'] != null) c['id'].toString(): (c['name'] ?? '').toString(),
      };
    } catch (_) {}
    try {
      final items = await gateway.directoryItems('listOrderCreators');
      creators = {
        for (final c in items)
          if (c['id'] != null) c['id'].toString(): (c['name'] ?? '').toString(),
      };
    } catch (_) {}
    try {
      final allowed = await gateway.allowedPages();
      pages = {
        for (final p in ((allowed['items'] as List?) ?? const []))
          if (p is Map && p['id'] != null)
            p['id'].toString(): (p['name'] ?? '').toString(),
      };
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      webStoreName = storeName;
      webCompanyNames = companyNames;
      webCreators = creators;
      webPages = pages;
      webMetaLoaded = true;
    });
  }

  void _enterSelection(String id) {
    setState(() {
      selectionMode = true;
      selected.add(id);
    });
  }

  void _toggle(String id) {
    setState(() {
      if (selected.contains(id)) {
        selected.remove(id);
        if (selected.isEmpty) selectionMode = false;
      } else {
        selected.add(id);
      }
    });
  }

  void _exitSelection() {
    setState(() {
      selectionMode = false;
      selected.clear();
    });
  }

  void _selectAllVisible() {
    setState(() {
      selectionMode = true;
      selected.addAll(rows.map((o) => o['id'].toString()));
    });
  }

  /// Server-scoped "select all matching": fetches every visible id for the
  /// current search/filters in bounded pages, so the user selects the whole
  /// result set (up to a safe cap) rather than only the loaded page.
  Future<void> _selectAllMatching() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تحديد جميع النتائج المطابقة'),
        content: const Text(
          'سيتم تحديد كل الطلبات المطابقة للبحث والفلاتر الحالية (حتى $_maxSelectable طلب). '
          'إن تجاوزت النتائج هذا الحد فحدّد الفلاتر أو اطبع على دفعات. طلباتك المخفية لا تُحدَّد.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تحديد الكل'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => bulkBusy = true);
    try {
      final ids = <String>[];
      String? listCursor;
      String? searchPageCursor;
      final query = appliedQuery;
      final isSearch = query.length >= 2;
      // Walk every page (search cursor or list cursor) up to a hard cap so the
      // selection matches the whole result set, not just the loaded page.
      for (var i = 0; i < 20 && ids.length < _maxSelectable; i++) {
        final result = isSearch
            ? await gateway.searchOrders(
                query,
                status: status,
                shippingStatus: shippingStatus,
                bucket: bucket,
                companyId: widget.companyId,
                filters: filters,
                deletion: _deletion,
                pageSize: 50,
                cursor: searchPageCursor,
              )
            : await gateway.orders(
                afterId: listCursor,
                pageSize: 50,
                sort: sort,
                status: status,
                shippingStatus: shippingStatus,
                bucket: bucket,
                companyId: widget.companyId,
                filters: filters,
                deletion: _deletion,
                fresh: true,
              );
        final list = gateway.listResult(result);
        ids.addAll(list.map((o) => o['id'].toString()));
        if (isSearch) {
          searchPageCursor = result['nextCursor'] as String?;
          if (searchPageCursor == null) break;
        } else {
          listCursor = result['nextAfterId'] as String?;
          if (listCursor == null) break;
        }
      }
      if (mounted) {
        setState(() {
          selectionMode = true;
          selected
            ..clear()
            ..addAll(ids.take(_maxSelectable));
        });
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => bulkBusy = false);
    }
  }

  /// Debounce so typing settles before a query is issued, while the submit
  /// action and the magnifier still fire immediately. Without this the field
  /// only ran on an explicit Enter/search tap, so on phones the list appeared
  /// to ignore the query entirely.
  static const searchDebounce = Duration(milliseconds: 320);
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    filters = Map.of(widget.initialFilters);
    for (final key in const [
      'area',
      'phone',
      'barcode',
      'product',
      'note',
      'amountMin',
      'amountMax',
    ]) {
      final value = filters[key]?.toString() ?? '';
      if (value.isNotEmpty) webTextController(key)?.text = value;
    }
    status = widget.status;
    shippingStatus = widget.shippingStatus;
    // The operational lifecycle is carried by the existing server `dispatch`
    // filter group so no new query contract is introduced. Mapping the tile key
    // to the group: unshipped -> idle, review -> review, others pass through.
    if (widget.dispatch != null) {
      final group = widget.dispatch == 'unshipped' ? 'idle' : widget.dispatch!;
      filters = {...filters, 'dispatch': group};
      _dispatch = group;
    } else {
      _dispatch = filters['dispatch'] as String?;
    }
    _deletion = widget.deletion;
    bucket = widget.bucket;
    load(reset: true);
    if (kIsWeb) _loadWebMeta();
    // Real-time: a server order change re-reads the visible rows in place, so the
    // search, filters, loaded pages, scroll and selection survive; only orders
    // that no longer match the current bucket are dropped.
    SyncService.instance.orders.addListener(_onRemoteOrders);
    if (widget.autoSearchFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) searchFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    SyncService.instance.orders.removeListener(_onRemoteOrders);
    _debounce?.cancel();
    _scanSettle?.cancel();
    search.dispose();
    searchFocus.dispose();
    _listController.dispose();
    webScroll.dispose();
    webArea.dispose();
    webPhone.dispose();
    webBarcode.dispose();
    webProduct.dispose();
    webNote.dispose();
    webAmountMin.dispose();
    webAmountMax.dispose();
    super.dispose();
  }

  /// A server-reported order change. The web list re-reads the loaded rows in
  /// place (view preserved); Android reloads the first page. Skipped while a
  /// bulk operation is running so a refresh can never race the operation.
  void _onRemoteOrders() {
    if (!mounted || bulkBusy) return;
    if (widget.webBulkUx) {
      webRefreshPreservingView(dropBucketMismatch: true);
    } else {
      load(reset: true, fresh: true);
    }
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    // Clearing the box restores the plain list immediately.
    if (value.trim().isEmpty) {
      if (appliedQuery.isNotEmpty) load(reset: true);
      return;
    }
    _debounce = Timer(searchDebounce, () {
      if (mounted && search.text.trim() != appliedQuery) load(reset: true);
    });
  }

  Future<void> load({bool reset = false, bool fresh = false}) async {
    if (busy && !reset) return;
    final current = ++generation;
    setState(() {
      busy = true;
      error = null;
      if (reset) {
        appliedQuery = search.text.trim();
        rows = [];
        after = null;
        searchCursor = null;
        more = true;
      }
    });
    // A new search/filter starts the results at the top; "load more" (reset
    // false) keeps the current scroll position.
    if (reset && _listController.hasClients) {
      _listController.jumpTo(0);
    }
    final token = after;
    try {
      final query = appliedQuery;
      if (query.isNotEmpty && query.length < 2) {
        throw VelnixException('اكتب حرفين على الأقل للبحث');
      }
      final isSearch = query.length >= 2;
      final result = isSearch
          ? await gateway.searchOrders(
              query,
              status: status,
              shippingStatus: shippingStatus,
              bucket: bucket,
              companyId: widget.companyId,
              filters: filters,
              deletion: _deletion,
              pageSize: 30,
              cursor: searchCursor,
            )
          : await gateway.orders(
              afterId: token,
              sort: sort,
              status: status,
              shippingStatus: shippingStatus,
              bucket: bucket,
              companyId: widget.companyId,
              filters: filters,
              deletion: _deletion,
              pageSize: kIsWeb ? webPageSize : 30,
              fresh: fresh,
            );
      final list = gateway.listResult(result);
      if (!mounted || generation != current) return;
      setState(() {
        limited = result['limited'] == true;
        rows.addAll(list);
        if (isSearch) {
          searchCursor = result['nextCursor'] as String?;
          more = searchCursor != null;
        } else {
          after = result['nextAfterId'] as String?;
          more = after != null;
        }
        // Keep selection consistent: drop ids that are no longer visible, and
        // never keep duplicates.
        if (reset) {
          final visible = rows.map((o) => o['id'].toString()).toSet();
          final retained = selected.where(visible.contains).toSet();
          selected
            ..clear()
            ..addAll(retained);
          if (selected.isEmpty) selectionMode = false;
        }
      });
    } catch (e) {
      if (mounted && generation == current) {
        setState(() {
          error = '$e';
          if (reset) {
            rows = [];
            after = null;
            searchCursor = null;
            more = false;
          }
        });
      }
    } finally {
      if (mounted && generation == current) setState(() => busy = false);
    }
  }

  int get _activeFilterCount =>
      (bucket != 'all' ? 1 : 0) +
      (status != null ? 1 : 0) +
      (shippingStatus != null ? 1 : 0) +
      (_dispatch != null ? 1 : 0) +
      (filters.isNotEmpty ? 1 : 0) +
      (sort != 'desc' ? 1 : 0);

  void _clearScopeFilter() {
    setState(() {
      bucket = 'all';
      status = null;
      shippingStatus = null;
      _dispatch = null;
      if (filters.containsKey('dispatch')) {
        filters = {...filters}..remove('dispatch');
      }
    });
    load(reset: true);
  }

  /// True when this list is scoped to the carrier vocabulary, so the state
  /// dropdown offers delivery states instead of internal order statuses.
  bool get _shippingScope => bucket == 'delivery';

  /// Arabic title for the current order group. Shared by the web section
  /// header and the applied-filter banner so both always agree.
  String get groupLabel => switch (bucket) {
    'delivery' => 'طلبات شركة التوصيل',
    'internal' => 'الطلبات الداخلية',
    _ => 'جميع طلبات المتجر',
  };

  static String _shippingLabel(String wire) {
    final parsed = ShippingStatus.parse(wire);
    return parsed?.label ?? wire;
  }

  /// Arabic label for a server dispatch-lifecycle group.
  static String _dispatchLabel(String group) =>
      const {
        'idle': 'غير مرسلة (بانتظار الإرسال)',
        'sending': 'جاري الإرسال',
        'sent': 'تم تأكيد الإرسال',
        'review': 'تحتاج مراجعة',
      }[group] ??
      group;

  Widget _appliedFilterBanner() {
    if (bucket == 'all' &&
        status == null &&
        shippingStatus == null &&
        _dispatch == null) {
      return const SizedBox.shrink();
    }
    final parts = <String>[
      if (bucket != 'all')
        bucket == 'delivery' ? 'شركات التوصيل' : 'الطلبات الداخلية',
      if (status != null) statusLabels[status] ?? status!,
      if (shippingStatus != null) _shippingLabel(shippingStatus!),
      if (_dispatch != null) _dispatchLabel(_dispatch!),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Material(
        color: VColors.softBlue,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              const Icon(
                Icons.filter_alt_outlined,
                size: 18,
                color: VColors.brand,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'الفلتر المطبق: ${parts.join(' • ')}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              TextButton.icon(
                onPressed: _clearScopeFilter,
                icon: const Icon(Icons.close, size: 18),
                label: const Text('مسح الفلتر'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _searchField() => TextField(
    controller: search,
    focusNode: searchFocus,
    textInputAction: TextInputAction.search,
    onChanged: _onQueryChanged,
    onSubmitted: (_) {
      _debounce?.cancel();
      load(reset: true);
    },
    decoration: InputDecoration(
      prefixIcon: const Icon(Icons.search),
      labelText: 'بحث في كل الطلبات المسموح لك بها',
      hintText: 'رقم الطلب، رقم الهاتف الكامل أو بداية الاسم',
      suffixIcon: IconButton(
        tooltip: 'تنفيذ البحث',
        onPressed: () {
          _debounce?.cancel();
          load(reset: true);
        },
        icon: const Icon(Icons.search),
      ),
    ),
  );

  /// Carrier-deletion monitoring banner. It carries the accounting warning the
  /// control list requires, states plainly that nothing was deleted from Velnix,
  /// and offers a one-tap switch between the confirmed deletions and the orders
  /// still awaiting verification. It never appears for a normal order list.
  Widget _deletionBanner() {
    const ink = Color(0xFF8A1F2B);
    final confirmed = _deletion == 'confirmed';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: const Color(0xFFFDECEE),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.report_gmailerrorred_outlined, color: ink),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      confirmed
                          ? 'شحنات حُذفت لدى شركة التوصيل — تحتاج مراجعة ومطابقة مع كشف حساب الشركة.'
                          : 'إشارات حذف غير مؤكدة — تحتاج تحققًا قبل اعتبارها محذوفة.',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: ink,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'لا تُحذف هذه الطلبات من Velnix، ولا تتغيّر حالتها أو مبالغها أو تصنيف قبولها؛ العرض رقابي مستقل.',
                style: TextStyle(fontSize: 12, color: VColors.muted),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: busy
                      ? null
                      : () {
                          setState(
                            () => _deletion = confirmed
                                ? 'needs_review'
                                : 'confirmed',
                          );
                          load(reset: true);
                        },
                  icon: Icon(
                    confirmed ? Icons.help_outline : Icons.check_circle_outline,
                    size: 18,
                  ),
                  label: Text(
                    confirmed
                        ? 'عرض الطلبات التي تحتاج تحقق'
                        : 'العودة إلى المحذوف المؤكد',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterControls() => Column(
    children: [
      LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth > 680;
          final a = DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: bucket,
            decoration: const InputDecoration(labelText: 'مجموعة الطلبات'),
            items: const [
              DropdownMenuItem(value: 'all', child: Text('جميع طلبات المتجر')),
              DropdownMenuItem(
                value: 'delivery',
                child: Text('طلبات شركة التوصيل'),
              ),
              DropdownMenuItem(
                value: 'internal',
                child: Text('الطلبات الداخلية'),
              ),
            ],
            onChanged: (v) {
              setState(() {
                bucket = v ?? 'all';
                // An internal status is meaningless on the carrier facet and
                // vice versa; switching scope clears the other filter so the
                // two vocabularies are never mixed in one query.
                if (bucket == 'delivery') {
                  status = null;
                } else {
                  shippingStatus = null;
                  _dispatch = null;
                  if (filters.containsKey('dispatch')) {
                    filters = {...filters}..remove('dispatch');
                  }
                }
              });
              load(reset: true);
            },
          );
          final shipping = _shippingScope;
          final b = DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: (shipping ? shippingStatus : status) ?? 'all',
            decoration: InputDecoration(
              labelText: shipping ? 'حالة الشحنة' : 'حالة الطلب',
            ),
            items: [
              DropdownMenuItem(
                value: 'all',
                child: Text(shipping ? 'جميع حالات الشحنة' : 'جميع الحالات'),
              ),
              if (shipping)
                ...ShippingStatus.values.map(
                  (s) => DropdownMenuItem(value: s.name, child: Text(s.label)),
                )
              else
                ...statusLabels.entries.map(
                  (e) => DropdownMenuItem(value: e.key, child: Text(e.value)),
                ),
            ],
            onChanged: (v) {
              setState(() {
                if (shipping) {
                  shippingStatus = v == 'all' ? null : v;
                } else {
                  status = v == 'all' ? null : v;
                }
              });
              load(reset: true);
            },
          );
          return wide
              ? Row(
                  children: [
                    Expanded(child: a),
                    const SizedBox(width: 12),
                    Expanded(child: b),
                  ],
                )
              : Column(children: [a, const SizedBox(height: 9), b]);
        },
      ),
      const SizedBox(height: 10),
      OrderFilters(
        fixedCompanyId: widget.companyId,
        initialFilters: filters,
        showAmounts: widget.policy.viewAmounts,
        onChanged: (value) {
          filters = value;
          widget.onFiltersChanged?.call(value);
          load(reset: true);
        },
      ),
      DropdownButtonFormField<String>(
        initialValue: sort,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'ترتيب الإنشاء'),
        items: const [
          DropdownMenuItem(value: 'desc', child: Text('الأحدث أولاً')),
          DropdownMenuItem(value: 'asc', child: Text('الأقدم أولاً')),
        ],
        onChanged: search.text.trim().length >= 2
            ? null
            : (value) {
                sort = value ?? 'desc';
                load(reset: true);
              },
      ),
    ],
  );

  Future<void> _openFilters(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        child: _filterControls(),
      ),
    ),
  );

  void _openBarcodeScanner() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => BarcodeScannerScreen(policy: widget.policy),
      ),
    );
  }

  Future<void> _bulkPrint() async {
    if (selected.isEmpty) return;
    await _printOrders(selected.toList());
  }

  /// Fetches the latest authorized printable data for [ids] and opens the batch
  /// print preview (one voucher per order, user chooses portrait/landscape).
  /// Used both by the print action and by the optional print after a status
  /// change. It is independent of any status change: a print failure never
  /// reverses a completed change, and calling it twice for the same ids would
  /// only re-open the preview, never re-run a change.
  ///
  /// On the WEB this hands the job to the standalone Print Manager, which keeps
  /// a durable, resumable queue in its OWN window (single, bulk, post-status and
  /// reprint all funnel through it). Android keeps the in-app preview untouched.
  Future<void> _printOrders(List<String> ids, {String source = 'bulk'}) async {
    if (ids.isEmpty) return;
    if (kIsWeb) {
      await openPrintManager(context, orderIds: ids, source: source);
      return;
    }
    // Large selections are printed in explicit chunks with a warning, never
    // silently truncated.
    final chunks = <List<String>>[];
    const printChunk = 100;
    for (var i = 0; i < ids.length; i += printChunk) {
      chunks.add(
        ids.sublist(
          i,
          (i + printChunk) > ids.length ? ids.length : i + printChunk,
        ),
      );
    }
    if (bulkBusy) return;
    if (chunks.length > 1) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('طباعة ${ids.length} طلباً'),
          content: Text(
            'سيتم توليد ${chunks.length} ملفات PDF (بحد أقصى $printChunk بوليصات لكل ملف) '
            'لعرضها/طباعتها بالتتابع. لا تُسقَط أي بوليصات.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('متابعة'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => bulkBusy = true);
    var missing = 0;
    try {
      for (final chunk in chunks) {
        final orders = <Map<String, dynamic>>[];
        for (var i = 0; i < chunk.length; i += 60) {
          orders.addAll(
            await gateway.ordersByIds(
              chunk.sublist(i, (i + 60) > chunk.length ? chunk.length : i + 60),
            ),
          );
        }
        missing += chunk.length - orders.length;
        if (orders.isEmpty) continue;
        final merged = await decorateOrdersForPrint(orders);
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) =>
                BulkPrintScreen(orders: merged, printedBy: widget.policy.name),
          ),
        );
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => bulkBusy = false);
    }
    if (mounted && missing > 0) {
      showSuccess(context, 'تم استثناء $missing طلباً لا تملك صلاحية عرضها.');
    }
  }

  void _showBulkResultsDialog(
    String title,
    int ok,
    int unchanged,
    int uncertain,
    Object failed,
    List<Map<String, dynamic>> results, {
    List<String> unknownIds = const [],
    List<String> notStarted = const [],
    String? transportError,
  }) {
    final interrupted =
        transportError != null ||
        unknownIds.isNotEmpty ||
        notStarted.isNotEmpty;
    final summary = <String>[
      'تم التغيير: ${ok - unchanged}',
      if (unchanged > 0) 'بلا تغيير (نفس الحالة): $unchanged',
      if (uncertain > 0) 'غير مؤكد: $uncertain',
      'فشل: $failed',
      if (unknownIds.isNotEmpty)
        'غير مؤكد (لم تصل النتيجة): ${unknownIds.length}',
      if (notStarted.isNotEmpty) 'لم يبدأ: ${notStarted.length}',
    ].join(' • ');
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(summary),
                if (interrupted) ...[
                  const SizedBox(height: 8),
                  Text(
                    'توقف التنفيذ قبل إتمام كل الدفعات؛ النتائج أعلاه تخص ما نُفّذ فعلاً. '
                    'الطلبات التي أُرسلت ولم تصل نتيجتها «غير مؤكدة» وتحتاج تحققًا يدويًا، '
                    'ولم تُعد المحاولة تلقائيًا لتجنّب تكرار غير مقصود.',
                    style: const TextStyle(fontSize: 12, color: VColors.danger),
                  ),
                ],
                const SizedBox(height: 8),
                for (final r in results.where((r) => r['ok'] != true))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• ${r['id']}: ${_bulkReason(r)}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                if (unknownIds.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'غير مؤكد (لم تصل النتيجة): ${unknownIds.join(', ')}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                if (notStarted.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'لم يبدأ: ${notStarted.join(', ')}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('تم'),
          ),
        ],
      ),
    );
  }

  String _bulkReason(Map<String, dynamic> r) {
    final code = r['code']?.toString() ?? '';
    return switch (code) {
      'permission-denied' => 'لا تملك صلاحية',
      'failed-precondition' => r['message']?.toString() ?? 'غير مسموح',
      'not-found' => 'غير موجود',
      _ => r['message']?.toString() ?? code,
    };
  }

  /// Runs a bulk call in chunks of [_bulkChunk] and merges per-order results so
  /// a selection larger than the server's per-call limit is processed fully and
  /// reported accurately (partial success is never presented as full success).
  ///
  /// Classification on any interruption:
  ///   - completed chunks keep their exact per-order results;
  ///   - the chunk that was actually sent when the call failed is UNKNOWN (its
  ///     outcome was never received), never "not started" and never failed;
  ///   - chunks that were never dispatched are "not started".
  /// No chunk is retried here (a retry could duplicate an uncertain effect) and
  /// the server's own uncertain outcomes stay uncertain. Every requested order
  /// is reported exactly once.
  ///
  /// When [dispatchReport] is true (web dispatch) a progress window shows the
  /// running totals and the serial currently in flight, and the final result is
  /// a per-order report (a confirmed success, a definite failure, or a result
  /// that still needs review) instead of the generic summary.
  ///
  /// Returns the merged per-order result rows ({id, ok, ...}) so the caller can
  /// act on exactly the orders the server confirmed (for an optional follow-up
  /// such as printing), or null when the call was a no-op (busy/empty).
  Future<List<Map<String, dynamic>>?> _runBulkChunked(
    List<String> ids,
    Future<Map<String, dynamic>> Function(List<String> chunk) call, {
    int chunkSize = _bulkChunk,
    bool dispatchReport = false,
    void Function(String id)? onOpenOrder,
    Future<Map<String, dynamic>> Function(List<String> ids)? onVerifyUncertain,
    List<String> operationIds = const [],
  }) async {
    if (bulkBusy || ids.isEmpty) return null;
    setState(() => bulkBusy = true);
    final byId = {for (final o in rows) o['id'].toString(): o};
    final companyNames = widget.webBulkUx
        ? webCompanyNames
        : const <String, String>{};
    final progress = ValueNotifier<BulkDispatchProgress>(
      BulkDispatchProgress(total: ids.length),
    );
    Future<void>? progressDialog;
    if (dispatchReport && mounted) {
      progressDialog = showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _BulkDispatchProgressDialog(progress: progress),
      );
    }
    final merged = <String, dynamic>{'results': <dynamic>[]};
    var succeeded = 0, failed = 0, uncertain = 0, unchanged = 0;
    // Number of orders in fully-completed chunks (their results were received).
    var completed = 0;
    // Number of orders in the chunk that was SENT but whose result was lost.
    var unknown = 0;
    String? transportError;
    try {
      for (var i = 0; i < ids.length; i += chunkSize) {
        final chunk = ids.sublist(
          i,
          (i + chunkSize) > ids.length ? ids.length : i + chunkSize,
        );
        // Mark the chunk in flight BEFORE awaiting: if await throws, these
        // orders were dispatched and their outcome is unknown, not unstarted.
        unknown = chunk.length;
        if (dispatchReport) {
          progress.value = progress.value.copyWith(
            processed: completed,
            currentSerial: _dispatchSerial(byId, chunk.first),
          );
        }
        final result = await call(chunk);
        // Success: the chunk is now completed, not in-flight.
        completed += chunk.length;
        unknown = 0;
        (merged['results'] as List).addAll(result['results'] as List? ?? []);
        succeeded += (result['succeeded'] as num?)?.toInt() ?? 0;
        failed += (result['failed'] as num?)?.toInt() ?? 0;
        uncertain += (result['uncertain'] as num?)?.toInt() ?? 0;
        unchanged += (result['unchanged'] as num?)?.toInt() ?? 0;
        if (dispatchReport) {
          progress.value = progress.value.copyWith(
            processed: completed,
            accepted: succeeded,
            failed: failed,
            needsReview: uncertain,
          );
        }
      }
    } catch (e) {
      // Keep every completed chunk's outcome. The in-flight chunk stays unknown
      // (never failed, never not-started). Do not retry.
      transportError = '$e';
    }
    // Disjoint, exhaustive partition of ids: completed | unknown | not started.
    // Each requested order is counted in exactly one bucket, never twice.
    final unknownIds = ids.sublist(completed, completed + unknown);
    final notStarted = ids.sublist(completed + unknown);
    merged['succeeded'] = succeeded;
    merged['failed'] = failed;
    merged['uncertain'] = uncertain;
    merged['unchanged'] = unchanged;
    final results = (merged['results'] as List)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
    if (dispatchReport) {
      progress.value = progress.value.copyWith(
        processed: completed,
        accepted: succeeded,
        failed: failed,
        needsReview: uncertain,
        finished: true,
      );
      // Close the progress window deterministically (its route is already on
      // the stack) before showing the result, so no spinner keeps animating.
      if (progressDialog != null && mounted) {
        final nav = Navigator.of(context, rootNavigator: true);
        if (nav.canPop()) nav.pop();
        await progressDialog;
      }
    }
    if (!mounted) return results;
    // Build the dispatch report (if any) BEFORE the refresh, but show it only
    // AFTER the view is refreshed and `bulkBusy` is cleared — so the ops-bar
    // spinner stops the moment the run ends and the report is a clean result
    // window, never a spinner that keeps animating behind it.
    BulkDispatchReport? report;
    BulkDispatchReport buildReport() {
      final latest = {for (final o in rows) o['id'].toString(): o};
      final reportRows = <BulkDispatchReportRow>[];
      final seen = <String>{};
      for (final r in results) {
        final id = r['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        seen.add(id);
        reportRows.add(bulkDispatchRows([r], latest, companyNames).first);
      }
      for (final id in unknownIds) {
        if (!seen.add(id)) continue;
        final order = latest[id];
        final state = order?['dispatchState']?.toString();
        final outcome = state == 'sent'
            ? BulkDispatchOutcome.success
            : state == 'needs_review'
            ? BulkDispatchOutcome.needsReview
            : BulkDispatchOutcome.unknown;
        reportRows.add(
          BulkDispatchReportRow(
            orderId: id,
            orderNumber: _dispatchSerial(latest, id),
            company: _dispatchCompanyLabel(latest, id, companyNames),
            outcome: outcome,
            reason: outcome == BulkDispatchOutcome.success
                ? bulkDispatchSuccessReason({
                    'clickAcceptanceState': order?['clickAcceptanceState'],
                  })
                : outcome == BulkDispatchOutcome.needsReview
                ? (order?['syncError']?.toString().trim().isNotEmpty == true
                      ? order!['syncError'].toString()
                      : 'تحتاج مراجعة يدوية قبل أي إعادة إرسال')
                : 'لم تصل نتيجة الإرسال — تحتاج تحققًا '
                      '(مرجع: ${_dispatchSerial(latest, id)})',
          ),
        );
      }
      for (final id in notStarted) {
        if (!seen.add(id)) continue;
        reportRows.add(
          BulkDispatchReportRow(
            orderId: id,
            orderNumber: _dispatchSerial(latest, id),
            company: _dispatchCompanyLabel(latest, id, companyNames),
            outcome: BulkDispatchOutcome.failed,
            reason: 'لم تُرسل (لم تبدأ العملية — لن يُعاد إرسالها تلقائيًا)',
          ),
        );
      }
      // Every requested order appears exactly once, even without a durable row.
      for (final id in ids) {
        if (!seen.add(id)) continue;
        reportRows.add(
          BulkDispatchReportRow(
            orderId: id,
            orderNumber: _dispatchSerial(latest, id),
            company: _dispatchCompanyLabel(latest, id, companyNames),
            outcome: BulkDispatchOutcome.unknown,
            reason: 'لم تصل نتيجة مؤكدة — تحقق من الشركة قبل أي إعادة إرسال',
          ),
        );
      }
      final success = reportRows
          .where((r) => r.outcome == BulkDispatchOutcome.success)
          .length;
      final failed = reportRows
          .where((r) => r.outcome == BulkDispatchOutcome.failed)
          .length;
      final needsReview = reportRows
          .where((r) => r.outcome == BulkDispatchOutcome.needsReview)
          .length;
      final unknown = reportRows
          .where((r) => r.outcome == BulkDispatchOutcome.unknown)
          .length;
      return BulkDispatchReport(
        total: ids.length,
        success: success,
        failed: failed,
        needsReview: needsReview,
        unknown: unknown,
        rows: reportRows,
        operationIds: List.of(operationIds),
        interrupted:
            transportError != null ||
            unknownIds.isNotEmpty ||
            notStarted.isNotEmpty,
      );
    }

    if (dispatchReport) report = buildReport();
    try {
      if (!dispatchReport) {
        _showBulkResultsDialog(
          'نتيجة العملية — ${ids.length} طلب',
          succeeded,
          unchanged,
          uncertain,
          failed,
          results,
          unknownIds: unknownIds,
          notStarted: notStarted,
          transportError: transportError,
        );
      }
      // Refresh regardless: completed chunks may already have changed orders.
      // On the web the loaded rows are refreshed IN PLACE, so the search, the
      // filters, the loaded pages and the scroll position all survive the
      // operation. Android keeps its first-page reload unchanged.
      if (widget.webBulkUx) {
        await webRefreshPreservingView(dropBucketMismatch: true);
      } else {
        await load(reset: true, fresh: true);
      }
      // The counters strip / section grid re-reads its totals without touching
      // this list's preserved view.
      widget.onMutated?.call();
    } finally {
      if (mounted) setState(() => bulkBusy = false);
    }
    if (mounted && report != null) {
      final built = report;
      await showDialog<void>(
        context: context,
        builder: (_) => built.allSucceeded
            ? _BulkDispatchSuccessDialog(report: built)
            : BulkDispatchReportDialog(
                report: built,
                onOpenOrder: onOpenOrder,
                onVerifyUncertain: onVerifyUncertain,
                onRefresh: dispatchReport ? () async => buildReport() : null,
              ),
      );
    }
    return results;
  }

  /// Read-only reconciliation for the orders a dispatch left «تحتاج مراجعة».
  /// Reuses the EXISTING safe sync (`syncClickOrder`, never a resend, never a
  /// second shipment): if the carrier confirms the shipment it is counted as
  /// confirmed; otherwise it stays needs-review. Returns
  /// {'confirmed': [ids], 'review': int}.
  Future<Map<String, dynamic>> _verifyUncertainDispatch(
    List<String> ids,
  ) async {
    for (final id in ids) {
      try {
        await gateway.syncClickOrder(id);
      } catch (_) {
        // A failed check leaves the order needs-review; it is never resent.
      }
    }
    final confirmed = <String>[];
    var review = 0;
    try {
      for (var i = 0; i < ids.length; i += 60) {
        final chunk = ids.sublist(i, (i + 60).clamp(0, ids.length));
        for (final o in await gateway.ordersByIds(chunk)) {
          final id = o['id'].toString();
          if (o['dispatchState'] == 'sent') {
            confirmed.add(id);
          } else {
            review++;
          }
        }
      }
    } catch (_) {
      review = ids.length - confirmed.length;
    }
    if (mounted) {
      await webRefreshPreservingView(dropBucketMismatch: true);
    }
    return {'confirmed': confirmed, 'review': review};
  }

  /// Bulk internal status change. Every valid internal status is offered, with
  /// no forward-only restriction, so a user may move orders backwards, reopen a
  /// cancelled order or correct a completed one. Authorisation, tenant scope and
  /// carrier-contract safety are enforced server-side; this dialog only chooses
  /// the target, whether to print afterwards, and confirms.
  ///
  /// When printing is requested it happens strictly AFTER the change and only
  /// for orders the server confirmed (ok:true, including unchanged), using the
  /// latest authorized printable data. Printing is an independent local job: it
  /// never re-runs the change, and a print failure never reverses a completed
  /// change. The confirmed change is never affected by the print outcome.
  Future<void> _bulkChangeStatus() async {
    final count = selected.length;
    if (count == 0 || bulkBusy) return;
    final choice = await showDialog<_BulkStatusChoice>(
      context: context,
      builder: (ctx) => _BulkStatusDialog(
        statuses: internalChangeableStatuses,
        labels: statusLabels,
        count: count,
        // On the web the print decision belongs to the separate confirmation
        // step below; Android keeps the single-dialog flow unchanged.
        showPrintOption: !widget.webBulkUx,
      ),
    );
    if (choice == null || !mounted) return;
    var printAfter = choice.printAfter;
    // Web-only second step: a dedicated confirmation that echoes the chosen
    // status and the order count and offers the optional (default-off) print
    // step. Cancelling it cancels the whole operation, so nothing is changed
    // without an explicit confirmation.
    if (widget.webBulkUx) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) =>
            BulkStatusConfirmDialog(target: choice.target, count: count),
      );
      if (confirmed == null || !mounted) return;
      printAfter = confirmed;
    }
    // «تم التسليم» on the web is a manual accounting confirmation: collect the
    // optional statement reference, note and financial difference first (web
    // only — Android's behaviour is unchanged). Cancelling that step cancels the
    // whole operation, so no order is silently confirmed without a review.
    Map<String, dynamic>? confirmation;
    if (kIsWeb && choice.target == OrderStatus.delivered) {
      confirmation = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (ctx) => _DeliveryConfirmationDialog(count: count),
      );
      if (confirmation == null || !mounted) return;
    }
    final results = await _runBulkChunked(
      selected.toList(),
      (chunk) => gateway.bulkChangeStatus(
        chunk,
        choice.target.name,
        confirmation: confirmation,
      ),
    );
    if (!printAfter || !mounted) return;
    // Print ONLY the orders the server confirmed as processed. A failed,
    // unauthorized, unresolved or uncertain order is never printed as success.
    final printable = <String>[
      for (final r in (results ?? const []))
        if (r['ok'] == true && r['id'] != null) r['id'].toString(),
    ];
    if (printable.isEmpty) {
      showSuccess(context, 'لم تُحدَّث أي طلبات قابلة للطباعة.');
      return;
    }
    await _printOrders(printable, source: 'status');
  }

  /// Web-only manual internal «تم التسليم» confirmation (accounting) is reached
  /// through «تغيير الحالة» → «تم التسليم», which collects the same statement
  /// fields via [_DeliveryConfirmationDialog]. There is no separate bulk button
  /// for it in the unified operations bar.

  Future<void> _bulkAssign() async {
    final companies = (await gateway.companies())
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
    if (!mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأكيد الإسناد'),
        content: Text(
          'سيتم إسناد الشركة لـ ${selected.length} طلب. هذا لا يُرسل الشحنة تلقائياً.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إسناد'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await _runBulkChunked(
      selected.toList(),
      (chunk) => gateway.bulkAssignCompany(chunk, id),
    );
  }

  Future<void> _bulkDispatch() async {
    final count = selected.length;
    final batches = (count / _dispatchChunk).ceil();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إرسال $count طلب إلى شركة التوصيل'),
        content: Text(
          'سيؤدي هذا إلى إنشاء شحنات فعلية لدى الشركة للطلبات المعيّنة لشركة. '
          'يمكن إرسال الطلب من أي حالة داخلية (بما فيها الملغي / المكتمل)، ولا تُغيَّر حالته الداخلية عند الإرسال. '
          'الطلبات قيد الإرسال أو غير المؤكدة لن تُرسل، ولن يُعاد إرسال أي شحنة.'
          '${count > _dispatchChunk ? '\n\nسيُرسل على $batches دفعات (بحد أقصى $_dispatchChunk لكل دفعة) وقد يستغرق وقتاً.' : ''}',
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
    if (confirm != true) return;
    // The client creates a stable operation id BEFORE dispatch so it can recover
    // the results after a dropped connection or an app restart. Each chunk is its
    // own operation (a distinct id set) so the same id is never reused with
    // different content.
    final base =
        'op${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
        '${Random.secure().nextInt(1 << 30).toRadixString(36)}';
    final ids = selected.toList();
    var chunkIndex = 0;
    final opIds = <String>[];
    await _runBulkChunked(
      ids,
      (chunk) {
        final opId = '${base}_$chunkIndex';
        chunkIndex++;
        opIds.add(opId);
        return gateway.bulkDispatch(chunk, operationId: opId);
      },
      chunkSize: _dispatchChunk,
      // On the web UX the card list (VM tests / web fallback) shows the same
      // live progress window and per-order report as the web grid; production
      // Android keeps `webBulkUx == kIsWeb == false`, so its flow is unchanged.
      dispatchReport: widget.webBulkUx,
      operationIds: opIds,
      onOpenOrder: (id) {
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => LiveOrderDetail(id: id, policy: widget.policy),
          ),
        ).then((_) {
          if (mounted) load(reset: true);
        });
      },
      onVerifyUncertain: _verifyUncertainDispatch,
    );
    if (mounted && opIds.isNotEmpty && !widget.webBulkUx) {
      showSuccess(
        context,
        'معرّفات عمليات الإرسال: ${opIds.join('، ')} — يمكن تتبعها من سجل العمليات.',
      );
    }
  }

  /// Web-only entry point: mounts the Excel-style Data Grid. Kept tiny so the
  /// (large) web UI can live in its own part file without touching Android.
  Widget buildWebOrders(BuildContext context) => _WebOrdersView(state: this);

  @override
  Widget build(BuildContext context) {
    // Web gets the wide Excel-style Data Grid (live_orders_web.dart). Android
    // and the widget tests keep the exact card list below, unchanged.
    if (kIsWeb) return buildWebOrders(context);
    final visible = rows;
    final compact = MediaQuery.sizeOf(context).width < 720;
    // The toolbar/search/filters stay pinned; only the results list scrolls.
    // A dedicated controller lets a new search/filter reset the results to the
    // top while "load more" keeps the current position.
    return PopScope(
      // Back exits selection mode first instead of leaving the list.
      canPop: !selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selectionMode) _exitSelection();
      },
      child: LayoutBuilder(
        builder: (context, box) {
          // Cap the pinned header so it can never crowd out the list on short
          // viewports (e.g. a landscape phone): the list keeps at least 40% of
          // the height, and a very tall header scrolls within its own region
          // instead of pushing the results off-screen.
          final headerMax = box.maxHeight.isFinite
              ? box.maxHeight * 0.6
              : double.infinity;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ---- Pinned header (never scrolls away) ----
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: headerMax),
                child: SingleChildScrollView(
                  child: LiveContent(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          runSpacing: 10,
                          spacing: 10,
                          children: [
                            Text(
                              widget.companyId == null
                                  ? 'إدارة الطلبات'
                                  : 'طلبات شركة التوصيل',
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                            Wrap(
                              spacing: 8,
                              children: [
                                IconButton.filledTonal(
                                  tooltip: 'مسح باركود',
                                  onPressed: _openBarcodeScanner,
                                  icon: const Icon(Icons.qr_code_scanner),
                                ),
                                IconButton.filledTonal(
                                  tooltip: 'تحديث القائمة',
                                  onPressed: busy
                                      ? null
                                      : () => load(reset: true, fresh: true),
                                  icon: const Icon(Icons.refresh),
                                ),
                                FilledButton.icon(
                                  onPressed: () => Navigator.push(
                                    context,
                                    MaterialPageRoute<void>(
                                      builder: (_) => LiveOrderForm(
                                        policy: widget.policy,
                                        onSaved: (_) {
                                          Navigator.pop(context);
                                          load(reset: true);
                                          // Unified client flow: every successful NEW
                                          // order returns to the dashboard. The form
                                          // already showed the order number.
                                          widget.onCreated?.call();
                                        },
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(Icons.add),
                                  label: const Text('طلب جديد'),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 15),
                        _appliedFilterBanner(),
                        if (_deletion != null) _deletionBanner(),
                        if (selectionMode) _selectionToolbar(),
                        VLivePanel(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (compact)
                                Row(
                                  children: [
                                    Expanded(child: _searchField()),
                                    const SizedBox(width: 8),
                                    Badge(
                                      isLabelVisible: _activeFilterCount > 0,
                                      label: Text('$_activeFilterCount'),
                                      child: IconButton.filledTonal(
                                        tooltip: 'الفلاتر والترتيب',
                                        onPressed: () => _openFilters(context),
                                        icon: const Icon(Icons.tune),
                                      ),
                                    ),
                                  ],
                                )
                              else ...[
                                _filterControls(),
                                const SizedBox(height: 10),
                                _searchField(),
                              ],
                              if (search.text.trim().isNotEmpty)
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton.icon(
                                    onPressed: () {
                                      search.clear();
                                      load(reset: true);
                                    },
                                    icon: const Icon(Icons.close),
                                    label: const Text('مسح البحث'),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        if (limited)
                          const VLivePanel(
                            child: Text(
                              'توجد نتائج إضافية؛ حدّد الحالة أو الشركة أو الفترة لتضييق البحث.',
                            ),
                          ),
                        if (limited) const SizedBox(height: 14),
                      ],
                    ),
                  ),
                ),
              ),
              // ---- Scrollable results only ----
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () => load(reset: true, fresh: true),
                  child: SingleChildScrollView(
                    controller: _listController,
                    physics: const AlwaysScrollableScrollPhysics(),
                    child: LiveContent(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (error != null)
                            VFeedbackPanel(
                              title: 'تعذر تحميل الطلبات',
                              message: error,
                              icon: Icons.error_outline,
                              onRetry: () => load(reset: true, fresh: true),
                            ),
                          if (!busy && error == null && rows.isEmpty)
                            const VFeedbackPanel(
                              title: 'لا توجد طلبات مطابقة',
                              message:
                                  'جرّب تغيير البحث أو الفلاتر، أو أنشئ طلباً جديداً.',
                              icon: Icons.receipt_long_outlined,
                            ),
                          for (final item in visible)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 9),
                              child: _orderCard(item),
                            ),
                          const SizedBox(height: 9),
                          if (busy)
                            const VFeedbackPanel(
                              title: 'جارٍ تحميل الطلبات',
                              loading: true,
                            ),
                          if (more && !busy)
                            Center(
                              child: OutlinedButton.icon(
                                onPressed: () => load(),
                                icon: const Icon(Icons.expand_more),
                                label: const Text('تحميل المزيد'),
                              ),
                            ),
                          const SizedBox(height: 30),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _selectionToolbar() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: VLivePanel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.check_circle,
                    color: VColors.brand,
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'المحدد: ${selected.length}',
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ],
              ),
              Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    onPressed: _selectAllVisible,
                    child: const Text('تحديد الظاهر'),
                  ),
                  TextButton(
                    onPressed: bulkBusy ? null : _selectAllMatching,
                    child: const Text('تحديد كل النتائج'),
                  ),
                  TextButton(
                    onPressed: _exitSelection,
                    child: const Text('إلغاء التحديد'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: selected.isEmpty || bulkBusy ? null : _bulkPrint,
                icon: const Icon(Icons.print_outlined, size: 18),
                label: const Text('طباعة'),
              ),
              if (widget.policy.canChangeStatus)
                OutlinedButton.icon(
                  onPressed: selected.isEmpty || bulkBusy
                      ? null
                      : _bulkChangeStatus,
                  icon: const Icon(Icons.sync_alt, size: 18),
                  label: const Text('تغيير الحالة'),
                ),
              if (widget.policy.can('sendToDelivery'))
                OutlinedButton.icon(
                  onPressed: selected.isEmpty || bulkBusy ? null : _bulkAssign,
                  icon: const Icon(Icons.local_shipping_outlined, size: 18),
                  label: const Text('إسناد شركة'),
                ),
              if (widget.policy.can('sendToDelivery'))
                OutlinedButton.icon(
                  onPressed: selected.isEmpty || bulkBusy
                      ? null
                      : _bulkDispatch,
                  icon: const Icon(Icons.send_outlined, size: 18),
                  label: const Text('إرسال'),
                ),
              if (widget.policy.can('sendToDelivery'))
                OutlinedButton.icon(
                  onPressed: bulkBusy
                      ? null
                      : () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                BulkOperationsScreen(policy: widget.policy),
                          ),
                        ),
                  icon: const Icon(Icons.history, size: 18),
                  label: const Text('سجل عمليات الإرسال'),
                ),
              if (bulkBusy)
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
        ],
      ),
    ),
  );

  Widget _orderCard(Map<String, dynamic> o) {
    final id = o['id'].toString();
    final isSelected = selected.contains(id);
    final state = o['status']?.toString() ?? 'created',
        color = statusColors[state] ?? VColors.brand;
    final scope = o['companyId'] != null ? 'شركة توصيل' : 'غير مسندة';
    final created = o['createdAt'] != null
        ? businessDate(o['createdAt'])
        : null;
    final type = OrderTypeUI.fromWire(o['orderType']);
    final pageName = o['pageName']?.toString() ?? '';
    final unresolved = o['dispatchState'] == 'needs_review';
    final wide = MediaQuery.sizeOf(context).width >= 720;

    void openDetail() {
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => LiveOrderDetail(id: id, policy: widget.policy),
        ),
      ).then((_) => load(reset: true));
    }

    return VLivePanel(
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: selectionMode ? () => _toggle(id) : openDetail,
        onLongPress: selectionMode ? null : () => _enterSelection(id),
        child: Container(
          decoration: isSelected
              ? BoxDecoration(
                  color: VColors.softBlue.withValues(alpha: .35),
                  borderRadius: BorderRadius.circular(12),
                )
              : null,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selectionMode || wide)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8, top: 2),
                  child: Checkbox(
                    value: isSelected,
                    onChanged: (_) => _toggle(id),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Text(
                          '${o['customer'] ?? ''}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (unresolved)
                              _chip('يحتاج مراجعة', VColors.warning),
                            if (type != OrderType.normal)
                              _chip(type.label, VColors.aqua),
                            _chip(statusLabels[state] ?? state, color),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'طلب ${orderDisplayNumber(o)} • $scope'
                      '${pageName.isNotEmpty ? ' • $pageName' : ''}'
                      ' • ${o['city'] ?? ''} / ${o['area'] ?? ''}'
                      '${created != null ? ' • $created' : ''}',
                      style: const TextStyle(
                        color: VColors.muted,
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 12,
                      runSpacing: 5,
                      children: [
                        if (o['phone'] != null)
                          Text(
                            '${o['phone']}',
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(fontSize: 12),
                          ),
                        Text(
                          '${o['description'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                        if (o['amount'] != null)
                          Text(
                            displayAmount(o['amount']),
                            style: const TextStyle(
                              color: VColors.brand,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        if (o['trackingNumber'] != null)
                          Text(
                            'تتبع: ${o['trackingNumber']}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        if (o['providerOrderId'] != null)
                          Text(
                            'شحنة Click: ${o['providerOrderId']}',
                            style: const TextStyle(fontSize: 12),
                          ),
                      ],
                    ),
                    if (!selectionMode) ...[
                      const SizedBox(height: 4),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 2,
                          children: [
                            IconButton(
                              tooltip: 'نسخ رقم الطلب',
                              visualDensity: VisualDensity.compact,
                              onPressed: () async {
                                final num = orderDisplayNumber(o).toString();
                                await Clipboard.setData(
                                  ClipboardData(text: num),
                                );
                                if (mounted) {
                                  showSuccess(
                                    context,
                                    'تم نسخ رقم الطلب: $num',
                                  );
                                }
                              },
                              icon: const Icon(Icons.copy, size: 15),
                            ),
                            const Text(
                              'فتح التفاصيل',
                              style: TextStyle(
                                color: VColors.brand,
                                fontSize: 11,
                              ),
                            ),
                            const SizedBox(width: 4),
                            const Icon(
                              Icons.arrow_back_ios_new,
                              size: 11,
                              color: VColors.brand,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .10),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      text,
      style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 12),
    ),
  );
}

/// RTL dialog for a bulk internal status change. Shows every valid internal
/// status in a dropdown with its Arabic label, states how many orders will be
/// affected, requires an explicit confirmation and blocks duplicate submissions
/// while it closes. Narrow-screen friendly and keyboard aware.
/// The outcome chosen in the bulk status dialog: the target status and whether
/// the user asked to print the successfully-changed orders afterwards.
class _BulkStatusChoice {
  const _BulkStatusChoice(this.target, this.printAfter);
  final OrderStatus target;
  final bool printAfter;
}

/// RTL dialog for a bulk internal status change. Shows every valid internal
/// status in a dropdown with its Arabic label, states how many orders will be
/// affected, offers an optional (default-off) "print after change" checkbox and
/// requires an explicit confirmation. The confirm button is disabled until a
/// status is chosen and while submitting, so a double tap cannot submit twice.
///
/// When [showPrintOption] is false (the web two-step flow) the print checkbox
/// moves to the separate [BulkStatusConfirmDialog] and this dialog only chooses
/// the target status.
class _BulkStatusDialog extends StatefulWidget {
  const _BulkStatusDialog({
    required this.statuses,
    required this.labels,
    required this.count,
    this.showPrintOption = true,
  });
  final List<OrderStatus> statuses;
  final Map<String, String> labels;
  final int count;
  final bool showPrintOption;
  @override
  State<_BulkStatusDialog> createState() => _BulkStatusDialogState();
}

class _BulkStatusDialogState extends State<_BulkStatusDialog> {
  OrderStatus? _target;
  bool _printAfter = false;
  bool _submitting = false;

  @override
  Widget build(BuildContext context) {
    // The web two-step flow only chooses the status here; its second step owns
    // the print decision and the confirm button.
    final label = !widget.showPrintOption
        ? 'متابعة'
        : _target == null
        ? 'تطبيق الحالة'
        : 'تطبيق الحالة على ${widget.count} طلب';
    return AlertDialog(
      title: const Text('تغيير حالة الطلبات'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'تم تحديد ${widget.count} طلب. اختر الحالة الجديدة التي تريد '
                'تطبيقها على جميع الطلبات المحددة.',
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<OrderStatus>(
                // A bounded width keeps the field inside narrow phones.
                isExpanded: true,
                initialValue: _target,
                decoration: const InputDecoration(labelText: 'الحالة الجديدة'),
                items: [
                  for (final status in widget.statuses)
                    DropdownMenuItem(
                      value: status,
                      child: Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: status.color,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              widget.labels[status.name] ?? status.label,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                onChanged: _submitting
                    ? null
                    : (value) => setState(() => _target = value),
              ),
              const SizedBox(height: 8),
              if (widget.showPrintOption)
                CheckboxListTile(
                  value: _printAfter,
                  onChanged: _submitting
                      ? null
                      : (value) => setState(() => _printAfter = value ?? false),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('طباعة الطلبات بعد تغيير الحالة'),
                  subtitle: const Text(
                    'تُطبع الطلبات التي تغيّرت حالتها بنجاح فقط، بوليصات منفصلة.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: (_target == null || _submitting)
              ? null
              : () {
                  // Guard against a double tap closing/submitting twice.
                  setState(() => _submitting = true);
                  Navigator.pop(
                    context,
                    _BulkStatusChoice(_target!, _printAfter),
                  );
                },
          child: label == 'تطبيق الحالة'
              ? const Text('تطبيق الحالة')
              : Text(label),
        ),
      ],
    );
  }
}

/// Web-only second step of the bulk status change. Echoes the chosen status and
/// the number of affected orders, offers the optional (default-off) "print
/// after change" checkbox and requires an explicit confirmation. Pops `true`
/// (print) or `false` (don't print) on confirm and `null` when cancelled, so a
/// cancellation is never confused with "don't print".
class BulkStatusConfirmDialog extends StatefulWidget {
  const BulkStatusConfirmDialog({
    super.key,
    required this.target,
    required this.count,
  });
  final OrderStatus target;
  final int count;
  @override
  State<BulkStatusConfirmDialog> createState() =>
      _BulkStatusConfirmDialogState();
}

class _BulkStatusConfirmDialogState extends State<BulkStatusConfirmDialog> {
  bool _printAfter = false;
  bool _submitting = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('تأكيد تغيير الحالة'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.target.color,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'الحالة الجديدة: '
                      '${statusLabels[widget.target.name] ?? widget.target.label}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('عدد الطلبات: ${widget.count}'),
              const SizedBox(height: 8),
              CheckboxListTile(
                value: _printAfter,
                onChanged: _submitting
                    ? null
                    : (value) => setState(() => _printAfter = value ?? false),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                title: const Text('طباعة الطلبات بعد تغيير الحالة'),
                subtitle: const Text(
                  'تُطبع الطلبات التي تغيّرت حالتها بنجاح فقط، بوليصات منفصلة.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _submitting
              ? null
              : () {
                  // Guard against a double tap closing/submitting twice.
                  setState(() => _submitting = true);
                  Navigator.pop(context, _printAfter);
                },
          child: const Text('تأكيد'),
        ),
      ],
    );
  }
}

class LiveOrderDetail extends StatefulWidget {
  const LiveOrderDetail({super.key, required this.id, required this.policy});
  final String id;
  final SessionPolicy policy;
  @override
  State<LiveOrderDetail> createState() => _LiveOrderDetailState();
}

class _LiveOrderDetailState extends State<LiveOrderDetail> {
  late Future<Map<String, dynamic>> request;
  List<Map<String, dynamic>>? _events;
  bool _eventsMore = false;
  bool _loadingEvents = false;
  String? _eventsAfterId;
  int _generation = 0;
  bool actionBusy = false;
  @override
  void initState() {
    super.initState();
    reload();
  }

  void reload({bool fresh = false}) {
    final generation = ++_generation;
    _events = null;
    _eventsMore = false;
    _eventsAfterId = null;
    request = VelnixGateway.instance.order(widget.id, fresh: fresh).then((
      data,
    ) {
      if (generation == _generation) {
        _events = (data['events'] as List? ?? [])
            .map((v) => Map<String, dynamic>.from(v as Map))
            .toList();
        _eventsMore = data['eventsMore'] == true;
        _eventsAfterId = data['eventsAfterId'] as String?;
      }
      return data;
    });
  }

  void refresh() {
    setState(() => reload(fresh: true));
  }

  Future<void> loadMoreEvents() async {
    if (_loadingEvents || !_eventsMore || _eventsAfterId == null) return;
    final generation = _generation;
    setState(() => _loadingEvents = true);
    try {
      final data = await VelnixGateway.instance.order(
        widget.id,
        eventsAfterId: _eventsAfterId,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _events!.addAll(
          (data['events'] as List? ?? []).map(
            (v) => Map<String, dynamic>.from(v as Map),
          ),
        );
        _eventsMore = data['eventsMore'] == true;
        _eventsAfterId = data['eventsAfterId'] as String?;
      });
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loadingEvents = false);
    }
  }

  Future<void> action(Future<void> Function() operation) async {
    if (actionBusy) return;
    setState(() => actionBusy = true);
    try {
      await operation();
      if (mounted) {
        showSuccess(context, 'تم تنفيذ العملية');
        refresh();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  List<String> transitions(String state) => switch (state) {
    'created' => ['review', 'cancelled'],
    'review' => ['preparing', 'cancelled'],
    'preparing' => ['ready', 'cancelled'],
    _ => [],
  };
  String? _syncFeedback;
  bool _syncFeedbackOk = false;
  bool _fullHistory = false;

  IconData _eventIcon(dynamic action) => switch (action?.toString()) {
    'created' => Icons.add_circle_outline,
    'edited' => Icons.edit_outlined,
    'status_changed' => Icons.swap_horiz,
    'company_assigned' => Icons.local_shipping_outlined,
    'company_unassigned' => Icons.link_off,
    'sent_to_delivery' => Icons.send_outlined,
    'remote_status' => Icons.cloud_done_outlined,
    'dispatch_exception_resolved' => Icons.fact_check_outlined,
    'dispatch_preparation_failed' => Icons.error_outline,
    'dispatch_attempt_failed' => Icons.warning_amber_outlined,
    'click_reconciled' => Icons.link,
    'click_status_synced' => Icons.sync,
    'click_status_stale' => Icons.history_toggle_off,
    'click_status_conflict' => Icons.warning_amber_outlined,
    'click_sync_failed' => Icons.cloud_off_outlined,
    _ => Icons.circle_outlined,
  };

  String _sourceLabel(dynamic source) => switch (source?.toString()) {
    'manual' => 'إدخال يدوي بعد التحقق من بوابة Click',
    'click_api' => 'تحديث تلقائي مؤكد من Click API',
    'webhook' => 'تحديث من شركة التوصيل',
    'poll' => 'مزامنة آلية',
    _ => 'غير متوفر',
  };

  Widget _sectionTitle(String title, IconData icon) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Icon(icon, size: 20, color: VColors.brand),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
          ),
        ),
      ],
    ),
  );

  Widget _statusChip(String state) {
    final color = statusColors[state] ?? VColors.brand;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        statusLabels[state] ?? state,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w900,
          fontSize: 12,
        ),
      ),
    );
  }

  Future<void> _copy(String value, String message) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) showSuccess(context, message);
  }

  Widget _infoLine(
    String label,
    dynamic value, {
    bool copy = false,
    String? copyMessage,
    double fontSize = 13.5,
  }) {
    if (value == null || value.toString().trim().isEmpty) {
      return const SizedBox.shrink();
    }
    final text = '$label: $value';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                text,
                style: TextStyle(fontSize: fontSize, height: 1.45),
              ),
            ),
            if (copy)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'نسخ',
                onPressed: () => _copy('$value', copyMessage ?? 'تم النسخ'),
                icon: const Icon(Icons.copy_outlined, size: 17),
              ),
          ],
        ),
      ),
    );
  }

  /// Full-width secondary action whose label wraps instead of overflowing at
  /// large text scales.
  Widget _secondaryButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) => OutlinedButton(
    onPressed: onPressed,
    child: Row(
      children: [
        Icon(icon, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        ),
      ],
    ),
  );

  /// Opens the guided fulfilment journey and refreshes this screen when the
  /// employee returns, so the card reflects the latest server state.
  void _openJourney() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            LiveOrderJourney(orderId: widget.id, policy: widget.policy),
      ),
    ).then((_) {
      if (mounted) refresh();
    });
  }

  /// Short, always-correct summary of the current stage and the next step shown
  /// on the actions card (the detailed flow lives in the guided journey).
  _StageSummary _stageInfo(
    Map<String, dynamic> o,
    String state,
    String dispatchState,
    Map<String, dynamic> actions,
  ) {
    final label = statusLabels[state] ?? state;
    if (dispatchState == 'needs_review') {
      final manualReview =
          o['clickSyncState'] == 'manual_review' ||
          (o['dispatchReviewReason']?.toString().startsWith('verification_') ??
              false);
      return _StageSummary(
        stage: label,
        next: manualReview
            ? 'مراجعة يدوية لنتيجة الإرسال'
            : 'تحقق من نتيجة الإرسال',
      );
    }
    if (dispatchState == 'sending') {
      return _StageSummary(stage: label, next: 'انتظار اكتمال الإرسال');
    }
    if (dispatchState == 'sent' || state == 'dispatched') {
      final acceptance = o['clickAcceptanceState']?.toString();
      if (acceptance == 'awaiting_approval') {
        return _StageSummary(stage: label, next: 'بانتظار اعتماد Click للشحنة');
      }
      if (acceptance == 'accepted') {
        return _StageSummary(stage: label, next: 'تتبع الشحنة المعتمدة');
      }
      if (acceptance == 'unknown') {
        return _StageSummary(stage: label, next: 'مزامنة حالة الشحنة');
      }
      return _StageSummary(stage: label, next: 'تتبع الشحنة');
    }
    if (['delivered', 'returned', 'cancelled'].contains(state)) {
      return _StageSummary(stage: label, next: 'لا توجد خطوة متاحة');
    }
    switch (state) {
      case 'created':
        return _StageSummary(stage: label, next: 'مراجعة بيانات الطلب');
      case 'review':
        return _StageSummary(stage: label, next: 'تجهيز الطلب');
      case 'preparing':
        return _StageSummary(stage: label, next: 'تأكيد الجاهزية');
      case 'ready':
        return o['companyId'] == null
            ? _StageSummary(stage: label, next: 'اختيار شركة التوصيل')
            : _StageSummary(stage: label, next: 'مراجعة وتأكيد الإرسال');
      default:
        return _StageSummary(stage: label, next: 'لا توجد خطوة متاحة');
    }
  }

  /// Colour and icon for each confirmed carrier state. Colour alone never
  /// carries meaning: the icon and the Arabic label always accompany it.
  Color _shippingColor(ShippingStatus? status) => switch (status) {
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

  IconData _shippingIcon(ShippingStatus? status) => switch (status) {
    ShippingStatus.awaitingPickup => Icons.hourglass_top_outlined,
    ShippingStatus.carrierWarehouse => Icons.warehouse_outlined,
    ShippingStatus.outForDelivery => Icons.local_shipping_outlined,
    ShippingStatus.delivered => Icons.check_circle_outline,
    ShippingStatus.partiallyDelivered => Icons.rule_outlined,
    ShippingStatus.deferred => Icons.schedule_outlined,
    ShippingStatus.cancelled => Icons.cancel_outlined,
    ShippingStatus.returned => Icons.assignment_return_outlined,
    ShippingStatus.partiallyReturned => Icons.assignment_return_outlined,
    ShippingStatus.returnedWarehouse => Icons.warehouse_outlined,
    ShippingStatus.inShippingToSender => Icons.local_shipping_outlined,
    ShippingStatus.clientReceivedReturn => Icons.markunread_mailbox_outlined,
    null => Icons.help_outline,
  };

  /// Prominent current shipment state: large label with a matching icon and
  /// colour, plus the source in a quiet sub-line.
  Widget _shippingStatusBanner(
    ShippingStatus? status,
    String label, {
    bool verified = false,
    String? acceptance,
  }) {
    final color = _shippingColor(status);
    final acceptanceText = switch (acceptance) {
      'awaiting_approval' =>
        'الشحنة موجودة لدى Click لكنها بانتظار الاعتماد، ولم تُعتمد بعد.',
      'accepted' => 'تم اعتماد الشحنة لدى Click.',
      'unknown' =>
        'تم إنشاء الشحنة بتأكيد من Click، لكن حالتها الحالية غير مؤكدة بعد. لا تُعِد الإرسال.',
      _ => null,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: .28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color.withValues(alpha: .16),
                ),
                child: Icon(_shippingIcon(status), color: color, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'حالة الشحنة',
                      style: TextStyle(color: VColors.muted, fontSize: 11.5),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (acceptanceText != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  acceptance == 'accepted'
                      ? Icons.verified_outlined
                      : acceptance == 'awaiting_approval'
                      ? Icons.hourglass_top_outlined
                      : Icons.help_outline,
                  size: 15,
                  color: acceptance == 'accepted'
                      ? VColors.aqua
                      : VColors.warning,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    acceptanceText,
                    style: TextStyle(
                      color: acceptance == 'accepted'
                          ? VColors.aqua
                          : VColors.warning,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (status != null && !verified) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.info_outline, size: 14, color: VColors.muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'حالة موثقة من بوابة الشركة، ولم تُؤكَّد بعد برد API مباشر.',
                    style: TextStyle(
                      color: VColors.muted,
                      fontSize: 11,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// Non-blocking warning when two independent facts disagree: the order was
  /// cancelled internally but its carrier shipment is still active. Nothing is
  /// cancelled or changed automatically; the operator is asked to review.
  Widget _carrierAttentionCard(Map<String, dynamic> o) {
    final attention = o['carrierAttention'];
    if (attention is! Map) return const SizedBox.shrink();
    final message = attention['message']?.toString().trim();
    if (message == null || message.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: VColors.danger.withValues(alpha: .07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: VColors.danger.withValues(alpha: .28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.report_gmailerrorred,
            color: VColors.danger,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: VColors.ink,
                fontSize: 12,
                height: 1.4,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Alert card for an order flagged as deleted at the carrier. It states plainly
  /// that this is a monitoring record, that the order was NOT deleted from Velnix
  /// and that its state/amounts/acceptance are unchanged, and asks for a
  /// reconciliation with the carrier statement. Renders nothing when unflagged.
  Widget _deletionAlertCard(Map<String, dynamic> o) {
    final record = o['carrierDeletion'];
    if (record is! Map) return const SizedBox.shrink();
    final confirmed = record['state'] == 'confirmed';
    final color = confirmed ? const Color(0xFF8A1F2B) : const Color(0xFFB26A00);
    final rawState = record['lastKnownShippingStatus']?.toString();
    final parsedState = rawState == null
        ? null
        : ShippingStatus.parse(rawState);
    final stateLabel = parsedState?.label ?? rawState;
    final detected = record['detectedAt'];
    final detectedText = detected == null ? null : _formatDateTime(detected);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: .30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.report_gmailerrorred_outlined, color: color, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  confirmed
                      ? 'شحنة محذوفة لدى شركة التوصيل — تحتاج مراجعة ومطابقة'
                      : 'إشارة حذف غير مؤكدة — تحتاج تحققًا',
                  style: TextStyle(
                    color: color,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'هذا عرض رقابي مستقل: لم يُحذف الطلب من Velnix، ولم تتغيّر حالته الداخلية '
            'أو مبالغه أو تصنيف قبوله ولا تاريخه. طابِق هذه الشحنة مع كشف حساب الشركة.',
            style: TextStyle(color: VColors.muted, fontSize: 11.5, height: 1.5),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              if (stateLabel != null && stateLabel.isNotEmpty)
                _deletionMeta('آخر حالة معروفة', stateLabel),
              if (detectedText != null)
                _deletionMeta('تاريخ الاكتشاف', detectedText),
              if (record['trackingNumber'] != null)
                _deletionMeta('رقم التتبع', '${record['trackingNumber']}'),
              if (record['shipmentReference'] != null)
                _deletionMeta('مرجع الشحنة', '${record['shipmentReference']}'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _deletionMeta(String label, String value) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        '$label: ',
        style: const TextStyle(fontSize: 11.5, color: VColors.muted),
      ),
      Text(
        value,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          color: VColors.ink,
        ),
      ),
    ],
  );

  /// A single compact, tappable-when-copyable tracking row.
  Widget _trackingRow({
    required IconData icon,
    required String label,
    required String value,
    VoidCallback? onCopy,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        Icon(icon, size: 16, color: VColors.muted),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(color: VColors.muted, fontSize: 11.5),
              ),
              Text(
                value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        if (onCopy != null)
          IconButton(
            tooltip: 'نسخ',
            visualDensity: VisualDensity.compact,
            onPressed: onCopy,
            icon: const Icon(Icons.copy_outlined, size: 18),
          ),
      ],
    ),
  );

  /// Collapsed technical diagnostics. Data stays in Firestore; it is simply
  /// kept out of the primary view.
  Widget _technicalDetails(
    Map<String, dynamic> o,
    String? policyNumber,
    String? clickRef,
  ) {
    final rows = <MapEntry<String, String>>[
      if (clickRef != null && clickRef.isNotEmpty)
        MapEntry('مرجع Click', clickRef),
      if (o['clickClientSerial']?.toString().isNotEmpty == true)
        MapEntry('كود التاجر', o['clickClientSerial'].toString()),
      if (o['providerOrderId'] != null)
        MapEntry('Order_ID', o['providerOrderId'].toString()),
      if (o['revision'] != null) MapEntry('مراجعة الطلب', '${o['revision']}'),
      if (o['shippingStatusSource'] != null)
        MapEntry('مصدر الحالة', _sourceLabel(o['shippingStatusSource'])),
      if (o['clickStatusRaw'] != null)
        MapEntry('الحالة الخام من Click', o['clickStatusRaw'].toString()),
      if (o['syncError'] != null)
        MapEntry('تشخيص المزامنة', '${o['syncError']}'),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 4),
          leading: const Icon(Icons.tune, size: 18, color: VColors.muted),
          title: const Text(
            'تفاصيل تقنية',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
          children: [
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 140,
                      child: Text(
                        row.key,
                        style: const TextStyle(
                          color: VColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Expanded(
                      child: SelectableText(
                        row.value,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Compact visual track for the four genuine forward stages. Special states
  /// (partial delivery, deferred, cancelled) never masquerade as a linear step.
  Widget _trackingVisual(ShippingStatus? status, {bool hasRawStatus = false}) {
    if (status == null) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: VColors.softBlue,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              hasRawStatus ? Icons.help_outline : Icons.inventory_2_outlined,
              color: VColors.muted,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hasRawStatus
                    ? 'لا يمكن عرض مسار الشحنة حتى تُوثَّق الحالة القادمة من الشركة.'
                    : 'لم تُرسل إلى شركة التوصيل بعد.',
                style: const TextStyle(color: VColors.muted, fontSize: 12.5),
              ),
            ),
          ],
        ),
      );
    }
    if (status.isException) {
      final color = _shippingColor(status);
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: .25)),
        ),
        child: Row(
          children: [
            Icon(_shippingIcon(status), color: color, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    status.isReturn
                        ? 'حالة مرتجعة: ${status.label}'
                        : 'حالة خاصة: ${status.label}',
                    style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status.isReturn
                        ? 'الشحنة في مسار الإرجاع وليست في طريقها للتسليم.'
                        : 'لا تُعرض كمسار خطي حتى لا تُفهم بشكل خاطئ.',
                    style: const TextStyle(color: VColors.muted, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    const steps = ShippingStatus.track;
    const shortLabels = ['بالانتظار', 'المخزن', 'في الشحن', 'تم التسليم'];
    final current = steps.indexOf(status);
    if (current < 0) return const SizedBox.shrink();
    final activeColor = _shippingColor(status);
    // RTL-aware: index 0 renders on the right because the Row is inside an
    // Arabic Directionality, which already mirrors the visual order.
    return Column(
      children: [
        Row(
          children: [
            for (var i = 0; i < steps.length; i++) ...[
              if (i > 0)
                Expanded(
                  child: Container(
                    height: 3,
                    color: i <= current ? activeColor : VColors.line,
                  ),
                ),
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < current
                      ? activeColor
                      : i == current
                      ? activeColor
                      : VColors.softBlue,
                  border: i == current
                      ? Border.all(color: Colors.white, width: 2)
                      : null,
                ),
                child: Icon(
                  i < current
                      ? Icons.check
                      : i == current
                      ? _shippingIcon(status)
                      : Icons.circle_outlined,
                  size: i == current ? 12 : 14,
                  color: i <= current ? Colors.white : VColors.muted,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < shortLabels.length; i++)
              Expanded(
                child: Text(
                  shortLabels[i],
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: i == current ? activeColor : VColors.muted,
                    fontWeight: i == current
                        ? FontWeight.w900
                        : FontWeight.w500,
                    fontSize: 10.5,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _timelineEvent(Map<String, dynamic> e, {required bool last}) {
    final details = e['details'];
    final hasDetails = details is Map && details.isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: VColors.softBlue,
                child: Icon(
                  _eventIcon(e['action']),
                  size: 16,
                  color: VColors.brand,
                ),
              ),
              if (!last)
                Container(
                  width: 2,
                  height: 30,
                  margin: const EdgeInsets.only(top: 4),
                  color: VColors.line,
                ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        eventLabel(e['action'], details),
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      businessDate(e['createdAt']),
                      style: const TextStyle(
                        color: VColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  e['actorName']?.toString() ?? '',
                  style: const TextStyle(color: VColors.muted, fontSize: 11),
                ),
                if (hasDetails)
                  Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.only(bottom: 6),
                      dense: true,
                      title: const Text(
                        'تفاصيل إضافية',
                        style: TextStyle(fontSize: 11.5, color: VColors.muted),
                      ),
                      children: [
                        for (final entry in details.entries)
                          if (entry.value != null &&
                              entry.value.toString().isNotEmpty)
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(
                                '${eventDetailLabel(entry.key)}: ${eventDetailValue(entry.key, entry.value)}',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('تفاصيل الطلب'),
      actions: [
        IconButton(
          tooltip: 'تحديث',
          onPressed: refresh,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: AsyncPanel<Map<String, dynamic>>(
      future: request,
      onRetry: refresh,
      loading: const _OrderDetailSkeleton(),
      builder: (data) {
        final o = Map<String, dynamic>.from(data['order'] as Map);
        final state = o['status'].toString();
        final actions = Map<String, dynamic>.from(o['actions'] as Map? ?? {});
        final events =
            _events ??
            (data['events'] as List? ?? [])
                .map((v) => Map<String, dynamic>.from(v as Map))
                .toList();
        final seen = <String>{};
        final timeline =
            [
              for (final e in events)
                if (seen.add(
                  '${e['action']}|${e['actorId']}|${e['createdAt']}',
                ))
                  e,
            ]..sort(
              (a, b) => (b['createdAt']?.toString() ?? '').compareTo(
                a['createdAt']?.toString() ?? '',
              ),
            );
        const technicalActions = {
          'click_status_synced',
          'click_status_stale',
          'click_status_conflict',
          'click_sync_failed',
        };
        final primaryTimeline = timeline
            .where((e) => !technicalActions.contains(e['action']))
            .toList();
        final visibleTimeline = _fullHistory
            ? timeline
            : primaryTimeline.take(4).toList();
        final isClick = o['companyProvider'] == 'click_delivery_v1';
        final shippingState = ShippingStatus.parse(o['shippingStatus']);
        final rawClickStatus = o['clickStatusRaw']?.toString().trim();
        // A raw Click value that did not match a documented label is surfaced
        // verbatim as needing verification — never guessed into another state.
        final unknownClickStatus =
            shippingState == null &&
            rawClickStatus != null &&
            rawClickStatus.isNotEmpty;
        final shippingLabel =
            shippingState?.label ??
            (unknownClickStatus ? 'حالة غير معروفة لدى Click' : 'لم تُرسل بعد');
        final canSync =
            widget.policy.can('sendToDelivery') &&
            o['clickOrderRef'] != null &&
            o['clickOrderRef'].toString().isNotEmpty;
        final created = o['createdAt'] != null
            ? businessDate(o['createdAt'])
            : 'غير متوفر';
        final company = o['companyName']?.toString();
        final policyNumber = o['providerOrderId']?.toString();
        final clickRef = o['clickOrderRef']?.toString();

        final orderNumber = o['orderNumber']?.toString();
        final dispatchState = o['dispatchState']?.toString() ?? 'idle';
        final showTracking =
            o['companyId'] != null ||
            dispatchState != 'idle' ||
            const ['dispatched', 'inTransit'].contains(state) ||
            o['providerOrderId'] != null;
        final summary = VLivePanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (orderNumber != null && orderNumber.isNotEmpty) ...[
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              orderNumber,
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w900,
                                color: VColors.brand,
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                        ],
                        Text(
                          o['customer']?.toString() ?? '',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      _statusChip(state),
                      IconButton(
                        tooltip: 'تحديث',
                        onPressed: refresh,
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: VColors.softBlue,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.payments_outlined,
                      color: VColors.brand,
                      size: 26,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'قيمة الطلب',
                            style: TextStyle(
                              color: VColors.muted,
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            o['amount'] != null
                                ? displayAmount(o['amount'])
                                : 'غير متاح',
                            style: const TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, box) {
                  final facts = <Widget>[
                    _infoLine(
                      'شركة التوصيل',
                      company?.isNotEmpty == true ? company : 'بدون شركة',
                    ),
                    if (!showTracking)
                      _infoLine(
                        'رقم البوليصة',
                        policyNumber,
                        copy: policyNumber != null,
                        copyMessage: 'تم نسخ رقم البوليصة',
                      ),
                    _infoLine('تاريخ الإنشاء', created),
                    _infoLine(
                      'مصدر الإكمال',
                      o['completionSource'] == 'internal'
                          ? 'إكمال داخلي بواسطة موظف مخوّل'
                          : o['completionSource'] == null
                          ? null
                          : 'تأكيد شركة التوصيل',
                    ),
                  ];
                  if (box.maxWidth < 640) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: facts,
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [for (final fact in facts) Expanded(child: fact)],
                  );
                },
              ),
            ],
          ),
        );
        final address = [o['city'], o['area'], o['address']]
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .join('، ');
        final customerCard = VLivePanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sectionTitle('معلومات العميل', Icons.person_outline),
              _infoLine('الاسم', o['customer'], fontSize: 15),
              _infoLine(
                'الهاتف',
                o['phone'],
                copy: true,
                copyMessage: 'تم نسخ رقم الهاتف',
                fontSize: 15,
              ),
              _infoLine('هاتف إضافي', o['extraPhone'], fontSize: 15),
              _infoLine('العنوان', address, fontSize: 15),
              _infoLine('المحتويات', o['description'], fontSize: 15),
              _infoLine('الكمية', o['quantity'], fontSize: 15),
              _infoLine('الملاحظات', o['note'], fontSize: 15),
            ],
          ),
        );
        final statuses = actions['statuses'] is List
            ? (actions['statuses'] as List).cast<String>()
            : const <String>[];
        final stage = _stageInfo(o, state, dispatchState, actions);

        // One guided primary action; everything else is secondary or in the
        // "اجراءات اخرى" menu. The guided journey also offers assign/dispatch.
        //
        // Req 1: sending to the carrier is offered INDIVIDUALLY from ANY
        // internal status. The server exposes actions.dispatch whenever a
        // carrier is assigned and no send is in flight / undetermined; it is
        // NOT limited to 'ready'. The guided journey additionally surfaces it
        // at the 'ready' step, while bulk send lives in the orders list.
        final secondary = <Widget>[];
        if (actions['dispatch'] == true) {
          final companyLabel = o['companyName']?.toString() ?? 'شركة التوصيل';
          secondary.add(
            _secondaryButton(
              icon: Icons.send_outlined,
              label: 'إرسال إلى شركة التوصيل',
              onPressed: () => _dispatchOrder(companyLabel),
            ),
          );
        }
        if (actions['edit'] == true) {
          secondary.add(
            _secondaryButton(
              icon: Icons.edit_outlined,
              label: 'تعديل الطلب',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => LiveOrderForm(
                    policy: widget.policy,
                    initial: o,
                    onSaved: (_) {
                      Navigator.pop(context);
                      refresh();
                    },
                  ),
                ),
              ),
            ),
          );
        }
        secondary.add(
          _secondaryButton(
            icon: Icons.print_outlined,
            label: 'طباعة / PDF / باركود',
            onPressed: () async {
              if (kIsWeb) {
                // The very same Print Manager the list uses: a single order is
                // just a one-order batch, still durable and resumable.
                await openPrintManager(
                  context,
                  orderIds: [widget.id],
                  source: 'single',
                );
                return;
              }
              try {
                final latest = await VelnixGateway.instance.order(widget.id);
                if (!context.mounted) return;
                final order = await withPageBranding(
                  Map<String, dynamic>.from(latest['order'] as Map),
                );
                if (!context.mounted) return;
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => OrderPrintScreen(
                      order: order,
                      printedBy: widget.policy.name,
                    ),
                  ),
                );
              } catch (e) {
                if (context.mounted) showError(context, e);
              }
            },
          ),
        );

        final more = <PopupMenuEntry<String>>[];
        for (var i = 0; i < statuses.length; i++) {
          final target = statuses[i];
          more.add(
            PopupMenuItem(
              value: 'status:$i',
              child: Text(
                target == 'delivered'
                    ? 'إكمال الطلب الداخلي'
                    : 'تحويل إلى ${statusLabels[target]}',
              ),
            ),
          );
        }
        final corrections = actions['corrections'] is List
            ? (actions['corrections'] as List).cast<String>()
            : const <String>[];
        if (corrections.isNotEmpty) {
          more.add(
            const PopupMenuItem(
              value: 'correct',
              child: Text('تصحيح إداري للحالة'),
            ),
          );
        }
        if (actions['resolve'] == true) {
          more.add(
            const PopupMenuItem(
              value: 'resolve',
              child: Text('التحقق من نتيجة الإرسال'),
            ),
          );
        }
        // Carrier-deletion control actions (authorized roles only). The order is
        // never deleted or altered; the flag is a monitoring record.
        if (actions['carrierDeletion'] == true) {
          final delState = (o['carrierDeletion'] as Map?)?['state']?.toString();
          if (delState != 'confirmed') {
            more.add(
              const PopupMenuItem(
                value: 'deletion_confirm',
                child: Text('تأكيد حذف الشحنة لدى الشركة'),
              ),
            );
          }
          if (delState != 'needs_review') {
            more.add(
              const PopupMenuItem(
                value: 'deletion_review',
                child: Text('تسجيل إشارة حذف (تحتاج تحقق)'),
              ),
            );
          }
          if (delState != null) {
            more.add(
              const PopupMenuItem(
                value: 'deletion_clear',
                child: Text('إلغاء إشارة حذف الشحنة'),
              ),
            );
          }
        }
        if (isClick &&
            o['providerOrderId'] == null &&
            widget.policy.can('sendToDelivery')) {
          more.add(
            const PopupMenuItem(
              value: 'reconcile',
              child: Text('ربط شحنة Click موجودة'),
            ),
          );
        }

        final actionsCard = VLivePanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sectionTitle('الإجراءات', Icons.bolt_outlined),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: VColors.softBlue,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.timeline_outlined,
                      color: VColors.brand,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'الحالة الحالية: ${stage.stage}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'الخطوة التالية: ${stage.next}',
                            style: const TextStyle(
                              color: VColors.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              AbsorbPointer(
                absorbing: actionBusy,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton(
                      onPressed: () => _openJourney(),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.play_arrow, size: 20),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'متابعة وتجهيز الطلب',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (secondary.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      for (final button in secondary) ...[
                        button,
                        const SizedBox(height: 8),
                      ],
                    ],
                    if (more.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: PopupMenuButton<String>(
                          tooltip: 'إجراءات أخرى',
                          onSelected: (value) {
                            if (value == 'resolve') {
                              _resolveDispatch();
                            } else if (value == 'deletion_confirm') {
                              _reportCarrierDeletion('confirm');
                            } else if (value == 'deletion_review') {
                              _reportCarrierDeletion('review');
                            } else if (value == 'deletion_clear') {
                              _reportCarrierDeletion('clear');
                            } else if (value == 'correct') {
                              _correctStatus(
                                corrections,
                                revision: int.tryParse(
                                  '${o['revision'] ?? ''}',
                                ),
                              );
                            } else if (value == 'reconcile') {
                              _reconcileClick();
                            } else if (value.startsWith('status:')) {
                              final idx =
                                  int.tryParse(value.split(':')[1]) ?? 0;
                              if (idx < statuses.length) {
                                _changeStatus(statuses[idx]);
                              }
                            }
                          },
                          itemBuilder: (_) => more,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: VColors.line),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.more_horiz, size: 18),
                                SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'إجراءات أخرى',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (actionBusy) const LinearProgressIndicator(),
              if (o['dispatchState'] == 'needs_review')
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    o['clickSyncState'] == 'manual_review'
                        ? 'توقّف التحقق التلقائي بعد محاولات محدودة. راجع بوابة شركة التوصيل واربط الشحنة إن وُجدت؛ لا تُعِد الإرسال.'
                        : 'تمت محاولة إرسال الطلب، لكن لم يصل تأكيد نهائي. يجري التحقق من النتيجة، ولا يلزم إعادة الإرسال.',
                    style: const TextStyle(
                      color: VColors.danger,
                      fontWeight: FontWeight.w800,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              if (o['syncError'] != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    o['syncError'].toString(),
                    style: const TextStyle(
                      color: VColors.danger,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              const Text(
                'الحالات القادمة من شركة التوصيل تُحدّث في الخادم، ولا يُسمح بتزويرها يدوياً.',
                style: TextStyle(color: VColors.muted, fontSize: 11),
              ),
            ],
          ),
        );
        final trackingCard = showTracking
            ? VLivePanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _sectionTitle(
                      isClick
                          ? 'حالة الشحنة لدى Click Delivery'
                          : 'تتبع الشحنة',
                      Icons.local_shipping_outlined,
                    ),
                    if (company != null && !isClick) ...[
                      Row(
                        children: [
                          const Icon(
                            Icons.business_outlined,
                            size: 16,
                            color: VColors.muted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              company,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                    ],
                    _shippingStatusBanner(
                      shippingState,
                      shippingLabel,
                      verified: o['clickStatusVerified'] == true,
                      acceptance: o['clickAcceptanceState']?.toString(),
                    ),
                    if (unknownClickStatus) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: VColors.warning.withValues(alpha: .08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: VColors.warning.withValues(alpha: .25),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.help_outline,
                              size: 18,
                              color: VColors.warning,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'وصلت حالة غير معروفة من شركة التوصيل ('
                                '$rawClickStatus) وتحتاج تحققًا. لم تُخمَّن أو تُحوَّل.',
                                style: const TextStyle(
                                  color: VColors.ink,
                                  fontSize: 11.5,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    _trackingVisual(
                      shippingState,
                      hasRawStatus: unknownClickStatus,
                    ),
                    const SizedBox(height: 14),
                    if (policyNumber != null && policyNumber.isNotEmpty)
                      _trackingRow(
                        icon: Icons.confirmation_number_outlined,
                        label: 'رقم البوليصة',
                        value: policyNumber,
                        onCopy: () =>
                            _copy(policyNumber, 'تم نسخ رقم البوليصة'),
                      ),
                    _trackingRow(
                      icon: Icons.cloud_sync_outlined,
                      label: 'آخر تحديث من شركة التوصيل',
                      value: businessDate(
                        o['shippingStatusUpdatedAt'] ?? o['clickStatusDate'],
                      ),
                    ),
                    _trackingRow(
                      icon: Icons.sync,
                      label: 'آخر مزامنة',
                      value: businessDate(o['lastSyncAt']),
                    ),
                    if (o['clickStatusNote'] != null &&
                        o['clickStatusNote'].toString().trim().isNotEmpty)
                      _trackingRow(
                        icon: Icons.sticky_note_2_outlined,
                        label: 'ملاحظة شركة التوصيل',
                        value: o['clickStatusNote'].toString(),
                      ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: canSync && !actionBusy ? _syncClick : null,
                      icon: actionBusy
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync),
                      label: const Text('مزامنة الحالة'),
                    ),
                    if (!canSync)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text(
                          'المزامنة متاحة بعد ربط الشحنة وامتلاك صلاحية الإرسال.',
                          style: TextStyle(color: VColors.muted, fontSize: 11),
                        ),
                      ),
                    if (_syncFeedback != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            Icon(
                              _syncFeedbackOk
                                  ? Icons.check_circle_outline
                                  : Icons.error_outline,
                              size: 16,
                              color: _syncFeedbackOk
                                  ? VColors.aqua
                                  : VColors.danger,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                _syncFeedback!,
                                style: TextStyle(
                                  color: _syncFeedbackOk
                                      ? VColors.aqua
                                      : VColors.danger,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (_syncFeedback != null && !_syncFeedbackOk)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: actionBusy ? null : _syncClick,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('إعادة المحاولة'),
                        ),
                      ),
                    _technicalDetails(o, policyNumber, clickRef),
                  ],
                ),
              )
            : null;
        final timelineCard = VLivePanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sectionTitle('سجل الحركة', Icons.history),
              if (timeline.isEmpty)
                const Text(
                  'لا توجد أحداث مسجلة لهذا الطلب بعد.',
                  style: TextStyle(color: VColors.muted),
                )
              else if (primaryTimeline.isEmpty && !_fullHistory)
                const Text(
                  'لا توجد أحداث رئيسية؛ افتح السجل الكامل للتفاصيل.',
                  style: TextStyle(color: VColors.muted),
                ),
              for (var i = 0; i < visibleTimeline.length; i++)
                _timelineEvent(
                  visibleTimeline[i],
                  last: i == visibleTimeline.length - 1,
                ),
              if (!_fullHistory &&
                  (timeline.length > visibleTimeline.length || _eventsMore))
                TextButton.icon(
                  onPressed: () {
                    setState(() => _fullHistory = true);
                    if (_eventsMore && !_loadingEvents) loadMoreEvents();
                  },
                  icon: const Icon(Icons.expand_more),
                  label: const Text('عرض السجل كاملًا'),
                ),
              if (_fullHistory)
                TextButton(
                  onPressed: () => setState(() => _fullHistory = false),
                  child: const Text('عرض السجل المختصر'),
                ),
              if (_fullHistory && _eventsMore)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: OutlinedButton.icon(
                    onPressed: _loadingEvents ? null : loadMoreEvents,
                    icon: _loadingEvents
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.expand_more),
                    label: const Text('عرض أحداث أقدم'),
                  ),
                ),
            ],
          ),
        );

        return RefreshIndicator(
          onRefresh: () async {
            refresh();
            await request;
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: LiveContent(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 920),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      summary,
                      if (o['carrierAttention'] is Map) ...[
                        const SizedBox(height: 12),
                        _carrierAttentionCard(o),
                      ],
                      if (o['carrierDeletion'] is Map) ...[
                        const SizedBox(height: 12),
                        _deletionAlertCard(o),
                      ],
                      const SizedBox(height: 12),
                      actionsCard,
                      const SizedBox(height: 12),
                      customerCard,
                      if (trackingCard != null) ...[
                        const SizedBox(height: 12),
                        trackingCard,
                      ],
                      const SizedBox(height: 12),
                      timelineCard,
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );

  Future<void> _resolveDispatch() async {
    final reason = TextEditingController(), tracking = TextEditingController();
    String outcome = 'not_created';
    try {
      final decision = await showDialog<Map<String, String>>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialog) => AlertDialog(
            title: const Text('مراجعة الشحنة لدى شركة التوصيل'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'تحقق فعلياً من حساب شركة التوصيل قبل القرار. لا تعِد إرسال الشحنة تلقائياً.',
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: outcome,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'نتيجة مراجعة الشركة',
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'not_created',
                          child: Text('لم تُنشأ شحنة'),
                        ),
                        DropdownMenuItem(
                          value: 'shipment_exists',
                          child: Text('الشحنة موجودة'),
                        ),
                      ],
                      onChanged: (value) =>
                          setDialog(() => outcome = value ?? 'not_created'),
                    ),
                    if (outcome == 'shipment_exists')
                      TextField(
                        controller: tracking,
                        decoration: const InputDecoration(
                          labelText: 'رقم تتبع الشركة',
                        ),
                        textDirection: TextDirection.ltr,
                      ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: reason,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'تفاصيل التحقق / رقم البلاغ (10 أحرف فأكثر)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('رجوع'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, {
                  'outcome': outcome,
                  'reason': reason.text.trim(),
                  'trackingNumber': tracking.text.trim(),
                }),
                child: const Text('حفظ المراجعة'),
              ),
            ],
          ),
        ),
      );
      if (decision != null) {
        if ((decision['reason'] ?? '').length < 10 ||
            (decision['outcome'] == 'shipment_exists' &&
                (decision['trackingNumber'] ?? '').isEmpty)) {
          if (mounted) {
            showError(
              context,
              'أدخل تفاصيل التحقق ورقم التتبع عند وجود الشحنة',
            );
          }
          return;
        }
        await action(
          () => VelnixGateway.instance.resolveDispatchException(
            widget.id,
            outcome: decision['outcome']!,
            reason: decision['reason']!,
            trackingNumber: decision['outcome'] == 'shipment_exists'
                ? decision['trackingNumber']
                : null,
          ),
        );
      }
    } finally {
      reason.dispose();
      tracking.dispose();
    }
  }

  Future<void> _syncClick() async {
    if (actionBusy) return;
    setState(() {
      actionBusy = true;
      _syncFeedback = null;
    });
    try {
      await VelnixGateway.instance.syncClickOrder(widget.id);
      if (mounted) {
        setState(() {
          _syncFeedback = 'تمت مزامنة حالة Click بنجاح.';
          _syncFeedbackOk = true;
        });
        refresh();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _syncFeedback = 'تعذر تحديث حالة Click: $e';
          _syncFeedbackOk = false;
        });
      }
    } finally {
      if (mounted) setState(() => actionBusy = false);
    }
  }

  Future<void> _reconcileClick() async {
    final clickOrderId = TextEditingController(),
        clickOrderRef = TextEditingController(),
        clickClientSerial = TextEditingController(),
        reason = TextEditingController();
    var state = ShippingStatus.awaitingPickup;
    try {
      final decision = await showDialog<Map<String, String>>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialog) => AlertDialog(
            title: const Text('ربط شحنة Click موجودة'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'أدخل رقم البوليصة ومرجع Click (Order_ID) والحالة المؤكدة من البوابة. لن يُنشئ هذا الإجراء شحنة جديدة.',
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: clickOrderId,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'رقم البوليصة في Click (مثال 1318368)',
                      ),
                      textDirection: TextDirection.ltr,
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: clickOrderRef,
                      maxLength: 25,
                      decoration: const InputDecoration(
                        labelText: 'مرجع Click (Order_ID / Client_Serial)',
                      ),
                      textDirection: TextDirection.ltr,
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: clickClientSerial,
                      decoration: const InputDecoration(
                        labelText: 'كود التاجر الأصلي الكامل (اختياري)',
                      ),
                      textDirection: TextDirection.ltr,
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<ShippingStatus>(
                      initialValue: state,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'حالة الشحنة المؤكدة',
                      ),
                      items: [
                        for (final value in ShippingStatus.values)
                          DropdownMenuItem(
                            value: value,
                            child: Text(value.label),
                          ),
                      ],
                      onChanged: (value) =>
                          setDialog(() => state = value ?? state),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: reason,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'مرجع التحقق / سبب الربط (10 أحرف فأكثر)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('رجوع'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, {
                  'clickOrderId': clickOrderId.text.trim(),
                  'clickOrderRef': clickOrderRef.text.trim(),
                  'clickClientSerial': clickClientSerial.text.trim(),
                  'shippingStatus': state.name,
                  'reason': reason.text.trim(),
                }),
                child: const Text('ربط الشحنة'),
              ),
            ],
          ),
        ),
      );
      if (decision != null) {
        final ref = decision['clickOrderRef'] ?? '';
        if (!RegExp(
              r'^[0-9]{1,20}$',
            ).hasMatch(decision['clickOrderId'] ?? '') ||
            ref.isEmpty ||
            ref.length > 25 ||
            (decision['reason'] ?? '').length < 10) {
          if (mounted) {
            showError(
              context,
              'أدخل رقم البوليصة ومرجع Click (حتى 25 حرفاً) وسبب الربط (10 أحرف فأكثر)',
            );
          }
          return;
        }
        await action(
          () => VelnixGateway.instance.reconcileClickShipment(
            widget.id,
            clickOrderId: decision['clickOrderId']!,
            clickOrderRef: ref,
            clickClientSerial: (decision['clickClientSerial'] ?? '').isEmpty
                ? null
                : decision['clickClientSerial'],
            shippingStatus: decision['shippingStatus']!,
            reason: decision['reason']!,
          ),
        );
      }
    } finally {
      clickOrderId.dispose();
      clickOrderRef.dispose();
      clickClientSerial.dispose();
      reason.dispose();
    }
  }

  /// Records a carrier-deletion monitoring flag from the order detail actions.
  /// `confirm` is the documented human confirmation; `review` records a
  /// suspicion; `clear` removes a previous flag. It never deletes the order or
  /// changes its status, amounts, `deliveryAccepted` or history.
  Future<void> _reportCarrierDeletion(String actionName) async {
    if (actionName == 'clear') {
      await action(
        () => VelnixGateway.instance.reportCarrierDeletion(
          widget.id,
          action: 'clear',
        ),
      );
      return;
    }
    final confirmed = actionName == 'confirm';
    final reason = TextEditingController();
    final note = TextEditingController();
    final chosen = await showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          confirmed ? 'تأكيد حذف الشحنة لدى الشركة' : 'تسجيل إشارة حذف',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              confirmed
                  ? 'يُسجَّل الطلب كمحذوف مؤكد لدى شركة التوصيل بعد مطابقة كشف الحساب. '
                        'لا يُحذف الطلب من Velnix، ولا تتغيّر حالته أو مبالغه أو تصنيف قبوله.'
                  : 'يُسجَّل الطلب كإشارة حذف «تحتاج تحققًا» ولا يُحتسب ضمن المحذوف المؤكد. '
                        'استخدم هذا الخيار عند وجود اشتباه دون تأكيد من الشركة.',
              style: const TextStyle(fontSize: 12, color: VColors.muted),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reason,
              autofocus: true,
              maxLength: 200,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'السبب / المصدر *',
                hintText: 'مثال: مطابقة كشف حساب الشركة بتاريخ ...',
              ),
            ),
            TextField(
              controller: note,
              maxLength: 300,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'ملاحظة (اختياري)',
                hintText: 'رقم مرجع المطابقة أو تفاصيل إضافية',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('تراجع'),
          ),
          FilledButton(
            onPressed: () {
              final text = reason.text.trim();
              if (text.length < 3) {
                showError(ctx, 'اذكر السبب أو المصدر (3 أحرف على الأقل)');
                return;
              }
              Navigator.pop(ctx, {'reason': text, 'note': note.text.trim()});
            },
            child: Text(confirmed ? 'تأكيد الحذف' : 'تسجيل الإشارة'),
          ),
        ],
      ),
    );
    reason.dispose();
    note.dispose();
    if (chosen == null) return;
    await action(
      () => VelnixGateway.instance.reportCarrierDeletion(
        widget.id,
        action: actionName,
        reason: chosen['reason'],
        note: chosen['note'],
      ),
    );
  }

  /// Authorized administrative correction (general manager only). The target
  /// list comes from the server DTO and never includes carrier/Click states.
  Future<void> _correctStatus(List<String> targets, {int? revision}) async {
    if (targets.isEmpty) return;
    final reason = TextEditingController();
    final chosen = await showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          var target = targets.first;
          return AlertDialog(
            title: const Text('تصحيح إداري للحالة'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'للطلبات الداخلية فقط. لن يغيّر هذا الإجراء حالة شركة التوصيل ولن يرسل شحنة.',
                  style: TextStyle(fontSize: 12, color: VColors.muted),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: target,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'الحالة الهدف'),
                  items: [
                    for (final t in targets)
                      DropdownMenuItem(
                        value: t,
                        child: Text(statusLabels[t] ?? t),
                      ),
                  ],
                  onChanged: (v) => setLocal(() => target = v ?? targets.first),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reason,
                  autofocus: true,
                  maxLength: 300,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'سبب التصحيح *',
                    hintText: 'مثال: تصحيح إدخال خاطئ بعد مراجعة الطلب',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('تراجع'),
              ),
              FilledButton(
                onPressed: () {
                  final text = reason.text.trim();
                  if (text.length < 3) {
                    showError(ctx, 'أدخل سبب التصحيح (3 أحرف على الأقل)');
                    return;
                  }
                  Navigator.pop(ctx, {'status': target, 'reason': text});
                },
                child: const Text('تطبيق التصحيح'),
              ),
            ],
          );
        },
      ),
    );
    reason.dispose();
    if (chosen == null) return;
    await action(
      () => VelnixGateway.instance.correctStatus(
        widget.id,
        chosen['status']!,
        reason: chosen['reason']!,
        revision: revision,
      ),
    );
  }

  /// Sends ONE eligible order to its assigned carrier from its current
  /// internal status (req 1 — individual send, no 'ready' prerequisite).
  /// The server keeps the internal status untouched and guards duplicates.
  Future<void> _dispatchOrder(String companyLabel) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأكيد الإرسال'),
        content: Text(
          'سيتم إرسال هذا الطلب فعليًا إلى $companyLabel من حالته الداخلية '
          'الحالية دون تغييرها. لا تُعد الإرسال إذا كان الطلب قيد المعالجة.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    if (approved != true) return;
    await action(() => VelnixGateway.instance.dispatch(widget.id));
  }

  Future<void> _changeStatus(String target) async {
    if (target == 'cancelled' || target == 'delivered') {
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            target == 'delivered'
                ? 'تأكيد إكمال الطلب الداخلي'
                : 'تأكيد إلغاء الطلب',
          ),
          content: Text(
            target == 'delivered'
                ? 'سيُسجّل إكمال الطلب داخلياً بحالة نهائية. تأكد من تسليمه؛ هذا الإجراء لا يمثل تأكيد شركة توصيل.'
                : 'سيتم وضع الطلب بحالة ملغي مع الاحتفاظ بسجل الطلب. المدير العام قادر على تصحيح الحالة إدارياً عند الحاجة.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('تراجع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                target == 'delivered' ? 'تأكيد الإكمال' : 'تأكيد الإلغاء',
              ),
            ),
          ],
        ),
      );
      if (yes != true) return;
    }
    await action(() => VelnixGateway.instance.updateStatus(widget.id, target));
  }
}

/// Compact stage/next-step summary rendered on the actions card.
class _StageSummary {
  const _StageSummary({required this.stage, required this.next});
  final String stage;
  final String next;
}

class _OrderDetailSkeleton extends StatelessWidget {
  const _OrderDetailSkeleton();
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(16),
    child: LiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SkeletonCard(height: 150),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, box) => box.maxWidth < 980
                ? Column(
                    children: [
                      const _SkeletonCard(height: 330),
                      const SizedBox(height: 12),
                      const _SkeletonCard(height: 300),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 3,
                        child: const _SkeletonCard(height: 500),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: const _SkeletonCard(height: 400),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    ),
  );
}

class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard({required this.height});
  final double height;
  @override
  Widget build(BuildContext context) => VLivePanel(
    child: Container(
      height: height,
      decoration: BoxDecoration(
        color: VColors.softBlue,
        borderRadius: BorderRadius.circular(12),
      ),
    ),
  );
}

class LiveOrderForm extends StatefulWidget {
  const LiveOrderForm({
    super.key,
    required this.policy,
    required this.onSaved,
    this.onBack,
    this.initial,
  });
  final SessionPolicy policy;
  final ValueChanged<String?> onSaved;
  final VoidCallback? onBack;
  final Map<String, dynamic>? initial;
  @override
  State<LiveOrderForm> createState() => _LiveOrderFormState();
}

class _LiveOrderFormState extends State<LiveOrderForm> {
  final form = GlobalKey<FormState>();
  final inputs = <String, TextEditingController>{};
  bool busy = false;
  bool _dirty = false;
  String? city;
  bool _leaving = false;
  OrderType _orderType = OrderType.normal;
  String? _pageId;
  String? _companyId;
  // Pages (+ the employee's allowed subset) and companies are loaded once.
  List<Map<String, dynamic>> allowedPages = [];
  List<Map<String, dynamic>> companies = [];
  bool _optionsLoading = true;
  String? _optionsError;

  /// Shown when a stored default (company or page) can no longer be used, so the
  /// employee knows why the field was left for a manual choice.
  String? _defaultNotice;
  final String _requestKey = List.generate(
    5,
    (_) => Random.secure().nextInt(1 << 30).toRadixString(36).padLeft(6, '0'),
  ).join();
  late String paymentMethod =
      widget.initial?['paymentMethod']?.toString() ?? 'عند الاستلام';
  // Quantity is hidden in the client form but kept in the payload (Click needs
  // Ord_Quantity). Default 1 for new orders; legacy orders keep their value.
  late final int _quantity =
      int.tryParse(widget.initial?['quantity']?.toString() ?? '1') ?? 1;
  final names = const {
    'customer': 'اسم المستلم',
    'phone': 'رقم الهاتف',
    'extraPhone': 'هاتف إضافي',
    'city': 'المحافظة',
    'area': 'المنطقة',
    'address': 'العنوان التفصيلي',
    'description': 'وصف محتويات الطلب',
    'amount': 'المبلغ (دينار أردني)',
    'note': 'ملاحظات',
  };
  @override
  void initState() {
    super.initState();
    city = widget.initial?['city']?.toString();
    _orderType = OrderTypeUI.fromWire(widget.initial?['orderType']);
    _pageId = widget.initial?['pageId']?.toString();
    _companyId = widget.initial?['companyId']?.toString();
    for (final key in names.keys) {
      inputs[key] = TextEditingController(
        text: widget.initial?[key]?.toString() ?? '',
      );
    }
    _loadOptions();
  }

  Future<void> _loadOptions() async {
    try {
      final pagesResult = await VelnixGateway.instance.allowedPages();
      final companiesResult = await VelnixGateway.instance.companies();
      // Administration defaults for a NEW order only (administration setting).
      // An edited order never applies them: its stored page/company win.
      String? defaultCompanyId;
      String? defaultPageId;
      if (widget.initial == null) {
        try {
          final settings = await VelnixGateway.instance.settings(fresh: true);
          defaultCompanyId = settings['defaultCompanyId']?.toString();
          defaultPageId = settings['defaultPageId']?.toString();
        } catch (_) {
          // Settings are optional; the form still works without a default.
        }
      }
      if (!mounted) return;
      final pages = (pagesResult['items'] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final comps = companiesResult
          .where((c) => c['enabled'] == true && c['archived'] != true)
          .toList();
      // A stored default that is disabled/archived/deleted (company) or not
      // allowed/active for this employee (page) is NEVER preselected; the field
      // stays for a manual choice and a clear reason is shown.
      String? notice;
      if (defaultCompanyId != null &&
          defaultCompanyId.isNotEmpty &&
          !comps.any((c) => c['id']?.toString() == defaultCompanyId)) {
        notice =
            'الشركة الافتراضية المحفوظة لم تعد متاحة؛ اختر شركة من القائمة.';
        defaultCompanyId = null;
      }
      if (defaultPageId != null &&
          defaultPageId.isNotEmpty &&
          !pages.any((p) => p['id']?.toString() == defaultPageId)) {
        notice = pages.isEmpty
            ? 'لا توجد صفحات مسموحة لحسابك؛ راجع المدير.'
            : 'الصفحة الافتراضية المحفوظة غير متاحة لحسابك؛ اختر صفحة من القائمة.';
        defaultPageId = null;
      }
      setState(() {
        allowedPages = pages;
        companies = comps;
        // Preselect only for a new order, only while the field is still empty (a
        // manual choice made before the options arrived always wins), and only
        // when the value is genuinely enabled/allowed.
        if (widget.initial == null) {
          if ((_companyId == null || _companyId!.isEmpty) &&
              defaultCompanyId != null &&
              defaultCompanyId.isNotEmpty) {
            _companyId = defaultCompanyId;
          }
          if ((_pageId == null || _pageId!.isEmpty) &&
              defaultPageId != null &&
              defaultPageId.isNotEmpty) {
            _pageId = defaultPageId;
          }
        }
        _defaultNotice = notice;
        _optionsLoading = false;
        _optionsError = null;
        // Keep the edited order's page visible even if it is now archived.
        if (_pageId != null &&
            _pageId!.isNotEmpty &&
            !pages.any((p) => p['id']?.toString() == _pageId)) {
          pages.insert(0, {
            'id': _pageId,
            'name': widget.initial?['pageName'] ?? 'صفحة الطلب',
          });
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _optionsLoading = false;
          _optionsError = '$e';
        });
      }
    }
  }

  @override
  void dispose() {
    for (final c in inputs.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _showAmount =>
      widget.initial == null ||
      widget.policy.viewAmounts ||
      widget.initial?['createdBy'] == widget.policy.id;
  String normalizedNumber(String value) {
    const ar = '٠١٢٣٤٥٦٧٨٩', fa = '۰۱۲۳۴۵۶۷۸۹';
    return value.replaceAllMapped(RegExp(r'[٠-٩۰-۹٫]'), (m) {
      final v = m.group(0)!;
      if (v == '٫') return '.';
      final a = ar.indexOf(v), f = fa.indexOf(v);
      return (a >= 0 ? a : f).toString();
    });
  }

  Future<void> _leave() async {
    if (_leaving) return;
    if (_dirty && !await confirmDiscardChanges(context)) return;
    if (!mounted) return;
    _leaving = true;
    _dirty = false;
    if (widget.onBack != null) {
      widget.onBack!();
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> save() async {
    if (!form.currentState!.validate() || busy) return;
    if (_pageId == null || _pageId!.isEmpty) {
      showError(context, 'اختر الصفحة الإلكترونية أولاً');
      return;
    }
    setState(() => busy = true);
    final map = <String, dynamic>{
      for (final k in names.keys)
        k: k == 'city' ? (city ?? '') : inputs[k]!.text.trim(),
      'paymentMethod': paymentMethod,
      'orderType': _orderType.wire,
      'pageId': _pageId,
      if (_companyId != null && _companyId!.isNotEmpty) 'companyId': _companyId,
    };
    map['phone'] = normalizedNumber(map['phone']!.toString());
    map['extraPhone'] = normalizedNumber(map['extraPhone']!.toString());
    map['quantity'] = _quantity;
    try {
      if (_showAmount) {
        map['amount'] = double.parse(
          normalizedNumber(inputs['amount']!.text.trim()),
        );
      } else {
        map.remove('amount');
      }
      String? savedId = widget.initial?['id']?.toString();
      if (widget.initial == null) {
        final created = await VelnixGateway.instance.createOrder({
          ...map,
          'requestKey': _requestKey,
        });
        savedId = created['id']?.toString() ?? savedId;
      } else {
        await VelnixGateway.instance.updateOrder(
          widget.initial!['id'].toString(),
          {...map, 'revision': widget.initial!['revision'] ?? 0},
        );
      }
      if (mounted) {
        _dirty = false;
        // Show the real serial number in the success message when available.
        String message = 'تم حفظ الطلب';
        final newId = widget.initial == null ? savedId : null;
        if (newId != null && newId.isNotEmpty) {
          try {
            final fetched = await VelnixGateway.instance.order(
              newId,
              fresh: true,
            );
            final number = fetched['order']?['orderNumber']?.toString();
            if (number != null && number.isNotEmpty) {
              message = 'تم حفظ الطلب — رقم الطلب $number';
            }
          } catch (_) {
            // The number is a courtesy; saving already succeeded.
          }
        }
        if (mounted) {
          showSuccess(context, message);
          widget.onSaved(savedId);
        }
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String _label(String key) =>
      '${names[key]}${['extraPhone', 'note', 'address'].contains(key) ? ' (اختياري)' : ' *'}';

  /// Order type, electronic page and delivery company selectors. These three
  /// drive the server contract, so they are shown before the free-text fields.
  Widget _optionsPanel() => VLivePanel(
    child: LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 620;
        final width = wide ? (box.maxWidth - 16) / 2 : box.maxWidth;
        if (_optionsLoading) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: width,
                  child: DropdownButtonFormField<OrderType>(
                    initialValue: _orderType,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'نوع الطلب *'),
                    items: [
                      for (final t in OrderType.values)
                        DropdownMenuItem(value: t, child: Text(t.label)),
                    ],
                    onChanged: (v) => setState(() {
                      _orderType = v ?? OrderType.normal;
                      _dirty = true;
                    }),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: FormField<String>(
                    initialValue: _pageId,
                    validator: (_) => (_pageId == null || _pageId!.isEmpty)
                        ? 'اختر الصفحة الإلكترونية'
                        : null,
                    builder: (field) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DropdownButtonFormField<String>(
                          key: ValueKey(
                            'page-${_pageId ?? ''}-${allowedPages.length}',
                          ),
                          initialValue: _pageId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'الصفحة الإلكترونية *',
                          ),
                          items: [
                            for (final p in allowedPages)
                              DropdownMenuItem(
                                value: p['id']?.toString(),
                                child: Text(
                                  p['name']?.toString() ?? '',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: allowedPages.isEmpty
                              ? null
                              : (v) {
                                  setState(() {
                                    _pageId = v;
                                    _defaultNotice = null;
                                    _dirty = true;
                                  });
                                  field.didChange(v);
                                },
                        ),
                        if (field.hasError || allowedPages.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6, right: 12),
                            child: Text(
                              allowedPages.isEmpty
                                  ? 'لا توجد صفحات مسموحة لحسابك؛ راجع المدير.'
                                  : field.errorText!,
                              style: const TextStyle(
                                color: VColors.danger,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('company-${_companyId ?? ''}'),
                    initialValue: _companyId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'شركة التوصيل (اختياري)',
                    ),
                    items: [
                      const DropdownMenuItem<String>(
                        value: null,
                        child: Text('بدون شركة الآن'),
                      ),
                      for (final c in companies)
                        DropdownMenuItem(
                          value: c['id']?.toString(),
                          child: Text(
                            c['name']?.toString() ?? '',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _companyId = v;
                      _defaultNotice = null;
                      _dirty = true;
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'اختيار الشركة لا يُرسل الشحنة؛ الإرسال خطوة مستقلة لاحقًا.',
              style: TextStyle(color: VColors.muted, fontSize: 11.5),
            ),
            if (_defaultNotice != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 16,
                      color: VColors.warning,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _defaultNotice!,
                        style: const TextStyle(
                          color: VColors.warning,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (_optionsError != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'تعذر تحميل الصفحات والشركات: $_optionsError',
                      style: const TextStyle(
                        color: VColors.danger,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      setState(() => _optionsLoading = true);
                      _loadOptions();
                    },
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
              ),
          ],
        );
      },
    ),
  );

  /// Optional paste import: the employee pastes a free-text order, reviews the
  /// suggested field values, then applies them. Nothing is parsed on the server
  /// and nothing is saved automatically.
  Widget _pastePanel() => VLivePanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Icon(
                      Icons.content_paste_go_outlined,
                      size: 18,
                      color: VColors.brand,
                    ),
                  ),
                  const TextSpan(text: '  لصق رسالة طلب (اختياري)'),
                ],
              ),
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            TextButton.icon(
              onPressed: _importFromPaste,
              icon: const Icon(Icons.auto_fix_high, size: 18),
              label: const Text('توزيع على الحقول'),
            ),
          ],
        ),
        const Text(
          'مثال: أحمد محمد، 0791234567، عمان، خلدا، طقم شرعي أسود، 30',
          style: TextStyle(color: VColors.muted, fontSize: 11.5),
        ),
      ],
    ),
  );

  Future<void> _importFromPaste() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('لصق رسالة الطلب'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 4,
          maxLength: 600,
          decoration: const InputDecoration(
            hintText: 'الصق نص رسالة الطلب هنا',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('توزيع'),
          ),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    final suggestion = suggestOrderFields(text);
    final confirmed = await _confirmSuggestion(suggestion);
    if (confirmed != true || !mounted) return;
    setState(() {
      if (suggestion['customer'] != null) {
        inputs['customer']!.text = suggestion['customer']!;
      }
      if (suggestion['phone'] != null) {
        inputs['phone']!.text = suggestion['phone']!;
      }
      if (suggestion['city'] != null &&
          jordanGovernorates.contains(suggestion['city'])) {
        city = suggestion['city'];
      }
      if (suggestion['area'] != null) {
        inputs['area']!.text = suggestion['area']!;
      }
      if (suggestion['description'] != null) {
        inputs['description']!.text = suggestion['description']!;
      }
      if (suggestion['amount'] != null) {
        inputs['amount']!.text = suggestion['amount']!;
      }
      _dirty = true;
    });
    if (mounted) {
      showSuccess(context, 'راجع القيم قبل الحفظ.');
    }
  }

  Future<bool?> _confirmSuggestion(Map<String, String> suggestion) =>
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('مراجعة القيم المستخرجة'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'لن تُستبدل أي قيمة أدخلتها إلا بعد موافقتك. راجع القيم:',
                  style: TextStyle(color: VColors.muted, fontSize: 12),
                ),
                const SizedBox(height: 8),
                for (final e in suggestion.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('${names[e.key] ?? e.key}: ${e.value}'),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تطبيق'),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: widget.onBack == null && !_dirty,
    onPopInvokedWithResult: (didPop, result) async {
      if (didPop) return;
      await _leave();
    },
    child: Scaffold(
      appBar: widget.initial == null
          ? null
          : AppBar(
              leading: BackButton(onPressed: _leave),
              title: const Text('تعديل الطلب'),
            ),
      body: SingleChildScrollView(
        child: LiveContent(
          child: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.initial == null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        BackButton(onPressed: _leave),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            'إضافة طلب جديد',
                            style: Theme.of(context).textTheme.headlineSmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                _optionsPanel(),
                const SizedBox(height: 12),
                _pastePanel(),
                const SizedBox(height: 12),
                VLivePanel(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final wide = box.maxWidth >= 620;
                      final width = wide
                          ? (box.maxWidth - 16) / 2
                          : box.maxWidth;
                      return Wrap(
                        spacing: 16,
                        runSpacing: 12,
                        children: [
                          SizedBox(
                            width: width,
                            child: FormField<String>(
                              validator: (_) => city == null || city!.isEmpty
                                  ? 'اختر المحافظة'
                                  : null,
                              builder: (field) => Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  DropdownMenu<String>(
                                    initialSelection: city,
                                    requestFocusOnTap: true,
                                    enableFilter: true,
                                    expandedInsets: EdgeInsets.zero,
                                    label: const Text('المحافظة *'),
                                    dropdownMenuEntries: [
                                      for (final governorate
                                          in jordanGovernorates)
                                        DropdownMenuEntry(
                                          value: governorate,
                                          label: governorate,
                                        ),
                                      if (city != null &&
                                          !jordanGovernorates.contains(city))
                                        DropdownMenuEntry(
                                          value: city!,
                                          label: '${city!} (قيمة قديمة)',
                                        ),
                                    ],
                                    onSelected: (value) {
                                      setState(() {
                                        city = value;
                                        _dirty = true;
                                      });
                                      field.didChange(value);
                                    },
                                  ),
                                  if (field.hasError)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: 6,
                                        right: 12,
                                      ),
                                      child: Text(
                                        field.errorText!,
                                        style: const TextStyle(
                                          color: VColors.danger,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          for (final entry in names.entries)
                            if (entry.key != 'city' &&
                                (entry.key != 'amount' || _showAmount))
                              SizedBox(
                                width: width,
                                child: TextFormField(
                                  controller: inputs[entry.key],
                                  onChanged: (_) =>
                                      setState(() => _dirty = true),
                                  textDirection:
                                      [
                                        'phone',
                                        'extraPhone',
                                        'amount',
                                      ].contains(entry.key)
                                      ? TextDirection.ltr
                                      : TextDirection.rtl,
                                  maxLength: const {
                                    'customer': 120,
                                    'phone': 10,
                                    'extraPhone': 10,
                                    'city': 80,
                                    'area': 120,
                                    'address': 240,
                                    'description': 500,
                                    'note': 600,
                                    'amount': 11,
                                  }[entry.key],
                                  keyboardType: entry.key == 'amount'
                                      ? const TextInputType.numberWithOptions(
                                          decimal: true,
                                        )
                                      : entry.key.toLowerCase().contains(
                                          'phone',
                                        )
                                      ? TextInputType.phone
                                      : TextInputType.text,
                                  inputFormatters:
                                      entry.key == 'phone' ||
                                          entry.key == 'extraPhone'
                                      ? [
                                          FilteringTextInputFormatter.allow(
                                            RegExp(r'[0-9]'),
                                          ),
                                          LengthLimitingTextInputFormatter(10),
                                        ]
                                      : entry.key == 'amount'
                                      ? [
                                          FilteringTextInputFormatter.allow(
                                            RegExp(r'[0-9٠-٩۰-۹.٫]'),
                                          ),
                                        ]
                                      : null,
                                  decoration: InputDecoration(
                                    labelText: _label(entry.key),
                                    hintText:
                                        entry.key == 'phone' ||
                                            entry.key == 'extraPhone'
                                        ? '10 أرقام إنجليزية'
                                        : null,
                                  ),
                                  maxLines:
                                      entry.key == 'note' ||
                                          entry.key == 'description'
                                      ? 2
                                      : 1,
                                  validator: (v) {
                                    if (![
                                          'note',
                                          'extraPhone',
                                          'address',
                                        ].contains(entry.key) &&
                                        (v == null || v.trim().isEmpty)) {
                                      return 'الحقل مطلوب';
                                    }
                                    if (entry.key == 'phone' ||
                                        entry.key == 'extraPhone') {
                                      final phone = (v ?? '').replaceAll(
                                        RegExp(r'[^0-9]'),
                                        '',
                                      );
                                      if (phone.isNotEmpty &&
                                          !RegExp(
                                            r'^[0-9]{10}$',
                                          ).hasMatch(phone)) {
                                        return 'أدخل 10 أرقام إنجليزية فقط';
                                      }
                                    }
                                    if (entry.key == 'amount') {
                                      final text = normalizedNumber(v ?? '');
                                      final amount = double.tryParse(text);
                                      if (!RegExp(
                                            r'^\d+(?:\.\d{1,3})?$',
                                          ).hasMatch(text) ||
                                          amount == null ||
                                          !amount.isFinite ||
                                          amount < 0 ||
                                          amount > 1000000) {
                                        return 'أدخل مبلغاً صالحاً حتى ثلاث منازل عشرية';
                                      }
                                    }
                                    return null;
                                  },
                                ),
                              ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: busy ? null : save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(busy ? 'جارٍ الحفظ...' : 'حفظ الطلب'),
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
