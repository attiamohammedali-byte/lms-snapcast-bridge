"""End-to-end test: fake Lyrion (slimproto + HTTP) drives a squeezelite binary,
which must decode each test file and write correct 16-bit PCM to stdout."""
import http.server, os, socket, struct, subprocess, sys, threading, time
import numpy as np, soundfile as sf

BIN = sys.argv[1]
QEMU = sys.argv[2:]          # e.g. ["qemu-aarch64"] for foreign archs
DIR = "/tmp/e2e"; os.makedirs(DIR, exist_ok=True)
RATE, SECS, FL, FR = 44100, 3, 440.0, 660.0

t = np.arange(int(RATE * SECS)) / RATE
stereo = np.stack([0.5 * np.sin(2*np.pi*FL*t), 0.5 * np.sin(2*np.pi*FR*t)], axis=1)
files = {
    "flac": ("f", "test.flac", dict(format="FLAC")),
    "mp3":  ("m", "test.mp3",  dict(format="MP3")),
    "ogg":  ("o", "test.ogg",  dict(format="OGG", subtype="VORBIS")),
    "opus": ("u", "test.opus", dict(format="OGG", subtype="OPUS")),
}
for name, (_, fn, kw) in files.items():
    r = 48000 if name == "opus" else RATE
    tt = np.arange(int(r * SECS)) / r
    data = np.stack([0.5*np.sin(2*np.pi*FL*tt), 0.5*np.sin(2*np.pi*FR*tt)], axis=1)
    sf.write(os.path.join(DIR, fn), data, r, **kw)

# HTTP server for the audio files
class Q(http.server.SimpleHTTPRequestHandler):
    def __init__(s, *a, **k): super().__init__(*a, directory=DIR, **k)
    def log_message(s, *a): pass
httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Q)
HTTP_PORT = httpd.server_address[1]
threading.Thread(target=httpd.serve_forever, daemon=True).start()

def strm(fmt, path, rate=RATE):
    req = f"GET /{path} HTTP/1.0\r\n\r\n".encode()
    body = b"strm" + struct.pack(">cBBBBBBBBBBBBBIHI",
        b"s", ord("1"), ord(fmt), ord("?"), ord("?"), ord("?"), ord("?"),
        1, 0, 0, ord("0"), 0, 0, 0, 0, HTTP_PORT, 0) + req
    return struct.pack(">H", len(body)) + body

def dominant(x, r):
    spec = np.abs(np.fft.rfft(x * np.hanning(len(x))))
    return np.fft.rfftfreq(len(x), 1/r)[np.argmax(spec)]

def drain(c):
    try:
        while c.recv(4096): pass
    except OSError: pass

HELPER = "/home/claude/SnapcastBridge/helper/snapcast-pipe.pl"
results, caps = {}, None
for name, (fmt, fn, _) in files.items():
    rr = 48000 if name == "opus" else RATE
    # fake Snapserver tcp stream
    snk = socket.socket(); snk.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    snk.bind(("127.0.0.1", 0)); snk.listen(1); snk_port = snk.getsockname()[1]
    got = bytearray()
    def sink():
        c, _ = snk.accept()
        while True:
            d = c.recv(65536)
            if not d: break
            got.extend(d)
    threading.Thread(target=sink, daemon=True).start()
    # fake Lyrion slimproto
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0)); srv.listen(1); port = srv.getsockname()[1]
    p = subprocess.Popen(["perl", HELPER, "--host", "127.0.0.1", "--port", str(snk_port), "--rate", str(rr), "--"]
                         + QEMU + [BIN, "-s", f"127.0.0.1:{port}", "-o", "-", "-a", "16", "-r", str(rr),
                                   "-m", "02:00:00:00:00:01", "-n", "test", "-d", "all=info"],
                         stderr=open(f"/tmp/e2e/{name}.log", "w"))
    srv.settimeout(10); print(name, "waiting for player", flush=True)
    conn, _ = srv.accept(); conn.settimeout(None)
    print(name, "player connected", flush=True)
    hdr = conn.recv(8); ln = struct.unpack(">I", hdr[4:8])[0]
    helo = b""
    while len(helo) < ln: helo += conn.recv(ln - len(helo))
    if caps is None: caps = helo[36:].decode(errors="replace")
    t0 = time.time()
    audg = b"audg" + struct.pack(">IIBBII", 0, 0, 1, 255, 0x10000, 0x10000)
    conn.sendall(struct.pack(">H", len(audg)) + audg)
    conn.sendall(strm(fmt, fn))
    threading.Thread(target=drain, args=(conn,), daemon=True).start()
    time.sleep(3.5)
    elapsed = time.time() - t0
    print(name, "stopping, got", len(got), flush=True)
    p.terminate()
    try: p.wait(timeout=5)
    except subprocess.TimeoutExpired: print("helper did not exit on TERM", flush=True); p.kill()
    conn.close(); srv.close(); snk.close()
    pcm = np.frombuffer(bytes(got[: len(got)//4*4]), dtype="<i2").reshape(-1, 2).astype(float)
    nz = np.nonzero(np.abs(pcm[:, 0]) > 100)[0]
    if not len(nz):
        results[name] = f"FAIL no audio ({len(got)} bytes)"; continue
    lead_ms = nz[0] / rr * 1000
    seg = pcm[nz[0]: nz[0] + rr]
    l, r = dominant(seg[:, 0], rr), dominant(seg[:, 1], rr)
    peak = np.abs(seg).max() / 32768
    realtime = len(pcm) / rr / elapsed
    ok = abs(l - FL) < 3 and abs(r - FR) < 3 and 0.3 < peak < 0.7 and 0.9 < realtime < 1.15
    results[name] = (f"{'OK  ' if ok else 'FAIL'} L={l:.0f}Hz R={r:.0f}Hz peak={peak:.2f} "
                     f"audio starts {lead_ms:.0f} ms in, delivered {realtime:.2f}x real time")

print("capabilities:", caps)
for k, v in results.items(): print(f"{k:5s} {v}")
sys.exit(0 if all(v.startswith("OK") for v in results.values()) else 1)
