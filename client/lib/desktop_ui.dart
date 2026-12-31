part of 'pages.dart';

bool get _isDesktopOS => SimEnv.active ? !SimEnv.isAndroid : (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

class _OsTheme {
  const _OsTheme(this.c1, this.c2, this.icon, this.tag);
  final Color c1, c2;
  final IconData icon;
  final String tag;
}

_OsTheme get _osTheme => SimEnv.isWindows
    ? const _OsTheme(Color(0xFF0A84FF), Color(0xFF00E0FF), Icons.window_rounded, 'WINDOWS SECURE TUNNEL')
    : (SimEnv.isMac
        ? const _OsTheme(Color(0xFFB45CFF), Color(0xFFFF5C9E), Icons.laptop_mac_rounded, 'MACOS SECURE TUNNEL')
        : const _OsTheme(Color(0xFFFF8A1F), Color(0xFFFFD25A), Icons.terminal_rounded, 'LINUX SECURE TUNNEL'));

String get _osName => SimEnv.isWindows ? 'ویندوز' : (SimEnv.isMac ? 'مک' : 'لینوکس');

class DesktopSys {
  static const _winKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const _winName = 'NEXORA VPN';

  static String get _home => Platform.environment['HOME'] ?? '';
  static String get _linuxFile => '$_home/.config/autostart/nexora-vpn.desktop';
  static String get _macFile => '$_home/Library/LaunchAgents/com.nexora.vpn.plist';

  static Future<bool> autostartEnabled() async {
    try {
      if (Platform.isWindows) {
        final r = await Process.run('reg', ['query', _winKey, '/v', _winName]);
        return r.exitCode == 0;
      }
      if (Platform.isLinux) return File(_linuxFile).existsSync();
      if (Platform.isMacOS) return File(_macFile).existsSync();
    } catch (_) {}
    return false;
  }

  static Future<bool> setAutostart(bool on) async {
    final exe = Platform.resolvedExecutable;
    try {
      if (Platform.isWindows) {
        if (on) {
          final r = await Process.run('reg', ['add', _winKey, '/v', _winName, '/t', 'REG_SZ', '/d', '"$exe"', '/f']);
          return r.exitCode == 0;
        }
        await Process.run('reg', ['delete', _winKey, '/v', _winName, '/f']);
        return true;
      }
      if (Platform.isLinux) {
        final f = File(_linuxFile);
        if (on) {
          await f.parent.create(recursive: true);
          await f.writeAsString('[Desktop Entry]\nType=Application\nName=NEXORA VPN\nExec="$exe"\nX-GNOME-Autostart-enabled=true\n');
        } else if (f.existsSync()) {
          await f.delete();
        }
        return true;
      }
      if (Platform.isMacOS) {
        final f = File(_macFile);
        if (on) {
          await f.parent.create(recursive: true);
          await f.writeAsString('<?xml version="1.0" encoding="UTF-8"?>\n'
              '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
              '<plist version="1.0"><dict>\n'
              '<key>Label</key><string>com.nexora.vpn</string>\n'
              '<key>ProgramArguments</key><array><string>$exe</string></array>\n'
              '<key>RunAtLoad</key><true/>\n'
              '</dict></plist>\n');
        } else if (f.existsSync()) {
          await f.delete();
        }
        return true;
      }
    } catch (_) {}
    return false;
  }
}

String _fmtDur(int s) {
  String z(int n) => n.toString().padLeft(2, '0');
  return '${z(s ~/ 3600)}:${z((s % 3600) ~/ 60)}:${z(s % 60)}';
}

class DesktopHome extends StatefulWidget {
  const DesktopHome({super.key, required this.openSettings});
  final VoidCallback openSettings;

  @override
  State<DesktopHome> createState() => _DesktopHomeState();
}

class _DesktopHomeState extends State<DesktopHome> with SingleTickerProviderStateMixin {
  late final AnimationController _fx = AnimationController(vsync: this, duration: const Duration(seconds: 8))..repeat();
  static const int _n = 48;
  final List<double> _dl = List<double>.filled(_n, 0);
  final List<double> _ul = List<double>.filled(_n, 0);
  int _tab = 0;
  bool _autostart = false;
  bool _pinging = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    VpnService.I.status.addListener(_onStatus);
    Store.configs.addListener(_autoPing);
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoPing());
    DesktopSys.autostartEnabled().then((v) {
      if (mounted) setState(() => _autostart = v);
    });
  }

  @override
  void dispose() {
    VpnService.I.status.removeListener(_onStatus);
    Store.configs.removeListener(_autoPing);
    _fx.dispose();
    super.dispose();
  }

  void _onStatus() {
    final s = VpnService.I.status.value;
    _dl.removeAt(0);
    _ul.removeAt(0);
    _dl.add(s.phase == Phase.on ? s.downSpeed.toDouble() : 0);
    _ul.add(s.phase == Phase.on ? s.upSpeed.toDouble() : 0);
    if (mounted) setState(() {});
  }

  Future<void> _toggle() async {
    if (_busy) return;
    final v = VpnService.I;
    final ph = v.status.value.phase;
    if (ph == Phase.connecting) return;
    setState(() => _busy = true);
    try {
      if (ph == Phase.on) {
        await v.disconnect();
        return;
      }
      if (!mounted) return;
      final r = await ConnectGlobe.run(context, v.connect, _errText);
      if (!mounted) return;
      if (r != null) {
        _logConnFail('دسکتاپ / دکمه‌ی اتصال', r);
        nxNotifyConnectFail(r);
      } else {
        _logConnOk('دسکتاپ / دکمه‌ی اتصال');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _autoPinged = false;

  /// هنگام ورود: به‌محض رسیدن لیست سرورها، یک‌بار پینگ همه گرفته می‌شود (دکمه‌ی دستی هم هست).
  void _autoPing() {
    if (_autoPinged || !mounted || _pinging) return;
    if (Store.configs.value.isEmpty) return;
    if (VpnService.I.status.value.phase != Phase.off) return;
    if (VpnService.I.pingCache.values.any(Api.validPing)) {
      _autoPinged = true;
      return;
    }
    _autoPinged = true;
    unawaited(_pingAll());
  }

  Future<void> _pingAll() async {
    if (_pinging) return;
    final list = List<Map<String, dynamic>>.from(Store.configs.value);
    if (list.isEmpty) return;
    setState(() => _pinging = true);
    VpnService.I.cancelPings();
    var next = 0;
    Future<void> worker() async {
      while (mounted) {
        final i = next++;
        if (i >= list.length) return;
        final c = list[i];
        try {
          await VpnService.I.relayPing('${c['link']}', id: '${c['id']}');
        } catch (_) {}
      }
    }

    await Future.wait([for (var k = 0; k < 4; k++) worker()]);
    VpnService.I.pingCacheAt = DateTime.now();
    VpnService.I.pingCacheRev.value++;
    if (mounted) setState(() => _pinging = false);
  }

  BoxDecoration _card(P p, {Color? glow}) => BoxDecoration(
        color: p.card.withOpacity(0.92),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: (glow ?? p.border).withOpacity(glow == null ? 0.5 : 0.7)),
        boxShadow: glow == null ? null : [BoxShadow(color: glow.withOpacity(0.18), blurRadius: 40, spreadRadius: 1)],
      );

  Widget _tile(P p, IconData ic, String label, String value, Color c) {
    return Expanded(
      child: Container(
        height: 92,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: _card(p),
        child: Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(color: c.withOpacity(0.14), borderRadius: BorderRadius.circular(14)),
            child: Icon(ic, color: c, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(color: p.sub, fontSize: 12)),
              const SizedBox(height: 4),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontSize: 16, fontWeight: FontWeight.w800)),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _pingChip(P p) {
    return AnimatedBuilder(
      animation: Listenable.merge([VpnService.I.pingCacheRev, VpnService.I.connectedMs, VpnService.I.status]),
      builder: (context, _) {
        final cache = VpnService.I.pingCache;
        final connected = VpnService.I.status.value.phase == Phase.on;
        int? ms;
        if (connected) {
          // وقتی وصل هستیم فقط پینگ واقعی همین اتصال (از داخل تونل) نشان داده می‌شود؛ با لمس دوباره سنجیده می‌شود
          ms = VpnService.I.connectedMs.value;
        } else if (Store.serverId.isNotEmpty) {
          ms = cache[Store.serverId];
        } else {
          for (final v in cache.values) {
            if (Api.validPing(v) && (ms == null || v < ms)) ms = v;
          }
        }
        final ok = ms != null && Api.validPing(ms);
        final col = !ok ? p.sub : (ms! < 300 ? const Color(0xFF29E07F) : (ms < 800 ? Colors.amber : Colors.orange));
        final measuring = connected && VpnService.I.connectedMs.value == 0;
        return GestureDetector(
          onTap: connected ? () => VpnService.I.measureConnected(silent: true) : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(color: col.withOpacity(0.14), borderRadius: BorderRadius.circular(20), border: Border.all(color: col.withOpacity(0.5))),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.speed_rounded, size: 15, color: col),
                const SizedBox(width: 6),
                if (measuring)
                  SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: col))
                else
                  Text(ok ? 'PING $ms ms' : 'PING —', style: TextStyle(color: col, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1)),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _hero(P p, VpnStatus s) {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 14, 22, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        color: const Color(0x66071235),
        border: Border.all(color: kNxPanelEdge.withOpacity(0.5)),
      ),
      child: Stack(children: [
        const Positioned.fill(child: NxDotMap()),
        Column(children: [
          NxConnectCircle(phase: s.phase, size: 230, onTap: () => _toggle()),
          const SizedBox(height: 2),
          NxStatusPill(phase: s.phase),
          const NxTunnelStatus(),
          const SizedBox(height: 18),
          const NxStatsRow(),
        ]),
      ]),
    );
  }

  Widget _chart(P p) {
    return Container(
      height: 150,
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
      decoration: _card(p),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('سرعت لحظه‌ای', style: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w800)),
          const Spacer(),
          Container(width: 9, height: 9, decoration: const BoxDecoration(color: Color(0xFF33B5FF), shape: BoxShape.circle)),
          const SizedBox(width: 5),
          Text('دانلود', style: TextStyle(color: p.sub, fontSize: 12)),
          const SizedBox(width: 14),
          Container(width: 9, height: 9, decoration: const BoxDecoration(color: Color(0xFFFFB020), shape: BoxShape.circle)),
          const SizedBox(width: 5),
          Text('آپلود', style: TextStyle(color: p.sub, fontSize: 12)),
        ]),
        const SizedBox(height: 8),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: CustomPaint(
              size: Size.infinite,
              painter: _SpeedPainter(List<double>.from(_dl), List<double>.from(_ul), const Color(0xFF33B5FF), const Color(0xFFFFB020)),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _main(P p) {
    return ValueListenableBuilder<VpnStatus>(
      valueListenable: VpnService.I.status,
      builder: (context, s, _) {
        final on = s.phase == Phase.on;
        return ListView(padding: const EdgeInsets.only(bottom: 4), children: [
          Row(children: [
            Text('داشبورد', style: TextStyle(color: p.text, fontSize: 24, fontWeight: FontWeight.w900)),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [_osTheme.c1.withOpacity(0.32), _osTheme.c2.withOpacity(0.2)]),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _osTheme.c2.withOpacity(0.5)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_osTheme.icon, size: 15, color: _osTheme.c2),
                const SizedBox(width: 6),
                Text('نسخه‌ی $_osName', style: TextStyle(color: p.text, fontSize: 12, fontWeight: FontWeight.w800)),
              ]),
            ),
            const Spacer(),
            Tooltip(message: 'اعلان‌ها و آپدیت', child: NoticeBell(color: p.sub, size: 24, onTap: () => Navigator.push(context, adaptiveRoute((_) => const NoticesPage())))),
            IconButton(
              tooltip: 'تنظیمات کامل',
              onPressed: widget.openSettings,
              icon: Icon(Icons.settings_rounded, color: p.sub),
            ),
          ]),
          const SizedBox(height: 14),
          _hero(p, s),
          const SizedBox(height: 12),
          _chart(p),
        ]);
      },
    );
  }

  Widget _tabBtn(P p, int i, IconData ic, String t) {
    final sel = _tab == i;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _tab = i),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            color: sel ? p.accent.withOpacity(0.18) : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(ic, size: 18, color: sel ? p.accent2 : p.sub),
            const SizedBox(width: 6),
            Text(t, style: TextStyle(color: sel ? p.text : p.sub, fontSize: 13.5, fontWeight: FontWeight.w800)),
          ]),
        ),
      ),
    );
  }

  Widget _serverRow(P p, {required bool sel, required String title, required String trailing, required Color trailCol, required VoidCallback onTap, IconData? icon}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: sel ? p.accent.withOpacity(0.16) : p.bg.withOpacity(0.35),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: sel ? p.accent2.withOpacity(0.8) : p.border.withOpacity(0.35)),
          ),
          child: Row(children: [
            if (icon != null) ...[Icon(icon, color: p.accent2, size: 20), const SizedBox(width: 10)],
            Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w700))),
            const SizedBox(width: 8),
            Directionality(textDirection: TextDirection.ltr, child: Text(trailing, style: TextStyle(color: trailCol, fontSize: 12.5, fontWeight: FontWeight.w800))),
            if (sel) ...[const SizedBox(width: 8), Icon(Icons.check_circle_rounded, color: p.accent2, size: 18)],
          ]),
        ),
      ),
    );
  }

  Widget _servers(P p) {
    return ValueListenableBuilder<List<Map<String, dynamic>>>(
      valueListenable: Store.configs,
      builder: (context, list, _) => ValueListenableBuilder<VpnStatus>(
       valueListenable: VpnService.I.status,
       builder: (context, st, _) => ValueListenableBuilder<int>(
        valueListenable: VpnService.I.pingCacheRev,
        builder: (context, _, __) {
          final cache = VpnService.I.pingCache;
          final connId = Store.locTick && st.phase == Phase.on ? '${Store.config.value?['id'] ?? ''}' : '';
          final sorted = List<Map<String, dynamic>>.from(list)
            ..sort((a, b) {
              final x = cache['${a['id']}'] ?? -1, y = cache['${b['id']}'] ?? -1;
              final vx = Api.validPing(x), vy = Api.validPing(y);
              if (vx && vy) return x.compareTo(y);
              if (vx) return -1;
              if (vy) return 1;
              return 0;
            });
          return Column(children: [
            Row(children: [
              Expanded(child: Text('${list.length} سرور', style: TextStyle(color: p.sub, fontSize: 13))),
              TextButton.icon(
                onPressed: _pinging || list.isEmpty ? null : _pingAll,
                icon: _pinging
                    ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent2))
                    : Icon(Icons.speed_rounded, size: 18, color: p.accent2),
                label: Text(_pinging ? 'در حال تست...' : 'تست پینگ', style: TextStyle(color: p.accent2, fontWeight: FontWeight.w800)),
              ),
            ]),
            const SizedBox(height: 4),
            Expanded(
              child: ListView(children: [
                _serverRow(p,
                    sel: Store.serverId.isEmpty,
                    title: 'خودکار (کمترین پینگ)',
                    trailing: 'AUTO',
                    trailCol: p.accent2,
                    icon: Icons.auto_awesome_rounded,
                    onTap: () async {
                      await Store.setServerId('');
                      if (mounted) setState(() {});
                    }),
                for (final c in sorted)
                  () {
                    final ms = cache['${c['id']}'];
                    final ok = ms != null && Api.validPing(ms);
                    final txt = ms == null ? '—' : (ok ? '$ms ms' : 'timeout');
                    final col = ms == null ? p.sub : (!ok ? Colors.redAccent : (ms! < 300 ? const Color(0xFF29E07F) : (ms < 800 ? Colors.amber : Colors.orange)));
                    return _serverRow(p,
                        sel: Store.serverId == '${c['id']}' || connId == '${c['id']}',
                        title: cfgTitle(c),
                        trailing: txt,
                        trailCol: col,
                        onTap: () async {
                          await Store.setServerId('${c['id']}');
                          if (mounted) setState(() {});
                        });
                  }(),
                if (list.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text('هنوز کانفیگی دریافت نشده', style: TextStyle(color: p.sub))),
                  ),
              ]),
            ),
          ]);
        },
       ),
      ),
    );
  }

  Widget _switchRow(P p, IconData ic, String title, String sub, bool value, ValueChanged<bool> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        decoration: BoxDecoration(color: p.bg.withOpacity(0.35), borderRadius: BorderRadius.circular(16), border: Border.all(color: p.border.withOpacity(0.35))),
        child: Row(children: [
          Icon(ic, color: p.accent2, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w800)),
              const SizedBox(height: 3),
              Text(sub, style: TextStyle(color: p.sub, fontSize: 11.5, height: 1.5)),
            ]),
          ),
          Switch(value: value, activeColor: p.accent2, onChanged: onChanged),
        ]),
      ),
    );
  }

  Widget _portRow(P p, String label, String addr) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        decoration: BoxDecoration(color: p.bg.withOpacity(0.35), borderRadius: BorderRadius.circular(14), border: Border.all(color: p.border.withOpacity(0.35))),
        child: Row(children: [
          Text(label, style: TextStyle(color: p.sub, fontSize: 12.5)),
          const Spacer(),
          Directionality(textDirection: TextDirection.ltr, child: Text(addr, style: TextStyle(color: p.text, fontSize: 13, fontWeight: FontWeight.w700))),
          IconButton(
            tooltip: 'کپی',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: addr));
              snack(context, 'کپی شد: $addr');
            },
            icon: Icon(Icons.copy_rounded, size: 17, color: p.accent2),
          ),
        ]),
      ),
    );
  }

  List<Widget> _osTools(P p) {
    if (Platform.isWindows) {
      return [
        _actionRow(p, Icons.settings_ethernet_rounded, 'باز کردن تنظیمات پروکسی ویندوز', () => Process.run('cmd', ['/c', 'start', '', 'ms-settings:network-proxy'])),
        _cmdRow(p, 'PowerShell', r'$env:HTTP_PROXY="http://127.0.0.1:10809"; $env:HTTPS_PROXY="http://127.0.0.1:10809"'),
        _cmdRow(p, 'CMD', 'set HTTP_PROXY=http://127.0.0.1:10809 && set HTTPS_PROXY=http://127.0.0.1:10809'),
      ];
    }
    if (Platform.isMacOS) {
      return [
        _actionRow(p, Icons.settings_ethernet_rounded, 'باز کردن تنظیمات شبکه‌ی مک', () => Process.run('open', ['x-apple.systempreferences:com.apple.Network-Settings.extension'])),
        _cmdRow(p, 'Terminal', 'export http_proxy=http://127.0.0.1:10809 https_proxy=http://127.0.0.1:10809 all_proxy=socks5://127.0.0.1:10808'),
        _cmdRow(p, 'networksetup', 'networksetup -setwebproxy Wi-Fi 127.0.0.1 10809 && networksetup -setsecurewebproxy Wi-Fi 127.0.0.1 10809'),
      ];
    }
    return [
      _cmdRow(p, 'Terminal', 'export http_proxy=http://127.0.0.1:10809 https_proxy=http://127.0.0.1:10809 all_proxy=socks5://127.0.0.1:10808'),
      _cmdRow(p, 'GNOME', "gsettings set org.gnome.system.proxy mode 'manual' && gsettings set org.gnome.system.proxy.socks host '127.0.0.1' && gsettings set org.gnome.system.proxy.socks port 10808"),
      _cmdRow(p, 'GNOME off', "gsettings set org.gnome.system.proxy mode 'none'"),
    ];
  }

  Widget _actionRow(P p, IconData ic, String label, Future<Object?> Function() run) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () async {
          try {
            await run();
          } catch (_) {
            if (mounted) snack(context, 'باز نشد');
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [_osTheme.c1.withOpacity(0.22), _osTheme.c2.withOpacity(0.1)]),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _osTheme.c2.withOpacity(0.45)),
          ),
          child: Row(children: [
            Icon(ic, color: _osTheme.c2, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(label, style: TextStyle(color: p.text, fontSize: 13, fontWeight: FontWeight.w800))),
            Icon(Icons.open_in_new_rounded, size: 16, color: p.sub),
          ]),
        ),
      ),
    );
  }

  Widget _cmdRow(P p, String label, String cmd) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
        decoration: BoxDecoration(color: p.bg.withOpacity(0.35), borderRadius: BorderRadius.circular(14), border: Border.all(color: p.border.withOpacity(0.35))),
        child: Row(children: [
          Text('کپی دستور $label', style: TextStyle(color: p.sub, fontSize: 12.5)),
          const Spacer(),
          IconButton(
            tooltip: 'کپی',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: cmd));
              snack(context, 'دستور کپی شد');
            },
            icon: Icon(Icons.copy_rounded, size: 17, color: p.accent2),
          ),
        ]),
      ),
    );
  }

  Widget _osSettings(P p) {
    final proxyName = SimEnv.isWindows ? 'پروکسی ویندوز' : (SimEnv.isMac ? 'پروکسی شبکه‌ی مک' : 'پروکسی دسکتاپ (GNOME / KDE)');
    final startName = SimEnv.isWindows ? 'اجرا همراه با ویندوز' : (SimEnv.isMac ? 'اجرا همراه با ورود به مک' : 'اجرا همراه با ورود به سیستم');
    return ListView(children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text('تنظیمات مخصوص $_osName', style: TextStyle(color: p.text, fontSize: 15, fontWeight: FontWeight.w900)),
      ),
      _switchRow(p, Icons.flash_on_rounded, 'اتصال خودکار', 'هنگام باز شدن برنامه، پینگ همه‌ی سرورها گرفته می‌شود و به کمترین وصل می‌شود', Store.getBool('autoConnect', false), (v) async {
        await Store.setBool('autoConnect', v);
        if (mounted) setState(() {});
      }),
      _switchRow(p, Icons.rocket_launch_rounded, startName, 'برنامه بعد از روشن شدن سیستم خودش اجرا می‌شود', _autostart, (v) async {
        final ok = await DesktopSys.setAutostart(v);
        if (!mounted) return;
        if (!ok) snack(context, 'تغییر اجرای خودکار ممکن نشد');
        final now = await DesktopSys.autostartEnabled();
        if (mounted) setState(() => _autostart = now);
      }),
      _switchRow(p, Icons.public_rounded, 'تنظیم $proxyName', 'روشن: همه‌ی برنامه‌های سیستم از VPN رد می‌شوند.\nخاموش: فقط برنامه‌هایی که پروکسی محلی را دستی بدهی', Store.getBool('sysProxy', true), (v) async {
        await Store.setBool('sysProxy', v);
        if (mounted) setState(() {});
        if (mounted && VpnService.I.status.value.phase == Phase.on) snack(context, 'تغییر از اتصال بعدی اعمال می‌شود');
      }),
      _switchRow(p, Icons.notifications_active_rounded, 'اعلان اتصال', 'بعد از وصل شدن، کارت اطلاعات اتصال نمایش داده شود', Store.getBool('notif', true), (v) async {
        await Store.setBool('notif', v);
        if (mounted) setState(() {});
      }),
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: OutlinedButton.icon(
          onPressed: () async {
            await Navigator.push(context, adaptiveRoute((_) => const TunnelPage()));
            if (mounted) setState(() {});
          },
          icon: const Icon(Icons.call_split_rounded, size: 18),
          label: Text('تونل‌سازی جداگانه · ${AppTunnel.modeLabel}'),
        ),
      ),
      const SizedBox(height: 4),
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text('پروکسی محلی (برای برنامه‌هایی که پروکسی دستی می‌خواهند)', style: TextStyle(color: p.sub, fontSize: 12)),
      ),
      _portRow(p, 'HTTP', '127.0.0.1:10809'),
      _portRow(p, 'SOCKS5', '127.0.0.1:10808'),
      const SizedBox(height: 8),
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text('ابزارهای مخصوص $_osName', style: TextStyle(color: p.sub, fontSize: 12)),
      ),
      ..._osTools(p),
      const SizedBox(height: 8),
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text('ظاهر', style: TextStyle(color: p.sub, fontSize: 12)),
      ),
      ValueListenableBuilder<ThemeMode>(
        valueListenable: Store.themeMode,
        builder: (context, m, _) => Row(children: [
          for (final e in const [
            [ThemeMode.dark, 'تیره', Icons.dark_mode_rounded],
            [ThemeMode.light, 'روشن', Icons.light_mode_rounded],
            [ThemeMode.system, 'سیستم', Icons.desktop_windows_rounded],
          ])
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => Store.setTheme(e[0] as ThemeMode),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      color: m == e[0] ? p.accent.withOpacity(0.2) : p.bg.withOpacity(0.35),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: m == e[0] ? p.accent2 : p.border.withOpacity(0.35)),
                    ),
                    child: Column(children: [
                      Icon(e[2] as IconData, size: 19, color: m == e[0] ? p.accent2 : p.sub),
                      const SizedBox(height: 4),
                      Text(e[1] as String, style: TextStyle(color: m == e[0] ? p.text : p.sub, fontSize: 12, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 14),
      OutlinedButton.icon(
        onPressed: widget.openSettings,
        icon: const Icon(Icons.tune_rounded, size: 18),
        label: const Text('تنظیمات کامل برنامه'),
      ),
    ]);
  }

  Widget _side(P p) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _card(p),
      child: Column(children: [
        Expanded(child: _osSettings(p)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final t = _osTheme;
    return DecoratedBox(
      decoration: const BoxDecoration(),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 14, 14, 14),
        child: Row(children: [
          Expanded(
            child: _main(p),
          ),
          const SizedBox(width: 14),
          SizedBox(width: 380, child: _side(p)),
        ]),
      ),
    );
  }
}

class _SpeedPainter extends CustomPainter {
  _SpeedPainter(this.dl, this.ul, this.c1, this.c2);
  final List<double> dl, ul;
  final Color c1, c2;

  @override
  void paint(Canvas canvas, Size size) {
    var mx = 1.0;
    for (final v in dl) {
      if (v > mx) mx = v;
    }
    for (final v in ul) {
      if (v > mx) mx = v;
    }

    final grid = Paint()
      ..color = c1.withOpacity(0.08)
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    void line(List<double> d, Color c) {
      final path = Path();
      for (var i = 0; i < d.length; i++) {
        final x = size.width * i / (d.length - 1);
        final y = size.height - (d[i] / mx) * (size.height - 8) - 4;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      final fill = Path.from(path)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(fill, Paint()..color = c.withOpacity(0.13));
      canvas.drawPath(
        path,
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeJoin = StrokeJoin.round,
      );
    }

    line(dl, c1);
    line(ul, c2);
  }

  @override
  bool shouldRepaint(covariant _SpeedPainter old) => true;
}

class _RingsPainter extends CustomPainter {
  _RingsPainter(this.t, this.c1, this.c2, this.on, this.connecting);
  final double t;
  final Color c1, c2;
  final bool on, connecting;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final rect = Rect.fromCircle(center: c, radius: r - 6);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = c1.withOpacity(0.22);
    canvas.drawCircle(c, r - 6, base);
    canvas.drawCircle(c, r * 0.78, base);
    final tick = Paint()
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..color = c2.withOpacity(0.5);
    const n = 72;
    for (var i = 0; i < n; i++) {
      final a = (i / n) * math.pi * 2 + t * math.pi * 2 * 0.15;
      final long = i % 6 == 0;
      final r1 = r - 6, r2 = r - (long ? 16 : 11);
      canvas.drawLine(c + Offset(math.cos(a), math.sin(a)) * r1, c + Offset(math.cos(a), math.sin(a)) * r2, tick);
    }
    final speed = connecting ? 3.0 : 1.0;
    final sweep = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(colors: [c1.withOpacity(0), c1, c2], stops: const [0, 0.85, 1], transform: GradientRotation(t * math.pi * 2 * speed)).createShader(rect);
    canvas.drawArc(Rect.fromCircle(center: c, radius: r * 0.78), t * math.pi * 2 * speed, math.pi * 1.1, false, sweep);
    final sweep2 = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = c2.withOpacity(0.7);
    canvas.drawArc(Rect.fromCircle(center: c, radius: r * 0.66), -t * math.pi * 2 * speed * 1.4, math.pi * 0.5, false, sweep2);
    if (on) {
      for (var k = 0; k < 3; k++) {
        final ph = (t * 2 + k / 3) % 1.0;
        final rr = r * 0.4 + r * 0.55 * ph;
        canvas.drawCircle(
          c,
          rr,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = c1.withOpacity((1 - ph) * 0.4),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RingsPainter old) => true;
}
