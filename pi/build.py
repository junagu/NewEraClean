# build.py - regenerate the two marked blocks inside pilink.asm (service text, baud tables).
#   python3 build.py            rewrite pilink.asm in place
#   python3 build.py --check    do not write; exit 1 if pilink.asm is out of date
# The service text the Z80 sends is small: a script that makes /tmp/terrain.c (terrain.c, comments and
# indentation removed) and /tmp/svc.py (svc.py without the PC-only parts and comments) with two heredocs,
# compressed with zlib and sent as base64.  The Pi unpacks it:  python3 -c <zlib/base64 decode> < /tmp/s.z | sh
# What travels through the tty is only the base64 (A-Z a-z 0-9 + / =), so the sources are free of the old
# restrictions (quotes, backslash, ! and so on); they only have to be ASCII.
# terrain.py stays as the reference (PC tests) and as the PC fallback.
import base64, re, sys, zlib

def reindent(text):
    out = []
    for l in text.split('\n'):
        n = len(l) - len(l.lstrip(' '))
        assert n % 4 == 0, 'indent not a multiple of 4: ' + l
        out.append(' ' * (n // 4) + l.lstrip(' '))
    return out

def svc_lines():
    lines = [l.rstrip() for l in open('svc.py').read().split('\n')]
    keep, skip = [], False
    for l in lines:
        if '@@PC-BEGIN@@' in l:
            skip = True
        elif '@@PC-END@@' in l:
            skip = False
        elif not skip and l.strip() and not l.lstrip().startswith('#'):
            keep.append(l)
    return reindent('\n'.join(keep))

def c_lines():
    # terrain.c without comments, blank lines or indentation (C does not care)
    t = re.sub(r'/\*.*?\*/', '', open('terrain.c').read(), flags=re.S)
    t = re.sub(r'//[^\n]*', '', t)
    out = []
    glue = set('+-&|<>=*/')
    for l in t.split('\n'):
        l = ' '.join(l.split())
        if not l:
            continue
        if not l.startswith('#'):
            # drop the spaces around punctuation, but never join two operator characters
            res = ''
            for i, ch in enumerate(l):
                if ch == ' ' and 0 < i < len(l) - 1:
                    a, c = l[i - 1], l[i + 1]
                    if (not (a.isalnum() or a == '_') or not (c.isalnum() or c == '_')) and not (a in glue and c in glue):
                        continue
                res += ch
            l = res
        out.append(l)
    return out

def script_text(tl, sl):
    out = []
    for path, lines in (('/tmp/terrain.c', tl), ('/tmp/svc.py', sl)):
        out.append("cat > %s <<'EOF'" % path)
        for l in lines:
            assert all(ord(c) < 128 and (c >= ' ' or c == '\t') for c in l), path + ' line not ASCII: ' + l
            assert l.strip() != 'EOF', 'a source line is EOF'
            out.append(l)
        out.append('EOF')
    return '\n'.join(out) + '\n'

UNPACK = ("python3 -c 'import sys,base64,zlib;sys.stdout.buffer.write("
          "zlib.decompress(base64.b64decode(sys.stdin.read())))' < /tmp/s.z | sh")

def svc_block(script):
    b64 = base64.b64encode(zlib.compress(script.encode('ascii'), 9)).decode('ascii')
    pieces = [b64[i:i + 76] for i in range(0, len(b64), 76)]
    assert 'EOF' not in pieces and all(re.fullmatch(r'[A-Za-z0-9+/=]+', p) for p in pieces)
    out = ['PIB_SvcSrc:', "        DB \"cat > /tmp/s.z <<'EOF'\",10"]
    out += ['        DB "%s",10' % p for p in pieces]
    out += ['        DB "EOF",10']
    up = [UNPACK[i:i + 90] for i in range(0, len(UNPACK), 90)]      # sjasmplus: at most 128 bytes per DB
    out += ['        DB "%s"%s' % (p, ',10,0' if k == len(up) - 1 else '') for k, p in enumerate(up)]
    return out

def block_script(block_text):
    # the script inside an existing pilink.asm block (for --check: compare the content, not the zlib bytes)
    m = re.search(r"DB \"cat > /tmp/s.z <<'EOF'\",10\n(.*?)        DB \"EOF\",10", block_text, re.S)
    if not m:
        return None
    b64 = ''.join(re.findall(r'DB "([^"]*)",10', m.group(1)))
    return zlib.decompress(base64.b64decode(b64)).decode('ascii')

tl, sl = c_lines(), svc_lines()
script = script_text(tl, sl)
svc = svc_block(script)

rates = [115200, 230400, 460800, 921600, 1500000, 3000000]
clks = [28000000, 28571429, 29464286, 30000000, 31000000, 32000000, 33000000, 27000000]
r = ['PIB_RateTab:']
for x in rates:
    r.append('        DB $%02X,$%02X,$%02X,$%02X   ; %d' % (x & 255, (x >> 8) & 255, (x >> 16) & 255, (x >> 24) & 255, x))
r.append('; prescaler = clock / baud for each video timing 0..7 (timing 7 = 27 MHz HDMI, not verified)')
r.append('PIB_PreTab:')
for x in rates:
    r.append('        DW ' + ','.join(str(round(c / x)) for c in clks) + '   ; %d' % x)

text = open('pilink.asm').read()
new = text
old_svc = None
for name, body in (('RATES', r), ('SVC', svc)):
    pat = re.compile(r'(; @@%s-BEGIN@@[^\n]*\n).*?(; @@%s-END@@)' % (name, name), re.S)
    mm = pat.search(new)
    assert mm, 'marker %s missing in pilink.asm' % name
    if name == 'SVC':
        old_svc = block_script(mm.group(0))
    new = pat.sub(lambda m: m.group(1) + '\n'.join(body) + '\n' + m.group(2), new)
mem = sum(len(re.match(r'\s+DB "(.*)"(,10)?(,0)?$', l).group(1)) + l.count(',') for l in svc if l.lstrip().startswith('DB'))
if '--check' in sys.argv:
    # up to date = same baud tables and the same unpacked script (zlib's output can differ between machines)
    rates_same = re.search(r'@@RATES-BEGIN@@.*?@@RATES-END@@', new, re.S).group(0) == re.search(r'@@RATES-BEGIN@@.*?@@RATES-END@@', text, re.S).group(0)
    sys.exit(0 if rates_same and old_svc == script else 1)
open('pilink.asm', 'w').write(new)
print('pilink.asm updated: script %d bytes (terrain.c %d + svc.py %d lines) -> %d bytes in memory, %d rates' % (
    len(script), len(tl), len(sl), mem, len(rates)))
