import 'package:flutter/material.dart';
import 'direct_engine.dart';
import 'store.dart';
import 'widgets.dart';
import 'pages.dart' show snack;

class DirectSettingsPage extends StatefulWidget {
  const DirectSettingsPage({super.key});

  @override
  State<DirectSettingsPage> createState() => _DirectSettingsPageState();
}

class _DirectSettingsPageState extends State<DirectSettingsPage> {
  bool _adv = false;
  bool _scanning = false;
  String _scanNote = '';
  late final TextEditingController _ext = TextEditingController(text: DirectEngine.dnsExternal);
  late final TextEditingController _int = TextEditingController(text: DirectEngine.dnsInternal);

  @override
  void dispose() {
    _ext.dispose();
    _int.dispose();
    super.dispose();
  }

  Widget _sw(IconData ic, Color col, String t, String sub, String key, bool def) => STile(
        icon: ic,
        iconColor: col,
        title: t,
        subtitle: sub,
        trailing: SToggle(
            value: Store.getBool(key, def),
            onChanged: (v) async {
              await Store.setBool(key, v);
              if (mounted) setState(() {});
            }),
      );

  String _modeFa(String m) => m == 'turbo' ? 'توربو' : (m == 'deep' ? 'عمیق' : 'متعادل');

  void _pickMode() {
    final p = P.of(context);
    const modes = [
      ['turbo', 'توربو', 'برای اتصال سریع، چند مسیر را بررسی می‌کند.'],
      ['balanced', 'متعادل', 'نمونه‌ای از آدرس‌ها را برای پینگ کمتر بررسی می‌کند.'],
      ['deep', 'عمیق', 'تمام آدرس‌های محدوده را بررسی می‌کند و بیشتر طول می‌کشد.'],
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 8, 10),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('حالت جستجو', style: TextStyle(color: p.text, fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            for (final m in modes)
              STile(
                icon: DirectEngine.scanMode == m[0] ? Icons.check_circle_rounded : Icons.circle_outlined,
                iconColor: DirectEngine.scanMode == m[0] ? const Color(0xFFFFA726) : p.sub,
                title: m[1],
                subtitle: m[2],
                onTap: () async {
                  await Store.setStr('d_scan', m[0]);
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) setState(() {});
                },
              ),
          ]),
        ),
      ),
    );
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _scanNote = 'در حال جستجو...';
    });
    final dns = await DirectEngine.scanDns();
    if (mounted) setState(() => _ext.text = DirectEngine.dnsExternal);
    final ms = await DirectEngine.scanFragment(onProgress: (d, t) {
      if (mounted) setState(() => _scanNote = 'بررسی مسیرها $d از $t');
    });
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _scanNote = '';
    });
    snack(context, ms > 0 ? 'بهترین مسیر: ${ms.toString()} میلی‌ثانیه${dns != null ? ' • DNS: ${dns.key}' : ''}' : 'مسیر سالمی پیدا نشد؛ تنظیمات قبلی حفظ شد');
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final ping = Store.getInt('d_ping', 0);
    final dnsMs = Store.getInt('d_dns_ms', 0);
    final dnsName = Store.getStr('d_dns_name');
    return SettingsScaffold(title: 'تنظیمات Direct', children: [
      SCard(children: [
        _sw(Icons.call_split_rounded, const Color(0xFF14B87D), 'سایت‌های ایرانی مستقیم', 'دامنه‌های .ir و IPهای ایران بدون عبور از تونل', 'd_iran', true),
      ]),
      const SizedBox(height: 14),
      SCard(children: [
        STile(
          icon: Icons.speed_rounded,
          iconColor: const Color(0xFFB7791F),
          title: 'حالت جستجو',
          subtitle: _scanning ? _scanNote : (ping > 0 ? 'پینگ مسیر فعلی: $ping میلی‌ثانیه' : 'هنوز جستجو نشده'),
          value: _modeFa(DirectEngine.scanMode),
          onTap: _pickMode,
        ),
        _sw(Icons.language_rounded, const Color(0xFFB7791F), 'انتخاب خودکار DNS', dnsMs > 0 ? '${dnsName.isEmpty ? 'DNS' : dnsName} · $dnsMs میلی‌ثانیه' : 'سریع‌ترین DoH خودکار انتخاب می‌شود', 'd_autodns', true),
        STile(
          icon: Icons.search_rounded,
          iconColor: const Color(0xFF5B5FE6),
          title: _scanning ? 'در حال جستجو...' : 'شروع جستجوی بهترین مسیر',
          subtitle: 'پارامترهای فرگمنت و DNS را با پینگ واقعی می‌سنجد',
          onTap: _scan,
        ),
      ]),
      const SizedBox(height: 14),
      SCard(children: [
        STile(
          icon: Icons.tune_rounded,
          iconColor: const Color(0xFF8E8E93),
          title: 'تنظیمات پیشرفته',
          trailing: Icon(_adv ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: const Color(0xFFFFA726), size: 28),
          onTap: () => setState(() => _adv = !_adv),
        ),
      ]),
      if (_adv) ...[
        const SizedBox(height: 14),
        SCard(children: [
          _sw(Icons.content_cut_rounded, const Color(0xFFB7791F), 'تقسیم بسته‌های دیگر', 'علاوه بر دست‌دهی TLS، چند بسته‌ی اول هر اتصال هم تکه می‌شود', 'd_split', false),
          _sw(Icons.bolt_rounded, const Color(0xFFB7791F), 'ارسال بسته‌های کمکی', 'بسته‌های تصادفی کوتاه برای گیج کردن DPI (برای UDP)', 'd_helper', false),
          _sw(Icons.shield_outlined, const Color(0xFFB7791F), 'سازگاری مرورگرها', 'QUIC بسته می‌شود تا مرورگرها روی TCP (قابل فرگمنت) بروند', 'd_browser', true),
          _sw(Icons.public_rounded, const Color(0xFFB7791F), 'پشتیبانی از IPv6', 'پیش‌فرض خاموش؛ فقط اگر شبکه‌ات IPv6 واقعی دارد روشن کن', 'd_ipv6', false),
        ]),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(26), border: Border.all(color: p.border.withOpacity(0.22))),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Column(children: [
              TextField(
                controller: _ext,
                style: TextStyle(color: p.text, fontSize: 15),
                decoration: const InputDecoration(labelText: 'DNS سایت‌های خارجی', border: OutlineInputBorder()),
                onChanged: (v) => Store.setStr('d_dns_ext', v.trim()),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _int,
                style: TextStyle(color: p.text, fontSize: 15),
                decoration: const InputDecoration(labelText: 'DNS سایت‌های داخلی', border: OutlineInputBorder()),
                onChanged: (v) => Store.setStr('d_dns_int', v.trim()),
              ),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 10, 22, 0),
          child: Text('تنظیمات پیشرفته از اتصال بعدی اعمال می‌شوند.', style: TextStyle(color: p.sub, fontSize: 13)),
        ),
      ],
    ]);
  }
}
