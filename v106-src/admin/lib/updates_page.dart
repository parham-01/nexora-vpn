// صفحه‌ی «آپدیت» اپ ادمین:
//  • لینک ریلیز (گیت‌هاب / لینک مستقیم) یا فایل محلی را می‌گیرد
//  • نوع هر فایل را خودکار تشخیص می‌دهد: اندروید (APK)، ویندوز، مک، لینوکس + ۶۴ یا ۳۲ بیت
//  • فهرست را داخل کلید همگام‌سازی update_manifest می‌گذارد؛ اپ کاربر بی‌صدا می‌خواند و برای سیستم خودش فایل درست را برمی‌دارد
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'backend.dart';
import 'github_page.dart';
import 'main.dart';
import 'update_detect.dart';

class _Item {
  String name;
  String url; // لینک دانلود (برای فایل محلی بعد از آپلود پر می‌شود)
  int size;
  UpKind kind;
  bool selected;
  final String localPath; // خالی = از لینک آمده
  final String from; // اگر از داخل یک zip استخراج شده، نام همان zip
  _Item(this.name, this.url, this.size, this.kind, this.selected, {this.localPath = '', this.from = ''});
}

class UpdatesPage extends StatefulWidget {
  final Client client;
  const UpdatesPage({super.key, required this.client});

  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  final _link = TextEditingController();
  final _version = TextEditingController();
  final _notes = TextEditingController();
  final _tok = TextEditingController(text: prefs.getString('gh_token') ?? '');
  bool _tokBusy = false;
  String _tokMsg = '';
  final List<_Item> _items = [];
  UpManifest? _published;
  bool _busy = false, _loadingPub = true;
  String _msg = '';
  String _progress = '';
  String _repoFromLink = '';
  final List<Directory> _tmpDirs = []; // پوشه‌های موقت استخراج zip

  @override
  void initState() {
    super.initState();
    _loadPublished();
  }

  @override
  void dispose() {
    _cleanTmp();
    _link.dispose();
    _version.dispose();
    _notes.dispose();
    _tok.dispose();
    super.dispose();
  }

  void _say(String m) {
    if (mounted) setState(() => _msg = m);
  }

  Future<void> _loadPublished() async {
    setState(() => _loadingPub = true);
    try {
      final s = await widget.client.getSyncSettings();
      _published = UpManifest.decode(s['update_manifest'] ?? '');
    } catch (_) {
      _published = null;
    }
    if (mounted) setState(() => _loadingPub = false);
  }

  // ------------------------------------------------------------ شبکه
  Future<MapEntry<int, dynamic>> _gh(String method, String url, {Object? body, String token = ''}) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final r = await c.openUrl(method, Uri.parse(url));
      r.headers.set('User-Agent', 'NexoraAdmin');
      r.headers.set('Accept', 'application/vnd.github+json');
      r.headers.set('X-GitHub-Api-Version', '2022-11-28');
      if (token.isNotEmpty) r.headers.set('Authorization', 'Bearer $token');
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        r.headers.contentType = ContentType.json;
        r.contentLength = bytes.length;
        r.add(bytes);
      }
      final res = await r.close().timeout(const Duration(seconds: 25));
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 25));
      dynamic j;
      try {
        j = text.isEmpty ? null : jsonDecode(text);
      } catch (_) {
        j = text;
      }
      return MapEntry(res.statusCode, j);
    } finally {
      c.close(force: true);
    }
  }

  Future<String> _token() async {
    try {
      final a = await widget.client.getAppSetting(kGhAdminKey);
      if (a.isNotEmpty) return a;
      return await widget.client.getAppSetting('github_token');
    } catch (_) {
      return '';
    }
  }

  Future<String> _repo() async {
    try {
      final s = await widget.client.getSyncSettings();
      final r = (s['update_repo'] ?? '').trim();
      if (RegExp(r'^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$').hasMatch(r)) return r;
    } catch (_) {}
    return _repoFromLink.isNotEmpty ? _repoFromLink : 'parham-01/nexora-vpn';
  }

  // ------------------------------------------------------------ استخراج خودکار zip
  void _cleanTmp() {
    for (final d in _tmpDirs) {
      try {
        d.deleteSync(recursive: true);
      } catch (_) {}
    }
    _tmpDirs.clear();
  }

  /// فایلی که «خودش یک نسخه‌ی قابل انتشار» است (نه یک تکه‌ی داخل برنامه)
  bool _isReleaseFile(String name) {
    final n = name.toLowerCase();
    if (n.contains('unins')) return false;
    if (RegExp(r'\.(apk|dmg|pkg|msi|msix|deb|rpm|appimage|tgz)$').hasMatch(n) || n.endsWith('.tar.gz')) return true;
    if (n.endsWith('.exe')) return RegExp(r'setup|install').hasMatch(n);
    if (n.endsWith('.zip')) return classifyName(name).plat != UpPlat.unknown;
    return false;
  }

  /// zip را در پوشه‌ی موقت باز می‌کند. اگر داخلش فایل‌های نصب (APK/exe نصب‌کننده/dmg/…) بود، همان‌ها را برمی‌گرداند؛
  /// اگر zip خودش یک نسخه‌ی پرتابل بود (فایل نصبی داخلش نیست) null برمی‌گرداند و همان zip یک فایل عادی می‌ماند.
  Future<List<_Item>?> _expandZip(String zipPath, String zipName) async {
    final tmp = await Directory.systemTemp.createTemp('nexora_upd_');
    try {
      await extractFileToDisk(zipPath, tmp.path);
    } catch (_) {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
      return null;
    }
    final found = <_Item>[];
    await for (final e in tmp.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = e.path.substring(tmp.path.length);
      final name = e.path.split(RegExp(r'[\\/]')).last;
      if (name.startsWith('.') || rel.contains('__MACOSX')) continue;
      if (!_isReleaseFile(name)) continue;
      final k = await detectLocalFile(e.path);
      found.add(_Item(name, '', await e.length(), k, k.usable, localPath: e.path, from: zipName));
    }
    if (found.isEmpty) {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
      return null;
    }
    _tmpDirs.add(tmp);
    return found;
  }

  Future<void> _download(String url, File dest, String label) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      var cur = url;
      HttpClientResponse? res;
      for (var hop = 0; hop < 6; hop++) {
        final req = await c.getUrl(Uri.parse(cur));
        req.followRedirects = false;
        req.headers.set('User-Agent', 'NexoraAdmin');
        res = await req.close();
        final loc = res.headers.value('location');
        if (res.statusCode >= 300 && res.statusCode < 400 && loc != null) {
          cur = Uri.parse(cur).resolve(loc).toString();
          await res.drain<void>();
          continue;
        }
        break;
      }
      if (res == null || res.statusCode != 200) throw Exception('دانلود $label ناموفق بود (کد ${res?.statusCode})');
      final total = res.contentLength;
      var got = 0;
      var last = -1;
      final sink = dest.openWrite();
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) {
            final pct = (got * 100) ~/ total;
            if (pct != last && mounted) {
              last = pct;
              setState(() => _progress = 'دانلود $label: $pct٪');
            }
          }
        }
      } finally {
        await sink.close();
      }
    } finally {
      c.close(force: true);
    }
  }

  /// zipهای لینک که نوعشان از نام معلوم نیست: دانلود و استخراج؛ اگر بسته‌ی چندفایلی بود جایگزین خودش می‌شود.
  Future<List<_Item>> _expandRemoteZips(List<_Item> src) async {
    final out = <_Item>[];
    for (final it in src) {
      if (it.url.isNotEmpty && it.name.toLowerCase().endsWith('.zip') && it.kind.plat == UpPlat.unknown && !it.kind.admin) {
        try {
          setState(() => _progress = 'دانلود و استخراج ${it.name}…');
          final dir = await Directory.systemTemp.createTemp('nexora_dl_');
          _tmpDirs.add(dir);
          final f = File('${dir.path}${Platform.pathSeparator}${it.name}');
          await _download(it.url, f, it.name);
          setState(() => _progress = 'استخراج ${it.name}…');
          final inner = await _expandZip(f.path, it.name);
          if (inner != null) {
            out.addAll(inner);
            continue;
          }
        } catch (e) {
          _say('⚠️ استخراج ${it.name} ممکن نشد: ${'$e'.replaceFirst('Exception: ', '')}');
        }
      }
      out.add(it);
    }
    return out;
  }

  // ------------------------------------------------------------ تشخیص از لینک
  Future<void> _scanLink() async {
    FocusScope.of(context).unfocus();
    final ref = parseUpdateLink(_link.text);
    if (ref == null) {
      _say('❌ لینک معتبر نیست. نمونه: https://github.com/parham-01/nexora-vpn/releases/latest  یا  parham-01/nexora-vpn  یا لینک مستقیم فایل');
      return;
    }
    setState(() {
      _busy = true;
      _msg = '';
      _progress = 'در حال خواندن لینک…';
    });
    try {
      if (ref.github) {
        await _scanGithub(ref);
      } else {
        await _scanDirect(ref.url);
      }
    } catch (e) {
      _say('❌ ${'$e'.replaceFirst('Exception: ', '')}');
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _progress = '';
      });
    }
  }

  Future<void> _scanGithub(LinkRef ref) async {
    final tok = await _token();
    final base = 'https://api.github.com/repos/${ref.repo}/releases';
    MapEntry<int, dynamic> r;
    if (ref.tag.isNotEmpty) {
      r = await _gh('GET', '$base/tags/${Uri.encodeComponent(ref.tag)}', token: tok);
    } else {
      r = await _gh('GET', '$base/latest', token: tok);
      if (r.key == 404) {
        final l = await _gh('GET', '$base?per_page=10', token: tok);
        if (l.key == 200 && l.value is List) {
          final pick = (l.value as List).whereType<Map>().firstWhere((e) => e['draft'] != true, orElse: () => <dynamic, dynamic>{});
          r = pick.isEmpty ? MapEntry(404, null) : MapEntry(200, pick);
        }
      }
    }
    if (r.key == 401) throw Exception('توکن گیت‌هاب نامعتبر است (۴۰۱)');
    if (r.key == 403 || r.key == 429) throw Exception('GitHub محدودیت درخواست داد؛ توکن را در تنظیمات ادمین بگذار یا کمی بعد دوباره امتحان کن');
    if (r.key == 404 || r.value is! Map) throw Exception('ریلیزی پیدا نشد (مخزن خصوصی است یا هنوز ریلیزی ندارد؟)');
    final j = r.value as Map;
    final tag = '${j['tag_name'] ?? ''}';
    final assets = <_Item>[];
    for (final a in (j['assets'] as List? ?? const [])) {
      if (a is! Map) continue;
      final name = '${a['name'] ?? ''}';
      final url = '${a['browser_download_url'] ?? ''}';
      if (name.isEmpty || url.isEmpty) continue;
      final k = classifyName(name);
      final pickedOnly = ref.file.isNotEmpty;
      assets.add(_Item(name, url, (a['size'] as num?)?.toInt() ?? 0, k, pickedOnly ? name == ref.file : k.usable));
    }
    if (assets.isEmpty) throw Exception('این ریلیز هیچ فایلی ندارد');
    final expanded = await _expandRemoteZips(assets);
    final extra = expanded.where((e) => e.from.isNotEmpty).length;
    _repoFromLink = ref.repo;
    final ver = guessVersion(tag).isNotEmpty ? guessVersion(tag) : guessVersion('${j['name'] ?? ''}');
    setState(() {
      _items
        ..removeWhere((e) => e.localPath.isEmpty)
        ..addAll(expanded);
      if (ver.isNotEmpty) _version.text = ver;
      final body = '${j['body'] ?? ''}'.trim();
      if (body.isNotEmpty && _notes.text.trim().isEmpty) _notes.text = body.length > 600 ? body.substring(0, 600) : body;
    });
    _say('✅ ${expanded.length} فایل از ریلیز $tag خوانده و به بخش سیستم‌عامل خودشان رفتند${extra > 0 ? ' ($extra فایل از داخل zip استخراج شد)' : ''}');
  }

  Future<void> _scanDirect(String url) async {
    final name = fileNameOfUrl(url);
    var size = 0;
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      var cur = url;
      for (var hop = 0; hop < 5; hop++) {
        final req = await c.openUrl('HEAD', Uri.parse(cur));
        req.followRedirects = false;
        req.headers.set('User-Agent', 'NexoraAdmin');
        final res = await req.close().timeout(const Duration(seconds: 15));
        await res.drain<void>();
        final loc = res.headers.value('location');
        if (res.statusCode >= 300 && res.statusCode < 400 && loc != null) {
          cur = Uri.parse(cur).resolve(loc).toString();
          continue;
        }
        if (res.statusCode >= 400) throw Exception('فایل در دسترس نیست (کد ${res.statusCode})');
        if (res.contentLength > 0) size = res.contentLength;
        break;
      }
    } on SocketException {
      throw Exception('اتصال به آدرس برقرار نشد');
    } on TimeoutException {
      throw Exception('آدرس جواب نداد');
    } finally {
      c.close(force: true);
    }
    final k = classifyName(name);
    final got = await _expandRemoteZips([_Item(name, url, size, k, k.usable)]);
    setState(() {
      _items.removeWhere((e) => e.url == url);
      _items.addAll(got);
      if (_version.text.trim().isEmpty) _version.text = guessVersion(name);
    });
    if (got.any((e) => e.from.isNotEmpty)) {
      _say('✅ zip استخراج شد و ${got.length} فایل به بخش سیستم‌عامل خودشان رفتند');
      return;
    }
    _say(k.usable ? '✅ فایل شناخته شد' : '⚠️ از روی نام فایل نوعش مشخص نشد؛ با دکمه‌ی ویرایش خودت انتخاب کن');
  }

  // ------------------------------------------------------------ فایل محلی
  Future<void> _pickFiles() async {
    FocusScope.of(context).unfocus();
    try {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, withData: false);
      if (r == null) return;
      setState(() {
        _busy = true;
        _msg = '';
        _progress = 'در حال تشخیص نوع فایل…';
      });
      var added = 0;
      for (final f in r.files) {
        final p = f.path;
        if (p == null) continue;
        final name = f.name;
        List<_Item>? inner;
        if (name.toLowerCase().endsWith('.zip')) {
          setState(() => _progress = 'استخراج $name…');
          inner = await _expandZip(p, name);
        }
        final k = inner == null ? await detectLocalFile(p) : classifyName(name);
        if (!mounted) return;
        setState(() {
          _items.removeWhere((e) => e.localPath == p);
          if (inner != null) {
            _items.addAll(inner);
          } else {
            _items.add(_Item(name, '', f.size, k, k.usable, localPath: p));
          }
          if (_version.text.trim().isEmpty) _version.text = guessVersion(name);
        });
        added += inner?.length ?? 1;
      }
      _say(added == 0 ? '⚠️ مسیر فایل خوانده نشد' : '✅ $added فایل بررسی و به بخش سیستم‌عامل خودشان فرستاده شد (zipهای چندفایلی خودکار استخراج می‌شوند). فایل‌های محلی هنگام انتشار روی GitHub Release آپلود می‌شوند.');
    } catch (e) {
      _say('❌ ${'$e'.replaceFirst('Exception: ', '')}');
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _progress = '';
      });
    }
  }

  // ------------------------------------------------------------ آپلود فایل محلی روی GitHub Release
  Future<String> _uploadLocal(_Item it, String repo, String tag, String tok, String notes) async {
    final base = 'https://api.github.com/repos/$repo/releases';
    var r = await _gh('GET', '$base/tags/${Uri.encodeComponent(tag)}', token: tok);
    if (r.key == 404) {
      r = await _gh('POST', base, token: tok, body: {'tag_name': tag, 'name': 'NEXORA $tag', 'body': notes, 'draft': false, 'prerelease': false});
    }
    if (r.key == 401 || r.key == 403) throw Exception('توکن گیت‌هاب اجازه‌ی ساخت/آپلود ریلیز ندارد (باید دسترسی contents: write داشته باشد)');
    if ((r.key != 200 && r.key != 201) || r.value is! Map) throw Exception('ساخت ریلیز $tag ناموفق بود (کد ${r.key})');
    final rel = r.value as Map;
    final id = rel['id'];
    final cname = canonicalName(it.kind, it.name);
    // اگر فایل هم‌نام قبلاً هست، حذف شود
    for (final a in (rel['assets'] as List? ?? const [])) {
      if (a is Map && '${a['name']}' == cname) {
        await _gh('DELETE', '$base/assets/${a['id']}', token: tok);
      }
    }
    final f = File(it.localPath);
    final len = await f.length();
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await c.postUrl(Uri.parse('https://uploads.github.com/repos/$repo/releases/$id/assets?name=${Uri.encodeQueryComponent(cname)}'));
      req.headers.set('User-Agent', 'NexoraAdmin');
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('Authorization', 'Bearer $tok');
      req.headers.set('Content-Type', 'application/octet-stream');
      req.contentLength = len;
      var sent = 0;
      var lastTick = 0;
      await req.addStream(f.openRead().map((chunk) {
        sent += chunk.length;
        final pct = len > 0 ? (sent * 100) ~/ len : 0;
        if (pct != lastTick && mounted) {
          lastTick = pct;
          setState(() => _progress = 'آپلود ${it.name}: $pct٪');
        }
        return chunk;
      }));
      final res = await req.close().timeout(const Duration(minutes: 30));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode != 201) throw Exception('آپلود ناموفق بود (کد ${res.statusCode})');
      final j = jsonDecode(text);
      final u = '${j is Map ? j['browser_download_url'] ?? '' : ''}';
      if (u.isEmpty) throw Exception('GitHub لینک فایل را برنگرداند');
      return u;
    } finally {
      c.close(force: true);
    }
  }

  Future<String?> _askVersion() {
    final c = TextEditingController(text: _version.text.trim());
    String err = '';
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('نسخه چند بزنم؟'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: c,
              autofocus: true,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(hintText: '1.0.5', errorText: err.isEmpty ? null : err),
            ),
            const SizedBox(height: 8),
            const Text('این عدد در پیام آپدیت کاربران نوشته می‌شود.', style: TextStyle(fontSize: 12)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('لغو')),
            FilledButton(
              onPressed: () {
                final v = c.text.trim();
                if (!RegExp(r'^\d+(\.\d+)+$').hasMatch(v)) {
                  set(() => err = 'به شکل عددی بنویس (مثلاً 1.0.5)');
                  return;
                }
                Navigator.pop(ctx, v);
              },
              child: const Text('انتشار'),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------ انتشار
  Future<void> _publish() async {
    final chosen = _items.where((e) => e.selected && e.kind.usable).toList();
    if (chosen.isEmpty) {
      _say('❌ حداقل یک فایل قابل‌استفاده انتخاب کن');
      return;
    }
    final asked = await _askVersion();
    if (asked == null || !mounted) return;
    _version.text = asked;
    final ver = asked;
    if (!RegExp(r'^\d+(\.\d+)+$').hasMatch(ver)) {
      _say('❌ نسخه را به شکل عددی بنویس (مثلاً 1.0.5)؛ اپ کاربر با همین عدد تصمیم می‌گیرد آپدیت هست یا نه');
      return;
    }
    // فقط یک فایل برای هر ترکیب سیستم‌عامل + معماری + نوع
    final seen = <String>{};
    for (final e in chosen) {
      final key = '${e.kind.plat.name}|${e.kind.arch}|${e.kind.installer}';
      if (!seen.add(key)) {
        _say('❌ دو فایل هم‌نوع انتخاب شده (${e.kind.plat.label} • ${upArchLabel(e.kind.arch)}). یکی را بردار یا نوعش را ویرایش کن.');
        return;
      }
    }
    final locals = chosen.where((e) => e.localPath.isNotEmpty).toList();
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      if (locals.isNotEmpty) {
        final tok = await _token();
        if (tok.isEmpty) throw Exception('برای آپلود فایل محلی، توکن گیت‌هاب لازم است (تنظیمات ادمین ← توکن گیت‌هاب). یا به‌جای فایل، لینک بده.');
        final repo = await _repo();
        final info = await _gh('GET', 'https://api.github.com/repos/$repo', token: tok);
        if (info.key != 200 || info.value is! Map) throw Exception('مخزن $repo پیدا نشد یا توکن دسترسی ندارد (کد ${info.key})');
        if ((info.value as Map)['private'] == true) throw Exception('مخزن $repo خصوصی است و کاربران نمی‌توانند دانلود کنند؛ آن را Public کن');
        await widget.client.setSyncSettings({'update_repo': repo});
        for (final it in locals) {
          setState(() => _progress = 'آپلود ${it.name}…');
          it.url = await _uploadLocal(it, repo, 'v$ver', tok, _notes.text.trim());
        }
      }
      final assets = [
        for (final e in chosen) UpAsset(e.kind.plat, e.kind.arch, e.kind.installer, e.localPath.isNotEmpty ? canonicalName(e.kind, e.name) : e.name, e.url, e.size),
      ];
      final m = UpManifest(ver, _notes.text.trim(), DateTime.now().toUtc().toIso8601String(), assets);
      setState(() => _progress = 'در حال ارسال به اپ کاربران…');
      await widget.client.setSyncSettings({'update_manifest': m.encode()});
      var note = '';
      try {
        final pub = await widget.client.publicSettingsPreview();
        if ((pub['update_manifest'] ?? '').isEmpty) note = '\n⚠️ در خروجی عمومی دیده نشد؛ در تب دیتابیس «کپی SQL» را بزن و یک‌بار در Supabase اجرا کن.';
      } catch (_) {
        note = '\n⚠️ تابع get_public_settings پیدا نشد؛ SQL را یک‌بار در Supabase اجرا کن.';
      }
      await _loadPublished();
      setState(() => _items.clear());
      _cleanTmp();
      _say('✅ نسخه‌ی $ver برای ${assets.length} فایل منتشر شد؛ اپ کاربران بی‌صدا (بدون پیام) می‌خوانند و بعد از آن بررسی آپدیت، فایل مناسب سیستم خودشان را می‌گیرند.$note');
    } catch (e) {
      _say('❌ ${'$e'.replaceFirst('Exception: ', '')}');
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _progress = '';
      });
    }
  }

  Future<void> _unpublish() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('حذف انتشار دستی'),
        content: const Text('فهرست آپدیت دستی پاک شود؟ اپ کاربر به حالت قبل برمی‌گردد (آخرین ریلیز مخزن GitHub).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('لغو')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await widget.client.setSyncSettings({'update_manifest': ''});
      await _loadPublished();
      _say('✅ انتشار دستی حذف شد');
    } catch (e) {
      _say('❌ ${'$e'.replaceFirst('Exception: ', '')}');
    }
    if (mounted) setState(() => _busy = false);
  }

  // ------------------------------------------------------------ ویرایش دستی نوع (اگر تشخیص اشتباه بود)
  Future<void> _editKind(_Item it) async {
    var plat = it.kind.plat;
    var arch = it.kind.arch == 'unknown' ? 'x64' : it.kind.arch;
    var installer = it.kind.installer;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (c, set) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('نوع فایل'),
            content: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(it.name, textDirection: TextDirection.ltr, style: const TextStyle(color: sub, fontSize: 12)),
                const SizedBox(height: 12),
                const Text('سیستم‌عامل', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final p in UpPlat.values.where((e) => e != UpPlat.unknown))
                    ChoiceChip(label: Text(p.label), selected: plat == p, onSelected: (_) => set(() => plat = p)),
                ]),
                const SizedBox(height: 12),
                const Text('معماری / بیت', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final a in kUpArchs) ChoiceChip(label: Text(upArchLabel(a)), selected: arch == a, onSelected: (_) => set(() => arch = a)),
                ]),
                const SizedBox(height: 8),
                SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('نصب‌کننده (نه پرتابل)', style: TextStyle(fontSize: 13)), value: installer, onChanged: (v) => set(() => installer = v)),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('لغو')),
              FilledButton(onPressed: plat == UpPlat.unknown ? null : () => Navigator.pop(d, true), child: const Text('ثبت')),
            ],
          ),
        ),
      ),
    );
    if (ok != true) return;
    setState(() {
      it.kind = it.kind.copy(plat: plat, arch: arch, installer: installer, guessed: false);
      if (it.kind.usable) it.selected = true;
    });
  }

  // ------------------------------------------------------------ ظاهر
  Color _platColor(UpPlat p) {
    switch (p) {
      case UpPlat.android:
        return neonGreen;
      case UpPlat.windows:
        return accent2;
      case UpPlat.macos:
        return neonViolet;
      case UpPlat.linux:
        return neonAmber;
      case UpPlat.unknown:
        return neonRed;
    }
  }

  IconData _platIcon(UpPlat p) {
    switch (p) {
      case UpPlat.android:
        return Icons.android_rounded;
      case UpPlat.windows:
        return Icons.window_rounded;
      case UpPlat.macos:
        return Icons.laptop_mac_rounded;
      case UpPlat.linux:
        return Icons.terminal_rounded;
      case UpPlat.unknown:
        return Icons.help_outline_rounded;
    }
  }

  List<Widget> _pills(UpKind k, {int size = 0}) => [
        Pill(k.plat.short, _platColor(k.plat), icon: _platIcon(k.plat), ltr: true),
        if (k.arch != 'unknown') Pill(k.bits > 0 ? '${k.bits} bit • ${k.arch}' : k.arch, accent, ltr: true),
        if (k.plat != UpPlat.unknown) Pill(k.installer ? 'نصب‌کننده' : 'پرتابل', sub),
        if (k.guessed) const Pill('حدس', neonAmber),
        if (k.fromBytes) const Pill('تأیید از محتوا', neonGreen),
        if (k.admin) const Pill('اپ ادمین', neonRed),
        if (size > 0) Pill(fmtSize(size), sub, ltr: true),
      ];

  Widget _coverage(Iterable<UpKind> kinds) {
    final have = {for (final k in kinds) if (k.usable) k.plat};
    Widget cell(UpPlat p) => Pill('${p.short} ${have.contains(p) ? '✓' : '✗'}', have.contains(p) ? _platColor(p) : sub, ltr: true);
    return Wrap(spacing: 6, runSpacing: 6, children: [for (final p in UpPlat.values.where((e) => e != UpPlat.unknown)) cell(p)]);
  }

  static const List<UpPlat> _platOrder = [UpPlat.android, UpPlat.windows, UpPlat.macos, UpPlat.linux, UpPlat.unknown];

  Widget _sectionHeader(UpPlat p, int count, {String? note}) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
        child: Row(children: [
          Icon(_platIcon(p), size: 19, color: _platColor(p)),
          const SizedBox(width: 8),
          Expanded(child: Text(note ?? p.label, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: _platColor(p)))),
          Pill('$count', _platColor(p)),
        ]),
      );

  /// هر فایل زیر بخش سیستم‌عامل خودش: APK زیر اندروید، فایل ویندوز زیر ویندوز، و ...
  List<Widget> _section(UpPlat p) {
    final list = _items.where((e) => e.kind.plat == p).toList();
    if (list.isEmpty) return const <Widget>[];
    return [
      _sectionHeader(p, list.length, note: p == UpPlat.unknown ? 'نامشخص (با دکمه‌ی تنظیم، نوعش را مشخص کن)' : null),
      for (final it in list) _itemRow(it),
    ];
  }

  Widget _itemRow(_Item it) {
    final usable = it.kind.usable;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
      decoration: BoxDecoration(color: const Color(0xFF081029), borderRadius: BorderRadius.circular(16), border: Border.all(color: (it.selected && usable ? neonGreen : border).withOpacity(0.45))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Checkbox(value: it.selected && usable, onChanged: usable && !_busy ? (v) => setState(() => it.selected = v == true) : null),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(it.name, textDirection: TextDirection.ltr, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Wrap(spacing: 5, runSpacing: 5, children: _pills(it.kind, size: it.size)),
            if (it.from.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text('استخراج‌شده از ${it.from}', textDirection: TextDirection.ltr, style: const TextStyle(color: neonGreen, fontSize: 10.5))),
            if (it.localPath.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('فایل محلی • با نام ${canonicalName(it.kind, it.name)} آپلود می‌شود', textDirection: TextDirection.ltr, style: const TextStyle(color: sub, fontSize: 10.5)),
              ),
          ]),
        ),
        IconButton(tooltip: 'ویرایش نوع', onPressed: _busy ? null : () => _editKind(it), icon: const Icon(Icons.tune_rounded, size: 20, color: accent2)),
        IconButton(tooltip: 'حذف از فهرست', onPressed: _busy ? null : () => setState(() => _items.remove(it)), icon: const Icon(Icons.close_rounded, size: 20, color: neonRed)),
      ]),
    );
  }

  Widget _addCard() => GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionHeader('افزودن ریلیز', Icons.system_update_alt_rounded, neonGreen, hint: 'لینک یا فایل بده؛ نوع هر فایل خودکار تشخیص داده می‌شود'),
          const SizedBox(height: 12),
          TextField(
            controller: _link,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            enabled: !_busy,
            decoration: inputDeco('لینک ریلیز یا فایل', hint: 'https://github.com/parham-01/nexora-vpn/releases/latest', icon: Icons.link_rounded),
            onSubmitted: (_) => _scanLink(),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: FilledButton.icon(onPressed: _busy ? null : _scanLink, icon: const Icon(Icons.search_rounded, size: 19), label: const Text('تشخیص از لینک'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : _pickFiles, icon: const Icon(Icons.upload_file_rounded, size: 19), label: const Text('انتخاب فایل'))),
          ]),
          const SizedBox(height: 10),
          const Text(
            'لینک می‌تواند: مخزن (owner/repo)، صفحه‌ی ریلیز GitHub (latest یا یک تگ)، لینک دانلود یک فایل ریلیز، یا هر لینک مستقیم https باشد. '
            'فایل محلی هنگام انتشار روی GitHub Release مخزن آپدیت آپلود می‌شود (توکن گیت‌هاب لازم است).',
            style: TextStyle(color: sub, fontSize: 11.5, height: 1.7),
          ),
        ]),
      );

  Widget _reviewCard() {
    final usableCount = _items.where((e) => e.selected && e.kind.usable).length;
    return GlassCard(
      glow: neonGreen,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('نتیجه‌ی تشخیص', Icons.fact_check_rounded, accent2, trailing: Pill('${_items.length} فایل', sub)),
        const SizedBox(height: 10),
        _coverage(_items.where((e) => e.selected).map((e) => e.kind)),
        const SizedBox(height: 12),
        for (final p in _platOrder) ..._section(p),
        const SizedBox(height: 4),
        TextField(controller: _version, textDirection: TextDirection.ltr, enabled: !_busy, decoration: inputDeco('نسخه (مثلاً 1.0.5)', icon: Icons.tag_rounded)),
        const SizedBox(height: 10),
        TextField(controller: _notes, enabled: !_busy, minLines: 2, maxLines: 5, decoration: inputDeco('توضیح تغییرات (اختیاری)', icon: Icons.notes_rounded)),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy || usableCount == 0 ? null : _publish,
          icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_upload_rounded),
          label: Text('انتشار برای کاربران ($usableCount فایل)'),
        ),
      ]),
    );
  }

  Future<void> _openTokenPage() async {
    final u = Uri.parse('https://github.com/settings/tokens/new?scopes=repo&description=NEXORA-Update');
    if (!await launchUrl(u, mode: LaunchMode.externalApplication) && mounted) {
      setState(() => _tokMsg = '❌ مرورگر باز نشد؛ این آدرس را دستی باز کن:\n$u');
    }
  }

  Future<void> _saveToken() async {
    final t = _tok.text.trim();
    setState(() {
      _tokBusy = true;
      _tokMsg = '';
    });
    try {
      if (t.isEmpty) {
        await widget.client.setAppSetting('github_token', '');
        await prefs.setString('gh_token', '');
        _tokMsg = '✅ توکن حذف شد';
      } else {
        final u = await _gh('GET', 'https://api.github.com/user', token: t);
        if (u.key == 401) throw Exception('توکن نامعتبر است؛ دوباره بساز و کامل کپی کن');
        if (u.key != 200 || u.value is! Map) throw Exception('بررسی توکن ناموفق بود (کد ${u.key})');
        final login = '${(u.value as Map)['login']}';
        final repo = await _repo();
        final r = await _gh('GET', 'https://api.github.com/repos/$repo', token: t);
        await widget.client.setAppSetting('github_token', t);
        await prefs.setString('gh_token', t);
        if (r.key == 200 && r.value is Map) {
          final perm = (r.value as Map)['permissions'];
          final push = perm is Map && (perm['push'] == true || perm['admin'] == true);
          _tokMsg = push
              ? '✅ ذخیره شد • حساب $login به $repo دسترسی نوشتن دارد؛ آپلود فایل، خواندن ریلیز و دانلود کار می‌کند'
              : '✅ ذخیره شد • حساب $login فقط دسترسی خواندن دارد؛ خواندن ریلیز و دانلود کار می‌کند ولی برای آپلود فایل از حساب مالک بخواه تو را Collaborator کند، یا به‌جای فایل لینک بده';
        } else if (r.key == 404) {
          _tokMsg = '⚠️ ذخیره شد، ولی حساب $login به مخزن $repo دسترسی ندارد (آدرس مخزن یا Collaborator بودن را بررسی کن)';
        } else {
          _tokMsg = '✅ ذخیره شد • حساب $login (دسترسی به $repo بررسی نشد، کد ${r.key})';
        }
      }
    } catch (e) {
      _tokMsg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _tokBusy = false);
  }

  Widget _tokenCard() => GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionHeader('توکن GitHub', Icons.key_rounded, accent2, hint: 'برای خواندن ریلیز، دانلود و آپلود فایل'),
          const SizedBox(height: 10),
          const Text(
            '۱) دکمه‌ی «ساخت توکن» را بزن؛ صفحه‌ی GitHub با دسترسی لازم (repo) تیک‌خورده باز می‌شود.\n۲) پایین صفحه Generate token را بزن و توکن (ghp_…) را کپی کن.\n۳) اینجا بچسبان و «ذخیره و تست» را بزن.\nمالک مخزن بودن لازم نیست؛ حساب Collaborator هم کار می‌کند.',
            style: TextStyle(color: sub, fontSize: 12, height: 1.8),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(onPressed: _tokBusy ? null : _openTokenPage, icon: const Icon(Icons.open_in_new_rounded), label: const Text('ساخت توکن')),
          const SizedBox(height: 10),
          TextField(controller: _tok, obscureText: true, enabled: !_tokBusy, textDirection: TextDirection.ltr, decoration: inputDeco('توکن (ghp_… / github_pat_…)', icon: Icons.vpn_key_rounded)),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _tokBusy ? null : _saveToken,
            icon: _tokBusy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_circle_rounded),
            label: const Text('ذخیره و تست'),
          ),
          if (_tokMsg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_tokMsg, style: const TextStyle(fontSize: 12.5, height: 1.7))),
        ]),
      );

  Widget _publishedCard() {
    final m = _published;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionHeader('منتشرشده‌ی فعلی', Icons.public_rounded, neonViolet, hint: 'همان چیزی که اپ کاربران می‌خوانند'),
        const SizedBox(height: 10),
        if (_loadingPub)
          const Center(child: Padding(padding: EdgeInsets.all(10), child: CircularProgressIndicator(strokeWidth: 2)))
        else if (m == null)
          const Text('هنوز آپدیت دستی منتشر نشده؛ اپ کاربر آخرین ریلیز مخزن GitHub را بررسی می‌کند.', style: TextStyle(color: sub, fontSize: 12.5, height: 1.7))
        else ...[
          Row(children: [
            Pill('نسخه ${m.version}', neonGreen, ltr: true),
            const SizedBox(width: 6),
            if (m.at.isNotEmpty) Expanded(child: Text(m.at.split('T').first, textDirection: TextDirection.ltr, style: const TextStyle(color: sub, fontSize: 11.5))),
          ]),
          const SizedBox(height: 10),
          _coverage(m.assets.map((a) => UpKind(a.plat, a.arch, installer: a.installer))),
          const SizedBox(height: 10),
          for (final p in _platOrder) ...[
            if (m.assets.any((a) => a.plat == p)) _sectionHeader(p, m.assets.where((a) => a.plat == p).length),
            for (final a in m.assets.where((a) => a.plat == p))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(a.name, textDirection: TextDirection.ltr, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Wrap(spacing: 5, runSpacing: 5, children: _pills(UpKind(a.plat, a.arch, installer: a.installer), size: a.size)),
                ]),
              ),
          ],
          const SizedBox(height: 4),
          OutlinedButton.icon(onPressed: _busy ? null : _unpublish, icon: const Icon(Icons.delete_outline_rounded, size: 18, color: neonRed), label: const Text('حذف انتشار دستی')),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: bg,
        appBar: AppBar(title: const Text('آپدیت برنامه'), backgroundColor: Colors.transparent, elevation: 0),
        body: Stack(children: [
          const Positioned.fill(child: AppBackdrop()),
          ListView(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 40),
            children: [
              GhNeedBadge(client: widget.client),
              const SizedBox(height: 12),
              _addCard(),
              if (_progress.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_progress, style: const TextStyle(color: accent2, fontSize: 12.5))),
              if (_msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_msg, style: const TextStyle(fontSize: 12.5, height: 1.7))),
              if (_items.isNotEmpty) ...[const SizedBox(height: 12), _reviewCard()],
              const SizedBox(height: 12),
              _publishedCard(),
            ],
          ),
        ]),
      ),
    );
  }
}
