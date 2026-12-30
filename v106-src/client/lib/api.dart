import 'dart:async';
import 'sim_env.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart' show Color;
import 'store.dart';
import 'error_center.dart';
import 'personal_tunnel.dart';

const String _sbDefaultUrl = 'https://ascgvowmdxnqmlcqhhlt.supabase.co';
// کلید anon (عمومی) همین پروژه؛ مثل beta60 اگر موقع بیلد SB_KEY خالی بود، ثبت کاربر/لاگ/آمار از کار نیفتد
const String _sbDefaultKey = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImFzY2d2b3dtZHhucW1sY3FoaGx0Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTc1MDA3OTIsImV4cCI6MjExMzA3Njc5Mn0.D6_fk_BgqMdQr1VbvtSm0V7qcnd45-hNmkcS5S16zW4';
const String _sbBuildUrl = String.fromEnvironment('SB_URL', defaultValue: _sbDefaultUrl);
const String _sbBuildKey = String.fromEnvironment('SB_KEY', defaultValue: '');
String get sbUrl {
  var u = _sbBuildUrl.trim().replaceAll(RegExp(r'''^["']+|["']+$'''), '').replaceAll(RegExp(r'/+$'), '');
  u = u.replaceAll(RegExp(r'/rest/v1$'), '');
  if (u.isEmpty) return _sbDefaultUrl;
  if (!u.startsWith('http')) u = 'https://$u';
  return u;
}
bool _isServiceJwt(String k) {
  try {
    final p = k.split('.');
    if (p.length != 3) return false;
    final m = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(p[1])))) as Map;
    return '${m['role']}' == 'service_role';
  } catch (_) {
    return false;
  }
}
String get sbKey {
  final k = _sbBuildKey.trim().replaceAll(RegExp(r'''^["']+|["']+$'''), '').trim();
  // کلید secret/service_role هرگز داخل اپ نباید باشد؛ در این حالت هم کلید anon پیش‌فرض استفاده می‌شود
  if (k.isEmpty || k.startsWith('sb_secret_') || _isServiceJwt(k)) return _sbDefaultKey;
  return k;
}

class Geo {
  final String ip, country, code;
  // شهر/منطقه (از DB-IP) و کشور گزارش‌شده‌ی هر منبع؛ برای نمایش و اطمینان از درستی نتیجه
  final String city, region, dbCode, cfCode;
  Geo(this.ip, this.country, this.code, {this.city = '', this.region = '', this.dbCode = '', this.cfCode = ''});

  /// هر دو منبع (DB-IP و Cloudflare) یک کشور را گفته‌اند.
  bool get sourcesAgree => dbCode.isNotEmpty && dbCode == cfCode;

  String get flag {
    if (code.length != 2) return '🌐';
    final a = code.toUpperCase().codeUnits;
    return String.fromCharCodes([0x1F1E6 + a[0] - 65, 0x1F1E6 + a[1] - 65]);
  }
}

/// اطلاعات کامل آی‌پی کاربر (ترکیب چند سرویس موقعیت‌یاب) برای صفحه‌ی «آی‌پی من».
class IpInfo {
  final String ip, ipv4, ipv6, version;
  final String country, code, continent, region, city, zip;
  final double? lat, lon;
  final String timezone, utcOffset, localTime;
  final String isp, org, asn, asName, hostname;
  final String callingCode, currency, languages;
  final bool? proxy, hosting, mobile;
  final String cfColo, cfWarp, cfHttp, cfTls;
  final bool sourcesAgree;
  const IpInfo({
    this.ip = '',
    this.ipv4 = '',
    this.ipv6 = '',
    this.version = '',
    this.country = '',
    this.code = '',
    this.continent = '',
    this.region = '',
    this.city = '',
    this.zip = '',
    this.lat,
    this.lon,
    this.timezone = '',
    this.utcOffset = '',
    this.localTime = '',
    this.isp = '',
    this.org = '',
    this.asn = '',
    this.asName = '',
    this.hostname = '',
    this.callingCode = '',
    this.currency = '',
    this.languages = '',
    this.proxy,
    this.hosting,
    this.mobile,
    this.cfColo = '',
    this.cfWarp = '',
    this.cfHttp = '',
    this.cfTls = '',
    this.sourcesAgree = false,
  });

  String get flag => flagOf(code);
  Geo toGeo() => Geo(ip, country, code.toUpperCase(), city: city, region: region);
}

String flagOf(String code) {
  if (code.length != 2) return '🌐';
  final a = code.toUpperCase().codeUnits;
  return String.fromCharCodes([0x1F1E6 + a[0] - 65, 0x1F1E6 + a[1] - 65]);
}

class IpQualityReport {
  final String ip;
  final String country;
  final String code;
  final String city;
  final String isp;
  final String org;
  final String asName;
  final String timezone;
  final bool isHosting;
  final bool isProxy;
  final int fraudScore;
  final bool timezoneMatch;
  final String clientTimezone;
  final String note;

  const IpQualityReport({
    required this.ip,
    required this.country,
    required this.code,
    required this.city,
    required this.isp,
    required this.org,
    required this.asName,
    required this.timezone,
    required this.isHosting,
    required this.isProxy,
    required this.fraudScore,
    required this.timezoneMatch,
    required this.clientTimezone,
    required this.note,
  });

  bool get isResidential => !isHosting;
  String get flag => flagOf(code);

  String get riskLabel {
    if (fraudScore <= 25) return 'عالی و کم‌خطر (مناسب ثبت‌نام آمازون و پی‌پال)';
    if (fraudScore <= 70) return 'متوسط (مناسب وب‌گردی، هوش مصنوعی و یوتیوب)';
    return 'ریسک بالا (دیتاسنتری - احتمال نیاز به احراز هویت اضافی)';
  }

  Color get riskColor {
    if (fraudScore <= 25) return const Color(0xFF29E07F);
    if (fraudScore <= 70) return const Color(0xFFFFB86B);
    return const Color(0xFFFF5B5B);
  }
}

// عنوان کانفیگ: نام یا لوکیشن (پرچم + کشور). آیپی/آدرس سرور هرگز نمایش داده نمی‌شود.
String cfgTitle(Map<String, dynamic> c) {
  // کانفیگ عمومی GitHub: نام لوکیشن انگلیسی (یا Public) همان‌طور که نام‌گذاری شده
  if ('${c['id']}'.startsWith('public-')) {
    final nm = '${c['name'] ?? ''}'.trim();
    if (nm.isNotEmpty) return '${flagOf('${c['code'] ?? ''}')} $nm';
  }
  final co = '${c['country'] ?? ''}'.trim();
  if (co.isNotEmpty) return '${flagOf('${c['code'] ?? ''}')} $co';
  return 'NEXORA';
}

class Api {
  static Future<dynamic> _request(String method, String url,
      {Map<String, dynamic>? body, String? proxy, int timeout = 15}) async {
    final c = HttpClient();
    c.connectionTimeout = const Duration(seconds: 10);
    if (proxy != null) c.findProxy = (_) => 'PROXY $proxy';
    try {
      final r = await c.openUrl(method, Uri.parse(url));
      r.headers.set('content-type', 'application/json');
      if (body != null) r.add(utf8.encode(jsonEncode(body)));
      final res = await r.close().timeout(Duration(seconds: timeout));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 400) throw HttpException('${res.statusCode}');
      return text.isEmpty ? null : jsonDecode(text);
    } finally {
      c.close(force: true);
    }
  }

  static int _sbMode = 0;

  static bool _isStatusError(Object e) => e is HttpException && RegExp(r'^\d{3}').hasMatch(e.message);

  static Future<dynamic> _sbOnce(String method, String path, Object? body, int timeout, int mode) async {
    final c = HttpClient();
    c.connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse('$sbUrl/rest/v1/$path');
      if (mode == 1) {
        final ip = await PersonalTunnel.resolve(uri.host);
        if (ip == null) throw const SocketException('dns_failed');
        final port = uri.hasPort ? uri.port : 443;
        c.connectionFactory = (u, ph, pp) => Socket.startConnect(ip, port);
      } else if (mode == 2) {
        c.findProxy = (_) => 'PROXY 127.0.0.1:10809';
      }
      final r = await c.openUrl(method, uri);
      r.headers.set('apikey', sbKey);
      if (sbKey.startsWith('eyJ')) r.headers.set('authorization', 'Bearer $sbKey');
      r.headers.set('content-type', 'application/json');
      r.headers.set('accept', 'application/json');
      if (body != null) r.add(utf8.encode(jsonEncode(body)));
      final res = await r.close().timeout(Duration(seconds: timeout));
      final text = await res.transform(utf8.decoder).join().timeout(Duration(seconds: timeout));
      if (res.statusCode >= 400) throw HttpException('${res.statusCode} $text');
      return text.isEmpty ? null : jsonDecode(text);
    } finally {
      c.close(force: true);
    }
  }

  static Future<dynamic> _sb(String method, String path, {Object? body, int timeout = 15, bool retry = true}) async {
    if (sbKey.isEmpty) throw const HttpException('no key');
    final order = <int>[_sbMode, for (final m in const [0, 1, 2]) if (m != _sbMode) m];
    Object? last;
    for (final m in order) {
      try {
        final r = await _sbOnce(method, path, body, timeout, m);
        _sbMode = m;
        return r;
      } catch (e) {
        if (_isStatusError(e)) rethrow;
        last = e;
      }
    }
    throw last ?? const HttpException('network');
  }

  static Map<String, dynamic> _cfg(Map e) => {
        'id': '${e['id']}',
        'name': '${e['name'] ?? ''}',
        'quotaGb': e['quota_gb'] ?? 0,
        'expires': '${e['expires'] ?? ''}',
        'link': '${e['link'] ?? ''}',
        'protocol': '${e['protocol'] ?? ''}',
        'transport': '${e['transport'] ?? ''}',
        'country': '${e['country'] ?? ''}',
        'code': '${e['code'] ?? ''}',
      };

  static Future<Map<String, dynamic>?> fetchConfig({String? id}) async {
    if (!await sync()) return null;
    final l = Store.configs.value;
    if (l.isEmpty) return null;
    if (id != null && id.isNotEmpty) {
      for (final c in l) {
        if ('${c['id']}' == id) return c;
      }
    }
    return l.first;
  }

  static const String _cols = 'configs?select=id,name,quota_gb,expires,link,protocol,transport,country,code&enabled=eq.true&order=created_at.asc&limit=500';

  // country/code عمداً در امضا نیست: fillGeo آن را روی لیست محلی پر می‌کند و اگر در امضا بود
  // هر ۳ ثانیه لیست ریست و دوباره پر می‌شد (چشمک و ناپدید شدن موقت کانفیگ‌ها)
  static String _sig(List<Map<String, dynamic>> l) => l.map((e) => '${e['id']}|${e['link']}|${e['name']}|${e['quotaGb']}|${e['expires']}').join(',');

  // بعد از افزودن/حذف سرور شخصی: لیست ادمین را بلافاصله و بی‌قید به امضا دوباره زنده از دیتابیس می‌گیرد
  static Future<void> refreshConfigs() async {
    final g = ++_cfgGen;
    try {
      final list = await _fetchServerConfigs(timeout: 10);
      if (g != _cfgGen) return;
      await Store.setConfigs(list);
      if (list.isNotEmpty) unawaited(fillGeo());
    } catch (_) {}
  }

  // فقط زنده از دیتابیس و با کلید anon/publishable که در بیلدر گذاشته شده؛ هیچ فایل/کش محلی خوانده نمی‌شود
  static int _cfgGen = 0;
  static String lastSyncError = '';
  static String _short(Object e) {
    final t = '$e'.replaceFirst('HttpException: ', '');
    return t.length > 120 ? t.substring(0, 120) : t;
  }

  static Future<List<Map<String, dynamic>>> _fetchServerConfigs({int timeout = 15}) async {
    // سه راه به‌ترتیب: ۱) تابع get_public_configs (امن‌ترین؛ از RLS رد می‌شود) ۲) خواندن مستقیم جدول با همه‌ی ستون‌ها
    // ۳) خواندن مستقیم با ستون‌های اصلی. اگر یکی به‌خاطر ستون/دسترسی خراب بود، بعدی جواب می‌دهد و لیست قفل نمی‌شود.
    final tries = <Future<dynamic> Function()>[
      () => _sb('POST', 'rpc/get_public_configs', body: <String, dynamic>{}, timeout: timeout),
      () => _sb('GET', 'configs?select=*&enabled=eq.true&order=created_at.asc&limit=500', timeout: timeout),
      () => _sb('GET', _cols, timeout: timeout),
    ];
    Object? firstErr;
    Object? netErr;
    for (final t in tries) {
      try {
        final r = await t();
        if (r is List) {
          lastSyncError = '';
          lastSyncKind = '';
          return r.map((e) => _cfg(e as Map)).where((e) => !'${e['id']}'.startsWith('default-')).toList();
        }
      } catch (e) {
        firstErr ??= e;
        if (!_isStatusError(e)) netErr ??= e;
      }
    }
    final e = netErr ?? firstErr ?? const HttpException('network');
    lastSyncKind = _isStatusError(e) ? 'db' : 'net';
    lastSyncError = _short(e);
    throw e;
  }

  /// db = سرور جواب داد ولی دسترسی/SQL مشکل دارد؛ net = اصلاً به سرور نرسید
  static String lastSyncKind = '';

  // بررسی بی‌صدا و سریع؛ حذف/تغییر کانفیگ از اپ ادمین بلافاصله روی همه‌ی کاربران اعمال می‌شود
  static bool _polling = false;
  static Future<void> pollConfigs() async {
    if (_polling) return;
    _polling = true;
    final g = ++_cfgGen;
    try {
      final list = await _fetchServerConfigs(timeout: 8);
      unawaited(flushLogs());
      if (g != _cfgGen) return;
      if (_sig(list) == _sig(Store.serverConfigs)) return;
      await Store.setConfigs(list);
      if (list.isNotEmpty) unawaited(fillGeo());
    } catch (_) {
    } finally {
      _polling = false;
    }
  }

  // وضعیت هسته‌ها (فعال/غیرفعال) که ادمین تعیین کرده (RPC get_public_cores با کلید anon؛ پشتیبان: خواندن مستقیم جدول). null = خوانده نشد.
  static Future<List<Map<String, dynamic>>?> fetchCores() async {
    try {
      final r = await _sb('POST', 'rpc/get_public_cores', body: <String, dynamic>{}, timeout: 8);
      if (r is List) return [for (final e in r) (e as Map).cast<String, dynamic>()];
    } catch (_) {}
    try {
      final r = await _sb('GET', 'cores?select=*&order=sort_order.asc', timeout: 8);
      if (r is List) return [for (final e in r) (e as Map).cast<String, dynamic>()];
    } catch (_) {}
    return null;
  }

  // ───────────── استخر کانفیگ GitHub: کاندیدهای تست ─────────────
  static Future<List<Map<String, dynamic>>> poolNext(int limit) async {
    try {
      final r = await _sb('POST', 'rpc/pool_next', body: {'p_device': Store.deviceId, 'p_limit': limit}, timeout: 10);
      if (r is List) return [for (final e in r) (e as Map).cast<String, dynamic>()];
    } catch (_) {}
    return [];
  }

  static Future<void> poolReport(String id, int ms) async {
    try {
      await _sb('POST', 'rpc/pool_report', body: {'p_device': Store.deviceId, 'p_id': id, 'p_ms': ms}, timeout: 10);
    } catch (_) {}
  }

  static Future<List<Map<String, dynamic>>> poolRecheckNext(int limit) async {
    try {
      final r = await _sb('POST', 'rpc/pool_recheck_next', body: {'p_device': Store.deviceId, 'p_limit': limit}, timeout: 10);
      if (r is List) return [for (final e in r) (e as Map).cast<String, dynamic>()];
    } catch (_) {}
    return [];
  }

  static Future<void> poolRecheckReport(String id, int ms) async {
    try {
      await _sb('POST', 'rpc/pool_recheck_report', body: {'p_device': Store.deviceId, 'p_cfg': id, 'p_ms': ms}, timeout: 10);
    } catch (_) {}
  }

  static Future<bool> sync() async {
    unawaited(event({'type': 'hello'})); // کاربر حتی اگر خواندن کانفیگ‌ها شکست خورد ثبت شود
    final g = ++_cfgGen;
    try {
      final list = await _fetchServerConfigs();
      if (g != _cfgGen) return true;
      event({'type': 'hello'});
      await Store.setConfigs(list);
      if (list.isNotEmpty) unawaited(fillGeo());
      unawaited(flushLogs());
      return true;
    } catch (e) {
      if (lastSyncError.isEmpty) lastSyncError = _short(e);
      return false;
    }
  }

  static Future<bool> reach({String? proxy}) async {
    for (final u in ['http://cp.cloudflare.com/generate_204', 'https://www.gstatic.com/generate_204']) {
      try {
        await _request('GET', u, proxy: proxy, timeout: 8);
        return true;
      } catch (_) {}
    }
    return false;
  }

  static Future<List<Map<String, dynamic>>> servers() async {
    await sync();
    return Store.configs.value;
  }

  static final List<Map<String, dynamic>> _pendingEvents = [];
  static bool _flushing = false;
  static String lastEventError = '';

  static int _usageFails = 0;

  /// مصرف لحظه‌ی نشست فعلی (آپلود/دانلود/مدت) + نام و نسخه‌ی اپ؛ هر ۶۰ ثانیه همراه ping
  static Future<void> _sendUsage(Map<String, dynamic> d) async {
    await _sb('POST', 'rpc/report_usage', body: {
      'p_device': Store.deviceId,
      'p_session': '${d['session'] ?? ''}',
      'p_up': (d['up'] as num?)?.toInt() ?? 0,
      'p_down': (d['down'] as num?)?.toInt() ?? 0,
      'p_seconds': (d['seconds'] as num?)?.toInt() ?? 0,
      'p_name': Store.shareName ? Store.userName.value : '',
      'p_version': kAppVersion,
    }, timeout: 12);
  }

  static Future<void> _sendEvent(Map<String, dynamic> d) async {
    // دیتابیس قدیمی (بدون report_usage) هم کار می‌کند: اگر تابع جدید نبود، ping قدیمی فرستاده می‌شود
    if ('${d['type']}' == 'ping' && (_usageFails < 3 || DateTime.now().minute % 10 == 0)) {
      try {
        await _sendUsage(d);
        _usageFails = 0;
        return;
      } catch (_) {
        _usageFails++;
      }
    }
    await _sb('POST', 'rpc/report_event', body: {
      'p_device': Store.deviceId,
      'p_platform': Platform.operatingSystem,
      'p_type': '${d['type'] ?? 'hello'}',
      'p_session': '${d['session'] ?? ''}',
      'p_protocol': '${d['protocol'] ?? ''}',
      'p_transport': '${d['transport'] ?? ''}',
      'p_country': '${d['country'] ?? ''}',
      'p_config': '${d['configId'] ?? ''}',
      'p_up': (d['up'] as num?)?.toInt() ?? 0,
      'p_down': (d['down'] as num?)?.toInt() ?? 0,
      'p_seconds': (d['seconds'] as num?)?.toInt() ?? 0,
    }, timeout: 12);
  }

  static Future<void> _flushPending() async {
    if (_flushing || _pendingEvents.isEmpty) return;
    _flushing = true;
    try {
      while (_pendingEvents.isNotEmpty) {
        await _sendEvent(_pendingEvents.first);
        _pendingEvents.removeAt(0);
      }
    } catch (_) {
    } finally {
      _flushing = false;
    }
  }

  /// ثبت بی‌صدای خطا برای لاگ پنل ادمین (به کاربر هیچ چیزی نشان داده نمی‌شود).
  // لاگ‌هایی که به‌خاطر نبودن اینترنت/سرور فرستاده نشدند نگه داشته می‌شوند و با اولین ارتباط موفق ارسال می‌شوند
  static final List<List<Map<String, dynamic>>> _pendingLogs = [];
  static bool _flushingLogs = false;

  static Future<bool> _sendLog(List<Map<String, dynamic>> tries) async {
    for (var i = 0; i < tries.length; i++) {
      try {
        await _sb('POST', 'rpc/report_error', body: tries[i], timeout: 10);
        return true;
      } catch (e) {
        if (!_isStatusError(e)) return false; // شبکه: بعداً دوباره
      }
    }
    return false;
  }

  static Future<void> flushLogs() async {
    if (_flushingLogs || _pendingLogs.isEmpty) return;
    _flushingLogs = true;
    try {
      while (_pendingLogs.isNotEmpty) {
        if (!await _sendLog(_pendingLogs.first)) break;
        _pendingLogs.removeAt(0);
      }
    } finally {
      _flushingLogs = false;
    }
  }

  static Future<void> logError(String area, String code, {String detail = '', String config = '', String reason = '', String engine = '', String core = '', int ms = 0}) async {
    if (SimEnv.active) return;
    // قالب یکسان و بخش‌بندی‌شده (خلاصه / دستگاه / شبکه / جزئیات / رویدادهای اخیر)؛ اگر خیلی بلند شد، سرِ گزارش (خلاصه) حفظ و ته جزئیات نگه داشته می‌شود
    String d;
    try {
      d = ErrorCenter.compose(area: area, code: code, reason: reason, detail: detail, engine: engine);
    } catch (_) {
      d = detail.trim(); // پیش از آماده شدن تنظیمات برنامه
    }
    // ستون detail در SQL تا ۶۰۰۰ نویسه نگه می‌دارد؛ سرِ گزارش (خلاصه) و ته آن (جزئیات/رویدادها) حفظ می‌شود
    if (d.length > 5900) d = '${d.substring(0, 1000)}\n…\n${d.substring(d.length - 4800)}';
    var c = core.trim();
    if (c.length > 3000) c = c.substring(c.length - 3000);
    final plat = '${Platform.operatingSystem} $kAppVersion';
    final base = <String, dynamic>{
      'p_device': Store.deviceId,
      'p_platform': plat.length > 20 ? plat.substring(0, 20) : plat,
      'p_area': area,
      'p_code': code,
      'p_detail': d,
      'p_config': config.length > 290 ? config.substring(0, 290) : config,
    };
    // نسخه‌ی جدید SQL (beta73) ستون‌های موتور/خروجی هسته/مدت را دارد؛ اگر هنوز اجرا نشده باشد، نسخه‌های ساده‌تر امتحان می‌شود
    final tries = <Map<String, dynamic>>[
      {...base, 'p_reason': reason, 'p_engine': engine, 'p_core': c, 'p_ms': ms},
      {...base, 'p_reason': reason},
      base,
    ];
    if (await _sendLog(tries)) {
      unawaited(flushLogs());
      return;
    }
    if (_pendingLogs.length >= 40) _pendingLogs.removeAt(0);
    _pendingLogs.add(tries);
  }

  static Future<void> event(Map<String, dynamic> d) async {
    if (SimEnv.active) return;
    final t = '${d['type'] ?? 'hello'}';
    for (var i = 0; i < 2; i++) {
      try {
        await _sendEvent(d);
        lastEventError = '';
        unawaited(_flushPending());
        return;
      } catch (e) {
        lastEventError = '$e';
        if (i == 0) await Future.delayed(const Duration(seconds: 2));
      }
    }
    if (t == 'connect' || t == 'disconnect') {
      if (_pendingEvents.length >= 40) _pendingEvents.removeAt(0);
      _pendingEvents.add(Map<String, dynamic>.from(d));
    }
  }

  static Future<bool> saveBackup(String id, String blob) async {
    try {
      final r = await _sb('POST', 'rpc/save_user_backup', body: {'p_id': id, 'p_blob': blob, 'p_device': Store.deviceId}, timeout: 25);
      return r == true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> loadBackup(String id) async {
    final r = await _sb('POST', 'rpc/load_user_backup', body: {'p_id': id}, timeout: 25);
    return r is String ? r : null;
  }

  // تنظیمات عمومی برنامه که از پنل ادمین ذخیره می‌شود (مثلاً github_token برای خواندن ریلیزها)
  static Future<String> appSetting(String key) async {
    try {
      final r = await _sb('POST', 'rpc/get_app_setting', body: {'p_key': key}, timeout: 8);
      return r == null ? '' : '$r'.trim();
    } catch (_) {
      return '';
    }
  }

  // همه‌ی تنظیمات همگام‌شده از اپ ادمین (RPC get_public_settings با کلید anon). null = خوانده نشد (SQL جدید اجرا نشده/اینترنت).
  static Future<Map<String, String>?> publicSettings() async {
    try {
      final r = await _sb('POST', 'rpc/get_public_settings', body: <String, dynamic>{}, timeout: 8);
      final v = r is Map ? r['values'] : null;
      if (v is! Map) return null;
      return {for (final e in v.entries) '${e.key}': '${e.value ?? ''}'};
    } catch (_) {
      return null;
    }
  }

  // اعلان‌های ادمین (جدول messages؛ فقط فعال و منقضی‌نشده‌ها با RLS). null = خوانده نشد.
  static Future<List<Map<String, dynamic>>?> notices() async {
    try {
      final r = await _sb('GET', 'messages?select=*&order=pinned.desc,created_at.desc&limit=60', timeout: 10);
      if (r is! List) return null;
      return [for (final e in r) if (e is Map) Map<String, dynamic>.from(e)];
    } catch (_) {
      return null;
    }
  }

  /// دانلود بایت‌های یک عکس (https) با همان سه روش اتصال برنامه (مستقیم / DNS شخصی / پراکسی محلی)
  static Future<Uint8List?> fetchBytes(String url, {int maxBytes = 8 * 1024 * 1024}) async {
    if (!url.startsWith('https://')) return null;
    for (final mode in const [0, 1, 2]) {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      try {
        final uri = Uri.parse(url);
        if (mode == 1) {
          final ip = await PersonalTunnel.resolve(uri.host);
          if (ip == null) continue;
          c.connectionFactory = (u, ph, pp) => Socket.startConnect(ip, uri.hasPort ? uri.port : 443);
        } else if (mode == 2) {
          c.findProxy = (_) => 'PROXY 127.0.0.1:10809';
        }
        final r = await c.getUrl(uri);
        r.headers.set('user-agent', 'NexoraVPN');
        final res = await r.close().timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) {
          await res.drain<void>();
          continue;
        }
        final b = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(const Duration(seconds: 25))) {
          b.add(chunk);
          if (b.length > maxBytes) throw const FormatException('too_big');
        }
        return b.takeBytes();
      } catch (_) {
      } finally {
        c.close(force: true);
      }
    }
    return null;
  }

  // پینگ معتبر: بین ۱ تا ۱۲۰۰۰ میلی‌ثانیه (Timeout هسته‌ی V2rayNG ۱۲ ثانیه است). صفر یا منفی یعنی Timeout.
  static bool validPing(int ms) => ms >= 1 && ms <= 12000;

  // پینگ واقعی (Relay): یک درخواست HTTP کامل از داخل پراکسی/هسته‌ی کانفیگ؛ نه TCP ساده.
  // زمان کل درخواست تا رسیدن پاسخ generate_204 به میلی‌ثانیه، یا -1 اگر شکست خورد.
  // سریع: پینگ بالای ۳ ثانیه ویلید نیست، پس Timeout فقط ۴ ثانیه است؛ آدرس دوم (پشتیبان) فقط اگر اولی
  // ~۹۰۰ms جواب نداد موازی شروع می‌شود و هر کدام زودتر جواب داد برنده است (به‌جای ۸+۸ ثانیه انتظار پشت‌سرهم).
  static Future<int> delayVia(String proxy, {int timeoutSec = 3}) {
    const urls = ['http://cp.cloudflare.com/generate_204', 'http://www.gstatic.com/generate_204'];
    final done = Completer<int>();
    var failed = 0;
    void start(String u) {
      final sw = Stopwatch()..start();
      _request('GET', u, proxy: proxy, timeout: timeoutSec).then<void>((_) {
        if (!done.isCompleted) done.complete(max(1, sw.elapsedMilliseconds));
      }, onError: (Object _) {
        failed++;
        if (failed >= urls.length && !done.isCompleted) done.complete(-1);
      });
    }

    start(urls[0]);
    Timer(const Duration(milliseconds: 900), () {
      if (!done.isCompleted) start(urls[1]);
    });
    return done.future;
  }

  // تأخیر واقعی اینترنت از داخل تونل (میلی‌ثانیه) یا -1
  static Future<int> reachMs({String? proxy, int timeout = 8}) async {
    for (final u in ['http://cp.cloudflare.com/generate_204', 'https://www.gstatic.com/generate_204']) {
      final sw = Stopwatch()..start();
      try {
        await _request('GET', u, proxy: proxy, timeout: timeout);
        sw.stop();
        return max(1, sw.elapsedMilliseconds);
      } catch (_) {}
    }
    return -1;
  }

  /// «host:port» لینک برای لاگ (بدون وابستگی به نوع لینک)
  static String hostPortOf(String link) {
    try {
      if (link.startsWith('vmess://')) {
        final raw = link.substring(8).split('#').first;
        final m = jsonDecode(utf8.decode(base64.decode(base64.normalize(raw)))) as Map;
        return '${m['add']}:${m['port']}';
      }
      final m = RegExp(r'@(\[[^\]]+\]|[^:/?#@]+):(\d+)').firstMatch(link);
      if (m != null) return '${m.group(1)}:${m.group(2)}';
      final u = Uri.parse(link.split('#').first);
      if (u.host.isNotEmpty) return '${u.host}:${u.port}';
    } catch (_) {}
    return '';
  }

  static String _errShort(Object e) {
    if (e is TimeoutException) return 'timeout';
    if (e is SocketException) return 'socket: ${e.message}';
    if (e is HandshakeException) return 'TLS handshake failed';
    final t = '$e'.replaceAll('\n', ' ');
    return t.length > 70 ? t.substring(0, 70) : t;
  }

  /// دانلود حداکثر [maxBytes] بایت از [url] و برگرداندن تعداد بایت دریافتی (بدون JSON/۲۰۴ فرض کردن).
  static Future<int> _fetchBytes(String url, {String? proxy, int timeout = 8, int maxBytes = 4096}) async {
    final c = HttpClient();
    c.connectionTimeout = Duration(seconds: min(timeout, 8));
    if (proxy != null) c.findProxy = (_) => 'PROXY $proxy';
    try {
      final r = await c.getUrl(Uri.parse(url)).timeout(Duration(seconds: timeout));
      final res = await r.close().timeout(Duration(seconds: timeout));
      if (res.statusCode >= 400) throw HttpException('HTTP ${res.statusCode}');
      var n = 0;
      await for (final chunk in res.timeout(Duration(seconds: timeout))) {
        n += chunk.length;
        if (n >= maxBytes) break;
      }
      return n;
    } finally {
      c.close(force: true);
    }
  }

  /// تست «واقعی بودن» تونل مثل V2rayNG: یک درخواست کوچک (generate_204) از داخل تونل کافی است.
  /// قبلاً دانلود ۸۰KB هم اجباری بود و اگر سرور speed.cloudflare.com/google را نمی‌داد، تونلِ سالم هم «ناموفق» حساب می‌شد.
  static Future<({bool ok, int ms, String code, String detail})> tunnelCheck({String? proxy}) async {
    // همه‌ی آدرس‌ها هم‌زمان؛ اولین جواب موفق برنده است (قبلاً پشت‌سرهم و تا ۲۰ ثانیه)
    final notes = <String>[];
    const urls = [
      'https://www.gstatic.com/generate_204',
      'https://cp.cloudflare.com/generate_204',
      'http://connectivitycheck.gstatic.com/generate_204',
      'https://www.google.com/generate_204',
    ];
    final done = Completer<({bool ok, int ms, String code, String detail})>();
    var left = urls.length;
    for (final u in urls) {
      () async {
        final sw = Stopwatch()..start();
        try {
          await _fetchBytes(u, proxy: proxy, timeout: 4, maxBytes: 1024);
          final ms = max(1, sw.elapsedMilliseconds);
          if (!done.isCompleted) done.complete((ok: true, ms: ms, code: '', detail: '${Uri.parse(u).host}: OK ${ms}ms'));
        } catch (e) {
          notes.add('${Uri.parse(u).host}: ${_errShort(e)}');
        }
        left--;
        if (left == 0 && !done.isCompleted) {
          done.complete((ok: false, ms: -1, code: 'no_internet', detail: 'اینترنت واقعی از تونل عبور نکرد (${notes.join(' | ')})'));
        }
      }();
    }
    return done.future;
  }

  static String hostOf(String link) {
    try {
      if (link.startsWith('vmess://')) {
        final raw = link.substring(8).split('#').first;
        final m = jsonDecode(utf8.decode(base64.decode(base64.normalize(raw)))) as Map;
        return '${m['add']}';
      }
      final m = RegExp(r'@(\[[^\]]+\]|[^:/?#@]+):(\d+)').firstMatch(link);
      return m == null ? '' : m.group(1)!.replaceAll(RegExp(r'[\[\]]'), '');
    } catch (_) {
      return '';
    }
  }

  static bool _filling = false;
  static Future<void> fillGeo() async {
    if (_filling) return;
    _filling = true;
    try {
      final list = Store.configs.value;
      final need = [
        for (final c in list)
          if ('${c['country'] ?? ''}'.isEmpty && !Store.isPublic(c)) c
      ];
      if (need.isEmpty) return;
      final cache = Store.geoCache;
      final hosts = <String>{for (final c in need) hostOf('${c['link']}')}..remove('');
      final todo = hosts.where((h) => !cache.containsKey(h)).take(30).toList();
      for (var i = 0; i < todo.length; i += 5) {
        await Future.wait(todo.sublist(i, min(i + 5, todo.length)).map((h) async {
          try {
            final m = await _request('GET', 'https://ipwho.is/${Uri.encodeComponent(h)}', timeout: 8) as Map;
            if (m['success'] != false && '${m['country'] ?? ''}'.isNotEmpty) {
              cache[h] = ['${m['country']}', '${m['country_code'] ?? ''}'];
            }
          } catch (_) {}
        }));
      }
      await Store.setGeoCache(cache);
      var changed = false;
      final out = <Map<String, dynamic>>[];
      final customChanged = <Map<String, dynamic>>[];
      final gen = _cfgGen;
      for (final c in List<Map<String, dynamic>>.from(Store.configs.value)) {
        final x = Map<String, dynamic>.from(c);
        final g = cache[hostOf('${c['link']}')];
        var ch = false;
        if ('${x['country'] ?? ''}'.isEmpty && g is List && g.length == 2) {
          x['country'] = '${g[0]}';
          x['code'] = '${g[1]}';
          ch = true;
        }
        if (Store.isCustom(c)) {
          if (ch) customChanged.add(x);
        } else if (!Store.isPublic(c)) {
          if (ch) changed = true;
          out.add(x);
        }
      }
      if (changed && gen == _cfgGen) await Store.setConfigs(out);
      for (final x in customChanged) {
        await Store.updateCustom('${x['id']}', x);
      }
    } catch (_) {
    } finally {
      _filling = false;
    }
  }

  static Geo? _parseGeo(int k, Map m) {
    String t(Object? v) => v == null ? '' : '$v'.trim();
    String ip = '', name = '', code = '';
    switch (k) {
      case 0:
        if (m['success'] == false) return null;
        ip = t(m['ip']); name = t(m['country']); code = t(m['country_code']);
        break;
      case 1:
        if (m['error'] == true) return null;
        ip = t(m['ip']); name = t(m['country_name']); code = t(m['country_code']);
        break;
      case 2:
        if (t(m['status']) == 'fail') return null;
        ip = t(m['query']); name = t(m['country']); code = t(m['countryCode']);
        break;
      case 3:
        ip = t(m['ip']); name = t(m['country']); code = t(m['cc']);
        break;
      case 4:
        ip = t(m['ipAddress']); name = t(m['countryName']); code = t(m['countryCode']);
        break;
      case 5:
        if (m['success'] == false) return null;
        ip = t(m['ip']); name = t(m['country']); code = t(m['country_code']);
        break;
      default:
        ip = t(m['ip']); code = t(m['country']);
        if (code.length != 2) return null;
    }
    if (code.length != 2 && name.isEmpty) return null;
    if (code.length != 2) code = '';
    if (name.isEmpty || name.length == 2) name = code.isEmpty ? '' : code.toUpperCase();
    if (name.isEmpty) return null;
    return Geo(ip, name, code.toUpperCase());
  }

  static const List<String> _geoUrls = [
    'https://ipwho.is/',
    'https://ipapi.co/json/',
    'http://ip-api.com/json/?fields=status,country,countryCode,query',
    'https://api.myip.com',
    'https://freeipapi.com/api/json',
    'https://ipwhois.app/json/',
    'https://ipinfo.io/json',
  ];

  static Future<T?> _safe<T>(Future<T?> f) async {
    try {
      return await f;
    } catch (_) {
      return null;
    }
  }

  static Future<String> _getText(String url, {String? proxy, int timeout = 8}) async {
    final c = HttpClient();
    c.connectionTimeout = const Duration(seconds: 8);
    if (proxy != null) c.findProxy = (_) => 'PROXY $proxy';
    try {
      final r = await c.getUrl(Uri.parse(url));
      r.headers.set('cache-control', 'no-cache');
      final res = await r.close().timeout(Duration(seconds: timeout));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 400) throw HttpException('${res.statusCode}');
      return text;
    } finally {
      c.close(force: true);
    }
  }

  /// دریافت متن ساده (برای بررسی آی‌پی IPv4/IPv6 در تونل شخصی)
  static Future<String> fetchText(String url, {String? proxy, int timeout = 6}) => _getText(url, proxy: proxy, timeout: timeout);

  // DB-IP (همان داده‌ای که browserleaks نشان می‌دهد): آی‌پی، کشور، شهر، منطقه
  static Future<Geo?> _dbip(String? proxy, int timeout) async {
    final m = await _request('GET', 'https://api.db-ip.com/v2/free/self', proxy: proxy, timeout: timeout);
    if (m is! Map) return null;
    String t(Object? v) => '${v ?? ''}'.trim();
    final cc = t(m['countryCode']).toUpperCase();
    if (cc.length != 2 || cc == 'ZZ') return null;
    return Geo(t(m['ipAddress']), t(m['countryName']), cc, city: t(m['city']), region: t(m['stateProv']), dbCode: cc);
  }

  // Cloudflare cdn-cgi/trace: خطوط ip= و loc=
  static Future<List<String>?> _cfTrace(String? proxy, int timeout) async {
    final txt = await _getText('https://www.cloudflare.com/cdn-cgi/trace', proxy: proxy, timeout: timeout);
    var ip = '', loc = '';
    for (final line in txt.split('\n')) {
      final l = line.trim();
      if (l.startsWith('ip=')) ip = l.substring(3).trim();
      if (l.startsWith('loc=')) loc = l.substring(4).trim().toUpperCase();
    }
    if (loc.length != 2 || loc == 'XX' || loc == 'T1') return null;
    return [ip, loc];
  }

  // روش اصلی (مثل Blackdey): DB-IP و Cloudflare هم‌زمان؛ اگر هر دو جواب دادند DB-IP برنده است و Cloudflare
  // تأییدکننده/جایگزین. هیچ‌وقت کشور انتخابی کاربر به‌جای کشور واقعی خروجی گذاشته نمی‌شود.
  static Future<Geo?> _exitCheck(String? proxy) async {
    final r = await Future.wait<Object?>([_safe<Geo>(_dbip(proxy, 6)), _safe<List<String>>(_cfTrace(proxy, 6))]);
    final db = r[0] as Geo?;
    final cf = r[1] as List<String>?;
    final dbCc = db?.code ?? '';
    final cfCc = cf == null ? '' : cf[1];
    final cc = dbCc.isNotEmpty ? dbCc : cfCc;
    if (cc.length != 2) return null;
    var ip = db?.ip ?? '';
    if (ip.isEmpty && cf != null) ip = cf[0];
    final name = (db?.country ?? '').isNotEmpty ? db!.country : cc;
    return Geo(ip, name, cc, city: dbCc.isNotEmpty ? db!.city : '', region: dbCc.isNotEmpty ? db!.region : '', dbCode: dbCc, cfCode: cfCc);
  }

  static Future<Geo?> _geoOnce(String? proxy) async {
    final g = await _exitCheck(proxy);
    if (g != null) return g;
    return _geoRace(proxy);
  }

  // پشتیبان: چند سرویس به‌صورت پله‌ای و موازی (هر ۱.۲ ثانیه یک سرویس جدید)؛ اولین پاسخ معتبر برنده است.
  static Future<Geo?> _geoRace(String? proxy) {
    final done = Completer<Geo?>();
    var failed = 0;
    final timers = <Timer>[];
    void start(int k) {
      _request('GET', _geoUrls[k], proxy: proxy, timeout: 7).then<void>((r) {
        final g = r is Map ? _parseGeo(k, r) : null;
        if (g != null) {
          if (!done.isCompleted) done.complete(g);
        } else {
          failed++;
        }
      }, onError: (Object _) {
        failed++;
      }).whenComplete(() {
        if (failed >= _geoUrls.length && !done.isCompleted) done.complete(null);
      });
    }

    for (var k = 0; k < _geoUrls.length; k++) {
      if (k == 0) {
        start(0);
      } else {
        timers.add(Timer(Duration(milliseconds: 1200 * k), () {
          if (!done.isCompleted) start(k);
        }));
      }
    }
    return done.future.timeout(const Duration(seconds: 22), onTimeout: () => null).whenComplete(() {
      for (final t in timers) {
        t.cancel();
      }
    });
  }

  static Future<Geo?> geo({String? proxy, int attempts = 3}) async {
    for (var i = 0; i < attempts; i++) {
      try {
        final g = await _geoOnce(proxy);
        if (g != null) return g;
      } catch (_) {}
      await Future.delayed(Duration(milliseconds: 700 * (i + 1)));
    }
    return null;
  }

  /// اطلاعات کامل آی‌پی فعلی: چند سرویس هم‌زمان پرسیده می‌شود و فیلدهای خالی از سرویس بعدی پر می‌شود.
  /// [proxy] فقط برای دسکتاپ وقتی VPN وصل است (تا آی‌پی خروجی تونل دیده شود).
  static Future<IpInfo?> ipDetails({String? proxy}) async {
    String t(Object? v) => v == null ? '' : '$v'.trim();
    String first(List<String> l) {
      for (final x in l) {
        if (x.isNotEmpty && x != 'null') return x;
      }
      return '';
    }

    Map? asMap(Object? v) => v is Map ? v : null;
    final r = await Future.wait<Object?>([
      _safe<Geo>(_exitCheck(proxy)),
      _safe<dynamic>(_request('GET', 'https://ipwho.is/', proxy: proxy, timeout: 9)),
      _safe<dynamic>(_request(
          'GET',
          'http://ip-api.com/json/?fields=status,message,continent,country,countryCode,regionName,city,zip,lat,lon,timezone,offset,currency,isp,org,as,asname,reverse,mobile,proxy,hosting,query',
          proxy: proxy,
          timeout: 9)),
      _safe<dynamic>(_request('GET', 'https://ipapi.co/json/', proxy: proxy, timeout: 9)),
      _safe<String>(_getText('https://www.cloudflare.com/cdn-cgi/trace', proxy: proxy, timeout: 7)),
      _safe<dynamic>(_request('GET', 'https://api.ipify.org?format=json', proxy: proxy, timeout: 7)),
      _safe<dynamic>(_request('GET', 'https://api6.ipify.org?format=json', proxy: proxy, timeout: 6)),
    ]);
    final geo = r[0] as Geo?;
    final Map w = asMap(r[1]) ?? const {};
    final wOk = w.isNotEmpty && w['success'] != false;
    final Map a = asMap(r[2]) ?? const {};
    final aOk = t(a['status']) == 'success';
    final Map c = asMap(r[3]) ?? const {};
    final cOk = c.isNotEmpty && c['error'] != true;
    final trace = <String, String>{};
    final traceTxt = r[4];
    if (traceTxt is String) {
      for (final line in traceTxt.split('\n')) {
        final i = line.indexOf('=');
        if (i > 0) trace[line.substring(0, i).trim()] = line.substring(i + 1).trim();
      }
    }
    final v4raw = t(asMap(r[5])?['ip']);
    final v6raw = t(asMap(r[6])?['ip']);

    final wConn = wOk ? asMap(w['connection']) : null;
    final wTz = wOk ? asMap(w['timezone']) : null;

    final main = first([
      geo?.ip ?? '',
      wOk ? t(w['ip']) : '',
      aOk ? t(a['query']) : '',
      cOk ? t(c['ip']) : '',
      trace['ip'] ?? '',
      v4raw,
      v6raw,
    ]);
    var code = first([
      geo?.code ?? '',
      wOk ? t(w['country_code']) : '',
      aOk ? t(a['countryCode']) : '',
      cOk ? t(c['country_code']) : '',
      trace['loc'] ?? '',
    ]).toUpperCase();
    if (code.length != 2) code = '';
    if (main.isEmpty && code.isEmpty) return null;

    final ipv4 = v4raw.contains('.') ? v4raw : (main.contains('.') && !main.contains(':') ? main : '');
    final ipv6 = v6raw.contains(':') ? v6raw : (main.contains(':') ? main : '');

    double? num2(Object? v) => v == null ? null : double.tryParse('$v');
    final lat = num2(wOk ? w['latitude'] : null) ?? num2(aOk ? a['lat'] : null) ?? num2(cOk ? c['latitude'] : null);
    final lon = num2(wOk ? w['longitude'] : null) ?? num2(aOk ? a['lon'] : null) ?? num2(cOk ? c['longitude'] : null);

    var utc = first([wTz == null ? '' : t(wTz['utc']), cOk ? t(c['utc_offset']) : '']);
    if (utc.length == 5 && (utc.startsWith('+') || utc.startsWith('-')) && !utc.contains(':')) {
      utc = '${utc.substring(0, 3)}:${utc.substring(3)}';
    }
    if (utc.isEmpty && aOk && a['offset'] is num) {
      final sec = (a['offset'] as num).toInt();
      final sign = sec < 0 ? '-' : '+';
      final h = (sec.abs() ~/ 3600).toString().padLeft(2, '0');
      final m = ((sec.abs() % 3600) ~/ 60).toString().padLeft(2, '0');
      utc = '$sign$h:$m';
    }
    var local = '';
    final ct = wTz == null ? '' : t(wTz['current_time']);
    final mt = RegExp(r'(\d{4}-\d\d-\d\d)T(\d\d:\d\d)').firstMatch(ct);
    if (mt != null) local = '${mt.group(1)}  ${mt.group(2)}';

    var asn = first([wConn == null ? '' : t(wConn['asn']), cOk ? t(c['asn']) : '']);
    if (asn.isEmpty && aOk) {
      final m = RegExp(r'^(AS\d+)').firstMatch(t(a['as']));
      if (m != null) asn = m.group(1)!;
    }
    if (asn.isNotEmpty && !asn.toUpperCase().startsWith('AS')) asn = 'AS$asn';

    final name = first([
      geo?.country ?? '',
      wOk ? t(w['country']) : '',
      aOk ? t(a['country']) : '',
      cOk ? t(c['country_name']) : '',
    ]);

    return IpInfo(
      ip: main,
      ipv4: ipv4,
      ipv6: ipv6,
      version: main.contains(':') ? 'IPv6' : (main.isEmpty ? '' : 'IPv4'),
      country: name,
      code: code,
      continent: first([wOk ? t(w['continent']) : '', aOk ? t(a['continent']) : '']),
      region: first([geo?.region ?? '', wOk ? t(w['region']) : '', aOk ? t(a['regionName']) : '', cOk ? t(c['region']) : '']),
      city: first([geo?.city ?? '', wOk ? t(w['city']) : '', aOk ? t(a['city']) : '', cOk ? t(c['city']) : '']),
      zip: first([wOk ? t(w['postal']) : '', aOk ? t(a['zip']) : '', cOk ? t(c['postal']) : '']),
      lat: lat,
      lon: lon,
      timezone: first([wTz == null ? '' : t(wTz['id']), aOk ? t(a['timezone']) : '', cOk ? t(c['timezone']) : '']),
      utcOffset: utc,
      localTime: local,
      isp: first([wConn == null ? '' : t(wConn['isp']), aOk ? t(a['isp']) : '', cOk ? t(c['org']) : '']),
      org: first([wConn == null ? '' : t(wConn['org']), aOk ? t(a['org']) : '', cOk ? t(c['org']) : '']),
      asn: asn,
      asName: first([aOk ? t(a['asname']) : '', wConn == null ? '' : t(wConn['org'])]),
      hostname: aOk ? t(a['reverse']) : '',
      callingCode: first([wOk ? t(w['calling_code']) : '', cOk ? t(c['country_calling_code']).replaceFirst('+', '') : '']),
      currency: first([aOk ? t(a['currency']) : '', cOk ? t(c['currency']) : '']),
      languages: cOk ? t(c['languages']) : '',
      proxy: aOk && a['proxy'] is bool ? a['proxy'] as bool : null,
      hosting: aOk && a['hosting'] is bool ? a['hosting'] as bool : null,
      mobile: aOk && a['mobile'] is bool ? a['mobile'] as bool : null,
      cfColo: trace['colo'] ?? '',
      cfWarp: trace['warp'] ?? '',
      cfHttp: trace['http'] ?? '',
      cfTls: trace['tls'] ?? '',
      sourcesAgree: geo?.sourcesAgree ?? false,
    );
  }

  /// استعلام نمره ریسک، اصالت آی‌پی (خانگی/دیتاسنتر)، ASN و تطابق منطقه زمانی ویژه آمازون و جمینای
  static Future<IpQualityReport?> inspectQuality({String? proxy}) => inspectIpQuality(proxy: proxy);
  static Future<IpQualityReport?> inspectIpQuality({String? proxy}) async {
    try {
      final r = await _request(
        'GET',
        'http://ip-api.com/json/?fields=status,message,country,countryCode,regionName,city,zip,timezone,isp,org,as,query,proxy,hosting',
        proxy: proxy,
        timeout: 10,
      );
      if (r is Map && '${r['status']}' == 'success') {
        final ip = '${r['query'] ?? ''}';
        final country = '${r['country'] ?? ''}';
        final code = '${r['countryCode'] ?? ''}'.toUpperCase();
        final city = '${r['city'] ?? ''}';
        final isp = '${r['isp'] ?? ''}';
        final org = '${r['org'] ?? ''}';
        final asName = '${r['as'] ?? ''}';
        final tz = '${r['timezone'] ?? ''}';
        final isHosting = r['hosting'] == true;
        final isProxy = r['proxy'] == true;

        var score = 10;
        if (isHosting) score += 60;
        if (isProxy) score += 15;
        final checkText = '$isp $org $asName'.toLowerCase();
        if (checkText.contains('amazon') ||
            checkText.contains('aws') ||
            checkText.contains('hetzner') ||
            checkText.contains('digitalocean') ||
            checkText.contains('ovh') ||
            checkText.contains('contabo') ||
            checkText.contains('linode') ||
            checkText.contains('vultr') ||
            checkText.contains('google') ||
            checkText.contains('azure') ||
            checkText.contains('m247')) {
          score += 15;
        }
        score = score.clamp(0, 100);

        final clientOffset = DateTime.now().timeZoneOffset;
        final clientSign = clientOffset.isNegative ? '-' : '+';
        final clientHours = clientOffset.inHours.abs().toString().padLeft(2, '0');
        final clientMins = (clientOffset.inMinutes.abs() % 60).toString().padLeft(2, '0');
        final clientTzStr = 'UTC$clientSign$clientHours:$clientMins';

        var match = true;
        if (clientOffset.inHours == 3 && (clientOffset.inMinutes % 60) == 30 && code != 'IR') {
          match = false;
        }

        String note = '';
        if (isHosting) {
          note = 'این آی‌پی از نوع دیتاسنتر است. برای وب‌گردی عالی است؛ اما در ثبت‌نام بدون کارت آمازون ممکن است تأیید اضافی بخواهد.';
        } else {
          note = 'این آی‌پی از نوع خانگی (Residential) است؛ کاملاً کم‌خطر و مناسب برای آمازون، پی‌پال و جمینای.';
        }
        if (!match) {
          note += '\n⚠️ دقت: ساعت سیستم شما با موقعیت سرور همگام نیست. برای ثبت‌نام آمازون، ساعت ویندوز را روی ساعت سرور تنظیم کنید.';
        }

        return IpQualityReport(
          ip: ip,
          country: country,
          code: code,
          city: city,
          isp: isp,
          org: org,
          asName: asName,
          timezone: tz,
          isHosting: isHosting,
          isProxy: isProxy,
          fraudScore: score,
          timezoneMatch: match,
          clientTimezone: clientTzStr,
          note: note,
        );
      }
    } catch (_) {}

    try {
      final m = await _request('GET', 'https://ipwho.is/', proxy: proxy, timeout: 8);
      if (m is Map && m['success'] == true) {
        final ip = '${m['ip'] ?? ''}';
        final country = '${m['country'] ?? ''}';
        final code = '${m['country_code'] ?? ''}'.toUpperCase();
        final city = '${m['city'] ?? ''}';
        final conn = (m['connection'] as Map?) ?? {};
        final isp = '${conn['isp'] ?? ''}';
        final org = '${conn['org'] ?? ''}';
        final asName = 'AS${conn['asn'] ?? ''} ${conn['org'] ?? ''}';
        final tzMap = (m['timezone'] as Map?) ?? {};
        final tz = '${tzMap['id'] ?? ''}';

        final checkText = '$isp $org $asName'.toLowerCase();
        final isHosting = checkText.contains('amazon') ||
            checkText.contains('aws') ||
            checkText.contains('hetzner') ||
            checkText.contains('digitalocean') ||
            checkText.contains('ovh') ||
            checkText.contains('contabo') ||
            checkText.contains('linode') ||
            checkText.contains('vultr') ||
            checkText.contains('google') ||
            checkText.contains('hosting') ||
            checkText.contains('datacenter');

        final score = isHosting ? 75 : 15;
        final clientOffset = DateTime.now().timeZoneOffset;
        final clientSign = clientOffset.isNegative ? '-' : '+';
        final clientHours = clientOffset.inHours.abs().toString().padLeft(2, '0');
        final clientMins = (clientOffset.inMinutes.abs() % 60).toString().padLeft(2, '0');
        final clientTzStr = 'UTC$clientSign$clientHours:$clientMins';

        var match = true;
        if (clientOffset.inHours == 3 && (clientOffset.inMinutes % 60) == 30 && code != 'IR') {
          match = false;
        }

        var note = isHosting
            ? 'نوع آی‌پی: هاستینگ دیتاسنتر. برای کارهای معمولی مناسب است.'
            : 'نوع آی‌پی: مسکونی / خانگی. نمره ریسک عالی.';

        if (!match) {
          note += '\n⚠️ عدم تطابق ساعت: ساعت سیستم شما با موقعیت سرور ($country) هماهنگ نیست. برای ثبت‌نام آمازون و پی‌پال، دکمه «تنظیم خودکار ساعت» را بزنید.';
        } else {
          note += '\n✅ تطابق کامل ساعت و لوکیشن: ساعت ویندوز با موقعیت سرور کاملاً هماهنگ است (آماده برای ثبت‌نام آمازون و سرویس‌های خارجی بدون ریسک تقلب).';
        }

        return IpQualityReport(
          ip: ip,
          country: country,
          code: code,
          city: city,
          isp: isp,
          org: org,
          asName: asName,
          timezone: tz,
          isHosting: isHosting,
          isProxy: false,
          fraudScore: score,
          timezoneMatch: match,
          clientTimezone: clientTzStr,
          note: note,
        );
      }
    } catch (_) {}

    return null;
  }

  static String? _savedOriginalWindowsTz;
  static bool get isTimezoneOverridden => _savedOriginalWindowsTz != null;

  /// همگام‌سازی خودکار منطقه زمانی ویندوز با موقعیت سرور متصل‌شده
  static Future<bool> syncWindowsTimezone(String countryCode, {String? timezone}) async {
    if (!Platform.isWindows) return false;
    try {
      if (_savedOriginalWindowsTz == null) {
        final r = await Process.run('tzutil', ['/g']);
        final cur = r.stdout.toString().trim();
        if (cur.isNotEmpty && !cur.toLowerCase().contains('error')) {
          _savedOriginalWindowsTz = cur;
        }
      }

      final targetTz = _mapToWindowsTz(countryCode, timezone);
      if (targetTz.isEmpty) return false;

      var res = await Process.run('tzutil', ['/s', targetTz]);
      if (res.exitCode != 0) {
        res = await Process.run('powershell', ['-Command', "Set-TimeZone -Id '$targetTz'"]);
      }
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// بازگرداندن منطقه زمانی اصلی ویندوز (تهران) در هنگام قطع اتصال
  static Future<void> restoreWindowsTimezone() async {
    if (!Platform.isWindows) return;
    final orig = _savedOriginalWindowsTz;
    if (orig == null || orig.isEmpty) return;
    try {
      var res = await Process.run('tzutil', ['/s', orig]);
      if (res.exitCode != 0) {
        await Process.run('powershell', ['-Command', "Set-TimeZone -Id '$orig'"]);
      }
    } catch (_) {} finally {
      _savedOriginalWindowsTz = null;
    }
  }

  static String _mapToWindowsTz(String countryCode, String? timezone) {
    if (timezone != null && timezone.isNotEmpty) {
      final tzLower = timezone.toLowerCase();
      if (tzLower.contains('amsterdam') || tzLower.contains('berlin') || tzLower.contains('vienna') || tzLower.contains('stockholm') || tzLower.contains('rome')) {
        return 'W. Europe Standard Time';
      }
      if (tzLower.contains('paris') || tzLower.contains('madrid') || tzLower.contains('brussels')) {
        return 'Romance Standard Time';
      }
      if (tzLower.contains('london') || tzLower.contains('dublin') || tzLower.contains('lisbon')) {
        return 'GMT Standard Time';
      }
      if (tzLower.contains('new_york') || tzLower.contains('detroit') || tzLower.contains('toronto') || tzLower.contains('montreal')) {
        return 'Eastern Standard Time';
      }
      if (tzLower.contains('chicago') || tzLower.contains('dallas') || tzLower.contains('houston') || tzLower.contains('winnipeg')) {
        return 'Central Standard Time';
      }
      if (tzLower.contains('denver') || tzLower.contains('phoenix') || tzLower.contains('salt_lake')) {
        return 'Mountain Standard Time';
      }
      if (tzLower.contains('los_angeles') || tzLower.contains('seattle') || tzLower.contains('vancouver') || tzLower.contains('san_francisco')) {
        return 'Pacific Standard Time';
      }
      if (tzLower.contains('tokyo')) return 'Tokyo Standard Time';
      if (tzLower.contains('seoul')) return 'Korea Standard Time';
      if (tzLower.contains('singapore')) return 'Singapore Standard Time';
      if (tzLower.contains('dubai')) return 'Arabian Standard Time';
      if (tzLower.contains('sydney') || tzLower.contains('melbourne')) return 'AUS Eastern Standard Time';
    }

    final code = countryCode.toUpperCase().trim();
    if (code.startsWith('US') || code.contains('USA') || code.contains('UNITED STATES')) {
      return 'Eastern Standard Time';
    }
    if (code.startsWith('CA') || code.contains('CANADA')) {
      return 'Eastern Standard Time';
    }
    if (code.startsWith('NL') || code.contains('NETHERLANDS') ||
        code.startsWith('DE') || code.contains('GERMANY') ||
        code.startsWith('IT') || code.startsWith('AT') ||
        code.startsWith('CH') || code.startsWith('SE') ||
        code.startsWith('NO') || code.startsWith('DK')) {
      return 'W. Europe Standard Time';
    }
    if (code.startsWith('GB') || code.startsWith('UK') || code.startsWith('IE') || code.contains('UNITED KINGDOM')) {
      return 'GMT Standard Time';
    }
    if (code.startsWith('FR') || code.startsWith('ES') || code.startsWith('BE')) {
      return 'Romance Standard Time';
    }
    if (code.startsWith('TR') || code.contains('TURKEY')) {
      return 'Turkey Standard Time';
    }
    if (code.startsWith('AE') || code.contains('EMIRATES') || code.contains('DUBAI')) {
      return 'Arabian Standard Time';
    }
    if (code.startsWith('JP') || code.contains('JAPAN')) {
      return 'Tokyo Standard Time';
    }
    if (code.startsWith('SG') || code.contains('SINGAPORE')) {
      return 'Singapore Standard Time';
    }
    if (code.startsWith('AU') || code.contains('AUSTRALIA')) {
      return 'AUS Eastern Standard Time';
    }
    return 'Eastern Standard Time';
  }
}
