// همگام‌سازی خودکار تنظیمات: هر چیزی که اینجا ذخیره شود، اپ کاربر بی‌صدا و بدون هیچ پیامی می‌گیرد و اعمال می‌کند.
// (کلیدها داخل app_settings با پیشوند sync. ذخیره می‌شوند؛ اپ کاربر آن‌ها را با get_public_settings می‌خواند.)
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'backend.dart';
import 'main.dart';

enum _K { text, bool_, choice, json }

class _Def {
  final String key, label, hint;
  final _K kind;
  final List<List<String>> choices; // [مقدار, عنوان]
  final String? Function(String v)? check; // null = درست
  const _Def(this.key, this.label, {this.hint = '', this.kind = _K.text, this.choices = const [], this.check});
}

class _Group {
  final String title, note;
  final IconData icon;
  final Color color;
  final List<_Def> defs;
  const _Group(this.title, this.note, this.icon, this.color, this.defs);
}

String? _repo(String v) => RegExp(r'^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$').hasMatch(v) ? null : 'قالب درست: نام‌کاربری/نام‌مخزن';
String? _resolvers(String v) {
  try {
    final j = jsonDecode(v);
    if (j is! List || j.isEmpty) return 'باید یک لیست JSON غیرخالی باشد';
    for (final e in j) {
      if (e is! Map || '${e['name'] ?? ''}'.isEmpty || e['urls'] is! List || (e['urls'] as List).isEmpty) return 'هر مورد باید name و urls داشته باشد';
      for (final u in e['urls'] as List) {
        if (!'$u'.startsWith('https://')) return 'آدرس‌ها باید با https:// شروع شوند';
      }
    }
    return null;
  } catch (_) {
    return 'JSON نامعتبر است';
  }
}

const List<List<String>> _onOff = [
  ['true', 'روشن'],
  ['false', 'خاموش'],
];

const List<_Group> _groups = [
  _Group('DNS رمزنگاری‌شده (DoH)', 'لیست DoHهایی که قبل از اتصال تست می‌شوند. خالی = لیست پیش‌فرض اپ (Cloudflare، Google، Quad9، AdGuard).', Icons.dns_rounded, accent2, [
    _Def('resolvers', 'لیست DoH (JSON)', hint: '[{"name":"Cloudflare","urls":["https://1.1.1.1/dns-query"]}]', kind: _K.json, check: _resolvers),
  ]),
  _Group('به‌روزرسانی برنامه', 'مخزن گیت‌هاب که اپ کاربر ریلیز جدید را از آن می‌خواند. توکن گیت‌هاب از کارت جدا ذخیره می‌شود و آن هم خودکار همگام می‌شود.', Icons.system_update_alt_rounded, neonGreen, [
    _Def('update_repo', 'مخزن به‌روزرسانی', hint: 'parham-01/nexora-vpn', check: _repo),
  ]),
  _Group('پیش‌فرض تنظیمات کاربران', '«بدون تغییر» = چیزی فرستاده نمی‌شود. هر بار مقدار را عوض کنی، یک‌بار روی همه‌ی دستگاه‌ها اعمال می‌شود؛ بعدش کاربر می‌تواند خودش تغییرش دهد تا دفعه‌ی بعد که ادمین مقدار را عوض کند.', Icons.tune_rounded, neonAmber, [
    _Def('pref.personal_tunnel', 'تونل شخصی', kind: _K.bool_, choices: _onOff),
    _Def('pref.stealth_fragment', 'فرگمنت ضد فیلترینگ', kind: _K.bool_, choices: _onOff),
    _Def('pref.auto_timezone_sync', 'همگام‌سازی خودکار منطقه‌ی زمانی', kind: _K.bool_, choices: _onOff),
  ]),
];

class SyncSettingsCard extends StatefulWidget {
  final Client Function() cl;
  const SyncSettingsCard({super.key, required this.cl});

  @override
  State<SyncSettingsCard> createState() => _SyncSettingsCardState();
}

class _SyncSettingsCardState extends State<SyncSettingsCard> {
  final Map<String, TextEditingController> _tx = {};
  final Map<String, String> _pick = {}; // کلید → مقدار انتخابی (خالی = بدون تغییر)
  Map<String, String> _server = {};
  final List<List<TextEditingController>> _custom = []; // [کلید, مقدار]
  bool _busy = false, _loaded = false, _open = false;
  String _msg = '';

  Iterable<_Def> get _all => _groups.expand((g) => g.defs);
  // update_manifest را صفحه‌ی «آپدیت» مدیریت می‌کند؛ اینجا نه نمایش داده می‌شود و نه پاک.
  Set<String> get _known => {for (final d in _all) d.key, 'update_manifest', 'public_enabled', 'public_sources', 'public_count', 'public_tests', 'public_refresh_hours', 'public_refresh_token'};

  @override
  void initState() {
    super.initState();
    for (final d in _all) {
      if (d.kind == _K.text || d.kind == _K.json) _tx[d.key] = TextEditingController();
    }
  }

  @override
  void dispose() {
    for (final c in _tx.values) {
      c.dispose();
    }
    for (final r in _custom) {
      r[0].dispose();
      r[1].dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      final s = await widget.cl().getSyncSettings();
      _server = s;
      for (final d in _all) {
        final v = s[d.key] ?? '';
        if (d.kind == _K.text || d.kind == _K.json) {
          _tx[d.key]!.text = v;
        } else {
          _pick[d.key] = v;
        }
      }
      for (final r in _custom) {
        r[0].dispose();
        r[1].dispose();
      }
      _custom.clear();
      for (final e in s.entries) {
        if (!_known.contains(e.key)) _custom.add([TextEditingController(text: e.key), TextEditingController(text: e.value)]);
      }
      _loaded = true;
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  String _cur(_Def d) => (d.kind == _K.text || d.kind == _K.json) ? _tx[d.key]!.text.trim() : (_pick[d.key] ?? '');

  Future<void> _save() async {
    // اعتبارسنجی
    for (final d in _all) {
      final v = _cur(d);
      if (v.isEmpty || d.check == null) continue;
      final err = d.check!(v);
      if (err != null) {
        setState(() => _msg = '❌ ${d.label}: $err');
        return;
      }
    }
    final want = <String, String>{for (final d in _all) d.key: _cur(d)};
    final customKeys = <String>{};
    for (final r in _custom) {
      final k = r[0].text.trim();
      if (k.isEmpty) continue;
      if (!RegExp(r'^[A-Za-z0-9_.\-]{1,64}$').hasMatch(k) || _known.contains(k)) {
        setState(() => _msg = '❌ نام کلید دلخواه نامعتبر یا تکراری است: $k');
        return;
      }
      want[k] = r[1].text.trim();
      customKeys.add(k);
    }
    // کلیدهای دلخواهی که ردیفشان پاک شده → حذف
    for (final k in _server.keys) {
      if (!_known.contains(k) && !customKeys.contains(k)) want[k] = '';
    }
    final changes = <String, String>{};
    want.forEach((k, v) {
      if ((_server[k] ?? '') != v) changes[k] = v;
    });
    if (changes.isEmpty) {
      setState(() => _msg = 'تغییری برای ارسال نیست');
      return;
    }
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      final c = widget.cl();
      await c.setSyncSettings(changes);
      // بررسی اینکه اپ کاربر واقعاً همین را می‌بیند (تابع get_public_settings)
      String note = '';
      try {
        final pub = await c.publicSettingsPreview();
        final bad = changes.entries.where((e) => e.value.isNotEmpty && pub[e.key] != e.value).map((e) => e.key).toList();
        note = bad.isEmpty ? '' : '\n⚠️ این کلیدها در خروجی عمومی دیده نشدند: ${bad.join('، ')}';
      } catch (_) {
        note = '\n⚠️ تابع get_public_settings پیدا نشد؛ در تب دیتابیس «کپی SQL» را بزن و یک‌بار در Supabase اجرا کن، وگرنه اپ کاربر چیزی نمی‌گیرد.';
      }
      await _load();
      _msg = '✅ ${changes.length} تغییر ذخیره شد؛ اپ کاربران ظرف چند ثانیه (در حال اجرا) یا هنگام باز شدن بی‌صدا اعمالش می‌کنند.$note';
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _chips(_Def d) {
    final cur = _pick[d.key] ?? '';
    Widget chip(String val, String label) => Padding(
          padding: const EdgeInsetsDirectional.only(start: 6),
          child: ChoiceChip(
            label: Text(label, style: TextStyle(fontSize: 12, color: cur == val ? Colors.white : sub)),
            selected: cur == val,
            selectedColor: accent.withOpacity(0.55),
            backgroundColor: const Color(0xFF081029),
            side: BorderSide(color: cur == val ? accent2 : border.withOpacity(0.5)),
            showCheckmark: false,
            onSelected: _busy ? null : (_) => setState(() => _pick[d.key] = val),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(d.label, style: const TextStyle(fontSize: 12.5, color: sub)),
        const SizedBox(height: 6),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [chip('', 'بدون تغییر'), for (final c in d.choices) chip(c[0], c[1])])),
      ]),
    );
  }

  Widget _textField(_Def d) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: _tx[d.key],
          textDirection: TextDirection.ltr,
          minLines: 1,
          maxLines: d.kind == _K.json ? 6 : 1,
          decoration: inputDeco(d.label, hint: d.hint),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionHeader('همگام‌سازی تنظیمات با اپ کاربر', Icons.sync_alt_rounded, neonGreen),
        const SizedBox(height: 10),
        const Text(
          'هر چیزی که اینجا ذخیره کنی خودکار و بی‌صدا (بدون هیچ پیام یا پرسشی) روی اپ همه‌ی کاربران اعمال می‌شود؛ لازم نیست نسخه‌ی جدید بسازی. '
          'کانفیگ‌ها و کلیدهای Reality/WireGuard داخل لینک کانفیگ‌ها از قبل زنده همگام می‌شوند و نیاز به این بخش ندارند. '
          'لازم است SQL جدید (کپی SQL) یک بار اجرا شده باشد.',
          style: TextStyle(color: sub, fontSize: 12, height: 1.7),
        ),
        const SizedBox(height: 12),
        if (!_open)
          FilledButton.icon(
            onPressed: () {
              setState(() => _open = true);
              _load();
            },
            icon: const Icon(Icons.edit_rounded, size: 18),
            label: const Text('باز کردن و ویرایش تنظیمات'),
          )
        else ...[
          if (!_loaded && _busy) const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
          if (_loaded)
            for (final g in _groups) ...[
              const SizedBox(height: 6),
              Row(children: [Icon(g.icon, size: 18, color: g.color), const SizedBox(width: 8), Expanded(child: Text(g.title, style: TextStyle(fontWeight: FontWeight.w800, color: g.color, fontSize: 13.5)))]),
              const SizedBox(height: 4),
              Text(g.note, style: const TextStyle(color: sub, fontSize: 11.5, height: 1.6)),
              const SizedBox(height: 10),
              for (final d in g.defs) (d.kind == _K.text || d.kind == _K.json) ? _textField(d) : _chips(d),
            ],
          if (_loaded) ...[
            const SizedBox(height: 6),
            const Row(children: [Icon(Icons.data_object_rounded, size: 18, color: sub), SizedBox(width: 8), Text('کلید دلخواه (sync.<کلید>)', style: TextStyle(fontWeight: FontWeight.w800, color: sub, fontSize: 13.5))]),
            const SizedBox(height: 4),
            const Text('برای تنظیم‌هایی که در آینده به اپ اضافه می‌شوند؛ اپ کاربر مقدار را با RemoteSettings.str(کلید) می‌خواند. مقدار خالی = حذف.', style: TextStyle(color: sub, fontSize: 11.5, height: 1.6)),
            const SizedBox(height: 10),
            for (var i = 0; i < _custom.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(flex: 4, child: TextField(controller: _custom[i][0], textDirection: TextDirection.ltr, decoration: inputDeco('کلید'))),
                  const SizedBox(width: 8),
                  Expanded(flex: 5, child: TextField(controller: _custom[i][1], textDirection: TextDirection.ltr, decoration: inputDeco('مقدار'))),
                  IconButton(
                    onPressed: () => setState(() {
                      final r = _custom.removeAt(i);
                      r[0].dispose();
                      r[1].dispose();
                    }),
                    icon: const Icon(Icons.delete_outline_rounded, color: neonRed),
                  ),
                ]),
              ),
            OutlinedButton.icon(
              onPressed: () => setState(() => _custom.add([TextEditingController(), TextEditingController()])),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('افزودن کلید'),
            ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _save,
                  icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_upload_rounded),
                  label: const Text('ذخیره و ارسال به همه‌ی کاربران'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(onPressed: _busy ? null : _load, child: const Icon(Icons.refresh_rounded, size: 20)),
            ]),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      try {
                        final p = await widget.cl().publicSettingsPreview();
                        await Clipboard.setData(ClipboardData(text: const JsonEncoder.withIndent(' ').convert(p.map((k, v) => MapEntry(k, k == 'github_token' ? '***' : v)))));
                        if (mounted) setState(() => _msg = '✅ همان چیزی که اپ کاربر می‌بیند کپی شد');
                      } catch (e) {
                        if (mounted) setState(() => _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}');
                      }
                    },
              icon: const Icon(Icons.visibility_rounded, size: 18),
              label: const Text('کپی خروجی عمومی (آنچه کاربر می‌بیند)'),
            ),
          ],
        ],
        if (_msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_msg, style: const TextStyle(fontSize: 12.5, height: 1.7))),
      ]),
    );
  }
}
