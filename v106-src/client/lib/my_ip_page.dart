import 'error_center.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'api.dart';
import 'country_names_fa.dart';
import 'dot_map.dart';
import 'store.dart';
import 'vpn_service.dart';
import 'widgets.dart';

/// صفحه‌ی «آی‌پی من»: نقشه بالای صفحه است (با یک لمس آی‌پی تازه می‌شود و اگر عوض شده باشد موقعیت جدید روی
/// نقشه می‌آید) و زیر آن اطلاعات کامل آی‌پی: IPv4/IPv6، موقعیت، اپراتور (ISP)، ASN، منطقه‌ی زمانی و ...
class MyIpPage extends StatefulWidget {
  const MyIpPage({super.key});

  @override
  State<MyIpPage> createState() => _MyIpPageState();
}

class _MyIpPageState extends State<MyIpPage> {
  IpInfo? _info;
  bool _loading = false;
  bool _failed = false;
  DateTime? _updated;
  Phase _phase = VpnService.I.status.value.phase;
  Timer? _later;
  Timer? _auto;
  String _dnsIp = '';
  String _dnsGeo = '';
  bool _dnsLoading = false;
  bool _dnsFailed = false;

  @override
  void initState() {
    super.initState();
    VpnService.I.status.addListener(_onStatus);
    _load();
    // هر ۵ ثانیه آی‌پی جدید خودکار و بی‌صدا سنجیده می‌شود (اگر عوض شده باشد پیام می‌آید و نقشه به‌روز می‌شود)
    _auto = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && !_loading && VpnService.I.status.value.phase != Phase.connecting) _load(quiet: true);
    });
  }

  @override
  void dispose() {
    VpnService.I.status.removeListener(_onStatus);
    _later?.cancel();
    _auto?.cancel();
    super.dispose();
  }

  // با وصل/قطع شدن VPN آی‌پی دوباره (با کمی تأخیر تا مسیر شبکه جابه‌جا شود) خوانده می‌شود.
  void _onStatus() {
    final ph = VpnService.I.status.value.phase;
    if (ph == _phase) return;
    _phase = ph;
    if (ph == Phase.connecting) return;
    _scheduleReload(const Duration(milliseconds: 2200));
  }

  void _scheduleReload(Duration d) {
    _later?.cancel();
    _later = Timer(d, () {
      if (mounted) _load();
    });
  }

  void _toast(String m) {
    if (!mounted) return;
    final sm = ScaffoldMessenger.of(context);
    sm.hideCurrentSnackBar();
    sm.showSnackBar(SnackBar(
      content: Directionality(textDirection: TextDirection.rtl, child: Text(m)),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
    ));
  }

  String _where(IpInfo i) {
    final c = i.code.length == 2 ? countryFa(i.code, i.country) : i.country;
    return [if (i.city.isNotEmpty) i.city, if (c.isNotEmpty) c].join('، ');
  }

  Future<void> _load({bool manual = false, bool quiet = false}) async {
    if (_loading) return;
    // بررسی خودکار (quiet): بدون چرخان نقشه و بدون پیام خطا؛ فقط اگر آی‌پی عوض شد خبر می‌دهد
    if (!quiet) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    } else {
      _loading = true;
    }
    final ph = VpnService.I.status.value.phase;
    final proxy = ph == Phase.on ? VpnService.I.exitProxy : null;
    IpInfo? r;
    try {
      r = await Api.ipDetails(proxy: proxy);
    } catch (_) {}
    if (!mounted) return;
    final now = VpnService.I.status.value.phase;
    if (now != ph) {
      // وسط بررسی، وضعیت VPN عوض شد؛ نتیجه‌ی قدیمی کنار گذاشته می‌شود تا آی‌پی اشتباه نشان داده نشود
      if (quiet) {
        _loading = false;
      } else {
        setState(() => _loading = false);
      }
      if (now != Phase.connecting) _scheduleReload(const Duration(milliseconds: 1200));
      return;
    }
    if (r == null && !quiet) {
      ErrorCenter.fail('آی‌پی من', 'ip_lookup_failed', msg: 'آی‌پی خوانده نشد • اینترنت یا تونل را بررسی کن', detail: 'وضعیت VPN: ${now.name}\nپروکسی خروجی: ${proxy ?? 'مستقیم'}');
    }
    final oldIp = _info?.ip ?? '';
    setState(() {
      _loading = false;
      if (r != null) {
        _info = r;
        _updated = DateTime.now();
        _failed = false;
      } else if (!quiet) {
        _failed = true;
      }
    });
    if (!quiet && r != null) unawaited(_dnsTest());
    if (quiet) {
      if (r != null && oldIp.isNotEmpty && oldIp != r.ip) _toast('آی‌پی تغییر کرد ✅  موقعیت جدید: ${_where(r)}');
      return;
    }
    if (!manual) return;
    if (r == null) {
      _toast('دریافت آی‌پی ناموفق بود؛ اینترنت را بررسی کن و دوباره بزن');
    } else if (oldIp.isNotEmpty && oldIp != r.ip) {
      _toast('آی‌پی تغییر کرد ✅  موقعیت جدید: ${_where(r)}');
    } else {
      _toast('آی‌پی تغییری نکرده است');
    }
  }


  /// تست نشت DNS: یک دامنه‌ی تصادفی از edns.ip-api.com resolve می‌شود و سرویس می‌گوید کدام DNS Resolver درخواست را دیده است.
  Future<void> _dnsTest() async {
    if (_dnsLoading) return;
    setState(() {
      _dnsLoading = true;
      _dnsFailed = false;
    });
    final ph = VpnService.I.status.value.phase;
    final proxy = ph == Phase.on ? VpnService.I.exitProxy : null;
    var ip = '', geo = '';
    try {
      final id = '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${Random().nextInt(999999).toRadixString(36)}';
      final txt = await Api.fetchText('http://$id.edns.ip-api.com/json', proxy: proxy, timeout: 10);
      final j = jsonDecode(txt);
      final d = j is Map ? j['dns'] : null;
      if (d is Map) {
        ip = '${d['ip'] ?? ''}'.trim();
        geo = '${d['geo'] ?? ''}'.trim();
      }
    } catch (_) {}
    if (!mounted) return;
    if (VpnService.I.status.value.phase != ph) {
      setState(() => _dnsLoading = false);
      return;
    }
    setState(() {
      _dnsLoading = false;
      if (geo.isNotEmpty || ip.isNotEmpty) {
        _dnsIp = ip;
        _dnsGeo = geo;
      } else {
        _dnsFailed = true;
      }
    });
  }

  void _copy(String v) {
    if (v.isEmpty) return;
    Clipboard.setData(ClipboardData(text: v));
    _toast('کپی شد: $v');
  }

  bool _ascii(String s) => s.runes.every((c) => c < 128);

  Widget _row(P p, String label, String value, {bool copy = true, Color? color, bool ip = false}) {
    if (value.trim().isEmpty) return const SizedBox.shrink();
    final v = value.trim();
    final body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 104, child: Text(label, style: TextStyle(color: p.sub, fontSize: 13))),
            const SizedBox(width: 8),
            Expanded(
              child: Directionality(
                textDirection: _ascii(v) ? TextDirection.ltr : TextDirection.rtl,
                child: Text(
                  v,
                  textAlign: TextAlign.left,
                  style: TextStyle(color: color ?? p.text, fontSize: 14, fontWeight: FontWeight.w700, height: 1.35),
                ),
              ),
            ),
          ]),
        ),
      );
    if (ip) return _HoldCopy(color: p.accent2, onTap: () => _load(manual: true), onHold: () => _copy(v), child: body);
    return InkWell(onTap: copy ? () => _copy(v) : null, child: body);
  }

  Widget _divider(P p) => Divider(height: 1, thickness: 1, color: p.border.withOpacity(0.22));

  Widget _section(P p, IconData ic, String title, List<Widget> rows) {
    final shown = rows.where((w) => w is! SizedBox).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    final kids = <Widget>[];
    for (var i = 0; i < shown.length; i++) {
      if (i > 0) kids.add(_divider(p));
      kids.add(shown[i]);
    }
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(ic, color: p.accent2, size: 20),
            const SizedBox(width: 8),
            Text(title, style: TextStyle(color: p.accent2, fontSize: 16, fontWeight: FontWeight.w800)),
          ]),
          const SizedBox(height: 4),
          ...kids,
        ]),
      ),
    );
  }

  Widget _chip(String text, Color c, {IconData? icon}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: c.withOpacity(0.14),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.withOpacity(0.5)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: c), const SizedBox(width: 5)],
          Text(text, style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w800)),
        ]),
      );

  Widget _head(P p, IpInfo i) {
    const green = Color(0xFF29E07F);
    const amber = Color(0xFFFFC53D);
    final country = i.code.length == 2 ? countryFa(i.code, i.country) : i.country;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(i.flag, style: const TextStyle(fontSize: 30)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(country.isEmpty ? '—' : country, style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w800)),
                if (i.city.isNotEmpty || i.region.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text([i.city, i.region].where((x) => x.isNotEmpty).join(' · '),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.sub, fontSize: 13)),
                    ),
                  ),
              ]),
            ),
          ]),
          const SizedBox(height: 12),
          _HoldCopy(
            color: p.accent2,
            onTap: () => _load(manual: true),
            onHold: () => _copy(i.ip),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                Expanded(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(i.ip, style: TextStyle(color: p.accent2, fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: 0.3)),
                  ),
                ),
                Icon(_loading ? Icons.sync_rounded : Icons.refresh_rounded, size: 18, color: p.sub),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text('یک لمس: تازه‌سازی آی‌پی  •  نگه داشتن ۳ ثانیه: کپی  •  هر ۵ ثانیه خودکار بررسی می‌شود',
                style: TextStyle(color: p.sub.withOpacity(0.85), fontSize: 11.5, height: 1.5)),
          ),
          const SizedBox(height: 10),
          ValueListenableBuilder<VpnStatus>(
            valueListenable: VpnService.I.status,
            builder: (_, st, __) {
              final on = st.phase == Phase.on;
              final busy = st.phase == Phase.connecting;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                _chip(on ? 'متصل به VPN · آی‌پی خروجی' : busy ? 'در حال اتصال…' : 'بدون VPN · آی‌پی واقعی شما',
                    on ? green : busy ? amber : p.sub,
                    icon: on ? Icons.shield_rounded : Icons.public_rounded),
                if (i.version.isNotEmpty) _chip(i.version, p.accent2),
                if (i.sourcesAgree) _chip('تأیید دو منبع', green, icon: Icons.verified_rounded),
                if (i.hosting == true) _chip('دیتاسنتر', amber, icon: Icons.dns_rounded),
                if (i.proxy == true) _chip('پروکسی/VPN', amber, icon: Icons.vpn_lock_rounded),
                if (i.mobile == true) _chip('شبکه‌ی موبایل', p.accent2, icon: Icons.cell_tower_rounded),
              ]);
            },
          ),
        ]),
      ),
    );
  }

  String _yesNo(bool? v) => v == null ? '' : (v ? 'بله' : 'خیر');

  String _coords(IpInfo i) {
    if (i.lat == null || i.lon == null) return '';
    return '${i.lat!.toStringAsFixed(4)}, ${i.lon!.toStringAsFixed(4)}';
  }

  String _tz(IpInfo i) {
    if (i.timezone.isEmpty) return '';
    return i.utcOffset.isEmpty ? i.timezone : '${i.timezone}  (UTC${i.utcOffset})';
  }

  String _warp(String w) => w == 'on' ? 'روشن' : w == 'plus' ? 'روشن (WARP+)' : w == 'off' ? 'خاموش' : w;

  String _hhmm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';


  // ───────────── امنیت و ناشناس بودن ─────────────
  static const Color _gOk = Color(0xFF29E07F);
  static const Color _gWarn = Color(0xFFFFC53D);
  static const Color _gBad = Color(0xFFFF5A5F);

  int? _offsetMin(String u) {
    final m = RegExp(r'^([+-])(\d{2}):?(\d{2})$').firstMatch(u.trim());
    if (m == null) return null;
    final v = int.parse(m.group(2)!) * 60 + int.parse(m.group(3)!);
    return m.group(1) == '-' ? -v : v;
  }

  /// rows: (icon, color, title, detail)
  ({int score, String label, Color color, List<(IconData, Color, String, String)> rows}) _analyze(IpInfo i) {
    final on = VpnService.I.status.value.phase == Phase.on;
    final homeIp = Store.getStr('homeGeoIp');
    final homeName = Store.getStr('homeGeoName');
    final rows = <(IconData, Color, String, String)>[];
    if (!on) {
      rows.add((Icons.gpp_bad_rounded, _gBad, 'محافظت VPN', 'VPN خاموش است؛ آی‌پی واقعی شما دیده می‌شود'));
      rows.add((Icons.dns_rounded, _gWarn, 'DNS', _dnsGeo.isEmpty ? 'DNS اپراتور شما استفاده می‌شود' : 'DNS فعلی: $_dnsGeo'));
      return (score: 15, label: 'بدون محافظت', color: _gBad, rows: rows);
    }
    var score = 100;
    final ips = [i.ip, i.ipv4, i.ipv6].where((e) => e.isNotEmpty).toSet();
    final ipLeak = homeIp.isNotEmpty && ips.contains(homeIp);
    if (ipLeak) {
      score -= 45;
      rows.add((Icons.error_rounded, _gBad, 'نشت آی‌پی', 'آی‌پی واقعی شما دیده می‌شود: $homeIp'));
    } else {
      rows.add((Icons.check_circle_rounded, _gOk, 'نشت آی‌پی', homeIp.isEmpty ? 'نشتی دیده نشد' : 'آی‌پی واقعی شما پنهان است'));
    }
    if (i.ipv6.isNotEmpty && !ipLeak) {
      rows.add((Icons.check_circle_rounded, _gOk, 'نشت IPv6', 'IPv6 از مسیر VPN می‌گذرد (آی‌پی واقعی دیده نمی‌شود)'));
    } else if (i.ipv6.isEmpty) {
      rows.add((Icons.check_circle_rounded, _gOk, 'نشت IPv6', 'IPv6 غیرفعال/بسته است؛ نشتی وجود ندارد'));
    }
    if (_dnsLoading && _dnsGeo.isEmpty) {
      rows.add((Icons.hourglass_top_rounded, _gWarn, 'نشت DNS', 'در حال تست…'));
    } else if (_dnsGeo.isEmpty) {
      rows.add((Icons.help_rounded, _gWarn, 'نشت DNS', _dnsFailed ? 'تست انجام نشد؛ دوباره بزن' : 'هنوز تست نشده'));
    } else {
      final g = _dnsGeo.toLowerCase();
      final exitC = i.country.toLowerCase();
      final leak = homeName.isNotEmpty && g.contains(homeName.toLowerCase()) && !(exitC.isNotEmpty && g.contains(exitC));
      if (leak) {
        score -= 25;
        rows.add((Icons.error_rounded, _gBad, 'نشت DNS', 'درخواست‌های DNS از DNS داخلی/اپراتور شما می‌گذرد: $_dnsGeo'));
      } else {
        rows.add((Icons.check_circle_rounded, _gOk, 'نشت DNS', 'DNS امن است: $_dnsGeo'));
      }
    }
    final off = _offsetMin(i.utcOffset);
    if (off != null) {
      final dev = DateTime.now().timeZoneOffset.inMinutes;
      if (dev != off) {
        score -= 7;
        rows.add((Icons.schedule_rounded, _gWarn, 'منطقه‌ی زمانی', 'ساعت دستگاه با کشور آی‌پی نمی‌خواند؛ بعضی سایت‌ها متوجه می‌شوند'));
      } else {
        rows.add((Icons.check_circle_rounded, _gOk, 'منطقه‌ی زمانی', 'ساعت دستگاه با کشور آی‌پی هماهنگ است'));
      }
    }
    if (i.proxy == true || i.hosting == true) {
      score -= 8;
      rows.add((Icons.visibility_rounded, _gWarn, 'قابل تشخیص بودن', 'این آی‌پی دیتاسنتر/VPN شناخته می‌شود؛ سایت‌های سخت‌گیر ممکن است محدود کنند'));
    } else {
      rows.add((Icons.check_circle_rounded, _gOk, 'قابل تشخیص بودن', 'آی‌پی شبیه کاربر عادی دیده می‌شود'));
    }
    score = score.clamp(0, 100);
    final label = score >= 90 ? 'عالی' : score >= 70 ? 'خوب' : score >= 45 ? 'متوسط' : 'ضعیف';
    final color = score >= 80 ? _gOk : score >= 50 ? _gWarn : _gBad;
    return (score: score, label: label, color: color, rows: rows);
  }

  Widget _securityCard(P p, IpInfo i) {
    final r = _analyze(i);
    return Panel(
      onTap: _dnsTest,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            SizedBox(
              width: 86,
              height: 86,
              child: Stack(alignment: Alignment.center, children: [
                SizedBox(
                  width: 86,
                  height: 86,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: r.score / 100),
                    duration: const Duration(milliseconds: 700),
                    curve: Curves.easeOutCubic,
                    builder: (_, v, __) => CircularProgressIndicator(value: v, strokeWidth: 8, strokeCap: StrokeCap.round, color: r.color, backgroundColor: p.border.withOpacity(0.3)),
                  ),
                ),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text('${r.score}%', style: TextStyle(color: p.text, fontSize: 21, fontWeight: FontWeight.w800)),
                ),
              ]),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('درصد ناشناس بودن', style: TextStyle(color: p.sub, fontSize: 13)),
                const SizedBox(height: 2),
                Text(r.label, style: TextStyle(color: r.color, fontSize: 22, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(_dnsLoading ? 'در حال تست نشت‌ها…' : 'برای تست دوباره لمس کن', style: TextStyle(color: p.sub.withOpacity(0.85), fontSize: 11.5)),
              ]),
            ),
          ]),
          const SizedBox(height: 10),
          for (var k = 0; k < r.rows.length; k++) ...[
            if (k > 0) _divider(p),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(r.rows[k].$1, color: r.rows[k].$2, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(r.rows[k].$3, style: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(r.rows[k].$4, style: TextStyle(color: p.sub, fontSize: 12.5, height: 1.4)),
                  ]),
                ),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final i = _info;
    final g = i?.toGeo();
    return RefreshIndicator(
      onRefresh: () => _load(manual: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
        children: [
          const PageHeader(title: 'آی‌پی من', icon: Icons.my_location_rounded),
          HomeMapCard(
            on: false,
            busy: false,
            height: 300,
            fixed: true,
            geo: g,
            lat: i?.lat,
            lon: i?.lon,
            loading: _loading,
            onTap: () => _load(manual: true),
          ),
          if (_updated != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Center(child: Text('آخرین بررسی: ${_hhmm(_updated!)}', style: TextStyle(color: p.sub, fontSize: 12))),
              ),
            ),
          if (i == null && _loading)
            Panel(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3, color: p.accent2)),
                  const SizedBox(height: 12),
                  Text('در حال دریافت اطلاعات آی‌پی…', style: TextStyle(color: p.sub, fontSize: 13.5)),
                ]),
              ),
            ),
          if (i == null && !_loading && _failed)
            Panel(
              padding: const EdgeInsets.all(18),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Column(children: [
                  Icon(Icons.wifi_off_rounded, color: p.sub, size: 34),
                  const SizedBox(height: 8),
                  Text('اطلاعات آی‌پی دریافت نشد', style: TextStyle(color: p.text, fontSize: 15, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text('اتصال اینترنت را بررسی کن و دوباره امتحان کن.', style: TextStyle(color: p.sub, fontSize: 13)),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: () => _load(manual: true),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('تلاش دوباره'),
                  ),
                ]),
              ),
            ),
          if (i != null && _failed)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Center(child: Text('تازه‌سازی ناموفق بود؛ آخرین اطلاعات نمایش داده می‌شود', style: TextStyle(color: const Color(0xFFFFC53D), fontSize: 12))),
              ),
            ),
          if (i != null) ...[
            _head(p, i),
            _securityCard(p, i),
            _section(p, Icons.numbers_rounded, 'نشانی آی‌پی', [
              _row(p, 'IPv4', i.ipv4, ip: true),
              _row(p, 'IPv6', i.ipv6, ip: true),
              _row(p, 'نسخه', i.version, copy: false),
              _row(p, 'Hostname', i.hostname),
            ]),
            _section(p, Icons.location_on_rounded, 'موقعیت مکانی', [
              _row(p, 'کشور', i.code.length == 2 ? '${i.flag}  ${countryFa(i.code, i.country)}' : i.country, copy: false),
              _row(p, 'کد کشور', i.code.toUpperCase()),
              _row(p, 'قاره', i.continent),
              _row(p, 'استان / منطقه', i.region),
              _row(p, 'شهر', i.city),
              _row(p, 'کد پستی', i.zip),
              _row(p, 'مختصات', _coords(i)),
              _row(p, 'منطقه‌ی زمانی', _tz(i)),
              _row(p, 'ساعت محلی', i.localTime, copy: false),
            ]),
            _section(p, Icons.cell_tower_rounded, 'اپراتور و شبکه', [
              _row(p, 'ISP', i.isp),
              _row(p, 'سازمان', i.org),
              _row(p, 'ASN', i.asn),
              _row(p, 'نام ASN', i.asName),
              _row(p, 'شبکه‌ی موبایل', _yesNo(i.mobile), copy: false),
              _row(p, 'دیتاسنتر / هاستینگ', _yesNo(i.hosting), copy: false),
              _row(p, 'پروکسی / VPN', _yesNo(i.proxy), copy: false),
            ]),
            _section(p, Icons.info_outline_rounded, 'اطلاعات بیشتر', [
              _row(p, 'پیش‌شماره‌ی تلفن', i.callingCode.isEmpty ? '' : '+${i.callingCode}'),
              _row(p, 'واحد پول', i.currency),
              _row(p, 'زبان‌ها', i.languages),
              _row(p, 'سرور Cloudflare', i.cfColo),
              _row(p, 'Cloudflare WARP', _warp(i.cfWarp), copy: false),
              _row(p, 'نسخه‌ی HTTP', i.cfHttp),
              _row(p, 'نسخه‌ی TLS', i.cfTls),
            ]),
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 6),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Text('برای کپی هر مقدار روی آن بزن (برای آی‌پی: ۳ ثانیه نگه دار؛ یک لمس آی‌پی را تازه می‌کند). دقت شهر و ISP بسته به سرویس موقعیت‌یاب ممکن است کمی تفاوت داشته باشد.',
                    textAlign: TextAlign.center, style: TextStyle(color: p.sub.withOpacity(0.8), fontSize: 11.5, height: 1.6)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}


/// لمس کوتاه = [onTap] (تازه‌سازی)، نگه داشتن [hold] (پیش‌فرض ۳.۵ ثانیه) = [onHold] (کپی).
/// هنگام نگه داشتن یک نوار پیشرفت زیر مقدار پر می‌شود.
class _HoldCopy extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback onHold;
  final Color color;
  final Duration hold;
  const _HoldCopy({required this.child, required this.onTap, required this.onHold, required this.color, this.hold = const Duration(milliseconds: 3500)});

  @override
  State<_HoldCopy> createState() => _HoldCopyState();
}

class _HoldCopyState extends State<_HoldCopy> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: widget.hold);
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed && !_fired) {
        _fired = true;
        HapticFeedback.mediumImpact();
        widget.onHold();
      }
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) {
        _fired = false;
        _c.forward(from: 0);
      },
      onTapUp: (_) {
        final done = _fired;
        _c.reset();
        if (!done) widget.onTap();
      },
      onTapCancel: () => _c.reset(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        widget.child,
        AnimatedBuilder(
          animation: _c,
          builder: (_, __) => ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: _c.value,
              minHeight: _c.value > 0 ? 3 : 0,
              backgroundColor: Colors.transparent,
              valueColor: AlwaysStoppedAnimation(widget.color),
            ),
          ),
        ),
      ]),
    );
  }
}
