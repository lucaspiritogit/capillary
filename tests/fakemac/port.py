"""Turns a copy of vm/ into a program for Linux: port.py FOLDER. Everything else stays as it is.
Messages to Objective-C objects become calls of C functions, which are written to messages.h and end up in fake.c.
port.py FOLDER PROGRAM then finishes the program that was built from it."""
import os, re, struct, subprocess, sys

def segments(program):
    """Where the parts of an ELF file are in memory, in the file, and how long they are."""
    b = open(program, "rb").read()
    at, size, n = struct.unpack_from("<Q", b, 32)[0], *struct.unpack_from("<HH", b, 54)
    for i in range(n):
        kind, _, offset, address, _, length = struct.unpack_from("<IIQQQQ", b, at + i * size)
        if kind == 1: yield address, offset, length

d = sys.argv[1]
if len(sys.argv) > 2:
    # On Linux, Blood puts functions that only crash in the place of some that its blocks need. They lead to those in fake.c now.
    lines = [l.split() for l in subprocess.run(["nm", sys.argv[2]], capture_output=True, text=True, check=True).stdout.splitlines()]
    intel = os.uname().machine == "x86_64"
    with open(sys.argv[2], "r+b") as f:
        def put(at, what):
            where = [a for a in segments(sys.argv[2]) if a[0] <= at < a[0] + a[2]][0]
            f.seek(at - where[0] + where[1]); f.write(what)
        for name in "_Block_copy objc_autoreleasePoolPush objc_autoreleasePoolPop".split():
            to = [int(l[0], 16) for l in lines if l[1:] == ["T", name]][0]
            for at in [int(l[0], 16) for l in lines if l[1:] == ["t", name]]: put(at, b"\xe9" + (to - at - 5).to_bytes(4, "little", signed=True) if intel else (0x14000000 | (to - at) // 4 & 0x3ffffff).to_bytes(4, "little"))
        # Nothing comes back from the one that frees a block, as far as its caller knows. So blocks are never freed here.
        for l in lines:
            if len(l) == 3 and "vm.drop_block_" in l[2]: put(int(l[0], 16), b"\xc3" if intel else b"\xc0\x03\x5f\xd6")
    sys.exit()

def change(name, *pairs):
    s = open(f"{d}/{name}").read()
    for old, new in pairs:
        assert old in s, f"{name}: {old}"
        s = s.replace(old, new)
    open(f"{d}/{name}", "w").write(s)

s, c = open(f"{d}/sys.blood").read(), ""
def message(m):
    global c
    c += f'void *mac_{m[2]}(void *o, void *x, void *y, void *z) {{ return objc_msgSend(o, "{m[1]}", x, y, z); }}\n'
    return f'fn {m[2]}({m[3]}{m[4]} = "mac_{m[2]}"'
s = re.sub(r'@objc\("([^"]+)"\) fn (\w+)\((.*\))(.*)', message, s)
for name in "open bind sendto recvfrom setsockopt getrlimit setrlimit".split():
    s, n = re.subn(rf'= "{name}"$', f'= "mac_{name}"', s, flags=re.M); assert n == 1, name
for name in "objc_getClass sel_registerName objc_allocateClassPair class_addMethod objc_registerClassPair clock_gettime_nsec_np".split(): s = s.replace(f'"{name}"', f'"mac_{name}"')
open(f"{d}/sys.blood", "w").write(s); open(f"{d}/messages.h", "w").write(c)
change("ports.blood", ("const EADDRINUSE: i32 = 48", "const EADDRINUSE: i32 = 98"))
change("main.blood", ("e.code == 61", "e.code == 111"))
s = re.sub(r"macos: Link \{.*", 'linux: Link { c_sources: ["fake.c"] }', open(f"{d}/package.blood").read())
open(f"{d}/package.blood", "w").write(s.replace('"capillary_vm_*",', '"capillary_vm_*", "mac_*",'))
