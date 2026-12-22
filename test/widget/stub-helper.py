#!/usr/bin/python3 -I
# Stands in for native/omiwink-face: logs what the widget sends, and says what
# the test writes to its fifo. $0 is <dir>/<case>/helper, with files beside it.
import os, signal, sys, threading, time
here = os.path.dirname(os.path.abspath(sys.argv[0]))
def read(name, default=""):
    try: return open(f"{here}/{name}").read()
    except OSError: return default
def log(line):
    with open(f"{here}/log", "a") as f: f.write(f"{time.time():.3f} {os.getpid()} {line}\n")
log("START")
hello, die = read("hello", "ready 2\n"), read("die")
if read("once"):                      # only the first start goes wrong
    for name in ("hello", "die", "once"):
        if os.path.exists(f"{here}/{name}"): os.remove(f"{here}/{name}")
for part in hello.split("|"):
    os.write(1, part.encode()); time.sleep(.05)
if die:                               # exits at once, whatever it said
    time.sleep(float(die)); os._exit(1)
if read("linger"):                    # slow to go when told to
    def bye(*_): log("TERM"); time.sleep(float(read("linger"))); os._exit(0)
    signal.signal(signal.SIGTERM, bye)
def fifo():
    while True:
        with open(f"{here}/say") as f: data = f.read()
        os.write(1, data.encode())
threading.Thread(target=fifo, daemon=True).start()
for line in sys.stdin: log(line.rstrip("\n"))
log("EOF")
os._exit(0)
