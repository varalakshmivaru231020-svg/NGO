// Staff → Monthly Payroll Dashboard. One screen for: what is payable this
// month, what has been paid, and who is still owed (this month and earlier).
// Data comes from /payroll, which reads the same salary months the staff
// profile uses, so the two never disagree.
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../core/auth/role_auth.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../donations/presentation/receipt_generator.dart' show fetchOrgSettings;
import '../staff/staff_model.dart';
import '../staff/presentation/staff_salary_pdf.dart';
import 'finance_common.dart';
import 'package:saksham_app/core/ui/ui.dart';

const _tabs = ['All Staff', 'Fully Paid', 'Partially Paid', 'Unpaid', 'Pending Salary', 'Payment History'];
const _tabStatus = {1: 'PAID', 2: 'PARTIAL', 3: 'UNPAID'};

Color payColor(String s) => s == 'PAID' ? kGreen : s == 'PARTIAL' ? kAmber : kRed;
String payLabel(String s) => s == 'PAID' ? 'Paid' : s == 'PARTIAL' ? 'Partial' : 'Unpaid';

class PayrollScreen extends StatefulWidget {
  const PayrollScreen({super.key});
  @override
  State<PayrollScreen> createState() => _PayrollScreenState();
}

class _PayrollScreenState extends State<PayrollScreen> {
  int _tab = 0;
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  String _search = '';
  String? _designation;
  DateTimeRange? _range;

  bool _loading = true;
  String? _error;
  Map<String, dynamic> _summary = {};
  List<String> _designations = [];
  List<Map<String, dynamic>> _rows = [];
  Map<String, dynamic> _pending = {};
  List<Map<String, dynamic>> _payments = [];

  String get _monthKey => DateFormat('yyyy-MM').format(_month);
  String get _monthLabel => DateFormat('MMMM yyyy').format(_month);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final res = await Future.wait([
        apiClient.get('/payroll', params: {'month': _monthKey}),
        apiClient.get('/payroll/pending'),
        apiClient.get('/payroll/payments', params: {
          if (_range == null) 'month': _monthKey,
          if (_range != null) 'from': _range!.start.toUtc().toIso8601String(),
          if (_range != null) 'to': _range!.end.toUtc().toIso8601String(),
        }),
      ]);
      final m = (unwrap(res[0]) as Map).cast<String, dynamic>();
      if (!mounted) return;
      setState(() {
        _summary = (m['summary'] as Map).cast<String, dynamic>();
        _designations = (m['designations'] as List).map((e) => '$e').toList();
        _rows = (m['rows'] as List).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
        _pending = (unwrap(res[1]) as Map).cast<String, dynamic>();
        _payments = unwrapList(res[2]);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _loading = false; _error = ApiClient.errorMessage(e); });
    }
  }

  bool _match(Map<String, dynamic> r) {
    final s = _search.trim().toLowerCase();
    final staff = (r['staff'] as Map?) ?? r;
    return (s.isEmpty || asStr(staff['name']).toLowerCase().contains(s) || asStr(staff['staffCode']).toLowerCase().contains(s)) &&
        (_designation == null || staff['designation'] == _designation);
  }

  List<Map<String, dynamic>> get _tableRows =>
      _rows.where(_match).where((r) => !_tabStatus.containsKey(_tab) || r['status'] == _tabStatus[_tab]).toList();
  List<Map<String, dynamic>> get _pendingRows =>
      ((_pending['rows'] as List?) ?? const []).whereType<Map>().map((e) => e.cast<String, dynamic>()).where(_match).toList();
  List<Map<String, dynamic>> get _paymentRows => _payments.where(_match).toList();

  Future<void> _pickMonth() async {
    final years = [for (var y = DateTime.now().year + 1; y >= 2023; y--) y];
    var y = _month.year;
    final picked = await showAppSheet<DateTime>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setSt) =>
      Padding(padding: const EdgeInsets.all(18), child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          const Expanded(child: Text('Select payroll month', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
          SizedBox(width: 110, child: FilterBox<int>(value: y, items: [for (final v in years) DropdownMenuItem(value: v, child: Text('$v'))],
              onChanged: (v) => setSt(() => y = v ?? y))),
        ]),
        const SizedBox(height: 14),
        GridView.count(shrinkWrap: true, crossAxisCount: 4, childAspectRatio: 2.2, mainAxisSpacing: 8, crossAxisSpacing: 8, children: [
          for (var m = 1; m <= 12; m++)
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                backgroundColor: y == _month.year && m == _month.month ? kOrange.withValues(alpha: 0.12) : null,
                side: BorderSide(color: y == _month.year && m == _month.month ? kOrange : ctx.border)),
              onPressed: () => Navigator.pop(ctx, DateTime(y, m)),
              child: Text(DateFormat('MMM').format(DateTime(2000, m)), style: TextStyle(color: ctx.textPrimary, fontWeight: FontWeight.w700)),
            ),
        ]),
      ]))));
    if (picked != null) { setState(() => _month = picked); _load(); }
  }

  // ── actions ─────────────────────────────────────────────────────────
  Future<void> _recordPayment({required String staffId, required String name, required String month, required int balance, bool remaining = false}) async {
    final done = await showAppSheet<bool>(context: context,
        builder: (_) => SalaryPaymentSheet(staffId: staffId, name: name, month: month, balance: balance, payRemaining: remaining));
    if (done == true) _load();
  }

  void _history(String staffId, String name) => showAppSheet<void>(context: context, builder: (_) => _StaffHistorySheet(staffId: staffId, name: name));

  Future<void> _wageSlip(Map<String, dynamic> r) async {
    final salaryId = r['salaryId'];
    if (salaryId == null) {
      AppToast.info(context, 'No wage slip yet', detail: 'Record a payment or add the month in the staff profile first.');
      return;
    }
    await downloadPdf(context, 'Payslip_${asStr(r['name']).replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}_${r['month']}.pdf', () async {
      final res = await Future.wait([apiClient.get('/staff/${r['staffId']}'), apiClient.get('/staff/salaries/$salaryId')]);
      final staff = StaffMember.fromJson((unwrap(res[0]) as Map).cast<String, dynamic>());
      final sal = StaffSalary.fromJson((unwrap(res[1]) as Map).cast<String, dynamic>());
      return buildStaffPayslipPdf(staff: staff, salary: sal, org: await fetchOrgSettings());
    });
  }

  Future<void> _void(Map<String, dynamic> p) async {
    final ctrl = TextEditingController();
    final ok = await AppConfirm.show(context,
      title: 'Void this payment?',
      message: '${inr(asInt(p['amount']))} paid to ${(p['staff'] as Map)['name']} for ${p['month']} will be cancelled and the '
          'balance becomes pending again. The entry stays in the history as voided.',
      confirmLabel: 'Void payment', busyLabel: 'Voiding…');
    if (!ok || !mounted) return;
    final reason = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Reason for voiding'),
      content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(hintText: 'e.g. entered twice, wrong amount')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Void')),
      ],
    ));
    if (reason == null || reason.isEmpty || !mounted) return;
    try {
      final r = await apiClient.post('/payroll/payments/${p['id']}/void', {'reason': reason});
      if (!mounted) return;
      queuedForApproval(r) ? AppToast.warning(context, 'Submitted for Super Admin approval') : AppToast.success(context, 'Payment voided');
      _load();
    } catch (e) {
      if (mounted) apiError(context, e, 'Couldn’t void the payment');
    }
  }

  Future<void> _postExpense(Map<String, dynamic> p) async {
    try {
      final r = await apiClient.post('/payroll/payments/${p['id']}/post-expense', {});
      if (!mounted) return;
      queuedForApproval(r) ? AppToast.warning(context, 'Submitted for Super Admin approval')
          : AppToast.success(context, 'Posted to Expenses', detail: asStr((unwrap(r) as Map?)?['voucherNo']));
      _load();
    } catch (e) {
      if (mounted) apiError(context, e, 'Couldn’t post to expenses');
    }
  }

  // ── exports ─────────────────────────────────────────────────────────
  static const _payHeaders = ['Staff ID', 'Staff Name', 'Designation', 'Basic', 'Allowances', 'Deductions', 'Net Salary', 'Paid', 'Balance', 'Status', 'Payment Date', 'Payment Mode'];
  List<Object?> _payExcelRow(Map<String, dynamic> r) => [r['staffCode'], r['name'], r['designation'], asInt(r['basic']), asInt(r['allowances']),
    asInt(r['deductions']), asInt(r['net']), asInt(r['paid']), asInt(r['balance']), payLabel(asStr(r['status'])),
    fmtDate(parseDate(r['lastPaidOn'])), r['lastPaymentMode'] == null ? '' : modeLabel(asStr(r['lastPaymentMode']))];

  ({String title, List<String> headers, List<List<Object?>> rows, List<String>? totals}) _report() {
    if (_tab == 4) {
      final rows = _pendingRows;
      return (title: 'Pending Salary (all months)', headers: ['Month', 'Staff ID', 'Staff Name', 'Designation', 'Net Salary', 'Paid', 'Balance', 'Status'],
        rows: [for (final r in rows) [salaryMonthLabel(asStr(r['month'])), r['staffCode'], r['name'], r['designation'], asInt(r['net']), asInt(r['paid']), asInt(r['balance']), payLabel(asStr(r['status']))]],
        totals: ['Total', '', '', '', inr(rows.fold(0, (a, r) => a + asInt(r['net']))), inr(rows.fold(0, (a, r) => a + asInt(r['paid']))), inr(rows.fold(0, (a, r) => a + asInt(r['balance']))), '']);
    }
    if (_tab == 5) {
      final rows = _paymentRows;
      return (title: 'Salary Payment History', headers: ['Date', 'Staff ID', 'Staff Name', 'Salary Month', 'Amount', 'Mode', 'Reference', 'Entered By', 'Expense Voucher'],
        rows: [for (final p in rows) [fmtDate(parseDate(p['paidOn'])), (p['staff'] as Map)['staffCode'], (p['staff'] as Map)['name'], salaryMonthLabel(asStr(p['month'])),
          asInt(p['amount']), modeLabel(asStr(p['paymentMode'])), p['reference'] ?? '', p['enteredBy'] ?? '', (p['expense'] as Map?)?['voucherNo'] ?? '']],
        totals: ['Total', '', '', '', inr(rows.fold(0, (a, p) => a + asInt(p['amount']))), '', '', '', '']);
    }
    final rows = _tableRows;
    return (title: 'Monthly Payroll · $_monthLabel${_tab == 0 ? '' : ' · ${_tabs[_tab]}'}', headers: _payHeaders,
      rows: [for (final r in rows) _payExcelRow(r)],
      totals: ['Total', '', '', inr(rows.fold(0, (a, r) => a + asInt(r['basic']))), inr(rows.fold(0, (a, r) => a + asInt(r['allowances']))),
        inr(rows.fold(0, (a, r) => a + asInt(r['deductions']))), inr(rows.fold(0, (a, r) => a + asInt(r['net']))),
        inr(rows.fold(0, (a, r) => a + asInt(r['paid']))), inr(rows.fold(0, (a, r) => a + asInt(r['balance']))), '', '', '']);
  }

  Future<Uint8List> _pdfBytes() async {
    final r = _report();
    return buildTablePdf(
      title: r.title,
      subtitle: _tab == 5 && _range != null ? '${fmtDate(_range!.start)} – ${fmtDate(_range!.end)}' : '',
      summary: _tab == 4
          ? [('Total outstanding', inr(asInt(_pending['totalOutstanding']))), ('Unpaid', '${_pending['unpaidCount'] ?? 0}'), ('Partial', '${_pending['partialCount'] ?? 0}')]
          : [('Total staff', '${_summary['totalStaff'] ?? 0}'), ('Total salary', inr(asInt(_summary['totalSalary']))),
             ('Paid', inr(asInt(_summary['totalPaid']))), ('Pending', inr(asInt(_summary['totalPending'])))],
      headers: r.headers,
      rows: [for (final row in r.rows) [for (final c in row) c is int ? inr(c) : '${c ?? ''}']],
      totals: r.totals,
    );
  }

  String get _fileBase => 'SKET_Payroll_${_tab == 4 ? 'Pending' : _tab == 5 ? 'Payments' : _monthKey}';

  void _excel() {
    final r = _report();
    exportExcel(context, filename: '$_fileBase.xlsx', sheet: 'Payroll', headers: r.headers, rows: r.rows);
  }

  // ── build ───────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final s = _summary;
    void card(int tab) { setState(() => _tab = tab); }
    return Scaffold(
      body: Column(children: [
        FinanceHeader(
          title: 'Monthly Payroll',
          subtitle: 'Staff salaries · $_monthLabel',
          actions: [
            if (canAccess('staff')) HeaderIconButton(icon: Icons.badge_outlined, tooltip: 'Staff list', onTap: () => context.go('/staff')),
            HeaderIconButton(icon: Icons.table_view_outlined, tooltip: 'Export to Excel', onTap: _loading ? null : _excel),
            HeaderIconButton(icon: Icons.picture_as_pdf_outlined, tooltip: 'Download PDF',
                onTap: _loading ? null : () => downloadPdf(context, '$_fileBase.pdf', _pdfBytes)),
            HeaderIconButton(icon: Icons.print_outlined, tooltip: 'Print report',
                onTap: _loading ? null : () => printPdf(context, _fileBase, _pdfBytes)),
            HeaderIconButton(icon: Icons.add_card_outlined, tooltip: 'Record salary payment', primary: true, onTap: _rows.isEmpty ? null : _pickStaffToPay),
          ],
          bottom: Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
            InkWell(onTap: _pickMonth, borderRadius: BorderRadius.circular(12), child: Container(
              height: 40, padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(color: context.cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: kOrange)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.calendar_month_outlined, size: 17, color: kOrange), const SizedBox(width: 6),
                Text(_monthLabel, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const Icon(Icons.expand_more_rounded, size: 18, color: kOrange),
              ]))),
            SearchBox(hint: 'Staff name or ID', width: 220, onChanged: (v) => setState(() => _search = v)),
            FilterBox<String?>(width: 190, value: _designation, onChanged: (v) => setState(() => _designation = v), items: [
              const DropdownMenuItem(value: null, child: Text('All designations')),
              for (final d in _designations) DropdownMenuItem(value: d, child: Text(d, overflow: TextOverflow.ellipsis)),
            ]),
            FilterBox<int>(width: 170, value: _tab <= 3 ? _tab : 0, onChanged: (v) => setState(() => _tab = v ?? 0), items: const [
              DropdownMenuItem(value: 0, child: Text('All statuses')),
              DropdownMenuItem(value: 1, child: Text('Paid')),
              DropdownMenuItem(value: 2, child: Text('Partial')),
              DropdownMenuItem(value: 3, child: Text('Unpaid')),
            ]),
            DateRangeBox(range: _range, onChanged: (r) { setState(() { _range = r; if (r != null) _tab = 5; }); _load(); }),
          ]),
        ),
        Expanded(child: _loading && _rows.isEmpty
          ? const SingleChildScrollView(padding: EdgeInsets.all(18), child: SkeletonList(rows: 6, rowHeight: 56))
          : _error != null
            ? ListView(children: [ErrorState(message: 'Could not load payroll. $_error', onRetry: _load)])
            : RefreshIndicator(onRefresh: _load, color: kOrange, child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 40),
                children: [
                  if (_loading) const LinearProgressIndicator(minHeight: 2, color: kOrange),
                  StatGrid(children: [
                    StatCard(label: 'Total Staff', value: '${s['totalStaff'] ?? 0}', icon: Icons.groups_outlined, color: kSky, selected: _tab == 0, onTap: () => card(0)),
                    StatCard(label: 'Total Monthly Salary', value: inr(asInt(s['totalSalary'])), icon: Icons.account_balance_wallet_outlined, color: kViolet, onTap: () => card(0)),
                    StatCard(label: 'Total Salary Paid', value: inr(asInt(s['totalPaid'])), icon: Icons.check_circle_outline, color: kGreen, onTap: () => card(5)),
                    StatCard(label: 'Total Pending Amount', value: inr(asInt(s['totalPending'])), icon: Icons.hourglass_bottom_rounded, color: kRed,
                        hint: 'All months: ${inr(asInt(_pending['totalOutstanding']))}', selected: _tab == 4, onTap: () => card(4)),
                    StatCard(label: 'Fully Paid Staff', value: '${s['paidCount'] ?? 0}', icon: Icons.verified_outlined, color: kGreen, selected: _tab == 1, onTap: () => card(1)),
                    StatCard(label: 'Partially Paid Staff', value: '${s['partialCount'] ?? 0}', icon: Icons.timelapse_rounded, color: kAmber, selected: _tab == 2, onTap: () => card(2)),
                    StatCard(label: 'Unpaid Staff', value: '${s['unpaidCount'] ?? 0}', icon: Icons.error_outline_rounded, color: kRed, selected: _tab == 3, onTap: () => card(3)),
                  ]),
                  const SizedBox(height: 14),
                  SizedBox(height: 38, child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (var i = 0; i < _tabs.length; i++)
                      Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(
                        label: Text(_tabs[i] + (i == 4 ? ' (${(_pending['rows'] as List?)?.length ?? 0})' : '')),
                        selected: _tab == i, onSelected: (_) => setState(() => _tab = i),
                        selectedColor: (i == 4 ? kRed : kOrange).withValues(alpha: 0.14),
                        labelStyle: TextStyle(fontWeight: FontWeight.w700, color: _tab == i ? (i == 4 ? kRed : kOrange700) : context.textSub),
                      )),
                  ])),
                  const SizedBox(height: 12),
                  if (_tab <= 3) _payrollTable(),
                  if (_tab == 4) _pendingSection(),
                  if (_tab == 5) _historyTable(),
                ],
              ))),
      ]),
    );
  }

  Future<void> _pickStaffToPay() async {
    final owed = _rows.where((r) => asInt(r['balance']) > 0).toList();
    if (owed.isEmpty) { AppToast.info(context, 'Everyone is fully paid for $_monthLabel'); return; }
    final r = await showAppSheet<Map<String, dynamic>>(context: context, builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Padding(padding: EdgeInsets.all(16), child: Text('Record salary payment – choose staff', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
      Flexible(child: ListView(shrinkWrap: true, children: [
        for (final r in owed) ListTile(
          title: Text(asStr(r['name']), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text('${r['staffCode']} · ${r['designation']}'),
          trailing: Text('${inr(asInt(r['balance']))} due', style: TextStyle(color: payColor(asStr(r['status'])), fontWeight: FontWeight.w800)),
          onTap: () => Navigator.pop(ctx, r)),
      ])),
    ])));
    if (r != null && mounted) {
      _recordPayment(staffId: r['staffId'], name: r['name'], month: _monthKey, balance: asInt(r['balance']));
    }
  }

  Widget _actions(Map<String, dynamic> r, {required String month}) {
    final bal = asInt(r['balance']);
    final paid = asInt(r['paid']);
    return PopupMenuButton<String>(
      tooltip: 'Actions',
      icon: const Icon(Icons.more_horiz_rounded, color: kOrange),
      onSelected: (v) {
        switch (v) {
          case 'pay': _recordPayment(staffId: r['staffId'], name: r['name'], month: month, balance: bal);
          case 'rest': _recordPayment(staffId: r['staffId'], name: r['name'], month: month, balance: bal, remaining: true);
          case 'hist': _history(r['staffId'], r['name']);
          case 'profile': context.go('/staff/${r['staffId']}?tab=salary');
          case 'slip': _wageSlip(r);
        }
      },
      itemBuilder: (_) => [
        if (bal > 0) const PopupMenuItem(value: 'pay', child: _MenuRow(Icons.add_card_outlined, 'Record Salary Payment')),
        if (bal > 0 && paid > 0) const PopupMenuItem(value: 'rest', child: _MenuRow(Icons.done_all_rounded, 'Pay Remaining Balance')),
        const PopupMenuItem(value: 'hist', child: _MenuRow(Icons.history_rounded, 'View Payment History')),
        if (canAccess('staff')) const PopupMenuItem(value: 'profile', child: _MenuRow(Icons.person_outline, 'View Staff Profile')),
        const PopupMenuItem(value: 'slip', child: _MenuRow(Icons.download_outlined, 'Download Wage Slip')),
      ],
    );
  }

  Widget _payrollTable() {
    final rows = _tableRows;
    if (rows.isEmpty) {
      return EmptyState(icon: Icons.inbox_outlined, title: 'No staff here', message: _rows.isEmpty
          ? 'No active staff with a salary for $_monthLabel.' : 'Nothing matches these filters.');
    }
    int sum(String k) => rows.fold(0, (a, r) => a + asInt(r[k]));
    return FinanceTable(
      numeric: const {3, 4, 5, 6, 7, 8},
      columns: const ['Staff ID', 'Staff Name', 'Designation', 'Basic', 'Allowances', 'Deductions', 'Net Salary', 'Paid', 'Balance', 'Status', 'Payment Date', 'Mode', 'Actions'],
      rows: [
        for (final r in rows) [
          cellText(context, asStr(r['staffCode'])),
          InkWell(onTap: () => _history(r['staffId'], r['name']), child: cellText(context, asStr(r['name']), bold: true)),
          cellText(context, asStr(r['designation'])),
          cellText(context, inr(asInt(r['basic']))),
          cellText(context, inr(asInt(r['allowances']))),
          cellText(context, inr(asInt(r['deductions']))),
          cellText(context, inr(asInt(r['net'])), bold: true),
          cellText(context, inr(asInt(r['paid'])), color: kGreen),
          cellText(context, inr(asInt(r['balance'])), bold: true, color: asInt(r['balance']) > 0 ? kRed : null),
          StatusPill(payLabel(asStr(r['status'])), payColor(asStr(r['status']))),
          cellText(context, fmtDate(parseDate(r['lastPaidOn']))),
          cellText(context, r['lastPaymentMode'] == null ? '—' : modeLabel(asStr(r['lastPaymentMode']))),
          _actions(r, month: _monthKey),
        ],
      ],
      totals: [const Text('Total'), const Text(''), Text('${rows.length} staff'), Text(inr(sum('basic'))), Text(inr(sum('allowances'))),
        Text(inr(sum('deductions'))), Text(inr(sum('net'))), Text(inr(sum('paid'))), Text(inr(sum('balance'))), const Text(''), const Text(''), const Text(''), const Text('')],
    );
  }

  Widget _pendingSection() {
    final rows = _pendingRows;
    final months = ((_pending['months'] as List?) ?? const []).whereType<Map>().toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Color(0xFFB42318), Color(0xFFE5484D)]),
          borderRadius: BorderRadius.circular(18)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Total outstanding salary (all months)', style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w600, fontSize: 12.5)),
          Text(inr(asInt(_pending['totalOutstanding'])), style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('${_pending['unpaidCount'] ?? 0} unpaid · ${_pending['partialCount'] ?? 0} partially paid salary months',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12.5)),
          if (months.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 6, children: [
              for (final m in months) Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(10)),
                child: Text('${salaryMonthLabel(asStr(m['month']))}: ${inr(asInt(m['balance']))} (${m['count']})',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12))),
            ]),
          ],
        ]),
      ),
      const SizedBox(height: 12),
      if (rows.isEmpty)
        const EmptyState(icon: Icons.celebration_outlined, title: 'No pending salaries', message: 'Every recorded salary month is fully paid.')
      else
        FinanceTable(
          numeric: const {4, 5, 6},
          columns: const ['Month', 'Staff ID', 'Staff Name', 'Designation', 'Net Salary', 'Paid', 'Remaining', 'Status', 'Actions'],
          rows: [
            for (final r in rows) [
              cellText(context, salaryMonthLabel(asStr(r['month'])), bold: true),
              cellText(context, asStr(r['staffCode'])),
              cellText(context, asStr(r['name']), bold: true),
              cellText(context, asStr(r['designation'])),
              cellText(context, inr(asInt(r['net']))),
              cellText(context, inr(asInt(r['paid'])), color: kGreen),
              cellText(context, inr(asInt(r['balance'])), bold: true, color: kRed),
              StatusPill(payLabel(asStr(r['status'])), payColor(asStr(r['status']))),
              _actions(r, month: asStr(r['month'])),
            ],
          ],
          totals: [const Text('Total'), const Text(''), Text('${rows.length} months'), const Text(''),
            Text(inr(rows.fold(0, (a, r) => a + asInt(r['net'])))), Text(inr(rows.fold(0, (a, r) => a + asInt(r['paid'])))),
            Text(inr(rows.fold(0, (a, r) => a + asInt(r['balance'])))), const Text(''), const Text('')],
        ),
    ]);
  }

  Widget _historyTable() {
    final rows = _paymentRows;
    if (rows.isEmpty) {
      return EmptyState(icon: Icons.receipt_long_outlined, title: 'No payments',
          message: _range == null ? 'No salary payments recorded for $_monthLabel.' : 'No salary payments in this date range.');
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(_range == null ? 'Payments against $_monthLabel salaries' : 'Payments made ${fmtDate(_range!.start)} – ${fmtDate(_range!.end)}',
          style: TextStyle(color: context.textSub, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      FinanceTable(
        numeric: const {4},
        columns: const ['Paid On', 'Staff ID', 'Staff Name', 'Salary Month', 'Amount', 'Mode', 'Reference', 'Entered By', 'Expense', ''],
        rows: [
          for (final p in rows) [
            cellText(context, fmtDate(parseDate(p['paidOn']))),
            cellText(context, asStr((p['staff'] as Map)['staffCode'])),
            cellText(context, asStr((p['staff'] as Map)['name']), bold: true),
            cellText(context, salaryMonthLabel(asStr(p['month']))),
            cellText(context, inr(asInt(p['amount'])), bold: true, color: kGreen),
            cellText(context, modeLabel(asStr(p['paymentMode']))),
            cellText(context, asStr(p['reference']).isEmpty ? '—' : asStr(p['reference'])),
            cellText(context, asStr(p['enteredBy']).isEmpty ? '—' : asStr(p['enteredBy'])),
            p['expense'] != null
                ? cellText(context, asStr((p['expense'] as Map)['voucherNo']), color: kSky)
                : TextButton(onPressed: () => _postExpense(p), child: const Text('Post to Expenses')),
            isAdmin || canAccess('payroll')
                ? IconButton(tooltip: 'Void (wrong entry)', icon: const Icon(Icons.block_rounded, size: 19, color: kRed), onPressed: () => _void(p))
                : const SizedBox(),
          ],
        ],
        totals: [const Text('Total'), const Text(''), Text('${rows.length} payments'), const Text(''),
          Text(inr(rows.fold(0, (a, p) => a + asInt(p['amount'])))), const Text(''), const Text(''), const Text(''), const Text(''), const Text('')],
      ),
    ]);
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.label);
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) => Row(children: [Icon(icon, size: 18, color: kOrange700), const SizedBox(width: 10), Text(label)]);
}

// ══════════════════════════════════════════════════════════════════════
// Record / Pay-remaining sheet
// ══════════════════════════════════════════════════════════════════════
class SalaryPaymentSheet extends StatefulWidget {
  const SalaryPaymentSheet({super.key, required this.staffId, required this.name, required this.month, required this.balance, this.payRemaining = false});
  final String staffId, name, month;
  final int balance;
  final bool payRemaining;
  @override
  State<SalaryPaymentSheet> createState() => _SalaryPaymentSheetState();
}

class _SalaryPaymentSheetState extends State<SalaryPaymentSheet> {
  late final _amount = TextEditingController(text: '${widget.balance}');
  final _ref = TextEditingController();
  final _notes = TextEditingController();
  DateTime _date = DateTime.now();
  String _mode = 'BANK_TRANSFER';
  String? _account, _transfer;
  bool _postExpense = true;
  bool _busy = false;
  List<BankAccount> _accounts = [];
  List<Map<String, dynamic>> _transfers = [];

  @override
  void initState() {
    super.initState();
    fetchBankAccounts().then((a) { if (mounted) setState(() => _accounts = a); }).catchError((_) {});
    fetchOpenTransfers().then((t) { if (mounted) setState(() => _transfers = t); }).catchError((_) {});
  }

  Future<void> _save() async {
    final amt = int.tryParse(_amount.text.replaceAll(',', '').trim()) ?? 0;
    if (amt <= 0) { AppToast.error(context, 'Enter an amount'); return; }
    if (amt > widget.balance) { AppToast.error(context, 'Only ${inr(widget.balance)} is pending'); return; }
    setState(() => _busy = true);
    try {
      final r = await apiClient.post('/payroll/payments', {
        'staffId': widget.staffId, 'month': widget.month, 'amount': amt,
        'paidOn': _date.toUtc().toIso8601String(), 'paymentMode': _mode,
        if (_ref.text.trim().isNotEmpty) 'reference': _ref.text.trim(),
        if (_account != null) 'bankAccountId': _account,
        if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
        'postAsExpense': _postExpense,
        if (_postExpense && _transfer != null) 'fundTransferId': _transfer,
      });
      if (!mounted) return;
      if (queuedForApproval(r)) {
        AppToast.warning(context, 'Submitted for Super Admin approval');
      } else {
        final st = asStr(((unwrap(r) as Map?)?['salary'] as Map?)?['status']);
        AppToast.success(context, '${inr(amt)} recorded for ${widget.name}', detail: '${salaryMonthLabel(widget.month)} · ${payLabel(st)}');
      }
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) { setState(() => _busy = false); apiError(context, e, 'Couldn’t record the payment'); }
    }
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration deco(String l) => InputDecoration(labelText: l, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)), isDense: true);
    return SafeArea(child: Padding(
      padding: EdgeInsets.fromLTRB(18, 16, 18, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text(widget.payRemaining ? 'Pay Remaining Balance' : 'Record Salary Payment', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text('${widget.name} · ${salaryMonthLabel(widget.month)} · ${inr(widget.balance)} pending', style: TextStyle(color: context.textSub, fontWeight: FontWeight.w600)),
        const SizedBox(height: 14),
        TextField(controller: _amount, readOnly: widget.payRemaining, keyboardType: TextInputType.number, decoration: deco('Amount (₹)')),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: InkWell(
            onTap: () async {
              final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 1)));
              if (d != null) setState(() => _date = d);
            },
            child: InputDecorator(decoration: deco('Payment date'), child: Text(fmtDate(_date))))),
          const SizedBox(width: 10),
          Expanded(child: DropdownButtonFormField<String>(value: _mode, decoration: deco('Payment mode'), items: [
            for (final m in const ['BANK_TRANSFER', 'UPI', 'CASH', 'CHEQUE']) DropdownMenuItem(value: m, child: Text(modeLabel(m))),
          ], onChanged: (v) => setState(() => _mode = v ?? _mode))),
        ]),
        const SizedBox(height: 10),
        TextField(controller: _ref, decoration: deco('Reference / UTR (optional)')),
        const SizedBox(height: 10),
        DropdownButtonFormField<String?>(value: _account, decoration: deco('Paid from bank account'), items: [
          const DropdownMenuItem(value: null, child: Text('— Cash / not tracked —')),
          for (final a in _accounts) DropdownMenuItem(value: a.id, child: Text(a.name)),
        ], onChanged: (v) => setState(() => _account = v)),
        const SizedBox(height: 10),
        TextField(controller: _notes, decoration: deco('Notes (optional)')),
        const SizedBox(height: 6),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero, value: _postExpense, activeColor: kOrange,
          onChanged: (v) => setState(() => _postExpense = v ?? false),
          title: const Text('Also record as a Staff Salary expense', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
          subtitle: const Text('Posted once only — avoids entering the same salary again in Expenses.', style: TextStyle(fontSize: 12)),
        ),
        if (_postExpense && _transfers.isNotEmpty)
          DropdownButtonFormField<String?>(value: _transfer, isExpanded: true, decoration: deco('Spent from fund transfer (optional)'), items: [
            const DropdownMenuItem(value: null, child: Text('— Not linked —')),
            for (final t in _transfers) DropdownMenuItem(value: asStr(t['id']),
                child: Text('${t['transferNo']} · ${inr(asInt(t['remaining']))} left', overflow: TextOverflow.ellipsis)),
          ], onChanged: (v) => setState(() => _transfer = v)),
        const SizedBox(height: 14),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: kOrange, minimumSize: const Size.fromHeight(46)),
          onPressed: _busy ? null : _save,
          child: _busy ? const AppSpinner(size: 18, color: Colors.white) : const Text('Save Payment', style: TextStyle(fontWeight: FontWeight.w800)),
        ),
      ])),
    ));
  }
}

// ── one staff member's full payment history ───────────────────────────
class _StaffHistorySheet extends StatelessWidget {
  const _StaffHistorySheet({required this.staffId, required this.name});
  final String staffId, name;
  @override
  Widget build(BuildContext context) => SafeArea(child: Padding(
    padding: const EdgeInsets.all(18),
    child: FutureBuilder<Map<String, dynamic>>(
      future: apiClient.get('/payroll/payments', params: {'staffId': staffId, 'includeVoided': 'true'}),
      builder: (ctx, snap) {
        if (!snap.hasData) {
          return snap.hasError
              ? Text('Could not load history: ${ApiClient.errorMessage(snap.error!)}')
              : const SizedBox(height: 120, child: Center(child: AppSpinner(size: 22, color: kOrange)));
        }
        final rows = unwrapList(snap.data!);
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Payment history · $name', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          if (rows.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('No payments recorded yet.', textAlign: TextAlign.center)),
          Flexible(child: ListView(shrinkWrap: true, children: [
            for (final p in rows) ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(p['voidedAt'] != null ? Icons.block_rounded : Icons.check_circle_rounded, color: p['voidedAt'] != null ? kRed : kGreen),
              title: Text('${inr(asInt(p['amount']))} · ${salaryMonthLabel(asStr(p['month']))}',
                  style: TextStyle(fontWeight: FontWeight.w700, decoration: p['voidedAt'] != null ? TextDecoration.lineThrough : null)),
              subtitle: Text([
                fmtDate(parseDate(p['paidOn'])), modeLabel(asStr(p['paymentMode'])),
                if (asStr(p['reference']).isNotEmpty) 'Ref ${p['reference']}',
                if (asStr(p['enteredBy']).isNotEmpty) 'by ${p['enteredBy']}',
                if (p['voidedAt'] != null) 'VOIDED: ${p['voidReason']}',
              ].join(' · ')),
            ),
          ])),
        ]);
      },
    ),
  ));
}
