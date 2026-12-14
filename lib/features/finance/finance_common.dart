// Shared bits for the finance screens: Monthly Payroll, Bank Fund Transfer
// and Fund Utilization. Same look as the Expenses screen (orange header,
// rounded cards) so the new screens sit naturally beside it.
import 'dart:typed_data';
import 'package:excel/excel.dart' as xl;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/native_file_saver.dart';
import 'package:saksham_app/core/ui/ui.dart';

const kOrange = Color(0xFFF97316);
const kOrange700 = Color(0xFFC2410C);
const kGreen = Color(0xFF14A98C);
const kAmber = Color(0xFFE0921A);
const kRed = Color(0xFFE5484D);
const kSky = Color(0xFF2D9CDB);
const kViolet = Color(0xFF7C6CF0);

String inr(num n) => '₹${NumberFormat('#,##,##0', 'en_IN').format(n)}';
String fmtDate(DateTime? d) => d == null ? '—' : DateFormat('dd MMM yyyy').format(d);
String fmtDateTime(DateTime? d) => d == null ? '—' : DateFormat('dd MMM yyyy, h:mm a').format(d);
DateTime? parseDate(Object? v) => v is String && v.isNotEmpty ? DateTime.tryParse(v)?.toLocal() : null;
int asInt(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
String asStr(Object? v) => v == null ? '' : '$v';
String isoDate(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

/// The API wraps payloads as {data: …}; paginated ones as {data: {data, meta}}.
dynamic unwrap(Map<String, dynamic> r) => r['data'];
List<Map<String, dynamic>> unwrapList(Map<String, dynamic> r) {
  final d = r['data'];
  final l = d is List ? d : (d is Map ? (d['data'] as List? ?? const []) : const []);
  return l.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
}

bool queuedForApproval(Map<String, dynamic>? r) => (r?['meta'] as Map?)?['pendingApproval'] == true;

const kPaymentModes = {
  'BANK_TRANSFER': 'Bank Transfer', 'NEFT': 'NEFT', 'RTGS': 'RTGS', 'IMPS': 'IMPS',
  'UPI': 'UPI', 'CHEQUE': 'Cheque', 'CASH': 'Cash', 'CARD': 'Card',
};
String modeLabel(String k) => kPaymentModes[k] ?? k;

// ── bank accounts ─────────────────────────────────────────────────────
class BankAccount {
  BankAccount(this.j);
  final Map<String, dynamic> j;
  String get id => asStr(j['id']);
  String get name => asStr(j['name']);
  String get type => asStr(j['type']);
  int get balance => asInt(j['balance']);
  int get openingBalance => asInt(j['openingBalance']);
  int get adjustments => asInt(j['adjustments']);
  String get bankName => asStr(j['bankName']);
  String get accountNumber => asStr(j['accountNumber']);
}

Future<List<BankAccount>> fetchBankAccounts({bool all = false}) async {
  final r = await apiClient.get('/bank-accounts', params: all ? {'all': 'true'} : null);
  final d = r['data'];
  final l = d is List ? d : const [];
  return l.whereType<Map>().map((m) => BankAccount(m.cast<String, dynamic>())).toList();
}

/// Completed transfers that still have money left — for "link to transfer" pickers.
Future<List<Map<String, dynamic>>> fetchOpenTransfers() async =>
    unwrapList(await apiClient.get('/bank-accounts/open-transfers'));

// ── exports ───────────────────────────────────────────────────────────
Future<void> exportExcel(BuildContext context, {
  required String filename, required String sheet, required List<String> headers, required List<List<Object?>> rows,
}) async {
  try {
    final book = xl.Excel.createExcel();
    final s = book[sheet];
    for (var c = 0; c < headers.length; c++) {
      final cell = s.cell(xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0));
      cell.value = xl.TextCellValue(headers[c]);
      cell.cellStyle = xl.CellStyle(bold: true);
    }
    for (var r = 0; r < rows.length; r++) {
      for (var c = 0; c < rows[r].length; c++) {
        final v = rows[r][c];
        s.cell(xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: r + 1)).value =
            v is int ? xl.IntCellValue(v) : xl.TextCellValue(v == null ? '' : '$v');
      }
    }
    if (book.sheets.containsKey('Sheet1') && sheet != 'Sheet1') book.delete('Sheet1');
    final bytes = book.encode();
    if (bytes == null) throw Exception('encode failed');
    final ok = await NativeFileSaver.saveBytes(filename, Uint8List.fromList(bytes),
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    if (!context.mounted) return;
    ok ? AppToast.success(context, 'Excel downloaded', detail: filename) : AppToast.error(context, 'Couldn’t save the file');
  } catch (_) {
    if (context.mounted) AppToast.error(context, 'Couldn’t create the Excel file');
  }
}

/// A landscape A4 table report: title, subtitle, summary lines, table, totals row.
Future<Uint8List> buildTablePdf({
  required String title, String subtitle = '', List<(String, String)> summary = const [],
  required List<String> headers, required List<List<String>> rows, List<String>? totals,
}) async {
  final doc = pw.Document();
  final orange = PdfColor.fromInt(0xFFC2410C);
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    margin: const pw.EdgeInsets.all(24),
    header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text('Sri Krishnashraya Educational Trust', style: pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
      pw.Text(title, style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: orange)),
      if (subtitle.isNotEmpty) pw.Text(subtitle, style: const pw.TextStyle(fontSize: 10)),
      pw.SizedBox(height: 6),
    ]),
    footer: (c) => pw.Align(alignment: pw.Alignment.centerRight,
        child: pw.Text('Generated ${fmtDateTime(DateTime.now())} · Page ${c.pageNumber}/${c.pagesCount}',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600))),
    build: (_) => [
      if (summary.isNotEmpty)
        pw.Wrap(spacing: 8, runSpacing: 6, children: [
          for (final s in summary)
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400), borderRadius: pw.BorderRadius.circular(4)),
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(s.$1, style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
                pw.Text(s.$2.replaceAll('₹', 'Rs.'), style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
              ]),
            ),
        ]),
      pw.SizedBox(height: 10),
      pw.TableHelper.fromTextArray(
        headers: headers,
        data: [...rows, if (totals != null) totals].map((r) => r.map((c) => c.replaceAll('₹', 'Rs.')).toList()).toList(),
        headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
        headerDecoration: pw.BoxDecoration(color: orange),
        cellStyle: const pw.TextStyle(fontSize: 7.5),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
      ),
    ],
  ));
  return doc.save();
}

Future<void> downloadPdf(BuildContext context, String filename, Future<Uint8List> Function() build) async {
  try {
    final ok = await NativeFileSaver.saveBytes(filename, await build(), 'application/pdf');
    if (!context.mounted) return;
    ok ? AppToast.success(context, 'PDF downloaded', detail: filename) : AppToast.error(context, 'Couldn’t save the PDF');
  } catch (_) {
    if (context.mounted) AppToast.error(context, 'Couldn’t create the PDF');
  }
}

Future<void> printPdf(BuildContext context, String name, Future<Uint8List> Function() build) async {
  try {
    await Printing.layoutPdf(name: name, onLayout: (_) => build());
  } catch (_) {
    if (context.mounted) AppToast.error(context, 'Couldn’t open the print dialog');
  }
}

// ── widgets ───────────────────────────────────────────────────────────
class FinanceHeader extends StatelessWidget {
  const FinanceHeader({super.key, required this.title, required this.subtitle, this.actions = const [], this.bottom});
  final String title, subtitle;
  final List<Widget> actions;
  final Widget? bottom;
  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Container(
      color: context.headerBg,
      padding: EdgeInsets.fromLTRB(18, top + 14, 18, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
            Text(subtitle, style: TextStyle(fontSize: 13, color: context.textSub, fontWeight: FontWeight.w600)),
          ])),
          ...actions,
        ]),
        if (bottom != null) ...[const SizedBox(height: 12), bottom!],
      ]),
    );
  }
}

class HeaderIconButton extends StatelessWidget {
  const HeaderIconButton({super.key, required this.icon, required this.tooltip, required this.onTap, this.primary = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool primary;
  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Padding(
      padding: const EdgeInsets.only(left: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(width: 42, height: 42,
          decoration: BoxDecoration(
            color: primary ? kOrange : context.cardBg, borderRadius: BorderRadius.circular(14),
            border: primary ? null : Border.all(color: context.border)),
          child: Icon(icon, color: primary ? Colors.white : kOrange, size: 21)),
      ),
    ),
  );
}

/// Summary card; tappable ones filter the table below.
class StatCard extends StatelessWidget {
  const StatCard({super.key, required this.label, required this.value, required this.icon, required this.color,
    this.onTap, this.selected = false, this.hint});
  final String label, value;
  final String? hint;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;
  final bool selected;
  @override
  Widget build(BuildContext context) => Material(
    color: selected ? color.withValues(alpha: 0.10) : context.cardBg,
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(16),
            border: Border.all(color: selected ? color : context.border, width: selected ? 1.5 : 1)),
        child: Row(children: [
          Container(width: 36, height: 36, decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: color, size: 19)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: context.textSub, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                child: Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: context.textPrimary))),
            if (hint != null) Text(hint!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: context.textHint)),
          ])),
        ]),
      ),
    ),
  );
}

/// Responsive grid of StatCards (2 columns on phones, up to 4 on desktop).
class StatGrid extends StatelessWidget {
  const StatGrid({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, c) {
    final cols = c.maxWidth >= 1100 ? 4 : c.maxWidth >= 640 ? 3 : 2;
    final w = (c.maxWidth - (cols - 1) * 10) / cols;
    return Wrap(spacing: 10, runSpacing: 10, children: [for (final ch in children) SizedBox(width: w, child: ch)]);
  });
}

class StatusPill extends StatelessWidget {
  const StatusPill(this.label, this.color, {super.key});
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      const SizedBox(width: 5),
      Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
    ]),
  );
}

class FilterBox<T> extends StatelessWidget {
  const FilterBox({super.key, required this.value, required this.items, required this.onChanged, this.width});
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;
  final double? width;
  @override
  Widget build(BuildContext context) => Container(
    width: width, height: 40,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    decoration: BoxDecoration(color: context.cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: context.border)),
    child: DropdownButtonHideUnderline(child: DropdownButton<T>(
      value: value, items: items, onChanged: onChanged, isExpanded: true,
      icon: const Icon(Icons.expand_more_rounded, size: 20, color: kOrange),
      dropdownColor: context.cardBg, borderRadius: BorderRadius.circular(12),
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: context.textPrimary),
    )),
  );
}

class SearchBox extends StatelessWidget {
  const SearchBox({super.key, required this.hint, required this.onChanged, this.width});
  final String hint;
  final ValueChanged<String> onChanged;
  final double? width;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: width, height: 40,
    child: TextField(
      onChanged: onChanged,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        hintText: hint, isDense: true, prefixIcon: const Icon(Icons.search_rounded, size: 19),
        filled: true, fillColor: context.cardBg,
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.border)),
      ),
    ),
  );
}

/// Date-range chip: tap to pick, ✕ to clear.
class DateRangeBox extends StatelessWidget {
  const DateRangeBox({super.key, required this.range, required this.onChanged});
  final DateTimeRange? range;
  final ValueChanged<DateTimeRange?> onChanged;
  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(12),
    onTap: () async {
      final r = await showDateRangePicker(context: context, firstDate: DateTime(2020), lastDate: DateTime(2100), initialDateRange: range);
      if (r != null) onChanged(DateTimeRange(start: r.start, end: DateTime(r.end.year, r.end.month, r.end.day, 23, 59, 59)));
    },
    child: Container(
      height: 40, padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(color: context.cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: range != null ? kOrange : context.border)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.date_range_outlined, size: 17, color: kOrange),
        const SizedBox(width: 6),
        Text(range == null ? 'Date range' : '${DateFormat('dd MMM yy').format(range!.start)} – ${DateFormat('dd MMM yy').format(range!.end)}',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary)),
        if (range != null) ...[
          const SizedBox(width: 4),
          InkWell(onTap: () => onChanged(null), child: Icon(Icons.close_rounded, size: 16, color: context.textHint)),
        ],
      ]),
    ),
  );
}

/// Excel-like scrollable table: header row, data rows, optional totals row.
class FinanceTable extends StatelessWidget {
  const FinanceTable({super.key, required this.columns, required this.rows, this.totals, this.numeric = const {}});
  final List<String> columns;
  final List<List<Widget>> rows;
  final List<Widget>? totals;
  final Set<int> numeric;
  @override
  Widget build(BuildContext context) {
    final head = TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: context.textSub);
    return Container(
      decoration: BoxDecoration(color: context.cardBg, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.border)),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 42, dataRowMinHeight: 44, dataRowMaxHeight: 58, columnSpacing: 22, horizontalMargin: 14,
          headingRowColor: WidgetStatePropertyAll(context.surface2),
          columns: [for (var i = 0; i < columns.length; i++) DataColumn(label: Text(columns[i], style: head), numeric: numeric.contains(i))],
          rows: [
            for (final r in rows) DataRow(cells: [for (final c in r) DataCell(c)]),
            if (totals != null)
              DataRow(color: WidgetStatePropertyAll(kOrange.withValues(alpha: 0.07)),
                  cells: [for (final c in totals!) DataCell(DefaultTextStyle.merge(style: const TextStyle(fontWeight: FontWeight.w800), child: c))]),
          ],
        ),
      ),
    );
  }
}

Text cellText(BuildContext context, String s, {bool bold = false, Color? color}) => Text(s,
    style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w700 : FontWeight.w500, color: color ?? context.textPrimary));

/// Standard error toast for a failed API call.
void apiError(BuildContext context, Object e, String what) =>
    AppToast.error(context, what, detail: ApiClient.errorMessage(e));
