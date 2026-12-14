// Fund Utilization Report — every completed transfer with how much of it
// was spent, on what (by expense category) and how much remains.
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import 'finance_common.dart';
import 'fund_transfers_screen.dart';
import 'package:saksham_app/core/ui/ui.dart';

class FundUtilizationScreen extends StatefulWidget {
  const FundUtilizationScreen({super.key});
  @override
  State<FundUtilizationScreen> createState() => _FundUtilizationScreenState();
}

class _FundUtilizationScreenState extends State<FundUtilizationScreen> {
  final _period = PeriodFilter()..mode = PeriodMode.financialYear;
  String _search = '';
  String? _account;
  bool _onlyOpen = false;
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = {};
  List<BankAccount> _accounts = [];

  @override
  void initState() {
    super.initState();
    fetchBankAccounts().then((a) { if (mounted) setState(() => _accounts = a); }).catchError((_) {});
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final r = await apiClient.get('/fund-transfers/utilization', params: {
        ..._period.params,
        if (_search.trim().isNotEmpty) 'search': _search.trim(),
        if (_account != null) 'accountId': _account!,
      });
      if (mounted) setState(() { _data = (unwrap(r) as Map).cast<String, dynamic>(); _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = ApiClient.errorMessage(e); });
    }
  }

  List<Map<String, dynamic>> get _rows => ((_data['rows'] as List?) ?? const []).whereType<Map>()
      .map((m) => m.cast<String, dynamic>()).where((r) => !_onlyOpen || asInt(r['remaining']) > 0).toList();

  /// Spending by category across the listed transfers.
  Map<String, int> get _byCategory {
    final out = <String, int>{};
    for (final r in _rows) {
      (r['byCategory'] as Map? ?? {}).forEach((k, v) => out['$k'] = (out['$k'] ?? 0) + asInt(v));
    }
    return Map.fromEntries(out.entries.toList()..sort((a, b) => b.value.compareTo(a.value)));
  }

  static const _headers = ['Transfer ID', 'Date', 'From → To', 'Fund Category', 'Purpose', 'Transferred', 'Utilized', 'Remaining', '% Used', 'Expenses'];
  List<Object?> _row(Map<String, dynamic> r) {
    final amt = asInt(r['amount']);
    return [r['transferNo'], fmtDate(parseDate(r['date'])), '${(r['fromAccount'] as Map?)?['name']} → ${(r['toAccount'] as Map?)?['name']}',
      r['fundCategory'] ?? '', r['purpose'], amt, asInt(r['utilized']), asInt(r['remaining']),
      amt == 0 ? '0%' : '${(asInt(r['utilized']) * 100 / amt).round()}%', (r['expenses'] as List?)?.length ?? 0];
  }

  Future<Uint8List> _pdf() {
    final rows = _rows;
    int sum(String k) => rows.fold(0, (a, r) => a + asInt(r[k]));
    return buildTablePdf(
      title: 'Fund Utilization Report · ${_period.label}',
      summary: [('Transferred', inr(sum('amount'))), ('Utilized', inr(sum('utilized'))), ('Remaining', inr(sum('remaining'))),
        for (final e in _byCategory.entries.take(6)) (e.key, inr(e.value))],
      headers: _headers,
      rows: [for (final r in rows) [for (final (i, c) in _row(r).indexed) i >= 5 && i <= 7 ? inr(c as int) : '${c ?? ''}']],
      totals: ['Total', '', '', '', '', inr(sum('amount')), inr(sum('utilized')), inr(sum('remaining')), '', ''],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    int sum(String k) => rows.fold(0, (a, r) => a + asInt(r[k]));
    final cats = _byCategory;
    return Scaffold(
      body: Column(children: [
        FinanceHeader(
          title: 'Fund Utilization Report',
          subtitle: 'How transferred money was used · ${_period.label}',
          actions: [
            HeaderIconButton(icon: Icons.table_view_outlined, tooltip: 'Export to Excel', onTap: () => exportExcel(context,
                filename: 'SKET_Fund_Utilization.xlsx', sheet: 'Utilization', headers: _headers, rows: [for (final r in rows) _row(r)])),
            HeaderIconButton(icon: Icons.picture_as_pdf_outlined, tooltip: 'Download PDF', onTap: () => downloadPdf(context, 'SKET_Fund_Utilization.pdf', _pdf)),
            HeaderIconButton(icon: Icons.print_outlined, tooltip: 'Print report', onTap: () => printPdf(context, 'SKET_Fund_Utilization', _pdf)),
          ],
          bottom: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            PeriodBar(p: _period, onChanged: () { setState(() {}); _load(); }),
            const SizedBox(height: 10),
            Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              SearchBox(hint: 'Transfer ID or UTR', width: 210, onChanged: (v) { _search = v; _load(); }),
              FilterBox<String?>(width: 180, value: _account, onChanged: (v) { setState(() => _account = v); _load(); }, items: [
                const DropdownMenuItem(value: null, child: Text('All bank accounts')),
                for (final a in _accounts) DropdownMenuItem(value: a.id, child: Text(a.name)),
              ]),
              FilterChip(label: const Text('Only with money left'), selected: _onlyOpen, onSelected: (v) => setState(() => _onlyOpen = v)),
            ]),
          ]),
        ),
        Expanded(child: _error != null
          ? ListView(children: [ErrorState(message: 'Could not load the report. $_error', onRetry: _load)])
          : RefreshIndicator(onRefresh: _load, color: kOrange, child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 40),
              children: [
                if (_loading) const LinearProgressIndicator(minHeight: 2, color: kOrange),
                StatGrid(children: [
                  StatCard(label: 'Total Transferred', value: inr(sum('amount')), icon: Icons.swap_horiz_rounded, color: kSky),
                  StatCard(label: 'Actual Expenses (utilized)', value: inr(sum('utilized')), icon: Icons.shopping_bag_outlined, color: kOrange),
                  StatCard(label: 'Remaining Transferred Fund', value: inr(sum('remaining')), icon: Icons.savings_outlined, color: kGreen,
                      selected: _onlyOpen, onTap: () => setState(() => _onlyOpen = !_onlyOpen)),
                  StatCard(label: 'Transfers', value: '${rows.length}', icon: Icons.tag_rounded, color: kViolet),
                ]),
                if (cats.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: context.cardBg, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.border)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Utilized by expense category', style: TextStyle(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 10),
                      for (final e in cats.entries) Padding(padding: const EdgeInsets.only(bottom: 8), child: Row(children: [
                        SizedBox(width: 150, child: Text(e.key, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5))),
                        Expanded(child: LinearProgressIndicator(value: sum('utilized') == 0 ? 0 : e.value / sum('utilized'), minHeight: 8,
                            borderRadius: BorderRadius.circular(6), color: kOrange, backgroundColor: context.surface2)),
                        SizedBox(width: 100, child: Text(inr(e.value), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5))),
                      ])),
                    ]),
                  ),
                ],
                const SizedBox(height: 14),
                if (!_loading && rows.isEmpty)
                  const EmptyState(icon: Icons.donut_large_outlined, title: 'No transfers', message: 'No completed fund transfers in this period.')
                else
                  FinanceTable(
                    numeric: const {4, 5, 6},
                    columns: const ['Transfer ID', 'Date', 'From → To', 'Purpose', 'Transferred', 'Utilized', 'Remaining', 'Used', ''],
                    rows: [
                      for (final r in rows) [
                        cellText(context, asStr(r['transferNo']), bold: true, color: kOrange700),
                        cellText(context, fmtDate(parseDate(r['date']))),
                        cellText(context, '${(r['fromAccount'] as Map?)?['name']} → ${(r['toAccount'] as Map?)?['name']}'),
                        SizedBox(width: 180, child: Text(asStr(r['purpose']), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                        cellText(context, inr(asInt(r['amount'])), bold: true),
                        cellText(context, inr(asInt(r['utilized'])), color: kOrange700),
                        cellText(context, inr(asInt(r['remaining'])), bold: true, color: asInt(r['remaining']) > 0 ? kGreen : null),
                        SizedBox(width: 90, child: LinearProgressIndicator(
                          value: asInt(r['amount']) == 0 ? 0 : (asInt(r['utilized']) / asInt(r['amount'])).clamp(0, 1).toDouble(),
                          minHeight: 7, borderRadius: BorderRadius.circular(6), color: kOrange, backgroundColor: context.surface2)),
                        TextButton(onPressed: () async {
                          final changed = await showAppSheet<bool>(context: context, builder: (_) => FundTransferDetail(id: asStr(r['id'])));
                          if (changed == true) _load();
                        }, child: const Text('Details')),
                      ],
                    ],
                    totals: [const Text('Total'), const Text(''), const Text(''), const Text(''), Text(inr(sum('amount'))),
                      Text(inr(sum('utilized'))), Text(inr(sum('remaining'))), const Text(''), const Text('')],
                  ),
              ],
            ))),
      ]),
    );
  }
}
