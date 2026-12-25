import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'extras.dart';
import 'main.dart';
import 'messaging.dart';

const _tables = [
  'currencies',
  'accounts',
  'docs',
  'lines',
  'settings',
  'invoices',
  'invoice_items',
  'income',
  'invoice_photos',
];

String _stamp() {
  final n = DateTime.now();
  String t(int v) => v.toString().padLeft(2, '0');
  return '${n.year}${t(n.month)}${t(n.day)}_${t(n.hour)}${t(n.minute)}';
}

// ينشئ ملف نسخة احتياطية (JSON) في مجلد مؤقت ويرجّع مساره
Future<String> createBackupFile() async {
  await ensureTables();
  final out = <String, Object?>{};
  for (final t in _tables) {
    out[t] = await db.query(t);
  }
  final text = jsonEncode({
    'app': 'smart_accountant',
    'version': 1,
    'created': nowIso(),
    'tables': out,
  });
  final f = File('${Directory.systemTemp.path}/accountant_backup_${_stamp()}.json');
  await f.writeAsString(text);
  return f.path;
}

// حفظ / مشاركة النسخة (واتساب، تيليجرام، الملفات، درايف...)
Future<bool> shareBackup(BuildContext context) async {
  try {
    final path = await createBackupFile();
    final shop = await appName();
    await Share.shareXFiles([XFile(path, mimeType: 'application/json')],
        text: 'نسخة احتياطية - $shop');
    return true;
  } catch (_) {
    if (context.mounted) snack(context, 'تعذر إنشاء النسخة الاحتياطية');
    return false;
  }
}

Map<String, dynamic>? _parse(List<int> bytes) {
  try {
    final d = jsonDecode(utf8.decode(bytes));
    if (d is! Map || d['app'] != 'smart_accountant' || d['tables'] is! Map) return null;
    return Map<String, dynamic>.from(d);
  } catch (_) {
    return null;
  }
}

// يستبدل كل البيانات الحالية ببيانات النسخة، في معاملة واحدة (كله أو لا شيء)
Future<void> _apply(Map<String, dynamic> m) async {
  await ensureTables();
  final tabs = Map<String, dynamic>.from(m['tables'] as Map);
  final cols = <String, Set<String>>{};
  for (final t in _tables) {
    final r = await db.rawQuery('PRAGMA table_info($t)');
    cols[t] = {for (final x in r) x['name'] as String};
  }
  await db.transaction((tr) async {
    for (final t in _tables) {
      await tr.delete(t);
    }
    for (final t in _tables) {
      final rows = tabs[t];
      if (rows is! List) continue;
      for (final r in rows) {
        final row = <String, Object?>{};
        (r as Map).forEach((k, v) {
          if (cols[t]!.contains(k)) row[k as String] = v as Object?;
        });
        await tr.insert(t, row);
      }
    }
  });
  await loadCurs();
  await loadCc();
  final th = await getSetting('theme', 'light');
  themeMode.value = th == 'dark' ? ThemeMode.dark : ThemeMode.light;
}

Future<void> restoreBackup(BuildContext context) async {
  final res = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
  if (res == null || res.files.isEmpty) return;
  final bytes = res.files.first.bytes;
  final m = bytes == null ? null : _parse(bytes);
  if (m == null) {
    if (context.mounted) snack(context, 'هذا الملف ليس نسخة احتياطية صالحة');
    return;
  }
  final t = m['tables'] as Map;
  int n(String k) => t[k] is List ? (t[k] as List).length : 0;
  if (!context.mounted) return;
  final ok = await confirm(
      context,
      'استعادة النسخة الاحتياطية',
      'سيتم استبدال كل البيانات الحالية ببيانات النسخة '
          '(حسابات: ${n('accounts')}، قيود: ${n('docs')}، فواتير: ${n('invoices')}). هل تريد المتابعة؟');
  if (!ok) return;
  try {
    await _apply(m);
    if (context.mounted) snack(context, 'تمت الاستعادة، ارجع للشاشة الرئيسية');
  } catch (_) {
    if (context.mounted) snack(context, 'فشلت الاستعادة، بياناتك الحالية لم تتغير');
  }
}

// يسأل عن النسخة الاحتياطية عند الضغط على رجوع من الشاشة الرئيسية
class ExitGuard extends StatelessWidget {
  final Widget child;
  const ExitGuard({super.key, required this.child});

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) return;
          final ask = await getSetting('ask_backup_exit', '1');
          if (!context.mounted) return;
          if (ask != '1') {
            SystemNavigator.pop();
            return;
          }
          final r = await showDialog<String>(
              context: context,
              builder: (d) => AlertDialog(
                    title: const Text('حفظ قاعدة البيانات قبل الخروج'),
                    content: const Text('هل ترغب بحفظ أو مشاركة نسخة من البيانات قبل الخروج؟'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(d, 'save'), child: const Text('نعم')),
                      TextButton(
                          onPressed: () => Navigator.pop(d, 'exit'), child: const Text('خروج')),
                      TextButton(
                          onPressed: () => Navigator.pop(d, 'stay'), child: const Text('بقاء')),
                    ],
                  ));
          if (!context.mounted) return;
          if (r == 'exit') {
            SystemNavigator.pop();
          } else if (r == 'save') {
            final ok = await shareBackup(context);
            if (ok && context.mounted) {
              snack(context, 'بعد الحفظ اضغط رجوع مرة ثانية واختر خروج');
            }
          }
        },
        child: child,
      );
}
