// v1.0.6 — اجرا: افزودن مستقیم (بدون تست روی نت ادمین، فقط چک سیستمی سریع) با تعداد انتخابی، داخل پوشه‌ی کشور اگر بود. تازه‌سازی: منابع + رفرش پنل. تست: روی نت ادمین + چک‌لیست حذف.
// کاربر هیچ fetch/test انجام نمی‌دهد؛ فقط لیست نهایی را از دیتابیس می‌گیرد.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'backend.dart';
import 'config_files.dart';
import 'proton.dart' show realPing;

class PublicAdmin {
  static const sources = [
    'https://raw.githubusercontent.com/ermaozi/get_subscribe/main/subscribe/v2ray.txt',
    'https://raw.githubusercontent.com/peasoft/NoMoreWalls/master/list.txt',
    'https://raw.githubusercontent.com/ripaojiedian/freenode/main/sub',
    'https://raw.githubusercontent.com/Pawdroid/Free-servers/main/sub',
    'https://raw.githubusercontent.com/freefq/free/master/v2',
  ];

  /// کلید یکتایی کانفیگ: بدون اسم (#...)، پارامترها مرتب، هاست/اسکیم کوچک؛ vmess بدون ps.
  static String _key(String link) {
    final l = link.trim();
    try {
      if (l.toLowerCase().startsWith('vmess://')) {
        final m = jsonDecode(utf8.decode(base64.decode(base64.normalize(l.substring(8).split('#').first)))) as Map;
        final keys = m.keys.map((e) => '$e').where((k) => k != 'ps').toList()..sort();
        return 'vmess://${keys.map((k) => '$k=${m[k]}').join('&').toLowerCase()}';
      }
      final u = Uri.parse(l.split('#').first);
      final q = u.queryParameters.entries.map((e) => '${e.key.toLowerCase()}=${e.value}').toList()..sort();
      return '${u.scheme.toLowerCase()}://${u.userInfo}@${u.host.toLowerCase()}:${u.port}${u.path}?${q.join('&')}';
    } catch (_) { return l.split('#').first.toLowerCase(); }
  }

  /// تکراری‌های موجود: از هر گروه یکی می‌ماند (فعال اول)، بقیه برای حذف برگردانده می‌شوند.
  static List<Map> findDuplicates(List<Map> existing) {
    final groups = <String, List<Map>>{};
    for (final e in existing) { final k = _key('${e['link'] ?? ''}'); if (k.isNotEmpty) groups.putIfAbsent(k, () => []).add(e); }
    final dups = <Map>[];
    for (final g in groups.values) {
      if (g.length < 2) continue;
      g.sort((a, b) => (a['enabled'] == false ? 1 : 0).compareTo(b['enabled'] == false ? 1 : 0));
      dups.addAll(g.skip(1));
    }
    return dups;
  }

  /// متن بکاپ JSON قبل از حذف (قابل بازگردانی با ابزار بکاپ ادمین/دستی).
  static String backupJson(List<Map> rows, String reason) => const JsonEncoder.withIndent(' ').convert({
        'app': 'nexora-admin-config-backup', 'reason': reason,
        'created_at': DateTime.now().toIso8601String(), 'count': rows.length,
        'configs': [for (final e in rows) Map<String, dynamic>.from(e)],
      });

  static Future<int> deleteConfigs(Client client, List<Map> rows, {void Function(int done, int total)? onProgress}) async {
    var done = 0;
    for (final e in rows) { await client.call('DELETE', '/api/admin/configs/${e['id']}'); onProgress?.call(++done, rows.length); }
    return done;
  }

  static Future<List<String>> fetchCandidates(Set<String> existingKeys, {void Function(int done, int total)? onSource}) async {
    var srcDone = 0;
    final out = <String>[];
    final seen = <String>{};
    await Future.wait(sources.map((u) async {
      try {
        final c = HttpClient()..connectionTimeout = const Duration(seconds: 12);
        final req = await c.getUrl(Uri.parse(u));
        req.headers.set('User-Agent', 'NEXORA-Admin');
        final res = await req.close().timeout(const Duration(seconds: 25));
        final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
        c.close(force: true);
        if (res.statusCode != 200) return;
        for (final l in linksFromContent(text)) {
          final k = _key(l);
          if (existingKeys.contains(k) || !seen.add(k)) continue;
          out.add(l.trim());
        }
      } catch (_) {}
      onSource?.call(++srcDone, sources.length);
    }));
    return out;
  }

  /// تست موازی روی نت ادمین (۲۰ هم‌زمان)، هر کانفیگ تا ۳ بار؛ میانه‌ی جواب‌ها.
  static Future<List<({String link, int ms})>> testParallel(List<String> links, {void Function(int done, int total)? onProgress}) async {
    final winners = <({String link, int ms})>[];
    var next = 0, done = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= links.length) return;
        final results = <int>[];
        for (var t = 0; t < 3; t++) {
          final ms = await realPing(links[i]).timeout(const Duration(seconds: 6), onTimeout: () => -1);
          if (ms > 0) results.add(ms);
          if (results.length + (2 - t) < 2) break;
        }
        if (results.length >= 2) {
          results.sort();
          winners.add((link: links[i], ms: results[results.length ~/ 2]));
        }
        onProgress?.call(++done, links.length);
      }
    }
    await Future.wait([for (var k = 0; k < 20; k++) worker()]);
    winners.sort((a, b) => a.ms.compareTo(b.ms));
    return winners;
  }

  static String _host(String link) {
    try {
      if (link.startsWith('vmess://')) {
        final j = jsonDecode(utf8.decode(base64.decode(base64.normalize(link.substring(8).split('#').first)))) as Map;
        return '${j['add'] ?? ''}';
      }
      return Uri.parse(link).host;
    } catch (_) { return ''; }
  }

  static Future<({String country, String code, String city})> _geo(String host) async {
    try {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await c.getUrl(Uri.parse('https://ipwho.is/${Uri.encodeComponent(host)}'));
      final res = await req.close().timeout(const Duration(seconds: 8));
      final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map;
      c.close(force: true);
      if (j['success'] == false) return (country: '', code: '', city: '');
      return (country: '${j['country'] ?? ''}'.trim(), code: '${j['country_code'] ?? ''}'.trim().toUpperCase(), city: '${j['city'] ?? ''}'.trim());
    } catch (_) { return (country: '', code: '', city: ''); }
  }

  static String _rename(String link, String name) {
    if (link.toLowerCase().startsWith('vmess://')) {
      try {
        final m = jsonDecode(utf8.decode(base64.decode(base64.normalize(link.substring(8).split('#').first)))) as Map<String, dynamic>;
        m['ps'] = name;
        return 'vmess://${base64.encode(utf8.encode(jsonEncode(m)))}';
      } catch (_) { return link; }
    }
    return '${link.split('#').first}#${Uri.encodeComponent(name)}';
  }

  /// چک سیستمی سریع (نه تست روی نت ادمین): فقط معتبر بودن لینک و قابل‌حل بودن هاست.
  static Future<bool> _systemCheck(String link) async {
    final host = _host(link);
    if (host.isEmpty) return false;
    try { final r = await InternetAddress.lookup(host).timeout(const Duration(seconds: 4)); return r.isNotEmpty; }
    catch (_) { return false; }
  }

  /// اجرا: افزودن مستقیم تعداد انتخابی، بدون تست روی نت ادمین؛ اگر پوشه‌ی کشور بود داخل همان پوشه (country/code).
  /// onProgress: (مرحله، درصد ۰..۱، تخمین ثانیه‌ی باقی‌مانده، جزئیات)
  static Future<String> run(Client client, List<Map> existing, {int count = 10, void Function(String)? onStatus, void Function(String stage, double pct, int etaSec, String detail)? onProgress}) async {
    final sw = Stopwatch()..start();
    void prog(String stage, double pct, String detail) {
      final p = pct.clamp(0.0, 1.0);
      final eta = p <= 0.02 ? -1 : ((sw.elapsed.inSeconds * (1 - p) / p).ceil());
      onStatus?.call(detail);
      onProgress?.call(stage, p, eta, detail);
    }
    prog('آماده‌سازی', 0.02, 'مرحله ۱ از ۵: آماده‌سازی و حذف تکراری از کاندیدها...');
    final keys = {for (final e in existing) _key('${e['link']}')};
    final folders = {for (final e in existing) '${e['code'] ?? ''}'.toUpperCase(): '${e['country'] ?? ''}'};
    prog('گرفتن از منابع', 0.05, 'مرحله ۲ از ۵: گرفتن کانفیگ از ${sources.length} منبع...');
    final cands = await fetchCandidates(keys, onSource: (d, t) => prog('گرفتن از منابع', 0.05 + 0.25 * d / t, 'مرحله ۲ از ۵: منبع $d از $t خوانده شد'));
    if (cands.isEmpty) { prog('تمام', 1, 'کاندید جدیدی پیدا نشد'); return 'کاندید جدیدی پیدا نشد'; }
    prog('چک سیستمی', 0.32, 'مرحله ۳ از ۵: ${cands.length} کاندید یکتا پیدا شد؛ چک سیستمی شروع شد');
    final rows = <Map<String, dynamic>>[];
    final used = <String, int>{};
    final rnd = Random.secure();
    var checked = 0;
    for (final link in cands) {
      if (rows.length >= count) break;
      checked++;
      prog('چک سیستمی و نام‌گذاری', 0.32 + 0.53 * rows.length / count, 'مرحله ۳ و ۴ از ۵: چک $checked — آماده ${rows.length} از $count');
      if (!await _systemCheck(link)) continue;
      final g = await _geo(_host(link));
      final inFolder = g.code.isNotEmpty && folders.containsKey(g.code);
      var name = g.country.isEmpty ? 'Public' : (g.city.isNotEmpty && g.city.toLowerCase() != g.country.toLowerCase() ? '${g.city}, ${g.country}' : g.country);
      final n = (used[name] ?? 0) + 1; used[name] = n;
      if (n > 1) name = '$name $n';
      rows.add({
        'id': 'pub-${List.generate(8, (_) => rnd.nextInt(16).toRadixString(16)).join()}',
        'name': name, 'link': _rename(link, name), 'protocol': link.split('://').first.toLowerCase(),
        'transport': '', 'security': '', 'quota_gb': 0, 'expires': '', 'enabled': true, 'source': 'public-auto',
        'country': inFolder ? folders[g.code] : (g.country.isEmpty ? 'Public' : g.country), 'code': g.code,
      });
      prog('چک سیستمی و نام‌گذاری', 0.32 + 0.53 * rows.length / count, 'مرحله ۴ از ۵: «$name» آماده شد (${rows.length} از $count)');
    }
    if (rows.isEmpty) { prog('تمام', 1, 'کانفیگ معتبری پیدا نشد'); return 'کانفیگ معتبری برای افزودن پیدا نشد'; }
    prog('ثبت در دیتابیس', 0.9, 'مرحله ۵ از ۵: ثبت ${rows.length} کانفیگ در دیتابیس...');
    await client.insertConfigs(rows);
    prog('تمام', 1, 'تمام شد در ${sw.elapsed.inSeconds} ثانیه');
    return '${rows.length} کانفیگ مستقیم اضافه شد (بدون تست روی اینترنت شما)؛ کانفیگ‌های قدیمی دست نخوردند';
  }

  /// تازه‌سازی: فقط شمارش کاندیدهای جدید، بدون حذف/اضافه.
  static Future<String> refresh(List<Map> existing) async {
    final keys = {for (final e in existing) _key('${e['link']}')};
    final cands = await fetchCandidates(keys);
    return '${cands.length} کاندید جدید در منابع هست؛ برای افزودن «اجرا» را بزن';
  }

  /// تست موجودها روی نت ادمین؛ برگشت: لیست غیرفعال‌ها (UDP تست‌ناپذیر حذف نمی‌شود).
  static Future<List<Map>> findInactive(List<Map> existing, {void Function(String)? onStatus}) async {
    final list = existing.where((e) => e['enabled'] != false).toList();
    final bad = <Map>[];
    var next = 0, done = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= list.length) return;
        var ok = false, untestable = false;
        for (var t = 0; t < 3 && !ok; t++) {
          final ms = await realPing('${list[i]['link']}').timeout(const Duration(seconds: 6), onTimeout: () => -1);
          if (ms > 0) ok = true;
          if (ms == -3) untestable = true;
        }
        if (!ok && !untestable) bad.add(list[i]);
        onStatus?.call('تست ${++done} از ${list.length}');
      }
    }
    await Future.wait([for (var k = 0; k < 20; k++) worker()]);
    return bad;
  }
}
