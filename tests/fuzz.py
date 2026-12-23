#!/usr/bin/env python3
"""Random input for the shell, the file system, disk/tar/RedSea images and the HolyC interpreter.

Usage: fuzz.py [path to holy_unix] [seconds] [seed]

A crash, a sanitizer report or a hang is a failure, and so is a result that differs from what it is compared with:
the shell with /bin/sh, HolyC arithmetic with the same program compiled as C, the file system with a model of it.
"""
import os
import random
import re
import struct
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "bin", "holy_unix"))
SECONDS = float(sys.argv[2]) if len(sys.argv) > 2 else 60
SEED = int(sys.argv[3]) if len(sys.argv) > 3 else random.randrange(1 << 32)
rnd = random.Random(SEED)
tmp = tempfile.TemporaryDirectory()
failures = 0


def fail(what, args, detail):
    global failures
    failures += 1
    print(f"FAIL {what} (seed {SEED})\n  input: {args!r}\n  {detail[-1500:]}")
    if failures >= 5:
        sys.exit(1)


def run(what, *args):
    args = [a.replace("\0", "") if isinstance(a, str) else a for a in args]
    try:
        p = subprocess.run([BIN, *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    except subprocess.TimeoutExpired:
        fail(what, args, "hung")
        return None, ""
    out = p.stdout.decode("latin-1")
    if p.returncode < 0 or "Sanitizer" in out or "runtime error" in out:
        fail(what, args, f"status {p.returncode}: {out}")
    return p.returncode, out


TOKENS = ["echo", "a", "b c", "$x", "${x}", "${x:-y}", "${#x}", "$(", ")", "`", "'", '"', "\\", "|", "||", "&&", "&", ";", ";;", ">", ">>",
          "<", "<<EOF", "EOF", "\n", "2>&1", "&>", ">&2", "$((", "))", "1", "+", "/0", "for i in", "do", "done", "while", "until", "if", "then",
          "elif", "else", "fi", "case x in", "esac", "f() {", "}", "f", "break", "continue", "return", "*", "?", "[a-", "]", "[", "test", "-eq", "!",
          "!!", "!1", "cat", "/tmp/a", "/etc/*", "/dev/null", "/proc/tasks", "read x", "x=1", "alias q=", "q", "unset x", "sort", "head -n", "exit 3",
          "#", "..", "/", "-", "%", "ls -la", "sed s/a/b/g", "grep -E", "(", "a|b", "tr a-z", "cut -d: -f", "~", "\t", "\x01" + "0", "\x7f", "é"]
COMMANDS = """ls cat echo ps cd pwd mkdir rmdir touch rm cp mv kill uname uptime whoami dmesg god grep head tail wc stat chmod chown date find sort
uniq tee df du diff hexdump cal ln readlink export unset env printenv source alias unalias history jobs fg bg sysctl tar ping netstat crontab
cron doldoc holyless bible godpassage goddoodle redsea peek poke memdump disasm hpm man apropos whatis curl id groups su sudo passwd stty test [
wintile cut tr sed paste fold basename dirname lsmod insmod rmmod vmstat pstree ulimit ipcs which type hostname sync who w nl xxd time read true
godword holyc run linecnt help""".split()
ARGS = ["-", "--", "-a", "-l", "-n", "-r", "-p", "-c", "-f", "-d", "-w", "-s", "-x", "-xf", "-cf", "-tf", "-1", "0", "1", "9223372036854775807",
        "-9223372036854775808", "99999999999999999999", "0x", "abc", "", " ", "/", ".", "..", "/etc/passwd", "/tmp/a", "/tmp", "/dev/null", "/nope/x",
        "/boot/redsea.img", "/home/terry/welcome.DD", "/proc/version", "cat", "ls", "fsck", "extract", "put", "inspect", "%s%n", "'a b'", "'*'", "'['",
        "'\\('", "'s/\\(/x/'", "'s/a*/b/g'", "'a-z'", "=", "a=b", "--json", "--hex", "'48 89'", "install", "kernel.hostname=x", "A" * 300, "777", "q" * 2000]


def fuzz_shell():
    text = " ".join(rnd.choice(TOKENS) for _ in range(rnd.randrange(1, 40)))
    if rnd.random() < 0.3:
        text = text.replace(" ", "")
    run("shell text", "-c", text)


def fuzz_commands():
    lines = [" ".join([rnd.choice(COMMANDS)] + [rnd.choice(ARGS) for _ in range(rnd.randrange(5))]) for _ in range(12)]
    run("commands", "-c", "\n".join(l + " < /dev/null" if rnd.random() < 0.8 else "echo a b | " + l for l in lines))


SAFE = ["a", "b", "x y", "$v", '"$v"', "'$v'", "${v}", "${n:-d}", "${#v}", "$((1+2*3))", "$(echo c d)", '"$(echo c; echo d)"', "'a  b'", '"e  f"',
        "\\$v", "a\\ b", '"\\"q\\""', "$n", '""', "''", "*", "[ab]x", "`echo t`"]


def safe_command(depth=0):
    pick = rnd.randrange(12)
    words = " ".join(rnd.choice(SAFE) for _ in range(rnd.randrange(1, 5)))
    if pick < 4 or depth > 2:
        return "echo " + words
    a, b = safe_command(depth + 1), safe_command(depth + 1)
    return [f"{a} | sort", f"{a} && {b}", f"false || {b}", f"for i in {words}; do echo \"[$i]\"; done", f"if [ {rnd.randrange(3)} -lt 2 ]; then {a}; else {b}; fi",
            f"echo {words} {words}; {a}", f"{a}; {b}", f"{a} | tr a-c x-z | head -n 2", f"for i in 1 2; do {a}; done | wc -l | tr -d ' '",
            f"case {rnd.choice(['a', 'ab', 'b'])} in a) {a};; a*|c) {b};; *) echo other;; esac", f"true; echo $?; false; echo $?",
            f"printf_=1; {b}"][pick]


def fuzz_against_sh():
    # no assignment inside a pipeline: holysh runs its parts in one shell, sh each in its own
    text = "cd /tmp\nv='a b'\n" + "\n".join(rnd.choice(["", "v='p  q'; "]) + safe_command() for _ in range(4))
    with tempfile.TemporaryDirectory(dir=tmp.name) as empty:
        want = subprocess.run(["/bin/sh", "-c", text.replace("cd /tmp", "cd " + empty)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"}).stdout.decode()
    rc, out = run("shell against /bin/sh", "-c", text)
    if rc is not None and out != want:
        fail("shell against /bin/sh", text, f"holysh: {out!r}\n  sh:     {want!r}")


def fuzz_fs():
    """Random file operations against a model of them: a dict from path to None (a folder) or the file's text."""
    tree = {"/tmp": None}
    names = ["a", "b", "c"]
    script = []
    for _ in range(40):
        paths = ["/tmp"] + ["/tmp/" + "/".join(rnd.choice(names) for _ in range(rnd.randrange(1, 4))) for _ in range(2)]
        p, q = paths[1], paths[2]
        parent = tree.get(p.rsplit("/", 1)[0], "") is None
        inside = [k for k in tree if k.startswith(p + "/")]
        op = rnd.randrange(6)
        if op == 0:
            script.append(f"mkdir {p}")
            if parent and p not in tree:
                tree[p] = None
        elif op in (1, 2):
            text = "t%d" % rnd.randrange(100)
            script.append(f"echo {text} {'>>' if op == 2 else '>'} {p}")
            if parent and tree.get(p, "") is not None:
                tree[p] = (tree.get(p, "") if op == 2 else "") + text + "\n"
        elif op == 3:
            script.append(f"rmdir {p}")
            if p in tree and tree[p] is None and not inside:
                del tree[p]
        elif op == 4:
            script.append(f"rm -r {p}")
            for k in inside + [p]:
                tree.pop(k, None)
        else:
            script.append(f"mv {p} {q}")
            dst = q + "/" + p.rsplit("/", 1)[1] if tree.get(q, "") is None else q
            dst_parent = tree.get(dst.rsplit("/", 1)[0], "") is None
            full = any(k.startswith(dst + "/") for k in tree)
            into_itself = (dst + "/").startswith(p + "/")
            same_kind = dst not in tree or (p in tree and (tree[p] is None) == (tree[dst] is None))
            if p in tree and dst_parent and not into_itself and same_kind and not full:
                moved = {dst + k[len(p):]: tree.pop(k) for k in inside + [p]}
                tree.update(moved)
    img = os.path.join(tmp.name, "fs.img")
    if os.path.exists(img):
        os.unlink(img)
    run("file operations", "--disk", img, "-c", "\n".join(script))
    want = "".join(f"{p}\n" for p in sorted(tree)) + "".join(tree[p] for p in sorted(tree) if tree[p] is not None)
    files = [p for p in sorted(tree) if tree[p] is not None]
    rc, out = run("file system after a restart", "--disk", img, "-c", "find /tmp | sort" + (f"; cat {' '.join(files)}" if files else ""))
    if rc is not None and out != want:
        fail("file system against its model", "\n".join(script), f"got {out!r}\n  want {want!r}")


def fnv(data):
    h = 0xCBF29CE484222325
    for c in data:
        h = ((h ^ c) * 0x100000001B3) & ((1 << 64) - 1)
    return h


def disk_image(files):
    body = b""
    for path, data in [(b"/tmp", None), (b"/home", None), (b"/home/terry", None)] + files:
        body += struct.pack("<BIIIQIQ", 1 if data is None else KIND, 0o777, 1000, 1000, 0, len(path), len(data or b"")) + path + (data or b"")
    return b"HNXDISK1" + struct.pack("<QQ", len(body), fnv(body)) + body


def mutate(data):
    data = bytearray(data)
    for _ in range(rnd.choice([1, 1, 2, 5, 20])):
        if not data:
            break
        at = rnd.randrange(min(len(data), rnd.choice([64, 600, 2048, len(data)])) or 1)
        kind = rnd.randrange(4)
        if kind == 0:
            data[at] = rnd.randrange(256)
        elif kind == 1:
            data[at:at + 8] = rnd.choice([b"\xff" * 8, b"\0" * 8, b"\x7f" * 8, struct.pack("<q", -1 << 63), struct.pack("<q", (1 << 63) - 1), struct.pack("<q", rnd.randrange(64))])
        elif kind == 2:
            del data[at:at + rnd.randrange(1, 700)]
        else:
            data[at:at] = bytes(rnd.randrange(256) for _ in range(rnd.randrange(1, 40)))
    return bytes(data)


def fix_tar(data):
    """Gives each 512-byte block that looks like a header a right checksum, so its other fields are read."""
    data = bytearray(data)
    for at in range(0, len(data) - 511, 512):
        if data[at + 257:at + 262] == b"ustar":
            data[at + 148:at + 156] = b" " * 8
            data[at + 148:at + 156] = b"%06o\0 " % sum(data[at:at + 512])
    return bytes(data)


def stored_file(img, path):
    data = open(img, "rb").read()
    at = 24
    while at < len(data):
        plen, dlen = struct.unpack_from("<IQ", data, at + 21)
        name = data[at + 33:at + 33 + plen]
        if name == path:
            return data[at], data[at + 33 + plen:at + 33 + plen + dlen]
        at += 33 + plen + dlen
    raise SystemExit("fuzz.py: cannot read a disk image it needs")


def fuzz_images():
    img = os.path.join(tmp.name, "image.img")
    kind = rnd.randrange(3)
    if kind == 0:
        body = mutate(SEED_DISK[24:])
        open(img, "wb").write(b"HNXDISK1" + struct.pack("<QQ", len(body), fnv(body)) + body if rnd.random() < 0.9 else mutate(SEED_DISK))
        run("disk image", "--disk", img, "-c", "find / | wc -l; rm -r /home; sync")
    elif kind == 1:
        open(img, "wb").write(disk_image([(b"/tmp/x", fix_tar(mutate(SEED_TAR)))]))
        run("tar archive", "--disk", img, "-c", "tar -tf /tmp/x; mkdir /tmp/o; tar -xf /tmp/x /tmp/o; find /tmp/o")
    else:
        open(img, "wb").write(disk_image([(b"/tmp/x", mutate(SEED_REDSEA))]))
        run("RedSea image", "--disk", img, "-c", "for j in '' --json; do redsea inspect /tmp/x $j; redsea ls /tmp/x $j; redsea fsck /tmp/x $j; done;"
            "redsea cat /tmp/x ONCE.HC; redsea extract /tmp/x README.DD /tmp/e; redsea put /tmp/x /tmp/e NEW.TXT; redsea put /tmp/x /tmp/x ONCE.HC; redsea fsck /tmp/x")


def expression(depth=0):
    if depth > 4 or rnd.random() < 0.25:
        return rnd.choice(["a", "b", "c", str(rnd.randrange(100)), str(rnd.randrange(1 << 62)), hex(rnd.randrange(1 << 20))])
    if rnd.random() < 0.2:
        return rnd.choice(["-", "~", "!"]) + "(" + expression(depth + 1) + ")"
    op = rnd.choice(["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "==", "!=", "<", ">", "<=", ">=", "&&", "||"])
    left, right = expression(depth + 1), expression(depth + 1)
    if op in ("/", "%"):
        right = str(rnd.randrange(1, 1000))
    if op in ("<<", ">>"):
        left, right = f"(({left}) + 0)", str(rnd.randrange(63))  # + 0: a comparison is a 32-bit int in C
    if op not in ("<<", ">>", "==", "!=", "<", ">", "<=", ">=") and rnd.random() < 0.5:  # clang refuses chained comparisons, and a shift must stay under 64
        return f"({left}) {op} ({right})"
    return f"({left} {op} {right})"


def fuzz_holyc_against_c():
    """The same HolyC program in the interpreter and compiled to machine code by way of C."""
    lines = [f"I64 a = {rnd.randrange(1 << 40)};", f"I64 b = 0 - {rnd.randrange(1 << 40)};", f"I64 c = {rnd.randrange(8)};"]
    for i in range(60):
        lines.append(f"I64 v{i} = {expression()};")
        lines.append(f'"%d\\n", v{i};')
        if i % 10 == 0:
            lines.append(f"for (I64 k{i} = 0; k{i} < {rnd.randrange(30)}; k{i}++) {{ if (k{i} % 3 == 1) {{ c += k{i}; }} else {{ c ^= a; }} }}")
    src = os.path.join(tmp.name, "prog.HC")
    # Constants are 64 bits wide in HolyC, but ints once translated to C (a known difference, see the README)
    wide = re.sub(r"\b(0x[0-9a-f]+|[0-9]+)\b", r"\1LL", "\n".join(lines))
    open(src, "w").write("I32 main() {\n" + wide + "\nreturn 0;\n}\n")
    exe = os.path.join(tmp.name, "prog")
    cc = dict(os.environ, CC=os.environ.get("CC", "cc") + " -fwrapv -w")
    c = subprocess.run([os.path.join(HERE, "..", "tools", "holyc"), src, "-o", exe], env=cc, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if c.returncode:
        fail("compiling HolyC", "\n".join(lines), c.stdout.decode())
        return
    want = subprocess.run([exe], stdout=subprocess.PIPE).stdout.decode()
    rc, out = run("HolyC program", "-e", "\n".join(lines))
    if out != want:
        for i, (x, y) in enumerate(zip(out.split("\n"), want.split("\n"))):
            if x != y:
                fail("HolyC interpreter against C", lines[:3] + [l for l in lines if l.startswith(f"I64 v{i} ")], f"interpreter {x!r}, compiled {y!r}")
                return
        fail("HolyC interpreter against C", "\n".join(lines), out)


HC_TOKENS = ["I64 x", "x", "y", "=", "==", "+=", "/=", "<<=", "++", "--", "(", ")", "{", "}", ";", ",", "if", "else", "while", "for", "asm", "mov rax,", "push",
             "pop rbx", '"%d\\n"', '"', "'a'", "'", "%", "/", "0", "1", "0x", "0b1", "9999999999999999999999", "#define M", "M", "#ifdef M", "#endif", "\n", "!", "~", "-",
             "&&", "||", "God", "Exit", "//", "/*", "*/", "Uptime", "F64", "U8 *", "%s%s", "\\", "i<9", "x*x"]


def fuzz_holyc_text():
    run("HolyC text", "-e", rnd.choice(["", " "]).join(rnd.choice(HC_TOKENS) for _ in range(rnd.randrange(1, 40))))


seed_img = os.path.join(tmp.name, "seed.img")
run("making the seed images", "--disk", seed_img, "-c", "mkdir /tmp/d; seq 1 300 > /tmp/d/n; echo x > /tmp/d/y; cd /tmp; tar -cf t.tar d; tar -tf t.tar; ln -s d l")
KIND, SEED_TAR = stored_file(seed_img, b"/tmp/t.tar")
SEED_REDSEA = stored_file(seed_img, b"/boot/redsea.img")[1]
SEED_DISK = open(seed_img, "rb").read()

print(f"Fuzzing {BIN} for {SECONDS:.0f} s, seed {SEED}")
targets = [fuzz_shell, fuzz_commands, fuzz_against_sh, fuzz_fs, fuzz_images, fuzz_holyc_text]
counts = {t.__name__: 0 for t in targets + [fuzz_holyc_against_c]}
end = time.time() + SECONDS
turn = 0
while time.time() < end:
    target = fuzz_holyc_against_c if turn % 60 == 0 else targets[turn % len(targets)]
    turn += 1
    target()
    counts[target.__name__] += 1
print(", ".join(f"{n[5:]} {c}" for n, c in counts.items()))
print("Fuzzing found", failures, "failures")
sys.exit(1 if failures else 0)
