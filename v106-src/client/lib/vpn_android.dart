import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_v2ray_client/flutter_v2ray.dart';
import 'app_tunnel.dart';
import 'direct_engine.dart';
import 'store.dart';
import 'xray_config.dart';

typedef AndroidStatusCb = void Function(String state, int up, int down, int upSpeed, int downSpeed, String duration);

class AndroidVpn {
  V2ray? _v2;

  bool get supported => true;

  Future<void> init(AndroidStatusCb cb) async {
    await loadNativeDir();
    _v2 = V2ray(onStatusChanged: (s) {
      cb('${s.state}', _i(s.upload), _i(s.download), _i(s.uploadSpeed), _i(s.downloadSpeed), '${s.duration}');
    });
    await _v2!.initialize(
      notificationIconResourceType: 'drawable',
      notificationIconResourceName: 'ic_stat_logo',
    );
  }

  static String _osLibDir = '';

  /// مسیر رسمی nativeLibraryDir از خود اندروید (مطمئن‌تر از خواندن /proc/self/maps)
  static Future<void> loadNativeDir() async {
    try {
      final d = await const MethodChannel('nexora/apps').invokeMethod<String>('nativeLibDir');
      if (d != null && d.isNotEmpty) _osLibDir = d;
    } catch (_) {}
  }

  int _i(dynamic v) => v is int ? v : int.tryParse('$v') ?? 0;

  /// Parse links and raw JSON exactly as the Parham Ray app does.
  /// JSON configs are passed through unchanged; share links use the plugin parser.
  ({String remark, String config}) _parhamConfig(String raw) {
    final input = raw.trim();
    if (input.isEmpty) throw const FormatException('کانفیگ خالی است');
    if (input.startsWith('{')) {
      final decoded = jsonDecode(input);
      if (decoded is! Map) throw const FormatException('کانفیگ JSON معتبر نیست');
      return (remark: "${decoded['remarks'] ?? 'JSON'}", config: input);
    }
    final parsed = V2ray.parseFromURL(input);
    return (remark: parsed.remark, config: parsed.getFullConfiguration());
  }

  /// DirectEngine is a separate NEXORA mode, not an Xray share link.
  String _directConfig() => jsonEncode(applyUserTuning(DirectEngine.shape(mobileBaseConfig())));

  /// آیا پلاگین Parham Ray می‌تواند لینک/JSON را مستقیماً بخواند؟
  bool nativeParsable(String link) {
    try {
      final parsed = _parhamConfig(link);
      final decoded = jsonDecode(parsed.config);
      return decoded is Map;
    } catch (_) {
      return false;
    }
  }

  static String lastFail = '';
  static String lastError = '';
  static String lastNote = '';


  Future<bool> start(String link, String remark, Map<String, dynamic>? outbound, {List<String> dns = const [], int profile = 0}) async {
    lastFail = '';
    lastError = '';
    lastNote = '';
    final v2 = _v2;
    if (v2 == null) {
      lastFail = 'init';
      lastError = 'هسته‌ی Parham Ray مقداردهی نشد';
      return false;
    }

    late final String conf;
    late final String connectionRemark;
    try {
      if (DirectEngine.isLink(link)) {
        conf = _directConfig();
        connectionRemark = remark.trim().isEmpty ? 'Direct' : remark;
      } else {
        final parsed = _parhamConfig(link);
        conf = parsed.config;
        connectionRemark = parsed.remark;
      }
    } catch (e) {
      lastFail = 'config';
      lastError = 'پردازش کانفیگ با Parser Parham Ray انجام نشد: $e';
      return false;
    }

    try {
      if (!await v2.requestPermission()) {
        lastFail = 'permission';
        lastError = 'دسترسی VPN داده نشد';
        return false;
      }
    } catch (e) {
      lastFail = 'permission';
      lastError = 'درخواست دسترسی VPN: $e';
      return false;
    }

    try {
      await v2.startV2Ray(
        remark: connectionRemark,
        config: hardenDns(conf),
        blockedApps: null,
        bypassSubnets: null,
        proxyOnly: false,
        notificationDisconnectButtonName: Store.getBool('notif_shortcut', true) ? 'قطع اتصال' : '',
      );
      return true;
    } catch (e) {
      lastFail = 'start';
      lastError = 'راه‌اندازی هسته Parham Ray: $e';
      return false;
    }
  }

  /// نام بسته‌ی همین برنامه (برای مستثنا کردن خودش از VPN). اندروید: /proc/self/cmdline
  static String get packageName {
    try {
      final raw = File('/proc/self/cmdline').readAsBytesSync();
      final end = raw.indexOf(0);
      final n = utf8.decode(end < 0 ? raw : raw.sublist(0, end), allowMalformed: true).trim();
      // فرایندهای فرعی به‌شکل pkg:name هستند
      return n.split(':').first;
    } catch (_) {
      return '';
    }
  }

  /// آخرین گزارش تشخیص مسیر هسته (برای پیام خطا)
  static String libDiag = '';

  static List<String> _libDirCandidates() {
    final out = <String>[];
    void add(String d) {
      if (d.isNotEmpty && !out.contains(d)) out.add(d);
    }

    if (_osLibDir.isNotEmpty) add(_osLibDir);
    final apks = <String>[];
    try {
      final mapsTxt = utf8.decode(File('/proc/self/maps').readAsBytesSync(), allowMalformed: true);
      for (final line in mapsTxt.split('\n')) {
        final i = line.indexOf('/');
        if (i < 0) continue;
        var path = line.substring(i).trim();
        if (path.endsWith(' (deleted)')) path = path.substring(0, path.length - 10);
        final bang = path.indexOf('!/');
        if (bang > 0) path = path.substring(0, bang);
        if (path.endsWith('.apk')) {
          if (!apks.contains(path)) apks.add(path);
        } else if (path.endsWith('.so') && path.contains('/lib/') && !path.startsWith('/system') && !path.startsWith('/apex') && !path.startsWith('/vendor') && !path.startsWith('/data/dalvik-cache')) {
          add(path.substring(0, path.lastIndexOf('/')));
        }
      }
    } catch (_) {}
    // کنار base.apk همیشه پوشه‌ی lib/<abi> است (lib/arm64، lib/arm، lib/x86_64، lib/x86)
    for (final apk in apks) {
      final base = apk.substring(0, apk.lastIndexOf('/'));
      for (final abi in const ['arm64', 'arm', 'x86_64', 'x86', 'arm64-v8a', 'armeabi-v7a']) {
        add('$base/lib/$abi');
      }
    }
    return out;
  }

  /// پوشه‌ی کتابخانه‌های بومی (nativeLibraryDir)؛ باینری sing-box اینجا با نام libsingbox.so است.
  /// اولویت با پوشه‌ای است که واقعاً libsingbox.so در آن هست.
  static String? get nativeLibDir {
    final c = _libDirCandidates();
    for (final d in c) {
      try {
        if (File('$d/libsingbox.so').existsSync()) {
          libDiag = 'ok: $d';
          return d;
        }
      } catch (_) {}
    }
    libDiag = c.isEmpty ? 'هیچ مسیری از /proc/self/maps پیدا نشد' : 'بررسی‌شده: ${c.take(4).join(' ، ')}';
    return c.isEmpty ? null : c.first;
  }

  /// مسیر قابل‌اجرای sing-box داخل APK (null = در این APK نیست)
  static String? get singboxPath {
    final d = nativeLibDir;
    if (d == null) return null;
    final f = File('$d/libsingbox.so');
    return f.existsSync() ? f.path : null;
  }

  static String? _lib(String n) {
    final d = nativeLibDir;
    if (d == null) return null;
    final f = File('$d/$n');
    return f.existsSync() ? f.path : null;
  }

  /// پروفایل «زنجیره‌ی sing-box»: Xray (VPN اندروید) ← SOCKS محلی ← sing-box (Hysteria2 / TUIC / WireGuard).
  /// خود برنامه (و پروسه‌ی فرزند sing-box که UID یکسان دارد) از VPN مستثنا می‌شود تا ترافیک سرور
  /// دوباره داخل تونل نیفتد.
  String chainConfig(int socksPort, List<String> dns) {
    final base = mobileBaseConfig();
    final outs = List<dynamic>.from(base['outbounds'] as List);
    outs.removeWhere((o) => o is Map && o['tag'] == 'fragment');
    outs.insert(0, {
      'tag': 'proxy',
      'protocol': 'socks',
      'settings': {
        'servers': [
          {'address': '127.0.0.1', 'port': socksPort}
        ]
      },
    });
    base['outbounds'] = outs;
    // DNS ساده از داخل خود تونل؛ DoH مستقیم لازم نیست چون خود سرور sing-box دامنه‌ها را resolve می‌کند.
    base['dns'] = dnsBlock(dns, safe: true);
    final rout = Map<String, dynamic>.from(base['routing'] as Map? ?? {});
    rout['domainStrategy'] = 'AsIs';
    base['routing'] = rout;
    return jsonEncode(base);
  }

  Future<bool> startChain(String remark, int socksPort, {List<String> dns = const []}) async {
    final v2 = _v2;
    if (v2 == null) return false;
    if (!await v2.requestPermission()) return false;
    final me = packageName;
    final blocked = <String>{...await AppTunnel.androidBlocked(), if (me.isNotEmpty) me}.toList();
    await v2.startV2Ray(
      remark: remark,
      config: hardenDns(chainConfig(socksPort, dns)),
      proxyOnly: false,
      blockedApps: blocked,
      bypassSubnets: <String>[],
      notificationDisconnectButtonName: Store.getBool('notif_shortcut', true) ? 'قطع اتصال' : '',
    );
    return true;
  }

  /// پینگ واقعی از داخل تونلِ بالا آمده (همان روش Parham Ray)؛ -1 یعنی شکست
  Future<int> connectedDelay() async {
    final v2 = _v2;
    if (v2 == null) return -1;
    try {
      return await v2.getConnectedServerDelay().timeout(const Duration(seconds: 6), onTimeout: () => -1);
    } catch (_) {
      return -1;
    }
  }

  Future<void> stop() async {
    try {
      await _v2?.stopV2Ray();
    } catch (_) {}
  }

  // پینگ واقعی (Relay) به سبک Parham Ray: هسته‌ی v2ray کانفیگ را بالا می‌آورد و یک درخواست HTTP کامل
  // (generate_204) از داخل آن می‌زند؛ بدون نیاز به دسترسی VPN و بدون قطع اتصال فعلی. -1 یعنی Timeout/شکست.
  // نکته‌ی مهم: پلاگین flutter_v2ray_client تست‌ها را پشت‌سرهم (روی یک thread) اجرا می‌کند؛ پس این تابع باید فقط
  // وقتی صدا زده شود که نوبتِ همین تست رسیده باشد (VpnService.relayPing این را با یک دروازه تضمین می‌کند)
  // و Timeout از لحظه‌ی شروع واقعی تست حساب شود، نه از لحظه‌ی صف‌شدن. زمان‌سنج هسته‌ی libv2ray همان ۱۲ ثانیه‌ی V2rayNG است.
  Future<int> delay(String link, Map<String, dynamic>? outbound, {List<String> dns = const []}) async {
    final v2 = _v2;
    if (v2 == null) return -1;
    try {
      final conf = DirectEngine.isLink(link) ? _directConfig() : _parhamConfig(link).config;
      return await v2.getServerDelay(config: conf).timeout(
        const Duration(seconds: 13),
        onTimeout: () => -1,
      );
    } catch (_) {
      return -1;
    }
  }

}
