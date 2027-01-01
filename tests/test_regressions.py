#!/usr/bin/env python3
"""Regression tests: each case is a bug that once existed. Usage: test_regressions.py [path to holy_unix]"""
import calendar
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import tempfile
import time

BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "bin", "holy_unix"))
passed = failed = 0


def run(*args, timeout=20, stdin=b""):
    """Runs holy_unix; returns (status, output). A hang gives status None, a crash a negative one."""
    try:
        p = subprocess.run([BIN, *args], input=stdin, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        return p.returncode, p.stdout.decode("latin-1")
    except subprocess.TimeoutExpired:
        return None, "(hung)"


def report(name, ok, detail):
    global passed, failed
    if ok:
        passed += 1
        print("  [PASS]", name)
    else:
        failed += 1
        print("  [FAIL]", name, "--", detail[:300])


def sh(name, cmd, want, status=0):
    """Runs a shell command and compares the whole output and the exit status."""
    rc, out = run("-c", cmd)
    report(name, out == want and rc == status, f"got {rc} {out!r}, wanted {status} {want!r}")


def hc(name, code, want, status=0):
    rc, out = run("-e", code)
    report(name, out == want and rc == status, f"got {rc} {out!r}, wanted {status} {want!r}")


def check(name, ok, detail=""):
    report(name, bool(ok), str(detail))


def section(title):
    print("\n---", title, "---")


class Terminal:
    """An interactive session on a pseudo-terminal."""

    def __init__(self, *args):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.execv(BIN, [BIN, *args])
        self.text = ""

    def wait(self, what, seconds=8):
        end = time.time() + seconds
        while what not in self.text and time.time() < end:
            if select.select([self.fd], [], [], 0.1)[0]:
                try:
                    data = os.read(self.fd, 65536)
                except OSError:
                    break
                if not data:
                    break
                self.text += data.decode("latin-1")
        found = what in self.text
        self.seen, self.text = self.text, self.text.split(what, 1)[1] if found else ""
        return found

    def send(self, text):
        try:
            os.write(self.fd, text.encode())
        except OSError:
            pass  # the session has ended; the next wait() fails

    def close(self):
        os.kill(self.pid, signal.SIGKILL)
        os.waitpid(self.pid, 0)
        os.close(self.fd)


def shell_tests():
    section("Shell parsing")
    many = " ".join(str(i) for i in range(500))
    sh("a command keeps all of its 500 words", f"echo {many}", many + "\n")
    sh("a word of 5000 characters is kept whole", "echo " + "w" * 5000 + " | wc -c", "5001\n")
    sh("a variable of 5000 characters is kept whole", "x=" + "v" * 5000 + "; echo ${#x}", "5000\n")
    sh("a long command substitution is kept whole", "x=$(seq 1 1000); echo $x | wc -w", "1000\n")
    sh("an unquoted variable splits into words", "x='a   b'; echo $x; echo \"$x\"", "a b\na   b\n")
    sh("an assignment does not split", "x='a  b'; y=$x; echo \"$y\"", "a  b\n")
    sh("~ is the home directory", "echo ~ ~/x '~'", "/home/terry /home/terry/x ~\n")
    sh("~ in assignments and redirections", "X=~/f; echo $X; echo hi > ~/z; cat < ~/z; echo a=~/f $((~5))", "/home/terry/f\nhi\na=~/f -6\n")
    sh("file name patterns", "cd /tmp; touch b.txt a.txt c.md; echo *.txt '*.txt' \\*.txt no*.x", "a.txt b.txt *.txt *.txt no*.x\n")
    sh("patterns in a directory", "mkdir /tmp/d1 /tmp/d2; touch /tmp/d1/x /tmp/d2/x; echo /tmp/d?/x", "/tmp/d1/x /tmp/d2/x\n")
    sh("a backslash keeps a space", "touch /tmp/a\\ b; ls /tmp/a*", "/tmp/a b\n")
    sh("for takes a quoted item as one", "for i in 'a b' c; do echo [$i]; done", "[a b]\n[c]\n")
    sh("nested ${ }", "echo ${A:-${B:-c}}", "c\n")
    sh("a redirection target is expanded", "f=/tmp/t; echo x > $f; cat /tmp/t", "x\n")
    sh("a quoted case pattern is literal", "case ab in 'a*') echo no;; a*) echo yes;; esac", "yes\n")
    sh("an alias keeps its later quotes", "alias hi='echo hello'; hi 'a  b'", "hello a  b\n")
    sh("an unknown alias is an error", "alias nope", "alias: nope: not found\n", 1)
    sh("test: a bad number is an error", "test abc -eq 0", "test: abc: not a number\n", 2)
    sh("test: a missing ] is an error", "[ a = a", "[: syntax error: missing ]\n", 2)
    sh("test: an unknown operator is an error", "[ a -foo b ]", "[: -foo: unknown operator\n", 2)
    sh("test ! negates", "[ ! -e /nope ] && echo ok", "ok\n")
    sh("a loop reads a pipe line by line", "seq 1 3 | while read n; do echo n$n; done", "n1\nn2\nn3\n")
    sh("a loop's output goes to a file or a pipe", "for i in 1 2; do echo $i; done > /tmp/o; cat /tmp/o; if true; then echo a; fi | tr a b && echo c", "1\n2\nb\nc\n")
    sh("a loop reads a file", "echo 'a b c' > /tmp/i; while read x y; do echo $y,$x; done < /tmp/i; read z < /nope || echo no", "b c,a\nholysh: cannot open input file '/nope': No such file or directory\nno\n")
    sh("nested loops in a pipeline", "for i in 1 2; do seq 1 $i | while read j; do echo $i$j; done; done | sort -r", "22\n21\n11\n")
    sh("a script longer than 8 KiB runs to its end", "for i in 1 2 3; do seq 1 500 | sed 's/.*/echo line&/' >> /tmp/s.sh; done; source /tmp/s.sh | wc -l", "1500\n")
    rc, out = run("-c", ": " + "x" * 20000 + "\necho end")
    check("a command over 16 KiB is an error, not a crash", rc == 2 and "longer than" in out, (rc, out[:100]))


def filter_tests():
    section("Pipes and filters")
    sh("ls writes to a file", "ls /etc > /tmp/f; grep -c passwd /tmp/f", "1\n")
    sh("ls writes one name per line to a pipe", "ls /etc | grep -c .", "4\n")
    sh("a pipe holds more than 4 KiB", "seq 1 20000 | wc -l", "20000\n")
    sh("sort keeps every line", "seq 1 3000 | sort -n | tail -n 1", "3000\n")
    sh("grep reads the whole file", "seq 1 5000 > /tmp/n; grep -c . /tmp/n", "5000\n")
    sh("tail -n counts from the end", "seq 1 5000 > /tmp/n; tail -n 300 /tmp/n | head -n 1", "4701\n")
    sh("a line of 9000 characters passes the filters", "x=" + "q" * 9000 + "; echo $x | sort | uniq | grep q | sed s/z/y/ | cut -f1 | nl | tail | wc -c", "9008\n")
    sh("grep takes regular expressions", "echo 'cat' > /tmp/g; echo 'cot' >> /tmp/g; echo 'ct' >> /tmp/g; grep '^c.t$' /tmp/g; grep -F 'c.t' /tmp/g; grep -cE 'ca|co' /tmp/g", "cat\ncot\n2\n")
    sh("sed: groups, & and g", "echo abcabc | sed 's/\\(b\\)c/[\\1&]/g'", "a[bbc]a[bbc]\n")
    sh("sed: an empty match ends", "echo abc | sed 's/x*/-/g'", "-a-b-c-\n")
    rc, out = run("-c", "echo a | sed 'y/a/b/'")
    check("sed rejects what it cannot do", rc == 1 and "only s/" in out, (rc, out))
    sh("tr: ranges and escapes", "echo 'a b' | tr 'a-z ' 'A-Z\\n'", "A\nB\n")
    sh("cut -c is refused", "echo abc | cut -c1", "cut: invalid option '-c1'\n", 1)
    sh("an endless input into head ends", "cat /dev/zero | head -c 5 | wc -c", "holysh: write error: the pipe is full (16 MiB)\n5\n")
    sh("diff: one added line is one change", "seq 1 5 > /tmp/a; echo 0 > /tmp/b; seq 1 5 >> /tmp/b; diff /tmp/a /tmp/b", "0a1\n> 0\n", 1)
    sh("seq ends at the largest number", "seq 9223372036854775806 9223372036854775807", "9223372036854775806\n9223372036854775807\n")
    sh("cat of a directory is an error", "cat /etc", "cat: /etc: Is a directory\n", 1)
    rc, out = run("-c", "sleep abc; echo $?; head -n x /etc/passwd; echo $?; kill abc; echo $?; chmod 99 /tmp; echo $?")
    check("wrong numbers are errors", rc == 0 and [l for l in out.split("\n") if l.isdigit()] == ["1"] * 4, out)


def argument_tests():
    section("Arguments and options are used, or refused")
    two = "cd /tmp; echo 'b a' > f; echo 'a:b' > g; "
    sh("tail -n +N starts at line N", "seq 1 20 | tail -n +18; seq 1 3 | tail -n +9", "18\n19\n20\n")
    sh("tail -c N and -c +N count bytes", "echo abcdef | tail -c 3; echo abcdef | tail -c +5", "ef\nef\n")
    sh("tail -n 0 prints nothing", "seq 1 3 | tail -n 0", "")
    sh("head and tail take several files", two + "head -n 1 f g; tail -n 1 f nope g",
       "==> f <==\nb a\n\n==> g <==\na:b\n==> f <==\nb a\ntail: nope: No such file or directory\n\n==> g <==\na:b\n", 1)
    sh("wc takes several files and adds a total", two + "wc -l f g; wc f nope g",
       "1 f\n1 g\n2 total\n     1     2     4 f\nwc: nope: No such file or directory\n     1     1     4 g\n     2     3     8 total\n", 1)
    sh("sort, nl, fold, du and dirname take several files", two + "sort f g; nl f g; fold -w 2 f g; du f g; dirname a/b c",
       "a:b\nb a\n     1\tb a\n     2\ta:b\nb \na\na:\nb\n1\tf\n1\tg\na\n.\n")
    sh("nl does not number an empty line", "seq 1 3 | sed 's/2//' | nl", "     1\t1\n       \n     2\t3\n")
    sh("tr -c, -d and -s", "echo 'aab 12-3' | tr -cd '0-9\\n'; echo aabbcc | tr -s ab; echo aabbcc | tr -ds a c; echo 'a, b' | tr -cs a-z '\\n'",
       "123\nabcc\nbbc\na\nb\n")
    sh("tr: classes and octal escapes", "echo 'Ab 1' | tr '[:lower:]' '[:upper:]'; echo 'a b' | tr ' ' '\\012'; echo 'a1 b2' | tr -d '[:digit:][:space:]'", "AB 1\na\nb\nab")
    sh("tr refuses what it cannot do", "echo a | tr '[:foo:]' b; echo $?; echo a | tr z-a b; echo $?; echo a | tr a '[x*2]'; echo $?; echo a | tr -q a b",
       "tr: invalid character class 'foo'\n1\ntr: the range from character 122 to 97 runs backwards\n1\n"
       "tr: [=c=] and [c*n] are not supported\n1\ntr: invalid option -- 'q'\n", 1)
    sh("cal takes a month and a year", "cal 2 2024", "     February 2024\nSu Mo Tu We Th Fr Sa\n             1  2  3\n 4  5  6  7  8  9 10\n"
       "11 12 13 14 15 16 17\n18 19 20 21 22 23 24\n25 26 27 28 29\n")
    wrong = []
    for year in (1753, 1900, 2000, 2026, 2100, 9999):
        rc, out = run("-c", f"cal {year}")
        months = [m.split("\n") for m in out.rstrip("\n").split("\n\n")]
        for month, lines in enumerate(months, 1):
            weeks = calendar.Calendar(6).monthdayscalendar(year, month)
            rows = [" ".join(f"{d:2}" if d else "  " for d in week).rstrip() for week in weeks]
            title = f"{calendar.month_name[month]} {year}"
            if rc != 0 or len(months) != 12 or lines[0].strip() != title or [r.rstrip() for r in lines[2:]] != rows:
                wrong.append(title)
    check("cal YEAR agrees with Python's calendar", not wrong, wrong)
    sh("cal refuses a month or year that is none", "cal 13 2020; echo $?; cal 1700", "cal: the month must be 1 to 12\n1\ncal: the year must be 1753 to 9999\n", 1)
    before = int(time.time())
    rc, out = run("-c", "date '+%s %Z 100%%'; date -u +%Y-%m-%d; date -d tomorrow")
    lines = out.split("\n")
    days = {time.strftime("%Y-%m-%d", time.gmtime(t)) for t in (before, time.time())}
    check("date +FORMAT", lines[0].endswith(" UTC 100%") and before <= int(lines[0].split()[0]) <= time.time() and lines[1] in days
          and rc == 1 and "not supported" in lines[2], (rc, out))
    sh("env runs a command with variables", "env X=1 USER=q printenv X USER; echo [$X] $USER; env A=b | tail -n 1", "1\nq\n[] terry\nA=b\n")
    rc, out = run("-c", "uname -r; uname -n; uname -m; uname -s; uname -mn")
    release = run("-c", "uname --json")[1].split('"release":"')[1].split('"')[0]
    check("uname -r, -n, -m and -s", out == f"{release}\nholy-unix\nx86_64\nHolyC-Unix\nholy-unix x86_64\n", (out, release))
    sh("history N shows the last N", "true; echo a; history 2", "a\n    2  echo a\n    3  history 2\n")
    sh("du -h", "seq 1 400000 > /tmp/n; du /tmp/n; du -h /tmp/n", "2626\t/tmp/n\n2.6M\t/tmp/n\n")
    sh("arguments without a use are refused", two + "uniq f g; xxd -r f; hexdump f g; df -i; du -z; uname x; env -i ls",
       "uniq: extra argument 'g'\nxxd: invalid option '-r'\nhexdump: extra argument 'g'\ndf: invalid option '-i'\n"
       "du: invalid option '-z'\nuname: extra argument 'x'\nenv: invalid option '-i'\n", 1)
    sh("ls -a shows . and ..", "cd /tmp; touch .h v; ls -a; ls -l -a /home | wc -l", ".\n..\n.h\nv\n4\n")
    rc, out = run("-c", "curl -i http://localhost/ | grep Date")
    check("curl's answer carries today's date", any(d in out for d in {time.strftime("%a, %d %b %Y", time.gmtime(t)) for t in (before, time.time())}), out)
    section("Functions and negation")
    sh("\"$@\" keeps every argument whole", "f() { for a in \"$@\"; do echo \"[$a]\"; done; }; f 'a  b' '*' '' c", "[a  b]\n[*]\n[]\n[c]\n")
    sh("\"$@\" passes arguments on", "f() { echo $#; }; g() { f \"$@\"; f \"${@}\" z; f \"x$@y\"; f \"$*\"; }; g 'a b' c; g", "2\n3\n2\n1\n0\n1\n1\n1\n")
    sh("! negates a command and a pipeline", "! false; echo $?; ! true; echo $?; ! echo x | grep -q y && echo none; ! true || echo b", "0\n1\nnone\nb\n")
    sh("if ! and while !", "if ! grep -q zz /etc/passwd; then echo no; fi; i=0; while ! [ $i -eq 3 ]; do i=$((i+1)); done; echo $i", "no\n3\n")
    sh("! before a loop or an if", "! while false; do true; done; echo $?; ! if true; then false; fi && echo ok", "1\nok\n")
    sh("a long elif keeps its fi", f"if false; then true; elif true; then echo {'w' * 995}; echo end; fi", "w" * 995 + "\nend\n")


def fs_tests():
    section("File system")
    sh("mv onto itself keeps the file", "echo k > /tmp/a; mv /tmp/a /tmp/a; cat /tmp/a", "mv: '/tmp/a' and '/tmp/a' are the same file\nk\n")
    sh("cp onto itself keeps the file", "echo k > /tmp/a; cp /tmp/a /tmp/a; cat /tmp/a", "cp: '/tmp/a' and '/tmp/a' are the same file\nk\n")
    sh("mv and cp into a directory", "echo k > /tmp/a; mkdir /tmp/d; cp /tmp/a /tmp/d; mv /tmp/a /tmp/d/b; ls /tmp/d", "a\nb\n")
    sh("a directory cannot move into itself", "mkdir -p /tmp/d/e; mv /tmp/d /tmp/d/e/f; ls /tmp/d", "mv: cannot move '/tmp/d' to '/tmp/d/e/f': Invalid argument\ne\n")
    sh("mkdir -p, rmdir and rm -r", "mkdir -p /tmp/a/b/c; rmdir /tmp/a/b/c; rmdir /tmp/a; rm -r /tmp/a; ls /tmp", "rmdir: failed to remove '/tmp/a': Directory not empty\n")
    sh("rm of a link keeps its target", "echo t > /tmp/t; ln -s /tmp/t /tmp/l; rm /tmp/l; cat /tmp/t", "t\n")
    sh("a link to itself is an error, not a crash", "ln -s /tmp/l /tmp/l; cat /tmp/l", "cat: /tmp/l: Too many levels of symbolic links\n", 1)
    sh("a relative link starts at its directory", "mkdir /tmp/d; echo r > /tmp/d/f; ln -s f /tmp/d/l; cat /tmp/d/l", "r\n")
    sh("cp -r copies a tree", "mkdir -p /tmp/a/b; echo z > /tmp/a/b/f; cp -r /tmp/a /tmp/c; cat /tmp/c/b/f", "z\n")
    rc, out = run("-c", "stat /etc/passwd")
    check("stat knows a regular file", "regular file" in out, out)
    sh("a deleted file's inode is used again", "i=0; while [ $i -lt 6000 ]; do echo x > /tmp/f; rm /tmp/f; i=$((i+1)); done; echo ok > /tmp/f; cat /tmp/f", "ok\n")
    sh("a name of 255 characters works, 256 is an error", f"touch /tmp/{'n' * 255}; ls /tmp | wc -c; touch /tmp/{'n' * 256}", f"256\ntouch: cannot touch '/tmp/{'n' * 256}': File name too long\n", 1)
    deep = "/tmp" + "/d" * 200
    sh("folders nested 200 deep", f"mkdir -p {deep}; echo deep > {deep}/f; cat {deep}/f; cd {deep}; cat f", "deep\ndeep\n")
    sh("a full disk is an error and space comes back", "cat /dev/zero > /tmp/big; echo $?; echo more > /tmp/m; echo $?; rm /tmp/big; echo ok > /tmp/m; cat /tmp/m",
       "holysh: write error: No space left on device\n1\nholysh: write error: No space left on device\n1\nok\n")
    section("Permissions")
    sh("a user cannot delete a system file", "rm /etc/passwd; grep -c root /etc/passwd", "rm: cannot remove '/etc/passwd': Permission denied\n1\n")
    sh("a user cannot change a system file", "chmod 777 /etc/passwd; echo x > /etc/passwd", "chmod: cannot change '/etc/passwd': Operation not permitted\nholysh: cannot open output file '/etc/passwd': Permission denied\n", 1)
    sh("terry owns the files in the home directory", "echo x >> ~/readme.txt; tail -n 1 ~/readme.txt", "x\n")
    sh("root can", "sudo chmod 777 /etc/passwd; echo x > /etc/passwd; cat /etc/passwd", "x\n")
    sh("mode 000 stops the owner", "echo s > /tmp/s; chmod 0 /tmp/s; cat /tmp/s", "cat: /tmp/s: Permission denied\n", 1)
    sh("another user's file in /tmp stays", "sudo touch /tmp/r; rm /tmp/r", "rm: cannot remove '/tmp/r': Operation not permitted\n", 1)
    sh("curl -o and hpm obey permissions", "curl -o /etc/x http://a/; hpm install ../../etc/y; ls /etc | grep -c -E '^(x|y)'", "curl: cannot write '/etc/x': Permission denied\nhpm: there is no package '../../etc/y' (see hpm list)\n0\n", 1)


def image_tests():
    section("tar and RedSea images")
    sh("tar keeps folders and long names", f"mkdir -p /tmp/a/{'p' * 90}/b; echo t > /tmp/a/{'p' * 90}/b/{'f' * 60}; cd /tmp; tar -cf t.tar a > /dev/null; mkdir o; tar -xf t.tar o > /dev/null; cat o/a/{'p' * 90}/b/{'f' * 60}", "t\n")
    rc, out = run("-c", "seq 1 1000 > /tmp/n; cd /tmp; tar -cf t.tar n > /dev/null; head -c 1500 t.tar > cut.tar; tar -xf cut.tar /tmp/o")
    check("a cut tar archive is an error", rc == 1 and "not a whole tar" in out, (rc, out))
    rc, out = run("-c", "mkdir /tmp/o; ln -s /home/terry /tmp/o/l; mkdir /tmp/l; echo evil > /tmp/l/readme.txt; cd /tmp; tar -cf t.tar l/readme.txt; tar -xf t.tar /tmp/o; grep -c evil /home/terry/readme.txt")
    check("tar does not write through a link", "skipped 1" in out and out.endswith("0\n"), out)
    sh("a RedSea image keeps a file of 12 KiB", "sudo chmod 666 /boot/redsea.img; seq 1 2500 > /tmp/n; redsea put /boot/redsea.img /tmp/n > /dev/null; redsea cat /boot/redsea.img n | diff - /tmp/n && echo same", "same\n")
    rc, out = run("-c", "head -c 700 /boot/redsea.img > /tmp/r; redsea fsck /tmp/r; redsea ls /tmp/r; redsea cat /tmp/r X")
    check("a cut RedSea image is an error", rc == 1, (rc, out))


def process_tests():
    section("Tasks and jobs")
    sh("fg of a finished job does not hang", "false & fg; echo $?", "[1] 2\nfalse\n1\n")
    sh("200 jobs do not fill the task table", "i=0; while [ $i -lt 200 ]; do true & i=$((i+1)); done > /dev/null; jobs | wc -l", "16\n")
    rc, out = run("-c", "ping " + "h" * 3000 + "; god 99999999999")
    check("a long host name does not overflow", rc == 1 and "from 1 to 100000" in out, (rc, out[-300:]))
    rc, out = run("-c", "sudo kill -9 0; kill -99 1; kill -TERM 77")
    check("kill checks its arguments", rc == 1 and "invalid signal" in out and "No such process" in out, (rc, out))
    sh("runaway recursion with long arguments is stopped", "f() { f " + "a" * 900 + "; }; f; echo ok", "holysh: f: maximum function nesting (64) exceeded\nok\n")


def holyc_tests():
    section("HolyC interpreter")
    hc("a loop of 5000 passes is complete", 'I64 s=0; for (I64 i=0;i<5000;i++) { s+=1; }; "%d\\n", s;', "5000\n")
    hc("blocks over several lines", 'I64 a = 3;\nif (a == 3)\n{\n  "yes\\n";\n}\nelse\n{\n  "no\\n";\n}\n', "yes\n")
    hc("&= |= ^= <<= >>=", 'I64 a = 12; a &= 10; a |= 1; a ^= 3; a <<= 4; a >>= 1; "%d\\n", a;', "80\n")
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "p.HC")
        open(src, "w").write('I32 main() { I64 a = 5000000000; U8 b = 7; "%d %5d|%x %s %d%%\\n", a, a * 2, a, "s,(", b; return 0; }')
        tool = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools", "holyc")
        p = subprocess.run([tool, "--run", src], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=tmp)
        check("compiled HolyC prints 64-bit numbers with %d", b"5000000000 10000000000|12a05f200 s,( 7%\n" in p.stdout, p.stdout)
    hc("nested blocks", 'I64 n=0; for (I64 i=0;i<3;i++) { for (I64 j=0;j<3;j++) { if (i==j) { n+=1; } else { n+=10; } } } "%d\\n", n;', "63\n")
    hc("the smallest number divided by -1 wraps", 'I64 a = 1 << 63; a /= -1; "%d\\n", a;', "-9223372036854775808\n")
    rc, out = run("-e", "#define A A+A\nI64 x = A;")
    check("a macro that contains itself ends", rc == 1, (rc, out[:200]))
    rc, out = run("-e", "I64 x = 3 +* 4;")
    check("a syntax error gives status 1", rc == 1 and "syntax error" in out, (rc, out))
    rc, out = run("-e", "while (1) { }")
    check("an endless loop is stopped", rc == 1 and "stopped" in out, (rc, out))
    rc, out = run("/no/such.HC")
    check("a missing script gives status 1", rc == 1, (rc, out))
    rc, out = run("--nonsense")
    check("an unknown option gives status 2", rc == 2, (rc, out))
    sh("a HolyC program writes to a file", "echo '\"hi\\n\";' > /tmp/h.HC; holyc /tmp/h.HC > /tmp/o; cat /tmp/o", "hi\n")


def disk_tests():
    section("Disk image (--disk)")
    with tempfile.TemporaryDirectory() as tmp:
        img = os.path.join(tmp, "disk.img")

        def disk(cmd):
            return run("--disk", img, "-c", cmd)

        disk("mkdir -p docs/deep; echo kept > docs/deep/f; chmod 600 docs/deep/f; ln -s docs/deep/f link; rm hello.HC")
        rc, out = disk("cat link; stat docs/deep/f | grep -c 0600; ls | grep -c hello")
        check("files, modes, links and deletions survive a restart", out == "kept\n1\n0\n", (rc, out))
        rc, out = disk("echo before > b; sync")
        check("sync writes the image", "[OK]" in out and disk("cat b")[1] == "before\n", out)
        t = Terminal("--disk", img)
        t.wait("terry@holy-unix")
        t.send("echo from the first session\r")
        t.wait("terry@holy-unix")
        t.send("exit\r")
        t.wait("Shutdown Completed")
        t.close()
        check("the command history survives a restart", "echo from the first session" in disk("cat ~/.holysh_history")[1])
        good = open(img, "rb").read() if os.path.exists(img) else b""
        bad_ok = len(good) > 100
        for damage in (good[:len(good) // 2], good[:10], b"", good + b"x", good[:200] + b"\xff" + good[201:], b"\0" * 500):
            open(img, "wb").write(damage)
            rc, out = disk("echo x > /tmp/y")
            bad_ok = bad_ok and rc == 1 and "disk image" in out and open(img, "rb").read() == damage
        check("a damaged image is refused and left as it is", bad_ok, (rc, out))
        # a record with a valid checksum but a path that climbs out or lies about its length
        def fnv(b):
            h = 0xcbf29ce484222325
            for c in b:
                h = ((h ^ c) * 0x100000001b3) & (2 ** 64 - 1)
            return h

        lies_ok = bool(good)
        for path, dlen in ((b"/../x", 0), (b"/a//b", 0), (b"relative", 0), (b"/f", 2 ** 63), (b"/f", 99), (b"/no/parent", 0)):
            rec = struct.pack("<BIIIQIQ", 1, 0o644, 0, 0, 0, len(path), dlen) + path
            open(img, "wb").write(b"HNXDISK1" + struct.pack("<QQ", len(rec), fnv(rec)) + rec)
            rc, out = disk("true")
            lies_ok = lies_ok and rc == 1
        check("records with impossible paths or lengths are refused", lies_ok, (rc, out))


def terminal_tests():
    section("Terminal")
    t = Terminal()
    try:
        check("the session starts as terry", t.wait("terry@holy-unix"), t.seen[-200:])
        t.send("sleep 30\r")
        time.sleep(0.7)
        t.send("\x03")
        check("Ctrl+C stops a command", t.wait("terry@holy-unix", 5), t.seen[-200:])
        t.send("echo st=$?\r")
        check("a stopped command has status 130", t.wait("st=130"), t.seen[-200:])
        t.send("while true; do true; done\r")
        time.sleep(0.3)
        t.send("\x03")
        t.send("echo al''ive\r")
        check("Ctrl+C stops a loop", t.wait("alive", 5), t.seen[-200:])
        t.send("echo o''ne\r")
        t.wait("one")
        t.send("!!\r")
        check("!! runs the last command once", t.wait("one\r\n") and t.wait("terry@holy-unix"), t.seen[-200:])
        t.send("echo " + "z" * 1500 + " | wc -c\r")
        check("a line of 1500 characters is not cut", t.wait("1501"), t.seen[-200:])
        t.send("crontab -a 1 'echo ti''ck'\r")
        time.sleep(1.2)
        t.send("\rtrue\r")
        check("a due cron job runs at the prompt", t.wait("tick"), t.seen[-200:])
        t.send("exit\r")
        check("exit ends the session", t.wait("Shutdown Completed"), t.seen[-200:])
    finally:
        t.close()


for group in (shell_tests, filter_tests, argument_tests, fs_tests, image_tests, process_tests, holyc_tests, disk_tests, terminal_tests):
    group()
print(f"\nRegression tests: {passed} Passed, {failed} Failed")
sys.exit(1 if failed else 0)
