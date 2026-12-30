// بخش Proton VPN: ورود (SRP)، دریافت سرورهای رایگان، ساخت WireGuard و پینگ واقعی
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:bcrypt/bcrypt.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'backend.dart';
import 'main.dart';

final _rnd = Random.secure();
Uint8List _random(int n) => Uint8List.fromList(List.generate(n, (_) => _rnd.nextInt(256)));
List<int> _cat(List<List<int>> l) => [for (final x in l) ...x];

// ───────── SRP (نسخه‌ی پروتون: اعداد little-endian، ۲۰۴۸ بیت) ─────────
BigInt _int(List<int> b) => b.reversed.fold(BigInt.zero, (a, x) => (a << 8) | BigInt.from(x));
Uint8List _bytes(BigInt v) => Uint8List.fromList(List.generate(256, (i) => ((v >> (8 * i)) & BigInt.from(255)).toInt()));

Future<List<int>> _expand(List<int> d) async => [
      for (var i = 0; i < 4; i++) ...(await Sha512().hash([...d, i])).bytes
    ];

String _bcrypt64(List<int> d) {
  const a = './ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  final out = StringBuffer();
  var buf = 0, bits = 0;
  for (final x in d) {
    buf = ((buf << 8) | x) & 0xffffff;
    bits += 8;
    while (bits >= 6) {
      bits -= 6;
      out.write(a[(buf >> bits) & 63]);
    }
  }
  if (bits > 0) out.write(a[(buf << (6 - bits)) & 63]);
  return out.toString();
}

class ProtonApi {
  ProtonApi(this.appVersion);
  final String appVersion;
  static const _base = 'https://vpn-api.proton.me';
  String _uid = '', _token = '';

  Future<String> _raw(String method, String path, [Object? body]) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    c.userAgent = 'ProtonVPN/4 (Linux)';
    try {
      final r = await c.openUrl(method, Uri.parse('$_base$path'));
      r.headers.set('x-pm-appversion', appVersion);
      r.headers.set('accept', 'application/vnd.protonmail.v1+json');
      if (_uid.isNotEmpty) r.headers.set('x-pm-uid', _uid);
      if (_token.isNotEmpty) r.headers.set('authorization', 'Bearer $_token');
      if (body != null) {
        r.headers.set('content-type', 'application/json');
        r.add(utf8.encode(jsonEncode(body)));
      }
      final res = await r.close().timeout(const Duration(seconds: 30));
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 60));
      if (res.statusCode >= 400) {
        var code = 0, msg = 'HTTP ${res.statusCode}';
        try {
          final j = jsonDecode(text) as Map;
          code = (j['Code'] as num?)?.toInt() ?? 0;
          msg = '${j['Error'] ?? msg}';
        } catch (_) {}
        if (code == 9001) throw Exception('پروتون تأیید انسانی (CAPTCHA) خواست. یک بار در مرورگر با همین اینترنت وارد account.proton.me شو، یا VPN/آی‌پی را عوض کن و دوباره امتحان کن.');
        if (code == 8002) throw Exception('ایمیل یا رمز اکانت Proton اشتباه است (رمز Proton، نه رمز جیمیل).');
        if (code == 5002 || code == 5003) throw Exception('نسخه‌ی API رد شد؛ مقدار «App version» را به‌روز کن. ($msg)');
        throw Exception('Proton: $msg ($code)');
      }
      return text;
    } on SocketException {
      throw Exception('به سرور Proton وصل نشد؛ اگر فیلتر است VPN را روشن کن');
    } on TimeoutException {
      throw Exception('Proton جواب نداد (timeout)');
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _json(String method, String path, [Object? body]) async =>
      (jsonDecode(await _raw(method, path, body)) as Map).cast<String, dynamic>();

  Future<void> login(String user, String password, String totp) async {
    final s = await _json('POST', '/auth/v4/sessions', {});
    _uid = '${s['UID']}';
    _token = '${s['AccessToken']}';
    final info = await _json('POST', '/core/v4/auth/info', {'Username': user});
    final modText = RegExp(r'\n\r?\n([A-Za-z0-9+/=\s]+?)\n-----BEGIN PGP SIGNATURE').firstMatch('${info['Modulus']}')?.group(1);
    if (modText == null) throw Exception('پاسخ ورود Proton ناشناخته است');
    final modulus = base64.decode(modText.replaceAll(RegExp(r'\s'), ''));
    final n = _int(modulus);
    if (n.bitLength != 2048 || n % BigInt.from(8) != BigInt.from(3)) throw Exception('Modulus نامعتبر');

    final salt = [...base64.decode('${info['Salt']}'), ...utf8.encode('proton')];
    final h = BCrypt.hashpw(password, '\$2a\$10\$${_bcrypt64(salt).substring(0, 22)}');
    final x = _int(await _expand([...utf8.encode('\$2y\$10\$${h.substring(7)}'), ...modulus]));

    final g = BigInt.two, n1 = n - BigInt.one;
    final k = _int(await _expand([..._bytes(g), ...modulus])) % n;
    final a = _int(_random(256)) % (n1 - BigInt.from(4096)) + BigInt.from(4096);
    final aPub = _bytes(g.modPow(a, n));
    final bPub = base64.decode('${info['ServerEphemeral']}');
    final b = _int(bPub);
    if (b % n == BigInt.zero) throw Exception('پاسخ سرور نامعتبر');
    final u = _int(await _expand([...aPub, ...bPub]));
    final base = (b - k * g.modPow(x, n)) % n;
    final shared = _bytes(base.modPow((u * x + a) % n1, n));
    final proof = await _expand([...aPub, ...bPub, ...shared]);
    final r = await _json('POST', '/core/v4/auth', {
      'Username': user,
      'ClientEphemeral': base64.encode(aPub),
      'ClientProof': base64.encode(proof),
      'SRPSession': info['SRPSession'],
    });
    final expected = base64.encode(await _expand([...aPub, ...proof, ...shared]));
    if ('${r['ServerProof']}' != expected) throw Exception('هویت سرور Proton تأیید نشد');
    _uid = '${r['UID'] ?? _uid}';
    _token = '${r['AccessToken'] ?? _token}';
    final two = r['TwoFactor'] is Map ? ((r['TwoFactor']['Enabled'] as num?)?.toInt() ?? 0) : 0;
    if (two != 0) {
      if (two & 1 == 0) throw Exception('فقط تأیید دومرحله‌ای با کد (TOTP) پشتیبانی می‌شود');
      if (totp.isEmpty) throw Exception('کد دو مرحله‌ای (2FA) را وارد کن');
      await _raw('POST', '/core/v4/auth/2fa', {'TwoFactorCode': totp});
    }
  }

  Future<void> logout() async {
    try {
      await _raw('DELETE', '/core/v4/auth');
    } catch (_) {}
  }

  /// کانفیگ‌های WireGuard سرورهای رایگان را به ردیف‌های جدول configs تبدیل می‌کند
  Future<List<Map<String, dynamic>>> fetchAll(void Function(String) log) async {
    log('دریافت لیست سرورها...');
    final all = (await _json('GET', '/vpn/v1/logicals'))['LogicalServers'] as List;
    final free = [for (final l in all) if (l['Tier'] == 0 && l['Status'] == 1) l as Map];
    if (free.isEmpty) throw Exception('سرور رایگانی برنگشت');

    log('ساخت کلید WireGuard...');
    final seed = _random(32);
    final ed = await (await Ed25519().newKeyPairFromSeed(seed)).extractPublicKey();
    final pem = base64.encode([0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00, ...ed.bytes]);
    final cert = await _json('POST', '/vpn/v1/certificate', {
      'ClientPublicKey': '-----BEGIN PUBLIC KEY-----\n$pem\n-----END PUBLIC KEY-----\n',
      'Mode': 'persistent',
      'DeviceName': 'NEXORA-${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
      'Duration': '525600 min',
    });
    final priv = (await Sha512().hash(seed)).bytes.sublist(0, 32);
    priv[0] &= 248;
    priv[31] = (priv[31] & 127) | 64;
    final exp = (cert['ExpirationTime'] as num?)?.toInt() ?? 0;
    final d = DateTime.fromMillisecondsSinceEpoch(exp * 1000);
    final expires = exp == 0 ? '' : '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';

    final rows = <Map<String, dynamic>>[];
    for (final l in free) {
      final code = '${l['ExitCountry']}'.toUpperCase().replaceFirst('UK', 'GB');
      final servers = [for (final s in l['Servers'] as List) if (s['Status'] == 1) s as Map];
      if (servers.isEmpty) continue;
      void add(String proto, String transport, String link, String name) => rows.add({
            'id': _random(4).map((x) => x.toRadixString(16).padLeft(2, '0')).join(),
            'name': name,
            'link': link,
            'protocol': proto,
            'transport': transport,
            'security': 'none',
            'country': _country[code] ?? code,
            'code': code,
            'expires': expires,
            'quota_gb': 0,
            'enabled': true,
            'source': 'proton',
          });
      final s = servers.first;
      final name = '${flagOf(code)} ${l['Name']}';
      final q = Uri(queryParameters: {'publickey': '${s['X25519PublicKey']}', 'address': '10.2.0.2/32', 'keepalive': '25', 'mtu': '1280'}).query;
      add('wireguard', 'udp', 'wireguard://${Uri.encodeComponent(base64.encode(priv))}@${s['EntryIP']}:51820?$q#${Uri.encodeComponent('$name WireGuard')}', '$name WireGuard');
    }
    return rows;
  }
}

const _country = {
  'NL': 'هلند', 'US': 'آمریکا', 'JP': 'ژاپن', 'PL': 'لهستان', 'RO': 'رومانی', 'CH': 'سوئیس', 'NO': 'نروژ',
  'CA': 'کانادا', 'MX': 'مکزیک', 'SG': 'سنگاپور', 'DE': 'آلمان', 'FR': 'فرانسه', 'GB': 'انگلیس',
};

// ───────── پینگ واقعی ─────────
/// WireGuard: هندشیک واقعی و زمان پاسخ سرور. بقیه: زمان اتصال TCP. نتیجه -1 یعنی بی‌پاسخ.
Future<int> realPing(String link) async {
  try {
    if (link.startsWith('wireguard://') || link.startsWith('wg://')) return await _wgPing(link);
    String host;
    int port;
    if (link.startsWith('vmess://')) {
      final j = jsonDecode(utf8.decode(base64.decode(base64.normalize(link.substring(8).split('#').first)))) as Map;
      host = '${j['add']}';
      port = int.parse('${j['port']}');
    } else {
      if (RegExp(r'^(hysteria2?|hy2?|tuic|awg|amneziawg)://').hasMatch(link)) return -3; // UDP بدون تست مستقیم
      final u = Uri.parse(link);
      host = u.host;
      port = u.port;
    }
    final sw = Stopwatch()..start();
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 4));
    s.destroy();
    return sw.elapsedMilliseconds;
  } catch (_) {
    return -1;
  }
}

Future<int> _wgPing(String link) async {
  final u = Uri.parse(link.split('#').first);
  final q = u.queryParameters;
  List<int> key(String s) => base64.decode(base64.normalize(s.replaceAll(' ', '+')));
  final x = X25519();
  final me = await x.newKeyPairFromSeed(key(Uri.decodeComponent(u.userInfo)));
  final myPub = (await me.extractPublicKey()).bytes;
  final peer = SimplePublicKey(key(q['publickey']!), type: KeyPairType.x25519);
  final eph = await x.newKeyPair();
  final ePub = (await eph.extractPublicKey()).bytes;
  Future<List<int>> dh(SimpleKeyPair k) async => (await x.sharedSecretKey(keyPair: k, remotePublicKey: peer)).extractBytes();
  Future<List<int>> seal(List<int> k, List<int> plain, List<int> aad) async {
    final box = await Chacha20.poly1305Aead().encrypt(plain, secretKey: SecretKey(k), nonce: List.filled(12, 0), aad: aad);
    return [...box.cipherText, ...box.mac.bytes];
  }

  var ck = blake2s(utf8.encode('Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s'));
  var h = blake2s([...ck, ...utf8.encode('WireGuard v1 zx2c4 Jason@zx2c4.com')]);
  h = blake2s([...h, ...peer.bytes]);
  ck = _hmac(_hmac(ck, ePub), [1]);
  h = blake2s([...h, ...ePub]);
  var t = _hmac(ck, await dh(eph));
  ck = _hmac(t, [1]);
  final encStatic = await seal(_hmac(t, [...ck, 2]), myPub, h);
  h = blake2s([...h, ...encStatic]);
  t = _hmac(ck, await dh(me));
  ck = _hmac(t, [1]);
  final now = DateTime.now().microsecondsSinceEpoch;
  final ts = ByteData(12)
    ..setUint64(0, 0x400000000000000A + now ~/ 1000000)
    ..setUint32(8, (now % 1000000) * 1000);
  final encTs = await seal(_hmac(t, [...ck, 2]), ts.buffer.asUint8List(), h);

  final index = _random(4);
  final reserved = q['reserved']?.split(',').map(int.parse).toList() ?? [0, 0, 0];
  final msg = _cat([[1], reserved, index, ePub, encStatic, encTs]);
  final mac1 = blake2s(msg, key: blake2s([...utf8.encode('mac1----'), ...peer.bytes]), size: 16);
  final packet = [...msg, ...mac1, ...List.filled(16, 0)];

  var ip = InternetAddress.tryParse(u.host);
  ip ??= (await InternetAddress.lookup(u.host)).first;
  final sock = await RawDatagramSocket.bind(ip.type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4, 0);
  final done = Completer<int>();
  final sw = Stopwatch()..start();
  final sub = sock.listen((e) {
    if (e != RawSocketEvent.read) return;
    final d = sock.receive()?.data;
    if (d == null || d.length < 64) return;
    final at = d[0] == 2 ? 8 : (d[0] == 3 ? 4 : -1);
    if (at > 0 && !done.isCompleted && List.generate(4, (i) => d[at + i] == index[i]).every((v) => v)) done.complete(sw.elapsedMilliseconds);
  });
  try {
    sock.send(packet, ip, u.port);
    return await done.future.timeout(const Duration(seconds: 4), onTimeout: () => -1);
  } finally {
    await sub.cancel();
    sock.close();
  }
}

List<int> _hmac(List<int> key, List<int> data) {
  final k = List<int>.filled(64, 0)..setAll(0, key);
  return blake2s([for (final b in k) b ^ 0x5c, ...blake2s([for (final b in k) b ^ 0x36, ...data])]);
}

// BLAKE2s (RFC 7693)
List<int> blake2s(List<int> data, {List<int> key = const [], int size = 32}) {
  const iv = [0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19];
  const sigma = [
    '0123456789abcdef', 'ea489fd61c02b753', 'b8c052fdae367194', '7931dcbe265a40f8', '905724afe1bc683d',
    '2c6a0b834d75fe19', 'c51fed4a0763928b', 'db7ec13950f4862a', '6fe9b308c2d714a5', 'a2847615fb9e3cd0'
  ];
  final input = <int>[if (key.isNotEmpty) ...[...key, ...List.filled(64 - key.length, 0)], ...data];
  final h = List<int>.of(iv);
  h[0] ^= 0x01010000 ^ (key.length << 8) ^ size;
  final blocks = input.isEmpty ? 1 : (input.length + 63) ~/ 64;
  int rot(int v, int n) => ((v >> n) | (v << (32 - n))) & 0xffffffff;
  for (var b = 0; b < blocks; b++) {
    final last = b == blocks - 1;
    final block = Uint8List(64);
    final part = input.sublist(b * 64, min(input.length, b * 64 + 64));
    block.setAll(0, part);
    final m = List.generate(16, (i) => ByteData.sublistView(block).getUint32(i * 4, Endian.little));
    final count = last ? input.length : (b + 1) * 64;
    final v = [...h, ...iv];
    v[12] ^= count & 0xffffffff;
    v[13] ^= count >> 32;
    if (last) v[14] ^= 0xffffffff;
    void g(int a, int b, int c, int d, int x, int y) {
      v[a] = (v[a] + v[b] + x) & 0xffffffff;
      v[d] = rot(v[d] ^ v[a], 16);
      v[c] = (v[c] + v[d]) & 0xffffffff;
      v[b] = rot(v[b] ^ v[c], 12);
      v[a] = (v[a] + v[b] + y) & 0xffffffff;
      v[d] = rot(v[d] ^ v[a], 8);
      v[c] = (v[c] + v[d]) & 0xffffffff;
      v[b] = rot(v[b] ^ v[c], 7);
    }

    for (final row in sigma) {
      final s = [for (var i = 0; i < 16; i++) m[int.parse(row[i], radix: 16)]];
      g(0, 4, 8, 12, s[0], s[1]);
      g(1, 5, 9, 13, s[2], s[3]);
      g(2, 6, 10, 14, s[4], s[5]);
      g(3, 7, 11, 15, s[6], s[7]);
      g(0, 5, 10, 15, s[8], s[9]);
      g(1, 6, 11, 12, s[10], s[11]);
      g(2, 7, 8, 13, s[12], s[13]);
      g(3, 4, 9, 14, s[14], s[15]);
    }
    for (var i = 0; i < 8; i++) {
      h[i] ^= v[i] ^ v[i + 8];
    }
  }
  final out = ByteData(32);
  for (var i = 0; i < 8; i++) {
    out.setUint32(i * 4, h[i], Endian.little);
  }
  return out.buffer.asUint8List().sublist(0, size);
}

// ───────── صفحه‌ی Proton ─────────
class ProtonPage extends StatefulWidget {
  const ProtonPage({super.key, required this.client, required this.onDone});
  final Client client;
  final Future<void> Function() onDone;
  @override
  State<ProtonPage> createState() => _ProtonPageState();
}

class _ProtonPageState extends State<ProtonPage> {
  final _email = TextEditingController(text: prefs.getString('proton_email') ?? '');
  final _pass = TextEditingController(), _totp = TextEditingController();
  final _ver = TextEditingController(text: prefs.getString('proton_ver') ?? 'linux-vpn-gui@6.3.0+x86-64');
  bool _busy = false, _hide = true;
  String _status = '';

  @override
  void dispose() {
    for (final c in [_email, _pass, _totp, _ver]) {
      c.dispose();
    }
    super.dispose();
  }

  void _say(String s) {
    if (mounted) setState(() => _status = s);
  }

  Future<void> _run() async {
    if (_email.text.trim().isEmpty || _pass.text.isEmpty) return _say('ایمیل و رمز Proton را وارد کن');
    setState(() => _busy = true);
    final api = ProtonApi(_ver.text.trim());
    try {
      await prefs.setString('proton_email', _email.text.trim());
      await prefs.setString('proton_ver', _ver.text.trim());
      _say('ورود به Proton...');
      await api.login(_email.text.trim(), _pass.text, _totp.text.trim());
      final r = await api.fetchAll(_say);
      _say('ذخیره‌ی ${r.length} کانفیگ...');
      await widget.client.replaceProton(r);
      _pass.clear();
      _totp.clear();
      await widget.onDone();
      _say('${r.length} کانفیگ WireGuard در تب «کانفیگ‌ها» ذخیره شد (غیرفعال).');
    } catch (e) {
      _say('$e'.replaceFirst('Exception: ', ''));
    } finally {
      await api.logout();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget field(TextEditingController c, String label, IconData ic, {bool secret = false}) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: TextField(
            controller: c,
            enabled: !_busy,
            obscureText: secret && _hide,
            autocorrect: false,
            enableSuggestions: false,
            textDirection: TextDirection.ltr,
            decoration: inputDeco(label, icon: ic, suffix: secret ? IconButton(icon: const Icon(Icons.visibility_rounded), onPressed: () => setState(() => _hide = !_hide)) : null),
          ),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 120), children: [
      GlassCard(
        glow: neonViolet,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SectionHeader('Proton VPN', Icons.shield_rounded, neonViolet),
          const SizedBox(height: 8),
          const Text('با اکانت Proton وارد شو. ایمیل می‌تواند جیمیل باشد، ولی رمز باید رمز خود Proton باشد؛ رمز جیمیل را اینجا وارد نکن. رمز ذخیره نمی‌شود.', style: TextStyle(color: sub, fontSize: 12, height: 1.7)),
          field(_email, 'ایمیل / نام کاربری Proton', Icons.email_rounded),
          field(_pass, 'رمز Proton', Icons.lock_rounded, secret: true),
          field(_totp, 'کد 2FA (اگر فعال است)', Icons.pin_rounded),
          field(_ver, 'App version (فقط اگر رد شد تغییر بده)', Icons.tag_rounded),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : _run,
            icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.download_rounded),
            label: const Text('ورود و دریافت کانفیگ‌ها'),
          ),
          if (_status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_status, style: const TextStyle(height: 1.7, fontSize: 12.5))),
        ]),
      ),
      const Padding(
        padding: EdgeInsets.all(8),
        child: Text('کانفیگ‌ها فعال ذخیره می‌شوند. اکانت رایگان فقط یک اتصال هم‌زمان دارد، پس برای استفاده‌ی هم‌زمان چند کاربر کار نمی‌کند و ممکن است اکانت مسدود شود. دریافت دوباره، کانفیگ‌های قبلی Proton را جایگزین می‌کند.', style: TextStyle(color: neonAmber, fontSize: 11.5, height: 1.7)),
      ),
    ]);
  }
}
