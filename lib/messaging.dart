import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';
import 'package:url_launcher/url_launcher.dart';
import 'main.dart';

const tplNames = {
  'voucher_dr': 'إشعار دائن (سند عليه)',
  'voucher_cr': 'إشعار مدين (سند له)',
  'invoice': 'إشعار الفاتورة',
  'balance': 'إشعار الرصيد / المطالبة',
};

const defTpl = {
  'voucher_dr':
      'اشعار دائن\n{app}\nعليكم مبلغ {amount}\n{note}\nالرصيد {balance}\nسند رقم {no}\n{date}\n{close}',
  'voucher_cr':
      'اشعار مدين\n{app}\nلكم مبلغ {amount}\n{note}\nالرصيد {balance}\nسند رقم {no}\n{date}\n{close}',
  'invoice':
      '{app}\n{kind} رقم {no}\nحساب: {name}\n{items}\n{discount}\nالإجمالي: {amount}\n{paid}\nالمتبقي: {rest}\nالرصيد {balance}\n{date}',
  'balance': '{app}\nحساب: {name}\nالرصيد {balance}\n{date}\n{close}',
};

const defCloseOwe = 'نرجو المراجعة والتسديد 😊';
const defClosePaid = 'شكراً على حسن تعاملكم 😘';

const tplHelp =
    '{app} اسم المحل   {name} اسم الحساب   {amount} المبلغ   {note} البيان   {balance} الرصيد   {date} التاريخ والوقت   {close} عبارة الختام   {kind} نوع الفاتورة   {no} الرقم   {items} أصناف الفاتورة   {discount} الخصم   {paid} الواصل   {rest} المتبقي';

// ---------- الإعدادات ----------

Future<void> _ensureSettings() =>
    db.execute('CREATE TABLE IF NOT EXISTS settings(k TEXT PRIMARY KEY, v TEXT)');

Future<String> getSetting(String k, String def) async {
  await _ensureSettings();
  final r = await db.query('settings', where: 'k=?', whereArgs: [k]);
  return r.isEmpty ? def : r.first['v'] as String;
}

Future<void> setSetting(String k, String v) async {
  await _ensureSettings();
  await db.insert('settings', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);
}

Future<String> getTpl(String k) => getSetting('tpl3_$k', defTpl[k]!);
Future<String> appName() => getSetting('app_name', 'المحاسب');
Future<String> closeFor(bool owe) =>
    getSetting(owe ? 'close_owe' : 'close_paid', owe ? defCloseOwe : defClosePaid);

// مفتاح الدولة لأرقام واتساب
String waCc = '967';

Future<void> loadCc() async {
  final v = (await getSetting('country_code', '967')).replaceAll(RegExp(r'[^0-9]'), '');
  waCc = v.isEmpty ? '967' : v;
}

// ---------- تنسيق ----------

String nf(double v) {
  final a = v.abs();
  final whole = (a - a.roundToDouble()).abs() < 0.005;
  final s = whole ? a.roundToDouble().toStringAsFixed(0) : a.toStringAsFixed(2);
  final parts = s.split('.');
  final ip = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ',');
  return '${v < 0 ? '-' : ''}$ip${parts.length > 1 ? '.${parts[1]}' : ''}';
}

// يحوّل "500.00 ر.ي" إلى "500 ر.ي"
String pm(String s) {
  final m = RegExp(r'^\s*([\d.]+)\s*(.*)$').firstMatch(s);
  if (m == null) return s;
  final v = double.tryParse(m.group(1)!);
  if (v == null) return s;
  return '${nf(v)} ${m.group(2)}'.trim();
}

String balIn(Map<int, double>? m, int cur) {
  final v = m?[cur] ?? 0;
  if (v.abs() < 0.005) return 'عليكم : 0 ${sym(cur)}';
  return '${v > 0 ? 'عليكم' : 'لكم'} : ${nf(v.abs())} ${sym(cur)}';
}

String balAll(Map<int, double>? m) {
  final parts = <String>[];
  (m ?? <int, double>{}).forEach((c, v) {
    if (v.abs() >= 0.005) {
      parts.add('${v > 0 ? 'عليكم' : 'لكم'} : ${nf(v.abs())} ${sym(c)}');
    }
  });
  return parts.isEmpty ? 'عليكم : 0 ${sym(defCur)}' : parts.join(' | ');
}

String balMsg(Map<int, double>? m) => balAll(m);

String fill(String tpl, Map<String, String> vars) {
  var s = tpl;
  vars.forEach((k, v) => s = s.replaceAll('{$k}', v));
  s = s.replaceAll(RegExp(r'\{[a-z]+\}'), '');
  return s.split('\n').where((l) => l.trim().isNotEmpty).join('\n');
}

// يحوّل أي صيغة رقم إلى الصيغة الدولية بدون + أو أصفار
String digits(String s) {
  var d = s.replaceAll(RegExp(r'[^0-9]'), '');
  if (d.startsWith('00')) {
    d = d.substring(2);
  } else if (d.startsWith('0')) {
    d = waCc + d.replaceFirst(RegExp(r'^0+'), '');
  } else if (!(d.startsWith(waCc) && d.length >= waCc.length + 8)) {
    d = waCc + d;
  }
  return d;
}

Set<String> channelsOf(Map<String, Object?> a) => '${a['msg_app'] ?? ''}'
    .split(',')
    .where((e) => e == 'sms' || e == 'wa')
    .toSet();

// ---------- الإنترنت والإشعارات المنتظرة ----------

Future<bool> hasNet() async {
  for (final h in ['google.com', 'cloudflare.com']) {
    try {
      final r = await InternetAddress.lookup(h).timeout(const Duration(seconds: 3));
      if (r.isNotEmpty && r.first.rawAddress.isNotEmpty) return true;
    } catch (_) {}
  }
  return false;
}

final outboxTick = ValueNotifier<int>(0);

Future<void> _ensureOutbox() => db.execute(
    'CREATE TABLE IF NOT EXISTS outbox(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, phone TEXT, text TEXT, date TEXT)');

Future<void> queueOutbox(Map<String, Object?> a, String text) async {
  await _ensureOutbox();
  await db.insert('outbox', {
    'name': a['name'],
    'phone': a['phone'],
    'text': text,
    'date': nowIso(),
  });
  outboxTick.value++;
}

Future<List<Map<String, Object?>>> outboxItems() async {
  await _ensureOutbox();
  return db.query('outbox', orderBy: 'id');
}

// ---------- فتح التطبيقات ----------

Future<bool> sendMsg(String app, String phone, String text) async {
  final e = Uri.encodeComponent(text);
  final urls = app == 'wa'
      ? [
          'whatsapp://send?phone=${digits(phone)}&text=$e',
          'https://wa.me/${digits(phone)}?text=$e',
        ]
      : ['sms:${phone.trim()}?body=$e'];
  for (final u in urls) {
    try {
      if (await launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication)) return true;
    } catch (_) {}
  }
  return false;
}

Future<void> callPhone(String phone) async {
  try {
    await launchUrl(Uri.parse('tel:${phone.trim()}'));
  } catch (_) {}
}

Future<Map<String, Object?>?> accRow(int id) async {
  final r = await db.query('accounts', where: 'id=?', whereArgs: [id]);
  return r.isEmpty ? null : r.first;
}

// إرسال ملف (PDF) مباشرة لمحادثة العميل في واتساب (كود أندرويد أصلي)، وإلا قائمة المشاركة
const _chan = MethodChannel('acc/share');

Future<bool> _waDirect(String phone, String path, String mime, String text) async {
  try {
    final r = await _chan.invokeMethod<bool>('shareToWhatsApp',
        {'phone': digits(phone), 'path': path, 'mime': mime, 'text': text});
    return r == true;
  } catch (_) {
    return false;
  }
}

Future<void> sendFileWa(
    BuildContext context, String phone, String path, String mime, String text) async {
  var ok = false;
  if (phone.trim().isNotEmpty) ok = await _waDirect(phone, path, mime, text);
  if (ok) return;
  try {
    await Share.shareXFiles([XFile(path, mimeType: mime)], text: text.isEmpty ? null : text);
  } catch (_) {
    if (context.mounted) snack(context, 'تعذر مشاركة الملف');
  }
}

class _ResumeObserver with WidgetsBindingObserver {
  final VoidCallback f;
  _ResumeObserver(this.f);
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) f();
  }
}

// ينتظر رجوع المستخدم للتطبيق (بعد فتح تطبيق آخر)
Future<void> _waitResume() {
  final c = Completer<void>();
  late _ResumeObserver o;
  o = _ResumeObserver(() {
    WidgetsBinding.instance.removeObserver(o);
    if (!c.isCompleted) c.complete();
  });
  WidgetsBinding.instance.addObserver(o);
  return c.future.timeout(const Duration(minutes: 5), onTimeout: () {
    WidgetsBinding.instance.removeObserver(o);
  });
}

// ---------- الإرسال (نص لكل القنوات) ----------

Future<void> sendVia(BuildContext context, Map<String, Object?> a, String text) async {
  final phone = ((a['phone'] ?? '') as String).trim();
  var ch = channelsOf(a);
  if (ch.isEmpty) ch = {'sms'};
  var first = true;
  for (final c in ['sms', 'wa']) {
    if (!ch.contains(c)) continue;
    if (!first) await _waitResume();
    first = false;
    if (!context.mounted) return;
    if (phone.isEmpty) {
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) snack(context, 'لا يوجد رقم تلفون، تم نسخ النص');
      return;
    }
    if (c == 'wa') {
      final online = await hasNet();
      final ok = await sendMsg('wa', phone, text);
      if (!ok) {
        await queueOutbox(a, text);
        if (context.mounted) {
          snack(context, 'تعذر فتح واتساب، حُفظ الإشعار في قائمة الإشعارات المنتظرة');
        }
      } else if (!online) {
        await _waitResume();
        if (!context.mounted) return;
        final shown = await confirm(
            context,
            'لا يوجد إنترنت',
            'هل ظهرت رسالتك داخل محادثة العميل في واتساب؟\n'
                'إذا ظهرت فسيرسلها واتساب تلقائياً عند عودة الإنترنت.\n'
                'إذا لم تظهر سأحفظها لك وأذكّرك بإرسالها لاحقاً.');
        if (!shown) {
          await queueOutbox(a, text);
          if (context.mounted) {
            snack(context, 'تم حفظ الإشعار، ستجده في الإشعارات المنتظرة');
          }
        }
      }
    } else {
      final ok = await sendMsg('sms', phone, text);
      if (!ok && context.mounted) snack(context, 'تعذر فتح تطبيق الرسائل');
    }
  }
}

Future<void> sendNotice(BuildContext context, Map<String, Object?> a, String kind,
    Map<String, String> vars) async {
  final v = {
    ...vars,
    'app': await appName(),
    'name': a['name'] as String,
    'date': dt12(DateTime.now()),
  };
  final text = fill(await getTpl(kind), v);
  if (!context.mounted) return;
  await sendVia(context, a, text);
}

// زر الرسالة في بطاقة الحساب وفي أرصدة الحسابات
Future<void> sendBalanceMsg(BuildContext context, int id) async {
  final a = await accRow(id);
  if (a == null) return;
  if (((a['phone'] ?? '') as String).trim().isEmpty) {
    if (context.mounted) snack(context, 'لا يوجد رقم تلفون لهذا الحساب');
    return;
  }
  final bal = (await balances())[id];
  final owe = (bal ?? <int, double>{}).values.any((v) => v > 0.005);
  final close = await closeFor(owe);
  if (!context.mounted) return;
  await sendNotice(context, a, 'balance', {'balance': balAll(bal), 'close': close});
}

// بعد حفظ سند أو فاتورة: حسب إعداد الحساب (لا ترسل / بعد التأكيد / تلقائي)
Future<void> afterSave(
    BuildContext context, int id, String kind, Map<String, String> vars) async {
  final a = await accRow(id);
  if (a == null) return;
  final phone = ((a['phone'] ?? '') as String).trim();
  final mode = (a['msg_mode'] ?? 'none') as String;
  if (phone.isEmpty || mode == 'none' || a['cat'] == 'boxes') return;
  if (channelsOf(a).isEmpty) return;
  if (!context.mounted) return;
  if (mode == 'confirm' &&
      !await confirm(context, 'تم الحفظ', 'هل تريد إرسال إشعار للعميل؟')) {
    return;
  }
  final bal = (await balances())[id];
  final cur = int.tryParse(vars['cur'] ?? '');
  var k = kind;
  var close = '';
  if (kind == 'voucher') {
    final owe = vars['side'] == 'عليكم';
    k = owe ? 'voucher_dr' : 'voucher_cr';
    close = await closeFor(owe);
  }
  final v = {...vars, 'close': close};
  v['amount'] = pm(vars['amount'] ?? '');
  if (vars.containsKey('rest')) v['rest'] = pm(vars['rest']!);
  v['balance'] = cur != null ? balIn(bal, cur) : balAll(bal);
  if (!context.mounted) return;
  await sendNotice(context, a, k, v);
}

// ---------- الإشعارات المنتظرة ----------

class OutboxBanner extends StatefulWidget {
  const OutboxBanner({super.key});
  @override
  State<OutboxBanner> createState() => _OutboxBannerState();
}

class _OutboxBannerState extends State<OutboxBanner> with WidgetsBindingObserver {
  int n = 0;
  bool online = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    outboxTick.addListener(load);
    timer = Timer.periodic(const Duration(seconds: 8), (_) => load());
    load();
  }

  @override
  void dispose() {
    timer?.cancel();
    outboxTick.removeListener(load);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) load();
  }

  Future<void> load() async {
    final items = await outboxItems();
    final net = items.isEmpty ? false : await hasNet();
    if (!mounted) return;
    setState(() {
      n = items.length;
      online = net;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (n == 0) return const SizedBox.shrink();
    final c = online ? Colors.green.shade700 : orange;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () async {
          await Navigator.push(
              context, MaterialPageRoute(builder: (_) => const OutboxPage()));
          load();
        },
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: c.withValues(alpha: .13),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: c)),
          child: Row(children: [
            Icon(online ? Icons.wifi_rounded : Icons.wifi_off_rounded, color: c),
            const SizedBox(width: 10),
            Expanded(
                child: Text(
                    online
                        ? 'الإنترنت رجع، لديك $n إشعار واتساب جاهز للإرسال'
                        : '$n إشعار واتساب بانتظار الإنترنت',
                    style: const TextStyle(fontWeight: FontWeight.w800))),
            const Icon(Icons.chevron_left_rounded),
          ]),
        ),
      ),
    );
  }
}

class OutboxPage extends StatefulWidget {
  const OutboxPage({super.key});
  @override
  State<OutboxPage> createState() => _OutboxPageState();
}

class _OutboxPageState extends State<OutboxPage> {
  List<Map<String, Object?>> rows = [];
  bool online = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final r = await outboxItems();
    final n = await hasNet();
    if (!mounted) return;
    setState(() {
      rows = r;
      online = n;
    });
  }

  Future<void> send(Map<String, Object?> r) async {
    final ok = await sendMsg('wa', (r['phone'] ?? '') as String, (r['text'] ?? '') as String);
    if (!ok) {
      if (mounted) snack(context, 'تعذر فتح واتساب');
      return;
    }
    await _waitResume();
    if (!mounted) return;
    if (await confirm(context, 'تم الإرسال؟',
        'هل أرسلت الرسالة في واتساب؟ سيتم حذفها من هذه القائمة.')) {
      await db.delete('outbox', where: 'id=?', whereArgs: [r['id']]);
      outboxTick.value++;
    }
    load();
  }

  Future<void> del(Map<String, Object?> r) async {
    if (!await confirm(context, 'حذف الإشعار', 'هل تريد حذف هذا الإشعار دون إرساله؟')) return;
    await db.delete('outbox', where: 'id=?', whereArgs: [r['id']]);
    outboxTick.value++;
    load();
  }

  @override
  Widget build(BuildContext context) {
    final c = online ? Colors.green.shade700 : orange;
    return Scaffold(
      appBar: bar('إشعارات واتساب المنتظرة'),
      body: ListView(padding: const EdgeInsets.only(bottom: 30), children: [
        Container(
          margin: const EdgeInsets.fromLTRB(14, 4, 14, 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              color: c.withValues(alpha: .14), borderRadius: BorderRadius.circular(16)),
          child: Row(children: [
            Icon(online ? Icons.wifi_rounded : Icons.wifi_off_rounded, color: c),
            const SizedBox(width: 10),
            Expanded(
                child: Text(
                    online ? 'الإنترنت متصل، يمكنك إرسال الإشعارات الآن' : 'لا يوجد إنترنت حالياً',
                    style: const TextStyle(fontWeight: FontWeight.w700))),
            IconButton(icon: const Icon(Icons.refresh_rounded), onPressed: load),
          ]),
        ),
        if (rows.isEmpty)
          const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('لا توجد إشعارات منتظرة'))),
        for (final r in rows)
          tile(
            margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: ListTile(
              isThreeLine: true,
              title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text(
                  '${dt12(DateTime.parse(r['date'] as String))}\n${r['text']}',
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                    icon: Icon(Icons.send_rounded, color: Colors.green.shade700),
                    onPressed: () => send(r)),
                IconButton(icon: const Icon(Icons.delete_rounded), onPressed: () => del(r)),
              ]),
            ),
          ),
      ]),
    );
  }
}

// ---------- شاشة قوالب الرسائل ----------

class MessagesSettingsPage extends StatefulWidget {
  const MessagesSettingsPage({super.key});
  @override
  State<MessagesSettingsPage> createState() => _MessagesSettingsPageState();
}

class _MessagesSettingsPageState extends State<MessagesSettingsPage> {
  final cs = {for (final k in tplNames.keys) k: TextEditingController()};
  final owe = TextEditingController(),
      paid = TextEditingController(),
      cc = TextEditingController();

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    owe.text = await closeFor(true);
    paid.text = await closeFor(false);
    cc.text = await getSetting('country_code', '967');
    for (final k in tplNames.keys) {
      cs[k]!.text = await getTpl(k);
    }
    if (mounted) setState(() {});
  }

  Future<void> save() async {
    await setSetting('close_owe', owe.text);
    await setSetting('close_paid', paid.text);
    await setSetting('country_code', cc.text.replaceAll(RegExp(r'[^0-9]'), ''));
    await loadCc();
    for (final k in tplNames.keys) {
      await setSetting('tpl3_$k', cs[k]!.text);
    }
    if (mounted) snack(context, 'تم الحفظ');
  }

  void reset() {
    owe.text = defCloseOwe;
    paid.text = defClosePaid;
    for (final k in tplNames.keys) {
      cs[k]!.text = defTpl[k]!;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: bar('قوالب الرسائل'),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          gap(TextField(
              controller: cc,
              keyboardType: TextInputType.number,
              decoration: deco('مفتاح الدولة لأرقام واتساب (اليمن 967)'))),
          gap(TextField(
              controller: owe, decoration: deco('عبارة الختام عند "عليكم" (اشعار دائن)'))),
          gap(TextField(
              controller: paid, decoration: deco('عبارة الختام عند "لكم / واصل" (اشعار مدين)'))),
          const SizedBox(height: 6),
          const Text(tplHelp, style: TextStyle(fontSize: 12, color: Colors.black54)),
          const SizedBox(height: 8),
          for (final k in tplNames.keys)
            gap(TextField(
              controller: cs[k],
              maxLines: 8,
              minLines: 4,
              decoration: deco(tplNames[k]!),
            )),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: FilledButton(onPressed: save, child: const Text('حفظ'))),
            const SizedBox(width: 8),
            Expanded(
                child: OutlinedButton(
                    onPressed: reset, child: const Text('استعادة الافتراضي'))),
          ]),
        ]),
      );
}
