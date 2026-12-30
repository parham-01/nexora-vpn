import 'package:flutter/material.dart';
import 'cores.dart';
import 'direct_engine.dart';
import 'direct_settings_page.dart';
import 'store.dart';
import 'vpn_service.dart';
import 'widgets.dart';
import 'pages.dart' show adaptiveRoute, snack;

class _Eng {
  final String id, name, desc;
  final IconData icon;
  final Color color;
  final String state; // ready | soon
  const _Eng(this.id, this.name, this.desc, this.icon, this.color, this.state);
}

const List<_Eng> _engines = [
  _Eng('auto', 'خودکار (پیشنهادی)', 'بهترین هسته و سریع‌ترین مسیر را خودش انتخاب می‌کند', Icons.auto_awesome_rounded, Color(0xFF29E07F), 'ready'),
  _Eng('xray', 'Xray', 'VLESS، VMess، Trojan، Reality · کانفیگ و اشتراک خودتان', Icons.flight_takeoff_rounded, Color(0xFF5B5FE6), 'ready'),
  _Eng('direct', 'Direct', 'بدون سرور، عبور مستقیم از فیلتر (DPI)', Icons.navigation_outlined, Color(0xFF30D158), 'ready'),
];

class EnginesPage extends StatefulWidget {
  const EnginesPage({super.key});

  @override
  State<EnginesPage> createState() => _EnginesPageState();
}

class _EnginesPageState extends State<EnginesPage> {
  String get _cur => Store.getStr('engine').isEmpty ? 'auto' : Store.getStr('engine');

  Future<void> _select(_Eng e) async {
    if (e.state == 'soon') {
      snack(context, 'هسته‌ی ${e.name} هنوز داخل این نسخه نیست');
      return;
    }
    if (VpnService.I.status.value.phase != Phase.off) {
      snack(context, 'اول اتصال فعلی را قطع کن، بعد موتور را عوض کن');
      return;
    }
    await Store.setStr('engine', e.id);
    Store.applySelection();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    return SettingsScaffold(title: 'هسته‌ها', children: [
      const SSection('انتخاب هسته'),
      SCard(children: [
        for (final e in _engines)
          STile(
            icon: e.icon,
            iconColor: e.state == 'soon' ? p.sub.withOpacity(0.55) : e.color,
            title: e.name,
            subtitle: e.state == 'soon' ? '${e.desc}\nبه‌زودی' : e.desc,
            onTap: () => _select(e),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              GestureDetector(
                onTap: () {
                  if (e.id == 'direct') {
                    Navigator.push(context, adaptiveRoute((_) => const DirectSettingsPage())).then((_) {
                      if (mounted) setState(() {});
                    });
                  } else {
                    snack(context, 'تنظیمات ${e.name} در این نسخه نیست');
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(Icons.settings_outlined, color: p.sub, size: 26),
                ),
              ),
              Icon(_cur == e.id ? Icons.radio_button_checked : Icons.radio_button_off, color: _cur == e.id ? p.accent2 : p.sub, size: 26),
            ]),
          ),
      ]),
      const SSection('هسته‌های داخل برنامه'),
      ValueListenableBuilder<int>(
        valueListenable: Cores.rev,
        builder: (_, __, ___) => SCard(children: [
          for (final c in Cores.all)
            STile(
              icon: Icons.memory_rounded,
              iconColor: p.accent2,
              title: c.name,
              subtitle: '${c.note}\nبدون حساب و لاگین؛ با لینک کانفیگ خودکار انتخاب می‌شود',
              trailing: Icon(Icons.check_circle_rounded, color: p.accent2, size: 24),
            ),
        ]),
      ),
    ]);
  }
}
