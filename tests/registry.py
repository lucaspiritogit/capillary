"""A registry that misbehaves, for tests/registry.sh: registry.py PORT FOLDER. It holds nothing but the images made below.

The first part of a repository's name says what goes wrong with its layers. FOLDER/log gets a line for every request: the port,
the method, the path and the Authorization header. PORT + 1 stands in for the other host that some registries send downloads to.
"""
import base64, gzip, hashlib, io, json, os, platform, subprocess, sys, tarfile, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PORT, DIR = int(sys.argv[1]), sys.argv[2]
SLOW = int(os.environ.get("SLOW", 1))
ARCH = {"x86_64": "amd64", "aarch64": "arm64"}[platform.machine()]
OCI = "application/vnd.oci.image."
LOGIN = "Basic " + base64.b64encode(b"tester:geheim-7Kq").decode()
blobs, manifests, seen = {}, {}, {}
lock = threading.Lock()


def sha(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def tar(*files, end=True):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w", format=tarfile.PAX_FORMAT) as t:
        for name, text, more in files:
            i = tarfile.TarInfo(name)
            for k, v in more.items():
                setattr(i, k, v)
            if i.type == tarfile.REGTYPE:
                i.size = len(text)
            t.addfile(i, io.BytesIO(text) if i.type == tarfile.REGTYPE else None)
    return out.getvalue() if end else out.getvalue()[:1024 + 100]


def zstd(data, *how):
    return subprocess.run(["zstd", "-qc", *how], input=data, stdout=subprocess.PIPE, check=True).stdout


def image(repo, layers, arch=ARCH, inside=None, wrong_size=0):
    """`layers` holds pairs of a type and the bytes of a blob."""
    rows = []
    for kind, data in layers:
        blobs[sha(data)] = data
        rows.append({"mediaType": OCI + "layer.v1.tar" + kind, "digest": sha(data), "size": len(data) + wrong_size})
    config = json.dumps({"architecture": arch, "os": "linux", "config": {"Cmd": ["/x"]}, "rootfs": {"type": "layers", "diff_ids": inside or [sha(d) for _, d in layers]}}).encode()
    blobs[sha(config)] = config
    m = json.dumps({"schemaVersion": 2, "mediaType": OCI + "manifest.v1+json", "config": {"mediaType": OCI + "config.v1+json", "digest": sha(config), "size": len(config)}, "layers": rows}).encode()
    manifests[repo] = m
    manifests[sha(m)] = m
    return sha(m), len(m)


# Random bytes do not get smaller, so a layer of them is on its way for a while.
noise = os.urandom(3000000)
good = tar(("big", noise, {}), ("x", b"fine\n", {}))
# Each has its own layer, because the engine downloads one only once.
for name in ("cut", "whole", "busy", "away", "changed", "private", "slow", "refresh", "gone", "half", "sick", "limit", "torn", "here"):
    own = tar(("big", noise, {}), ("name", name.encode(), {}), ("x", b"fine\n", {}))
    image(name + "/x", [("+gzip", gzip.compress(own, 1))], inside=[sha(own)])
# Two images with a layer in common. The other layer of the second one takes its time.
common, own = tar(("common", b"kept\n", {})), tar(("big", noise, {}), ("late", b"", {}))
image("late/one", [("", common)])
image("late/two", [("", common), ("", own)])
# Layers that take their time: a second for each fifth, and longer in "wait". What they have in common is the first one. The last
# nine of "ten" are small.
for name in ("steps/x", "ten/x", "wait/left", "wait/right", "wait/quit", "both/left", "both/right"):
    alone = name in ("steps/x", "ten/x", "wait/quit")
    big = tar(("big", hashlib.sha256((name if alone else name.split("/")[0]).encode()).digest() + noise, {}))
    image(name, [("", big)] + [("", tar(("small", (name + str(n)).encode(), {}))) for n in range(9 if name == "ten/x" else 1)])
# A name that is another image from the second time on.
moved = [image("moved/x", [("", tar(("x", b"%d\n" % n, {})))]) for n in (1, 2)]
LINK, HARD, DIRT, FIFO = tarfile.SYMTYPE, tarfile.LNKTYPE, tarfile.DIRTYPE, tarfile.FIFOTYPE
image("bad/dots", [("", tar(("../../../../../../tmp/capillary-escaped", b"x", {}), ("x", b"inside\n", {})))])
image("bad/link", [("", tar(("tmp", b"", {"type": DIRT}), ("out", b"", {"type": LINK, "linkname": "/tmp"}), ("out/capillary-escaped", b"x", {}), ("up", b"", {"type": LINK, "linkname": "../../../../../../../../tmp"}), ("up/capillary-escaped", b"x", {}), ("x", b"inside\n", {})))])
image("bad/hard", [("", tar(("h", b"", {"type": HARD, "linkname": "../../../../../../../../etc/passwd"})))])
image("bad/header", [("", b"\x07" * 5120)])
image("bad/tar", [("", tar(("x", b"y" * 3000, {}), end=False))])
image("bad/gzip", [("+gzip", gzip.compress(good, 1)[:-5000])])
image("bad/size", [("+gzip", gzip.compress(good, 2))], wrong_size=-1000)
image("bad/count", [("", good)], inside=[sha(good), sha(good)])
# Contents that nothing else here has, because a layer that is there already is not downloaded.
image("bad/inside", [("", tar(("x", b"other\n", {})))], inside=[sha(b"none")])
image("bad/xz", [("+gzip", b"\xfd7zXZ\x00" + noise[:5000])])
image("only/s390x", [("", good)], arch="s390x")
manifests["list/s390x"] = json.dumps({"schemaVersion": 2, "manifests": [{"mediaType": OCI + "manifest.v1+json", "digest": "sha256:" + "0" * 64, "size": 1, "platform": {"os": "linux", "architecture": "s390x"}}]}).encode()
attrs = {"pax_headers": {"SCHILY.xattr.user.note": "kept", "SCHILY.xattr.trusted.overlay.redirect": "/etc", "SCHILY.xattr.security.selinux": "a:b:c"}}
odd = tar(("null", b"", {"type": tarfile.CHRTYPE, "devmajor": 1, "devminor": 3}), ("d", b"", {"type": DIRT, "mode": 0o755, "mtime": 1000000000}), ("d/x", b"text", attrs), ("pipe", b"", {"type": FIFO, "uid": 7, "mode": 0o620, "mtime": 1000000000}), ("x", b"first", {}), ("x", b"the second\n", {}), ("same", b"", {"type": HARD, "linkname": "d/x"}), ("n" * 120, b"long", {}), ("é", b"accent", {}))
image("odd/x", [("", odd)])
twice = tar(("x", b"below\n", {})), tar(("x", b"above\n", {}))
image("odd/twice", [("", twice[0]), ("", twice[1]), ("", twice[0])])
try:
    text = tar(("words", b"".join(b"%d words\n" % n for n in range(400000)), {}), ("x", b"fine\n", {}))
    image("zstd/plain", [("+zstd", zstd(text))], inside=[sha(text)])
    # A type that is not true, two frames after each other, and a window of 64 MiB, as `zstd --ultra` can make.
    image("zstd/named-gzip", [("+gzip", zstd(text[:1000000]) + zstd(text[1000000:]))], inside=[sha(text)])
    image("zstd/window", [("+zstd", zstd(text, "-1", "--long=26"))], inside=[sha(text)])
    image("bad/zstd", [("+zstd", zstd(text + bytes(512))[:-500])], inside=[sha(text + bytes(512))])
    # A frame that asks for a window of 2 GiB.
    image("bad/window", [("+zstd", b"\x28\xb5\x2f\xfd\x00\xa8" + b"\x01\x00\x00" + bytes(100))])
except OSError:
    pass


class Registry(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def answer(self, status, body=b"", *headers):
        self.send_response(status)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def refuse(self, status, code, message, *headers):
        self.answer(status, json.dumps({"errors": [{"code": code, "message": message}]}).encode(), *headers)

    def note(self, extra=""):
        with lock, open(DIR + "/log", "a") as f:
            f.write("%d %s %s [%s] [%s] %s\n" % (self.server.server_port, self.command, self.path, self.headers.get("Authorization", ""), self.headers.get("Range", ""), extra))

    def do_POST(self):
        form = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        self.note()
        f = {k: v[0] for k, v in parse_qs(form).items()}
        if self.path == "/token" and f.get("grant_type") == "refresh_token" and f.get("refresh_token") == "erneuert-3Zx" and f.get("service") == "a service":
            return self.answer(200, b'{"access_token":"tok-refresh"}')
        self.refuse(401, "UNAUTHORIZED", "no")

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        self.note()
        path = urlsplit(self.path)
        if path.path == "/token":
            q = parse_qs(path.query)
            who = self.headers.get("Authorization", "")
            if q.get("service") != ["a service"]:
                return self.refuse(400, "BAD", "wrong service")
            if who and who != LOGIN:
                return self.refuse(401, "UNAUTHORIZED", "incorrect username or password")
            return self.answer(200, json.dumps({"token": "tok-" + ("tester" if who else "nobody")}).encode())
        host = self.headers["Host"]
        ask = ("WWW-Authenticate", 'Bearer realm="http://%s/token",service="a service",scope="x"' % host)
        token = self.headers.get("Authorization", "")
        if not token.startswith("Bearer tok-") and self.server.server_port == PORT:
            return self.refuse(401, "UNAUTHORIZED", "authentication required", ask)
        parts = path.path.split("/")
        if len(parts) < 6:
            return self.answer(200, b"{}")
        way, repo, kind, what = parts[2], "/".join(parts[2:4]), parts[4], parts[5]
        if way in ("private", "slow") and token != "Bearer tok-tester" and self.server.server_port == PORT:
            return self.refuse(401, "DENIED", "requested access to the resource is denied", ask)
        if way == "refresh" and token != "Bearer tok-refresh":
            return self.refuse(401, "DENIED", "requested access to the resource is denied", ask)
        # As mirrors of Docker Hub, the first server fails in one way or another, and the second one has everything.
        first = self.server.server_port == PORT
        if first and (way == "gone" or (way == "half" and kind == "blobs")):
            return self.refuse(404, "UNKNOWN", "not here")
        if first and (way == "sick" or (way == "limit" and kind == "blobs")):
            return self.refuse(500 if way == "sick" else 429, "UNAVAILABLE", "not now")
        if kind == "manifests":
            m = manifests.get(what if what in manifests else repo)
            if way == "moved":
                with lock:
                    n = seen[repo] = seen.get(repo, 0) + 1
                m = manifests[moved[min(n, 2) - 1][0]]
            return self.answer(200, m, ("Content-Type", OCI + "manifest.v1+json")) if m else self.refuse(404, "MANIFEST_UNKNOWN", "manifest unknown")
        data = blobs.get(what)
        if data is None:
            return self.refuse(404, "BLOB_UNKNOWN", "blob unknown to registry")
        if len(data) < 1000000 or self.command == "HEAD":
            return self.answer(200, data)
        with lock:
            n = seen[repo] = seen.get(repo, 0) + 1
        if way == "busy" and n < 3:
            return self.refuse(503, "UNAVAILABLE", "try later")
        if way == "away" and self.server.server_port == PORT:
            return self.answer(307, b"", ("Location", "http://127.0.0.2:%d%s?signature=abc" % (PORT + 1, path.path)))
        if way == "changed":
            data = data[:2000000] + b"?" + data[2000001:]
        start = 0
        if self.headers.get("Range") and way != "whole":
            start = int(self.headers["Range"].split("=")[1].split("-")[0])
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, len(data) - 1, len(data)))
        else:
            self.send_response(200)
        self.send_header("Content-Length", str(len(data) - start))
        self.end_headers()
        if (way in ("cut", "whole") and n < 3) or (way == "torn" and first):
            # The connection breaks in the middle, once at each of two places.
            self.wfile.write(data[start:n * 1000000])
            self.close_connection = True
        elif way in ("steps", "ten", "wait", "both"):
            try:
                for at in range(start, len(data), 600000):
                    time.sleep(2 * SLOW if way == "wait" else 1)
                    self.wfile.write(data[at:at + 600000])
                    self.wfile.flush()
                self.note("whole")
            except OSError:
                self.note("broke off")
                self.close_connection = True
        elif way in ("slow", "late"):
            for at in range(start, len(data), 300000):
                self.wfile.write(data[at:at + 300000])
                time.sleep(0.3)
        else:
            self.wfile.write(data[start:])


other = ThreadingHTTPServer(("127.0.0.2", PORT + 1), Registry)
threading.Thread(target=other.serve_forever, daemon=True).start()
main = ThreadingHTTPServer(("127.0.0.1", PORT), Registry)
print("ready", flush=True)
main.serve_forever()
