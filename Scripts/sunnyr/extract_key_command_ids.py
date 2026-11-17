"""Extract Logic Pro's key-command id -> name table from the Logic.framework binary (x86_64 slice).

Usage: python3 -I extract_key_command_ids.py [out.json]
Re-run after every Logic update; ids are what ~/Library/Preferences/com.apple.logic10.plist
`KeyCommands` and .logikcs files use.

How: some tables are static ({handler, 0, u64 id, CFString*, 0} in __DATA_CONST.__const); others
are built on the stack as 40-byte entries {u16 id, CFString name, ...}.
The id is written with `mov word [rbp+d], imm16` and the name (a CFString loaded with a
RIP-relative `lea reg, [cfstr]`) is stored with `mov [rbp+d+8], reg`. We pair those stores.
Verified: 535 = "Play or Stop" (Space), 3 = Play, 4 = Pause, 5 = Stop.
"""
import bisect, collections, json, re, struct, sys

BIN = "/Applications/Logic Pro.app/Contents/Frameworks/Logic.framework/Versions/A/Logic"
STRINGS = "/Applications/Logic Pro.app/Contents/Frameworks/Logic.framework/Versions/A/Resources/en.lproj/Localizable.strings"


def key_command_names(path=STRINGS):
    """{name: group} for strings Logic's localizers tagged /* Key Command (Group) */."""
    t = open(path, 'rb').read().decode('utf-16')
    return {n.replace('\\"', '"'): g.strip() for g, n in
            re.findall(r'/\* Key Command ?\(?([^*)]*)\)?[^*]*\*/\s*"((?:[^"\\]|\\.)*)"\s*=', t)}


def load_x86_64(path):
    f = open(path, 'rb').read()
    if f[:4] == b'\xca\xfe\xba\xbe':
        n = struct.unpack('>I', f[4:8])[0]
        for i in range(n):
            ct, _, off, size, _ = struct.unpack('>IIIII', f[8 + i * 20:28 + i * 20])
            if ct == 0x01000007:
                return f[off:off + size]
        raise SystemExit('no x86_64 slice')
    return f


def parse(m):
    ncmds = struct.unpack('<I', m[16:20])[0]
    p, segs, sects = 32, [], {}
    for _ in range(ncmds):
        cmd, cl = struct.unpack('<II', m[p:p + 8])
        if cmd == 0x19:
            vm, vs, fo, fs = struct.unpack('<QQQQ', m[p + 24:p + 56])
            ns = struct.unpack('<I', m[p + 64:p + 68])[0]
            segs.append((vm, fo, fs))
            for k in range(ns):
                q = p + 72 + k * 80
                sn = m[q:q + 16].rstrip(b'\0').decode()
                sg = m[q + 16:q + 32].rstrip(b'\0').decode()
                a, s, o = struct.unpack('<QQI', m[q + 32:q + 52])
                sects[(sg, sn)] = (a, s, o)
        p += cl
    v2o = lambda v: next((v - vm + fo for vm, fo, fs in segs if vm <= v < vm + fs), None)
    o2v = lambda o: next((o - fo + vm for vm, fo, fs in segs if fo <= o < fo + fs), None)
    return sects, v2o, o2v


def extract(path=BIN):
    m = load_x86_64(path)
    sects, v2o, o2v = parse(m)
    ta, ts, to = sects[('__TEXT', '__text')]
    fa, fsz, fo = sects[('__DATA_CONST', '__cfstring')]
    cf = {}
    for q in range(fo, fo + fsz, 32):
        ptr = struct.unpack('<Q', m[q + 16:q + 24])[0] & 0xFFFFFFFFF  # strip chained-fixup bits
        ln = struct.unpack('<Q', m[q + 24:q + 32])[0]
        po = v2o(ptr)
        if po and ln < 300:
            try:
                cf[o2v(q)] = m[po:po + ln].decode('utf-8')
            except UnicodeDecodeError:
                pass
    text = m[to:to + ts]
    lea = re.compile(rb'([\x48\x4c])\x8d([\x05\x0d\x15\x1d\x25\x2d\x35\x3d])(....)', re.S)
    st = re.compile(rb'([\x48\x4c])\x89([\x85\x8d\x95\x9d\xa5\xad\xb5\xbd])(....)|([\x48\x4c])\x89([\x45\x4d\x55\x5d\x65\x6d\x75\x7d])(.)', re.S)
    wd = re.compile(rb'\x66\xc7\x85(....)(..)|\x66\xc7\x45(.)(..)', re.S)
    ev = []
    for mt in lea.finditer(text):
        t = ta + mt.end() + struct.unpack('<i', mt.group(3))[0]
        if t in cf:
            ev.append((mt.start(), 'L', ((mt.group(2)[0] >> 3) & 7) + (8 if mt.group(1) == b'\x4c' else 0), cf[t]))
    for mt in st.finditer(text):
        if mt.group(1):
            rex, mod, d = mt.group(1), mt.group(2)[0], struct.unpack('<i', mt.group(3))[0]
        else:
            rex, mod, d = mt.group(4), mt.group(5)[0], struct.unpack('<b', mt.group(6))[0]
        ev.append((mt.start(), 'S', ((mod >> 3) & 7) + (8 if rex == b'\x4c' else 0), d))
    for mt in wd.finditer(text):
        if mt.group(1):
            d, v = struct.unpack('<i', mt.group(1))[0], struct.unpack('<H', mt.group(2))[0]
        else:
            d, v = struct.unpack('<b', mt.group(3))[0], struct.unpack('<H', mt.group(4))[0]
        ev.append((mt.start(), 'W', d, v))
    ev.sort()
    regs, names, ids = {}, [], []
    for pos, k, a, b in ev:
        if k == 'L':
            regs[a] = (b, pos)
        elif k == 'S':
            if a in regs and pos - regs[a][1] < 64:
                names.append((pos, b, regs[a][0]))
        else:
            ids.append((pos, a, b))
    idpos = [i[0] for i in ids]
    stack = collections.defaultdict(collections.Counter)
    static = collections.defaultdict(collections.Counter)
    # Static tables in __DATA_CONST.__const: {handler, 0, u64 id, CFString*, 0}.
    if ('__DATA_CONST', '__const') in sects:
        a, s, o = sects[('__DATA_CONST', '__const')]
        for q in range(o + 8, o + s - 7, 8):
            v = struct.unpack('<Q', m[q:q + 8])[0] & 0xFFFFFFFFF
            if v in cf:
                ident = struct.unpack('<Q', m[q - 8:q])[0]
                if 0 < ident < 10000:
                    static[ident][cf[v]] += 1
    for pos, d, name in names:
        j = bisect.bisect_left(idpos, pos - 96)
        while j < len(ids) and ids[j][0] <= pos + 96:
            if ids[j][1] == d - 8:
                stack[ids[j][2]][name] += 1
            j += 1
    return stack, static


if __name__ == '__main__':
    stack, static = extract()
    groups = key_command_names()
    clean, amb = {}, {}
    # Stack-built tables are command tables already; static tables also hold unrelated
    # data (e.g. music-font glyph names), so only accept their localized key-command names.
    for k in set(stack) | set(static):
        names = list(dict.fromkeys(list(stack.get(k, {})) + [n for n in static.get(k, {}) if n in groups]))
        if len(names) > 1:  # prefer the localized key-command name when both passes disagree
            names = [n for n in names if n in groups] or names
        if k <= 0 or not names:
            continue
        if len(names) == 1:
            clean[k] = names[0]
        else:
            amb[k] = names
    print('ids', len(clean), 'ambiguous', len(amb), file=sys.stderr)
    json.dump({'ids': {str(k): {'name': v, 'group': groups.get(v)} for k, v in sorted(clean.items())},
               'ambiguous': {str(k): v for k, v in sorted(amb.items())}},
              open(sys.argv[1] if len(sys.argv) > 1 else '/dev/stdout', 'w'), indent=1, ensure_ascii=False)
