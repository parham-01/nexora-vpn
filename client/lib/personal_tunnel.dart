import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'api.dart';
import 'dns_tunnel.dart';
import 'store.dart';

/// گزارش تغییر آی‌پی بعد از اتصال: آی‌پی واقعی قبل از اتصال، آی‌پی خروجی تونل و آی‌پی سرور کانفیگ.
/// مقایسه فقط بین هم‌خانواده‌ها (IPv4 با IPv4، IPv6 با IPv6) انجام می‌شود؛ مقایسه‌ی رشته‌ای IPv4 با IPv6
/// قبلاً باعث می‌شد «آی‌پی عوض شد» اعلام شود در حالی که ترافیک اصلاً از تونل رد نشده بود.
class PtReport {
  final String realIp, exitIp, serverHost, serverIp, country;
  final String realV4, realV6, exitV4, exitV6;
  const PtReport({
    this.realIp = '',
    this.exitIp = '',
    this.serverHost = '',
    this.serverIp = '',
    this.country = '',
    this.realV4 = '',
    this.realV6 = '',
    this.exitV4 = '',
    this.exitV6 = '',
  });

  bool get known => exitIp.isNotEmpty;

  /// آی‌پی IPv4 خروجی با آی‌پی IPv4 واقعی فرق دارد.
  bool get changed {
    if (!known) return false;
    // آی‌پی خروجی همان آی‌پی سرور کانفیگ است: ترافیک قطعاً از تونل رد شده (حتی اگر آی‌پی «واقعی» ثبت‌شده آلوده باشد)
    if (sameAsServer) return true;
    if (exitV4.isNotEmpty) return realV4.isEmpty || exitV4 != realV4;
    // فقط IPv6 خوانده شد: فقط وقتی «عوض شده» که با IPv6 واقعی فرق داشته باشد و آی‌پی واقعی معلوم باشد
    if (exitV6.isNotEmpty) return realV6.isNotEmpty && exitV6 != realV6;
    return realIp.isEmpty || exitIp != realIp;
  }

  /// IPv6 واقعی کاربر هنوز از بیرون تونل رد می‌شود (نشت).
  bool get v6Leak => exitV6.isNotEmpty && (realV6.isEmpty || exitV6 == realV6);

  /// آی‌پی خروجی دقیقاً همان آی‌پی سرور کانفیگ است (پشت CDN/Relay نیست).
  bool get sameAsServer => known && serverIp.isNotEmpty && exitIp == serverIp;

  String get text {
    if (!known) return 'آی‌پی خروجی خوانده نشد';
    if (!changed) return 'هشدار: آی‌پی عوض نشد ($exitIp)';
    final from = realIp.isEmpty ? '' : '$realIp ← ';
    final tail = serverIp.isEmpty ? '' : (sameAsServer ? ' • همان آی‌پی کانفیگ' : ' • آی‌پی سرور کانفیگ: $serverIp');
    final leak = v6Leak ? ' • هشدار: IPv6 شما از تونل رد نمی‌شود ($exitV6)' : '';
    return 'آی‌پی شما: $from$exitIp$tail$leak';
  }
}

/// «تونل شخصی»: قبل از اتصال به هر کانفیگ (Xray، sing-box) ساخته می‌شود:
///  ۱) آی‌پی واقعی کاربر ثبت می‌شود تا بعد از اتصال معلوم شود آی‌پی واقعاً عوض شده؛
///  ۲) آی‌پی سرور کانفیگ با DoH (نه DNS سیستم که آلوده می‌شود) پیدا می‌شود و به‌جای دامنه به هسته داده می‌شود؛
///  ۳) برای هسته‌ی Xray فرگمنت TLS ClientHello اضافه می‌شود تا DPI نتواند SNI را ببیند؛
///  ۴) بعد از اتصال آی‌پی خروجی خوانده و با آی‌پی واقعی و آی‌پی سرور مقایسه می‌شود.
class PersonalTunnel {
  static bool get on => Store.personalTunnel;

  static String realIp = '';
  static String serverHost = '';
  static String serverIp = '';
  static List<String> applied = <String>[];
  static final ValueNotifier<PtReport?> report = ValueNotifier<PtReport?>(null);

  static bool _isIp(String s) => InternetAddress.tryParse(s) != null;

  static bool _bogus(String ip) {
    final a = InternetAddress.tryParse(ip);
    if (a == null) return true;
    if (a.isLoopback || a.isLinkLocal || a.isMulticast) return true;
    if (a.type == InternetAddressType.IPv4) {
      final p = ip.split('.').map((e) => int.tryParse(e) ?? 0).toList();
      if (p.length != 4) return true;
      if (p[0] == 0 || p[0] == 10 || p[0] >= 224) return true;
      if (p[0] == 172 && p[1] >= 16 && p[1] <= 31) return true;
      if (p[0] == 192 && p[1] == 168) return true;
      if (p[0] == 100 && p[1] >= 64 && p[1] <= 127) return true;
    }
    return false;
  }

  /// فقط رکورد A از پاسخ DNS
  static String? _firstA(Uint8List a) {
    if (a.length < 12) return null;
    final qd = (a[4] << 8) | a[5];
    final an = (a[6] << 8) | a[7];
    int skip(int o) {
      while (o < a.length) {
        final l = a[o];
        if (l == 0) return o + 1;
        if ((l & 0xC0) == 0xC0) return o + 2;
        o += l + 1;
      }
      return o;
    }

    var i = 12;
    for (var q = 0; q < qd; q++) {
      i = skip(i) + 4;
    }
    for (var k = 0; k < an && i < a.length; k++) {
      i = skip(i);
      if (i + 10 > a.length) return null;
      final t = (a[i] << 8) | a[i + 1];
      final rl = (a[i + 8] << 8) | a[i + 9];
      i += 10;
      if (t == 1 && rl == 4 && i + 4 <= a.length) return '${a[i]}.${a[i + 1]}.${a[i + 2]}.${a[i + 3]}';
      i += rl;
    }
    return null;
  }

  /// آی‌پی IPv4 دامنه با DoH (آدرس‌های DoH خودشان IP هستند، پس به DNS سیستم نیاز ندارند).
  static Future<String?> resolve(String host) async {
    if (host.isEmpty) return null;
    if (_isIp(host)) return host;
    final r = Random();
    for (final u in const ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query', 'https://9.9.9.9/dns-query', 'https://94.140.14.14/dns-query']) {
      try {
        final id = r.nextInt(65534) + 1;
        final a = await dohPost(u, dnsQuery(host, 1, id), timeoutMs: 3000);
        final ip = a == null ? null : _firstA(a);
        if (ip != null && !_bogus(ip)) return ip;
      } catch (_) {}
    }
    try {
      final l = await InternetAddress.lookup(host, type: InternetAddressType.IPv4).timeout(const Duration(seconds: 4));
      for (final x in l) {
        if (!_bogus(x.address)) return x.address;
      }
    } catch (_) {}
    return null;
  }

  static Future<void>? _realF;
  static String realV4 = '', realV6 = '';

  // سرویس‌هایی که فقط روی IPv4 جواب می‌دهند (آدرس IP ثابت یا دامنه‌ی فقط-A) تا مسیر IPv6 دور زده نشود
  static const _v4Probes = <String>['https://api.ipify.org', 'https://ipv4.icanhazip.com', 'https://1.1.1.1/cdn-cgi/trace', 'https://v4.ident.me'];
  static const _v6Probes = <String>['https://api6.ipify.org', 'https://ipv6.icanhazip.com'];

  static String _extractIp(String body, int family) {
    var t = body.trim();
    final m = RegExp(r'^ip=(.+)$', multiLine: true).firstMatch(t);
    if (m != null) t = m.group(1)!.trim();
    t = t.split(RegExp(r'\s')).first;
    final a = InternetAddress.tryParse(t);
    if (a == null) return '';
    if (family == 4 && a.type != InternetAddressType.IPv4) return '';
    if (family == 6 && a.type != InternetAddressType.IPv6) return '';
    return t;
  }

  static Future<String> _probe(List<String> urls, int family, {String? proxy, int attempts = 2, int timeout = 5}) async {
    // همه‌ی سرویس‌ها هم‌زمان؛ اولین IP معتبر برنده است
    for (var n = 0; n < attempts; n++) {
      final c = Completer<String>();
      var left = urls.length;
      for (final u in urls) {
        () async {
          var ip = '';
          try {
            ip = _extractIp(await Api.fetchText(u, proxy: proxy, timeout: timeout), family);
          } catch (_) {}
          if (ip.isNotEmpty && !c.isCompleted) c.complete(ip);
          left--;
          if (left == 0 && !c.isCompleted) c.complete('');
        }();
      }
      final r = await c.future;
      if (r.isNotEmpty) return r;
      await Future.delayed(Duration(milliseconds: 300 * (n + 1)));
    }
    return '';
  }

  /// یک‌بار در شروع اتصال و قبل از بالا آمدن هر هسته صدا زده می‌شود: آی‌پی واقعی کاربر (IPv4 و IPv6، بدون تونل) ثبت می‌شود.
  static void startReal() {
    realIp = '';
    realV4 = '';
    realV6 = '';
    _realF = () async {
      try {
        final r = await Future.wait<String>([
          _probe(_v4Probes, 4, attempts: 1, timeout: 4),
          _probe(_v6Probes, 6, attempts: 1, timeout: 3),
        ]).timeout(const Duration(seconds: 9));
        realV4 = r[0];
        realV6 = r[1];
        realIp = realV4.isNotEmpty ? realV4 : realV6;
      } catch (_) {}
      if (realIp.isEmpty) {
        try {
          final g = await Api.geo(attempts: 1).timeout(const Duration(seconds: 6));
          if (g != null && g.ip.isNotEmpty) {
            realIp = g.ip;
            if (g.ip.contains(':')) {
              realV6 = g.ip;
            } else {
              realV4 = g.ip;
            }
          }
        } catch (_) {}
      }
    }();
  }

  /// برای هر کانفیگ: آی‌پی سرور با DoH پیدا می‌شود (و اگر آی‌پی واقعی هنوز در راه است، منتظرش می‌ماند).
  static Future<void> resolveServer(String link) async {
    serverHost = Api.hostOf(link);
    serverIp = '';
    applied = <String>[];
    report.value = null;
    try {
      await Future.wait<void>([
        if (_realF != null) _realF!,
        () async {
          final ip = await resolve(serverHost);
          if (ip != null) serverIp = ip;
        }(),
      ]).timeout(const Duration(seconds: 3));
    } catch (_) {}
    // آی‌پی «واقعی» نمی‌تواند برابر آی‌پی سرور باشد؛ یعنی تونل قبلی هنوز بالا بوده و مبنا آلوده است
    if (serverIp.isNotEmpty && (realV4 == serverIp || realIp == serverIp)) {
      if (realV4 == serverIp) realV4 = '';
      realIp = realV4.isNotEmpty ? realV4 : realV6;
    }
  }

  /// بعد از اتصال: آی‌پی خروجی را می‌خواند (IPv4 و IPv6 جدا). [proxy] برای وقتی که خود برنامه از VPN مستثناست
  /// (sing-box) یا دسکتاپ؛ همان پروکسی HTTP محلی هسته.
  /// موفقیت فقط وقتی حساب می‌شود که IPv4 خروجی خوانده شود و با IPv4 واقعی فرق داشته باشد.
  static Future<PtReport> verify({String? proxy, int attempts = 3}) async {
    var v4 = '', v6 = '';
    try {
      final r = await Future.wait<String>([
        _probe(_v4Probes, 4, proxy: proxy, attempts: attempts, timeout: 6),
        _probe(_v6Probes, 6, proxy: proxy, attempts: 1, timeout: 4),
      ]);
      v4 = r[0];
      v6 = r[1];
    } catch (_) {}
    var country = '';
    if (v4.isNotEmpty) {
      try {
        final g = await Api.geo(proxy: proxy, attempts: 1);
        if (g != null && g.ip == v4) country = g.country;
      } catch (_) {}
    }
    final r = PtReport(
      realIp: realIp,
      exitIp: v4.isNotEmpty ? v4 : v6,
      serverHost: serverHost,
      serverIp: serverIp,
      country: country,
      realV4: realV4,
      realV6: realV6,
      exitV4: v4,
      exitV6: v6,
    );
    report.value = r;
    return r;
  }

  /// دامنه‌ی خروجی Xray و فیلد آدرسش (vnext یا servers)
  static Map<String, dynamic>? _peer(Map<String, dynamic> out) {
    final st = out['settings'];
    if (st is! Map) return null;
    for (final k in const ['vnext', 'servers']) {
      final l = st[k];
      if (l is List && l.isNotEmpty && l.first is Map) return (l.first as Map).cast<String, dynamic>();
    }
    return null;
  }

  /// DPI را دور می‌زند و آی‌پی کانفیگ را مستقیم به هسته می‌دهد (روی کانفیگ کامل Xray):
  ///  • آدرس سرور (دامنه) → آی‌پی پیداشده با DoH؛ SNI و Host همان دامنه‌ی اصلی می‌ماند.
  ///  • برای TLS/Reality روی TCP: خروجی freedom با fragment (tlshello) و dialerProxy روی خروجی اصلی.
  /// خروجی: همان نقشه (دستکاری‌شده). فهرست کارهای انجام‌شده در [applied].
  static Map<String, dynamic> applyXray(Map<String, dynamic> cfg, {String? ip}) {
    final done = <String>[];
    final outs = List<dynamic>.from(cfg['outbounds'] as List? ?? []);
    final i = outs.indexWhere((o) => o is Map && o['tag'] == 'proxy');
    if (i < 0) {
      applied = done;
      return cfg;
    }
    final out = Map<String, dynamic>.from(outs[i] as Map);
    final stream = Map<String, dynamic>.from(out['streamSettings'] as Map? ?? {});
    final net = '${stream['network'] ?? 'tcp'}'.toLowerCase();
    final sec = '${stream['security'] ?? 'none'}'.toLowerCase();

    // ۱) آی‌پی سرور به‌جای دامنه
    final peerMap = _peer(out);
    final host = peerMap == null ? '' : '${peerMap['address'] ?? ''}';
    if (peerMap != null && host.isNotEmpty && !_isIp(host) && ip != null && ip.isNotEmpty && _isIp(ip)) {
      if (sec == 'tls') {
        final t = Map<String, dynamic>.from(stream['tlsSettings'] as Map? ?? {});
        if ('${t['serverName'] ?? ''}'.isEmpty) t['serverName'] = host;
        stream['tlsSettings'] = t;
      } else if (sec == 'reality') {
        final t = Map<String, dynamic>.from(stream['realitySettings'] as Map? ?? {});
        if ('${t['serverName'] ?? ''}'.isEmpty) t['serverName'] = host;
        stream['realitySettings'] = t;
      }
      if (net == 'ws') {
        final w = Map<String, dynamic>.from(stream['wsSettings'] as Map? ?? {});
        final h = Map<String, dynamic>.from(w['headers'] as Map? ?? {});
        if ('${h['Host'] ?? w['host'] ?? ''}'.isEmpty) h['Host'] = host;
        w['headers'] = h;
        stream['wsSettings'] = w;
      } else if (net == 'httpupgrade') {
        final w = Map<String, dynamic>.from(stream['httpupgradeSettings'] as Map? ?? {});
        if ('${w['host'] ?? ''}'.isEmpty) w['host'] = host;
        stream['httpupgradeSettings'] = w;
      } else if (net == 'xhttp') {
        final w = Map<String, dynamic>.from(stream['xhttpSettings'] as Map? ?? {});
        if ('${w['host'] ?? ''}'.isEmpty) w['host'] = host;
        stream['xhttpSettings'] = w;
      }
      final newPeer = Map<String, dynamic>.from(peerMap)..['address'] = ip;
      final st = Map<String, dynamic>.from(out['settings'] as Map);
      final key = st['vnext'] is List ? 'vnext' : 'servers';
      final l = List<dynamic>.from(st[key] as List);
      l[0] = newPeer;
      st[key] = l;
      out['settings'] = st;
      done.add('آی‌پی سرور با DoH: $ip');
    }

    // ۲) فرگمنت TLS (فقط روی اتصال‌های TCP که ClientHello دارند)
    final tcpLike = net != 'kcp' && net != 'quic';
    final hasFragment = outs.any((o) => o is Map && (o['tag'] == 'nx-fragment' || o['tag'] == 'fragment'));
    final sock = Map<String, dynamic>.from(stream['sockopt'] as Map? ?? {});
    if ((sec == 'tls' || sec == 'reality') && tcpLike && !hasFragment && '${sock['dialerProxy'] ?? ''}'.isEmpty) {
      outs.add({
        'tag': 'nx-fragment',
        'protocol': 'freedom',
        'settings': {
          'domainStrategy': 'AsIs',
          'fragment': {'packets': 'tlshello', 'length': '100-200', 'interval': '10-20'},
        },
        'streamSettings': {
          'sockopt': {'tcpNoDelay': true},
        },
      });
      sock['dialerProxy'] = 'nx-fragment';
      sock['tcpNoDelay'] = true;
      done.add('فرگمنت TLS (عبور از DPI)');
    }

    // ۳) سخت‌سازی رمزنگاری (بدون شکستن سازگاری با سرور)
    final sec2 = '${stream['security'] ?? 'none'}'.toLowerCase();
    if (sec2 == 'tls') {
      final t = Map<String, dynamic>.from(stream['tlsSettings'] as Map? ?? {});
      if ('${t['minVersion'] ?? ''}'.isEmpty) t['minVersion'] = '1.2';
      if ('${t['fingerprint'] ?? ''}'.isEmpty) t['fingerprint'] = 'chrome';
      stream['tlsSettings'] = t;
      done.add('TLS حداقل 1.2 + اثرانگشت مرورگر');
    } else if (sec2 == 'reality') {
      final t = Map<String, dynamic>.from(stream['realitySettings'] as Map? ?? {});
      if ('${t['fingerprint'] ?? ''}'.isEmpty) t['fingerprint'] = 'chrome';
      stream['realitySettings'] = t;
    }
    final proto = '${out['protocol'] ?? ''}'.toLowerCase();
    final stt = out['settings'] is Map ? Map<String, dynamic>.from(out['settings'] as Map) : <String, dynamic>{};
    if (proto == 'vmess' && stt['vnext'] is List && (stt['vnext'] as List).isNotEmpty) {
      final vn = List<dynamic>.from(stt['vnext'] as List);
      final v0 = Map<String, dynamic>.from(vn.first as Map);
      final us = List<dynamic>.from(v0['users'] as List? ?? []);
      var up = false;
      for (var k = 0; k < us.length; k++) {
        if (us[k] is! Map) continue;
        final u = Map<String, dynamic>.from(us[k] as Map);
        final sc = '${u['security'] ?? ''}'.toLowerCase();
        if (sc.isEmpty || sc == 'none' || sc == 'zero') {
          u['security'] = 'auto';
          us[k] = u;
          up = true;
        }
      }
      if (up) {
        v0['users'] = us;
        vn[0] = v0;
        stt['vnext'] = vn;
        out['settings'] = stt;
        done.add('VMess با رمزنگاری AEAD (auto)');
      }
    } else if (proto == 'shadowsocks' && stt['servers'] is List && (stt['servers'] as List).isNotEmpty && (stt['servers'] as List).first is Map) {
      final m = '${((stt['servers'] as List).first as Map)['method'] ?? ''}'.toLowerCase();
      const weak = ['none', 'plain', 'rc4', 'rc4-md5', 'aes-128-cfb', 'aes-192-cfb', 'aes-256-cfb', 'aes-128-ctr', 'aes-192-ctr', 'aes-256-ctr', 'bf-cfb', 'chacha20', 'chacha20-ietf', 'salsa20'];
      if (weak.contains(m)) {
        done.add('هشدار: روش رمز ضعیف ($m) توسط سرور تعیین شده؛ AEAD/2022 پیشنهاد می‌شود');
      } else if (m.isNotEmpty) {
        done.add('Shadowsocks AEAD: $m');
      }
    }

    // ۴) جلوگیری از نشت IPv6: DNS فقط IPv4 و بلاک مقصد IPv6 داخل تونل
    final dnsM = Map<String, dynamic>.from(cfg['dns'] as Map? ?? {'servers': ['1.1.1.1', '8.8.8.8']});
    dnsM['queryStrategy'] = 'UseIPv4';
    cfg['dns'] = dnsM;
    if (!outs.any((o) => o is Map && o['tag'] == 'block')) outs.add({'tag': 'block', 'protocol': 'blackhole', 'settings': {}});
    final rt = Map<String, dynamic>.from(cfg['routing'] as Map? ?? {});
    final rules = List<dynamic>.from(rt['rules'] as List? ?? []);
    if (!rules.any((r) => r is Map && r['outboundTag'] == 'block' && r['ip'] is List && (r['ip'] as List).contains('::/0'))) {
      final at = rules.indexWhere((r) => r is Map && r['inboundTag'] != null) + 1;
      rules.insert(at, {'type': 'field', 'ip': ['::/0'], 'outboundTag': 'block'});
    }
    rt['rules'] = rules;
    cfg['routing'] = rt;
    done.add('جلوگیری از نشت IPv6');

    if (sock.isNotEmpty) stream['sockopt'] = sock;
    if (stream.isNotEmpty) out['streamSettings'] = stream;
    outs[i] = out;
    cfg['outbounds'] = outs;
    applied = done;
    return cfg;
  }
}
