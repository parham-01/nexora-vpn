// صفحه‌ی «GitHub» اپ ادمین: اتصال اکانت (API key) + جمع‌آوری خودکار کانفیگ از تاپیک‌ها هر ۵ ساعت.
// آپدیت/ریلیز هم از همین اکانت انجام می‌شود (توکن در کلید خصوصی gh_admin_token؛ هرگز به اپ کاربران نمی‌رسد).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'backend.dart';
import 'main.dart';
import 'pool_sql.dart';

const String kGhAdminKey = 'gh_admin_token';
// کلید anon عمومی همین پروژه (همان که داخل اپ کاربر هست؛ عمومی است)
const String kPoolAnon =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImFzY2d2b3dtZHhucW1sY3FoaGx0Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTc1MDA3OTIsImV4cCI6MjExMzA3Njc5Mn0.D6_fk_BgqMdQr1VbvtSm0V7qcnd45-hNmkcS5S16zW4';
const String kDefaultTopics = 'v2ray-config,v2ray,vless,vmess,xray-config,free-v2ray,v2ray-subscription';
// دسترسی‌های API key (همه‌ی کاربردی‌ها؛ بدون delete_repo و admin:*)
const String kGhScopes = 'repo,workflow,write:packages,gist,read:org,user,project,notifications,read:discussion';

/// وضعیت اتصال GitHub (null = هنوز معلوم نیست) برای نقطه‌ی هشدار
final ValueNotifier<bool?> ghConnected = ValueNotifier<bool?>(null);

Future<void> ghRefresh(Client c) async {
  try {
    ghConnected.value = (await c.getAppSetting(kGhAdminKey)).isNotEmpty;
  } catch (_) {
    ghConnected.value ??= false;
  }
}

void openGithubPage(BuildContext context, Client c) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GithubPage(client: c))).then((_) => ghRefresh(c));
}

/// فقط یک علامت: «برای این بخش GitHub لازم است». اگر وصل باشد هیچ چیزی نشان نمی‌دهد.
class GhNeedBadge extends StatefulWidget {
  final Client client;
  const GhNeedBadge({super.key, required this.client});
  @override
  State<GhNeedBadge> createState() => _GhNeedBadgeState();
}

class _GhNeedBadgeState extends State<GhNeedBadge> {
  @override
  void initState() {
    super.initState();
    ghRefresh(widget.client);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool?>(
      valueListenable: ghConnected,
      builder: (_, ok, __) {
        if (ok != false) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => openGithubPage(context, widget.client),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: neonRed.withOpacity(0.10),
                border: Border.all(color: neonRed.withOpacity(0.45)),
              ),
              child: Row(children: [
                Container(width: 9, height: 9, decoration: BoxDecoration(shape: BoxShape.circle, color: neonRed, boxShadow: [BoxShadow(color: neonRed.withOpacity(0.7), blurRadius: 8)])),
                const SizedBox(width: 10),
                const Expanded(child: Text('برای این بخش اکانت GitHub لازم است', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700))),
                const Icon(Icons.chevron_left_rounded, color: sub),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// دکمه‌ی هدر با نقطه‌ی قرمز وقتی GitHub وصل نیست
class GhHeaderButton extends StatefulWidget {
  final Client client;
  final Widget Function(Widget icon, VoidCallback onTap) build;
  const GhHeaderButton({super.key, required this.client, required this.build});
  @override
  State<GhHeaderButton> createState() => _GhHeaderButtonState();
}

class _GhHeaderButtonState extends State<GhHeaderButton> {
  @override
  void initState() {
    super.initState();
    ghRefresh(widget.client);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool?>(
      valueListenable: ghConnected,
      builder: (_, ok, __) => Stack(clipBehavior: Clip.none, children: [
        widget.build(const Icon(Icons.hub_outlined, size: 21, color: Colors.white), () => openGithubPage(context, widget.client)),
        if (ok == false)
          Positioned(
            top: 0,
            right: 0,
            child: Container(width: 11, height: 11, decoration: BoxDecoration(shape: BoxShape.circle, color: neonRed, border: Border.all(color: bg, width: 1.6), boxShadow: [BoxShadow(color: neonRed.withOpacity(0.7), blurRadius: 6)])),
          ),
      ]),
    );
  }
}

class _Gh {
  final int code;
  final dynamic json;
  final Map<String, String> headers;
  _Gh(this.code, this.json, this.headers);
}

class GithubPage extends StatefulWidget {
  final Client client;
  const GithubPage({super.key, required this.client});
  @override
  State<GithubPage> createState() => _GithubPageState();
}

class _GithubPageState extends State<GithubPage> {
  final _tokC = TextEditingController();
  final _repoC = TextEditingController();
  final _topicsC = TextEditingController(text: kDefaultTopics);
  final _minC = TextEditingController(text: '4');
  final _perRunC = TextEditingController(text: '10');
  final _maxAddC = TextEditingController(text: '4');
  // کانفیگ عمومی مستقیم روی دستگاه کاربر (sync.public_*)
  final _pubSourcesC = TextEditingController();
  final _pubCountC = TextEditingController(text: '10');
  final _pubTestsC = TextEditingController(text: '3');
  final _pubHoursC = TextEditingController(text: '6');
  bool _pubEnabled = true;
  String _pubStatus = '';
  bool _recheckAll = false;
  String _tok = '';
  String _login = '';
  String _scopes = '';
  bool _autoAdd = true;
  bool _busy = false;
  bool _sqlOk = true;
  String _msg = '';
  final List<String> _log = [];
  Map<String, int> _stats = {};
  List<Map<String, dynamic>> _ready = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tokC.dispose();
    _repoC.dispose();
    _topicsC.dispose();
    _minC.dispose();
    _perRunC.dispose();
    _maxAddC.dispose();
    _pubSourcesC.dispose();
    _pubCountC.dispose();
    _pubTestsC.dispose();
    _pubHoursC.dispose();
    super.dispose();
  }

  Future<_Gh> _ghx(String method, String url, {Object? body}) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final r = await c.openUrl(method, Uri.parse(url));
      r.headers.set('User-Agent', 'NexoraAdmin');
      r.headers.set('Accept', 'application/vnd.github+json');
      r.headers.set('X-GitHub-Api-Version', '2022-11-28');
      if (_tok.isNotEmpty) r.headers.set('Authorization', 'Bearer $_tok');
      if (body != null) {
        final b = utf8.encode(jsonEncode(body));
        r.headers.contentType = ContentType.json;
        r.contentLength = b.length;
        r.add(b);
      }
      final res = await r.close().timeout(const Duration(seconds: 30));
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
      dynamic j;
      try {
        j = text.isEmpty ? null : jsonDecode(text);
      } catch (_) {
        j = text;
      }
      final h = <String, String>{};
      res.headers.forEach((k, v) => h[k.toLowerCase()] = v.join(','));
      return _Gh(res.statusCode, j, h);
    } finally {
      c.close(force: true);
    }
  }

  Future<void> _load() async {
    try {
      _tok = await widget.client.getAppSetting(kGhAdminKey);
    } catch (_) {
      _tok = '';
    }
    ghConnected.value = _tok.isNotEmpty;
    if (_tok.isNotEmpty) {
      try {
        final u = await _ghx('GET', 'https://api.github.com/user');
        if (u.code == 200 && u.json is Map) {
          _login = '${(u.json as Map)['login']}';
          _scopes = u.headers['x-oauth-scopes'] ?? '';
        } else if (u.code == 401) {
          _msg = '❌ توکن ذخیره‌شده دیگر معتبر نیست؛ دوباره «API key» بگیر';
        }
      } catch (_) {}
    }
    try {
      final r = await widget.client.poolRest('GET', 'pool_settings?select=key,value') as List;
      final m = {for (final e in r) '${(e as Map)['key']}': '${e['value']}'};
      if ((m['topics'] ?? '').isNotEmpty) _topicsC.text = m['topics']!;
      if ((m['min_users'] ?? '').isNotEmpty) _minC.text = m['min_users']!;
      if ((m['per_run'] ?? '').isNotEmpty) _perRunC.text = m['per_run']!;
      if ((m['max_add'] ?? '').isNotEmpty) _maxAddC.text = m['max_add']!;
      _recheckAll = (m['recheck_scope'] ?? 'pool') == 'all';
      _autoAdd = (m['auto_add'] ?? 'true') == 'true';
      if ((m['repo'] ?? '').isNotEmpty) _repoC.text = m['repo']!;
      _sqlOk = true;
      await _loadStats();
    } catch (_) {
      _sqlOk = false;
    }
    try {
      final s = await widget.client.getSyncSettings();
      _pubEnabled = (s['public_enabled'] ?? 'true') != 'false';
      _pubSourcesC.text = s['public_sources'] ?? '';
      if ((s['public_count'] ?? '').isNotEmpty) _pubCountC.text = s['public_count']!;
      if ((s['public_tests'] ?? '').isNotEmpty) _pubTestsC.text = s['public_tests']!;
      if ((s['public_refresh_hours'] ?? '').isNotEmpty) _pubHoursC.text = s['public_refresh_hours']!;
    } catch (_) {}
    await _loadPublicStatus();
    if (_repoC.text.isEmpty) {
      try {
        final s = await widget.client.getSyncSettings();
        _repoC.text = (s['update_repo'] ?? '').trim();
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadStats() async {
    final c = widget.client;
    final r = await Future.wait([for (final s in const ['new', 'ready', 'promoted', 'dead']) c.poolCount('status=eq.$s')]);
    _stats = {'new': r[0], 'ready': r[1], 'promoted': r[2], 'dead': r[3]};
    final rd = await c.poolRest('GET', 'pool_candidates?select=id,link,country,code,ok_users,tested_users&status=eq.ready&order=ok_users.desc&limit=30');
    _ready = rd is List ? [for (final e in rd) Map<String, dynamic>.from(e as Map)] : [];
  }

  void _say(String m) {
    if (mounted) setState(() => _msg = m);
  }

  void _step(String m) {
    if (mounted) setState(() => _log.add(m));
  }

  // ─────────────── اتصال اکانت ───────────────
  Future<void> _openTokenPage() async {
    final u = Uri.parse('https://github.com/settings/tokens/new?scopes=$kGhScopes&description=NEXORA-Admin&default_expires_at=none');
    if (!await launchUrl(u, mode: LaunchMode.externalApplication)) _say('❌ مرورگر باز نشد؛ این آدرس را دستی باز کن:\n$u');
  }

  Future<void> _saveToken() async {
    final t = _tokC.text.trim();
    if (t.isEmpty) return;
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      final old = _tok;
      _tok = t;
      final u = await _ghx('GET', 'https://api.github.com/user');
      if (u.code != 200 || u.json is! Map) {
        _tok = old;
        throw Exception(u.code == 401 ? 'توکن نامعتبر است؛ کامل کپی کن' : 'بررسی توکن ناموفق بود (کد ${u.code})');
      }
      await widget.client.setAppSetting(kGhAdminKey, t);
      await prefs.setString('gh_token', t);
      _login = '${(u.json as Map)['login']}';
      _scopes = u.headers['x-oauth-scopes'] ?? '';
      _tokC.clear();
      ghConnected.value = true;
      _msg = '✅ وصل شد: $_login';
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    try {
      await widget.client.setAppSetting(kGhAdminKey, '');
      await prefs.setString('gh_token', '');
      _tok = '';
      _login = '';
      _scopes = '';
      ghConnected.value = false;
      _msg = '✅ اکانت جدا شد';
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  // ─────────────── جمع‌آوری ───────────────
  String? _repoOk() {
    final r = _repoC.text.trim();
    return RegExp(r'^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$').hasMatch(r) ? r : null;
  }

  Future<void> _upsertSetting(String k, String v) => widget.client.poolRest('POST', 'pool_settings?on_conflict=key',
      body: {'key': k, 'value': v, 'updated_at': DateTime.now().toUtc().toIso8601String()},
      extra: {'prefer': 'resolution=merge-duplicates,return=minimal'});

  Future<void> _saveNums() async {
    final per = (int.tryParse(_perRunC.text.trim()) ?? 10).clamp(1, 200);
    final add = (int.tryParse(_maxAddC.text.trim()) ?? 4).clamp(0, 50);
    final min = (int.tryParse(_minC.text.trim()) ?? 4).clamp(1, 50);
    await _upsertSetting('per_run', '$per');
    await _upsertSetting('max_add', '$add');
    await _upsertSetting('min_users', '$min');
    await _upsertSetting('auto_add', _autoAdd ? 'true' : 'false');
    await _upsertSetting('recheck_scope', _recheckAll ? 'all' : 'pool');
  }

  Future<void> _setVar(String repo, String name, String value) async {
    final base = 'https://api.github.com/repos/$repo/actions/variables';
    var r = await _ghx('POST', base, body: {'name': name, 'value': value});
    if (r.code == 409 || r.code == 422) r = await _ghx('PATCH', '$base/$name', body: {'name': name, 'value': value});
    if (r.code >= 300) throw Exception('ثبت متغیر $name ناموفق (کد ${r.code})');
  }

  Future<void> _putFile(String repo, String branch, String path, String text) async {
    final url = 'https://api.github.com/repos/$repo/contents/$path';
    final g = await _ghx('GET', '$url?ref=$branch');
    final body = <String, dynamic>{
      'message': 'NEXORA: update $path',
      'content': base64Encode(utf8.encode(text)),
      'branch': branch,
      if (g.code == 200 && g.json is Map) 'sha': (g.json as Map)['sha'],
    };
    final r = await _ghx('PUT', url, body: body);
    if (r.code >= 300) throw Exception('آپلود $path ناموفق (کد ${r.code})؛ دسترسی workflow/repo را بررسی کن');
  }

  Future<void> _dispatch(String repo, String branch) async {
    for (var i = 0; i < 4; i++) {
      final r = await _ghx('POST', 'https://api.github.com/repos/$repo/actions/workflows/collect-configs.yml/dispatches', body: {'ref': branch});
      if (r.code == 204) return;
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    throw Exception('اجرای فوری شروع نشد؛ چند ثانیه بعد دوباره «اجرای الان» را بزن');
  }

  Future<void> _createRepo() async {
    if (_tok.isEmpty) return;
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      final r = await _ghx('POST', 'https://api.github.com/user/repos', body: {'name': 'nexora-pool', 'private': true, 'auto_init': true, 'description': 'NEXORA config pool collector'});
      if (r.code == 201 && r.json is Map) {
        _repoC.text = '${(r.json as Map)['full_name']}';
        _msg = '✅ مخزن خصوصی ساخته شد: ${_repoC.text}';
      } else if (r.code == 422) {
        _repoC.text = '$_login/nexora-pool';
        _msg = 'ℹ️ مخزن nexora-pool از قبل هست؛ همان انتخاب شد';
      } else {
        throw Exception('ساخت مخزن ناموفق (کد ${r.code})');
      }
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _setup({required bool runNow}) async {
    final repo = _repoOk();
    if (_tok.isEmpty) return _say('اول اکانت GitHub را وصل کن');
    if (!_sqlOk) return _say('اول SQL استخر را یک بار در Supabase اجرا کن (دکمه‌ی «کپی SQL»)');
    if (repo == null) return _say('آدرس مخزن را به شکل owner/repo بنویس (یا «ساخت مخزن خصوصی» را بزن)');
    final topics = _topicsC.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).join(',');
    setState(() {
      _busy = true;
      _msg = '';
      _log.clear();
    });
    try {
      _step('بررسی مخزن…');
      final ri = await _ghx('GET', 'https://api.github.com/repos/$repo');
      if (ri.code != 200 || ri.json is! Map) throw Exception('مخزن $repo پیدا نشد یا دسترسی نداری (کد ${ri.code})');
      final info = ri.json as Map;
      final perm = info['permissions'];
      if (perm is Map && perm['push'] != true && perm['admin'] != true) throw Exception('این اکانت به $repo دسترسی نوشتن ندارد');
      if (info['private'] != true) {
        throw Exception('مخزن باید Private باشد (رمز استخر داخل متغیرهای Actions است). «ساخت مخزن خصوصی» را بزن.');
      }
      final branch = '${info['default_branch'] ?? 'main'}';
      _step('ذخیره‌ی تنظیمات در دیتابیس…');
      var secret = '';
      final cur = await widget.client.poolRest('GET', 'pool_settings?select=value&key=eq.secret') as List;
      if (cur.isNotEmpty) secret = '${(cur.first as Map)['value']}';
      if (secret.isEmpty) {
        final rnd = Random.secure();
        secret = List.generate(32, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
        await _upsertSetting('secret', secret);
      }
      await _upsertSetting('repo', repo);
      await _upsertSetting('topics', topics);
      await _saveNums();
      _step('ثبت متغیرهای Actions…');
      await _setVar(repo, 'SB_URL', widget.client.url);
      await _setVar(repo, 'SB_ANON', kPoolAnon);
      await _setVar(repo, 'POOL_SECRET', secret);
      await _setVar(repo, 'POOL_TOPICS', topics);
      await _setVar(repo, 'POOL_MAX', '${(int.tryParse(_perRunC.text.trim()) ?? 10).clamp(1, 200)}');
      _step('آپلود اسکریپت و workflow…');
      final py = await rootBundle.loadString('assets/pool/collect_configs.py');
      final yml = await rootBundle.loadString('assets/pool/collect-configs.yml');
      await _putFile(repo, branch, 'tools/collect_configs.py', py);
      await _putFile(repo, branch, '.github/workflows/collect-configs.yml', yml);
      if (runNow) {
        _step('شروع اجرای اول…');
        await _dispatch(repo, branch);
      }
      _msg = '✅ آماده است؛ هر ۳ ساعت خودکار اجرا می‌شود${runNow ? ' (اجرای اول هم شروع شد؛ چند دقیقه صبر کن)' : ''}';
      await _loadStats();
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _runNow() async {
    final repo = _repoOk();
    if (_tok.isEmpty || repo == null) return _say('اول اتصال و آدرس مخزن را کامل کن');
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      final ri = await _ghx('GET', 'https://api.github.com/repos/$repo');
      final branch = ri.json is Map ? '${(ri.json as Map)['default_branch'] ?? 'main'}' : 'main';
      await _dispatch(repo, branch);
      _msg = '✅ اجرا شروع شد؛ چند دقیقه بعد «تازه‌سازی آمار» را بزن';
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _saveSettings() async {
    setState(() => _busy = true);
    try {
      final topics = _topicsC.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).join(',');
      await _saveNums();
      await _upsertSetting('topics', topics);
      final repo = _repoOk();
      if (repo != null && _tok.isNotEmpty) {
        try {
          await _setVar(repo, 'POOL_TOPICS', topics);
          await _setVar(repo, 'POOL_MAX', '${(int.tryParse(_perRunC.text.trim()) ?? 10).clamp(1, 200)}');
        } catch (_) {}
      }
      _msg = '✅ تنظیمات ذخیره شد';
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  // ─────────────── کانفیگ عمومی مستقیم (روی دستگاه کاربر) ───────────────
  Future<void> _loadPublicStatus() async {
    try {
      final r = await widget.client.poolRest('GET', 'events?select=t,protocol,device_id&type=eq.public_configs&order=t.desc&limit=100');
      if (r is List && r.isNotEmpty) {
        final devices = <String>{for (final e in r) '${(e as Map)['device_id']}'};
        final last = r.first as Map;
        _pubStatus = 'آخرین گزارش کاربران: ${devices.length} دستگاه، آخرین مجموعه ${'${last['protocol']}'.split('/').first} کانفیگ سالم (${'${last['t']}'.substring(0, 16).replaceFirst('T', ' ')})';
      } else {
        _pubStatus = 'هنوز گزارشی از کاربران نرسیده (بعد از اولین تست موفق روی دستگاه‌ها می‌آید).';
      }
    } catch (_) {
      _pubStatus = '';
    }
  }

  Future<void> _savePublic({bool forceRefresh = false}) async {
    final sources = _pubSourcesC.text.split(RegExp(r'[\s,;]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (sources.any((u) => !u.startsWith('https://'))) {
      return _say('❌ هر منبع باید با https:// شروع شود (هر خط یک آدرس فایل خام GitHub)');
    }
    final count = (int.tryParse(_pubCountC.text.trim()) ?? 10).clamp(1, 50);
    final tests = (int.tryParse(_pubTestsC.text.trim()) ?? 3).clamp(1, 5);
    final hours = (int.tryParse(_pubHoursC.text.trim()) ?? 6).clamp(1, 72);
    _pubCountC.text = '$count';
    _pubTestsC.text = '$tests';
    _pubHoursC.text = '$hours';
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      await widget.client.setSyncSettings({
        'public_enabled': _pubEnabled ? 'true' : 'false',
        // خالی = حذف تنظیم و برگشت اپ به منابع پیش‌فرض داخل خودش
        'public_sources': sources.join('\n'),
        'public_count': '$count',
        'public_tests': '$tests',
        'public_refresh_hours': '$hours',
        if (forceRefresh) 'public_refresh_token': '${DateTime.now().millisecondsSinceEpoch}',
      });
      _msg = forceRefresh
          ? '✅ ذخیره شد و دستور تازه‌سازی به همه‌ی کاربران رفت؛ هر دستگاه وقتی VPN خاموش باشد دوباره می‌گیرد و تست می‌کند.'
          : '✅ تنظیمات کانفیگ عمومی ذخیره شد؛ اپ کاربران ظرف چند ثانیه (در حال اجرا) یا هنگام باز شدن اعمالش می‌کند.';
      await _loadPublicStatus();
    } catch (e) {
      _msg = '❌ ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _publicCard() {
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionHeader('کانفیگ عمومی GitHub (مستقیم در اپ کاربر)', Icons.public_rounded, neonGreen, hint: 'تست روی اینترنت خود کاربر'),
        const SizedBox(height: 10),
        const Text(
          'خود اپ کاربر از ریپوزیتوری‌های عمومی GitHub کانفیگ رایگان می‌گیرد، تکراری‌ها را حذف می‌کند، هر کاندید را روی اینترنت خودش تست می‌کند '
          'و فقط سریع‌ترین‌های جواب‌داده را کنار کانفیگ‌های تو می‌گذارد. اسم هرکدام لوکیشنش به انگلیسی است؛ لوکیشن معلوم نباشد «Public». '
          'برای کارکردن به SQL استخر و مخزن خصوصی نیازی نیست.',
          style: TextStyle(color: sub, fontSize: 12, height: 1.7),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _pubEnabled,
          onChanged: _busy ? null : (v) => setState(() => _pubEnabled = v),
          title: const Text('فعال باشد', style: TextStyle(fontSize: 13.5)),
          subtitle: const Text('خاموش = کانفیگ‌های عمومی از اپ همه‌ی کاربران برداشته می‌شود', style: TextStyle(color: sub, fontSize: 11.5)),
        ),
        TextField(
          controller: _pubSourcesC,
          enabled: !_busy,
          textDirection: TextDirection.ltr,
          minLines: 3,
          maxLines: 8,
          decoration: inputDeco('منابع (هر خط یک فایل خام GitHub) — خالی = پیش‌فرض اپ', icon: Icons.link_rounded,
              hint: 'https://raw.githubusercontent.com/ermaozi/get_subscribe/main/subscribe/v2ray.txt'),
        ),
        const SizedBox(height: 6),
        const Text(
          'پیش‌فرض‌های اپ: ermaozi/get_subscribe، peasoft/NoMoreWalls، ripaojiedian/freenode، Pawdroid/Free-servers، freefq/free. '
          'فایل می‌تواند متن ساده، base64 (اشتراک) یا JSON باشد.',
          style: TextStyle(color: sub, fontSize: 11.5, height: 1.6),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: TextField(controller: _pubCountC, enabled: !_busy, keyboardType: TextInputType.number, decoration: inputDeco('تعداد در اپ', icon: Icons.format_list_numbered_rounded))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: _pubTestsC, enabled: !_busy, keyboardType: TextInputType.number, decoration: inputDeco('تست هر کانفیگ', icon: Icons.speed_rounded))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: _pubHoursC, enabled: !_busy, keyboardType: TextInputType.number, decoration: inputDeco('تازه‌سازی (ساعت)', icon: Icons.schedule_rounded))),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: _busy ? null : () => _savePublic(),
              icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.save_rounded, size: 18),
              label: const Text('ذخیره و ارسال به کاربران'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => _savePublic(forceRefresh: true),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('تازه‌سازی فوری همه'),
            ),
          ),
        ]),
        if (_pubStatus.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_pubStatus, style: const TextStyle(color: sub, fontSize: 12, height: 1.7))),
      ]),
    );
  }

  Future<void> _approve(String id) async {
    try {
      await widget.client.poolRest('POST', 'rpc/pool_promote', body: {'p_id': id});
      await _loadStats();
      _say('✅ به کانفیگ‌ها اضافه شد');
    } catch (e) {
      _say('❌ ${'$e'.replaceFirst('Exception: ', '')}');
    }
  }

  Future<void> _reject(String id) async {
    try {
      await widget.client.poolRest('PATCH', 'pool_candidates?id=eq.$id', body: {'status': 'dead'}, extra: {'prefer': 'return=minimal'});
      await _loadStats();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  // ─────────────── UI ───────────────
  Widget _statChip(String t, int n, Color c) => Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), color: c.withOpacity(0.10), border: Border.all(color: c.withOpacity(0.35))),
          child: Column(children: [
            Text('$n', style: TextStyle(color: c, fontWeight: FontWeight.w900, fontSize: 18)),
            const SizedBox(height: 2),
            Text(t, style: const TextStyle(color: sub, fontSize: 11)),
          ]),
        ),
      );

  Widget _connectCard() {
    final on = _tok.isNotEmpty;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('اکانت GitHub', Icons.hub_rounded, accent2, trailing: Pill(on ? (_login.isEmpty ? 'وصل' : _login) : 'وصل نیست', on ? neonGreen : neonRed, ltr: true)),
        const SizedBox(height: 10),
        if (!on) ...[
          const Text(
            '۱) «API key» را بزن؛ صفحه‌ی GitHub با همه‌ی دسترسی‌های لازم (repo، workflow، packages، gist، org، project…) تیک‌خورده باز می‌شود.\n'
            '۲) پایین صفحه فقط «Generate token» را بزن و توکن را کپی کن.\n'
            '۳) اینجا بچسبان و «ذخیره و اتصال» را بزن.',
            style: TextStyle(color: sub, fontSize: 12, height: 1.8),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(onPressed: _busy ? null : _openTokenPage, icon: const Icon(Icons.key_rounded), label: const Text('API key')),
          const SizedBox(height: 10),
          TextField(controller: _tokC, obscureText: true, enabled: !_busy, textDirection: TextDirection.ltr, decoration: inputDeco('توکن (ghp_… / github_pat_…)', icon: Icons.vpn_key_rounded)),
          const SizedBox(height: 10),
          FilledButton.icon(onPressed: _busy ? null : _saveToken, icon: const Icon(Icons.check_circle_rounded), label: const Text('ذخیره و اتصال')),
        ] else ...[
          Text(_scopes.isEmpty ? 'دسترسی‌ها: توکن fine-grained (دسترسی‌ها طبق تنظیم خودت)' : 'دسترسی‌ها: $_scopes', textDirection: TextDirection.ltr, style: const TextStyle(color: sub, fontSize: 11.5, height: 1.6)),
          const SizedBox(height: 4),
          const Text('آپدیت، ریلیز و جمع‌آوری کانفیگ همه از همین اکانت انجام می‌شود. توکن فقط داخل دیتابیس خصوصی است و به اپ کاربران نمی‌رسد.', style: TextStyle(color: sub, fontSize: 12, height: 1.7)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : _openTokenPage, icon: const Icon(Icons.key_rounded, size: 18), label: const Text('API key جدید'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : _disconnect, icon: const Icon(Icons.link_off_rounded, size: 18), label: const Text('جدا کردن'))),
          ]),
          const SizedBox(height: 10),
          TextField(controller: _tokC, obscureText: true, enabled: !_busy, textDirection: TextDirection.ltr, decoration: inputDeco('جایگزینی توکن (اختیاری)', icon: Icons.vpn_key_rounded)),
          const SizedBox(height: 8),
          FilledButton.tonal(onPressed: _busy ? null : _saveToken, child: const Text('ذخیره توکن جدید')),
        ],
      ]),
    );
  }

  Widget _poolCard() {
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionHeader('جمع‌آوری خودکار کانفیگ', Icons.auto_awesome_rounded, neonViolet, hint: 'هر ۳ ساعت از تاپیک‌های GitHub'),
        const SizedBox(height: 10),
        if (!_sqlOk) ...[
          const Text('جدول‌های استخر هنوز ساخته نشده. SQL را کپی کن و یک بار در Supabase › SQL Editor اجرا کن (امن است)، بعد برگرد.', style: TextStyle(color: neonAmber, fontSize: 12, height: 1.7)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(const ClipboardData(text: kPoolSql));
              _say('✅ SQL کپی شد؛ داخل Supabase اجرا کن و بعد این صفحه را دوباره باز کن');
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('کپی SQL'),
          ),
          const SizedBox(height: 12),
        ],
        Row(children: [
          Expanded(child: TextField(controller: _repoC, enabled: !_busy, textDirection: TextDirection.ltr, decoration: inputDeco('مخزن خصوصی (owner/repo)', icon: Icons.folder_special_rounded))),
          const SizedBox(width: 8),
          IconButton.filledTonal(tooltip: 'ساخت مخزن خصوصی', onPressed: _busy || _tok.isEmpty ? null : _createRepo, icon: const Icon(Icons.add_rounded)),
        ]),
        const SizedBox(height: 10),
        TextField(controller: _topicsC, enabled: !_busy, textDirection: TextDirection.ltr, minLines: 1, maxLines: 3, decoration: inputDeco('تاپیک‌ها (با کاما)', icon: Icons.tag_rounded)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: TextField(controller: _perRunC, enabled: !_busy, keyboardType: TextInputType.number, decoration: inputDeco('کاندید در هر ۳ ساعت', icon: Icons.filter_list_rounded))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: _maxAddC, enabled: !_busy, keyboardType: TextInputType.number, decoration: inputDeco('حداکثر افزوده‌شده', icon: Icons.add_circle_outline_rounded))),
        ]),
        const SizedBox(height: 10),
        TextField(controller: _minC, enabled: !_busy, keyboardType: TextInputType.number, decoration: inputDeco('حداقل کاربرِ دارای پینگ واقعی (۴ = بیش از ۳)', icon: Icons.groups_rounded)),
        const SizedBox(height: 6),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _autoAdd,
          onChanged: _busy ? null : (v) => setState(() => _autoAdd = v),
          title: const Text('افزودن خودکار به لیست کاربران', style: TextStyle(fontSize: 13.5)),
          subtitle: const Text('خاموش = فقط در بخش «آماده‌ی تأیید» می‌آید و خودت تأیید می‌کنی', style: TextStyle(color: sub, fontSize: 11.5)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _recheckAll,
          onChanged: _busy ? null : (v) => setState(() => _recheckAll = v),
          title: const Text('بررسی ساعتی و حذف مرده‌ها: همه‌ی کانفیگ‌ها', style: TextStyle(fontSize: 13.5)),
          subtitle: const Text('خاموش = فقط کانفیگ‌هایی که خودکار از GitHub اضافه شده‌اند؛ روشن = کانفیگ‌های دستی خودت هم (خطرناک‌تر)', style: TextStyle(color: sub, fontSize: 11.5)),
        ),
        const SizedBox(height: 6),
        FilledButton.icon(
          onPressed: _busy ? null : () => _setup(runNow: true),
          icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.rocket_launch_rounded),
          label: const Text('راه‌اندازی / به‌روزرسانی و اجرا'),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : _runNow, icon: const Icon(Icons.play_arrow_rounded, size: 20), label: const Text('اجرای الان'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : _saveSettings, icon: const Icon(Icons.save_rounded, size: 18), label: const Text('ذخیره تنظیمات'))),
        ]),
        for (final l in _log) Padding(padding: const EdgeInsets.only(top: 6), child: Text('• $l', style: const TextStyle(color: sub, fontSize: 12))),
      ]),
    );
  }

  Widget _statsCard() {
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('وضعیت استخر', Icons.query_stats_rounded, neonGreen, trailing: IconButton(onPressed: _busy ? null : () async {
          try {
            await _loadStats();
          } catch (_) {}
          if (mounted) setState(() {});
        }, icon: const Icon(Icons.refresh_rounded, size: 20))),
        const SizedBox(height: 10),
        Row(children: [
          _statChip('در تست', _stats['new'] ?? 0, accent2),
          _statChip('آماده‌ی تأیید', _stats['ready'] ?? 0, neonAmber),
          _statChip('اضافه‌شده', _stats['promoted'] ?? 0, neonGreen),
          _statChip('مرده', _stats['dead'] ?? 0, neonRed),
        ]),
        const SizedBox(height: 8),
        const Text('کاندیدها روی اینترنت خود کاربرها (وقتی VPN خاموش است) تست می‌شوند؛ هر کانفیگی که بیش از حد نصاب کاربر پینگ واقعی بگیرد با لوکیشن (یا نام Nexora-XXXX) اضافه می‌شود، حداکثر به تعداد «حداکثر افزوده‌شده» در هر ۳ ساعت. هر ساعت همه‌ی کانفیگ‌ها دوباره پینگ می‌شوند؛ اگر دو بار پشت‌سرهم آف بود حذف می‌شود.', style: TextStyle(color: sub, fontSize: 11.5, height: 1.7)),
        if (_ready.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text('آماده‌ی تأیید', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
          for (final r in _ready)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('${(r['country'] ?? '').toString().isEmpty ? 'Nexora' : r['country']} • ${r['ok_users']}/${r['tested_users']} کاربر', style: const TextStyle(fontSize: 12.5)),
              subtitle: Text('${r['link']}'.split('#').first, maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr, style: const TextStyle(color: sub, fontSize: 10.5)),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(onPressed: () => _reject('${r['id']}'), icon: const Icon(Icons.close_rounded, color: neonRed)),
                IconButton(onPressed: () => _approve('${r['id']}'), icon: const Icon(Icons.check_rounded, color: neonGreen)),
              ]),
            ),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(title: const Text('GitHub'), backgroundColor: Colors.transparent, elevation: 0),
      body: Stack(children: [
        const Positioned.fill(child: AppBackdrop()),
        ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 30), children: [
        _connectCard(),
        const SizedBox(height: 12),
        _publicCard(),
        const SizedBox(height: 12),
        _poolCard(),
        const SizedBox(height: 12),
        if (_sqlOk) _statsCard(),
        if (_msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_msg, style: const TextStyle(fontSize: 12.5, height: 1.7))),
      ]),
      ]),
    );
  }
}
