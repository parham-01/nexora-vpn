// صفحه‌ی «اعلان‌ها» در اپ ادمین:
//  • پیام برای همه‌ی کاربران (متن، عکس، فایل، دکمه‌ی لینک‌دار) با پیش‌نمایش زنده
//  • انتخاب سیستم‌عامل هدف، سنجاق، نمایش پاپ‌آپ، تاریخ انقضا
//  • عکس و فایل داخل Supabase Storage (سطل notices) آپلود می‌شود؛ یا لینک مستقیم https بده
//  • فهرست پیام‌های قبلی: فعال/غیرفعال، سنجاق، ویرایش، حذف
// اپ کاربر آن‌ها را از جدول messages می‌خواند و در زنگ بالای صفحه‌ی خانه نشان می‌دهد.
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'backend.dart';
import 'main.dart';

class _Kind {
  const _Kind(this.id, this.label, this.icon, this.color);
  final String id, label;
  final IconData icon;
  final Color color;
}

const List<_Kind> _kinds = [
  _Kind('info', 'اطلاعیه', Icons.campaign_rounded, accent2),
  _Kind('warning', 'هشدار', Icons.warning_amber_rounded, neonAmber),
  _Kind('success', 'خبر خوب', Icons.check_circle_outline_rounded, neonGreen),
  _Kind('update', 'آپدیت', Icons.system_update_alt_rounded, neonViolet),
];

_Kind _kindOf(String id) => _kinds.firstWhere((k) => k.id == id, orElse: () => _kinds.first);

const Map<String, String> _plats = {
  'all': 'همه',
  'android': 'اندروید',
  'windows': 'ویندوز',
  'macos': 'مک',
  'linux': 'لینوکس',
  'desktop': 'دسکتاپ (ویندوز+مک+لینوکس)',
};

String _humanSize(int b) {
  if (b <= 0) return '';
  if (b >= 1048576) return '${(b / 1048576).toStringAsFixed(1)} MB';
  return '${(b / 1024).round()} KB';
}

String _fmtTime(String iso) {
  final d = DateTime.tryParse(iso)?.toLocal();
  if (d == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}/${two(d.month)}/${two(d.day)}  ${two(d.hour)}:${two(d.minute)}';
}

class NoticesAdminPage extends StatefulWidget {
  final Client client;
  const NoticesAdminPage({super.key, required this.client});

  @override
  State<NoticesAdminPage> createState() => _NoticesAdminPageState();
}

class _NoticesAdminPageState extends State<NoticesAdminPage> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  final _imgUrl = TextEditingController();
  final _fileUrl = TextEditingController();
  final _fileName = TextEditingController();
  final _btnLabel = TextEditingController();
  final _btnUrl = TextEditingController();

  String _kind = 'info';
  String _platform = 'all';
  bool _pinned = false, _popup = false;
  int _expDays = 0; // -1 = بدون تغییر (فقط هنگام ویرایش) | 0 = بدون انقضا | 1 / 7 / 30 روز

  String _imgLocal = '';
  String _fileLocal = '';
  int _fileLocalSize = 0;

  int? _editingId;
  bool _busy = false, _loading = true;
  String _msg = '';
  bool _msgOk = true;
  String _progress = '';
  List<Map<String, dynamic>> _list = [];
  String _listErr = '';

  @override
  void initState() {
    super.initState();
    for (final c in [_title, _body, _imgUrl, _fileUrl, _fileName, _btnLabel, _btnUrl]) {
      c.addListener(() {
        if (mounted) setState(() {});
      });
    }
    _load();
  }

  @override
  void dispose() {
    for (final c in [_title, _body, _imgUrl, _fileUrl, _fileName, _btnLabel, _btnUrl]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _listErr = '';
    });
    try {
      final l = await widget.client.listNotices();
      if (!mounted) return;
      setState(() {
        _list = l;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _listErr = '$e'.replaceFirst('Exception: ', '');
      });
    }
  }

  void _say(String m, {bool ok = true}) {
    if (!mounted) return;
    setState(() {
      _msg = m;
      _msgOk = ok;
    });
  }

  void _resetForm() {
    for (final c in [_title, _body, _imgUrl, _fileUrl, _fileName, _btnLabel, _btnUrl]) {
      c.clear();
    }
    _kind = 'info';
    _platform = 'all';
    _pinned = false;
    _popup = false;
    _expDays = 0;
    _imgLocal = '';
    _fileLocal = '';
    _fileLocalSize = 0;
    _editingId = null;
  }

  // ------------------------------------------------------------ انتخاب عکس / فایل
  Future<void> _pickImage() async {
    FocusScope.of(context).unfocus();
    try {
      final r = await FilePicker.platform.pickFiles(type: FileType.image, withData: false);
      final p = r?.files.single.path;
      if (p == null) return;
      final size = await File(p).length();
      if (size > 8 * 1024 * 1024) {
        _say('عکس بزرگ است (${_humanSize(size)}). برای سرعت اپ کاربر، عکس زیر ۸ مگابایت انتخاب کن.', ok: false);
        return;
      }
      setState(() {
        _imgLocal = p;
        _imgUrl.clear();
        _msg = '';
      });
    } catch (e) {
      _say('انتخاب عکس ناموفق: $e', ok: false);
    }
  }

  Future<void> _pickFile() async {
    FocusScope.of(context).unfocus();
    try {
      final r = await FilePicker.platform.pickFiles(withData: false);
      final p = r?.files.single.path;
      if (p == null) return;
      final size = await File(p).length();
      if (size > 50 * 1024 * 1024) {
        _say('حجم فایل ${_humanSize(size)} است؛ سقف آپلود ۵۰ مگابایت. لینک مستقیم بگذار.', ok: false);
        return;
      }
      setState(() {
        _fileLocal = p;
        _fileLocalSize = size;
        _fileUrl.clear();
        _fileName.text = p.split(RegExp(r'[\\/]')).last;
        _msg = '';
      });
    } catch (e) {
      _say('انتخاب فایل ناموفق: $e', ok: false);
    }
  }

  // ------------------------------------------------------------ ارسال / ذخیره
  bool _okHttps(String u) => u.isEmpty || u.startsWith('https://');

  Future<void> _send() async {
    FocusScope.of(context).unfocus();
    final title = _title.text.trim(), body = _body.text.trim();
    final img = _imgUrl.text.trim(), file = _fileUrl.text.trim(), btn = _btnUrl.text.trim();
    if (title.isEmpty && body.isEmpty && _imgLocal.isEmpty && img.isEmpty && _fileLocal.isEmpty && file.isEmpty) {
      _say('حداقل یک عنوان، متن، عکس یا فایل بنویس.', ok: false);
      return;
    }
    if (!_okHttps(img) || !_okHttps(file)) {
      _say('لینک عکس و فایل باید با https:// شروع شود.', ok: false);
      return;
    }
    if (btn.isNotEmpty && !(btn.startsWith('https://') || btn.startsWith('http://') || btn.startsWith('tg://'))) {
      _say('لینک دکمه باید با https:// (یا tg://) شروع شود.', ok: false);
      return;
    }
    if (btn.isNotEmpty && _btnLabel.text.trim().isEmpty) {
      _btnLabel.text = 'باز کردن';
    }
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      var imageUrl = img;
      var fileUrl = file, fileName = _fileName.text.trim();
      var fileSize = 0;
      if (_imgLocal.isNotEmpty) {
        setState(() => _progress = 'در حال آپلود عکس…');
        imageUrl = (await widget.client.uploadNoticeFile(_imgLocal)).url;
      }
      if (_fileLocal.isNotEmpty) {
        setState(() => _progress = 'در حال آپلود فایل (${_humanSize(_fileLocalSize)})…');
        final up = await widget.client.uploadNoticeFile(_fileLocal);
        fileUrl = up.url;
        fileSize = up.size;
        if (fileName.isEmpty) fileName = up.name;
      }
      if (fileUrl.isNotEmpty && fileName.isEmpty) {
        fileName = Uri.tryParse(fileUrl)?.pathSegments.lastOrNull ?? 'file';
      }
      setState(() => _progress = 'در حال ارسال…');
      final m = <String, dynamic>{
        'title': title,
        'body': body,
        'kind': _kind,
        'pinned': _pinned,
        'popup': _popup,
        'platform': _platform,
        'image_url': imageUrl,
        'file_url': fileUrl,
        'file_name': fileUrl.isEmpty ? '' : fileName,
        'file_size': fileUrl.isEmpty ? 0 : fileSize,
        'button_label': btn.isEmpty ? '' : _btnLabel.text.trim(),
        'button_url': btn,
      };
      if (_expDays >= 0) {
        m['expires_at'] = _expDays == 0 ? null : DateTime.now().toUtc().add(Duration(days: _expDays)).toIso8601String();
      }
      if (_editingId != null) {
        // فایل/عکس قبلی هنگام ویرایش بدون انتخاب جدید همان می‌ماند (لینکش داخل فرم هست)
        await widget.client.patchNotice(_editingId!, m);
        _say('تغییرات ذخیره شد.');
      } else {
        m['enabled'] = true;
        await widget.client.addNotice(m);
        _say('پیام برای همه‌ی کاربران ارسال شد؛ حداکثر تا یک دقیقه‌ی دیگر روی زنگ برنامه‌ها می‌آید.');
      }
      if (!mounted) return;
      setState(_resetForm);
      await _load();
    } catch (e) {
      _say('$e'.replaceFirst('Exception: ', ''), ok: false);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
      }
    }
  }

  void _edit(Map<String, dynamic> m) {
    setState(() {
      _editingId = (m['id'] as num).toInt();
      _title.text = '${m['title'] ?? ''}';
      _body.text = '${m['body'] ?? ''}';
      _kind = _kindOf('${m['kind'] ?? 'info'}').id;
      final pl = '${m['platform'] ?? 'all'}';
      _platform = _plats.containsKey(pl) ? pl : 'all';
      _pinned = m['pinned'] == true;
      _popup = m['popup'] == true;
      _imgUrl.text = '${m['image_url'] ?? ''}';
      _fileUrl.text = '${m['file_url'] ?? ''}';
      _fileName.text = '${m['file_name'] ?? ''}';
      _btnLabel.text = '${m['button_label'] ?? ''}';
      _btnUrl.text = '${m['button_url'] ?? ''}';
      _imgLocal = '';
      _fileLocal = '';
      _fileLocalSize = 0;
      _expDays = ('${m['expires_at'] ?? ''}').isEmpty || m['expires_at'] == null ? 0 : -1;
      _msg = '';
    });
  }

  Future<void> _toggle(Map<String, dynamic> m, String field, bool v) async {
    try {
      await widget.client.patchNotice((m['id'] as num).toInt(), {field: v});
      setState(() => m[field] = v);
    } catch (e) {
      _say('$e'.replaceFirst('Exception: ', ''), ok: false);
    }
  }

  Future<void> _delete(Map<String, dynamic> m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حذف این پیام؟'),
          content: const Text('از لیست همه‌ی کاربران برداشته می‌شود. (فایل/عکس آپلودشده در Storage می‌ماند.)'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('انصراف')),
            FilledButton(style: FilledButton.styleFrom(backgroundColor: neonRed), onPressed: () => Navigator.pop(c, true), child: const Text('حذف')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await widget.client.deleteNotice((m['id'] as num).toInt());
      if (_editingId == (m['id'] as num).toInt()) setState(_resetForm);
      await _load();
    } catch (e) {
      _say('$e'.replaceFirst('Exception: ', ''), ok: false);
    }
  }

  // ------------------------------------------------------------ UI
  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: bg,
        appBar: AppBar(
          title: const Text('اعلان‌ها و پیام به کاربران'),
          backgroundColor: Colors.transparent,
          elevation: 0,
          actions: [IconButton(onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded))],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 30),
                children: [
                  _composer(),
                  const SizedBox(height: 14),
                  _previewCard(),
                  const SizedBox(height: 18),
                  SectionHeader('پیام‌های ارسال‌شده', Icons.history_rounded, neonViolet, hint: 'کاربران فقط پیام‌های «فعال» و منقضی‌نشده را می‌بینند'),
                  const SizedBox(height: 10),
                  if (_loading)
                    const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                  else if (_listErr.isNotEmpty)
                    GlassCard(glow: neonRed, child: Text(_listErr, style: const TextStyle(color: neonRed, height: 1.7, fontSize: 12.5)))
                  else if (_list.isEmpty)
                    const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('هنوز پیامی نفرستاده‌ای', style: TextStyle(color: sub))))
                  else
                    for (final m in _list) Padding(padding: const EdgeInsets.only(bottom: 10), child: _row(m)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap, {Color color = accent2, IconData? icon}) => GestureDetector(
        onTap: _busy ? null : onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: on ? color.withOpacity(0.2) : const Color(0xFF081029),
            borderRadius: BorderRadius.circular(30),
            border: Border.all(color: on ? color : border.withOpacity(0.55), width: on ? 1.5 : 1),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 15, color: on ? color : sub), const SizedBox(width: 5)],
            Text(label, style: TextStyle(color: on ? color : sub, fontSize: 12.5, fontWeight: FontWeight.w700)),
          ]),
        ),
      );

  Widget _label(String t) => Padding(padding: const EdgeInsets.only(top: 14, bottom: 8), child: Text(t, style: const TextStyle(color: sub, fontSize: 12.5, fontWeight: FontWeight.w700)));

  Widget _composer() {
    final editing = _editingId != null;
    return GlassCard(
      glow: editing ? neonAmber : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(editing ? 'ویرایش پیام' : 'پیام جدید', editing ? Icons.edit_rounded : Icons.campaign_rounded, editing ? neonAmber : accent2, hint: 'برای همه‌ی کاربران؛ داخل زنگ بالای صفحه‌ی خانه دیده می‌شود'),
        _label('نوع پیام'),
        Wrap(spacing: 8, runSpacing: 8, children: [for (final k in _kinds) _chip(k.label, _kind == k.id, () => setState(() => _kind = k.id), color: k.color, icon: k.icon)]),
        const SizedBox(height: 14),
        TextField(controller: _title, enabled: !_busy, maxLength: 120, decoration: inputDeco('عنوان', icon: Icons.title_rounded)),
        const SizedBox(height: 4),
        TextField(controller: _body, enabled: !_busy, minLines: 4, maxLines: 10, decoration: inputDeco('متن پیام', icon: Icons.notes_rounded)),

        _label('عکس'),
        _mediaRow(
          icon: Icons.image_rounded,
          pickLabel: 'انتخاب عکس',
          onPick: _pickImage,
          localPath: _imgLocal,
          onClear: () => setState(() => _imgLocal = ''),
          urlCtl: _imgUrl,
          urlLabel: 'یا لینک مستقیم عکس (https)',
        ),
        if (_imgLocal.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: ClipRRect(borderRadius: BorderRadius.circular(14), child: Image.file(File(_imgLocal), height: 130, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox(height: 40))),
          ),

        _label('فایل ضمیمه (APK، زیپ، PDF، …)'),
        _mediaRow(
          icon: Icons.attach_file_rounded,
          pickLabel: 'انتخاب فایل',
          onPick: _pickFile,
          localPath: _fileLocal,
          localInfo: _fileLocal.isEmpty ? '' : '${_fileLocal.split(RegExp(r'[\\/]')).last}  •  ${_humanSize(_fileLocalSize)}',
          onClear: () => setState(() {
            _fileLocal = '';
            _fileLocalSize = 0;
            _fileName.clear();
          }),
          urlCtl: _fileUrl,
          urlLabel: 'یا لینک مستقیم فایل (https)',
        ),
        if (_fileLocal.isNotEmpty || _fileUrl.text.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          TextField(controller: _fileName, enabled: !_busy, textDirection: TextDirection.ltr, decoration: inputDeco('نام نمایشی فایل', hint: 'NEXORA-1.0.5.apk', icon: Icons.badge_outlined)),
        ],

        _label('دکمه‌ی لینک‌دار (اختیاری)'),
        Row(children: [
          Expanded(flex: 2, child: TextField(controller: _btnLabel, enabled: !_busy, decoration: inputDeco('متن دکمه', hint: 'عضویت در کانال'))),
          const SizedBox(width: 8),
          Expanded(flex: 3, child: TextField(controller: _btnUrl, enabled: !_busy, textDirection: TextDirection.ltr, decoration: inputDeco('لینک', hint: 'https://t.me/...'))),
        ]),

        _label('نمایش برای'),
        Wrap(spacing: 8, runSpacing: 8, children: [for (final e in _plats.entries) _chip(e.value, _platform == e.key, () => setState(() => _platform = e.key), color: neonGreen)]),

        _label('ماندگاری'),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (_editingId != null && _expDays == -1) _chip('بدون تغییر', true, () {}, color: neonAmber),
          _chip('همیشه', _expDays == 0, () => setState(() => _expDays = 0), color: neonViolet),
          _chip('۱ روز', _expDays == 1, () => setState(() => _expDays = 1), color: neonViolet),
          _chip('۷ روز', _expDays == 7, () => setState(() => _expDays = 7), color: neonViolet),
          _chip('۳۰ روز', _expDays == 30, () => setState(() => _expDays = 30), color: neonViolet),
        ]),

        const SizedBox(height: 10),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _popup,
          onChanged: _busy ? null : (v) => setState(() => _popup = v),
          title: const Text('نمایش به‌صورت پاپ‌آپ', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          subtitle: const Text('یک‌بار هنگام باز بودن برنامه جلوی چشم کاربر می‌آید', style: TextStyle(color: sub, fontSize: 11.5)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _pinned,
          onChanged: _busy ? null : (v) => setState(() => _pinned = v),
          title: const Text('سنجاق‌شده (بالای لیست)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        ),

        const SizedBox(height: 10),
        if (_msg.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(_msgOk ? Icons.check_circle_rounded : Icons.error_outline_rounded, size: 18, color: _msgOk ? neonGreen : neonRed),
              const SizedBox(width: 8),
              Expanded(child: Text(_msg, style: TextStyle(color: _msgOk ? neonGreen : neonRed, fontSize: 12.5, height: 1.7))),
            ]),
          ),
        Row(children: [
          if (editing) ...[
            OutlinedButton(onPressed: _busy ? null : () => setState(_resetForm), style: OutlinedButton.styleFrom(minimumSize: const Size(90, 50)), child: const Text('انصراف')),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: FilledButton.icon(
              onPressed: _busy ? null : _send,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(editing ? Icons.save_rounded : Icons.send_rounded, size: 20),
              label: Text(_busy ? (_progress.isEmpty ? 'لطفاً صبر کن…' : _progress) : (editing ? 'ذخیره‌ی تغییرات' : 'ارسال برای همه‌ی کاربران')),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _mediaRow({
    required IconData icon,
    required String pickLabel,
    required VoidCallback onPick,
    required String localPath,
    required VoidCallback onClear,
    required TextEditingController urlCtl,
    required String urlLabel,
    String localInfo = '',
  }) {
    if (localPath.isNotEmpty) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: const Color(0xFF081029), borderRadius: BorderRadius.circular(14), border: Border.all(color: accent2.withOpacity(0.5))),
        child: Row(children: [
          Icon(icon, color: accent2, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Text(localInfo.isEmpty ? localPath.split(RegExp(r'[\\/]')).last : localInfo, maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12.5))),
          IconButton(onPressed: _busy ? null : onClear, icon: const Icon(Icons.close_rounded, size: 20, color: neonRed)),
        ]),
      );
    }
    return Row(children: [
      OutlinedButton.icon(onPressed: _busy ? null : onPick, style: OutlinedButton.styleFrom(minimumSize: const Size(120, 50)), icon: Icon(icon, size: 18), label: Text(pickLabel)),
      const SizedBox(width: 8),
      Expanded(child: TextField(controller: urlCtl, enabled: !_busy, textDirection: TextDirection.ltr, decoration: inputDeco(urlLabel))),
    ]);
  }

  // پیش‌نمایش تقریبی همان چیزی که کاربر می‌بیند
  Widget _previewCard() {
    final k = _kindOf(_kind);
    final title = _title.text.trim(), body = _body.text.trim();
    final img = _imgUrl.text.trim();
    final hasFile = _fileLocal.isNotEmpty || _fileUrl.text.trim().isNotEmpty;
    final fname = _fileName.text.trim().isEmpty ? 'file' : _fileName.text.trim();
    final btn = _btnUrl.text.trim();
    final empty = title.isEmpty && body.isEmpty && _imgLocal.isEmpty && img.isEmpty && !hasFile;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SectionHeader('پیش‌نمایش', Icons.visibility_rounded, neonGreen, hint: 'ظاهر تقریبی پیام داخل اپ کاربر'),
      const SizedBox(height: 10),
      Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [k.color.withOpacity(0.45), const Color(0x11FFFFFF)]),
        ),
        padding: const EdgeInsets.all(1.2),
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(21)),
          child: empty
              ? const Padding(padding: EdgeInsets.all(26), child: Center(child: Text('چیزی بنویس تا اینجا نشان داده شود', style: TextStyle(color: sub, fontSize: 12.5))))
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (_imgLocal.isNotEmpty)
                    Image.file(File(_imgLocal), height: 150, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox(height: 40))
                  else if (img.startsWith('https://'))
                    Image.network(img, height: 150, fit: BoxFit.cover, errorBuilder: (_, __, ___) => Container(height: 70, color: const Color(0x14FFFFFF), alignment: Alignment.center, child: const Text('عکس بارگذاری نشد', style: TextStyle(color: sub, fontSize: 12)))),
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Row(children: [
                        Pill(k.label, k.color, icon: k.icon),
                        if (_pinned) ...[const SizedBox(width: 6), const Icon(Icons.push_pin_rounded, size: 15, color: neonAmber)],
                        const Spacer(),
                        const Text('همین الان', style: TextStyle(color: sub, fontSize: 11)),
                      ]),
                      if (title.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, height: 1.5))),
                      if (body.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(body, style: const TextStyle(color: Color(0xFFB9CCF5), fontSize: 13.5, height: 1.8))),
                      if (hasFile)
                        Container(
                          margin: const EdgeInsets.only(top: 12),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: const Color(0x14FFFFFF), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x26FFFFFF))),
                          child: Row(children: [
                            const Icon(Icons.insert_drive_file_rounded, color: accent2),
                            const SizedBox(width: 10),
                            Expanded(child: Text(fname, maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700))),
                            const Pill('دانلود', accent, icon: Icons.download_rounded),
                          ]),
                        ),
                      if (btn.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 12),
                          height: 46,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(15), gradient: const LinearGradient(colors: [Color(0xFF2F7BFF), Color(0xFF1546D8)])),
                          child: Text(_btnLabel.text.trim().isEmpty ? 'باز کردن' : _btnLabel.text.trim(), style: const TextStyle(fontWeight: FontWeight.w800)),
                        ),
                    ]),
                  ),
                ]),
        ),
      ),
    ]);
  }

  Widget _row(Map<String, dynamic> m) {
    final k = _kindOf('${m['kind'] ?? 'info'}');
    final enabled = m['enabled'] != false;
    final pinned = m['pinned'] == true;
    final popup = m['popup'] == true;
    final exp = DateTime.tryParse('${m['expires_at'] ?? ''}');
    final expired = exp != null && exp.isBefore(DateTime.now().toUtc());
    final title = '${m['title'] ?? ''}'.trim();
    final body = '${m['body'] ?? ''}'.trim();
    final img = '${m['image_url'] ?? ''}'.trim();
    final file = '${m['file_url'] ?? ''}'.trim();
    final pl = '${m['platform'] ?? 'all'}';
    final visible = enabled && !expired;
    return GlassCard(
      opacity: visible ? 1 : 0.62,
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (img.startsWith('https://'))
            Padding(
              padding: const EdgeInsets.only(left: 10),
              child: ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.network(img, width: 56, height: 56, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox(width: 56, height: 56, child: Icon(Icons.broken_image_outlined, color: sub)))),
            ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 6, runSpacing: 6, children: [
                Pill(k.label, k.color, icon: k.icon),
                if (pinned) const Pill('سنجاق', neonAmber, icon: Icons.push_pin_rounded),
                if (popup) const Pill('پاپ‌آپ', neonPink, icon: Icons.web_asset_rounded),
                if (pl != 'all') Pill(_plats[pl] ?? pl, neonGreen),
                if (file.isNotEmpty) const Pill('فایل', accent, icon: Icons.attach_file_rounded),
                if (expired) const Pill('منقضی', neonRed) else if (exp != null) Pill('تا ${_fmtTime(exp.toIso8601String())}', sub),
              ]),
              if (title.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5))),
              if (body.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(body, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: sub, fontSize: 12.5, height: 1.6))),
              Padding(padding: const EdgeInsets.only(top: 6), child: Text(_fmtTime('${m['created_at'] ?? ''}'), style: const TextStyle(color: sub, fontSize: 11))),
            ]),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Switch(value: enabled, onChanged: (v) => _toggle(m, 'enabled', v)),
          Text(enabled ? 'فعال' : 'غیرفعال', style: TextStyle(color: enabled ? neonGreen : sub, fontSize: 12, fontWeight: FontWeight.w700)),
          const Spacer(),
          IconButton(tooltip: pinned ? 'برداشتن سنجاق' : 'سنجاق', onPressed: () => _toggle(m, 'pinned', !pinned), icon: Icon(pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined, size: 20, color: pinned ? neonAmber : sub)),
          IconButton(tooltip: 'ویرایش', onPressed: () => _edit(m), icon: const Icon(Icons.edit_rounded, size: 20, color: accent2)),
          IconButton(tooltip: 'حذف', onPressed: () => _delete(m), icon: const Icon(Icons.delete_outline_rounded, size: 21, color: neonRed)),
        ]),
      ]),
    );
  }
}
