import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import 'extras.dart';
import 'main.dart';
import 'messaging.dart';

const incGreen = Color(0xFF16A34A);
const _ink = Color(0xFF1B1F2A);

const _months = [
  'يناير',
  'فبراير',
  'مارس',
  'أبريل',
  'مايو',
  'يونيو',
  'يوليو',
  'أغسطس',
  'سبتمبر',
  'أكتوبر',
  'نوفمبر',
  'ديسمبر',
];

String _two(int v) => v.toString().padLeft(2, '0');
DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
String _ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';
String _isoStart(DateTime d) => '${_ymd(d)}T00:00:00.000';
String _isoEnd(DateTime d) => '${_ymd(d)}T23:59:59.999999';

// ---------------- البيانات ----------------

class Inc {
  final int id, cur;
  final double amt;
  final String date, note;
  Inc(this.id, this.cur, this.amt, this.date, this.note);
  DateTime get dt => DateTime.parse(date);
}

Inc _inc(Map<String, Object?> r) => Inc(
    r['id'] as int,
    r['currency_id'] as int,
    (r['amount'] as num).toDouble(),
    r['date'] as String,
    (r['note'] ?? '') as String);

Future<List<Inc>> loadIncome(DateTime? from, DateTime? to) async {
  await ensureTables();
  final w = <String>[];
  final a = <Object?>[];
  if (from != null) {
    w.add('date>=?');
    a.add(_isoStart(from));
  }
  if (to != null) {
    w.add('date<=?');
    a.add(_isoEnd(to));
  }
  final r = await db.query('income',
      where: w.isEmpty ? null : w.join(' AND '),
      whereArgs: w.isEmpty ? null : a,
      orderBy: 'date DESC, id DESC');
  return r.map(_inc).toList();
}

Map<int, double> totalsOf(Iterable<Inc> l) {
  final m = <int, double>{};
  for (final e in l) {
    m[e.cur] = (m[e.cur] ?? 0) + e.amt;
  }
  return m;
}

String totalsText(Map<int, double> m) {
  if (m.isEmpty) return '0 ${sym(defCur)}';
  final ks = m.keys.toList()..sort();
  return ks.map((c) => '${nf(m[c]!)} ${sym(c)}').join(' | ');
}

List<String> _totalLines(List<Inc> l) {
  final t = totalsOf(l);
  final out = <String>[];
  for (final c in (t.keys.toList()..sort())) {
    out.add('إجمالي الدخل: ${nf(t[c]!)} ${sym(c)}');
  }
  if (out.isEmpty) out.add('إجمالي الدخل: 0');
  out.add('عدد العمليات: ${l.length}');
  return out;
}

Future<void> _editInc(BuildContext c, Inc e, Future<void> Function() after) async {
  await Navigator.push(c, MaterialPageRoute(builder: (_) => IncomeEntryPage(edit: e)));
  await after();
}

Future<void> _delInc(BuildContext c, Inc e, Future<void> Function() after) async {
  if (!await confirm(c, 'حذف الدخل', 'هل تريد حذف هذه العملية؟')) return;
  await db.delete('income', where: 'id=?', whereArgs: [e.id]);
  await after();
}

Widget incTile(BuildContext c, Inc e, Future<void> Function() after) => tile(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: ListTile(
        isThreeLine: e.note.isNotEmpty,
        leading: CircleAvatar(
            backgroundColor: incGreen.withValues(alpha: .12),
            child: const Icon(Icons.trending_up_rounded, color: incGreen)),
        title: Text('${nf(e.amt)} ${sym(e.cur)}',
            style: const TextStyle(fontWeight: FontWeight.w800, color: incGreen)),
        subtitle: Text([dt12(e.dt), if (e.note.isNotEmpty) e.note].join('\n')),
        trailing: PopupMenuButton<String>(
          onSelected: (v) => v == 'e' ? _editInc(c, e, after) : _delInc(c, e, after),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'e', child: Text('تعديل')),
            PopupMenuItem(value: 'd', child: Text('حذف')),
          ],
        ),
      ),
    );

// ---------------- الشاشة الرئيسية للدخل ----------------

class IncomePage extends StatefulWidget {
  const IncomePage({super.key});
  @override
  State<IncomePage> createState() => _IncomePageState();
}

class _IncomePageState extends State<IncomePage> {
  List<Inc> today = [];
  Map<int, double> dayT = {}, monthT = {}, yearT = {};

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final n = DateTime.now();
    final d = await loadIncome(n, n);
    final m = await loadIncome(DateTime(n.year, n.month, 1), DateTime(n.year, n.month + 1, 0));
    final y = await loadIncome(DateTime(n.year, 1, 1), DateTime(n.year, 12, 31));
    if (!mounted) return;
    setState(() {
      today = d;
      dayT = totalsOf(d);
      monthT = totalsOf(m);
      yearT = totalsOf(y);
    });
  }

  Future<void> add() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const IncomeEntryPage()));
    load();
  }

  Future<void> report() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const IncomeReportPage()));
    load();
  }

  Widget stat(String t, Map<int, double> m) => Expanded(
        child: tile(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t,
                  style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
              const SizedBox(height: 6),
              Text(totalsText(m),
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final keys = dayT.keys.toList()..sort();
    return Scaffold(
      appBar: bar('دخل المحل'),
      floatingActionButton: FloatingActionButton.extended(
          onPressed: add,
          icon: const Icon(Icons.add_rounded),
          label: const Text('إضافة دخل')),
      body: ListView(padding: const EdgeInsets.only(bottom: 100), children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 14),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [Color(0xFF0F9D58), Color(0xFF34C77B)],
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft),
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                    color: incGreen.withValues(alpha: .28),
                    blurRadius: 18,
                    offset: const Offset(0, 8))
              ]),
          child: Column(children: [
            Text('دخل اليوم  •  ${dmy(DateTime.now())}',
                style: const TextStyle(color: Colors.white70, fontSize: 13.5)),
            const SizedBox(height: 6),
            for (final c in keys)
              Text('${nf(dayT[c]!)} ${sym(c)}',
                  style: const TextStyle(
                      color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800)),
            if (keys.isEmpty)
              Text('0 ${sym(defCur)}',
                  style: const TextStyle(
                      color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text('${today.length} عملية',
                style: const TextStyle(color: Colors.white70, fontSize: 13.5)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            stat('هذا الشهر', monthT),
            const SizedBox(width: 12),
            stat('هذه السنة', yearT),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
                onPressed: report,
                icon: const Icon(Icons.assessment_rounded),
                label: const Text('كشف الدخل (يومي / شهري / سنوي / مخصص)')),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 10, 18, 6),
          child: Text('عمليات اليوم',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ),
        if (today.isEmpty)
          const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('لا يوجد دخل مسجل اليوم')))
        else
          for (final e in today) incTile(context, e, load),
      ]),
    );
  }
}

// ---------------- إضافة / تعديل دخل ----------------

class IncomeEntryPage extends StatefulWidget {
  final Inc? edit;
  const IncomeEntryPage({super.key, this.edit});
  @override
  State<IncomeEntryPage> createState() => _IncomeEntryPageState();
}

class _IncomeEntryPageState extends State<IncomeEntryPage> {
  final amountC = TextEditingController(), noteC = TextEditingController();
  int cur = defCur;
  late DateTime when;

  @override
  void initState() {
    super.initState();
    final e = widget.edit;
    if (e != null) {
      amountC.text = e.amt == e.amt.roundToDouble() ? e.amt.toStringAsFixed(0) : '${e.amt}';
      noteC.text = e.note;
      cur = e.cur;
      when = e.dt;
    } else {
      when = DateTime.now();
    }
  }

  Future<void> pickDate() async {
    final d = await showDatePicker(
        context: context,
        initialDate: when,
        firstDate: DateTime(2000),
        lastDate: DateTime(2100));
    if (d == null) return;
    setState(() => when = DateTime(d.year, d.month, d.day, when.hour, when.minute, when.second));
  }

  Future<void> save() async {
    final a = double.tryParse(amountC.text.trim());
    if (a == null || a <= 0) {
      snack(context, 'اكتب مبلغاً صحيحاً');
      return;
    }
    await ensureTables();
    final data = {
      'date': when.toIso8601String(),
      'amount': a,
      'currency_id': cur,
      'note': noteC.text.trim(),
    };
    if (widget.edit == null) {
      await db.insert('income', data);
    } else {
      await db.update('income', data, where: 'id=?', whereArgs: [widget.edit!.id]);
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> remove() async {
    if (!await confirm(context, 'حذف الدخل', 'هل تريد حذف هذه العملية؟')) return;
    await db.delete('income', where: 'id=?', whereArgs: [widget.edit!.id]);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: bar(widget.edit == null ? 'إضافة دخل' : 'تعديل الدخل', actions: [
          if (widget.edit != null)
            IconButton(icon: const Icon(Icons.delete_rounded), onPressed: remove),
        ]),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          gap(TextField(
              controller: amountC,
              autofocus: widget.edit == null,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
              decoration: deco('المبلغ'))),
          gap(DropdownButtonFormField<int>(
            value: cur,
            decoration: deco('العملة'),
            items: curs.entries
                .map((e) => DropdownMenuItem(
                    value: e.key, child: Text('${e.value['name']} (${e.value['symbol']})')))
                .toList(),
            onChanged: (v) => setState(() => cur = v!),
          )),
          gap(TextField(
              controller: noteC, decoration: deco('البيان (اختياري) مثل: مبيعات اليوم'))),
          gap(OutlinedButton.icon(
              onPressed: pickDate,
              icon: const Icon(Icons.event_rounded),
              label: Text('التاريخ: ${dmy(when)}  ${t12(when)}'))),
          const SizedBox(height: 16),
          FilledButton(onPressed: save, child: const Text('حفظ')),
        ]),
      );
}

// ---------------- كشف الدخل ----------------

class _R3 {
  final String amount, note, date;
  _R3(this.amount, this.note, this.date);
}

class IncomeReportPage extends StatefulWidget {
  const IncomeReportPage({super.key});
  @override
  State<IncomeReportPage> createState() => _IncomeReportPageState();
}

class _IncomeReportPageState extends State<IncomeReportPage> {
  String period = 'day';
  DateTime? from, to;
  int? curF;
  bool grouped = false;
  List<Inc> all = [];

  @override
  void initState() {
    super.initState();
    _setRange('day');
    load();
  }

  void _setRange(String p) {
    final n = DateTime.now();
    period = p;
    if (p == 'all') {
      from = null;
      to = null;
    } else if (p == 'day') {
      from = _day(n);
      to = from;
    } else if (p == 'month') {
      from = DateTime(n.year, n.month, 1);
      to = DateTime(n.year, n.month + 1, 0);
    } else if (p == 'year') {
      from = DateTime(n.year, 1, 1);
      to = DateTime(n.year, 12, 31);
    } else {
      from ??= DateTime(n.year, n.month, 1);
      to ??= _day(n);
    }
  }

  Future<void> load() async {
    final r = await loadIncome(from, to);
    if (!mounted) return;
    setState(() => all = r);
  }

  Future<void> choose(String p) async {
    setState(() => _setRange(p));
    await load();
  }

  Future<void> shift(int dir) async {
    final f = from ?? _day(DateTime.now());
    setState(() {
      if (period == 'day') {
        from = DateTime(f.year, f.month, f.day + dir);
        to = from;
      } else if (period == 'month') {
        from = DateTime(f.year, f.month + dir, 1);
        to = DateTime(from!.year, from!.month + 1, 0);
      } else if (period == 'year') {
        from = DateTime(f.year + dir, 1, 1);
        to = DateTime(from!.year, 12, 31);
      }
    });
    await load();
  }

  Future<void> pickDate(bool isFrom) async {
    final d = await showDatePicker(
        context: context,
        initialDate: (isFrom ? from : to) ?? DateTime.now(),
        firstDate: DateTime(2000),
        lastDate: DateTime(2100));
    if (d == null) return;
    setState(() {
      if (isFrom) {
        from = d;
      } else {
        to = d;
      }
    });
    await load();
  }

  List<Inc> get shown => curF == null ? all : all.where((e) => e.cur == curF).toList();

  String get periodTitle {
    switch (period) {
      case 'day':
        return dmy(from!);
      case 'month':
        return '${_months[from!.month - 1]} ${from!.year}';
      case 'year':
        return '${from!.year}';
      case 'custom':
        return 'من ${from == null ? '-' : dmy(from!)} إلى ${to == null ? '-' : dmy(to!)}';
      default:
        return 'جميع الفترات';
    }
  }

  bool get _byMonth =>
      period == 'year' ||
      period == 'all' ||
      (period == 'custom' && from != null && to != null && to!.difference(from!).inDays > 92);

  List<_R3> rowsFor(List<Inc> l) {
    if (!grouped) {
      return [for (final e in l) _R3('${nf(e.amt)} ${sym(e.cur)}', e.note, dt12(e.dt))];
    }
    final groups = <String, Map<int, List<double>>>{};
    final labels = <String, String>{};
    for (final e in l) {
      final d = e.dt;
      final key = _byMonth ? '${d.year}-${_two(d.month)}' : _ymd(d);
      labels[key] = _byMonth ? '${_months[d.month - 1]} ${d.year}' : dmy(d);
      groups
          .putIfAbsent(key, () => <int, List<double>>{})
          .putIfAbsent(e.cur, () => <double>[])
          .add(e.amt);
    }
    final keys = groups.keys.toList()..sort((a, b) => b.compareTo(a));
    final out = <_R3>[];
    for (final k in keys) {
      final byCur = groups[k]!;
      for (final c in (byCur.keys.toList()..sort())) {
        final v = byCur[c]!;
        final sum = v.fold<double>(0, (s, x) => s + x);
        out.add(_R3('${nf(sum)} ${sym(c)}', '${v.length} عملية', labels[k]!));
      }
    }
    return out;
  }

  String get _curSuffix => curF == null ? '' : ' - ${curs[curF]?['name'] ?? ''}';

  Future<void> sharePdf() async {
    final l = shown;
    final shop = await appName();
    final rows = rowsFor(l).reversed.toList();
    final d = _PdfData(shop, 'كشف دخل المحل', periodTitle + _curSuffix, rows, _totalLines(l));
    if (!mounted) return;
    final path = await _makePdf(context, d);
    if (!mounted) return;
    if (path == null) {
      snack(context, 'تعذر تجهيز الملف');
      return;
    }
    await Share.shareXFiles([XFile(path, mimeType: 'application/pdf')],
        text: 'كشف دخل $shop');
  }

  Future<String> _text() async {
    final l = shown;
    final shop = await appName();
    final rows = rowsFor(l).reversed.toList();
    final b = StringBuffer('$shop\nكشف دخل المحل\n$periodTitle$_curSuffix\n\n');
    for (var i = 0; i < rows.length && i < 100; i++) {
      final r = rows[i];
      b.write('• ${r.date}  ${r.amount}${r.note.isEmpty ? '' : '  ${r.note}'}\n');
    }
    if (rows.length > 100) b.write('... و ${rows.length - 100} أخرى\n');
    b.write('\n${_totalLines(l).join('\n')}');
    return b.toString();
  }

  Widget chip(String label, String p) =>
      ChoiceChip(label: Text(label), selected: period == p, onSelected: (_) => choose(p));

  Widget mini(String t, String v) => Expanded(
        child: Column(children: [
          Text(t, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          const SizedBox(height: 3),
          Text(v,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w800)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final l = shown;
    final t = totalsOf(l);
    final tk = t.keys.toList()..sort();
    final days = l.map((e) => _ymd(e.dt)).toSet().length;
    final nav = period == 'day' || period == 'month' || period == 'year';
    final rows = rowsFor(l);
    return Scaffold(
      appBar: bar('كشف دخل المحل', actions: [
        PopupMenuButton<String>(
          icon: const Icon(Icons.ios_share_rounded),
          onSelected: (v) async {
            if (v == 'pdf') {
              await sharePdf();
            } else if (v == 'text') {
              await Share.share(await _text());
            } else if (v == 'copy') {
              final s = await _text();
              await Clipboard.setData(ClipboardData(text: s));
              if (mounted) snack(context, 'تم نسخ الكشف');
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'pdf', child: Text('إرسال PDF')),
            PopupMenuItem(value: 'text', child: Text('إرسال كنص')),
            PopupMenuItem(value: 'copy', child: Text('نسخ')),
          ],
        ),
      ]),
      body: ListView(padding: const EdgeInsets.only(bottom: 30), children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Wrap(spacing: 8, children: [
            chip('يومي', 'day'),
            chip('شهري', 'month'),
            chip('سنوي', 'year'),
            chip('الكل', 'all'),
            chip('مخصص', 'custom'),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: Row(children: [
            IconButton.filledTonal(
                onPressed: nav ? () => shift(-1) : null,
                icon: const Icon(Icons.chevron_right_rounded)),
            Expanded(
                child: Text(period == 'custom' ? 'فترة مخصصة' : periodTitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            IconButton.filledTonal(
                onPressed: nav ? () => shift(1) : null,
                icon: const Icon(Icons.chevron_left_rounded)),
          ]),
        ),
        if (period == 'custom')
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
            child: Row(children: [
              Expanded(
                  child: OutlinedButton(
                      onPressed: () => pickDate(true),
                      child: Text('من: ${from == null ? '-' : dmy(from!)}'))),
              const SizedBox(width: 8),
              Expanded(
                  child: OutlinedButton(
                      onPressed: () => pickDate(false),
                      child: Text('إلى: ${to == null ? '-' : dmy(to!)}'))),
            ]),
          ),
        if (curs.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
            child: Wrap(spacing: 8, children: [
              ChoiceChip(
                  label: const Text('كل العملات'),
                  selected: curF == null,
                  onSelected: (_) => setState(() => curF = null)),
              for (final e in curs.entries)
                ChoiceChip(
                    label: Text('${e.value['name']}'),
                    selected: curF == e.key,
                    onSelected: (_) => setState(() => curF = e.key)),
            ]),
          ),
        Container(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [Color(0xFF0F9D58), Color(0xFF34C77B)],
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft),
              borderRadius: BorderRadius.circular(22)),
          child: Column(children: [
            const Text('إجمالي الدخل',
                style: TextStyle(color: Colors.white70, fontSize: 13.5)),
            const SizedBox(height: 4),
            for (final c in tk)
              Text('${nf(t[c]!)} ${sym(c)}',
                  style: const TextStyle(
                      color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
            if (tk.isEmpty)
              const Text('0',
                  style: TextStyle(
                      color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
            const SizedBox(height: 12),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              mini('عدد العمليات', '${l.length}'),
              mini('أيام الدخل', '$days'),
              if (days > 1)
                mini('متوسط اليوم', tk.map((c) => '${nf(t[c]! / days)} ${sym(c)}').join('\n')),
            ]),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('تفصيلي')),
              ButtonSegment(value: true, label: Text('مجمّع')),
            ],
            selected: {grouped},
            onSelectionChanged: (s) => setState(() => grouped = s.first),
          ),
        ),
        if (l.isEmpty)
          const Padding(
              padding: EdgeInsets.all(24), child: Center(child: Text('لا توجد عمليات في هذه الفترة')))
        else if (!grouped)
          for (final e in l) incTile(context, e, load)
        else
          for (final r in rows)
            tile(
              margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: ListTile(
                leading: CircleAvatar(
                    backgroundColor: incGreen.withValues(alpha: .12),
                    child: const Icon(Icons.calendar_today_rounded, color: incGreen, size: 20)),
                title: Text(r.date, style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text(r.note),
                trailing: Text(r.amount,
                    style: const TextStyle(fontWeight: FontWeight.w800, color: incGreen)),
              ),
            ),
      ]),
    );
  }
}

// ---------------- ملف PDF ----------------

class _PdfData {
  final String shop, title, period;
  final List<_R3> rows;
  final List<String> totals;
  _PdfData(this.shop, this.title, this.period, this.rows, this.totals);
}

Widget _pHead() => Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: const BoxDecoration(
          color: blue, borderRadius: BorderRadius.vertical(top: Radius.circular(10))),
      child: const Row(children: [
        Expanded(
            flex: 3,
            child: Text('المبلغ',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
        Expanded(
            flex: 5,
            child: Text('البيان',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
        Expanded(
            flex: 3,
            child: Text('التاريخ',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
      ]),
    );

Widget _pRow(_R3 r, int i) => Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      color: i.isOdd ? const Color(0xFFF1F5FB) : Colors.white,
      child: Row(children: [
        Expanded(
            flex: 3,
            child: Text(r.amount,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: incGreen, fontWeight: FontWeight.w700))),
        Expanded(
            flex: 5, child: Text(r.note, maxLines: 1, overflow: TextOverflow.ellipsis)),
        Expanded(
            flex: 3,
            child: Text(r.date,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12))),
      ]),
    );

Widget _pTotals(List<String> lines) => Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: const Color(0xFFEAF1FB),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: blue)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final s in lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text(s, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          ),
      ]),
    );

Widget _pPage(_PdfData d, int k, int n, List<_R3> rows) {
  final last = k == n - 1;
  return Theme(
    data: ThemeData.light(),
    child: Directionality(
      textDirection: TextDirection.rtl,
      child: DefaultTextStyle(
        style: const TextStyle(color: _ink, fontSize: 13.5, height: 1.25),
        child: Container(
          width: 600,
          height: 848,
          color: Colors.white,
          padding: const EdgeInsets.all(28),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (k == 0) ...[
              Text(d.shop,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: blue)),
              const SizedBox(height: 8),
              Container(height: 3, color: blue),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: Text(d.title,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                Text(d.period, style: const TextStyle(fontSize: 14)),
              ]),
              const SizedBox(height: 14),
            ] else ...[
              Row(children: [
                Expanded(
                    child: Text(d.shop,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w800, color: blue))),
                Text(d.title, style: const TextStyle(fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 8),
              Container(height: 2, color: blue),
              const SizedBox(height: 10),
            ],
            _pHead(),
            for (var r = 0; r < rows.length; r++) _pRow(rows[r], r),
            if (last) ...[const SizedBox(height: 14), _pTotals(d.totals)],
            const Spacer(),
            Text('صفحة ${k + 1} من $n',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 11, color: Colors.black54)),
          ]),
        ),
      ),
    ),
  );
}

List<Widget> _pPages(_PdfData d) {
  const firstCap = 17, otherCap = 22;
  final chunks = <List<_R3>>[];
  var i = 0;
  do {
    final cap = chunks.isEmpty ? firstCap : otherCap;
    final end = math.min(i + cap, d.rows.length);
    chunks.add(d.rows.sublist(i, end));
    i = end;
  } while (i < d.rows.length);
  final lastCap = chunks.length == 1 ? firstCap : otherCap;
  if (chunks.last.length > lastCap - 6) chunks.add(<_R3>[]);
  return [for (var k = 0; k < chunks.length; k++) _pPage(d, k, chunks.length, chunks[k])];
}

class _IncCapture extends StatefulWidget {
  final List<Widget> pages;
  const _IncCapture(this.pages);
  @override
  State<_IncCapture> createState() => _IncCaptureState();
}

class _IncCaptureState extends State<_IncCapture> {
  late final List<GlobalKey> keys = List.generate(widget.pages.length, (_) => GlobalKey());
  final out = <Uint8List>[];
  int i = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => step());
  }

  Future<void> step() async {
    await Future.delayed(const Duration(milliseconds: 300));
    try {
      final b = keys[i].currentContext!.findRenderObject() as RenderRepaintBoundary;
      final img = await b.toImage(pixelRatio: 2.2);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      out.add(bd!.buffer.asUint8List());
    } catch (_) {
      if (mounted) Navigator.pop(context, null);
      return;
    }
    if (!mounted) return;
    if (i + 1 < widget.pages.length) {
      setState(() => i++);
      WidgetsBinding.instance.addPostFrameCallback((_) => step());
    } else {
      Navigator.pop(context, out);
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('جاري تجهيز الملف  ${i + 1} / ${widget.pages.length}'),
            const SizedBox(height: 12),
            SizedBox(
              width: 260,
              height: 368,
              child: FittedBox(
                fit: BoxFit.contain,
                child: SizedBox(
                    width: 600,
                    height: 848,
                    child: RepaintBoundary(key: keys[i], child: widget.pages[i])),
              ),
            ),
          ]),
        ),
      );
}

Future<String?> _makePdf(BuildContext ctx, _PdfData d) async {
  final pngs = await showDialog<List<Uint8List>>(
      context: ctx,
      barrierDismissible: false,
      builder: (_) => _IncCapture(_pPages(d)));
  if (pngs == null || pngs.isEmpty) return null;
  final doc = pw.Document();
  for (final b in pngs) {
    final img = pw.MemoryImage(b);
    doc.addPage(pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Image(img, fit: pw.BoxFit.fill)));
  }
  final f = File('${Directory.systemTemp.path}/Income_${DateTime.now().millisecondsSinceEpoch}.pdf');
  await f.writeAsBytes(await doc.save());
  return f.path;
}
