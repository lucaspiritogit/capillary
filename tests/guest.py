"""Plays the Mac for tests/guest.sh: boots the guest in QEMU, reads its news, and connects to its engine over the second network card.
guest.py PART IMAGE INITRD FOLDER CID"""
import json, os, socket, struct, subprocess, sys, threading, time

part, image, initrd, folder, cid = sys.argv[1:5] + [int(sys.argv[5])]
os.chdir(os.path.dirname(os.path.abspath(sys.argv[0])) + "/..")
MB = 1 << 20
IMG = "mirror.gcr.io/library/alpine:3.20"
env = dict(os.environ, DOCKER_HOST=f"unix://{folder}/sock")
env.pop("DOCKER_CONTEXT", None)

START = time.time()
def check(name, ok, got=""):
    print(f"ok    {name}  ({time.time() - START:.0f} s" + (f": {got})" if got != "" else ")") if ok else f"FAIL  {name}\n  got: {got}", flush=True)

def until(what, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if what(): return True
        time.sleep(0.02)
    return False

class Vm:
    def __init__(vm, run=1):
        vm.log = open(f"{folder}/console", "ab")
        if os.path.exists(f"{folder}/qmp"): os.unlink(f"{folder}/qmp")
        vm.born = time.time()
        vm.qemu = subprocess.Popen(["qemu-system-aarch64", "-M", "virt,gic-version=3", "-cpu", "max,pauth-impdef=on", "-accel", "tcg,thread=multi",
            "-smp", "4", "-m", "700", "-nodefaults", "-display", "none", "-no-reboot", "-kernel", image, "-initrd", initrd,
            "-append", f"console=hvc0 panic=1 capillary.button=3 capillary.run={run}", "-device", "virtio-serial-pci", "-chardev", f"file,id=con,path={folder}/console,append=on",
            "-device", "virtconsole,chardev=con", "-device", "virtio-rng-pci", "-device", f"vhost-vsock-pci,guest-cid={cid}",
            "-drive", f"if=none,id=data,file={folder}/disk,format=raw,cache=unsafe", "-device", "virtio-blk-pci,drive=data",
            "-netdev", "user,id=net", "-device", "virtio-net-pci,netdev=net,romfile=",
            "-netdev", f"tap,id=mac,ifname=cap{cid},script=no,downscript=no", "-device", "virtio-net-pci,netdev=mac,romfile=,mac=02:00:00:00:00:02", "-qmp", f"unix:{folder}/qmp,server=on,wait=off"])
        until(lambda: os.path.exists(f"{folder}/qmp"), 10)
        vm.control = socket.socket(socket.AF_UNIX); vm.control.connect(f"{folder}/qmp"); vm.lines = vm.control.makefile("r"); vm.lines.readline()
        vm.lock = threading.Lock(); vm.ask("qmp_capabilities")
        # There is nobody to ask for addresses on that card. The guest takes every frame to have its own hardware address.
        if part == "work":
            for c in ("link set cap%d mtu 65521 address 02:00:00:00:00:02 arp off up", "addr add 240.0.2.16/24 dev cap%d"): subprocess.run(["ip", *(c % cid).split()], check=True)
        vm.news = []
        until(vm.connect, 60)
        vm.up = time.time() - vm.born
        threading.Thread(target=vm.read, daemon=True).start()
    def ask(vm, what, **args):
        with vm.lock:
            vm.control.sendall(json.dumps({"execute": what, "arguments": args}).encode() + b"\n")
            while "return" not in (a := json.loads(vm.lines.readline())) and "error" not in a: pass
            return a.get("return")
    def connect(vm):
        vm.line = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM); vm.line.settimeout(1)
        try: vm.line.connect((cid, 1024))
        except OSError: vm.line.close(); return False
        vm.line.settimeout(None); return True
    def read(vm):
        part = b""
        try:
            while d := vm.line.recv(4096):
                *whole, part = (part + d).split(b"\0")
                vm.news += [w.decode().split("\n") for w in whole]
        except OSError: pass
    def says(vm, *lines): return until(lambda: vm.news and [l for l in vm.news[-1] if l] == list(lines), 10)
    def off(vm):
        vm.ask("system_powerdown")
        try: vm.qemu.wait(20)
        except subprocess.TimeoutExpired: vm.qemu.kill(); check("shuts down", False, "it had to be killed")

def serve():
    """The engine's socket, as on the Mac."""
    l = socket.socket(socket.AF_UNIX); l.bind(f"{folder}/sock"); l.listen(64)
    def pump(a, b):
        try:
            while d := a.recv(65536): b.sendall(d)
            b.shutdown(1)
        except OSError: pass
    def one(c):
        v = socket.create_connection(("240.0.2.2", 1), 5); v.settimeout(None)
        t = threading.Thread(target=pump, args=(v, c)); t.start(); pump(c, v); t.join(); v.close(); c.close()
    while True: threading.Thread(target=one, args=(l.accept()[0],), daemon=True).start()

def docker(*args, wait=60):
    try: r = subprocess.run(["docker", *args], env=env, capture_output=True, text=True, timeout=wait)
    except subprocess.TimeoutExpired: return "timed out"
    return (r.stdout + r.stderr).strip() if r.returncode else r.stdout.strip()

def work():
    """What the guest tells the Mac, and what is there after it was off."""
    os.truncate(os.open(f"{folder}/disk", os.O_CREAT | os.O_RDWR), 4096 * MB)
    vm = Vm(); threading.Thread(target=serve, daemon=True).start()
    check("says that nothing runs", vm.says("idle"), f"after {vm.up:.0f} s: {vm.news}")
    docker("pull", "-q", IMG)
    docker("run", "-d", "--name", "stays", "-p", "8080:80", "-p", "0.0.0.0:5353:53/udp", IMG, "sleep", "1000")
    check("says what runs and its ports", until(lambda: vm.news[-1][0] == "busy" and sorted(vm.news[-1][1:3]) == ["5353 udp 0.0.0.0 stays", "8080 tcp 127.0.0.1 stays"], 10), vm.news[-1:])
    vm.line.sendall(b"%d\n" % (time.time_ns() + 7200 * 10**9)); time.sleep(1)
    now = docker("exec", "stays", "date", "+%s"); check("follows the Mac's clock", now.isdigit() and abs(int(now) - 7200 - time.time()) < 5, now)
    seen = docker("run", "--rm", IMG, "sh", "-c", "wget -qO- -T 5 http://240.0.2.2:1/_ping || echo no"); check("containers do not reach the engine", seen.endswith("no"), seen)
    page = docker("run", "--rm", IMG, "wget", "-qO-", "-T", "10", "http://dl-cdn.alpinelinux.org/alpine/")
    check("the network works", "latest-stable" in page, page[-60:-20].strip())
    docker("rm", "-f", "stays"); check("says that it ended", vm.says("idle"), vm.news[-1:])
    docker("run", "-d", "--name", "waits", "--restart", "always", IMG, "false"); time.sleep(6)
    check("a container that waits for its restart counts", vm.news[-1][0] == "busy", vm.news[-1]); docker("rm", "-f", "waits")
    docker("run", "-d", "--name", "always", "--restart", "always", IMG, "sleep", "1000"); docker("stop", "-t", "0", "always")
    state = lambda: docker("ps", "-a", "--format", "{{.Names}} {{.State}}")
    check("stopped", vm.says("idle") and state() == "always exited", state())
    vm.off(); vm = Vm(); docker("version"); check("stays so if the guest was only off", vm.says("idle") and state() == "always exited", state())
    vm.off(); vm = Vm(2); docker("version"); check("starts with a new start of the Mac's program", until(lambda: state() == "always running", 10), state())
    check("the engine finds its firewall rules", "could not repair" not in open(f"{folder}/console", errors="replace").read())
    vm.off()

def disk():
    """The disk is made larger between two starts, and the file system follows."""
    f = os.open(f"{folder}/disk", os.O_CREAT | os.O_RDWR)
    def blocks():
        os.lseek(f, 1024, 0); b = os.read(f, 1024)
        return struct.unpack_from("<I", b, 4)[0] / 262144
    os.truncate(f, 4096 * MB); vm = Vm(); vm.off(); check("a new disk", blocks() == 4, f"{blocks()} GB, up after {vm.up:.0f} s")
    os.truncate(f, 9216 * MB); vm = Vm(); vm.off(); check("a larger disk is used", blocks() > 8.9, f"{blocks():.2f} GB")
    check("no complaints", "could not use" not in open(f"{folder}/console", errors="replace").read())

try: globals()[part](); print("done")
finally: subprocess.run(["pkill", "-9", "-f", f"guest-cid={cid}$|guest-cid={cid} "])
