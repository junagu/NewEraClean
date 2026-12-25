# svc.py - Spectrum Next <-> Pi binary service (protocol v1)
# request : A5 type seq lenL lenH payload s1 s2
# reply   : 5A status seq lenL lenH payload s1 s2
# s1,s2   : running sums over type..payload: s1+=b, s2+=s1 (mod 256)
# types   : 0 PING (echo payload)  1 ADD32 (two LE u32 -> LE u32)  2 QUIT
#           3 SETBAUD (LE u32 rate; the reply is sent at the old rate)
#           4 STATS (no payload; reply 14 bytes: u16 LE compute time of the last type 17/20 call in tenths
#              of a ms; build state (0 gcc running, 1 C built, 2 no C, 3 C from the cache); build time in
#              tenths of a second, capped at 255; u16 LE time the Pi spent on the last type 18 frame
#              (checksum and copy) in tenths of a ms; u16 LE build time in tenths of a second; then
#              since the last STATS: u16 LE number of reads, u16 LE average bytes per read, u16 LE
#              time the service was busy handling them in tenths of a ms)
#           16 TERRAIN_P1 (16 byte request, see terrain.Req; T4 stub: replies 1512 patterned bytes)
#           17 TERRAIN_P1 for real (T6a/b, temporary): same request, replies the 26 smoothed fine rows
#              (1092 bytes) over a synthetic world.  Computed by terrain.c (compiled by gcc when the
#              service starts, loaded with ctypes); on the PC, if there is no gcc, by terrain.py.
#              Folds into 16 later.
#           18 PUT_BLOCK (T6b): payload = bx u16, by u16, off u16 (byte offset in the block, even), then
#              up to 2048 data bytes (even).  The chunks of a block (8192 bytes: 64 x 64 words, row by
#              row) must come in order from off 0.  Slot (by mod 6) * 6 + (bx mod 6), as on the Z80.
#              Status 3 if the chunk was refused.
#           19 PUT_SEA (T7): payload = bx u16, by u16.  The block is all sea (no data is sent).
#           20 TERRAIN_P1 over the blocks sent with 18 (T6b): request as 16, the window origin
#              Sx0/Sy0 are world samples; blocks not (completely) there read as sea.  Reply as 17.
# status  : 0 ok  1 bad checksum  2 unknown type  3 bad length  4 rate not supported  5 busy (gcc running)
# After SETBAUD the Pi returns to 115200 by itself if no good frame arrives in 2 s.
import os, select, time, termios, tty
HERE = os.path.dirname(os.path.abspath(__file__))
try:
    import terrain
except ImportError:
    terrain = None

SRC = os.path.join(HERE, 'terrain.c')
CACHE = '/opt/pilink'
CKF = None
FLAGS = (['-nostdlib', '-fno-builtin', '-fno-tree-loop-distribute-patterns'], [])

MAXLEN = 2060
BASE = 115200
BAUDS = {115200: termios.B115200, 230400: termios.B230400, 460800: termios.B460800,
    921600: termios.B921600, 1500000: termios.B1500000, 3000000: termios.B3000000}

def ck(data):
    if CKF and len(data) > 64:
        v = CKF(bytes(data), len(data))
        return bytes([v & 255, v >> 8])
    s1 = 0
    s2 = 0
    for x in data:
        s1 = (s1 + x) & 255
        s2 = (s2 + s1) & 255
    return bytes([s1, s2])

def terrain_p1(p):
    # T4 stub: patterned reply, no maths yet (byte i = i*7+3 mod 256)
    return bytes(((i * 7 + 3) & 255) for i in range(1512))

# @@PC-BEGIN@@ (not uploaded to the Pi: build.py drops down to the PC-END line)
class Synth:
    # T6a stand-in for the world files: hills, lakes, rivers and sea; terrain.c has the same formula
    def word(self, x, y):
        h = 2000 + ((x * 53 + y * 29) % 97) * 31 + ((x ^ y) & 31) * 17
        c = 0
        if (x * 3 + y * 5) % 101 < 4:
            c = 1
        elif (x + 2 * y) % 89 < 3:
            c = 2
        elif h < 2300:
            c = 3
        return h | (c << 14)

WORLD = Synth()
# @@PC-END@@

def frame(status, seq, payload):
    body = bytes([status, seq, len(payload) & 255, len(payload) >> 8]) + payload
    return bytes([0x5A]) + body + ck(body)

class Svc:
    def __init__(self):
        self.lib = None
        self.proc = None
        self.vi = 0
        self.state = 2
        self.t0 = 0
        self.bt = 0
        self.putus = 0
        self.nfeed = 0
        self.nbytes = 0
        self.busy = 0.0
        self.rs = False
        self.so = ''
        self.buf = bytearray()
        self.done = False
        self.newbaud = 0
        self.good = 0
        self.lastus = 0

    def start_build(self):
        # state: 0 gcc running, 1 C built, 2 no C, 3 C loaded from the cache on the card.  gcc runs in the
        # background so that hello goes out at once.  The library is kept in CACHE (or /tmp), named by a
        # hash of terrain.c, so that only the first start after a change of terrain.c pays for the build.
        import hashlib
        self.t0 = time.time()
        d = CACHE
        try:
            os.makedirs(d, exist_ok=True)
            open(d + '/.w', 'w').close()
        except Exception:
            d = '/tmp'
        try:
            key = hashlib.md5(open(SRC, 'rb').read()).hexdigest()[:12]
        except Exception:
            key = 'x'
        self.so = d + '/terrainlib-' + key + '.so'
        if os.path.exists(self.so) and self.load():
            self.state = 3
            self.bt = int((time.time() - self.t0) * 10)
            return
        self.next_build()

    def load(self):
        global CKF
        try:
            import ctypes
            self.lib = ctypes.CDLL(self.so)
            self.lib.synth()
            CKF = self.lib.cks
            return True
        except Exception:
            self.lib = None
            return False

    def next_build(self):
        import subprocess
        self.proc = None
        self.state = 2
        while self.vi < len(FLAGS) and self.proc is None:
            flags = FLAGS[self.vi]
            self.vi += 1
            try:
                q = subprocess.DEVNULL
                self.proc = subprocess.Popen(['gcc', '-O2', '-shared', '-fPIC'] + flags + ['-o', self.so + '.part', SRC],
                    stdin=q, stdout=q, stderr=q)
                self.state = 0
            except Exception:
                pass

    def poll(self):
        if self.state != 0 or self.proc.poll() is None:
            return
        if self.proc.returncode == 0:
            try:
                os.replace(self.so + '.part', self.so)
                if self.load():
                    self.state = 1
            except Exception:
                pass
        if self.state == 0:
            self.next_build()
        if self.state != 0:
            self.bt = int((time.time() - self.t0) * 10)

    def p1(self, p, m=0):
        t0 = time.perf_counter()
        if self.lib:
            import ctypes
            out = ctypes.create_string_buffer(1512)
            f = self.lib.p1
            if m:
                f = self.lib.p1b if len(p) == 20 else self.lib.p1m
            n = f(p, out)
            r = out.raw[:n]
        else:
            r = self.p1_py(p)
        self.lastus = min(65535, int((time.perf_counter() - t0) * 10000))
        return r

    # @@PC-BEGIN@@
    def p1_py(self, p):
        req = terrain.Req.parse(p)
        return terrain.fine_rows(req, terrain.window_word_at(WORLD, req))
    # @@PC-END@@

    def hello(self):
        return frame(0, 0, b'RDY')

    def feed(self, data):
        tf = time.perf_counter()
        self.buf += data
        out = b''
        while True:
            i = self.buf.find(0xA5)
            if i < 0:
                self.buf.clear()
                break
            if i > 0:
                del self.buf[:i]
            if len(self.buf) < 5:
                break
            seq = self.buf[2]
            n = self.buf[3] + 256 * self.buf[4]
            if n > MAXLEN:
                out += frame(3, seq, b'')
                del self.buf[:1]
                continue
            if len(self.buf) < 7 + n:
                break
            body = bytes(self.buf[1:5 + n])
            if ck(body) != bytes(self.buf[5 + n:7 + n]):
                out += frame(1, seq, b'')
                del self.buf[:1]
                continue
            del self.buf[:7 + n]
            self.good += 1
            t = body[0]
            p = body[4:]
            if t == 0:
                out += frame(0, seq, p)
            elif t == 1 and n == 8:
                a = int.from_bytes(p[0:4], 'little')
                b = int.from_bytes(p[4:8], 'little')
                out += frame(0, seq, ((a + b) & 0xFFFFFFFF).to_bytes(4, 'little'))
            elif t == 2:
                out += frame(0, seq, b'')
                self.done = True
                break
            elif t == 3 and n == 4:
                rate = int.from_bytes(p, 'little')
                if rate in BAUDS:
                    out += frame(0, seq, p)
                    self.newbaud = rate
                else:
                    out += frame(4, seq, b'')
            elif t == 4 and n == 0:
                self.poll()
                out += frame(0, seq, self.lastus.to_bytes(2, 'little') + bytes([self.state, min(self.bt, 255)])
                    + self.putus.to_bytes(2, 'little') + min(self.bt, 65535).to_bytes(2, 'little')
                    + min(self.nfeed, 65535).to_bytes(2, 'little')
                    + (self.nbytes // max(1, self.nfeed)).to_bytes(2, 'little')
                    + min(65535, int(self.busy * 10000)).to_bytes(2, 'little'))
                self.rs = True
            elif t == 16 and n == 16:
                out += frame(0, seq, terrain_p1(p))
            elif t == 17 and n == 16:
                self.poll()
                if self.lib or terrain:
                    out += frame(0, seq, self.p1(p))
                else:
                    out += frame(5 if self.state == 0 else 2, seq, b'')
            elif t == 20 and n in (16, 20):
                self.poll()
                if self.lib:
                    out += frame(0, seq, self.p1(p, 1))
                else:
                    out += frame(5 if self.state == 0 else 2, seq, b'')
            elif t == 19 and n == 4:
                self.poll()
                if self.lib:
                    g = int.from_bytes
                    self.lib.put_sea(g(p[0:2], 'little'), g(p[2:4], 'little'))
                    out += frame(0, seq, b'')
                else:
                    out += frame(5 if self.state == 0 else 2, seq, b'')
            elif t == 18 and n >= 8:
                self.poll()
                if self.lib:
                    g = int.from_bytes
                    r = self.lib.put(g(p[0:2], 'little'), g(p[2:4], 'little'), g(p[4:6], 'little'), p[6:], n - 6)
                    out += frame(0 if r == 0 else 3, seq, b'')
                    self.putus = min(65535, int((time.perf_counter() - tf) * 10000))
                else:
                    out += frame(5 if self.state == 0 else 2, seq, b'')
            else:
                out += frame(2, seq, b'')
        if self.rs:
            self.nfeed = self.nbytes = 0
            self.busy = 0.0
            self.rs = False
        else:
            self.nfeed += 1
            self.nbytes += len(data)
            self.busy += time.perf_counter() - tf
        return out

def send(data):
    while data:
        k = os.write(1, data)
        data = data[k:]

def setspeed(rate):
    a = termios.tcgetattr(0)
    a[4] = BAUDS[rate]
    a[5] = BAUDS[rate]
    termios.tcsetattr(0, termios.TCSADRAIN, a)

def main():
    old = None
    try:
        old = termios.tcgetattr(0)
        tty.setraw(0)
    except Exception:
        old = None
    s = Svc()
    s.start_build()
    send(s.hello())
    fallback = 0
    try:
        while not s.done:
            if fallback:
                r = select.select([0], [], [], max(0, fallback - time.time()))[0]
                if not r:
                    setspeed(BASE)
                    fallback = 0
                    continue
            d = os.read(0, 4096)
            if not d:
                break
            g = s.good
            out = s.feed(d)
            if out:
                send(out)
            if s.newbaud:
                setspeed(s.newbaud)
                fallback = time.time() + 2.0 if s.newbaud != BASE else 0
                s.newbaud = 0
            elif fallback and s.good > g:
                fallback = 0
    finally:
        if old is not None:
            termios.tcsetattr(0, termios.TCSADRAIN, old)

if __name__ == '__main__':
    main()
