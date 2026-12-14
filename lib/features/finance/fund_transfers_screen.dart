// Bank Fund Transfer (contra entry) — money moved between the trust's own
// accounts. Never income, never expense: it only shifts balance. Expenses
// can be linked to a transfer to show how that money was used.
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/auth/role_auth.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/native_file_saver.dart';
import 'finance_common.dart';
import 'package:saksham_app/core/ui/ui.dart';

const kTransferStatuses = ['COMPLETED', 'PENDING', 'FAILED', 'CANCELLED'];
Color transferColor(String s) => s == 'COMPLETED' ? kGreen : s == 'PENDING' ? kAmber : kRed;
String titleCase(String s) => s.isEmpty ? s : s[0] + s.substring(1).toLowerCase();

// ── period filter shared with the Fund Utilization report ─────────────
enum PeriodMode { month, year, financialYear, custom, all }

class PeriodFilter {
  PeriodMode mode = PeriodMode.month;
  DateTime anchor = DateTime(DateTime.now().year, DateTime.now().month);
  DateTimeRange? custom;

  /// Indian financial year (April–March) that contains [anchor].
  int get fyStart => anchor.month >= 4 ? anchor.year : anchor.year - 1;

  DateTimeRange? get range => switch (mode) {
    PeriodMode.month => DateTimeRange(start: DateTime(anchor.year, anchor.month), end: DateTime(anchor.year, anchor.month + 1).subtract(const Duration(seconds: 1))),
    PeriodMode.year => DateTimeRange(start: DateTime(anchor.year), end: DateTime(anchor.year + 1).subtract(const Duration(seconds: 1))),
    PeriodMode.financialYear => DateTimeRange(start: DateTime(fyStart, 4), end: DateTime(fyStart + 1, 4).subtract(const Duration(seconds: 1))),
    PeriodMode.custom => custom,
    PeriodMode.all => null,
  };

  String get label => switch (mode) {
    PeriodMode.month => DateFormat('MMMM yyyy').format(anchor),
    PeriodMode.year => '${anchor.year}',
    PeriodMode.financialYear => 'FY $fyStart-${(fyStart + 1) % 100}',
    PeriodMode.custom => custom == null ? 'Custom range' : '${fmtDate(custom!.start)} – ${fmtDate(custom!.end)}',
    PeriodMode.all => 'All time',
  };

  Map<String, String> get params {
    final r = range;
    return r == null ? {} : {'from': r.start.toUtc().toIso8601String(), 'to': r.end.toUtc().toIso8601String()};
  }
}

class PeriodBar extends StatelessWidget {
  const PeriodBar({super.key, required this.p, required this.onChanged});
  final PeriodFilter p;
  final VoidCallback onChanged;
  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final years = [for (var y = now.year + 1; y >= 2023; y--) y];
    return Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
      FilterBox<PeriodMode>(width: 160, value: p.mode, onChanged: (v) async {
        if (v == null) return;
        if (v == PeriodMode.custom) {
          final r = await showDateRangePicker(context: context, firstDate: DateTime(2020), lastDate: DateTime(2100), initialDateRange: p.custom);
          if (r == null) return;
          p.custom = DateTimeRange(start: r.start, end: DateTime(r.end.year, r.end.month, r.end.day, 23, 59, 59));
        }
        p.mode = v;
        onChanged();
      }, items: const [
        DropdownMenuItem(value: PeriodMode.month, child: Text('Monthly')),
        DropdownMenuItem(value: PeriodMode.year, child: Text('Yearly')),
        DropdownMenuItem(value: PeriodMode.financialYear, child: Text('Financial year')),
        DropdownMenuItem(value: PeriodMode.custom, child: Text('Custom range')),
        DropdownMenuItem(value: PeriodMode.all, child: Text('All time')),
      ]),
      if (p.mode == PeriodMode.month)
        FilterBox<int>(width: 140, value: p.anchor.month, onChanged: (v) { p.anchor = DateTime(p.anchor.year, v ?? 1); onChanged(); },
            items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text(DateFormat('MMMM').format(DateTime(2000, m))))]),
      if (p.mode == PeriodMode.month || p.mode == PeriodMode.year)
        FilterBox<int>(width: 100, value: p.anchor.year, onChanged: (v) { p.anchor = DateTime(v ?? now.year, p.anchor.month); onChanged(); },
            items: [for (final y in years) DropdownMenuItem(value: y, child: Text('$y'))]),
      if (p.mode == PeriodMode.financialYear)
        FilterBox<int>(width: 140, value: p.fyStart, onChanged: (v) { p.anchor = DateTime(v ?? now.year, 4); onChanged(); },
            items: [for (final y in years) DropdownMenuItem(value: y, child: Text('FY $y-${(y + 1) % 100}'))]),
      if (p.mode == PeriodMode.custom)
        DateRangeBox(range: p.custom, onChanged: (r) { if (r == null) { p.mode = PeriodMode.all; } p.custom = r; onChanged(); }),
    ]);
  }
}

// ══════════════════════════════════════════════════════════════════════
class FundTransfersScreen extends StatefulWidget {
  const FundTransfersScreen({super.key});
  @override
  State<FundTransfersScreen> createState() => _FundTransfersScreenState();
}

class _FundTransfersScreenState extends State<FundTransfersScreen> {
  final _period = PeriodFilter();
  String _search = '';
  String? _account, _category, _status;
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _summary = {};
  List<Map<String, dynamic>> _rows = [];
  List<BankAccount> _accounts = [];
  List<String> _categories = [];

  @override
  void initState() {
    super.initState();
    _load();
    apiClient.get('/expenses/categories').then((r) {
      if (mounted) setState(() => _categories = unwrapList(r).map((c) => asStr(c['label'])).toList());
    }).catchError((_) {});
  }

  Map<String, String> get _params => {
    ..._period.params,
    if (_search.trim().isNotEmpty) 'search': _search.trim(),
    if (_account != null) 'accountId': _account!,
    if (_category != null) 'fundCategory': _category!,
    if (_status != null) 'status': _status!,
  };

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final rows = <Map<String, dynamic>>[];
      for (var page = 1; ; page++) {
        final r = await apiClient.get('/fund-transfers', params: {..._params, 'limit': '100', 'page': '$page'});
        final l = unwrapList(r);
        rows.addAll(l);
        final inner = r['data'];
        final meta = (r['meta'] as Map?) ?? (inner is Map ? inner['meta'] as Map? : null);
        if (meta?['hasNext'] != true || l.isEmpty) break;
      }
      final s = (unwrap(await apiClient.get('/fund-transfers/summary', params: _params)) as Map).cast<String, dynamic>();
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _summary = s;
        _accounts = ((s['accounts'] as List?) ?? const []).whereType<Map>().map((m) => BankAccount(m.cast<String, dynamic>())).toList();
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = ApiClient.errorMessage(e); });
    }
  }

  Future<void> _openForm([Map<String, dynamic>? t]) async {
    final ok = await showAppSheet<bool>(context: context, builder: (_) => FundTransferForm(accounts: _accounts, categories: _categories, existing: t));
    if (ok == true) _load();
  }

  Future<void> _openDetail(Map<String, dynamic> t) async {
    final changed = await showAppSheet<bool>(context: context, builder: (_) => FundTransferDetail(id: asStr(t['id'])));
    if (changed == true) _load();
  }

  Future<void> _manageAccounts() async {
    await showAppSheet<void>(context: context, builder: (_) => const BankAccountsSheet());
    _load();
  }

  // ── exports ─────────────────────────────────────────────────────────
  static const _headers = ['Transfer ID', 'Date', 'From', 'To', 'Amount', 'Fund Category', 'Purpose', 'Mode', 'UTR', 'Status', 'Utilized', 'Remaining', 'Entered By'];
  List<Object?> _row(Map<String, dynamic> t) => [t['transferNo'], fmtDateTime(parseDate(t['date'])), (t['fromAccount'] as Map?)?['name'], (t['toAccount'] as Map?)?['name'],
    asInt(t['amount']), t['fundCategory'] ?? '', t['purpose'], modeLabel(asStr(t['paymentMode'])), t['utr'] ?? '', titleCase(asStr(t['status'])),
    asInt(t['utilized']), asInt(t['remaining']), t['enteredBy'] ?? ''];

  Future<Uint8List> _pdf() {
    int sum(String k) => _rows.where((t) => t['status'] == 'COMPLETED').fold(0, (a, t) => a + asInt(t[k]));
    return buildTablePdf(
      title: 'Bank Fund Transfers · ${_period.label}',
      subtitle: 'Internal transfers between the trust’s own accounts — excluded from income and expense totals.',
      summary: [
        ('Total transferred', inr(asInt(_summary['totalTransferred']))), ('Utilized', inr(asInt(_summary['totalUtilized']))),
        ('Remaining', inr(asInt(_summary['remaining']))), ('Current a/c', inr(asInt(_summary['currentBalance']))),
        ('Savings a/c', inr(asInt(_summary['savingsBalance']))), ('Combined', inr(asInt(_summary['combinedBalance']))),
      ],
      headers: _headers,
      rows: [for (final t in _rows) [for (final c in _row(t)) c is int ? inr(c) : '${c ?? ''}']],
      totals: ['Total (completed)', '', '', '', inr(sum('amount')), '', '', '', '', '', inr(sum('utilized')), inr(sum('remaining')), ''],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _summary;
    return Scaffold(
      body: Column(children: [
        FinanceHeader(
          title: 'Bank Fund Transfer',
          subtitle: '${asInt(s['transferCount'])} transfers · ${_period.label}',
          actions: [
            HeaderIconButton(icon: Icons.account_balance_outlined, tooltip: 'Bank accounts & opening balances', onTap: _manageAccounts),
            HeaderIconButton(icon: Icons.table_view_outlined, tooltip: 'Export to Excel', onTap: () => exportExcel(context,
                filename: 'SKET_Fund_Transfers.xlsx', sheet: 'Transfers', headers: _headers, rows: [for (final t in _rows) _row(t)])),
            HeaderIconButton(icon: Icons.picture_as_pdf_outlined, tooltip: 'Download PDF', onTap: () => downloadPdf(context, 'SKET_Fund_Transfers.pdf', _pdf)),
            HeaderIconButton(icon: Icons.print_outlined, tooltip: 'Print report', onTap: () => printPdf(context, 'SKET_Fund_Transfers', _pdf)),
            HeaderIconButton(icon: Icons.add_rounded, tooltip: 'New transfer', primary: true, onTap: _accounts.length < 2 ? null : () => _openForm()),
          ],
          bottom: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            PeriodBar(p: _period, onChanged: () { setState(() {}); _load(); }),
            const SizedBox(height: 10),
            Wrap(spacing: 10, runSpacing: 10, children: [
              SearchBox(hint: 'Transfer ID or UTR', width: 210, onChanged: (v) { _search = v; _load(); }),
              FilterBox<String?>(width: 180, value: _account, onChanged: (v) { setState(() => _account = v); _load(); }, items: [
                const DropdownMenuItem(value: null, child: Text('All bank accounts')),
                for (final a in _accounts) DropdownMenuItem(value: a.id, child: Text(a.name)),
              ]),
              FilterBox<String?>(width: 180, value: _category, onChanged: (v) { setState(() => _category = v); _load(); }, items: [
                const DropdownMenuItem(value: null, child: Text('All fund categories')),
                for (final c in _categories) DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis)),
              ]),
              FilterBox<String?>(width: 150, value: _status, onChanged: (v) { setState(() => _status = v); _load(); }, items: [
                const DropdownMenuItem(value: null, child: Text('All statuses')),
                for (final st in kTransferStatuses) DropdownMenuItem(value: st, child: Text(titleCase(st))),
              ]),
            ]),
          ]),
        ),
        Expanded(child: _error != null
          ? ListView(children: [ErrorState(message: 'Could not load transfers. $_error', onRetry: _load)])
          : RefreshIndicator(onRefresh: _load, color: kOrange, child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 40),
              children: [
                if (_loading) const LinearProgressIndicator(minHeight: 2, color: kOrange),
                StatGrid(children: [
                  StatCard(label: 'Total Funds Transferred', value: inr(asInt(s['totalTransferred'])), icon: Icons.swap_horiz_rounded, color: kSky,
                      onTap: () { setState(() => _status = 'COMPLETED'); _load(); }, selected: _status == 'COMPLETED'),
                  StatCard(label: 'Total Funds Utilized', value: inr(asInt(s['totalUtilized'])), icon: Icons.shopping_bag_outlined, color: kOrange),
                  StatCard(label: 'Remaining Transferred Funds', value: inr(asInt(s['remaining'])), icon: Icons.savings_outlined, color: kGreen),
                  StatCard(label: 'Current Account Balance', value: inr(asInt(s['currentBalance'])), icon: Icons.account_balance_outlined, color: kViolet,
                      onTap: () { setState(() => _account = _accounts.where((a) => a.type == 'CURRENT').map((a) => a.id).firstOrNull); _load(); }),
                  StatCard(label: 'Savings Account Balance', value: inr(asInt(s['savingsBalance'])), icon: Icons.account_balance_wallet_outlined, color: kViolet,
                      onTap: () { setState(() => _account = _accounts.where((a) => a.type == 'SAVINGS').map((a) => a.id).firstOrNull); _load(); }),
                  StatCard(label: 'Combined Bank Balance', value: inr(asInt(s['combinedBalance'])), icon: Icons.account_tree_outlined, color: kAmber,
                      hint: 'Transfers don’t change this', onTap: () { setState(() => _account = null); _load(); }),
                  StatCard(label: 'Total Number of Transfers', value: '${asInt(s['transferCount'])}', icon: Icons.tag_rounded, color: kSky,
                      onTap: () { setState(() { _status = null; _account = null; _category = null; }); _load(); }),
                ]),
                const SizedBox(height: 14),
                if (!_loading && _rows.isEmpty)
                  EmptyState(icon: Icons.swap_horiz_rounded, title: 'No transfers in ${_period.label}',
                      message: 'Record money moved between the Current and Savings accounts here — not in Expenses.',
                      actionLabel: 'New Transfer', onAction: _accounts.length < 2 ? null : () => _openForm())
                else
                  FinanceTable(
                    numeric: const {4, 8, 9},
                    columns: const ['Transfer ID', 'Date', 'From → To', 'Fund Category', 'Amount', 'Purpose', 'UTR', 'Status', 'Utilized', 'Remaining', ''],
                    rows: [
                      for (final t in _rows) [
                        InkWell(onTap: () => _openDetail(t), child: cellText(context, asStr(t['transferNo']), bold: true, color: kOrange700)),
                        cellText(context, fmtDate(parseDate(t['date']))),
                        cellText(context, '${(t['fromAccount'] as Map?)?['name']} → ${(t['toAccount'] as Map?)?['name']}'),
                        cellText(context, asStr(t['fundCategory']).isEmpty ? '—' : asStr(t['fundCategory'])),
                        cellText(context, inr(asInt(t['amount'])), bold: true),
                        SizedBox(width: 180, child: Text(asStr(t['purpose']), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                        cellText(context, asStr(t['utr']).isEmpty ? '—' : asStr(t['utr'])),
                        StatusPill(titleCase(asStr(t['status'])), transferColor(asStr(t['status']))),
                        cellText(context, inr(asInt(t['utilized']))),
                        cellText(context, inr(asInt(t['remaining'])), bold: true, color: asInt(t['remaining']) > 0 ? kGreen : null),
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(tooltip: 'Utilization & history', icon: const Icon(Icons.donut_large_outlined, size: 19, color: kOrange), onPressed: () => _openDetail(t)),
                          if (t['status'] != 'CANCELLED')
                            IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined, size: 19), onPressed: () => _openForm(t)),
                        ]),
                      ],
                    ],
                  ),
              ],
            ))),
      ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════
// Entry form
// ══════════════════════════════════════════════════════════════════════
class FundTransferForm extends StatefulWidget {
  const FundTransferForm({super.key, required this.accounts, required this.categories, this.existing});
  final List<BankAccount> accounts;
  final List<String> categories;
  final Map<String, dynamic>? existing;
  @override
  State<FundTransferForm> createState() => _FundTransferFormState();
}

class _FundTransferFormState extends State<FundTransferForm> {
  late final e = widget.existing;
  late final _amount = TextEditingController(text: e == null ? '' : '${e!['amount']}');
  late final _purpose = TextEditingController(text: asStr(e?['purpose']));
  late final _utr = TextEditingController(text: asStr(e?['utr']));
  late final _remarks = TextEditingController(text: asStr(e?['remarks']));
  late DateTime _date = parseDate(e?['date']) ?? DateTime.now();
  late String? _from = e?['fromAccountId'] as String? ?? widget.accounts.where((a) => a.type == 'CURRENT').map((a) => a.id).firstOrNull;
  late String? _to = e?['toAccountId'] as String? ?? widget.accounts.where((a) => a.type == 'SAVINGS').map((a) => a.id).firstOrNull;
  late String? _category = e?['fundCategory'] as String?;
  late String _mode = asStr(e?['paymentMode']).isEmpty ? 'NEFT' : asStr(e?['paymentMode']);
  late String _status = asStr(e?['status']).isEmpty ? 'COMPLETED' : asStr(e?['status']);
  String? _doc, _docName;
  bool _busy = false;

  Future<void> _pickDoc() async {
    final r = await FilePicker.platform.pickFiles(withData: true, type: FileType.custom, allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png']);
    final f = r?.files.firstOrNull;
    if (f?.bytes == null) return;
    if (f!.bytes!.length > 4 * 1024 * 1024) { if (mounted) AppToast.error(context, 'File too large', detail: 'Max 4 MB'); return; }
    final mime = f.extension?.toLowerCase() == 'pdf' ? 'application/pdf' : 'image/${f.extension?.toLowerCase() == 'png' ? 'png' : 'jpeg'}';
    setState(() { _doc = 'data:$mime;base64,${base64Encode(f.bytes!)}'; _docName = f.name; });
  }

  Future<void> _save() async {
    final amt = int.tryParse(_amount.text.replaceAll(',', '').trim()) ?? 0;
    if (_from == null || _to == null) return AppToast.error(context, 'Choose both bank accounts');
    if (_from == _to) return AppToast.error(context, 'From and To accounts must be different');
    if (amt <= 0) return AppToast.error(context, 'Enter the transfer amount');
    if (_purpose.text.trim().isEmpty) return AppToast.error(context, 'Enter the purpose of transfer');
    setState(() => _busy = true);
    final body = {
      'date': _date.toUtc().toIso8601String(), 'fromAccountId': _from, 'toAccountId': _to, 'amount': amt,
      'fundCategory': _category, 'purpose': _purpose.text.trim(), 'paymentMode': _mode,
      'utr': _utr.text.trim(), 'remarks': _remarks.text.trim(), 'status': _status,
      if (_doc != null) 'document': _doc, if (_docName != null) 'documentName': _docName,
    };
    try {
      final r = e == null ? await apiClient.post('/fund-transfers', body) : await apiClient.put('/fund-transfers/${e!['id']}', body);
      if (!mounted) return;
      queuedForApproval(r)
          ? AppToast.warning(context, 'Submitted for Super Admin approval')
          : AppToast.success(context, e == null ? 'Transfer recorded' : 'Transfer updated', detail: asStr((unwrap(r) as Map?)?['transferNo']));
      Navigator.pop(context, true);
    } catch (err) {
      if (mounted) { setState(() => _busy = false); apiError(context, err, 'Couldn’t save the transfer'); }
    }
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration deco(String l) => InputDecoration(labelText: l, isDense: true, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)));
    final accItems = [for (final a in widget.accounts) DropdownMenuItem(value: a.id, child: Text(a.name))];
    Widget two(Widget a, Widget b) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: a), const SizedBox(width: 10), Expanded(child: b)]);
    return SafeArea(child: Padding(
      padding: EdgeInsets.fromLTRB(18, 16, 18, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text(e == null ? 'New Fund Transfer' : 'Edit ${e!['transferNo']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text(e == null ? 'Transfer ID is generated automatically · entered by ${currentLoggedInRole?.name ?? 'Admin'}'
            : 'Changes are kept in the audit history', style: TextStyle(color: context.textSub, fontSize: 12.5)),
        const SizedBox(height: 14),
        InkWell(
          onTap: () async {
            final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 1)));
            if (d == null || !mounted) return;
            final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_date));
            setState(() => _date = DateTime(d.year, d.month, d.day, t?.hour ?? _date.hour, t?.minute ?? _date.minute));
          },
          child: InputDecorator(decoration: deco('Transfer date & time'), child: Text(fmtDateTime(_date)))),
        const SizedBox(height: 10),
        two(DropdownButtonFormField<String>(value: _from, isExpanded: true, decoration: deco('From bank account'), items: accItems, onChanged: (v) => setState(() => _from = v)),
            DropdownButtonFormField<String>(value: _to, isExpanded: true, decoration: deco('To bank account'), items: accItems, onChanged: (v) => setState(() => _to = v))),
        const SizedBox(height: 10),
        two(TextField(controller: _amount, keyboardType: TextInputType.number, decoration: deco('Transfer amount (₹)')),
            DropdownButtonFormField<String?>(value: widget.categories.contains(_category) ? _category : null, isExpanded: true, decoration: deco('Fund category'), items: [
              const DropdownMenuItem(value: null, child: Text('— General —')),
              for (final c in widget.categories) DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis)),
            ], onChanged: (v) => setState(() => _category = v))),
        const SizedBox(height: 10),
        TextField(controller: _purpose, maxLines: 2, decoration: deco('Purpose of transfer')),
        const SizedBox(height: 10),
        two(DropdownButtonFormField<String>(value: _mode, decoration: deco('Payment mode'), items: [
              for (final m in const ['NEFT', 'RTGS', 'IMPS', 'UPI', 'BANK_TRANSFER', 'CHEQUE']) DropdownMenuItem(value: m, child: Text(modeLabel(m))),
            ], onChanged: (v) => setState(() => _mode = v ?? _mode)),
            TextField(controller: _utr, decoration: deco('Transaction ref / UTR'))),
        const SizedBox(height: 10),
        two(DropdownButtonFormField<String>(value: _status, decoration: deco('Transaction status'), items: [
              for (final st in kTransferStatuses) DropdownMenuItem(value: st, child: Text(titleCase(st))),
            ], onChanged: (v) => setState(() => _status = v ?? _status)),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: _pickDoc, icon: const Icon(Icons.attach_file_rounded, size: 18),
              label: Text(_docName ?? (e?['hasDocument'] == true ? 'Replace document' : 'Supporting document'), overflow: TextOverflow.ellipsis))),
        const SizedBox(height: 10),
        TextField(controller: _remarks, maxLines: 2, decoration: deco('Remarks')),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: kSky.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
          child: const Text('An internal transfer is not an expense. Record what the money is spent on in Expenses and link it to this Transfer ID.',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ),
        const SizedBox(height: 14),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: kOrange, minimumSize: const Size.fromHeight(46)),
          onPressed: _busy ? null : _save,
          child: _busy ? const AppSpinner(size: 18, color: Colors.white) : Text(e == null ? 'Save Transfer' : 'Save Changes', style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      ])),
    ));
  }
}

// ══════════════════════════════════════════════════════════════════════
// Detail: utilization, linked expenses, audit history, cancel
// ══════════════════════════════════════════════════════════════════════
class FundTransferDetail extends StatefulWidget {
  const FundTransferDetail({super.key, required this.id});
  final String id;
  @override
  State<FundTransferDetail> createState() => _FundTransferDetailState();
}

class _FundTransferDetailState extends State<FundTransferDetail> {
  Map<String, dynamic>? _t;
  List<Map<String, dynamic>> _history = [];
  String? _error;
  bool _changed = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final r = await Future.wait([apiClient.get('/fund-transfers/${widget.id}'), apiClient.get('/fund-transfers/${widget.id}/history')]);
      if (mounted) setState(() { _t = (unwrap(r[0]) as Map).cast<String, dynamic>(); _history = unwrapList(r[1]); });
    } catch (e) {
      if (mounted) setState(() => _error = ApiClient.errorMessage(e));
    }
  }

  Future<void> _cancel() async {
    final t = _t!;
    var queued = false;
    final ok = await AppConfirm.show(context, title: 'Cancel ${t['transferNo']}?',
      message: 'The transfer is kept in the history but no longer counts in balances or summaries.',
      confirmLabel: 'Cancel transfer', busyLabel: 'Cancelling…',
      onConfirm: () async => queued = queuedForApproval(await apiClient.post('/fund-transfers/${t['id']}/cancel', {})),
      errorText: (e) => ApiClient.errorMessage(e));
    if (!ok || !mounted) return;
    queued ? AppToast.warning(context, 'Submitted for Super Admin approval') : AppToast.success(context, 'Transfer cancelled');
    _changed = true;
    _load();
  }

  Future<void> _document() async {
    try {
      final d = (unwrap(await apiClient.get('/fund-transfers/${widget.id}/document')) as Map).cast<String, dynamic>();
      final s = asStr(d['document']);
      final i = s.indexOf('base64,');
      if (i < 0) return;
      final mime = s.substring(5, s.indexOf(';'));
      await NativeFileSaver.saveBytes(asStr(d['documentName']).isEmpty ? 'transfer-document' : asStr(d['documentName']), base64Decode(s.substring(i + 7)), mime);
    } catch (e) {
      if (mounted) apiError(context, e, 'Couldn’t open the document');
    }
  }

  Future<Uint8List> _pdf() {
    final t = _t!;
    final ex = ((t['expenses'] as List?) ?? const []).whereType<Map>().toList();
    return buildTablePdf(
      title: 'Fund Utilization · ${t['transferNo']}',
      subtitle: '${fmtDateTime(parseDate(t['date']))} · ${(t['fromAccount'] as Map)['name']} → ${(t['toAccount'] as Map)['name']} · ${t['purpose']}',
      summary: [('Transferred', inr(asInt(t['amount']))), ('Utilized', inr(asInt(t['utilized']))), ('Remaining', inr(asInt(t['remaining']))), ('UTR', asStr(t['utr']).isEmpty ? '—' : asStr(t['utr']))],
      headers: ['Voucher', 'Date', 'Category', 'Paid To', 'Purpose', 'Status', 'Amount'],
      rows: [for (final e in ex) [asStr(e['voucherNo']), fmtDate(parseDate(e['date'])), asStr((e['category'] as Map?)?['label']), asStr(e['paidTo']), asStr(e['purpose']), titleCase(asStr(e['status'])), inr(asInt(e['amount']))]],
      totals: ['Total utilized', '', '', '', '', '', inr(asInt(t['utilized']))],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) { if (!did) Navigator.pop(context, _changed); },
      child: SafeArea(child: Padding(padding: const EdgeInsets.all(18), child: _error != null
        ? Text('Could not load: $_error')
        : t == null
          ? const SizedBox(height: 160, child: Center(child: AppSpinner(size: 22, color: kOrange)))
          : SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Expanded(child: Text(asStr(t['transferNo']), style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800))),
                StatusPill(titleCase(asStr(t['status'])), transferColor(asStr(t['status']))),
              ]),
              Text('${fmtDateTime(parseDate(t['date']))} · ${(t['fromAccount'] as Map)['name']} → ${(t['toAccount'] as Map)['name']}',
                  style: TextStyle(color: context.textSub, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(asStr(t['purpose'])),
              if (asStr(t['remarks']).isNotEmpty) Text(asStr(t['remarks']), style: TextStyle(color: context.textHint, fontSize: 12.5)),
              const SizedBox(height: 12),
              StatGrid(children: [
                StatCard(label: 'Transferred', value: inr(asInt(t['amount'])), icon: Icons.swap_horiz_rounded, color: kSky),
                StatCard(label: 'Utilized', value: inr(asInt(t['utilized'])), icon: Icons.shopping_bag_outlined, color: kOrange),
                StatCard(label: 'Remaining', value: inr(asInt(t['remaining'])), icon: Icons.savings_outlined, color: kGreen),
              ]),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: asInt(t['amount']) == 0 ? 0 : (asInt(t['utilized']) / asInt(t['amount'])).clamp(0, 1).toDouble(),
                minHeight: 8, borderRadius: BorderRadius.circular(6), color: kOrange, backgroundColor: context.surface2),
              const SizedBox(height: 14),
              Text('Expenses paid from this transfer (${t['expenseCount']})', style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              for (final e in ((t['expenses'] as List?) ?? const []).whereType<Map>())
                ListTile(
                  dense: true, contentPadding: EdgeInsets.zero,
                  title: Text('${e['paidTo']} · ${(e['category'] as Map?)?['label'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('${e['voucherNo']} · ${fmtDate(parseDate(e['date']))}${e['status'] != 'COMPLETED' ? ' · ${titleCase(asStr(e['status']))}' : ''}'),
                  trailing: Text(inr(asInt(e['amount'])), style: const TextStyle(fontWeight: FontWeight.w800, color: kOrange700)),
                ),
              if (((t['expenses'] as List?) ?? const []).isEmpty)
                Text('None yet. When recording an expense, pick this Transfer ID in “Spent from fund transfer”.', style: TextStyle(color: context.textHint)),
              const SizedBox(height: 14),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(onPressed: () => downloadPdf(context, 'Fund_Utilization_${asStr(t['transferNo']).replaceAll('/', '-')}.pdf', _pdf),
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 18), label: const Text('Utilization report')),
                OutlinedButton.icon(onPressed: () => printPdf(context, asStr(t['transferNo']), _pdf),
                    icon: const Icon(Icons.print_outlined, size: 18), label: const Text('Print')),
                if (t['document'] != null || t['documentName'] != null)
                  OutlinedButton.icon(onPressed: _document, icon: const Icon(Icons.attach_file_rounded, size: 18), label: const Text('Document')),
                if (t['status'] != 'CANCELLED')
                  OutlinedButton.icon(onPressed: _cancel, style: OutlinedButton.styleFrom(foregroundColor: kRed),
                      icon: const Icon(Icons.block_rounded, size: 18), label: const Text('Cancel transfer')),
              ]),
              const SizedBox(height: 14),
              const Text('Audit history', style: TextStyle(fontWeight: FontWeight.w800)),
              for (final h in _history)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text(
                  '${fmtDateTime(parseDate(h['at']))} · ${titleCase(asStr(h['action']))}${h['by'] != null ? ' by ${h['by']}' : ''}'
                  '${h['action'] == 'UPDATE' ? _diff(h['old'], h['new']) : ''}',
                  style: TextStyle(fontSize: 12.5, color: context.textSub))),
            ])))),
    );
  }

  String _diff(Object? o, Object? n) {
    if (o is! Map || n is! Map) return '';
    const keys = ['amount', 'date', 'fromAccountId', 'toAccountId', 'purpose', 'utr', 'status', 'fundCategory', 'paymentMode'];
    final ch = [for (final k in keys) if ('${o[k]}' != '${n[k]}' && n[k] != null) '$k: ${o[k] ?? '—'} → ${n[k]}'];
    return ch.isEmpty ? '' : ' (${ch.join('; ')})';
  }
}

// ══════════════════════════════════════════════════════════════════════
// Bank accounts: opening balances, adjustments, add account
// ══════════════════════════════════════════════════════════════════════
class BankAccountsSheet extends StatefulWidget {
  const BankAccountsSheet({super.key});
  @override
  State<BankAccountsSheet> createState() => _BankAccountsSheetState();
}

class _BankAccountsSheetState extends State<BankAccountsSheet> {
  List<BankAccount>? _accounts;

  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    try { final a = await fetchBankAccounts(all: true); if (mounted) setState(() => _accounts = a); } catch (e) { if (mounted) apiError(context, e, 'Couldn’t load accounts'); }
  }

  Future<void> _edit([BankAccount? a]) async {
    final name = TextEditingController(text: a?.name ?? '');
    final bank = TextEditingController(text: a?.bankName ?? '');
    final acno = TextEditingController(text: a?.accountNumber ?? '');
    final open = TextEditingController(text: '${a?.openingBalance ?? 0}');
    final adj = TextEditingController(text: '${a?.adjustments ?? 0}');
    var type = a?.type ?? 'CURRENT';
    final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setSt) => AlertDialog(
      title: Text(a == null ? 'Add bank account' : 'Edit ${a.name}'),
      content: SizedBox(width: 380, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: const InputDecoration(labelText: 'Account name')),
        DropdownButtonFormField<String>(value: type, decoration: const InputDecoration(labelText: 'Type'), items: const [
          DropdownMenuItem(value: 'CURRENT', child: Text('Current')), DropdownMenuItem(value: 'SAVINGS', child: Text('Savings')),
          DropdownMenuItem(value: 'OTHER', child: Text('Other')),
        ], onChanged: (v) => setSt(() => type = v ?? type)),
        TextField(controller: bank, decoration: const InputDecoration(labelText: 'Bank name')),
        TextField(controller: acno, decoration: const InputDecoration(labelText: 'Account number')),
        TextField(controller: open, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Opening balance (₹)')),
        TextField(controller: adj, keyboardType: const TextInputType.numberWithOptions(signed: true),
            decoration: const InputDecoration(labelText: 'Deposits / adjustments (₹, ± to match passbook)')),
      ]))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    )));
    if (ok != true) return;
    final body = {'name': name.text.trim(), 'type': type, 'bankName': bank.text.trim(), 'accountNumber': acno.text.trim(),
      'openingBalance': int.tryParse(open.text.trim()) ?? 0, 'adjustments': int.tryParse(adj.text.trim()) ?? 0};
    try {
      final r = a == null ? await apiClient.post('/bank-accounts', body) : await apiClient.put('/bank-accounts/${a.id}', body);
      if (!mounted) return;
      queuedForApproval(r) ? AppToast.warning(context, 'Submitted for Super Admin approval') : AppToast.success(context, 'Account saved');
      _load();
    } catch (e) {
      if (mounted) apiError(context, e, 'Couldn’t save the account');
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(child: Padding(padding: const EdgeInsets.all(18), child: Column(
    mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        const Expanded(child: Text('Bank accounts', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        TextButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Add')),
      ]),
      Text('Balance = opening + adjustments + transfers in − transfers out − expenses paid from the account.',
          style: TextStyle(color: context.textSub, fontSize: 12.5)),
      const SizedBox(height: 10),
      if (_accounts == null) const SizedBox(height: 100, child: Center(child: AppSpinner(size: 22, color: kOrange))),
      for (final a in _accounts ?? <BankAccount>[])
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.account_balance_outlined, color: kOrange),
          title: Text(a.name, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text('${titleCase(a.type)}${a.bankName.isNotEmpty ? ' · ${a.bankName}' : ''} · opening ${inr(a.openingBalance)}'
              '${a.adjustments != 0 ? ' · adj ${inr(a.adjustments)}' : ''}'),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(inr(a.balance), style: const TextStyle(fontWeight: FontWeight.w800)),
            IconButton(icon: const Icon(Icons.edit_outlined, size: 19), onPressed: () => _edit(a)),
          ]),
        ),
    ])));
}

// ══════════════════════════════════════════════════════════════════════
// Correct an expense that was really an internal transfer.
// ══════════════════════════════════════════════════════════════════════
Future<bool> showReclassifyExpense(BuildContext context, {required String expenseId, required String voucherNo, required int amount}) async {
  List<BankAccount> accounts;
  try { accounts = await fetchBankAccounts(); } catch (e) { if (context.mounted) apiError(context, e, 'Couldn’t load bank accounts'); return false; }
  if (!context.mounted) return false;
  String? from = accounts.where((a) => a.type == 'CURRENT').map((a) => a.id).firstOrNull;
  String? to = accounts.where((a) => a.type == 'SAVINGS').map((a) => a.id).firstOrNull;
  final reason = TextEditingController();
  final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setSt) => AlertDialog(
    title: Text('Reclassify $voucherNo as internal transfer'),
    content: SizedBox(width: 400, child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text('${inr(amount)} will move out of expense totals and be recorded as a Bank Fund Transfer. '
          'The original voucher is kept (marked Reclassified) so history is not lost.', style: const TextStyle(fontSize: 13)),
      const SizedBox(height: 10),
      DropdownButtonFormField<String>(value: from, decoration: const InputDecoration(labelText: 'From account'),
          items: [for (final a in accounts) DropdownMenuItem(value: a.id, child: Text(a.name))], onChanged: (v) => setSt(() => from = v)),
      DropdownButtonFormField<String>(value: to, decoration: const InputDecoration(labelText: 'To account'),
          items: [for (final a in accounts) DropdownMenuItem(value: a.id, child: Text(a.name))], onChanged: (v) => setSt(() => to = v)),
      TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (optional)')),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
      FilledButton(onPressed: from == null || to == null || from == to ? null : () => Navigator.pop(ctx, true), child: const Text('Reclassify')),
    ],
  )));
  if (ok != true || !context.mounted) return false;
  try {
    final r = await apiClient.post('/fund-transfers/reclassify-expense/$expenseId', {'fromAccountId': from, 'toAccountId': to, 'reason': reason.text.trim()});
    if (!context.mounted) return false;
    if (queuedForApproval(r)) { AppToast.warning(context, 'Submitted for Super Admin approval'); return false; }
    AppToast.success(context, 'Reclassified', detail: 'Now transfer ${(unwrap(r) as Map?)?['transferNo'] ?? ''}');
    return true;
  } catch (e) {
    if (context.mounted) apiError(context, e, 'Couldn’t reclassify');
    return false;
  }
}
