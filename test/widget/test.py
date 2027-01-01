import json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGIN = os.path.dirname(os.path.dirname(HERE))
SHELL = "/usr/share/omarchy/shell"
PREV = os.environ.get("PREV", "")
ROOT = tempfile.mkdtemp(prefix="omiwink-widget-")
FAST = dict(restartDelays=[100, 200, 300])
FILES = ("OmiWinkBarWidget.qml", "OmiWinkFace.qml", "omiwink_cursor_reader.py")
results, lock = [], threading.Lock()

def check(what, ok, detail=""):
    with lock:
        results.append(bool(ok))
        print(("ok    " if ok else "FAIL  ") + what + ("" if ok else f"   {detail}"), flush=True)

class Case:
    """One widget with its own copy of the plugin and its own stub helper."""
    def __init__(self, name, settings=None, props=None, files=None, helper=True, old=False, screen=0, motion=HERE + "/StubMotion.qml"):
        self.name, self.settings, self.screen = name, {"screen": "", **(settings or {})}, screen
        self.dir = f"{ROOT}/{name}"
        self.native = self.dir + "/native"
        os.makedirs(self.native)
        source = PREV if old else PLUGIN
        for f in FILES: shutil.copy(f"{source}/{f}", self.dir)
        shutil.copy(f"{PREV}/OmiWinkMotion.qml" if old else motion, self.dir + "/OmiWinkMotion.qml")
        if helper:
            shutil.copy(HERE + "/stub-helper.py", self.native + "/omiwink-face")
            if helper == "noexec": os.chmod(self.native + "/omiwink-face", 0o644)
        os.mkfifo(self.native + "/say")
        for f, text in (files or {}).items(): open(f"{self.native}/{f}", "w").write(text)
        self.props = {} if old else {"statePath": f"{self.dir}/state.json", "mediaPlayers": [], **(props or {})}

    def spec(self): return dict(name=self.name, dir=self.dir, settings=self.settings, props=self.props, screen=self.screen)
    def js(self, code):
        out = self.shell.ipc("test", "run", self.name, code)
        try: return json.loads(out)
        except ValueError: return "ERROR " + out
    def log(self):
        try: lines = open(self.native + "/log").read().splitlines()
        except OSError: return []
        return [(float(a), int(b), c) for a, b, c in (l.split(" ", 2) for l in lines)]
    def sent(self, pid=None): return [c for _, p, c in self.log() if pid in (None, p) and c != "START"]
    def starts(self): return [(t, p) for t, p, c in self.log() if c == "START"]
    def pid(self): return self.starts()[-1][1] if self.starts() else None
    def say(self, text):
        fd = os.open(self.native + "/say", os.O_WRONLY)
        os.write(fd, text.encode()); os.close(fd); time.sleep(.08)
    def wait(self, code, want=True, limit=4.0):
        end = time.time() + limit
        while time.time() < end:
            if self.js("return " + code) == want: return True
            time.sleep(.03)
        return False
    def kill(self, sig=signal.SIGKILL, limit=4.0):
        """Kill the helper and give the seconds until the next one has been told where to draw, or None."""
        old, t = self.pid(), time.time()
        os.kill(old, sig)
        while time.time() < t + limit:
            for at, p, c in self.log():
                if p != old and at > t and c.startswith(("place", "hide")): return at - t
            time.sleep(.01)
        return None

class Shell:
    def __init__(self, name, cases, **env):
        self.dir, self.cases = f"{ROOT}/shell-{name}", {c.name: c for c in cases}
        os.makedirs(self.dir)
        for d in ("Ui", "Commons"): os.symlink(f"{SHELL}/{d}", f"{self.dir}/{d}")
        shutil.copy(HERE + "/harness.qml", self.dir + "/shell.qml")
        for c in cases: c.shell = self
        self.p = subprocess.Popen(["quickshell", "-n", "-p", self.dir + "/shell.qml"], start_new_session=True,
            stdout=open(self.dir + "/out", "w"), stderr=subprocess.STDOUT,
            env={**os.environ, "OW_CASES": json.dumps([c.spec() for c in cases]), "QT_QPA_PLATFORMTHEME": "",
                 "QS_DISABLE_FILE_WATCHER": "1", "QS_DISABLE_CRASH_HANDLER": "1", **env})
        end = time.time() + 12
        while time.time() < end and "NO CASE" in (self.ipc("test", "run", cases[-1].name, "return 1") or "NO CASE"): time.sleep(.1)
    def ipc(self, *call):
        return subprocess.run(["quickshell", "ipc", "--pid", str(self.p.pid), "call", *call], capture_output=True, text=True).stdout.strip()
    def out(self): return open(self.dir + "/out").read()
    def __getitem__(self, name): return self.cases[name]
    def stop(self):
        self.p.terminate()
        try: self.p.wait(3)
        except subprocess.TimeoutExpired: self.p.kill()

# --------------------------------------------------------------- the cases

def startup(s):
    c = s["start"]; c.wait("w.helperReady")
    kinds = [l.split(" ")[0] for l in c.sent()]
    check("start: size, colors, pose, state, then place", [k for k in kinds if k not in ("pause", "resume")][:5]
          == ["size", "color", "pose", "track", "place"], kinds)
    check("start: size 18, four colors", "size 18" in c.sent() and any(re.fullmatch(r"color( #[0-9a-f]{6,8}){4}", l) for l in c.sent()), c.sent())
    pose = next(l for l in c.sent() if l.startswith("pose")).split(" ")
    check("start: a pose of 18 values and slow", len(pose) == 20, pose)
    c.js("m.pose({x:.1,y:.2,turn:3,lean:4,lift:5,look:6,stretch:7,wink:8,smile:9,lids:10,spark:11,bubbles:12,blush:13,heart:14,zzz:15,note:16,bang:17,mouth:18,slow:2,ms:9})")
    time.sleep(.05)
    last = [l for l in c.sent() if l.startswith("pose")][-1]
    check("pose: the order of the spec", last == "pose 0.1 0.2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 2", last)
    c.js("m.reacting = true"); time.sleep(.05); c.js("m.reacting = false"); time.sleep(.05)
    tracks = [l for l in c.sent() if l.startswith("track")]
    check("track: off while reacting, on again after", tracks == ["track 1", "track 0", "track 1"], tracks)
    for name, why in (("old", "a helper of protocol 1"), ("v3", "a helper of protocol 3"), ("missing", "a missing binary"), ("noexec", "a binary that cannot run")):
        c = s[name]; ok = c.wait("w.useHelper", False); time.sleep(.5)
        check(f"fallback: {why}, tried once at most", ok and len(c.starts()) <= 1, c.starts())
    c = s["setup"]
    check("setup: a missing face is built after a yes, and takes over", c.wait("w.helperReady") and c.js("return w.useHelper") is True)
    c = s["unset"]; c.wait("w.useHelper", False); time.sleep(.6)
    check("setup: after a no the QML face stays, and it asks once", c.js("return w.useHelper") is False
          and open(c.native + "/asked").read() == "asked\n")
    c = s["partial"]
    check("lines: `ready 2` in two pieces", c.wait("w.helperReady"))
    c.say("ready 2\nready 2\nready 3\nready\n")
    check("lines: more `ready` lines change nothing", c.js("return [w.useHelper, w.helperReady]") == [True, True] and
          len([l for l in c.sent() if l.startswith("size")]) == 1, c.sent())
    for bad in ("still\n", "still 1\n", "still a b\n", "still nan 1\n", "still .1 .2 .3\n", "\n", "movin\n", "shakes\n", "\xff\x00moving\n"): c.say(bad)
    check("lines: malformed ones are ignored", c.js("return m.calls") == [], c.js("return m.calls"))
    c.say("mov"); c.say("ing\nsti"); c.say("ll 0.25 -0.5\nshake\nrush\n")
    check("lines: events in pieces", c.js("return m.calls") == ["started", "stopped 0.25 -0.5", "shaken", "rushed"], c.js("return m.calls"))
    c.say("moving\nrea"); c.kill(); c.wait("w.helperReady")
    check("lines: a piece left by a dead helper does not reach the next", c.js("return [w.useHelper, w.crashes]") == [True, 1])
    check("events: a `still` that never came is made up for", c.js("return m.calls").count("stopped 0.25 -0.5") == 2, c.js("return m.calls"))
    c = s["fragment"]
    check("lines: dying in the middle of `ready 2` is a crash, not an old version",
          c.wait("w.helperReady") and c.js("return [w.useHelper, w.crashes]") == [True, 1], c.js("return [w.useHelper, w.crashes]"))

def crashes(s):
    c = s["silent"]; ok = c.wait("w.useHelper", False, 6)
    check("silent helper: killed, 3 restarts, then the QML face", ok and len(c.starts()) == 4, len(c.starts()))
    c = s["dying"]; ok = c.wait("w.useHelper", False, 6); n = len(c.starts()); time.sleep(1)
    check("dying helper: 3 restarts, then the QML face for good", ok and n == 4 == len(c.starts()), len(c.starts()))
    c = s["healthy"]; c.wait("w.helperReady")
    back = []
    for _ in range(6): time.sleep(.55); back.append(c.kill())
    check("healthy runs in between: survives 6 kills", None not in back and c.js("return w.useHelper") is True, back)
    c.wait("w.helperReady"); time.sleep(.55); c.js("w.crashes = 2; w.useHelper = false"); time.sleep(.2)
    check("a healthy run also clears the count when it ends by request", c.js("return w.crashes") == 0, c.js("return w.crashes"))
    c = s["state"]; c.wait("w.helperReady")
    c.js("w.settings = {size:'large', colorful:false}; m.pose({x:0, lids:1, zzz:1, slow:3}); m.interested = false; m.reacting = true"); time.sleep(.1)
    want = {l.split(" ")[0]: l for l in c.sent()}
    c.kill(); time.sleep(.1); got = {l.split(" ")[0]: l for l in c.sent(c.pid())}
    want["bored"] = "bored"
    log = c.sent(); old = [l for l in log[:len(log) - len(c.sent(c.pid()))] if l in ("pause", "resume")]
    new = c.sent(c.pid()); new = [l for l in new[:next(i for i, l in enumerate(new) if l.startswith("place"))] if l in ("pause", "resume")]
    check("restart: paused or not, as before", len(new) == 1 and old[-1:] == new, (old, new))
    for k in ("pause", "resume"): want.pop(k, None); got.pop(k, None)
    check("restart: size, colors, place, pose, track and bored are back", want == got and got["size"] == "size 21", (want, got))
    c = s["owner"]; c.wait("w.helperReady"); t = time.time()
    c.js("w.settings = {screen: w.hostScreenName}"); before = len(c.starts())
    c.js("w.useHelper = false; w.useHelper = true"); time.sleep(.15)
    ok = c.wait("w.helperReady"); time.sleep(.6)
    check("stopped and wanted again while still exiting: starts anew, no crash", ok and len(c.starts()) == before + 1
          and c.js("return [w.crashes, w.helperReady, w.useHelper]") == [0, True, True], (c.log(), c.js("return [w.crashes, w.helperReady, w.useHelper]")))

def slow_crashes(s):
    c = s["real"]; c.wait("w.helperReady")
    back = [c.kill(limit=12) for _ in range(3)]
    check("kill -9 three times with the real waits: back each time", None not in back, back)
    print("      seconds from kill to the new helper drawing: " + ", ".join(f"{b:.2f}" if b else "never" for b in back))
    os.kill(c.pid(), 9)
    check("kill -9 a fourth time within the minute: the QML face", c.wait("w.useHelper", False))

def settings(s):
    c = s["settings"]; c.wait("w.helperReady")
    def got(v): return c.js(f"w.settings = {json.dumps(v)}; return [m.personality, w.faceSize, w.colorful, m.attentionSeconds, m.sleepMinutes, w.musicWanted]")
    base = ["normal", 18, True, 3, 1, True]
    check("settings: none", got({}) == base, got({}))
    check("settings: all", got(dict(personality="calm", size="small", colorful=False, attentionSeconds=9, sleepMinutes=0, music=False)) == ["calm", 16, False, 9, 0, False])
    check("settings: as strings, the way `omarchy bar set` stores them",
          got(dict(personality=" Lively ", size="large", colorful="false", attentionSeconds="7", sleepMinutes="0", music="False")) == ["lively", 21, False, 7, 0, False])
    check("settings: numbers are clamped", got(dict(attentionSeconds=99, sleepMinutes=-4))[3:5] == [15, 0] and got(dict(attentionSeconds=0, sleepMinutes=1e9))[3:5] == [1, 60])
    bad = [None, "", " ", "x", [], [5], {}, {"a": 1}, "NaN", "Infinity"]
    wrong = [b for b in bad if got(dict.fromkeys(("personality", "size", "colorful", "attentionSeconds", "sleepMinutes", "music"), b)) != base]
    check("settings: junk is the default", not wrong, wrong)
    check("settings: true is no number, 1 no flag", got(dict(attentionSeconds=True, sleepMinutes=False, music=1, colorful=0)) == base)
    got(dict(smooth="false")); time.sleep(.1); off = c.sent()[-3:]; got({}); time.sleep(.1)
    check("settings: smooth is sent, and taken back", "smooth 0" in off and [l for l in c.sent() if l.startswith("smooth")][-1] == "smooth 1", (off, c.sent()[-2:]))   # pause, resume or place may follow at any moment
    got({}); w0 = c.js("return w.implicitWidth"); got(dict(size="large")); time.sleep(.1)
    check("size: a large face widens the slot by 3 and is sent", c.js("return w.implicitWidth") == w0 + 3 and "size 21" in c.sent(), c.sent()[-4:])
    check("size: capped by a thin bar, back on a thick one", c.js("bar.barSize = 20; var a = w.faceSize; bar.barSize = 8; var b = w.faceSize; bar.barSize = 26; return [a, b, w.faceSize]") == [16, 14, 21])
    check("size: on a vertical bar it grows along the bar", c.js("bar.vertical = true; var r = [w.implicitWidth, w.implicitHeight]; bar.vertical = false; return r") == [w0, 29])
    got(dict(colorful=False)); time.sleep(.1); plain = [l for l in c.sent() if l.startswith("color")][-1].split(" ")
    c.js("bar.barForeground = '#112233'"); time.sleep(.1); new = [l for l in c.sent() if l.startswith("color")][-1].split(" ")
    r = c.js("""w.settings = {}; bar.urgent = '#bf616a'; var r = [String(w.heartColor)]; bar.urgent = '#8a8a8d'; r.push(String(w.heartColor))
        bar.background = '#ffffff'; r.push(String(w.heartColor)); bar.background = '#2e3440'; bar.urgent = '#bf616a'; return r""")
    check("colors: the theme's, or its own where the theme is gray", r == ["#bf616a", "#ff7da3", "#e8447a"], r)
    check("colors: off uses the face's own, live with the theme", plain[1] == plain[3] == plain[4] and new[1] == new[4] == "#112233", (plain, new))

def inputs(s):
    c = s["input"]; c.wait("w.helperReady")
    def calls(code): return c.js("m.calls = []; " + code + "; return m.calls")
    check("clicks: left pokes, right treats, middle parties", calls("b.triggerPress(1); b.triggerPress(2); b.triggerPress(4)") == ["poke", "treat", "party"])
    check("wheel: scrolled, nothing for 0", calls("b.wheelMoved(120); b.wheelMoved(-15); b.wheelMoved(0)") == ["scrolled 120", "scrolled -15"])
    calls("b.heldButtons = 1; b.heldButtons = 0; b.triggerPress(1)"); time.sleep(.05)
    check("left click from the bar: press, poke, then release", c.js("return m.calls") == ["press", "poke", "release"], c.js("return m.calls"))
    calls("b.heldButtons = 1; b.heldButtons = 0"); time.sleep(.05)
    check("a press that became a drag: press, release", c.js("return m.calls") == ["press", "release"])
    p = "{isPlaying:%s, trackTitle:%s, dbusName:%s, desktopEntry:%s, identity:%s}"
    def music(*a): return c.js("return w.hasMusic([%s])" % ",".join(p % tuple(json.dumps(v) for v in x) for x in a))
    song = (True, "Song", "org.mpris.MediaPlayer2.spotify", "spotify", "Spotify")
    rain = (True, "Rain", "org.mpris.MediaPlayer2.Blanket", "com.rafaelmardojai.Blanket", "Blanket")
    proxy = (True, "Song", "org.mpris.MediaPlayer2.playerctld", "", "")
    check("music: a song counts, also beside rain", music(song) is True and music(rain, proxy, song) is True)
    check("music: not rain, playerctld, a paused player, no title or no player", [music(rain), music(proxy), music((False, *song[1:])),
          *(music((True, t, *song[2:])) for t in ("", "  ", None, "Unknown Track")), c.js("return w.hasMusic([null, undefined]) || w.hasMusic(null)")] == [False] * 8)
    r = c.js("""var q = Qt.createQmlObject('import QtQuick; QtObject { property bool isPlaying: false; property string trackTitle: "A"; property string dbusName: "x" }', w)
        w.mediaPlayers = [q]; var r = [m.musicPlaying]; q.isPlaying = true; r.push(m.musicPlaying)
        w.settings = {music: false}; r.push(m.musicPlaying); w.settings = {}; r.push(m.musicPlaying); q.trackTitle = ''; r.push(m.musicPlaying); return r""")
    check("music: a video in a browser is not music, an album there is", c.js("""
        var q = {isPlaying: true, trackTitle: 'Lecture 4', trackArtist: 'A teacher', trackAlbum: '', dbusName: 'org.mpris.MediaPlayer2.chromium.instance7', desktopEntry: 'chromium', identity: 'Chromium'}
        var r = [w.isMusic(q)]; q.trackAlbum = 'Blue'; r.push(w.isMusic(q)); return r""") == [False, True])
    check("music: follows the player and the setting at once", r == [False, True, False, True, False], r)

def together(s):
    """The plugin's own OmiWinkMotion.qml, with the native face and with the plain one."""
    for name in ("whole", "plain"):
        c = s[name]; c.wait("w.helperReady" if name == "whole" else "!w.useHelper")
        ways = {"poke": "b.triggerPress(1)", "treat": "b.triggerPress(2)", "party": "b.triggerPress(4)", "wheel": "b.wheelMoved(120)",
                "shake": "w.handleHelperLine('shake')", "rush": "w.handleHelperLine('rush')"}
        if name == "plain": del ways["shake"], ways["rush"]
        dead = [k for k, act in ways.items() if c.js(f"m.active || w.x; {act}; return m.reacting") is not True or not c.wait("!m.reacting", limit=9)]
        check(f"own motion, {name}: every input gives a reaction that ends", not dead, dead)
        check(f"own motion, {name}: settings arrive", c.js("w.settings = {personality:'lively', attentionSeconds:9, sleepMinutes:0}; return [m.personality, m.attentionSeconds, m.sleepMinutes]") == ["lively", 9, 0])
    c = s["whole"]; time.sleep(.1)
    # Someone at this computer while it runs would keep it awake.
    c.js("m.userActive = false; m.react('sleep')"); c.wait("m.asleep", limit=9); c.kill(); time.sleep(.2)
    now = c.sent(c.pid())
    check("own motion: a helper that dies in its sleep is told so", c.js("return m.asleep") is True and "bored" in now and now[2] == c.js("return w.poseLine(m.currentPose())"), now)

def places(s):
    c = s["place"]; c.wait("w.helperReady"); time.sleep(.1)
    def after(code):
        c.js(code); time.sleep(.06); return [l for l in c.sent() if l.startswith(("place", "hide"))][-1]
    first = after(""); x = float(first.split(" ")[2])
    check("place: follows a moved slot", float(after("slot.x += 7").split(" ")[2]) == x + 7)
    for what, on, off in (("a faded slot", "slot.opacity = 0", "slot.opacity = 1"), ("an invisible slot", "slot.visible = false", "slot.visible = true"),
                          ("a hidden bar", "bar.barHidden = true", "bar.barHidden = false"), ("a fullscreen window", "w.underFullscreen = true", "w.underFullscreen = false"),
                          ("a drawer folded over it", "slot.clip = true; slot.width = 0", "slot.width = 40; slot.clip = false")):
        gone, back = after(on), after(off)
        check(f"place: hides for {what}, and comes back", gone == "hide" and back.startswith("place"), (gone, back))
    moved = after("""var i = Qt.createQmlObject('import QtQuick; Item { x: 300; width: 40; height: 26 }', slot.parent); w.parent = i; w.x = 0; slot.other = i""".replace("; slot.other = i", ""))
    check("place: follows into another slot", float(moved.split(" ")[2]) == 316 or float(moved.split(" ")[2]) > 300, moved)
    again = after("w.parent.x = 420"); check("place: and that slot's moves", abs(float(again.split(" ")[2]) - float(moved.split(" ")[2]) - 120) < .01, (moved, again))
    for what, emit in (("the screens change", "slot.screensChanged()"), ("the screen's geometry changes", "w.hostWindow.screen.geometryChanged()"),
                       ("the bar's window changes width", "w.sent = {}; w.hostWindow.widthChanged()")):
        n = len(c.sent()); after(emit)
        check(f"place: told afresh when {what}", any(l.startswith("place") for l in c.sent()[n:]), c.sent()[n:])
    n = len(c.sent()); time.sleep(1.5)
    check("place: nothing is sent while nothing moves", not [l for l in c.sent()[n:] if l not in ("pause", "resume")], c.sent()[n:])

def bonds(s):
    for name, want in (("bond", .42), ("bond-junk", 0), ("bond-odd", 0), ("bond-high", 1), ("bond-none", 0)):
        c = s[name]; ok = c.wait("w.bondLoaded")
        check(f"bond: {name} is read as {want}", ok and c.js("return m.bond") == want, c.js("return m.bond"))
    c = s["bond"]; path = c.dir + "/state.json"
    def disk(): return json.load(open(path))["bond"]
    before = os.stat(path).st_mtime_ns
    c.js("m.bondChangedByUser(.42)"); same = os.stat(path).st_mtime_ns == before
    c.js("m.bondChangedByUser(.5); m.bondChangedByUser(.6); m.bondChangedByUser(.7)"); at_once = disk(); time.sleep(1.1)
    check("bond: unchanged is not written; changes at once, then no more until the wait is over", (same, at_once, disk()) == (True, .5, .7), (same, at_once, disk()))
    c.js("m.bondChangedByUser(.8); m.bondChangedByUser(NaN); w.destroy()"); time.sleep(.2)
    check("bond: what is left is written when the widget goes", disk() == .8, disk())

def pointer():
    """Real pointer events through a copy of the bar's drag area, in a process with no desktop."""
    c = Case("pointer", files={"hello": "ready 2\n"}); d = ROOT + "/shell-pointer"; os.makedirs(d + "/run", 0o700)
    for n in ("Ui", "Commons"): os.symlink(f"{SHELL}/{n}", f"{d}/{n}")
    shutil.copy(HERE + "/pointer.qml", d + "/shell.qml")
    env = {k: os.environ[k] for k in ("PATH", "HOME", "LANG") if k in os.environ}
    env.update(OW_DIR=c.dir, QT_QPA_PLATFORM="offscreen", XDG_RUNTIME_DIR=d + "/run", QS_DISABLE_CRASH_HANDLER="1")
    out = subprocess.run(["timeout", "15", "quickshell", "-n", "-p", d + "/shell.qml"], env=env, capture_output=True, text=True)
    got = re.findall(r"ROUTE (.*?)(?:\x1b|$)", out.stdout + out.stderr, re.M)
    want = ["hover true greet,pet 0 0", "pet pet 4 -3", "left press,poke", "right treat", "middle party", "wheel scrolled 120", "drag press", "left-slot false"]
    check("pointer: hover, petting, clicks, wheel and drag reach the face through the bar's drag area", [g.replace(",release", "") for g in got] == want, got or (out.stdout + out.stderr)[-600:])

COMPARE = (("one kill -9", {}, 1), ("one segfault", {}, 1), ("one clean exit", {}, 1), ("dies once before `ready`", {"die": "0", "hello": "", "once": "1"}, 0),
           ("hangs once before `ready`", {"hello": "", "once": "1"}, 0), ("two kills in a row", {}, 2), ("killed while the pointer moves", {}, 1))
SIGNALS = {1: signal.SIGSEGV, 2: signal.SIGTERM}
def compare(s, old):
    n = 0
    for i, (what, _, kills) in enumerate(COMPARE):
        c = s[("prev" if old else "new") + str(i)]
        c.wait("w.helperReady", limit=7)
        if i == 6: c.say("moving\n")
        for _ in range(kills):
            if c.js("return w.helperReady") is True: c.kill(SIGNALS.get(i, signal.SIGKILL), limit=3)
        ok = c.wait("w.helperReady && w.useHelper", limit=1.5 if old else 6)
        n += ok
        if not old: check(f"crash: {what}", ok)
    print(f"      crash cases survived by {'prev' if old else 'v2'}: {n} of {len(COMPARE)}")

def two(s, screens):
    a, b = s["a"], s["b"]; a.wait("w.helperReady")
    call = lambda *x: s.ipc("beyond.mochi", *x)
    check("two screens: one helper, one face", len(a.starts()) == 1 and not b.starts() and b.js("return w.faceVisible") is False)
    check("ipc: reactions and react", call("reactions") == "hop\nlove" and call("react", "love") == "ok" and call("react", "x").startswith("unknown"), call("reactions"))
    a.js("m.bondChangedByUser(.3); m.bondChangedByUser(.35)")
    for turn, (old, new, screen) in enumerate(((a, b, screens[1]), (b, a, screens[0]))):
        # In one turn, as a change of shell.json or of the screens is; in either order.
        a.js("".join(f"all.{c.name}.w.settings = {{screen: '{screen}'}};" for c in ((old, new) if turn else (new, old))))
        ok = new.wait("w.helperReady"); time.sleep(.1); old.js("m.calls = []"); new.js("m.calls = []")
        reply = call("react", "hop")
        check(f"two screens: the face, helper and ipc move to {screen}", ok and reply == "ok" and new.js("return m.calls") == ["react hop"]
              and old.js("return [w.helperReady, w.crashes, w.useHelper]") == [False, 0, True], (ok, reply, new.js("return m.calls"), old.js("return [w.helperReady, w.crashes, w.useHelper]")))
    check("bond: goes along to the other screen", b.js("return m.bond") == .35, b.js("return m.bond"))
    b.js(f"w.settings = {{screen: '{screens[1]}'}}"); a.js("w.destroy()"); ok = b.wait("w.helperReady"); time.sleep(.2)
    check("a screen's bar goes away: the other one takes over", ok and call("react", "hop") == "ok", call("react", "hop"))

def main():
    started, shells, threads = time.time(), [], []
    screens = [m["name"] for m in json.loads(subprocess.run(["hyprctl", "monitors", "-j"], capture_output=True, text=True).stdout)]
    bond = dict(bondSaveMs=800)
    first = [Case("start"), Case("old", files={"hello": "ready\n"}), Case("v3", files={"hello": "ready 3\n"}), Case("missing", helper=False),
        Case("setup", helper=False, props=dict(setupDelayMs=100), files={"setup.sh": f'cd "$(dirname "$0")"; cp "{HERE}/stub-helper.py" omiwink-face; chmod +x omiwink-face\n'}),
        Case("unset", helper=False, props=dict(setupDelayMs=100), files={"setup.sh": 'cd "$(dirname "$0")"; echo asked >> asked; exit 1\n'}), Case("noexec", helper="noexec"),
             Case("partial", props=FAST, files={"hello": "rea|dy 2\n"}), Case("fragment", props=FAST, files={"hello": "ready", "die": "0", "once": "1"})]
    second = [Case("silent", props={**FAST, "handshakeMs": 300}, files={"hello": ""}), Case("dying", props=FAST, files={"hello": "", "die": "0"}),
              Case("healthy", props={**FAST, "healthyMs": 400}), Case("state", props=FAST), Case("owner", props=FAST, files={"linger": ".4"}), Case("real")]
    third = [Case("settings"), Case("input"), Case("place"), Case("bond", props=bond), Case("bond-junk"), Case("bond-odd"), Case("bond-high"), Case("bond-none")]
    for name, text in (("bond", '{"bond": 0.42}'), ("bond-junk", '{"bond": 0.4'), ("bond-odd", '{"bond": "much"}'), ("bond-high", '{"bond": 7}')):
        open(f"{ROOT}/{name}/state.json", "w").write(text)
    plan = [("first", first, [startup]), ("second", second, [crashes, slow_crashes]), ("third", third, [settings, inputs, places, bonds])]
    plan.append(("new", [Case(f"new{i}", files=f) for i, (_, f, _) in enumerate(COMPARE)], [lambda s: compare(s, False)]))
    if PREV:
        olds = [Case(f"prev{i}", files={"hello": "ready\n", **f}, old=True) for i, (_, f, _) in enumerate(COMPARE)]
        for c in olds:            # the helper's second start should speak protocol 1 too
            stub = open(c.native + "/omiwink-face").read().replace('"ready 2\\n"', '"ready\\n"')
            open(c.native + "/omiwink-face", "w").write(stub)
        plan.append(("prev", olds, [lambda s: compare(s, True)]))
    own = PLUGIN + "/OmiWinkMotion.qml"
    plan.append(("own", [Case("whole", props=FAST, motion=own), Case("plain", helper=False, motion=own)], [together]))
    if len(screens) > 1:
        plan.append(("two", [Case("a", {"screen": screens[0]}), Case("b", {"screen": screens[0]}, screen=1)], [lambda s: two(s, s.order)]))
    else: print("skip  two screens: only one is connected")
    def run(name, cases, tests):
        s = Shell(name, cases); shells.append(s)
        if name == "two":
            s.order = [s["a"].js("return w.hostScreenName"), s["b"].js("return w.hostScreenName")]
            for c in s.cases.values():
                c.props["statePath"] = ROOT + "/two.json"
                c.js(f"w.statePath = '{ROOT}/two.json'; w.settings = {{screen: '{s.order[0]}'}}")
        def safe(t):
            try: t(s)
            except Exception as e: check(f"{name}: {getattr(t, '__name__', '')} ran to its end", False, repr(e))
        ts = [threading.Thread(target=safe, args=(t,)) for t in tests]
        for t in ts: t.start()
        for t in ts: t.join()
        noise = [l for l in s.out().splitlines() if re.search(r"TypeError|ReferenceError|Binding loop|CASE|is not a function|Cannot assign", l)]
        check(f"{name}: no QML errors", not noise, noise[:5])
        s.stop()
    try:
        threads.append(threading.Thread(target=pointer)); threads[0].start()
        for args in plan:
            threads.append(threading.Thread(target=run, args=args)); threads[-1].start()
        for t in threads: t.join()
    finally:
        for s in shells: s.stop()
        time.sleep(.3)
        left = subprocess.run(["pgrep", "-f", ROOT], capture_output=True, text=True).stdout.split()
        check("nothing is left running", not left, left)
        for p in left: os.kill(int(p), 9)
        if "KEEP" in os.environ: print("kept", ROOT)
        else: shutil.rmtree(ROOT, ignore_errors=True)
    print(f"{sum(results)} of {len(results)} passed in {time.time() - started:.0f} s")
    sys.exit(0 if all(results) else 1)

main()
