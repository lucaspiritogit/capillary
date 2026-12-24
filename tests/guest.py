"""Plays the Mac for tests/guest.sh: boots the guest in QEMU, reads its reports, and does what vm/main.blood does with them.
guest.py PART IMAGE INITRD FOLDER CID"""
import json, os, re, socket, struct, subprocess, sys, threading, time

part, image, initrd, folder, cid = sys.argv[1:5] + [int(sys.argv[5])]
os.chdir(os.path.dirname(os.path.abspath(sys.argv[0])) + "/..")
MB = 1 << 20
SIZE = 1536 if part == "memory" else 700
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
    def __init__(vm):
        vm.log = open(f"{folder}/console", "ab")
        for f in ("qmp", "sock"):
            if os.path.exists(f"{folder}/{f}"): os.unlink(f"{folder}/{f}")
        vm.born = time.time()
        vm.qemu = subprocess.Popen(["qemu-system-aarch64", "-M", "virt,gic-version=3", "-cpu", "max,pauth-impdef=on", "-accel", "tcg,thread=multi",
            "-smp", "4", "-m", str(SIZE), "-nodefaults", "-display", "none", "-no-reboot", "-kernel", image, "-initrd", initrd,
            "-append", "console=hvc0 panic=1 psi=1 capillary.button=3", "-device", "virtio-serial-pci", "-chardev", f"file,id=con,path={folder}/console,append=on",
            "-device", "virtconsole,chardev=con", "-device", "virtio-rng-pci", "-device", f"vhost-vsock-pci,guest-cid={cid}",
            "-device", "virtio-balloon-pci", "-drive", f"if=none,id=data,file={folder}/disk,format=raw,cache=unsafe", "-device", "virtio-blk-pci,drive=data",
            "-netdev", "user,id=net", "-device", "virtio-net-pci,netdev=net,romfile=", "-qmp", f"unix:{folder}/qmp,server=on,wait=off"])
        until(lambda: os.path.exists(f"{folder}/qmp"), 10)
        vm.control = socket.socket(socket.AF_UNIX); vm.control.connect(f"{folder}/qmp"); vm.lines = vm.control.makefile("r"); vm.lines.readline()
        vm.lock = threading.Lock(); vm.ask("qmp_capabilities")
        vm.now, vm.answers, vm.reports, vm.listen = [], [], 0, True
        until(vm.connect, 60)
        vm.up = time.time() - vm.born
        threading.Thread(target=vm.read, daemon=True).start()
    def ask(vm, what, **args):
        with vm.lock:
            vm.control.sendall(json.dumps({"execute": what, "arguments": args}).encode() + b"\n")
            while "return" not in (a := json.loads(vm.lines.readline())) and "error" not in a: pass
            return a.get("return")
    def connect(vm):
        vm.line = dial(1027, 1)
        return vm.line
    def read(vm):
        def record():
            try: return vm.line.recv(64, socket.MSG_WAITALL)
            except OSError: return b""
        while len(d := record()) == 64:
            w = d.decode().split()
            if w[0] == "now":
                old, vm.now = vm.now, [int(n) for n in w[1:]]; vm.reports += 1
                if vm.listen and (not old or old[3] != vm.now[3]): vm.ask("balloon", value=(SIZE - vm.now[3]) * MB)
            else: vm.answers.append(w)
    def tell(vm, text):
        vm.answers.clear(); vm.line.sendall(text.ljust(64).encode())
    def answer(vm, seconds): return vm.answers[0] if until(lambda: vm.answers, seconds) else None
    def resident(vm): return int(re.search(r"VmRSS:\s+(\d+)", open(f"/proc/{vm.qemu.pid}/status").read())[1]) // 1024
    def taken(vm): return SIZE - vm.ask("query-balloon")["actual"] // MB
    def off(vm):
        vm.ask("system_powerdown")
        try: vm.qemu.wait(20)
        except subprocess.TimeoutExpired: vm.qemu.kill(); check("shuts down", False, "it had to be killed")

def dial(port, wait):
    v = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM); v.settimeout(wait)
    try: v.connect((cid, port))
    except OSError: v.close(); return None
    v.settimeout(None); return v

def serve():
    """The engine's socket, as on the Mac."""
    l = socket.socket(socket.AF_UNIX); l.bind(f"{folder}/sock"); l.listen(64)
    def pump(a, b):
        try:
            while d := a.recv(65536): b.sendall(d)
            b.shutdown(1)
        except OSError: pass
    def one(c):
        if v := dial(1024, 5):
            t = threading.Thread(target=pump, args=(v, c)); t.start(); pump(c, v); t.join(); v.close()
        c.close()
    while True: threading.Thread(target=one, args=(l.accept()[0],), daemon=True).start()

def docker(*args, wait=60):
    try: r = subprocess.run(["docker", *args], env=env, capture_output=True, text=True, timeout=wait)
    except subprocess.TimeoutExpired: return "timed out"
    return (r.stdout + r.stderr).strip() if r.returncode else r.stdout.strip()

def memory():
    os.truncate(os.open(f"{folder}/disk", os.O_CREAT | os.O_RDWR), 4096 * MB)
    vm = Vm(); threading.Thread(target=serve, daemon=True).start()
    check("the guest reports", until(lambda: vm.now, 5), f"after {vm.up:.0f} s: {vm.now}")
    before = vm.now[2]
    docker("pull", "-q", IMG)
    # One container takes 500 MB and ends. The other one stays, and does nothing yet.
    fill = "dd if=/dev/zero of=/dev/shm/x bs=1M count=%d 2>/dev/null && "
    docker("run", "-d", "--name", "stays", "--shm-size", "1g", IMG, "sleep", "1000")
    since = time.time()
    docker("run", "-d", "--name", "large", "--shm-size", "1g", IMG, "sh", "-c", fill % 500 + "sleep 2")
    check("counts containers", until(lambda: vm.now[0] == 2, 5) and vm.now[2] > before, vm.now)
    check("reports what is in use", until(lambda: vm.now[4] > 550, 20), f"{vm.now[4]} MB")
    peak = vm.resident()
    check("sees a container end", until(lambda: vm.now[0] == 1, 20) and until(lambda: vm.now[4] < 300, 20), vm.now)
    check("keeps the memory at first", vm.now[3] == 0, vm.now[3])
    check("then gives it back", until(lambda: vm.taken() > 700, 45), f"{vm.taken()} MB after {time.time() - since:.0f} s")
    until(lambda: vm.resident() < peak - 400, 10)
    check("the computer has it again", vm.resident() < peak - 400, f"{peak} MB, then {vm.resident()} MB")
    # Nothing announces this one. Without the brakes, the kernel would end it, because the Mac answers late here.
    vm.listen = False; t = time.time()
    p = threading.Thread(target=lambda: result.append(docker("exec", "stays", "sh", "-c", "dd if=/dev/zero of=/dev/null bs=900M count=1 2>/dev/null && " + fill % 900 + "echo whole"))); result = []; p.start()
    check("asks for all of it when a program needs it", until(lambda: vm.now[3] == 0, 20), f"after {time.time() - t:.1f} s")
    time.sleep(2); held = not result
    vm.ask("balloon", value=SIZE * MB); vm.listen = True; p.join()
    check("a program waits instead of being killed", held and result == ["whole"], result)
    killed = docker("exec", "stays", "grep", "oom_kill ", "/proc/vmstat"); check("the kernel killed nothing", killed == "oom_kill 0", killed)
    vm.qemu.kill()

def sleep():
    """Pausing for real, and what has to be right afterwards."""
    os.truncate(os.open(f"{folder}/disk", os.O_CREAT | os.O_RDWR), 4096 * MB)
    vm = Vm(); threading.Thread(target=serve, daemon=True).start()
    docker("pull", "-q", IMG); docker("run", "-d", "--name", "stays", IMG, "sleep", "1000"); until(lambda: vm.now[0] == 1, 5)
    total = docker("exec", "stays", "grep", "MemTotal", "/proc/meminfo")
    vm.tell("rest"); check("does not rest while a container runs", vm.answer(5) == ["rest", "0"], vm.answers)
    docker("rm", "-f", "stays"); until(lambda: vm.now[0] == 0, 5)
    t = time.time(); vm.tell("rest"); check("rests when nothing runs", vm.answer(10) == ["rest", "1"], f"after {time.time() - t:.1f} s")
    check("a sleeping guest keeps little", SIZE - vm.taken() < 300, f"{vm.taken()} of {SIZE} MB are back, {vm.now[4]} in use, {vm.resident()} MB with QEMU itself")
    vm.ask("stop"); time.sleep(4); t = time.time(); vm.ask("balloon", value=SIZE * MB); vm.ask("cont")
    vm.tell(f"wake {time.time_ns()}"); check("wakes", vm.answer(5) == ["set"], f"clock set after {time.time() - t:.2f} s")
    docker("version"); check("answers soon", time.time() - t < 3, f"{time.time() - t:.2f} s with the docker command")
    now, seen = (docker("run", "--rm", IMG, "sh", "-c", "date +%s; grep MemTotal /proc/meminfo") + "\n").split("\n")[:2]
    check("a program sees all of the memory when it begins", seen == total, f"{seen}, at first {total}")
    check("the clock is right", now.isdigit() and abs(int(now) - time.time()) < 3, now)
    check("all memory is there again", docker("run", "--rm", IMG, "true") == "" and vm.now[3] == 0 and until(lambda: vm.taken() == 0, 5), vm.now)
    vm.tell(f"time {time.time_ns() + 7200 * 10**9}"); time.sleep(1)
    now = docker("run", "--rm", IMG, "date", "+%s"); check("follows the Mac's clock", now.isdigit() and abs(int(now) - 7200 - time.time()) < 5, now)
    page = docker("run", "--rm", IMG, "wget", "-qO-", "-T", "10", "http://dl-cdn.alpinelinux.org/alpine/")
    check("the network still works", "latest-stable" in page, page[-60:-20].strip())
    vm.qemu.kill()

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
