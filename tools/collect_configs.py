#!/usr/bin/env python3
"""NEXORA: جمع‌آوری کانفیگ از ریپوهای GitHub (تاپیک‌ها) و ریختن در استخر Supabase.
هر ۳ ساعت توسط GitHub Actions اجرا می‌شود. فقط کتابخانه‌ی استاندارد پایتون.

متغیرهای محیطی: GH_TOKEN, SB_URL, SB_ANON, POOL_SECRET, POOL_TOPICS, POOL_MAX, POOL_PREFILTER, POOL_SOURCES
"""
import base64, concurrent.futures as cf, hashlib, ipaddress, json, os, random, re, socket
import sys, time, urllib.parse, urllib.request

LINK_RE = re.compile(r"(?:vmess|vless|trojan|ss|hysteria2|hy2|hysteria|hy|tuic|wireguard|wg|awg|amneziawg)://[^\s\"'<>`\\]+", re.I)
UDP_SCHEMES = {"hysteria2", "hy2", "tuic", "wireguard", "wg"}
TEXT_EXT = (".txt", ".list", ".sub", ".conf", ".md", ".csv", "")
UA = "NexoraPoolCollector/1.0"


# ───────────────────────── پارس و یکتاسازی (بدون شبکه) ─────────────────────────
def _b64(s):
    s = s.strip().replace("-", "+").replace("_", "/")
    s += "=" * (-len(s) % 4)
    return base64.b64decode(s)


def maybe_decode_blob(text):
    """اگر کل فایل یک اشتراک base64 باشد، دیکد می‌کند."""
    t = text.strip()
    if "://" in t[:300] or len(t) < 40:
        return text
    if re.fullmatch(r"[A-Za-z0-9+/=_\-\r\n]+", t):
        try:
            d = _b64(re.sub(r"\s+", "", t)).decode("utf-8", "ignore")
            if "://" in d:
                return d
        except Exception:
            pass
    return text


def extract_links(text):
    text = maybe_decode_blob(text)
    out = []
    for m in LINK_RE.finditer(text):
        l = m.group(0).rstrip(".,;)")
        out.append(l)
    return out


def parse_link(link):
    """→ dict(scheme, host, port, key, remark) یا None"""
    try:
        scheme = link.split("://", 1)[0].lower()
        if scheme == "vmess":
            raw = link.split("://", 1)[1].split("#")[0]
            j = json.loads(_b64(raw).decode("utf-8", "ignore"))
            host, port = str(j.get("add", "")).strip(), int(str(j.get("port", "0")) or 0)
            key = ["vmess", host.lower(), port, str(j.get("id", "")), str(j.get("net", "")), str(j.get("path", "")),
                   str(j.get("host", "")), str(j.get("tls", "")), str(j.get("sni", "")), str(j.get("type", ""))]
            return dict(scheme=scheme, host=host, port=port, key=key, remark=str(j.get("ps", "")))
        u = urllib.parse.urlsplit(link)
        remark = urllib.parse.unquote(u.fragment)
        netloc = u.netloc
        if scheme == "ss" and "@" not in netloc:
            body = link.split("://", 1)[1].split("#")[0].split("?")[0]
            dec = _b64(body).decode("utf-8", "ignore")
            netloc = dec
        user, _, hp = netloc.rpartition("@")
        host, port = hp, 0
        if hp.startswith("["):
            host = hp[1:hp.index("]")]
            port = int(hp[hp.index("]") + 2:] or 0)
        elif ":" in hp:
            host, p = hp.rsplit(":", 1)
            port = int(p)
        q = sorted((k.lower(), v) for k, v in urllib.parse.parse_qsl(u.query, keep_blank_values=False) if k.lower() not in ("remarks", "ps", "name"))
        key = [scheme, host.lower(), port, urllib.parse.unquote(user), q]
        return dict(scheme=scheme, host=host, port=port, key=key, remark=remark)
    except Exception:
        return None


def is_public_host(host):
    h = host.strip().lower()
    if not h or h in ("localhost", "example.com") or h.endswith((".local", ".invalid", ".example")):
        return False
    try:
        ip = ipaddress.ip_address(h)
        return not (ip.is_private or ip.is_loopback or ip.is_unspecified or ip.is_link_local or ip.is_multicast or ip.is_reserved)
    except ValueError:
        return "." in h


def norm_hash(p):
    return hashlib.sha1(json.dumps(p["key"], sort_keys=True, ensure_ascii=False).encode()).hexdigest()


ISO = set("AD AE AF AL AM AR AT AU AZ BA BD BE BG BH BR BY CA CH CL CN CO CY CZ DE DK DZ EE EG ES FI FR GB GE GR HK HR HU ID IE IL IN IQ IR IS IT JO JP KG KR KW KZ LB LT LU LV MA MD MX MY NG NL NO NZ OM PA PE PH PK PL PT QA RO RS RU SA SE SG SI SK TH TJ TM TR TW UA US UZ VN ZA".split())


def flag_to_code(s):
    pts = [ord(c) for c in s if 0x1F1E6 <= ord(c) <= 0x1F1FF]
    if len(pts) >= 2:
        return chr(pts[0] - 0x1F1E6 + 65) + chr(pts[1] - 0x1F1E6 + 65)
    m = re.search(r"\[([A-Z]{2})\]", s) or re.match(r"([A-Z]{2})[-_|]", s)
    return m.group(1) if m and m.group(1) in ISO else ""


def collect_from_texts(texts):
    """texts: [(source, text)] → {hash: dict(link,host,port,scheme,remark,source)} (بدون تکراری)"""
    seen = {}
    for src, text in texts:
        for l in extract_links(text):
            p = parse_link(l)
            if not p or not p["host"] or not (0 < p["port"] < 65536) or not is_public_host(p["host"]) or len(l) > 4000:
                continue
            h = norm_hash(p)
            if h not in seen:
                seen[h] = dict(link=l, host=p["host"], port=p["port"], scheme=p["scheme"], remark=p["remark"], source=src)
    return seen


# ───────────────────────── شبکه ─────────────────────────
def http(url, method="GET", body=None, headers=None, timeout=25):
    h = {"User-Agent": UA}
    h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    if data is not None:
        h["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=h, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def gh(path, token):
    return json.loads(http("https://api.github.com" + path, headers={
        "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
        **({"Authorization": "Bearer " + token} if token else {})}))


def find_repos(topics, token, per_topic=60):
    repos = {}
    for t in topics:
        for page in (1, 2):
            try:
                j = gh("/search/repositories?q=" + urllib.parse.quote("topic:" + t) + "&sort=updated&per_page=%d&page=%d" % (min(per_topic, 30), page), token)
            except Exception as e:
                print("search fail", t, e); break
            for it in j.get("items", []):
                if not it.get("fork") and not it.get("archived"):
                    repos[it["full_name"]] = it.get("default_branch", "main")
            if len(j.get("items", [])) < 30:
                break
            time.sleep(2)
        time.sleep(2)
    return repos


def repo_files(full, branch, token, max_files=10):
    try:
        j = gh("/repos/%s/git/trees/%s?recursive=1" % (full, urllib.parse.quote(branch)), token)
    except Exception:
        return []
    files = []
    for n in j.get("tree", []):
        if n.get("type") != "blob":
            continue
        path, size = n["path"], n.get("size", 0)
        low = path.lower()
        if not (200 < size < 3_000_000):
            continue
        if low.endswith((".png", ".jpg", ".jpeg", ".gif", ".zip", ".gz", ".apk", ".exe", ".py", ".js", ".html", ".css")):
            continue
        if low.endswith(TEXT_EXT[:-1]) or low.endswith((".json", ".yaml", ".yml")) or "." not in path.rsplit("/", 1)[-1]:
            files.append((size, path))
    files.sort(reverse=True)
    return [p for _, p in files[:max_files]]


def fetch_texts(repos, token, budget_s=900):
    texts, t0 = [], time.time()
    items = list(repos.items())
    random.shuffle(items)
    for full, br in items[:150]:
        if time.time() - t0 > budget_s:
            break
        for path in repo_files(full, br, token):
            try:
                raw = http("https://raw.githubusercontent.com/%s/%s/%s" % (full, urllib.parse.quote(br), urllib.parse.quote(path)), timeout=30)
                texts.append((full, raw.decode("utf-8", "ignore")))
            except Exception:
                pass
    return texts


def tcp_ok(host, port, timeout=3.0):
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except Exception:
        return False


def prefilter(cands):
    def chk(item):
        h, c = item
        return h, (c["scheme"] in UDP_SCHEMES) or tcp_ok(c["host"], c["port"])
    out = {}
    with cf.ThreadPoolExecutor(64) as ex:
        for h, ok in ex.map(chk, cands.items()):
            if ok:
                out[h] = cands[h]
    return out


def geo_lookup(cands):
    """کشور از پرچم/متن اسم؛ اگر نبود از IP (ip-api دسته‌ای)."""
    need = {}
    for h, c in cands.items():
        code = flag_to_code(c["remark"])
        c["code"] = code
        if not code:
            try:
                ip = c["host"] if re.fullmatch(r"[\d.]+|[0-9a-fA-F:]+", c["host"]) else socket.gethostbyname(c["host"])
                need[h] = ip
            except Exception:
                pass
    ips = sorted(set(need.values()))[:900]
    res = {}
    for i in range(0, len(ips), 100):
        try:
            j = json.loads(http("http://ip-api.com/batch?fields=status,country,countryCode,query", "POST", [{"query": x} for x in ips[i:i + 100]]))
            for r in j:
                if r.get("status") == "success":
                    res[r["query"]] = (r["country"], r["countryCode"])
        except Exception as e:
            print("geo fail", e)
        time.sleep(4.5)
    for h, ip in need.items():
        if ip in res:
            cands[h]["country"], cands[h]["code"] = res[ip]
    for c in cands.values():
        c.setdefault("country", "")


def sb(url, key, fn, body):
    return json.loads(http("%s/rest/v1/rpc/%s" % (url.rstrip("/"), fn), "POST", body, {"apikey": key, "Authorization": "Bearer " + key}, timeout=60) or b"null")


def main():
    token = os.environ.get("GH_TOKEN", "")
    url, key, secret = os.environ["SB_URL"], os.environ["SB_ANON"], os.environ["POOL_SECRET"]
    topics = [t.strip() for t in (os.environ.get("POOL_TOPICS") or "v2ray-config").split(",") if t.strip()]
    cap = int(os.environ.get("POOL_MAX") or "10")
    texts = []
    for u in [x.strip() for x in (os.environ.get("POOL_SOURCES") or "").split(",") if x.strip()]:
        try:
            texts.append((u, http(u, timeout=30).decode("utf-8", "ignore")))
        except Exception as e:
            print("source fail", u, e)
    repos = find_repos(topics, token)
    print("repos:", len(repos))
    texts += fetch_texts(repos, token)
    cands = collect_from_texts(texts)
    print("unique links:", len(cands))
    known = set(sb(url, key, "pool_known", {"p_secret": secret}) or [])
    new = {h: c for h, c in cands.items() if h not in known}
    refresh = [h for h in cands if h in known]
    print("new:", len(new), "known:", len(refresh))
    if os.environ.get("POOL_PREFILTER", "1") == "1":
        new = prefilter(new)
        print("after tcp prefilter:", len(new))
    keys = list(new)
    random.shuffle(keys)
    new = {k: new[k] for k in keys[:cap]}
    geo_lookup(new)
    rows = [dict(hash=h, link=c["link"], name=c["remark"][:60], country=c.get("country", ""), code=c.get("code", ""), source=c["source"]) for h, c in new.items()]
    rows += [dict(hash=h, link=cands[h]["link"], source=cands[h]["source"]) for h in refresh]
    for i in range(0, len(rows), 200):
        sb(url, key, "pool_ingest", {"p_secret": secret, "p_rows": rows[i:i + 200]})
    print("ingested:", len(rows))


if __name__ == "__main__":
    main()
