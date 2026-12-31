import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'remote_settings.dart';

// DNS رمزنگاری‌شده (DoH): قبل از اتصال DNSهای سالم تست می‌شوند و سریع‌ترین‌ها به هسته داده می‌شود.
// (تونل DNS و کلیدهای TUNNEL_DOMAIN / TUNNEL_PUBKEY حذف شد؛ اتصال فقط از راه خود کانفیگ انجام می‌شود.)

class DnsResolver {
  final String name;
  final List<String> urls; // آدرس‌های DoH (اول با آیپی تا به DNS سیستم نیازی نباشد)
  const DnsResolver(this.name, this.urls);
}

const List<DnsResolver> kDefaultResolvers = [
  DnsResolver('Cloudflare', ['https://1.1.1.1/dns-query', 'https://1.0.0.1/dns-query', 'https://cloudflare-dns.com/dns-query']),
  DnsResolver('Google', ['https://8.8.8.8/dns-query', 'https://8.8.4.4/dns-query', 'https://dns.google/dns-query']),
  DnsResolver('Quad9', ['https://9.9.9.9/dns-query', 'https://149.112.112.112/dns-query', 'https://dns.quad9.net/dns-query']),
  DnsResolver('AdGuard', ['https://94.140.14.14/dns-query', 'https://94.140.15.15/dns-query', 'https://dns.adguard-dns.com/dns-query']),
];

// لیست DoH فعال: از ادمین (کلید resolvers، JSON) یا لیست پیش‌فرض
List<DnsResolver> get kResolvers {
  final raw = RemoteSettings.str('resolvers');
  if (raw.isEmpty) return kDefaultResolvers;
  try {
    final j = jsonDecode(raw);
    if (j is List) {
      final out = <DnsResolver>[];
      for (final e in j) {
        if (e is! Map) continue;
        final urls = [for (final u in (e['urls'] is List ? e['urls'] as List : const [])) if ('$u'.startsWith('https://')) '$u'];
        final name = '${e['name'] ?? ''}'.trim();
        if (name.isNotEmpty && urls.isNotEmpty) out.add(DnsResolver(name, urls));
      }
      if (out.isNotEmpty) return out;
    }
  } catch (_) {}
  return kDefaultResolvers;
}

class DnsResult {
  final String name;
  final int ms; // -1 یعنی پاسخ نداد
  final String url; // آدرسی که جواب داد
  const DnsResult(this.name, this.ms, this.url);
  bool get ok => ms >= 1 && url.isNotEmpty;

  // فرمت DoH مخصوص Xray: بدون عبور از routing، مستقیم و رمزنگاری‌شده
  String get xray => url.replaceFirst('https://', 'https+local://');
}

// ---------------------------------------------------------------------------
// بسته‌ی DNS (wire format) و ارسال با DoH
// ---------------------------------------------------------------------------
Uint8List dnsQuery(String name, int type, int id) {
  final b = BytesBuilder();
  b.add([id >> 8, id & 255, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]);
  for (final l in name.split('.')) {
    if (l.isEmpty) continue;
    final u = ascii.encode(l);
    b.addByte(u.length);
    b.add(u);
  }
  b.addByte(0);
  b.add([type >> 8, type & 255, 0, 1]);
  return b.toBytes();
}

Future<Uint8List?> dohPost(String url, Uint8List q, {int timeoutMs = 3500}) async {
  final c = HttpClient()..connectionTimeout = Duration(milliseconds: timeoutMs);
  try {
    final r = await c.postUrl(Uri.parse(url)).timeout(Duration(milliseconds: timeoutMs));
    r.headers.set('content-type', 'application/dns-message');
    r.headers.set('accept', 'application/dns-message');
    r.add(q);
    final res = await r.close().timeout(Duration(milliseconds: timeoutMs));
    if (res.statusCode != 200) return null;
    final bb = BytesBuilder();
    await for (final d in res.timeout(Duration(milliseconds: timeoutMs))) {
      bb.add(d);
      if (bb.length > 8192) break;
    }
    return bb.takeBytes();
  } catch (_) {
    return null;
  } finally {
    c.close(force: true);
  }
}

class DnsProbe {
  static final Random _r = Random.secure();

  // پاسخ معتبر: همان id، بیت QR روشن، RCODE=0 و حداقل یک جواب
  static bool _valid(Uint8List? a, int id) {
    if (a == null || a.length < 12) return false;
    if (((a[0] << 8) | a[1]) != id) return false;
    if ((a[2] & 0x80) == 0) return false;
    if ((a[3] & 0x0f) != 0) return false;
    return ((a[6] << 8) | a[7]) > 0;
  }

  static Future<DnsResult> probe(DnsResolver r) async {
    for (final u in r.urls) {
      final id = _r.nextInt(65535) + 1;
      final q = dnsQuery('www.cloudflare.com', 1, id);
      final sw = Stopwatch()..start();
      final a = await dohPost(u, q);
      sw.stop();
      if (_valid(a, id)) return DnsResult(r.name, max(1, sw.elapsedMilliseconds), u);
    }
    return DnsResult(r.name, -1, '');
  }

  // همه‌ی DNSها هم‌زمان تست می‌شوند؛ هر نتیجه همان لحظه به onResult می‌رسد
  static Future<List<DnsResult>> probeAll({void Function(DnsResult)? onResult}) async {
    final out = await Future.wait(kResolvers.map((r) async {
      final x = await probe(r);
      onResult?.call(x);
      return x;
    }));
    return out;
  }
}
