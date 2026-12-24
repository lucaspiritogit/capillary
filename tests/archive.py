"""Writes the archives for tests/archive.sh: archive.py FOLDER, or archive.py big MEGABYTES to send one large image to stdout."""
import gzip, hashlib, io, json, os, platform, subprocess, sys, tarfile

ARCH = {"x86_64": "amd64", "aarch64": "arm64"}[platform.machine()]
OCI = "application/vnd.oci.image."
LINK, HARD, DIRT = tarfile.SYMTYPE, tarfile.LNKTYPE, tarfile.DIRTYPE


def hexsum(data):
    return hashlib.sha256(data).hexdigest()


def tar(*files):
    """A file is a name with its bytes, or with a pair of a type and what it links to."""
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w", format=tarfile.PAX_FORMAT) as t:
        for name, what in files:
            i = tarfile.TarInfo(name)
            if isinstance(what, tuple):
                i.type, i.linkname = what
                t.addfile(i)
            else:
                i.size = len(what)
                t.addfile(i, io.BytesIO(what))
    return out.getvalue()


def zstd(data):
    return subprocess.run(["zstd", "-qc"], input=data, stdout=subprocess.PIPE, check=True).stdout


def layer(text, *more):
    return tar(("etc", (DIRT, "")), ("x", text.encode() + b"\n"), ("only-" + text, os.urandom(3000)), *more)


def config(layers, arch=ARCH, diffs=None, **more):
    return json.dumps({"architecture": arch, "os": "linux", "config": {"Cmd": ["/x"], "Env": ["A=b"], **more},
                       "rootfs": {"type": "layers", "diff_ids": diffs or ["sha256:" + hexsum(l) for l in layers]}}).encode()


def blob(data, name=None):
    return ("blobs/sha256/" + (name or hexsum(data)), data)


def row(data, kind, **more):
    return {"mediaType": OCI + kind, "digest": "sha256:" + hexsum(data), "size": len(data), **more}


def oci(name, layers, pack=lambda d: d, kind="", conf=None, named="org.opencontainers.image.ref.name", arch=ARCH, **more):
    """The files of an OCI layout with one image."""
    conf = conf or config(layers, arch, **more)
    packed = [pack(l) for l in layers]
    man = json.dumps({"schemaVersion": 2, "config": row(conf, "config.v1+json"), "layers": [row(p, "layer.v1.tar" + kind) for p in packed]}).encode()
    note = {"annotations": {named: name}} if name else {}
    index = json.dumps({"schemaVersion": 2, "manifests": [row(man, "manifest.v1+json", **note)]}).encode()
    return [("oci-layout", b'{"imageLayoutVersion":"1.0.0"}'), *[blob(p) for p in packed], blob(conf), blob(man), ("index.json", index)]


def old(name, layers, conf=None, paths=None):
    """The form of Docker before version 25, in which every layer has a folder."""
    conf = conf or config(layers)
    paths = paths or [hexsum(l) + "/layer.tar" for l in layers]
    man = json.dumps([{"Config": hexsum(conf) + ".json", "RepoTags": [name], "Layers": paths}]).encode()
    return [(hexsum(conf) + ".json", conf), *[(p, l) for p, l in zip(paths, layers) if l is not None], ("manifest.json", man)]


def main(folder):
    def put(name, files, pack=lambda d: d, cut=None):
        with open(folder + "/" + name, "wb") as f:
            f.write(pack(files if isinstance(files, bytes) else tar(*files))[:cut])

    a, b = layer("below"), layer("above", ("etc/new", b"n\n"))
    put("old", old("t/old:1", [a, b]))
    # A layer that comes twice was a link.
    linked = old("t/linked:1", [a, b, None], config([a, b, a]), [hexsum(a) + "/layer.tar", hexsum(b) + "/layer.tar", "c/layer.tar"])
    put("linked", linked[:-1] + [("c/layer.tar", (LINK, "../" + hexsum(a) + "/layer.tar")), linked[-1]])
    # skopeo and podman put the layers at the top.
    put("podman", old("localhost/t/podman:1", [a], paths=[hexsum(a) + ".tar"]))
    put("oci", oci("localhost/t/oci:1", [layer("oci")]))
    put("oci-gzip", oci("docker.io/t/oci-gzip:1", [layer("oci-gzip")], lambda d: gzip.compress(d, 1), "+gzip", named="io.containerd.image.name"))
    put("noname", oci("latest", [layer("noname")]))
    put("whole-gzip", old("t/whole-gzip:1", [layer("whole-gzip")]), lambda d: gzip.compress(d, 1))
    whole = [("etc", (DIRT, "")), ("etc/motd", b"from outside\n"), ("bin/x", b"#!\n")]
    put("files", whole)
    put("files-gzip", whole, gzip.compress)
    try:
        put("oci-zstd", oci("t/oci-zstd:1", [layer("oci-zstd")], zstd, "+zstd"))
        put("whole-zstd", old("t/whole-zstd:1", [layer("whole-zstd")]), zstd)
    except OSError:
        pass

    # Two platforms under one name, and one more that the index names and the archive lacks. The note says who built it.
    other = "arm64" if ARCH == "amd64" else "amd64"
    mans, files = [], []
    for arch in (ARCH, other):
        one = oci("", [layer("two-" + ("own" if arch == ARCH else "other"))], arch=arch)
        files += one[1:-1]
        mans.append(row(one[-2][1], "manifest.v1+json", platform={"os": "linux", "architecture": arch}))
    mans.append({"mediaType": OCI + "manifest.v1+json", "digest": "sha256:" + "1" * 64, "size": 5, "platform": {"os": "linux", "architecture": "s390x"}})
    mans.append({"mediaType": OCI + "manifest.v1+json", "digest": "sha256:" + "2" * 64, "size": 5, "platform": {"os": "unknown", "architecture": "unknown"}})
    index = json.dumps({"schemaVersion": 2, "manifests": mans}).encode()
    top = json.dumps({"schemaVersion": 2, "manifests": [row(index, "index.v1+json", annotations={"io.containerd.image.name": "docker.io/t/two:1"})]}).encode()
    put("two", [("oci-layout", b"{}"), *files, blob(index), ("index.json", top)])

    # From here on, each has something wrong. Its layer is its own, so that one which is kept by mistake shows.
    def bad(name, change=lambda files, l: files, make=oci, cut=None, **more):
        l = layer("bad-" + name)
        put("bad-" + name, change(make("t/bad:1", [l], **more), l), cut=cut)

    def swap(old, new):
        return lambda files, l: [(n, new(d) if old(n, d, l) else d) for n, d in files]

    def is_layer(n, d, l):
        return d == l

    bad("dots", lambda f, l: f + [("../../../../../../tmp/capillary-escaped", b"x")])
    bad("dots-inside", lambda f, l: f + [("a/../../../../../tmp/capillary-escaped", b"x")])
    bad("absolute", lambda f, l: f + [("/tmp/capillary-escaped", b"x")])
    bad("link", lambda f, l: f + [("a", (LINK, "../../../../../../etc"))])
    bad("link-absolute", lambda f, l: f + [("a", (LINK, "/etc/passwd"))])
    bad("hardlink", lambda f, l: f + [("a", (HARD, "../../../../etc/passwd"))])
    bad("path", make=old, paths=["../../../../../../etc/passwd"])
    bad("path-absolute", make=old, paths=["/etc/passwd"])
    # In the contents of a file, so that the archive itself stays right.
    bad("digest-layer", swap(is_layer, lambda d: d[:3000] + bytes([d[3000] ^ 1]) + d[3001:]))
    bad("digest-config", swap(lambda n, d, l: b"rootfs" in d and d[:1] == b"{", lambda d: d.replace(b'"A=b"', b'"A=c"')))
    bad("digest-manifest", swap(lambda n, d, l: b'"layers": [' in d, lambda d: d + b" "))
    bad("digest-old", swap(lambda n, d, l: b"rootfs" in d and d[:1] == b"{", lambda d: d.replace(b'"A=b"', b'"A=c"')), make=old)
    # Every digest in here is right, but the config names other contents. Whoever reuses layers by that name must not believe it.
    victim = layer("victim")
    bad("contents", diffs=["sha256:" + hexsum(victim)])
    put("victim", old("t/victim:1", [victim]))
    bad("count", diffs=["sha256:" + "3" * 64] * 2)
    bad("no-layer", lambda f, l: [x for x in f if x[1] != l])
    bad("no-config", lambda f, l: [x for x in f if b"rootfs" not in x[1]])
    bad("loop", lambda f, l: f[:-1] + [("index.json", (LINK, "b")), ("b", (LINK, "index.json"))])
    bad("cut", cut=6000)
    bad("json", lambda f, l: f[:-1] + [("index.json", b'{"manifests":[{"digest":')])
    bad("name", lambda f, l: f, make=lambda n, ls: old("../../etc/passwd:1", ls))
    bad("platform", arch="../../x")
    bad("layer-dots", make=lambda n, ls: old("t/layer-dots:1", [layer("dots", ("../../../../../../../../tmp/capillary-escaped", b"x"), ("out", (LINK, "/tmp")), ("out/capillary-escaped", b"x"))]))
    put("bad-empty", b"")
    put("bad-files", whole)
    put("bad-noise", os.urandom(20000))
    put("bad-gzip", gzip.compress(tar(*old("t/bad:1", [layer("bad-gzip")])))[:-900])


def big(size):
    """Sends one image in the old form without ever holding it. Its layer has a file of random bytes for each 64 megabytes."""
    part, files = os.urandom(1 << 20), []
    for n in range(size // 64):
        i = tarfile.TarInfo("big%d" % n)
        i.size = 64 << 20
        files.append(i.tobuf())

    def pieces():
        for n, head in enumerate(files):
            yield head
            for k in range(64):
                yield bytes([n, k]) + part[2:]
        yield bytes(1024)

    total, sums = 0, hashlib.sha256()
    for p in pieces():
        sums.update(p)
        total += len(p)
    conf = config([], diffs=["sha256:" + sums.hexdigest()])
    man = json.dumps([{"Config": hexsum(conf) + ".json", "RepoTags": ["t/big:1"], "Layers": ["l/layer.tar"]}]).encode()
    out = sys.stdout.buffer
    i = tarfile.TarInfo("l/layer.tar")
    i.size = total
    out.write(i.tobuf())
    for p in pieces():
        out.write(p)
    out.write(bytes(-total % 512))
    out.write(tar((hexsum(conf) + ".json", conf), ("manifest.json", man)))


big(int(sys.argv[2])) if sys.argv[1] == "big" else main(sys.argv[1])
