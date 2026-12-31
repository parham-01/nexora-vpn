import 'dart:async';
import 'sim_env.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';

import 'api.dart';
import 'store.dart';
import 'remote_settings.dart';
import 'personal_tunnel.dart';

/// مخزن اصلی پروژه که ریلیزها در آن منتشر می‌شود: https://github.com/parham-01/nexora-vpn (بخش Releases)
/// آخرین نسخه از https://api.github.com/repos/parham-01/nexora-vpn/releases/latest خوانده می‌شود.
const String kDefaultUpdateRepo = String.fromEnvironment('UPDATE_REPO', defaultValue: 'parham-01/nexora-vpn');

/// مخزن به‌روزرسانی؛ ادمین می‌تواند از «همگام‌سازی تنظیمات» عوضش کند (کلید update_repo)
String get kUpdateRepo {
  final r = RemoteSettings.str('update_repo');
  return RegExp(r'^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$').hasMatch(r) ? r : kDefaultUpdateRepo;
}

/// نسخه‌ی برنامه که ورک‌فلو هنگام بیلد می‌گذارد (مثلاً 1.0.42). روی اندروید نسخه‌ی واقعی نصب‌شده خوانده می‌شود.
const String kAppVersion = String.fromEnvironment('APP_VERSION');

class AppInfo {
  AppInfo(this.versionName, this.versionCode, this.abi);
  final String versionName;
  final int versionCode;
  final String abi;
}

class ReleaseAsset {
  ReleaseAsset(this.name, this.url, this.size, [this.apiUrl = '', this.plat = '', this.arch = '', this.installer = false]);
  final String name;
  final String url; // browser_download_url
  final int size;
  final String apiUrl; // برای ریپوی خصوصی (با توکن)

  /// برچسب‌هایی که اپ ادمین (صفحه‌ی «آپدیت») بعد از تشخیص خودکار گذاشته؛ خالی = تشخیص با نام فایل
  final String plat; // android | windows | macos | linux
  final String arch; // x64 | arm64 | x86 | arm32 | universal
  final bool installer;

  /// ریپوی خصوصی با آدرس API دانلود می‌شود؛ عمومی با آدرس مرورگر.
  String get downloadUrl => url;
}

class ReleaseInfo {
  ReleaseInfo(this.tag, this.name, this.notes, this.assets);
  final String tag;
  final String name;
  final String notes;
  final List<ReleaseAsset> assets;

  /// نسخه‌ی تمیز (بدون v)
  String get version {
    final m = RegExp(r'\d+(?:\.\d+)+').firstMatch(tag) ?? RegExp(r'\d+(?:\.\d+)+').firstMatch(name);
    return m != null ? m.group(0)! : tag.replaceFirst(RegExp(r'^[vV]'), '');
  }

  /// دارایی مناسب همین دستگاه (APK / نصب‌کننده‌ی ویندوز / dmg / tar.gz لینوکس)؛ نسخه‌ی ادمین هرگز انتخاب نمی‌شود.
  ReleaseAsset? assetFor(String abi) {
    // فهرست برچسب‌دار (منتشرشده از اپ ادمین): دقیقاً بر اساس سیستم‌عامل و معماری، بدون حدس از روی نام
    final tagged = assets.where((a) => a.plat.isNotEmpty).toList();
    if (tagged.isNotEmpty) return Updater.taggedFor(tagged, abi);

    final all = assets.where((a) => !a.name.toLowerCase().contains('admin')).toList();
    ReleaseAsset? first(bool Function(String n) test) {
      for (final a in all) {
        if (test(a.name.toLowerCase())) return a;
      }
      return null;
    }

    if (Platform.isAndroid) {
      final apks = all.where((a) => a.name.toLowerCase().endsWith('.apk')).toList();
      if (apks.isEmpty) return null;
      ReleaseAsset? byPart(String part) {
        for (final a in apks) {
          if (a.name.toLowerCase().contains(part)) return a;
        }
        return null;
      }

      if (abi.startsWith('arm64')) return byPart('arm64-v8a') ?? byPart('universal') ?? apks.first;
      if (abi.startsWith('armeabi') || abi.startsWith('arm')) return byPart('armeabi-v7a') ?? byPart('universal') ?? apks.first;
      if (abi.startsWith('x86_64')) return byPart('x86_64') ?? byPart('universal') ?? apks.first;
      return byPart('universal') ?? apks.first;
    }
    if (Platform.isWindows) {
      return first((n) => n.contains('windows') && n.contains('setup') && n.endsWith('.exe')) ??
          first((n) => n.contains('windows') && n.endsWith('.zip'));
    }
    if (Platform.isMacOS) {
      return first((n) => n.contains('macos') && n.endsWith('.dmg')) ?? first((n) => n.contains('macos') && n.endsWith('.tar.gz'));
    }
    if (Platform.isLinux) {
      final arm = abi.contains('aarch64') || abi.contains('arm64');
      return first((n) => n.contains('linux') && n.contains(arm ? 'arm64' : 'amd64') && n.endsWith('.tar.gz'));
    }
    return null;
  }
}

class UpdateStatus {
  UpdateStatus(this.state, this.received, this.total, this.version, this.error);
  final String state; // idle | downloading | done | error
  final int received;
  final int total;
  final String version;
  final String error;

  int get percent => total > 0 ? ((received * 100) ~/ total).clamp(0, 100) : 0;

  factory UpdateStatus.fromMap(Map<Object?, Object?> m) => UpdateStatus(
        '${m['state'] ?? 'idle'}',
        (m['received'] as num?)?.toInt() ?? 0,
        (m['total'] as num?)?.toInt() ?? 0,
        '${m['version'] ?? ''}',
        '${m['error'] ?? ''}',
      );
}

class Updater {
  static const MethodChannel _ch = MethodChannel('nexora/update');

  /// اندروید: دانلود پس‌زمینه و نصب درجا. ویندوز/مک/لینوکس: دانلود داخل برنامه و اجرای نصب‌کننده.
  static bool get supported => Platform.isAndroid || Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  // ------------------------------------------------------------ توکن GitHub
  static String get token => Store.getStr('gh_token').trim();

  /// توکنی که از اپ ادمین ذخیره شده را بی‌صدا می‌گیرد (برای ریپوی خصوصی و جلوگیری از Rate Limit).
  static Future<void> syncToken() async {
    await Store.setStr('gh_token', '');
  }

  // ------------------------------------------------------------ نسخه‌ی نصب‌شده
  static String _arch() {
    try {
      if (Platform.isWindows) return Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '';
      return (Process.runSync('uname', ['-m']).stdout as String).trim();
    } catch (_) {
      return '';
    }
  }

  static Future<AppInfo> appInfo() async {
    if (Platform.isAndroid) {
      try {
        final m = await _ch.invokeMapMethod<String, Object?>('appInfo') ?? const {};
        final v = '${m['versionName'] ?? ''}';
        return AppInfo(v.isEmpty ? (kAppVersion.isEmpty ? '0.0.0' : kAppVersion) : v, (m['versionCode'] as num?)?.toInt() ?? 0, '${m['abi'] ?? ''}');
      } catch (_) {
        return AppInfo(kAppVersion.isEmpty ? '0.0.0' : kAppVersion, 0, '');
      }
    }
    return AppInfo(kAppVersion.isEmpty ? '0.0.0' : kAppVersion, 0, _arch().toLowerCase());
  }

  // ------------------------------------------------------------ خواندن ریلیزها از GitHub
  static Future<dynamic> _getJson(String url, {bool withToken = true}) async {
    Object? last;
    for (final mode in const [0, 1, 2]) {
      try {
        return await _getJsonOnce(url, withToken, mode);
      } on FormatException {
        rethrow;
      } catch (e) {
        if (e is HttpException && RegExp(r'^HTTP \d{3}').hasMatch(e.message)) rethrow;
        last = e;
      }
    }
    throw last ?? const HttpException('network');
  }

  static Future<dynamic> _getJsonOnce(String url, bool withToken, int mode) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final uri0 = Uri.parse(url);
      if (mode == 1) {
        final ip = await PersonalTunnel.resolve(uri0.host);
        if (ip == null) throw const SocketException('dns_failed');
        client.connectionFactory = (u, ph, pp) => Socket.startConnect(ip, 443);
      } else if (mode == 2) {
        client.findProxy = (_) => 'PROXY 127.0.0.1:10809';
      }
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('X-GitHub-Api-Version', '2022-11-28');
      req.headers.set('User-Agent', 'NexoraVPN-Updater');
      final t = withToken ? token : '';
      if (t.isNotEmpty) req.headers.set('Authorization', 'Bearer $t');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
      if (res.statusCode == 404) throw FormatException(t.isEmpty ? 'release_not_found' : 'release_not_found_token');
      if (res.statusCode == 401) throw const FormatException('bad_token');
      if (res.statusCode == 403 || res.statusCode == 429) {
        throw FormatException(body.toLowerCase().contains('rate limit') ? 'rate_limited' : 'forbidden');
      }
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      return jsonDecode(body);
    } finally {
      client.close(force: true);
    }
  }

  static Future<dynamic> _fetch(String url) async {
    try {
      return await _getJson(url, withToken: false);
    } on FormatException catch (e) {
      final m = e.message;
      if (token.isNotEmpty && (m == 'rate_limited' || m == 'forbidden' || m == 'release_not_found')) {
        return await _getJson(url, withToken: true);
      }
      rethrow;
    }
  }

  static ReleaseInfo _parse(Map<String, dynamic> j) => ReleaseInfo(
        '${j['tag_name'] ?? ''}',
        '${j['name'] ?? ''}',
        '${j['body'] ?? ''}',
        [
          for (final a in (j['assets'] as List? ?? const []))
            if (a is Map) ReleaseAsset('${a['name']}', '${a['browser_download_url']}', (a['size'] as num?)?.toInt() ?? 0, '${a['url'] ?? ''}'),
        ],
      );

  /// جدیدترین ریلیزی که برای همین سیستم‌عامل فایل نصب دارد (draft/pre-release نادیده گرفته می‌شود).
  /// اگر مثلاً فقط نسخه‌ی ویندوز منتشر شده باشد، کاربر اندروید پیام کاذب نمی‌گیرد.
  static Future<ReleaseInfo> latest({String abi = ''}) async {
    // ۱) آپدیتی که ادمین دستی منتشر کرده (اگر فایل مناسب همین سیستم را دارد)
    final manual = _fromManifest();
    final m = manual != null && manual.assetFor(abi) != null ? manual : null;
    try {
      final g = await _githubLatest(abi);
      if (m == null || (g.assetFor(abi) != null && isNewer(g.version, m.version))) return g;
      return m;
    } catch (_) {
      if (m != null) return m;
      rethrow;
    }
  }

  static Future<ReleaseInfo> _githubLatest(String abi) async {
    // ۲) آخرین ریلیز مخزن GitHub
    try {
      final one = await _fetch('https://api.github.com/repos/$kUpdateRepo/releases/latest');
      if (one is Map<String, dynamic> && one['draft'] != true && one['prerelease'] != true) {
        final r = _parse(one);
        if (r.assetFor(abi) != null) return r;
      }
    } catch (_) {}
    final dynamic list = await _fetch('https://api.github.com/repos/$kUpdateRepo/releases?per_page=20');
    if (list is! List || list.isEmpty) throw const FormatException('release_not_found');
    ReleaseInfo? newest;
    for (final e in list) {
      if (e is! Map<String, dynamic>) continue;
      if (e['draft'] == true || e['prerelease'] == true) continue;
      final r = _parse(e);
      newest ??= r;
      if (r.assetFor(abi) != null) {
        // بین ریلیزهای دارای فایل، بالاترین نسخه
        if (_best == null || isNewer(r.version, _best!.version)) _best = r;
      }
    }
    final pick = _best ?? newest;
    _best = null;
    if (pick == null) throw const FormatException('release_not_found');
    return pick;
  }

  static ReleaseInfo? _best;

  // ------------------------------------------------------------ آپدیت دستی از اپ ادمین (کلید update_manifest)
  static String _archKey(String abi) {
    final s = abi.toLowerCase();
    if (s.contains('arm64') || s.contains('aarch64')) return 'arm64';
    if (s.startsWith('arm')) return 'arm32';
    if (s.contains('x86_64') || s.contains('amd64') || s.contains('x64')) return 'x64';
    if (s == 'x86' || s.contains('i386') || s.contains('i686')) return 'x86';
    return 'x64';
  }

  static int _rank(String plat, String name) {
    final n = name.toLowerCase();
    if (plat == 'windows') return n.endsWith('.exe') ? 0 : (n.endsWith('.msi') ? 1 : 2);
    if (plat == 'macos') return n.endsWith('.dmg') ? 0 : (n.endsWith('.pkg') ? 1 : 2);
    if (plat == 'linux') return (n.endsWith('.tar.gz') || n.endsWith('.tgz')) ? 0 : (n.endsWith('.appimage') ? 1 : 2);
    return 0;
  }

  /// از بین فایل‌های برچسب‌دار، مناسب‌ترین برای همین دستگاه (سیستم‌عامل + معماری)
  static ReleaseAsset? taggedFor(List<ReleaseAsset> tagged, String abi) {
    final plat = Platform.isAndroid ? 'android' : (Platform.isWindows ? 'windows' : (Platform.isMacOS ? 'macos' : (Platform.isLinux ? 'linux' : '')));
    if (plat.isEmpty) return null;
    final mine = tagged.where((e) => e.plat == plat && !e.name.toLowerCase().contains('admin')).toList();
    if (mine.isEmpty) return null;
    final a = _archKey(abi);
    final order = <String>[
      if (plat == 'android' && abi.isEmpty) 'universal',
      a,
      'universal',
      if (a == 'arm64' && (plat == 'windows' || plat == 'macos')) 'x64', // ARM64 ویندوز/مک نسخه‌ی x64 را هم اجرا می‌کند
    ];
    for (final want in order) {
      final c = mine.where((e) => e.arch == want).toList();
      if (c.isEmpty) continue;
      c.sort((x, y) => _rank(plat, x.name).compareTo(_rank(plat, y.name)));
      return c.first;
    }
    return plat == 'android' ? mine.first : null;
  }

  static ReleaseInfo? _fromManifest() {
    final raw = RemoteSettings.str('update_manifest');
    if (raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      final list = <ReleaseAsset>[];
      for (final e in (j['assets'] as List? ?? const [])) {
        if (e is! Map) continue;
        final u = '${e['u'] ?? ''}';
        if (!u.startsWith('https://')) continue;
        list.add(ReleaseAsset('${e['n'] ?? ''}', u, (e['s'] as num?)?.toInt() ?? 0, '', '${e['p'] ?? ''}', '${e['a'] ?? ''}', e['i'] == 1));
      }
      if (list.isEmpty) return null;
      final ver = '${j['version'] ?? ''}';
      return ReleaseInfo('${j['tag'] ?? 'v$ver'}', 'NEXORA $ver', '${j['notes'] ?? ''}', list);
    } catch (_) {
      return null;
    }
  }

  static List<int> _nums(String v) {
    final m = RegExp(r'\d+(?:\.\d+)+').firstMatch(v);
    if (m == null) return const [];
    return m.group(0)!.split('.').map((e) => int.parse(e)).toList();
  }

  /// آیا تگ ریلیز از نسخه‌ی نصب‌شده جدیدتر است؟ (مقایسه‌ی عددی x.y.z)
  static bool isNewer(String tag, String current) {
    final a = _nums(tag), b = _nums(current);
    if (a.isEmpty || b.isEmpty) return false;
    final n = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  /// بررسی بی‌صدا هنگام باز شدن برنامه: اگر نسخه‌ی جدیدتری برای همین سیستم هست، برگردانده می‌شود.
  static Future<ReleaseInfo?> checkQuiet() async {
    if (SimEnv.active) return null;
    try {
      if (!supported) return null;
      await syncToken();
      final info = await appInfo();
      final r = await latest(abi: info.abi);
      if (r.assetFor(info.abi) == null) {
        available.value = null;
        return null;
      }
      final res = isNewer(r.version, info.versionName) ? r : null;
      available.value = res; // بخش «اعلان‌ها» همین را نشان می‌دهد
      checkedAt = DateTime.now();
      return res;
    } catch (_) {
      return null; // خطای شبکه: نتیجه‌ی قبلی (اگر بود) می‌ماند
    }
  }

  /// آخرین نسخه‌ی جدیدتری که پیدا شده (null = آپدیتی نیست یا هنوز چک نشده). اعلان‌ها و نشان قرمز زنگ از این می‌خوانند.
  static final ValueNotifier<ReleaseInfo?> available = ValueNotifier<ReleaseInfo?>(null);
  static DateTime checkedAt = DateTime.fromMillisecondsSinceEpoch(0);

  // ------------------------------------------------------------ دانلود / نصب
  static Future<void> start(ReleaseInfo release, ReleaseAsset asset) {
    if (Platform.isAndroid) {
      return _ch.invokeMethod<void>('start', {'url': asset.downloadUrl, 'version': release.version, 'token': ''});
    }
    return _desktopStart(release, asset);
  }

  static Future<UpdateStatus> status() async {
    if (Platform.isAndroid) return UpdateStatus.fromMap(await _ch.invokeMapMethod<Object?, Object?>('status') ?? const {});
    return UpdateStatus(_dState, _dReceived, _dTotal, _dVersion, _dError);
  }

  static Future<void> cancel() async {
    if (Platform.isAndroid) return _ch.invokeMethod<void>('cancel');
    _dCancel = true;
  }

  static Future<void> clear() async {
    if (Platform.isAndroid) return _ch.invokeMethod<void>('clear');
    _dState = 'idle';
    _dReceived = 0;
    _dTotal = 0;
    _dError = '';
    _dCancel = false;
    final f = _dFile;
    _dFile = null;
    try {
      if (f != null && f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// 'ok' | 'need_permission' | 'no_file'
  static Future<String> install() async {
    if (Platform.isAndroid) return (await _ch.invokeMethod<String>('install')) ?? 'no_file';
    final f = _dFile;
    if (f == null || !f.existsSync()) return 'no_file';
    try {
      if (Platform.isWindows) {
        if (f.path.toLowerCase().endsWith('.exe')) {
          // نصب بی‌صدا روی نسخه‌ی قبلی؛ داده‌های کاربر در AppData می‌ماند و برنامه بعد از نصب دوباره باز می‌شود
          await Process.start(f.path, ['/SILENT', '/NORESTART', '/CLOSEAPPLICATIONS', '/RESTARTAPPLICATIONS'], mode: ProcessStartMode.detached);
          await Future<void>.delayed(const Duration(milliseconds: 600));
          exit(0);
        }
        await Process.start('explorer.exe', ['/select,', f.path], mode: ProcessStartMode.detached);
      } else if (Platform.isMacOS) {
        await Process.start('open', [f.path], mode: ProcessStartMode.detached);
      } else {
        await Process.start('xdg-open', [f.parent.path], mode: ProcessStartMode.detached);
      }
      return 'ok';
    } catch (_) {
      return 'no_file';
    }
  }

  // ---- دانلود دسکتاپ (داخل خود برنامه) ----
  static String _dState = 'idle';
  static int _dReceived = 0, _dTotal = 0;
  static String _dVersion = '', _dError = '';
  static bool _dCancel = false;
  static File? _dFile;

  static Future<void> _desktopStart(ReleaseInfo release, ReleaseAsset asset) async {
    if (_dState == 'downloading') return;
    _dState = 'downloading';
    _dReceived = 0;
    _dTotal = asset.size;
    _dVersion = release.version;
    _dError = '';
    _dCancel = false;
    unawaited(_desktopDownload(asset));
  }

  static Future<void> _desktopDownload(ReleaseAsset asset) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    IOSink? sink;
    File? part;
    try {
      final dir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}nexora-update')..createSync(recursive: true);
      for (final e in dir.listSync()) {
        try {
          e.deleteSync(recursive: true);
        } catch (_) {}
      }
      final target = File('${dir.path}${Platform.pathSeparator}${asset.name}');
      part = File('${target.path}.part');

      var url = asset.downloadUrl;
      final auth = token.isNotEmpty && url.startsWith('https://api.github.com/');
      HttpClientResponse? res;
      for (var hop = 0; hop < 6; hop++) {
        final req = await client.getUrl(Uri.parse(url));
        req.followRedirects = false;
        req.headers.set('User-Agent', 'NexoraVPN-Updater');
        if (auth && hop == 0) {
          req.headers.set('Authorization', 'Bearer $token');
          req.headers.set('Accept', 'application/octet-stream');
        }
        res = await req.close();
        if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.value('location') != null) {
          url = Uri.parse(url).resolve(res.headers.value('location')!).toString();
          await res.drain<void>();
          continue;
        }
        break;
      }
      if (res == null || res.statusCode != 200) throw HttpException('HTTP ${res?.statusCode}');
      if (res.contentLength > 0) _dTotal = res.contentLength;
      sink = part.openWrite();
      await for (final chunk in res) {
        if (_dCancel) throw const FormatException('cancelled');
        sink.add(chunk);
        _dReceived += chunk.length;
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (target.existsSync()) target.deleteSync();
      part.renameSync(target.path);
      _dFile = target;
      _dState = 'done';
    } catch (e) {
      try {
        await sink?.close();
        part?.deleteSync();
      } catch (_) {}
      if ('$e'.contains('cancelled')) {
        _dState = 'idle';
      } else {
        _dState = 'error';
        _dError = '$e'.replaceFirst('Exception: ', '');
      }
    } finally {
      client.close(force: true);
    }
  }
}
