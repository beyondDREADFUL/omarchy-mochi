# Runs the real program against a made-up compositor and cursor socket.
# live.py FACE FACE-WITH-SANITIZERS TMPDIR
import array, math, mmap, os, random, re, select, socket, struct, subprocess, sys, threading, time

FACE, SAN, TMP = sys.argv[1:4]
REFRESH = 1 / 60
failed = 0


def check(ok, what):
    global failed
    print(('ok   ' if ok else 'FAIL ') + what)
    failed += not ok


GLOBALS = [('wl_compositor', 4), ('wl_shm', 1), ('zwlr_layer_shell_v1', 1), ('wp_viewporter', 1),
           ('wp_fractional_scale_manager_v1', 1), ('wl_output', 4)]


class Compositor(threading.Thread):
    """Speaks just enough Wayland for one client. Counts and keeps what it draws."""

    def __init__(self, path, scale=120):
        super().__init__(daemon=True)
        self.path, self.scale = path, scale
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(path)
        self.server.listen(1)
        self.awake = self.release = True
        self.commits, self.shown, self.errors, self.frames_at = 0, False, [], []
        self.size = self.margin = None
        self.quit = False

    def send(self, obj, op, *args):
        b = b''
        for a in args:
            if isinstance(a, str):
                a = a.encode() + b'\0'
                b += struct.pack('=I', len(a)) + a + b'\0' * (-len(a) % 4)
            else:
                b += struct.pack('=i' if a < 0 else '=I', a)
        try:
            self.c.sendall(struct.pack('=II', obj, (len(b) + 8) << 16 | op) + b)
        except OSError:
            pass

    def run(self):
        try:
            self.serve()
        except (ConnectionResetError, BrokenPipeError):
            pass  # it left
        except Exception as e:  # a request this does not know is a failure too
            if not self.quit:
                self.errors.append(repr(e))

    def serve(self):
        self.c, _ = self.server.accept()
        self.obj = {1: 'wl_display'}
        self.surf, self.pools, self.bufs, self.fds, data = {}, {}, {}, [], b''
        self.waiting, self.held, self.picture = [], [], None
        while not self.quit:
            if self.awake and self.waiting:
                time.sleep(max(0, REFRESH - time.monotonic() % REFRESH))
                for cb in self.waiting:
                    self.send(cb, 0, int(time.monotonic() * 1000) & 0xffffffff)
                    self.gone(cb)
                self.waiting = []
            if self.release and self.held:
                for b in self.held:
                    if b in self.bufs:
                        self.send(b, 0)
                self.held = []
            if not select.select([self.c], [], [], .05)[0]:
                continue
            part, anc, _, _ = self.c.recvmsg(65536, 1024)
            for _, _, d in anc:
                a = array.array('i')
                a.frombytes(d[:len(d) // 4 * 4])
                self.fds += a
            if not part:
                return
            data += part
            while len(data) >= 8:
                obj, w = struct.unpack('=II', data[:8])
                if len(data) < w >> 16:
                    break
                self.request(obj, w & 0xffff, data[8:w >> 16])
                data = data[w >> 16:]

    def gone(self, i):
        self.obj.pop(i, None)
        self.send(1, 1, i)

    def request(self, i, op, b):
        kind = self.obj.get(i)
        if kind is None:
            self.errors.append(f'request {op} to an object that is gone')
            return
        u = lambda k: struct.unpack_from('=i', b, 4 * k)[0]
        new = lambda k, what: self.obj.__setitem__(u(k), what)
        if kind == 'wl_display':
            if op == 0:
                self.send(u(0), 0, 1)
                self.send(1, 1, u(0))
            else:
                new(0, 'wl_registry')
                for n, (name, v) in enumerate(GLOBALS):
                    self.send(u(0), 0, n + 1, name, v)
        elif kind == 'wl_registry':
            name = GLOBALS[u(0) - 1][0]
            n = struct.unpack('=I', b[-4:])[0]
            self.obj[n] = name
            if name == 'wl_output':
                self.output = n
                self.send(n, 0, 0, 0, 1, 1, 0, 'a', 'b', 0)
                self.send(n, 1, 1, 1920, 1080, 60000)
                self.send(n, 4, 'FAKE-1')
                self.send(n, 2)
        elif kind == 'wl_compositor':
            new(0, 'region' if op else 'surface')
            if not op:
                self.surf[u(0)] = dict(buf=None, cbs=[], acked=False, first=True)
        elif kind == 'region':
            self.gone(i)
        elif kind == 'wl_shm':
            new(0, 'pool')
            fd = self.fds.pop(0)
            self.pools[u(0)] = mmap.mmap(fd, u(1), prot=mmap.PROT_READ)
            os.close(fd)
        elif kind == 'pool':
            if op == 0:
                new(0, 'buffer')
                self.bufs[u(0)] = (self.pools[i], u(1), u(2), u(3), u(4))
            else:
                self.gone(i)
        elif kind == 'buffer':
            self.bufs.pop(i, None)
            self.gone(i)
        elif kind == 'zwlr_layer_shell_v1':
            new(0, 'layer')
            self.layer, self.on = u(0), u(1)
        elif kind == 'layer':
            if op == 0:
                self.size = u(0), u(1)
            elif op == 3:
                self.margin = u(3), u(0)
            elif op == 6:
                self.surf[self.on]['acked'] = True
            elif op == 7:
                self.gone(i)
        elif kind in ('wp_viewporter', 'wp_fractional_scale_manager_v1'):
            new(0, 'extra')
            if kind.startswith('wp_f'):
                self.send(u(0), 0, self.scale)
        elif kind == 'extra':
            if op == 0:
                self.gone(i)
        elif kind == 'surface':
            s = self.surf[i]
            if op == 0:
                self.surf.pop(i)
                self.waiting = [cb for cb in self.waiting if cb not in s['cbs']]
                self.shown = False
                self.gone(i)
            elif op == 1:
                s['buf'] = u(0)
            elif op == 3:
                new(0, 'callback')
                s['cbs'].append(u(0))
            elif op == 6:
                if s['first']:
                    s['first'] = False
                    self.send(self.layer, 0, 1, *self.size)
                    return
                if not s['acked'] or s['buf'] not in self.bufs:
                    self.errors.append('a frame before the first configure, or without a buffer')
                    return
                if s['buf'] in self.held:
                    self.errors.append('drew into a buffer that is still in use')
                pool, at, w, h, stride = self.bufs[s['buf']]
                self.picture = w, h, pool[at:at + h * stride]
                self.commits += 1
                self.frames_at.append(time.monotonic())
                self.shown = True
                self.waiting += s['cbs']
                s['cbs'] = []
                self.held.append(s['buf'])


class Cursor(threading.Thread):
    def __init__(self, path):
        super().__init__(daemon=True)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(path)
        self.server.listen(9)
        self.where, self.asked, self.mute, self.start_at = (lambda t: (300, 300)), 0, False, time.monotonic()

    def move(self, path):
        self.start_at, self.where = time.monotonic(), path

    def run(self):
        kept = []
        while True:
            c, _ = self.server.accept()
            c.recv(99)
            self.asked += 1
            if self.mute:
                kept.append(c)
                continue
            x, y = self.where(time.monotonic() - self.start_at)
            try:
                c.sendall(b'%d, %d' % (x, y))
            except OSError:
                pass
            c.close()


count = 0


class Face:
    """The program, with a compositor and a cursor of its own."""

    def __init__(self, binary, scale=120):
        global count
        count += 1
        d = self.dir = f'{TMP}/{count}'
        self.cursor = Cursor(f'{d}/hypr/x/.socket.sock')
        self.wl = Compositor(f'{d}/wl', scale)
        self.cursor.start()
        self.wl.start()
        self.err = open(f'{d}/err', 'w+')
        self.p = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err, bufsize=0,
                                  env={**os.environ, 'WAYLAND_DISPLAY': f'{d}/wl', 'XDG_RUNTIME_DIR': d, 'HYPRLAND_INSTANCE_SIGNATURE': 'x'})
        self.lines = []
        threading.Thread(target=self.listen, daemon=True).start()
        self.until(lambda: self.lines)

    def listen(self):
        for line in self.p.stdout:
            self.lines.append(line.decode().strip())

    def until(self, what, s=3):
        end = time.monotonic() + s
        while not what() and time.monotonic() < end:
            time.sleep(.005)
        return bool(what())

    def say(self, *lines):
        self.p.stdin.write(''.join(x + '\n' for x in lines).encode())

    def usage(self):
        s = open(f'/proc/{self.p.pid}/status').read()
        return (int(open(f'/proc/{self.p.pid}/schedstat').read().split()[0]) / 1e6,
                int(re.search(r'^voluntary_ctxt_switches:\s*(\d+)', s, re.M)[1]), self.wl.commits, self.cursor.asked)

    def over(self, s):
        a = self.usage()
        time.sleep(s)
        return [y - x for x, y in zip(a, self.usage())]

    def end(self):
        """Closes stdin. True when it then leaves by itself and had nothing to complain about."""
        try:
            self.p.stdin.close()
            code = self.p.wait(3)
        except subprocess.TimeoutExpired:
            self.p.kill()
            code = 'stuck'
        self.wl.quit = True
        self.err.seek(0)
        said = self.err.read()
        if code or said or self.wl.errors:
            print('    exit', code, self.wl.errors[:3], said[:1500])
        return code == 0 and not said and not self.wl.errors


PLACE = 'place FAKE-1 800 15 0 0'
POSE = 'pose nan nan' + ' 0' * 16


def pose(**k):
    names = 'gx gy tilt sx sy expr pulse wink smile lids spark bubbles blush heart zzz note bang mouth'.split()
    return 'pose ' + ' '.join(str(k.get(n, 0)) for n in names)


def test_start():
    for size, scale, side in ((18, 120, 28), (18, 160, 28), (21, 120, 34), (14, 240, 22), (24, 160, 38)):
        f = Face(SAN, scale)
        f.say(f'size {size}', 'color #ffffff #000000 #00ff00 #ff0000', PLACE, pose())
        ok = f.until(lambda: f.wl.shown) and f.lines[0] == 'ready 2'
        time.sleep(.1)
        n = f.wl.picture[0] if f.wl.picture else 0
        ok = ok and f.wl.size == (side, side) and f.wl.margin == (800 - side // 2, 15 - side // 2) and n == (side * scale + 60) // 120
        check(f.end() and ok, f'size {size} at scale {scale / 120:.2f}: {f.wl.size} at {f.wl.margin}, {n} px')


def test_rest():
    f = Face(FACE)
    f.say(PLACE, 'track 1', 'pause', pose(smile=1, heart=1, tilt=9), 'blink 2')
    f.until(lambda: f.wl.shown)
    time.sleep(1.5)
    ms, wakes, frames, asked = f.over(3)
    check(frames == 0 and asked == 0 and wakes == 0 and ms < 1, f'settled: {frames} frames, {wakes} wakeups, {ms:.2f} ms CPU in 3 s')
    f.say('hide', pose(), 'blink 3')
    f.until(lambda: not f.wl.shown)
    time.sleep(.2)
    ms, wakes, frames, _ = f.over(1)
    check(frames == 0 and wakes == 0, f'hidden: {frames} frames, {wakes} wakeups')
    f.say('resume')
    check(f.over(.5)[3] == 0, 'hidden: the cursor is left alone')
    f.say(PLACE)
    check(f.until(lambda: f.wl.shown), 'shown again')
    time.sleep(.6)
    ms, wakes, frames, asked = f.over(2)
    check(frames == 0 and asked <= 18, f'pointer at rest: {frames} frames, {asked} reads, {wakes} wakeups in 2 s')
    check(f.end(), 'left at the end of stdin')


def test_updates():
    """Every update makes Hyprland redraw the screen, so they are counted here."""
    f = Face(FACE)
    f.say(PLACE, 'track 0')
    f.until(lambda: f.wl.shown)
    time.sleep(.5)
    said = len(f.wl.frames_at)
    updates = lambda: len(f.wl.frames_at) - said

    def spent(most, least, what):
        nonlocal said
        n, said = updates(), len(f.wl.frames_at)
        check(least <= n <= most, f'{what}: {n} updates')
    turns = [pose(tilt=15, sx=1, smile=1), pose(tilt=-15, sx=-1, smile=1)] * 3 + [pose()]

    def show(blink, turning, circling):
        f.say('track 0', 'pause', 'blink 1')
        time.sleep(.7)
        spent(*blink, 'a blink')
        for p in turns:
            f.say(p)
            time.sleep(.3)
        spent(*turning, 'seven large moves')
        f.say('track 1', 'resume')
        f.cursor.move(lambda t: (800 + 600 * math.cos(2 * t), 500 + 300 * math.sin(2 * t)))
        time.sleep(3)
        spent(*circling, '3 s of a circling pointer')
        f.say('pause', 'track 0', pose())
        time.sleep(.6)
        spent(25, 0, 'coming to rest')
        time.sleep(1)
        spent(0, 0, 'at rest')
    show((12, 6), (120, 60), (90, 30))
    f.say('smooth 0')
    show((2, 2), (16, 9), (15, 4))
    check(f.end(), 'left at the end of stdin')


def test_asleep():
    f = Face(FACE)
    f.say(PLACE, pose())
    f.until(lambda: f.wl.shown)
    time.sleep(.5)
    f.wl.awake = False  # no more frame callbacks
    f.say(pose(gx=1), 'blink 5')
    time.sleep(.5)
    for k in range(4):
        f.say(pose(gx=k % 2 * 2 - 1))
        time.sleep(.1)
    ms, wakes, frames, _ = f.over(1)
    check(frames == 0 and wakes <= 1, f'screen asleep, moving: {frames} frames, {wakes} wakeups in 1 s')
    a = f.wl.commits
    f.wl.awake = True
    check(f.until(lambda: f.wl.commits > a, 1), 'draws again when it wakes')
    f.wl.release = False
    f.say(*[pose(gx=-1), 'blink 5'])
    time.sleep(.5)
    ms, wakes, frames, _ = f.over(.5)
    check(frames == 0 and wakes <= 4, f'no free buffer: {frames} frames, {wakes} wakeups in 0.5 s')
    a = f.wl.commits
    f.wl.release = True
    check(f.until(lambda: f.wl.commits > a, 1), 'draws again when there is one')
    check(f.end(), 'left at the end of stdin')


def test_track():
    f = Face(SAN)
    f.say(PLACE, 'track 1', 'resume', POSE)
    time.sleep(.5)
    f.cursor.move(lambda t: (300 + 400 * min(t, .8), 300))
    time.sleep(.8)
    moved = f.until(lambda: 'moving' in f.lines)
    still = f.until(lambda: f.lines[-1].startswith('still'), 1.5)
    x, y = map(float, f.lines[-1].split()[1:]) if still else (0, 0)
    r = math.hypot(620 - 800, 300 - 15)
    check(moved and still and abs(x + 180 / r) < .01 and abs(y - 285 / r) < .01, f'moving, then {f.lines[-1]}')
    f.cursor.move(lambda t: (500 + 200 * math.sin(2 * math.pi * 4.5 * t), 400))
    check(f.until(lambda: 'shake' in f.lines, 2), 'shake')
    f.cursor.move(lambda t: (500, 400))
    time.sleep(.5)
    f.cursor.move(lambda t: (500 + 295 * min(1, t / .13), 400 - 385 * min(1, t / .13)))
    check(f.until(lambda: 'rush' in f.lines, 1), 'rush')
    n = len(f.lines)
    f.say('track 0', pose(lids=1))
    time.sleep(.1)
    n = len(f.lines)
    f.cursor.move(lambda t: (500 + 200 * math.sin(2 * math.pi * 4.5 * t), 400))
    time.sleep(1.2)
    check(len(f.lines) == n, 'track 0: nothing is said')
    f.cursor.mute = True  # Hyprland hangs
    a = f.wl.commits
    for x in (-1, 1):
        f.say('track 1', pose(gx=x))
        time.sleep(.35)
    check(f.wl.commits >= a + 2, 'keeps drawing when the cursor socket hangs')
    time.sleep(1)
    f.cursor.mute = False
    n = len(f.lines)
    check(f.until(lambda: 'moving' in f.lines[n:], 3), 'finds the cursor again afterwards')
    check(f.end(), 'no complaints from the sanitizers')


def test_abuse():
    random.seed(3)
    f = Face(SAN)
    f.say('track 1', 'resume')
    f.cursor.move(lambda t: (800 + 600 * math.sin(9 * t), 400 + 380 * math.cos(7 * t)))
    end = time.monotonic() + 5
    k = 0
    while time.monotonic() < end and f.p.poll() is None:
        k += 1
        r = random.random()
        if r < .5:
            f.say(random.choice([PLACE, 'hide', 'place FAKE-1 100.5 20.25 0 0', 'place NONE 1 2 3 4', f'size {random.randint(10, 30)}', 'track 0', 'track 1',
                                 'pause', 'resume', 'bored', 'blink 3', POSE, pose(heart=1, tilt=20), pose(gx=random.uniform(-2, 2), mouth=1)]))
        elif r < .6:
            f.p.stdin.write(os.urandom(random.randint(1, 3000)))
        elif r < .65:
            f.p.stdin.write(b'pose 1 ' * random.randint(1, 3000))
        elif r < .8:
            f.p.stdin.write(random.choice([PLACE, POSE, 'hide'])[:random.randint(1, 9)].encode())
        if random.random() < .3:
            time.sleep(random.uniform(0, .03))
    f.say('', 'size 18', 'hide', PLACE, 'pause', pose())
    time.sleep(.2)
    check(f.wl.shown and f.wl.size == (28, 28), f'still works after {k} odd inputs, {f.wl.commits} frames')
    f.p.stdin.write(b'pose 1 1 1')  # cut off in the middle of a line
    check(f.end(), 'left at the end of stdin, no complaints')


def test_loss():
    f = Face(FACE)
    f.say(PLACE)
    f.until(lambda: f.wl.shown)
    time.sleep(.3)
    f.wl.quit = True
    f.wl.c.shutdown(socket.SHUT_RDWR)
    try:
        code = f.p.wait(2)
    except subprocess.TimeoutExpired:
        f.p.kill()
        code = None
    check(code == 1, 'leaves with an error when the compositor goes away')


threads = [threading.Thread(target=t) for t in (test_start, test_rest, test_updates, test_asleep, test_track, test_abuse, test_loss)]
for t in threads:
    t.start()
    if t is threads[1]:
        t.join()  # counts wakeups, so it gets the machine to itself
for t in threads:
    t.join()
sys.exit(failed > 0)
