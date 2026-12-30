import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'intro_page.dart';
import 'nexora_logo.dart';
import 'store.dart';
import 'vpn_service.dart';

const Color _green = Color(0xFF29E07F);
const Color _amber = Color(0xFFFFC53D);
const Color _red = Color(0xFFFF5A5F);
const Color _blue = Color(0xFF2F7BFF);
const Color _cyan = Color(0xFF52D6FF);

String homeHms(int t) => '${(t ~/ 3600).toString().padLeft(2, '0')}:${((t % 3600) ~/ 60).toString().padLeft(2, '0')}:${(t % 60).toString().padLeft(2, '0')}';

String homeProtocolLabel() {
  final e = VpnService.I.lastEngine;
  if (e.startsWith('sing-box')) {
    final m = RegExp(r'\((.*)\)').firstMatch(e);
    return m == null ? 'sing-box' : 'sing-box · ${m.group(1)}';
  }
  if (e == 'direct') return 'Direct';
  return 'V2Ray';
}

class PowerToggle extends StatefulWidget {
  const PowerToggle({super.key, required this.on, required this.busy, required this.onChanged, this.width = 300, this.height = 124});
  final bool on;
  final bool busy;
  final ValueChanged<bool> onChanged;
  final double width;
  final double height;

  @override
  State<PowerToggle> createState() => _PowerToggleState();
}

class _PowerToggleState extends State<PowerToggle> {
  bool _pending = false;
  double _dx = 0;
  Timer? _timer;

  @override
  void didUpdateWidget(covariant PowerToggle old) {
    super.didUpdateWidget(old);
    if (_pending && old.busy && !widget.busy && !widget.on) {
      _timer?.cancel();
      _pending = false;
    }
    if (widget.on) _pending = false;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _connect() {
    _timer?.cancel();
    setState(() => _pending = true);
    _timer = Timer(const Duration(seconds: 6), () {
      if (mounted && _pending && !widget.busy && !widget.on) setState(() => _pending = false);
    });
    widget.onChanged(true);
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.on;
    final working = widget.busy || _pending;
    final right = on || working;
    final glow = on ? _green : (working ? _amber : _blue);
    final edge = on ? _green : (working ? _amber : _cyan);
    final h = widget.height;
    final k = h - 18;
    return RepaintBoundary(
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: working ? null : () => on ? widget.onChanged(false) : _connect(),
          onHorizontalDragStart: (_) => _dx = 0,
          onHorizontalDragUpdate: (d) => _dx += d.delta.dx,
          onHorizontalDragEnd: (_) {
            if (working) return;
            if (_dx > 18 && !on) _connect();
            if (_dx < -18 && on) widget.onChanged(false);
            _dx = 0;
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            width: widget.width,
            height: h,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(h / 2),
              gradient: const LinearGradient(colors: [Color(0xFF0E1A3F), Color(0xFF060C24)]),
              border: Border.all(color: edge.withOpacity(0.85), width: 2.2),
              boxShadow: [
                BoxShadow(color: glow.withOpacity(0.5), blurRadius: 30, spreadRadius: 1),
                BoxShadow(color: glow.withOpacity(0.22), blurRadius: 60, spreadRadius: 6),
              ],
            ),
            child: Stack(alignment: Alignment.center, children: [
              if (!right)
                Positioned(
                  right: 26,
                  child: Icon(Icons.keyboard_double_arrow_right_rounded, color: Colors.white.withOpacity(0.28), size: h * 0.36),
                ),
              if (on)
                Positioned(
                  left: 30,
                  child: Text('ON', style: TextStyle(color: Colors.white.withOpacity(0.35), fontSize: h * 0.2, fontWeight: FontWeight.w800, letterSpacing: 2)),
                ),
              AnimatedAlign(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                alignment: right ? Alignment.centerRight : Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 260),
                    width: k,
                    height: k,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        center: const Alignment(-0.3, -0.35),
                        colors: on
                            ? const [Color(0xFF5BF0A5), Color(0xFF0FA862)]
                            : working
                                ? const [Color(0xFFFFE08A), Color(0xFFE59A00)]
                                : const [Color(0xFF7FE0FF), Color(0xFF1E6BFF)],
                      ),
                      border: Border.all(color: Colors.white.withOpacity(0.85), width: 2.5),
                      boxShadow: [BoxShadow(color: glow.withOpacity(0.85), blurRadius: 26, spreadRadius: 2)],
                    ),
                    child: working
                        ? Padding(padding: EdgeInsets.all(k * 0.3), child: const CircularProgressIndicator(strokeWidth: 3.5, color: Colors.white))
                        : Icon(Icons.power_settings_new_rounded, color: Colors.white, size: k * 0.52),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class ModernHome extends StatelessWidget {
  const ModernHome({
    super.key,
    required this.phase,
    required this.onToggle,
    required this.openSettings,
    required this.onPremium,
    required this.openLocations,
    required this.onRefresh,
    this.extras = const [],
  });

  final Phase phase;
  final ValueChanged<bool> onToggle;
  final VoidCallback openSettings;
  final VoidCallback onPremium;
  final VoidCallback openLocations;
  final Future<void> Function() onRefresh;
  final List<Widget> extras;

  BoxDecoration _glass(P p, {Color? glow}) => BoxDecoration(
        color: p.card.withOpacity(0.78),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: (glow ?? p.border).withOpacity(glow == null ? 0.4 : 0.85), width: glow == null ? 1 : 1.6),
        boxShadow: glow == null ? null : [BoxShadow(color: glow.withOpacity(0.25), blurRadius: 22)],
      );

  Widget _round(P p, IconData ic, Color c, VoidCallback onTap) => InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(shape: BoxShape.circle, color: p.card.withOpacity(0.8), border: Border.all(color: p.border.withOpacity(0.5))),
          child: Icon(ic, color: c, size: 25),
        ),
      );

  Widget _header(P p) => Directionality(
        textDirection: TextDirection.ltr,
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(children: [
            TourTarget('home.menu', _round(p, Icons.settings_rounded, Colors.white, openSettings)),
            const Spacer(),
            const NexoraMark(size: 40),
            const SizedBox(width: 10),
            Text('Nexora', style: TextStyle(color: p.text, fontSize: 28, fontWeight: FontWeight.w800)),
            const Spacer(),
            TourTarget('home.premium', _round(p, Icons.workspace_premium_rounded, const Color(0xFFFFC53D), onPremium)),
          ]),
        ),
      );

  Widget _status(P p, bool on, bool busy) => ValueListenableBuilder<int>(
        valueListenable: VpnService.I.health,
        builder: (_, hl, __) {
          final bad = on && hl == 2;
          final c = bad ? _red : on ? _green : busy ? _amber : p.sub;
          final t = bad ? 'UNSTABLE' : on ? 'CONNECTED' : busy ? 'CONNECTING…' : 'DISCONNECTED';
          return Directionality(
            textDirection: TextDirection.ltr,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Container(width: 13, height: 13, decoration: BoxDecoration(shape: BoxShape.circle, color: c, boxShadow: [BoxShadow(color: c.withOpacity(0.7), blurRadius: 10)])),
              const SizedBox(width: 10),
              Text(t, style: TextStyle(color: p.text, fontSize: 19, fontWeight: FontWeight.w600, letterSpacing: 0.6)),
            ]),
          );
        },
      );

  Widget _server(P p) => ValueListenableBuilder<Map<String, dynamic>?>(
        valueListenable: Store.config,
        builder: (context, cfg, _) {
          final sid = Store.serverId;
          final auto = cfg == null || sid.isEmpty || sid.startsWith('loc:');
          final code = cfg == null ? '' : '${cfg['code'] ?? ''}';
          final title = auto ? 'خودکار' : cfgTitle(cfg);
          return GestureDetector(
            onTap: openLocations,
            behavior: HitTestBehavior.opaque,
            child: Container(
              height: 84,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: p.card.withOpacity(0.78),
                borderRadius: BorderRadius.circular(42),
                border: Border.all(color: p.accent2.withOpacity(0.85), width: 1.8),
                boxShadow: [BoxShadow(color: p.accent2.withOpacity(0.28), blurRadius: 22)],
              ),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Row(children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(color: p.accent.withOpacity(0.16), borderRadius: BorderRadius.circular(18)),
                    child: Icon(Icons.dns_rounded, color: p.accent2, size: 30),
                  ),
                  Expanded(
                    child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Flexible(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Text('سرور', style: TextStyle(color: p.accent2, fontSize: 13)),
                          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontSize: 21, fontWeight: FontWeight.w800)),
                        ]),
                      ),
                      const SizedBox(width: 12),
                      Icon(Icons.keyboard_arrow_down_rounded, color: p.sub, size: 26),
                    ]),
                  ),
                  Container(
                    width: 54,
                    height: 54,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: p.accent.withOpacity(0.16)),
                    child: !auto && code.length == 2
                        ? Text(flagOf(code), style: const TextStyle(fontSize: 28))
                        : Icon(Icons.public_rounded, color: p.accent2, size: 32),
                  ),
                ]),
              ),
            ),
          );
        },
      );

  Widget _stat(P p, IconData ic, String label, String value) => Expanded(
        child: Container(
          height: 80,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: _glass(p),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Row(children: [
              Icon(ic, color: p.accent2, size: 36),
              const SizedBox(width: 14),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(label, style: TextStyle(color: p.accent2, fontSize: 14)),
                  const SizedBox(height: 2),
                  Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w700)),
                ]),
              ),
            ]),
          ),
        ),
      );

  Widget _info(P p, IconData ic, Color c, String title, String sub, {Color? subColor}) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: _glass(p),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(children: [
            Icon(ic, color: c, size: 38),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(title, textDirection: TextDirection.rtl, style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text(sub, textDirection: TextDirection.rtl, style: TextStyle(color: subColor ?? p.accent2.withOpacity(0.85), fontSize: 14.5)),
              ]),
            ),
          ]),
        ),
      );

  Widget _connectedBlock(P p) => ValueListenableBuilder<VpnStatus>(
        valueListenable: VpnService.I.status,
        builder: (_, st, __) => ValueListenableBuilder<int>(
          valueListenable: VpnService.I.health,
          builder: (_, hl, __) {
            final bad = hl == 2;
            final chk = hl == 0;
            return Column(children: [
              const SizedBox(height: 14),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(homeHms(st.seconds), style: TextStyle(color: p.text, fontSize: 56, fontWeight: FontWeight.w800, letterSpacing: 2)),
              ),
              const SizedBox(height: 18),
              Row(children: [
                _stat(p, Icons.download_rounded, 'دانلود', fmtBytes(st.down)),
                const SizedBox(width: 12),
                _stat(p, Icons.upload_rounded, 'آپلود', fmtBytes(st.up)),
              ]),
              _info(p, Icons.verified_user_rounded, bad ? _red : p.accent2, 'وضعیت اتصال', bad ? 'اتصال ناپایدار' : chk ? 'در حال بررسی اتصال…' : 'اتصال پایدار و ایمن', subColor: bad ? _red : null),
              _info(p, Icons.bolt_rounded, p.accent2, 'مدت اتصال', homeHms(st.seconds)),
              _info(p, Icons.signal_cellular_alt_rounded, p.accent2, 'نوع پروتکل', homeProtocolLabel()),
            ]);
          },
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final on = phase == Phase.on;
    final busy = phase == Phase.connecting;
    final w = MediaQuery.sizeOf(context).width;
    final tw = (w - 60).clamp(260.0, 340.0);
    return Stack(children: [
      Positioned.fill(child: IgnorePointer(child: _GreenGlow(on: on))),
      Positioned.fill(child: RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
        cacheExtent: 2400,
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
        children: [
          _header(p),
          const SizedBox(height: 34),
          Center(child: TourTarget('home.connect', PowerToggle(on: on, busy: busy, onChanged: onToggle, width: tw, height: tw * 0.42))),
          const SizedBox(height: 20),
          TourTarget('home.status', _status(p, on, busy)),
          TourTarget(
            'home.features',
            AnimatedSize(
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: on ? _connectedBlock(p) : const SizedBox(width: double.infinity, height: 14),
            ),
          ),
          const SizedBox(height: 14),
          TourTarget('home.server', _server(p)),
          if (extras.isNotEmpty) const SizedBox(height: 10),
          ...extras,
        ],
      ),
    )),
    ]);
  }
}

class _GreenGlow extends StatefulWidget {
  const _GreenGlow({required this.on});
  final bool on;

  @override
  State<_GreenGlow> createState() => _GreenGlowState();
}

class _GreenGlowState extends State<_GreenGlow> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 7));

  @override
  void initState() {
    super.initState();
    if (widget.on) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _GreenGlow old) {
    super.didUpdateWidget(old);
    if (widget.on && !_c.isAnimating) _c.repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeOut,
      opacity: widget.on ? 1 : 0,
      onEnd: () {
        if (!widget.on) _c.stop();
      },
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, __) {
            final t = Curves.easeInOut.transform(_c.value);
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(-0.5 + t, -0.55 + 0.35 * t),
                  radius: 0.95 + 0.25 * t,
                  colors: [_green.withOpacity(0.2 + 0.12 * t), _green.withOpacity(0.07 + 0.04 * t), Colors.transparent],
                  stops: const [0, 0.55, 1],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
