import 'dart:io';
import 'store.dart';
import 'vpn_service.dart';

/// موتور «Direct»: بدون سرور؛ ترافیک مستقیم از اینترنت خود کاربر می‌گذرد، ولی دست‌دهی TLS تکه‌تکه (Fragment)
/// و DNS رمزنگاری‌شده (DoH) می‌شود تا DPI نتواند SNI را ببیند. سایت‌های ایرانی (.ir و ...) بدون فرگمنت می‌روند.
class DirectEngine {
  static const String link = 'direct://local#Direct';

  static Map<String, dynamic> get cfg => {
        'id': 'engine-direct',
        'name': 'Direct',
        'link': link,
        'code': 'IR',
        'country': 'ایران',
      };

  static bool get active => Store.getStr('engine') == 'direct';
  static bool isLink(String l) => l.trim().toLowerCase().startsWith('direct://');

  // ---- کلیدهای تنظیمات (همه در Store ذخیره می‌شوند) ----
  static bool get iranDirect => Store.getBool('d_iran', true);
  static String get scanMode => Store.getStr('d_scan').isEmpty ? 'balanced' : Store.getStr('d_scan');
  static bool get autoDns => Store.getBool('d_autodns', true);
  static bool get splitOthers => Store.getBool('d_split', false);
  static bool get helperPackets => Store.getBool('d_helper', false);
  static bool get browserCompat => Store.getBool('d_browser', true);
  static bool get ipv6 => Store.getBool('d_ipv6', false);
  static String get dnsExternal => Store.getStr('d_dns_ext').trim().isEmpty ? 'https://1.1.1.1/dns-query' : Store.getStr('d_dns_ext').trim();
  static String get dnsInternal => Store.getStr('d_dns_int').trim().isEmpty ? 'localhost' : Store.getStr('d_dns_int').trim();
  static String get fragPackets => Store.getStr('d_pk').isEmpty ? 'tlshello' : Store.getStr('d_pk');
  static String get fragLen => Store.getStr('d_len').isEmpty ? '100-200' : Store.getStr('d_len');
  static String get fragInterval => Store.getStr('d_int').isEmpty ? '10-20' : Store.getStr('d_int');

  static const List<String> _iranDomains = [
    r'regexp:\.ir$',
    'domain:aparat.com',
    'domain:digikala.com',
    'domain:filimo.com',
    'domain:telewebion.com',
    'domain:zarinpal.com',
  ];

  static const List<String> _privateNets = [
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
    '127.0.0.0/8',
    '169.254.0.0/16',
  ];

  static const Map<String, List<String>> _dohHosts = {
    'cloudflare-dns.com': ['104.16.248.249', '104.16.249.249'],
    'mozilla.cloudflare-dns.com': ['172.64.41.4', '162.159.61.4'],
    'dns.google': ['8.8.8.8', '8.8.4.4'],
    'dns.quad9.net': ['9.9.9.9', '149.112.112.112'],
    'dns.adguard-dns.com': ['94.140.14.14', '94.140.15.15'],
  };

  /// کانفیگ Xray را برای حالت Direct شکل می‌دهد (خروجی proxy = freedom با فرگمنت، خروجی direct = freedom ساده).
  static Map<String, dynamic> shape(Map<String, dynamic> cfg) {
    final ds = ipv6 ? 'UseIP' : 'UseIPv4';
    final proxy = <String, dynamic>{
      'tag': 'proxy',
      'protocol': 'freedom',
      'settings': <String, dynamic>{
        'domainStrategy': ds,
        'fragment': {
          'packets': splitOthers ? '1-3' : fragPackets,
          'length': fragLen,
          'interval': fragInterval,
        },
        if (helperPackets)
          'noises': [
            {'type': 'rand', 'packet': '50-100', 'delay': '10-20'}
          ],
      },
    };
    final plain = <String, dynamic>{
      'tag': 'direct',
      'protocol': 'freedom',
      'settings': {'domainStrategy': ds},
    };
    final outs = <dynamic>[
      for (final o in (cfg['outbounds'] as List? ?? const []))
        if (o is Map && !const ['proxy', 'direct', 'fragment'].contains('${o['tag']}')) o,
    ];
    outs.insertAll(0, [proxy, plain]);
    if (!outs.any((o) => o is Map && o['tag'] == 'block')) {
      outs.add({'tag': 'block', 'protocol': 'blackhole', 'settings': {}});
    }
    cfg['outbounds'] = outs;

    final ins = List<dynamic>.from(cfg['inbounds'] as List? ?? const []);
    for (var i = 0; i < ins.length; i++) {
      final n = ins[i];
      if (n is Map && (n['protocol'] == 'http' || n['protocol'] == 'socks') && n['sniffing'] == null) {
        final m = Map<String, dynamic>.from(n);
        m['sniffing'] = {
          'enabled': true,
          'routeOnly': true,
          'destOverride': ['http', 'tls', 'quic']
        };
        ins[i] = m;
      }
    }
    if (ins.isNotEmpty) cfg['inbounds'] = ins;

    final r = Map<String, dynamic>.from(cfg['routing'] as Map? ?? {});
    final old = List<dynamic>.from(r['rules'] as List? ?? const []);
    final mine = <Map<String, dynamic>>[
      {'type': 'field', 'ip': ['10.10.34.0/24'], 'outboundTag': 'block'},
      {'type': 'field', 'ip': _privateNets, 'outboundTag': 'direct'},
      if (!ipv6) {'type': 'field', 'ip': ['::/0'], 'outboundTag': 'block'},
      if (browserCompat) {'type': 'field', 'network': 'udp', 'protocol': ['quic'], 'outboundTag': 'block'},
      if (browserCompat) {'type': 'field', 'network': 'udp', 'port': '443', 'outboundTag': 'block'},
      if (iranDirect) {'type': 'field', 'domain': _iranDomains, 'outboundTag': 'direct'},
    ];
    final apiIdx = old.indexWhere((e) => e is Map && e['outboundTag'] == 'api');
    old.insertAll(apiIdx >= 0 ? apiIdx + 1 : 0, mine);
    r['rules'] = old;
    r['domainStrategy'] = 'AsIs';
    cfg['routing'] = r;

    final ext = dnsExternal;
    final servers = <dynamic>[];
    if (iranDirect) {
      servers.add({'address': dnsInternal, 'domains': _iranDomains, 'skipFallback': true, 'timeoutMs': 3000});
    }
    servers.add(ext.startsWith('https://') ? 'https+local://${ext.substring(8)}' : ext);
    servers.add('https+local://1.1.1.1/dns-query');
    servers.add({'address': dnsInternal, 'timeoutMs': 1200, 'unexpectedIPs': ['10.10.34.0/24']});
    cfg['dns'] = {
      'servers': servers,
      'hosts': _dohHosts,
      'queryStrategy': ipv6 ? 'UseIP' : 'UseIPv4',
      'serveStale': true,
    };
    return cfg;
  }

  // ---------------- جستجوی خودکار ----------------

  static List<List<String>> _fragCandidates(String mode) {
    // [packets, length, interval] — چند پریست اول از روش Direct بلک‌دی (record/tcp small & medium) گرفته شده
    const all = [
      ['tlshello', '100-200', '10-20'],
      ['tlshello', '48-96', '1-2'],
      ['1-1', '32-64', '1-2'],
      ['tlshello', '48-128', '1-2'],
      ['1-1', '80-160', '1-2'],
      ['tlshello', '50-100', '5-10'],
      ['tlshello', '10-30', '1-5'],
      ['tlshello', '30-60', '10-20'],
      ['tlshello', '80-120', '10-30'],
      ['1-3', '20-50', '5-15'],
      ['tlshello', '150-300', '10-20'],
      ['tlshello', '5-20', '1-3'],
    ];
    final n = mode == 'turbo' ? 4 : (mode == 'deep' ? all.length : 7);
    return all.take(n).toList();
  }

  static const Map<String, String> dohOptions = {
    'Cloudflare': 'https://1.1.1.1/dns-query',
    'Google': 'https://dns.google/dns-query',
    'Quad9': 'https://dns.quad9.net/dns-query',
    'AdGuard': 'https://dns.adguard-dns.com/dns-query',
  };

  /// بهترین پارامتر فرگمنت را با پینگ واقعی پیدا می‌کند و ذخیره می‌کند. خروجی: پینگ بهترین حالت (یا -1).
  static Future<int> scanFragment({void Function(int done, int total)? onProgress}) async {
    final list = _fragCandidates(scanMode);
    final oldPk = Store.getStr('d_pk'), oldLen = Store.getStr('d_len'), oldInt = Store.getStr('d_int');
    var best = -1;
    var bestP = '', bestL = '', bestI = '';
    for (var i = 0; i < list.length; i++) {
      await Store.setStr('d_pk', list[i][0]);
      await Store.setStr('d_len', list[i][1]);
      await Store.setStr('d_int', list[i][2]);
      int ms = -1;
      try {
        ms = await VpnService.I.relayPing(link);
      } catch (_) {}
      if (ms >= 1 && (best < 0 || ms < best)) {
        best = ms;
        bestP = list[i][0];
        bestL = list[i][1];
        bestI = list[i][2];
      }
      onProgress?.call(i + 1, list.length);
    }
    await Store.setStr('d_pk', best > 0 ? bestP : oldPk);
    await Store.setStr('d_len', best > 0 ? bestL : oldLen);
    await Store.setStr('d_int', best > 0 ? bestI : oldInt);
    if (best > 0) await Store.setInt('d_ping', best);
    return best;
  }

  /// سرعت DoH ها را (با درخواست مستقیم) می‌سنجد؛ در صورت روشن بودن «انتخاب خودکار»، سریع‌ترین را ذخیره می‌کند.
  static Future<MapEntry<String, int>?> scanDns() async {
    String? bestName;
    var bestMs = -1;
    for (final e in dohOptions.entries) {
      final ms = await _dohMs(e.value);
      if (ms >= 1 && (bestMs < 0 || ms < bestMs)) {
        bestMs = ms;
        bestName = e.key;
      }
    }
    if (bestName == null) return null;
    if (autoDns) await Store.setStr('d_dns_ext', dohOptions[bestName]!);
    await Store.setStr('d_dns_name', bestName);
    await Store.setInt('d_dns_ms', bestMs);
    return MapEntry(bestName, bestMs);
  }

  static Future<int> _dohMs(String url) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    final sw = Stopwatch()..start();
    try {
      final req = await c.getUrl(Uri.parse('$url?name=example.com&type=A'));
      req.headers.set('accept', 'application/dns-json');
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
      return res.statusCode == 200 ? sw.elapsedMilliseconds.clamp(1, 99999).toInt() : -1;
    } catch (_) {
      return -1;
    } finally {
      c.close(force: true);
    }
  }
}
