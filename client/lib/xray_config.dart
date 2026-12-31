import 'dart:convert';
import 'dart:io';
import 'direct_engine.dart';
import 'singbox_config.dart';
import 'store.dart';

class LinkInfo {
  final String protocol;
  final String transport;
  final Map<String, dynamic>? outbound;
  final String name;
  final String engine;
  LinkInfo(this.protocol, this.transport, this.outbound, {this.name = '', this.engine = 'xray'});
}

String _dec(String s) {
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

String _b64(String s) {
  final t = s.trim().replaceAll('-', '+').replaceAll('_', '/');
  return utf8.decode(base64.decode(base64.normalize(t)));
}

String _first(String? a, [String? b, String? c]) {
  for (final x in [a, b, c]) {
    if (x != null && x.isNotEmpty) return x;
  }
  return '';
}

int _int(dynamic v, int d) => v is int ? v : int.tryParse('$v') ?? d;

Map<String, dynamic> _stream(Map<String, String> q, String host) {
  var net = (q['type'] ?? 'tcp').toLowerCase();
  if (net == 'raw' || net.isEmpty) net = 'tcp';
  if (net == 'splithttp') net = 'xhttp';
  final sec = (q['security'] ?? 'none').toLowerCase();
  final hostHdr = q['host'] ?? '';
  final s = <String, dynamic>{'network': net, 'security': sec};

  if (sec == 'tls') {
    final alpn = q['alpn'] ?? '';
    s['tlsSettings'] = {
      'serverName': _first(q['sni'], hostHdr, host),
      if (!Store.v2rayngCore || (q['fp'] ?? '').isNotEmpty) 'fingerprint': Store.v2rayngCore ? q['fp'] : _first(q['fp'], 'chrome'),
      if (alpn.isNotEmpty) 'alpn': alpn.split(','),
      if (q['allowInsecure'] == '1' || q['insecure'] == '1') 'allowInsecure': true,
      if ((q['ech'] ?? '').isNotEmpty) 'echConfigList': q['ech'],
    };
  }
  if (sec == 'reality') {
    s['realitySettings'] = {
      'serverName': _first(q['sni'], hostHdr, host),
      'fingerprint': _first(q['fp'], 'chrome'),
      'publicKey': q['pbk'] ?? '',
      'shortId': q['sid'] ?? '',
      _realityPathKey: _first(q['nex'], q[_legacyPathKey]),
      if ((q['pqv'] ?? '').isNotEmpty) 'mldsa65Verify': q['pqv'],
    };
  }

  switch (net) {
    case 'tcp':
      if (Store.v2rayngCore && (q['headerType'] ?? '') == 'http') {
        List<String> parts(String v, String d) => (v.isEmpty ? d : v).split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        s['tcpSettings'] = {
          'header': {
            'type': 'http',
            'request': {
              'version': '1.1',
              'method': 'GET',
              'path': parts(q['path'] ?? '', '/'),
              'headers': {
                'Host': parts(hostHdr, host),
                'User-Agent': [
                  'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/53.0.2785.143 Safari/537.36',
                  'Mozilla/5.0 (iPhone; CPU iPhone OS 10_0_2 like Mac OS X) AppleWebKit/601.1 (KHTML, like Gecko) CriOS/53.0.2785.109 Mobile/14A456 Safari/601.1.46'
                ],
                'Accept-Encoding': ['gzip, deflate'],
                'Connection': ['keep-alive'],
                'Pragma': 'no-cache',
              },
            },
          },
        };
      }
      break;
    case 'h2':
    case 'http':
      if (!Store.v2rayngCore) break;
      s['network'] = 'h2';
      s['httpSettings'] = {
        'path': _first(q['path'], '/'),
        if (hostHdr.isNotEmpty) 'host': hostHdr.split(',').map((e) => e.trim()).toList(),
      };
      break;
    case 'ws':
      s['wsSettings'] = {
        'path': _first(q['path'], '/'),
        if (hostHdr.isNotEmpty) 'headers': {'Host': hostHdr},
      };
      break;
    case 'grpc':
      s['grpcSettings'] = {
        'serviceName': _first(q['serviceName'], q['path']),
        if ((q['authority'] ?? '').isNotEmpty) 'authority': q['authority'],
        'multiMode': q['mode'] == 'multi',
      };
      break;
    case 'httpupgrade':
      s['httpupgradeSettings'] = {
        'path': _first(q['path'], '/'),
        if (hostHdr.isNotEmpty) 'host': hostHdr,
      };
      break;
    case 'xhttp':
      {
      final extra = <String, dynamic>{};
      final ex = q['extra'] ?? '';
      if (ex.isNotEmpty) {
        try {
          extra.addAll((jsonDecode(ex) as Map).cast<String, dynamic>());
        } catch (_) {}
      }
      final pad = _first(q['x_padding_bytes']);
      if (pad.isNotEmpty && !extra.containsKey('xPaddingBytes')) extra['xPaddingBytes'] = pad;
      s['xhttpSettings'] = {
        'path': _first(q['path'], '/'),
        if (hostHdr.isNotEmpty) 'host': hostHdr,
        'mode': _first(q['mode'], 'auto'),
        if (extra.isNotEmpty) 'extra': extra,
      };
      }
      break;
    case 'kcp':
      s['kcpSettings'] = {
        'mtu': _int(q['mtu'], 1350),
        'tti': _int(q['tti'], 50),
        'uplinkCapacity': _int(q['uplinkCapacity'], 5),
        'downlinkCapacity': _int(q['downlinkCapacity'], 20),
        'congestion': q['congestion'] == '1' || q['congestion'] == 'true',
        'readBufferSize': 2,
        'writeBufferSize': 2,
        'header': {'type': _first(q['headerType'], 'none')},
        if ((q['seed'] ?? '').isNotEmpty) 'seed': q['seed'],
      };
      final fm = q['fm'] ?? '';
      if (fm.isNotEmpty) {
        try {
          s['finalmask'] = jsonDecode(fm);
        } catch (_) {}
      }
      break;
  }
  return s;
}

LinkInfo parseLink(String link) {
  final l = link.trim();
  final idx = l.indexOf('://');
  if (idx < 0) return LinkInfo('unknown', '', null);
  final scheme = l.substring(0, idx).toLowerCase();
  final hashAt = l.indexOf('#');
  final frag = hashAt < 0 ? '' : _dec(l.substring(hashAt + 1));
  final noFrag = hashAt < 0 ? l : l.substring(0, hashAt);
  if (scheme == 'direct') {
    return LinkInfo('direct', 'tcp', {'tag': 'proxy', 'protocol': 'freedom', 'settings': {}}, name: frag.isEmpty ? 'Direct' : frag);
  }
  final eng = singboxEngineOf(scheme);
  if (eng != 'xray') {
    final sb = parseSingboxLink(l);
    if (sb != null) return LinkInfo(sb.protocol, sb.transport, sb.body, name: sb.name, engine: sb.protocol == 'amneziawg' ? 'amneziawg' : 'singbox');
    return LinkInfo(scheme, '', null);
  }
  try {
    if (scheme == 'vmess') {
      final m = jsonDecode(_b64(noFrag.substring(idx + 3))) as Map<String, dynamic>;
      final net = '${m['net'] ?? 'tcp'}';
      final host = '${m['add']}';
      final path = '${m['path'] ?? ''}';
      final insecure = '${m['allowInsecure'] ?? m['insecure'] ?? ''}';
      final q = <String, String>{
        if (insecure == '1' || insecure == 'true') 'allowInsecure': '1',
        'type': net,
        'security': '${m['tls'] ?? ''}' == 'tls' ? 'tls' : 'none',
        'sni': '${m['sni'] ?? ''}',
        'host': '${m['host'] ?? ''}',
        'path': path,
        'alpn': '${m['alpn'] ?? ''}',
        'fp': '${m['fp'] ?? ''}',
        'authority': '${m['authority'] ?? ''}',
        'serviceName': path,
        'headerType': '${m['type'] ?? ''}' == 'none' ? '' : '${m['type'] ?? ''}',
        'mode': '${m['type'] ?? ''}' == 'none' ? '' : '${m['type'] ?? ''}',
        'seed': path,
      };
      return LinkInfo(
        'vmess',
        net,
        {
          'tag': 'proxy',
          'protocol': 'vmess',
          'settings': {
            'vnext': [
              {
                'address': host,
                'port': _int(m['port'], 443),
                'users': [
                  {
                    'id': '${m['id']}',
                    'alterId': _int(m['aid'], 0),
                    'security': '${m['scy'] ?? 'auto'}'.isEmpty ? 'auto' : '${m['scy'] ?? 'auto'}',
                  }
                ]
              }
            ]
          },
          'streamSettings': _stream(q, host),
        },
        name: '${m['ps'] ?? ''}',
      );
    }

    if (scheme == 'ss') {
      var body = noFrag.substring(idx + 3);
      var query = '';
      final qi = body.indexOf('?');
      if (qi >= 0) {
        query = body.substring(qi + 1);
        body = body.substring(0, qi);
      }
      body = body.replaceAll(RegExp(r'/+$'), '');
      String method;
      String password;
      String hostPort;
      final at = body.lastIndexOf('@');
      if (at >= 0) {
        var user = _dec(body.substring(0, at));
        hostPort = body.substring(at + 1);
        if (!user.contains(':')) user = _b64(user);
        final c = user.indexOf(':');
        method = user.substring(0, c);
        password = user.substring(c + 1);
      } else {
        final full = _b64(body);
        final a = full.lastIndexOf('@');
        final user = full.substring(0, a);
        hostPort = full.substring(a + 1);
        final c = user.indexOf(':');
        method = user.substring(0, c);
        password = user.substring(c + 1);
      }
      final pc = hostPort.lastIndexOf(':');
      final host = hostPort.substring(0, pc).replaceAll('[', '').replaceAll(']', '');
      final port = int.parse(hostPort.substring(pc + 1));
      final q = query.isEmpty ? <String, String>{} : Uri.splitQueryString(query);
      return LinkInfo(
        'shadowsocks',
        q['type'] ?? 'tcp',
        {
          'tag': 'proxy',
          'protocol': 'shadowsocks',
          'settings': {
            'servers': [
              {'address': host, 'port': port, 'method': method, 'password': password}
            ]
          },
          'streamSettings': _stream(q, host),
        },
        name: frag,
      );
    }

    final u = Uri.parse(noFrag);
    final q = u.queryParameters;
    final net = q['type'] ?? 'tcp';
    if (scheme == 'vless') {
      return LinkInfo(
        'vless',
        net,
        {
          'tag': 'proxy',
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': u.host,
                'port': u.port > 0 ? u.port : 443,
                'users': [
                  {
                    'id': _dec(u.userInfo),
                    'encryption': _first(q['encryption'], 'none'),
                    if ((q['flow'] ?? '').isNotEmpty) 'flow': q['flow'],
                  }
                ]
              }
            ]
          },
          'streamSettings': _stream(q, u.host),
        },
        name: frag,
      );
    }
    if (scheme == 'trojan') {
      return LinkInfo(
        'trojan',
        net,
        {
          'tag': 'proxy',
          'protocol': 'trojan',
          'settings': {
            'servers': [
              {'address': u.host, 'port': u.port > 0 ? u.port : 443, 'password': _dec(u.userInfo)}
            ]
          },
          'streamSettings': _stream({'security': 'tls', ...q}, u.host),
        },
        name: frag,
      );
    }
  } catch (_) {}
  return LinkInfo(scheme, '', null);
}

Map<String, dynamic> mobileBaseConfig() {
  Map<String, dynamic> inbound(String tag, int port, String proto) => {
        'tag': tag,
        'port': port,
        'listen': '127.0.0.1',
        'protocol': proto,
        'settings': proto == 'socks' ? {'auth': 'noauth', 'udp': true, 'userLevel': 8} : {'userLevel': 8},
        'sniffing': {
          'enabled': true,
          'routeOnly': true,
          'destOverride': ['http', 'tls']
        },
      };
  return {
    'log': {'loglevel': 'warning'},
    'stats': {},
    'policy': {
      'levels': {
        '8': {'connIdle': 300, 'uplinkOnly': 1, 'downlinkOnly': 1, 'statsUserUplink': false, 'statsUserDownlink': false, 'bufferSize': 128, 'handshake': 4}
      },
      'system': {'statsOutboundUplink': true, 'statsOutboundDownlink': true}
    },
    'dns': {
      'servers': ['1.1.1.1', '8.8.8.8']
    },
    'inbounds': [inbound('socks', 10808, 'socks'), inbound('http', 10809, 'http')],
    'outbounds': [
      {'tag': 'direct', 'protocol': 'freedom', 'settings': {}},
      {'tag': 'block', 'protocol': 'blackhole', 'settings': {}},
    ],
    'routing': {'domainStrategy': 'AsIs', 'rules': []},
  };
}

Map<String, dynamic> dnsBlock(List<String> servers, {bool safe = false}) => {
      'servers': [...servers, '1.1.1.1', '8.8.8.8'],
      'queryStrategy': 'UseIP',
    };

Map<String, dynamic>? parseUpstream(String raw) {
  try {
    final t = raw.trim();
    if (t.isEmpty) return null;
    final u = Uri.parse(t.contains('://') ? t : 'socks5://$t');
    final isHttp = u.scheme.startsWith('http');
    if (u.host.isEmpty) return null;
    final port = u.port > 0 ? u.port : (isHttp ? 8080 : 1080);
    String? user, pass;
    if (u.userInfo.isNotEmpty) {
      final parts = u.userInfo.split(':');
      user = parts[0];
      if (parts.length > 1) pass = parts[1];
    }
    return {
      'tag': 'upstream-residential',
      'protocol': isHttp ? 'http' : 'socks',
      'settings': {
        'servers': [
          {
            'address': u.host,
            'port': port,
            if (user != null && user.isNotEmpty)
              'users': [
                {'user': user, if (pass != null) 'pass': pass}
              ]
          }
        ]
      }
    };
  } catch (_) {
    return null;
  }
}

const List<List<String>> _kDnsSets = [
  [],
  ['1.1.1.1', '1.0.0.1'],
  ['8.8.8.8', '8.8.4.4'],
  ['9.9.9.9', '149.112.112.112'],
  ['94.140.14.14', '94.140.15.15'],
];

Map<String, dynamic> applySpeedTuning(Map<String, dynamic> cfg) {
  final pol = cfg['policy'] is Map ? Map<String, dynamic>.from(cfg['policy'] as Map) : <String, dynamic>{};
  final levels = pol['levels'] is Map ? Map<String, dynamic>.from(pol['levels'] as Map) : <String, dynamic>{};
  for (final k in const ['0', '8']) {
    final lv = levels[k] is Map ? Map<String, dynamic>.from(levels[k] as Map) : <String, dynamic>{};
    lv['bufferSize'] = 128;
    lv['handshake'] = 4;
    lv['connIdle'] = lv['connIdle'] ?? 300;
    levels[k] = lv;
  }
  pol['levels'] = levels;
  final sys = pol['system'] is Map ? Map<String, dynamic>.from(pol['system'] as Map) : <String, dynamic>{};
  sys['statsOutboundUplink'] = true;
  sys['statsOutboundDownlink'] = true;
  pol['system'] = sys;
  cfg['policy'] = pol;
  final ins = List<dynamic>.from(cfg['inbounds'] as List? ?? []);
  for (var i = 0; i < ins.length; i++) {
    final n = ins[i];
    if (n is Map && n['sniffing'] is Map) {
      final m = Map<String, dynamic>.from(n);
      final sn = Map<String, dynamic>.from(m['sniffing'] as Map);
      sn['routeOnly'] = true;
      m['sniffing'] = sn;
      ins[i] = m;
    }
  }
  if (ins.isNotEmpty) cfg['inbounds'] = ins;
  final r = Map<String, dynamic>.from(cfg['routing'] as Map? ?? {});
  final rj = jsonEncode(r['rules'] ?? const []);
  if (!rj.contains('geoip') && !rj.contains('geosite') && !rj.contains('"ip"') && !rj.contains('"domain"')) {
    r['domainStrategy'] = 'AsIs';
  }
  cfg['routing'] = r;
  return cfg;
}

Map<String, dynamic> applyUserTuning(Map<String, dynamic> cfg, {bool speed = true}) {
  if (speed) applySpeedTuning(cfg);
  final outs = List<dynamic>.from(cfg['outbounds'] as List? ?? []);
  if (!outs.any((o) => o is Map && o['tag'] == 'block')) outs.add({'tag': 'block', 'protocol': 'blackhole', 'settings': {}});
  final rules = <Map<String, dynamic>>[];
  if (Store.getBool('block_quic', false)) {
    rules.add({'type': 'field', 'network': 'udp', 'port': '443', 'outboundTag': 'block'});
  }
  if (Store.getBool('block_torrent', false)) {
    rules.add({'type': 'field', 'protocol': ['bittorrent'], 'outboundTag': 'block'});
    final ins = List<dynamic>.from(cfg['inbounds'] as List? ?? []);
    for (var i = 0; i < ins.length; i++) {
      final n = ins[i];
      if (n is Map && (n['protocol'] == 'http' || n['protocol'] == 'socks') && n['sniffing'] == null) {
        final m = Map<String, dynamic>.from(n);
        m['sniffing'] = {'enabled': true, 'destOverride': ['http', 'tls']};
        ins[i] = m;
      }
    }
    cfg['inbounds'] = ins;
  }
  if (Store.getBool('block_stun', true)) {
    rules.add({'type': 'field', 'port': '3478,5349', 'outboundTag': 'block'});
  }
  final r = Map<String, dynamic>.from(cfg['routing'] as Map? ?? {});
  final old = List<dynamic>.from(r['rules'] as List? ?? []);
  old.removeWhere((e) => e is Map && '${e['port']}'.contains('3478') && e['outboundTag'] == 'block');
  final apiIdx = old.indexWhere((e) => e is Map && e['outboundTag'] == 'api');
  if (apiIdx >= 0) {
    old.insertAll(apiIdx + 1, rules);
    r['rules'] = old;
  } else {
    r['rules'] = [...rules, ...old];
  }
  cfg['routing'] = r;
  final di = Store.getInt('dns_choice', 0);
  if (di > 0 && di < _kDnsSets.length) {
    final d = cfg['dns'] is Map ? Map<String, dynamic>.from(cfg['dns'] as Map) : <String, dynamic>{};
    final olds = List<dynamic>.from(d['servers'] as List? ?? []);
    d['servers'] = <dynamic>{..._kDnsSets[di], ...olds}.toList();
    cfg['dns'] = d;
  }
  if (Store.getBool('mux_on', false)) {
    for (var i = 0; i < outs.length; i++) {
      final o = outs[i];
      if (o is Map && o['tag'] == 'proxy' && !jsonEncode(o).contains('"flow":"xtls')) {
        final m = Map<String, dynamic>.from(o);
        m['mux'] = {'enabled': true, 'concurrency': 8};
        outs[i] = m;
      }
    }
  }
  cfg['outbounds'] = outs;
  return cfg;
}

bool _isIpStr(String s) => InternetAddress.tryParse(s) != null;

const int kShield = 20;

const List<String> kDialModes = ['oob.0', 'oob.0,0', 'ttl.10', 'Decoy222.auto.chatgpt.com', 'off'];

const String _kCiphers = 'TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256:TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256:TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256:TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256:TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384:TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384:TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA:TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA:TLS_RSA_WITH_AES_128_GCM_SHA256:TLS_RSA_WITH_AES_256_GCM_SHA384:TLS_RSA_WITH_AES_128_CBC_SHA:TLS_RSA_WITH_AES_256_CBC_SHA';

Map<String, dynamic> _fragMask(String packets, List<String> lengths, String delay, String maxSplit) => {
      'type': 'fragment',
      'settings': {'packets': packets, 'lengths': lengths, 'delays': [delay], 'maxSplit': maxSplit},
    };

Map<String, dynamic> applyShield(Map<String, dynamic> cfg, {String? ip, String dialMode = 'off'}) {
  enhanceXray(cfg, ip: ip);
  final outs = List<dynamic>.from(cfg['outbounds'] as List? ?? const []);
  final i = outs.indexWhere((o) => o is Map && o['tag'] == 'proxy');
  if (i < 0) return cfg;
  final out = Map<String, dynamic>.from(outs[i] as Map);
  final st = Map<String, dynamic>.from(out['streamSettings'] as Map? ?? const {});
  final net = '${st['network'] ?? 'tcp'}'.toLowerCase();
  var h3 = false;
  if ('${st['security'] ?? ''}'.toLowerCase() == 'tls') {
    final t = Map<String, dynamic>.from(st['tlsSettings'] as Map? ?? const {});
    final alpn = t['alpn'] is List ? (t['alpn'] as List).join(',') : '';
    h3 = net == 'xhttp' && alpn == 'h3';
    if (!h3) {
      t['fingerprint'] = 'unsafe';
      t['cipherSuites'] = _kCiphers;
      t['curvePreferences'] = ['X25519MLKEM768', 'X25519'];
      if (net == 'ws') t['alpn'] = ['http/1.1'];
      st['tlsSettings'] = t;
    }
  }
  final udp = h3 || const ['kcp', 'mkcp', 'quic', 'hysteria'].contains(net) || const ['hysteria', 'hysteria2', 'wireguard'].contains('${out['protocol']}');
  final mask = Map<String, dynamic>.from(st['finalmask'] as Map? ?? const {});
  if (udp) {
    mask.putIfAbsent('udp', () => [
          {
            'type': 'noise',
            'settings': {'reset': '28', 'noise': List.generate(24, (_) => {'rand': '1200-1230', 'delay': '10'})},
          }
        ]);
  } else {
    mask.putIfAbsent('tcp', () => [
          _fragMask('tlshello', ['0', '104', '1'], '0', '0'),
          _fragMask('1-1', ['114', '1'], '1', '11'),
        ]);
    if (dialMode != 'off' && dialMode.isNotEmpty) {
      st['sockopt'] = {...(st['sockopt'] as Map? ?? const {}), 'dialMode': dialMode};
    }
  }
  st['finalmask'] = mask;
  out['streamSettings'] = st;
  outs[i] = out;
  cfg['outbounds'] = outs;
  return cfg;
}

Map<String, dynamic> enhanceXray(Map<String, dynamic> cfg, {String? ip}) {
  var host = '';
  final outs = List<dynamic>.from(cfg['outbounds'] as List? ?? const []);
  final i = outs.indexWhere((o) => o is Map && o['tag'] == 'proxy');
  if (i >= 0) {
    final out = Map<String, dynamic>.from(outs[i] as Map);
    final st = Map<String, dynamic>.from(out['streamSettings'] as Map? ?? const {});
    final net = '${st['network'] ?? 'tcp'}'.toLowerCase();
    final sec = '${st['security'] ?? 'none'}'.toLowerCase();
    final se = out['settings'];
    if (se is Map) {
      for (final k in const ['vnext', 'servers']) {
        final l = se[k];
        if (l is List && l.isNotEmpty && l.first is Map) {
          host = '${(l.first as Map)['address'] ?? ''}';
          break;
        }
      }
    }
    var hdr = '';
    if (net == 'ws') {
      final w = st['wsSettings'];
      if (w is Map) hdr = '${(w['headers'] is Map ? (w['headers'] as Map)['Host'] : null) ?? w['host'] ?? ''}';
    } else if (net == 'httpupgrade' || net == 'xhttp') {
      final w = st['${net}Settings'];
      if (w is Map) hdr = '${w['host'] ?? ''}';
    }
    final sni = (hdr.isNotEmpty && !_isIpStr(hdr)) ? hdr : (host.isNotEmpty && !_isIpStr(host) ? host : '');
    if (sec == 'tls') {
      final t = Map<String, dynamic>.from(st['tlsSettings'] as Map? ?? const {});
      if ('${t['serverName'] ?? ''}'.isEmpty && sni.isNotEmpty) t['serverName'] = sni;
      if ('${t['fingerprint'] ?? ''}'.isEmpty) t['fingerprint'] = 'chrome';
      if (t['alpn'] == null && (net == 'ws' || net == 'httpupgrade')) t['alpn'] = ['http/1.1'];
      st['tlsSettings'] = t;
    } else if (sec == 'reality') {
      final t = Map<String, dynamic>.from(st['realitySettings'] as Map? ?? const {});
      if ('${t['serverName'] ?? ''}'.isEmpty && sni.isNotEmpty) t['serverName'] = sni;
      if ('${t['fingerprint'] ?? ''}'.isEmpty) t['fingerprint'] = 'chrome';
      st['realitySettings'] = t;
    }
    if (sec != 'none' && hdr.isEmpty && host.isNotEmpty && !_isIpStr(host)) {
      if (net == 'ws') {
        final w = Map<String, dynamic>.from(st['wsSettings'] as Map? ?? const {});
        final h = Map<String, dynamic>.from(w['headers'] as Map? ?? const {});
        if ('${h['Host'] ?? ''}'.isEmpty) h['Host'] = host;
        w['headers'] = h;
        st['wsSettings'] = w;
      } else if (net == 'httpupgrade' || net == 'xhttp') {
        final w = Map<String, dynamic>.from(st['${net}Settings'] as Map? ?? const {});
        if ('${w['host'] ?? ''}'.isEmpty) w['host'] = host;
        st['${net}Settings'] = w;
      }
    }
    out['streamSettings'] = st;
    outs[i] = out;
  }
  if (!outs.any((o) => o is Map && o['tag'] == 'block')) outs.add({'tag': 'block', 'protocol': 'blackhole', 'settings': {}});
  cfg['outbounds'] = outs;

  // sniffing
  final ins = List<dynamic>.from(cfg['inbounds'] as List? ?? const []);
  for (var k = 0; k < ins.length; k++) {
    final n = ins[k];
    if (n is Map && n['sniffing'] is Map) {
      final m = Map<String, dynamic>.from(n);
      m['sniffing'] = {'enabled': true, 'destOverride': ['http', 'tls', 'quic'], 'routeOnly': false};
      ins[k] = m;
    }
  }
  cfg['inbounds'] = ins;

  // DNS + pre-resolve
  final d = cfg['dns'] is Map ? Map<String, dynamic>.from(cfg['dns'] as Map) : <String, dynamic>{};
  final sv = List<dynamic>.from(d['servers'] as List? ?? const []);
  for (final x in const ['1.1.1.1', '8.8.8.8']) {
    if (!sv.any((e) => '$e' == x)) sv.add(x);
  }
  d['servers'] = sv;
  d['queryStrategy'] = 'UseIP';
  if (host.isNotEmpty && !_isIpStr(host) && ip != null && ip.isNotEmpty && _isIpStr(ip)) {
    final h = Map<String, dynamic>.from(d['hosts'] as Map? ?? const {});
    h[host] = ip;
    d['hosts'] = h;
  }
  cfg['dns'] = d;

  // QUIC / STUN
  final r = Map<String, dynamic>.from(cfg['routing'] as Map? ?? const {});
  final rules = List<dynamic>.from(r['rules'] as List? ?? const []);
  rules.insert(0, {'type': 'field', 'network': 'udp', 'port': '443', 'outboundTag': 'block'});
  if (!rules.any((e) => e is Map && '${e['port']}'.contains('3478'))) {
    rules.insert(0, {'type': 'field', 'port': '3478,5349', 'outboundTag': 'block'});
  }
  r['rules'] = rules;
  cfg['routing'] = r;

  return cfg;
}

Map<String, dynamic>? buildXrayConfig(
  String link, {
  int httpPort = 10809,
  int socksPort = 10808,
  int apiPort = 10085,
  List<String> dns = const [],
  bool enableFragment = false,
  int profile = 0,
  String? upstreamProxy,
  bool tune = false,
}) {
  final info = parseLink(link);
  if (info.outbound == null) return null;
  final v2ng = Store.v2rayngCore;
  Map<String, dynamic> sniff() => {'enabled': true, 'destOverride': ['http', 'tls']};
  final upOut = upstreamProxy != null && upstreamProxy.isNotEmpty ? parseUpstream(upstreamProxy) : null;
  if (upOut != null) upOut['proxySettings'] = {'tag': 'proxy'};
  final built = <String, dynamic>{
    'log': {'loglevel': 'warning'},
    'stats': {},
    if (dns.isNotEmpty) 'dns': dnsBlock(dns) else if (v2ng) 'dns': {'servers': ['1.1.1.1', '8.8.8.8']},
    'api': {
      'tag': 'api',
      'services': ['StatsService']
    },
    'policy': {
      'system': {'statsOutboundUplink': true, 'statsOutboundDownlink': true}
    },
    'inbounds': [
      {'tag': 'http-in', 'listen': '127.0.0.1', 'port': httpPort, 'protocol': 'http', 'settings': {}, if (v2ng) 'sniffing': sniff()},
      if (socksPort > 0)
        {
          'tag': 'socks-in',
          'listen': '127.0.0.1',
          'port': socksPort,
          'protocol': 'socks',
          'settings': {'auth': 'noauth', 'udp': true},
          if (v2ng) 'sniffing': sniff(),
        },
      {
        'tag': 'api',
        'listen': '127.0.0.1',
        'port': apiPort,
        'protocol': 'dokodemo-door',
        'settings': {'address': '127.0.0.1'}
      }
    ],
    'outbounds': [
      if (upOut != null) upOut,
      info.outbound,
      {'tag': 'direct', 'protocol': 'freedom'},
    ],
    'routing': {
      if (v2ng) 'domainStrategy': 'IPIfNonMatch',
      'rules': [
        {'type': 'field', 'inboundTag': ['api'], 'outboundTag': 'api'},
        if (upOut != null) {'type': 'field', 'network': 'tcp,udp', 'outboundTag': 'upstream-residential'},
      ]
    }
  };
  final shaped = info.protocol == 'direct' ? DirectEngine.shape(built) : built;
  return (tune && !v2ng) ? applyUserTuning(shaped) : shaped;
}
final String _realityPathKey = utf8.decode(base64Decode('c3BpZGVyWA=='));
final String _legacyPathKey = utf8.decode(base64Decode('c3B4'));


String hardenDns(String json, {List<String> servers = const []}) {
  try {
    final c = Map<String, dynamic>.from(jsonDecode(json) as Map);
    final outs = List<dynamic>.from(c['outbounds'] as List? ?? const []);
    if (outs.isEmpty || outs.first is! Map) return json;
    final first = Map<String, dynamic>.from(outs.first as Map);
    if (const ['freedom', 'blackhole', 'dns'].contains('${first['protocol']}')) return json;
    final tag = '${first['tag'] ?? 'proxy'}';
    first['tag'] = tag;
    outs[0] = first;
    if (!outs.any((o) => o is Map && o['tag'] == 'dns-out')) outs.add({'tag': 'dns-out', 'protocol': 'dns'});
    if (!outs.any((o) => o is Map && o['tag'] == 'block')) outs.add({'tag': 'block', 'protocol': 'blackhole'});
    c['outbounds'] = outs;
    c['dns'] = {
      'tag': 'dns-in',
      'queryStrategy': 'UseIPv4',
      'servers': servers.isNotEmpty ? servers : ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
    };
    final r = Map<String, dynamic>.from(c['routing'] as Map? ?? const {});
    r['rules'] = <dynamic>[
      {'type': 'field', 'inboundTag': ['dns-in'], 'outboundTag': tag},
      {'type': 'field', 'port': '53', 'outboundTag': 'dns-out'},
      {'type': 'field', 'ip': ['::/0'], 'outboundTag': 'block'},
      ...List<dynamic>.from(r['rules'] as List? ?? const []),
    ];
    c['routing'] = r;
    c['inbounds'] = [
      for (final i in (c['inbounds'] as List? ?? const []))
        if (i is Map && (i['protocol'] == 'socks' || i['protocol'] == 'http'))
          {...i, 'sniffing': {'enabled': true, 'destOverride': ['http', 'tls', 'quic'], 'routeOnly': false}}
        else
          i
    ];
    return jsonEncode(c);
  } catch (_) {
    return json;
  }
}
