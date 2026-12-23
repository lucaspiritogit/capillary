#!/usr/bin/env python3
"""Boots the built image in QEMU the way the Mac app does and checks the contract in README.md.

Run it on Linux after build.sh: sudo ./test.py. It needs qemu-system-arm, e2fsprogs, internet access
and /dev/vhost-vsock, which is why it needs root. Three VMs run at once, with 768 MB each. Console
logs and disks stay in out/test. On a slow machine, SLOW=3 makes the time limits 3 times longer.
"""
import concurrent.futures, hashlib, http.client, json, os, re, shutil, socket, subprocess, sys, threading, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "out")
DIR = os.path.join(OUT, "test")
SLOW = float(os.environ.get("SLOW", "1"))
ALPINE = "mirror.gcr.io/library/alpine"
DASHBOARD, READY, CONTROL, PORTS = 7117, 7118, 7119, 7120
BASE = 7000 + os.getpid() % 100000 * 10  # vsock addresses are shared by the whole machine
failed = []


def check(name, ok, detail=""):
    print(f"{'ok   ' if ok else 'FAIL '} {name}" + ("" if ok else f"\n      {detail}"), flush=True)
    if not ok:
        failed.append(name)


class Vsock(http.client.HTTPConnection):
    def __init__(self, cid):
        super().__init__("127.0.0.1", DASHBOARD, timeout=90 * SLOW)
        self.cid = cid

    def connect(self):
        self.sock = dial(self.cid, DASHBOARD, self.timeout)


def dial(cid, port, timeout):
    s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect((cid, port))
    return s


def clean(disk):
    """True if the file system was unmounted properly, so nothing has to be repaired or replayed."""
    head = subprocess.run(["dumpe2fs", "-h", disk], capture_output=True, text=True).stdout
    full = subprocess.run(["e2fsck", "-fn", disk], capture_output=True)
    return "needs_recovery" not in head and re.search(r"state:\s+clean\n", head) and full.returncode == 0


class VM:
    def __init__(self, name, number):
        self.name, self.cid = name, BASE + number
        self.disk, self.boots = f"{DIR}/{name}.disk", 0
        with open(self.disk, "wb") as f:
            f.truncate(8 << 30)

    def boot(self, *extra, swap=False, data=True, net=True):
        self.boots += 1
        self.log, self.qmp = f"{DIR}/{self.name}-{self.boots}.log", f"{self.name}.qmp"
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.web = s.getsockname()[1]
        disks = [["-drive", f"if=none,id=root,file={OUT}/root.img,format=raw,readonly=on", "-device", "virtio-blk-pci,drive=root"]]
        if data:
            disks.append(["-drive", f"if=none,id=data,file={self.disk},format=raw", "-device", "virtio-blk-pci,drive=data"])
        card = ["-netdev", f"user,id=net,hostfwd=tcp:127.0.0.1:{self.web}-:8080", "-device", "virtio-net-pci,netdev=net,romfile="]
        if swap:
            disks.reverse()
        self.p = subprocess.Popen(
            ["qemu-system-aarch64", "-M", "virt,gic-version=3", "-cpu", "max,pauth-impdef=on", "-accel", "tcg,thread=multi",
             "-smp", "2", "-m", "768", "-nodefaults", "-display", "none", "-no-reboot",
             "-kernel", f"{OUT}/Image", "-initrd", f"{OUT}/initrd.img", "-append", "console=hvc0 quiet panic=1",
             "-device", "virtio-serial-pci", "-chardev", f"file,id=con,path={self.log}", "-device", "virtconsole,chardev=con",
             "-device", "virtio-rng-pci", "-device", f"vhost-vsock-pci,guest-cid={self.cid}",
             "-qmp", f"unix:{self.qmp},server=on,wait=off"] + sum(disks, []) + (card if net else []) + list(extra))
        self.began = time.time()

    def line(self, port, send=None):
        """Connects as soon as the VM lets it, and returns the line it answers with."""
        end = time.time() + 90 * SLOW
        while True:
            if self.p.poll() is not None:
                raise RuntimeError("the VM stopped")
            try:
                with dial(self.cid, port, 90 * SLOW) as s:
                    if send:
                        s.sendall(send.encode())
                    got = s.makefile().readline()
                    if got:
                        return got
            except OSError as e:
                if time.time() > end:
                    raise RuntimeError(f"port {port} does not answer: {e}")
            time.sleep(0.2)

    def ready(self):
        text = self.line(READY)
        self.info = json.loads(text)
        print(f"      {self.name}: answered {time.time() - self.began:.0f} s after power on", flush=True)
        return self.info

    def api(self, method, path, body=None, headers=None):
        c = Vsock(self.cid)
        h = {"X-Capillary-Token": self.info["token"], "Content-Type": "application/json"} if headers is None else headers
        c.request(method, path, None if body is None else json.dumps(body), h)
        r = c.getresponse()
        text = r.read().decode(errors="replace")
        c.close()
        return r.status, text

    def status(self, path):
        try:
            return self.api("GET", path)[0]
        except OSError as e:
            return str(e)

    def pull(self, tag):
        return self.api("POST", f"/images/create?fromImage={ALPINE}&tag={tag}")

    def has(self, tag):
        return f"alpine:{tag}" in self.api("GET", "/images/json")[1]

    def run(self, name, script, **host):
        """Starts a container and returns its ID."""
        status, text = self.api("POST", f"/containers/create?name={name}",
                                {"Image": f"{ALPINE}:3.20", "Cmd": ["sh", "-c", script], "HostConfig": host})
        if status != 201:
            raise RuntimeError(f"create: {status} {text}")
        id = json.loads(text)["Id"]
        status, text = self.api("POST", f"/containers/{id}/start")
        if status != 204:
            raise RuntimeError(f"start: {status} {text}")
        return id

    def monitor(self, command):
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(20)
            s.connect(self.qmp)
            f = s.makefile("rw")
            f.readline()
            for c in ("qmp_capabilities", command):
                f.write(json.dumps({"execute": c}) + "\n")
                f.flush()
                while "return" not in json.loads(f.readline()):
                    pass

    def guest_time(self):
        """Asks the container that serves the time through its published port."""
        for _ in range(int(20 * SLOW)):
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{self.web}/", timeout=5) as r:
                    return int(r.read())
            except (OSError, ValueError, http.client.HTTPException):
                time.sleep(0.5)
        return 0

    def through(self, target, request=b"GET / HTTP/1.0\r\n\r\n"):
        """Sends a request to a published port over vsock and returns the answer."""
        with dial(self.cid, PORTS, 20 * SLOW) as s:
            s.sendall(target.encode() + b"\n" + request)
            s.shutdown(socket.SHUT_WR)
            try:
                return s.makefile("rb").read()
            except ConnectionResetError:
                return b""

    def console(self):
        return open(self.log, errors="replace").read()

    def gone(self):
        try:
            return self.p.wait(40 * SLOW) == 0
        except subprocess.TimeoutExpired:
            return False


SERVE_TIME = r"""trap 'exit 0' TERM
while :; do nc -l -p 80 -e sh -c 'read x; printf "HTTP/1.0 200 OK\r\n\r\n"; date +%s' & wait $!; done"""


def everyday(vm):
    """First boot, use, sleep, shutdown, second boot."""
    vm.boot()
    info = vm.ready()
    check("JSON has the token and address", len(info.get("token", "")) == 64 and re.match(r"10\.0\.2\.\d+$", info.get("ip", "")), info)
    check("new disk was formatted", "formatting the new data disk" in vm.console())
    status, page = vm.api("GET", "/", headers={})
    check("dashboard page", status == 200 and "<title>" in page, status)
    check("no token is refused", vm.api("GET", "/containers/json", headers={})[0] == 401)
    check("wrong host name is refused", vm.api("GET", "/", headers={"Host": "example.com"})[0] == 403)
    check("token is accepted", vm.api("GET", "/containers/json?all=1") == (200, "[]"))
    with concurrent.futures.ThreadPoolExecutor(50) as pool:
        codes = list(pool.map(lambda _: vm.status("/containers/json"), range(50)))
    check("50 connections at once", codes == [200] * 50, codes)
    status, text = vm.pull("3.20")
    check("pull alpine", status == 200 and vm.has("3.20"), text[-300:])

    bindings = [{"HostPort": "8080"}, {"HostIp": "127.0.0.1", "HostPort": "8081"}]
    ports = {"PortBindings": {"80/tcp": bindings}, "Memory": 64 << 20, "PidsLimit": 50}
    served = vm.run("served", SERVE_TIME, **ports)
    check("published port, clock is right", abs(vm.guest_time() - time.time()) < 5, vm.guest_time() - time.time())
    answers = [vm.through(f"127.0.0.1 {p}") for p in (8080, 8081)]
    check("published ports over vsock", all(a.startswith(b"HTTP/1.0 200") for a in answers), answers)
    answers = [vm.through(t) for t in ("127.0.0.1 8082", "127.0.0.1 $(id)", "/etc/passwd 80", "")]
    check("other ports over vsock just close", answers == [b""] * 4, answers)
    # Containers share the VM's vsock, so make sure they cannot use it to ask for the token.
    probe = vm.run("probe", f"""cat /proc/self/cgroup; apk add -q socat && echo internet
for cid in 1 {vm.cid} 2; do socat -T 3 - VSOCK-CONNECT:$cid:{READY},connect-timeout=3 </dev/null 2>&1; done
for cid in 1 {vm.cid}; do echo 127.0.0.1 7117 | socat -T 3 - VSOCK-CONNECT:$cid:{PORTS},connect-timeout=3 2>/dev/null || echo refused; done; echo end""")
    status, _ = vm.api("POST", f"/containers/{probe}/wait")
    _, logs = vm.api("GET", f"/containers/{probe}/logs?stdout=1&stderr=1")
    check("container has internet access", "internet" in logs, logs)
    check("container cannot get the token over vsock", "end" in logs and "socat" in logs and info["token"] not in logs, logs)

    check("container cannot use the port for published ports", logs.count("refused") == 2, logs)

    vm.monitor("stop")
    time.sleep(6)
    vm.monitor("cont")
    end = time.time() + 15 * SLOW
    while "moved the clock" not in vm.console() and time.time() < end:
        time.sleep(0.5)
    off = vm.guest_time() - time.time()
    check("clock is right after sleep", abs(off) < 3 and "moved the clock" in vm.console(), off)

    check("shutdown request", vm.line(CONTROL, "shutdown\n") == "ok\n" and vm.gone())
    check("disk was unmounted cleanly", clean(vm.disk))
    check("token is not in the console log", info["token"] not in vm.console() and "Dashboard:" in vm.console())

    vm.boot()
    again = vm.ready()
    check("token is kept", again.get("token") == info["token"], again)
    check("second boot did not format", "formatting" not in vm.console())
    check("image is kept", vm.has("3.20"))
    state = json.loads(vm.api("GET", f"/containers/{served}/json")[1])["State"]
    check("container was stopped, not killed", state["Status"] == "exited" and state["ExitCode"] == 0, state)
    check("container starts again", vm.api("POST", f"/containers/{served}/start")[0] == 204 and vm.guest_time() > 0)
    vm.monitor("system_powerdown")
    check("power button", vm.gone())
    check("disk was unmounted cleanly after the power button", clean(vm.disk))


def accidents(vm):
    """Disks in the other order, a wrong hardware clock, and a power cut."""
    vm.boot("-rtc", "base=2020-01-01T00:00:00", swap=True)
    check("disk order does not matter", "token" in vm.ready(), vm.info)
    check("nonsense is refused", vm.line(CONTROL, "time soon\n").startswith("error") and vm.line(CONTROL, "x\n").startswith("error"))
    check("HTTPS fails with a wrong clock", vm.pull("3.20")[0] != 200 or not vm.has("3.20"))
    check("app can set the time", vm.line(CONTROL, f"time {int(time.time())}\n") == "ok\n")
    status, text = vm.pull("3.20")
    check("HTTPS works then", status == 200 and vm.has("3.20"), text[-300:])
    served = vm.run("served", SERVE_TIME, PortBindings={"80/tcp": [{"HostPort": "8080"}]})
    time.sleep(7)  # the guest compares its clocks every 5 seconds, and writes to the disk as often
    off = vm.guest_time() - time.time()
    check("that time stays", abs(off) < 5, off)
    vm.p.kill()
    vm.p.wait()
    vm.boot(swap=True)
    check("starts after a power cut", "token" in vm.ready(), vm.info)
    check("image is kept after a power cut", vm.has("3.20"), vm.api("GET", "/images/json"))
    check("container starts after a power cut", vm.api("POST", f"/containers/{served}/start")[0] == 204 and vm.guest_time() > 0)
    check("shutdown after a power cut", vm.line(CONTROL, "shutdown\n") == "ok\n" and vm.gone() and clean(vm.disk))


def refusals(vm):
    """A data disk that is not ours, no data disk, and no network."""
    with open(vm.disk, "r+b") as f:
        f.truncate(64 << 20)
        f.write(b"someone's data" * 1000)
    before = hashlib.sha256(open(vm.disk, "rb").read()).digest()
    vm.boot()
    check("other data is reported", "left alone" in vm.ready().get("error", ""), vm.info)
    check("shutdown without an engine", vm.line(CONTROL, "shutdown\n") == "ok\n" and vm.gone())
    check("other data is untouched", hashlib.sha256(open(vm.disk, "rb").read()).digest() == before)
    vm.boot(data=False)
    check("missing disk is reported", "no data disk" in vm.ready().get("error", ""), vm.info)
    vm.monitor("system_powerdown")
    check("power button without an engine", vm.gone())
    with open(vm.disk, "wb") as f:
        f.truncate(1 << 30)
    vm.boot(net=False)
    check("dashboard works without a network", vm.ready().get("ip") == "" and vm.api("GET", "/images/json") == (200, "[]"), vm.info)
    check("shutdown without a network", vm.line(CONTROL, "shutdown\n") == "ok\n" and vm.gone())


def main():
    os.environ["PATH"] += ":/usr/sbin:/sbin"
    for tool in ("qemu-system-aarch64", "e2fsck", "dumpe2fs"):
        if not shutil.which(tool):
            sys.exit(f"{tool} is missing: sudo apt install qemu-system-arm e2fsprogs")
    if not os.access("/dev/vhost-vsock", os.W_OK):
        sys.exit("cannot open /dev/vhost-vsock: run this with sudo, and try modprobe vhost_vsock")
    os.makedirs(DIR, exist_ok=True)
    os.chdir(DIR)  # the path of a unix socket has to be short

    vms = []

    def scenario(f, number):
        vm = VM(f.__name__, number)
        vms.append(vm)
        try:
            f(vm)
        except Exception as e:
            check(f"{f.__name__} ran to the end", False, f"{type(e).__name__}: {e}. See {vm.log}")

    threads = [threading.Thread(target=scenario, args=(f, n)) for n, f in enumerate((everyday, accidents, refusals))]
    try:
        for t in threads:
            t.start()
        for t in threads:
            t.join()
    finally:
        for vm in vms:
            if vm.p.poll() is None:
                vm.p.kill()
    print(f"\n{len(failed)} failed" if failed else "\nall passed")
    sys.exit(bool(failed))


main()
