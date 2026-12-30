// کانفیگ‌های عمومی رایگان از ریپوزیتوری‌های GitHub — مستقیم روی دستگاه کاربر.
//
// چرا مستقیم؟ مسیر قبلی (استخر سرور) برای دیده‌شدن یک کانفیگ به راه‌اندازی دستی
// SQL + مخزن خصوصی جمع‌آوری + تست توسط حداقل ۴ کاربر متفاوت + سقف افزودن نیاز
// داشت و عملاً هیچ کانفیگی به کاربر نمی‌رسید. حالا خود اپ:
//   ۱) از منابع عمومی GitHub (قابل تنظیم از پنل ادمین) کانفیگ می‌گیرد،
//   ۲) تکراری‌ها را حذف و فقط لینک‌های قابل‌پارس/عمومی را نگه می‌دارد،
//   ۳) هر کاندید نهایی را روی اینترنت خود کاربر چند بار (پیش‌فرض ۳) با پینگ
//      واقعیِ داخل هسته تست می‌کند و فقط جواب‌داده‌ها را نگه می‌دارد،
//   ۴) سریع‌ترین‌ها (پیش‌فرض ۱۰) را با نام لوکیشن (انگلیسی) یا «Public»
//      کنار کانفیگ‌های ادمین/شخصی می‌گذارد؛ قابل انتخاب و اتصال مثل بقیه.
// اگر منبع/اینترنت قطع باشد، آخرین مجموعه‌ی سالمِ کش‌شده می‌ماند و کانفیگ‌های
// ادمین هرگز دست نمی‌خورند. تست فقط وقتی VPN خاموش است انجام می‌شود.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'config_import.dart';
import 'remote_settings.dart';
import 'sim_env.dart';
import 'store.dart';
import 'vpn_service.dart';
import 'xray_config.dart';

class PublicConfigs {
  /// منابع پیش‌فرض (فایل خام داخل ریپوزیتوری‌های عمومی GitHub).
  /// ادمین می‌تواند از پنل (صفحه‌ی GitHub) این فهرست را عوض کند؛ خالی = همین‌ها.
  static const List<String> defaultSources = [
    'https://raw.githubusercontent.com/ermaozi/get_subscribe/main/subscribe/v2ray.txt',
    'https://raw.githubusercontent.com/peasoft/NoMoreWalls/master/list.txt',
    'https://raw.githubusercontent.com/ripaojiedian/freenode/main/sub',
    'https://raw.githubusercontent.com/Pawdroid/Free-servers/main/sub',
    'https://raw.githubusercontent.com/freefq/free/master/v2',
  ];

  static const int defaultCount = 10;
  static const int defaultTests = 3;
  static const int defaultRefreshHours = 6;

  /// وضعیت آخرین اجرا برای نمایش/لاگ (بدون هیچ لینک کانفیگی)
  static final ValueNotifier<String> status = ValueNotifier('');

  static Timer? _timer;
  static bool _busy = false;
  static bool _started = false;

  // ───────────────────────── تنظیمات (از پنل ادمین؛ sync.public_*) ─────────────────────────
  static bool get enabled => RemoteSettings.boolOf('public_enabled') ?? true;

  static List<String> get sources {
    final raw = RemoteSettings.str('public_sources');
    final list = parseSources(raw);
    return list.isEmpty ? defaultSources : list;
  }

  static int get count => _intSetting('public_count', defaultCount, 1, 50);
  static int get tests => _intSetting('public_tests', defaultTests, 1, 5);
  static int get refreshHours => _intSetting('public_refresh_hours', defaultRefreshHours, 1, 72);
  static String get refreshToken => RemoteSettings.str('public_refresh_token');

  static int _intSetting(String key, int def, int lo, int hi) {
    final v = int.tryParse(RemoteSettings.str(key));
    return (v ?? def).clamp(lo, hi);
  }

  static String get _sig => '${enabled ? 1 : 0}|${sources.join(',')}|$count|$tests|$refreshHours|$refreshToken';

  /// فهرست منابع از متن ادمین: هر خط/کاما یک آدرس https.
  static List<String> parseSources(String raw) {
    final out = <String>[];
    for (final part in raw.split(RegExp(r'[\s,;]+'))) {
      final u = part.trim();
      if (u.startsWith('https://') && !out.contains(u)) out.add(u);
      if (out.length >= 20) break;
    }
    return out;
  }

  // ───────────────────────── چرخه‌ی عمر ─────────────────────────
  static void start() {
    if (_started) return;
    _started = true;
    status.value = Store.getStr('public_status');
    RemoteSettings.rev.addListener(_maybeRun);
    // بعد از قطع VPN هم دوباره بررسی شود (تست فقط با VPN خاموش ممکن است)
    VpnService.I.status.addListener(() {
      if (_idle) Timer(const Duration(seconds: 10), _maybeRun);
    });
    _timer = Timer.periodic(const Duration(minutes: 15), (_) => _maybeRun());
    Timer(const Duration(seconds: 20), _maybeRun);
  }

  static bool get _idle {
    final v = VpnService.I;
    return v.status.value.phase == Phase.off && !v.isConnecting;
  }

  static void _maybeRun() {
    if (_busy || SimEnv.active) return;
    if (!enabled) {
      if (Store.publicConfigs.isNotEmpty) unawaited(Store.setPublicConfigs(const []));
      return;
    }
    final last = Store.getInt('public_last_run', 0);
    final stale = DateTime.now().millisecondsSinceEpoch - last > refreshHours * 3600000;
    final changed = Store.getStr('public_sig') != _sig;
    if (Store.publicConfigs.isEmpty || stale || changed) {
      unawaited(refresh());
    }
  }

  /// اجرای دستی/اجباری (مثلاً بعد از تغییر تنظیمات ادمین).
  static Future<void> refresh({bool force = false}) async {
    if (_busy || SimEnv.active) return;
    if (!enabled) {
      await Store.setPublicConfigs(const []);
      return;
    }
    if (!_idle && !force) return; // تست روی اینترنت خود کاربر؛ وسط اتصال نه
    _busy = true;
    final sw = Stopwatch()..start();
    try {
      final links = await _fetchAll();
      if (links.isEmpty) {
        _setStatus('منبع‌ها جواب ندادند؛ مجموعه‌ی قبلی ماند');
        return;
      }
      final cands = _candidates(links);
      if (cands.isEmpty) {
        _setStatus('کانفیگ قابل‌استفاده‌ای در منبع‌ها نبود؛ مجموعه‌ی قبلی ماند');
        return;
      }
      final pre = await _tcpPrefilter(cands);
      if (!_idle) return;
      final winners = await _relayTest(pre);
      if (winners.isEmpty) {
        _setStatus('هیچ کانفیگی روی اینترنت شما جواب نداد؛ مجموعه‌ی قبلی ماند');
        unawaited(Api.logError('کانفیگ عمومی GitHub', 'public_none_worked',
            detail: 'candidates=${cands.length} finalists=${pre.length} tests=$tests'));
        return;
      }
      winners.sort((a, b) => a.ms.compareTo(b.ms));
      final top = winners.take(count).toList();
      final named = await _nameAll(top);
      await Store.setPublicConfigs(named);
      await Store.setQuiet('public_last_run', '${DateTime.now().millisecondsSinceEpoch}');
      await Store.setQuiet('public_sig', _sig);
      _setStatus('${named.length} کانفیگ عمومی سالم (از ${cands.length} کاندید، ${sw.elapsed.inSeconds} ثانیه)');
      unawaited(Api.event({'type': 'public_configs', 'protocol': '${named.length}/${pre.length}', 'seconds': sw.elapsed.inSeconds}));
    } catch (e) {
      _setStatus('دریافت کانفیگ عمومی ناموفق بود؛ مجموعه‌ی قبلی ماند');
      unawaited(Api.logError('کانفیگ عمومی GitHub', 'public_fetch_failed', detail: '$e'));
    } finally {
      _busy = false;
    }
  }

  static void _setStatus(String s) {
    status.value = s;
    unawaited(Store.setQuiet('public_status', s));
  }

  // ───────────────────────── دریافت و پارس ─────────────────────────
  static Future<List<String>> _fetchAll() async {
    final out = <String>[];
    await Future.wait(sources.map((u) async {
      final text = await _fetchText(u);
      if (text.isEmpty) return;
      out.addAll(linksFromContent(text));
      // بعضی فایل‌ها مخلوط‌اند (متن + base64 در خط‌های جدا)؛ استخراج مستقیم هم اضافه شود
      out.addAll(extractLinks(text));
    }));
    return out;
  }

  static Future<String> _fetchText(String url) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await c.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'NEXORA');
      req.headers.set('Accept', 'text/plain,*/*');
      final res = await req.close().timeout(const Duration(seconds: 25));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return '';
      }
      final bytes = <int>[];
      await for (final chunk in res.timeout(const Duration(seconds: 30))) {
        bytes.addAll(chunk);
        if (bytes.length > 4 * 1024 * 1024) break; // سقف حجم هر منبع
      }
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return '';
    } finally {
      c.close(force: true);
    }
  }

  /// کلید یکتاسازی: بدون اسم/برچسب منبع و بدون ترتیب پارامترها.
  static String dedupeKey(String link) {
    final l = link.trim();
    final scheme = l.split('://').first.toLowerCase();
    try {
      if (scheme == 'vmess') {
        final raw = l.substring(8).split('#').first;
        final m = jsonDecode(utf8.decode(base64.decode(base64.normalize(raw)))) as Map;
        m.remove('ps');
        final keys = m.keys.map((e) => '$e').toList()..sort();
        return 'vmess|${keys.map((k) => '$k=${m[k]}').join('|')}';
      }
      final u = Uri.parse(l.split('#').first);
      final q = u.queryParameters.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
      return '$scheme|${u.userInfo}|${u.host.toLowerCase()}:${u.port}|${q.map((e) => '${e.key}=${e.value}').join('&')}';
    } catch (_) {
      return l.split('#').first;
    }
  }

  static bool _isPublicHost(String host) {
    final h = host.trim().toLowerCase();
    if (h.isEmpty || h == 'localhost' || h.endsWith('.local') || h.endsWith('.invalid')) return false;
    final v4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(h);
    if (v4 != null) {
      final a = int.parse(v4.group(1)!), b = int.parse(v4.group(2)!);
      if (a == 10 || a == 127 || a == 0 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 169 && b == 254) || a >= 224) {
        return false;
      }
      return true;
    }
    if (h.contains(':')) {
      // IPv6 خصوصی/لوکال
      return !(h.startsWith('::1') || h.startsWith('fe8') || h.startsWith('fe9') || h.startsWith('fea') || h.startsWith('feb') || h.startsWith('fc') || h.startsWith('fd'));
    }
    return h.contains('.');
  }

  static List<_Cand> _candidates(List<String> links) {
    final seen = <String>{};
    final out = <_Cand>[];
    for (final raw in links) {
      final link = raw.trim();
      if (link.length > 4000) continue;
      if (!seen.add(dedupeKey(link))) continue;
      final info = parseLink(link);
      final nativeOk = info.outbound == null && VpnService.I.canNativeParse(link);
      if (info.outbound == null && !nativeOk) continue;
      final host = Api.hostOf(link);
      if (!_isPublicHost(host)) continue;
      final hp = Api.hostPortOf(link);
      final port = int.tryParse(hp.split(':').last) ?? 0;
      if (port <= 0 || port > 65535) continue;
      out.add(_Cand(link: link, host: host, port: port, protocol: info.protocol, transport: info.transport));
    }
    if (out.length > 240) {
      // چرخش روزانه تا هر بار همان چندتای اول تست نشوند
      final day = DateTime.now().toIso8601String().substring(0, 10);
      out.sort((a, b) => _hash('$day|${a.link}').compareTo(_hash('$day|${b.link}')));
      return out.sublist(0, 240);
    }
    return out;
  }

  static int _hash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h;
  }

  // ───────────────────────── تست روی اینترنت کاربر ─────────────────────────
  static const _udpSchemes = {'hysteria2', 'hy2', 'hysteria', 'hy', 'tuic', 'wireguard', 'wg', 'awg', 'amneziawg'};

  /// پیش‌فیلتر سریع TCP (فقط برای انتخاب فینالیست‌ها؛ حکم نهایی با پینگ واقعی است).
  static Future<List<_Cand>> _tcpPrefilter(List<_Cand> cands) async {
    final tcp = cands.where((c) => !_udpSchemes.contains(c.protocol.toLowerCase())).toList();
    final udp = cands.where((c) => _udpSchemes.contains(c.protocol.toLowerCase())).toList();
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= tcp.length || !_idle) return;
        final c = tcp[i];
        final sw = Stopwatch()..start();
        try {
          final s = await Socket.connect(c.host, c.port, timeout: const Duration(milliseconds: 2500));
          c.tcpMs = max(1, sw.elapsedMilliseconds);
          s.destroy();
        } catch (_) {
          c.tcpMs = -1;
        }
      }
    }

    await Future.wait([for (var k = 0; k < 24; k++) worker()]);
    final ok = tcp.where((c) => c.tcpMs > 0).toList()..sort((a, b) => a.tcpMs.compareTo(b.tcpMs));
    final want = (count * 3).clamp(18, 36);
    final out = ok.take(want).toList();
    // چندتای UDP هم شانس داشته باشند (TCP برایشان معنا ندارد)
    out.addAll(udp.take(6));
    return out;
  }

  /// پینگ واقعی داخل هسته، [tests] بار برای هر کاندید؛ فقط جواب‌داده‌ها می‌مانند.
  static Future<List<_Cand>> _relayTest(List<_Cand> finalists) async {
    final need = tests <= 1 ? 1 : (tests + 1) ~/ 2; // ۳ تست → حداقل ۲ جواب
    var next = 0;
    final winners = <_Cand>[];
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= finalists.length) return;
        final c = finalists[i];
        final results = <int>[];
        for (var t = 0; t < tests; t++) {
          if (!_idle) return;
          final ms = await VpnService.I
              .relayPing(c.link, id: c.id)
              .timeout(const Duration(seconds: 20), onTimeout: () => -1);
          if (Api.validPing(ms)) results.add(ms);
          // اگر دیگر رسیدن به حد نصاب ممکن نیست، ادامه بی‌فایده است
          if (results.length + (tests - t - 1) < need) break;
        }
        if (results.length >= need) {
          results.sort();
          c.ms = results[results.length ~/ 2]; // میانه
          winners.add(c);
        }
      }
    }

    await Future.wait([for (var k = 0; k < 3; k++) worker()]);
    return winners;
  }

  // ───────────────────────── نام‌گذاری: لوکیشن یا Public ─────────────────────────
  static Future<List<Map<String, dynamic>>> _nameAll(List<_Cand> top) async {
    final cache = _geoCache();
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= top.length) return;
        final c = top[i];
        var g = cache[c.host];
        if (g == null) {
          g = await _geoOf(c.host);
          if (g != null) cache[c.host] = g;
        }
        if (g != null) {
          c.country = g[0];
          c.code = g[1];
          c.city = g.length > 2 ? g[2] : '';
        }
      }
    }

    await Future.wait([for (var k = 0; k < 5; k++) worker()]);
    unawaited(Store.setQuiet('public_geo_cache', jsonEncode(cache)));

    final used = <String, int>{};
    final out = <Map<String, dynamic>>[];
    for (final c in top) {
      var name = publicName(country: c.country, city: c.city);
      final n = (used[name] ?? 0) + 1;
      used[name] = n;
      if (n > 1) name = '$name $n';
      out.add({
        'id': c.id,
        'name': name,
        'quotaGb': 0,
        'expires': '',
        'link': renameLink(c.link, name),
        'protocol': c.protocol,
        'transport': c.transport,
        'country': c.country.isEmpty ? 'Public' : c.country,
        'code': c.code,
        'source': 'public',
        'pingMs': c.ms,
      });
    }
    return out;
  }

  /// نام انگلیسی لوکیشن؛ اگر لوکیشن معلوم نیست دقیقاً «Public».
  static String publicName({required String country, String city = ''}) {
    final co = country.trim();
    final ci = city.trim();
    if (co.isEmpty) return 'Public';
    if (ci.isNotEmpty && ci.toLowerCase() != co.toLowerCase()) return '$ci, $co';
    return co;
  }

  /// اسم/برند منبع از لینک پاک و نام جدید گذاشته می‌شود.
  static String renameLink(String link, String name) {
    final l = link.trim();
    if (l.toLowerCase().startsWith('vmess://')) {
      try {
        final raw = l.substring(8).split('#').first;
        final m = jsonDecode(utf8.decode(base64.decode(base64.normalize(raw)))) as Map<String, dynamic>;
        m['ps'] = name;
        return 'vmess://${base64.encode(utf8.encode(jsonEncode(m)))}';
      } catch (_) {
        return l;
      }
    }
    final base = l.split('#').first;
    return '$base#${Uri.encodeComponent(name)}';
  }

  static Map<String, List<String>> _geoCache() {
    try {
      final raw = Store.getStr('public_geo_cache');
      if (raw.isEmpty) return {};
      final m = jsonDecode(raw) as Map;
      return {
        for (final e in m.entries)
          '${e.key}': [for (final v in (e.value as List)) '$v']
      };
    } catch (_) {
      return {};
    }
  }

  static Future<List<String>?> _geoOf(String host) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await c.getUrl(Uri.parse('https://ipwho.is/${Uri.encodeComponent(host)}'));
      req.headers.set('User-Agent', 'NEXORA');
      final res = await req.close().timeout(const Duration(seconds: 8));
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
      final m = jsonDecode(text) as Map;
      if (m['success'] == false) return null;
      final country = '${m['country'] ?? ''}'.trim();
      if (country.isEmpty) return null;
      return [country, '${m['country_code'] ?? ''}'.trim().toUpperCase(), '${m['city'] ?? ''}'.trim()];
    } catch (_) {
      return null;
    } finally {
      c.close(force: true);
    }
  }
}

class _Cand {
  final String link;
  final String host;
  final int port;
  final String protocol;
  final String transport;
  int tcpMs = -1;
  int ms = -1;
  String country = '';
  String code = '';
  String city = '';
  _Cand({required this.link, required this.host, required this.port, required this.protocol, required this.transport});

  String get id => 'public-${PublicConfigs._hash(PublicConfigs.dedupeKey(link)).toRadixString(16).padLeft(8, '0')}';
}
