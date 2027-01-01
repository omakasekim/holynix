/*
 * Linux / POSIX Kernel Compliance Test Suite (test_linux_kernel.c)
 * Test-Driven Development (TDD) harness to verify identical functionalities
 * between HolyC-Unix and a standard Linux Kernel / OS.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <stdbool.h>
#include <unistd.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <errno.h>

#define COLOR_RESET   "\033[0m"
#define COLOR_GREEN   "\033[92m"
#define COLOR_RED     "\033[91m"
#define COLOR_YELLOW  "\033[93m"
#define COLOR_CYAN    "\033[96m"

static int g_tests_run = 0;
static int g_tests_passed = 0;
static int g_tests_failed = 0;

#define ASSERT_TRUE(cond, msg) do { \
    g_tests_run++; \
    if (cond) { \
        printf("  [PASS] %s\n", msg); \
        g_tests_passed++; \
    } else { \
        printf("  " COLOR_RED "[FAIL] %s (Line %d)" COLOR_RESET "\n", msg, __LINE__); \
        g_tests_failed++; \
    } \
} while (0)

#define ASSERT_STR_CONTAINS(haystack, needle, msg) do { \
    g_tests_run++; \
    if (strstr((haystack), (needle)) != NULL) { \
        printf("  [PASS] %s\n", msg); \
        g_tests_passed++; \
    } else { \
        printf("  " COLOR_RED "[FAIL] %s: '%s' not found in output (Line %d)" COLOR_RESET "\n", msg, needle, __LINE__); \
        g_tests_failed++; \
    } \
} while (0)

#define ASSERT_STR_NOT_CONTAINS(haystack, needle, msg) do { \
    g_tests_run++; \
    if (strstr((haystack), (needle)) == NULL) { \
        printf("  [PASS] %s\n", msg); \
        g_tests_passed++; \
    } else { \
        printf("  " COLOR_RED "[FAIL] %s: '%s' unexpectedly found in output (Line %d)" COLOR_RESET "\n", msg, needle, __LINE__); \
        g_tests_failed++; \
    } \
} while (0)

/* Helper: Execute a command in holy_unix and capture stdout & exit code */
static int exec_holy_unix(const char *cmd, char *out_buf, size_t buf_size) {
    static char escaped[16384];
    size_t ei = 0;
    for (size_t i = 0; cmd[i] && ei + 5 < sizeof(escaped); ++i) {
        if (cmd[i] == '\'') {
            escaped[ei++] = '\'';
            escaped[ei++] = '\\';
            escaped[ei++] = '\'';
            escaped[ei++] = '\'';
        } else {
            escaped[ei++] = cmd[i];
        }
    }
    escaped[ei] = '\0';

    static char full_cmd[16384 + 64];
    snprintf(full_cmd, sizeof(full_cmd), "./bin/holy_unix -c '%s' 2>&1", escaped);

    FILE *fp = popen(full_cmd, "r");
    if (!fp) {
        if (out_buf && buf_size > 0) out_buf[0] = '\0';
        return -1;
    }

    size_t total = 0;
    if (out_buf && buf_size > 0) {
        while (total + 1 < buf_size) {
            size_t n = fread(out_buf + total, 1, buf_size - 1 - total, fp);
            if (n == 0) break;
            total += n;
        }
        out_buf[total] = '\0';
    } else {
        char dump[256];
        while (fread(dump, 1, sizeof(dump), fp) > 0);
    }

    int status = pclose(fp);
    if (WIFEXITED(status)) {
        return WEXITSTATUS(status);
    }
    return -1;
}

/* =========================================================================
 * 1. Linux Standard /proc Filesystem Tests
 * ========================================================================= */
static void test_linux_procfs(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 1] Linux /proc Filesystem Compliance ===" COLOR_RESET "\n");
    char out[4096];

    /* 1.1 /proc/uptime format: "<seconds>.<centisecs> <idle_seconds>.<centisecs>" */
    exec_holy_unix("cat /proc/uptime", out, sizeof(out));
    ASSERT_TRUE(out[0] != '\0', "/proc/uptime is readable and not empty");
    double up_sec = -1, idle_sec = -1;
    int parsed = sscanf(out, "%lf %lf", &up_sec, &idle_sec);
    ASSERT_TRUE(parsed >= 1 && up_sec >= 0.0, "/proc/uptime matches Linux 2-value format (<uptime> <idle>)");

    /* 1.2 /proc/version contains kernel name, version, architecture, compiler */
    exec_holy_unix("cat /proc/version", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "version", "/proc/version contains 'version' keyword");
    ASSERT_STR_CONTAINS(out, "HolyC", "/proc/version identifies HolyC engine");

    /* 1.3 /proc/meminfo contains Linux-style MemTotal, MemFree, MemAvailable in kB */
    exec_holy_unix("cat /proc/meminfo", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "MemTotal:", "/proc/meminfo has 'MemTotal:'");
    ASSERT_STR_CONTAINS(out, "MemFree:", "/proc/meminfo has 'MemFree:'");
    ASSERT_STR_CONTAINS(out, "kB", "/proc/meminfo specifies values in 'kB'");

    /* 1.4 /proc/cpuinfo contains processor, vendor_id, model name, flags */
    exec_holy_unix("cat /proc/cpuinfo", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "processor", "/proc/cpuinfo contains 'processor'");
    ASSERT_STR_CONTAINS(out, "model name", "/proc/cpuinfo contains 'model name'");
    ASSERT_STR_CONTAINS(out, "flags", "/proc/cpuinfo contains 'flags'");

    /* 1.5 /proc/loadavg standard Linux load average format: "0.00 0.00 0.00 1/64 <pid>" */
    exec_holy_unix("cat /proc/loadavg", out, sizeof(out));
    ASSERT_TRUE(out[0] != '\0', "/proc/loadavg is accessible");
    double l1 = -1, l5 = -1, l15 = -1;
    int lparsed = sscanf(out, "%lf %lf %lf", &l1, &l5, &l15);
    ASSERT_TRUE(lparsed >= 3, "/proc/loadavg returns standard 3 load average floats");
}

/* =========================================================================
 * 2. Linux Special Device Nodes (/dev) Tests
 * ========================================================================= */
static void test_linux_dev_nodes(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 2] Linux /dev Device Nodes Compliance ===" COLOR_RESET "\n");
    char out[4096];

    /* 2.1 /dev/null: reads return EOF immediately (0 bytes) */
    exec_holy_unix("cat /dev/null; echo EOF_REACHED", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "EOF_REACHED", "/dev/null read returns EOF (0 bytes) without blocking");

    /* 2.2 /dev/null: writes succeed and discard all data */
    exec_holy_unix("echo Discarded_text_to_null > /dev/null; cat /dev/null", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "Discarded_text", "/dev/null writes are cleanly discarded");

    /* 2.3 /dev/zero: reading provides zeroes (wc should show byte count) */
    exec_holy_unix("head -c 16 /dev/zero | wc -c", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "16", "/dev/zero streams zero bytes for specified length");

    /* 2.4 /dev/urandom / /dev/random produces non-zero entropy */
    exec_holy_unix("head -c 16 /dev/random | wc -c", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "16", "/dev/random yields requested entropy byte count");
}

/* =========================================================================
 * 3. Linux VFS File Semantics: Open, Seek, Trunc, Append, Unlink
 * ========================================================================= */
static void test_linux_vfs_semantics(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 3] Linux VFS File Semantics Compliance ===" COLOR_RESET "\n");
    char out[4096];

    /* 3.1 Overwrite redirection '>' truncates existing file */
    exec_holy_unix("echo LongInitialContent1234567890 > /tmp/trunc.txt; echo Short > /tmp/trunc.txt; cat /tmp/trunc.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Short", "File overwritten with new content");
    ASSERT_STR_NOT_CONTAINS(out, "LongInitial", "O_TRUNC removes old file bytes");

    /* 3.2 Append redirection '>>' preserves earlier content */
    exec_holy_unix("echo Line1 > /tmp/app.txt; echo Line2 >> /tmp/app.txt; cat /tmp/app.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Line1", "O_APPEND preserves line 1");
    ASSERT_STR_CONTAINS(out, "Line2", "O_APPEND adds line 2");

    /* 3.3 Path resolution: relative paths with . and .. */
    exec_holy_unix("cd /home/terry; cd ..; pwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/home", "'..' moves to parent directory");

    exec_holy_unix("cd /home/terry; cd .; pwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/home/terry", "'.' preserves current directory");

    /* 3.4 Removing files with rm / unlink */
    exec_holy_unix("touch /tmp/delme.txt; rm /tmp/delme.txt; cat /tmp/delme.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "No such file", "Unlinked file is no longer accessible");

    /* 3.5 Nested directory creation: mkdir /tmp/sub; mkdir /tmp/sub/deep */
    exec_holy_unix("mkdir /tmp/sub; mkdir /tmp/sub/deep; touch /tmp/sub/deep/file.txt; ls /tmp/sub/deep", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "file.txt", "Nested directory creation and file creation works");
}

/* =========================================================================
 * 4. Linux IPC Pipeline & Exit Code Compliance
 * ========================================================================= */
static void test_linux_pipeline_and_signals(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 4] Linux IPC Pipelines & Exit Codes ===" COLOR_RESET "\n");
    char out[4096];

    /* 4.1 Multi-stage pipeline: cat | grep | wc */
    exec_holy_unix("cat /etc/passwd | grep terry | wc -l", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "1", "Multi-stage pipeline (cat | grep | wc -l) outputs correct line count");

    /* 4.2 true and false exit codes */
    exec_holy_unix("true; echo $?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "0", "'true' returns exit code 0");

    exec_holy_unix("false; echo $?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "1", "'false' returns exit code 1");

    /* 4.3 Command not found exit code is 127 in standard Linux */
    exec_holy_unix("nonexistent_command_xyz; echo $?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "127", "Unrecognized command returns Linux exit code 127");

    /* 4.4 Process kill and signals */
    exec_holy_unix("ps", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "PID", "'ps' outputs process table header");
    ASSERT_STR_CONTAINS(out, "init", "PID 1 ('init') is present in process table");

    /* 4.5 kill signal delivery */
    exec_holy_unix("kill -9 9999", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "No such process", "Killing nonexistent process returns ESRCH / error");
}

/* =========================================================================
 * 5. Linux Standard Shell Builtins (head, grep, wc, cd, etc.)
 * ========================================================================= */
static void test_linux_shell_builtins(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 5] Linux Shell Built-in Utilities ===" COLOR_RESET "\n");
    char out[4096];

    /* 5.1 head -n <lines> */
    exec_holy_unix("cat /etc/passwd | head -n 2 | wc -l", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "2", "head -n 2 outputs exactly 2 lines");

    /* 5.2 wc -w, -l, -c options */
    exec_holy_unix("echo One Two Three > /tmp/wc_test.txt; wc -w /tmp/wc_test.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "3", "wc -w counts words accurately");

    exec_holy_unix("echo Line1 > /tmp/wc_test2.txt; echo Line2 >> /tmp/wc_test2.txt; wc -l /tmp/wc_test2.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "2", "wc -l counts lines accurately");

    /* 5.3 cd without arguments goes to $HOME (/home/terry) */
    exec_holy_unix("cd /tmp; cd; pwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/home/terry", "cd with no arguments defaults to $HOME");

    /* 5.4 cd - returns to previous directory ($OLDPWD) */
    exec_holy_unix("cd /etc; cd /tmp; cd -; pwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/etc", "cd - navigates to previous directory ($OLDPWD)");

    /* 5.5 grep options: -i (ignore case), -v (invert), -c (count) */
    exec_holy_unix("grep -i TERRY /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "terry", "grep -i performs case-insensitive match");

    exec_holy_unix("grep -c -v root /etc/passwd", out, sizeof(out));
    ASSERT_TRUE(atoi(out) >= 1, "grep -c -v counts non-matching lines");
}

/* =========================================================================
 * 6. Linux Advanced Core Utilities (tail, stat, chmod, chown, date, find, etc.)
 * ========================================================================= */
static void test_linux_advanced_utilities(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 6] Linux Advanced Core Utilities ===" COLOR_RESET "\n");
    char out[4096];

    /* 6.1 tail -n <lines> */
    exec_holy_unix("cat /etc/passwd | tail -n 2 | wc -l", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "2", "tail -n 2 outputs exactly 2 lines");

    /* 6.2 stat detailed inode metadata */
    exec_holy_unix("stat /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Size:", "stat displays file size");
    ASSERT_STR_CONTAINS(out, "Inode:", "stat displays inode number");
    ASSERT_STR_CONTAINS(out, "Access:", "stat displays file permissions");

    /* 6.3 chmod octal permissions */
    exec_holy_unix("sudo chmod 755 /etc/passwd; stat /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "0755", "chmod 755 updates permission bits to 0755");

    /* 6.4 chown uid:gid ownership */
    exec_holy_unix("sudo chown 1000:1000 /etc/passwd; stat /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "1000", "chown updates UID and GID");

    /* 6.5 date formatted timestamp */
    exec_holy_unix("date", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "UTC", "date displays UTC time string");

    /* 6.6 find recursive directory search */
    exec_holy_unix("find /etc -name passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/etc/passwd", "find locates file in directory hierarchy");

    /* 6.7 sort alphabetical and numeric */
    exec_holy_unix("echo banana > /tmp/sort.txt; echo apple >> /tmp/sort.txt; echo cherry >> /tmp/sort.txt; sort /tmp/sort.txt | head -n 1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "apple", "sort orders lines alphabetically");

    exec_holy_unix("echo 10 > /tmp/nums.txt; echo 2 >> /tmp/nums.txt; echo 5 >> /tmp/nums.txt; sort -n /tmp/nums.txt | head -n 1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "2", "sort -n orders lines numerically");

    /* 6.8 uniq duplicate filtering and counting */
    exec_holy_unix("echo a > /tmp/uniq.txt; echo a >> /tmp/uniq.txt; echo b >> /tmp/uniq.txt; uniq -c /tmp/uniq.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "2 a", "uniq -c reports duplicate line counts");

    /* 6.9 tee split stream */
    exec_holy_unix("echo TeeMessage | tee /tmp/tee_copy.txt; cat /tmp/tee_copy.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TeeMessage", "tee writes to file and stdout simultaneously");

    /* 6.10 seq number generator */
    exec_holy_unix("seq 1 3", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "1\n2\n3", "seq generates sequence of numbers");

    /* 6.11 ln -s and readlink */
    exec_holy_unix("ln -s /etc/motd /tmp/symlink_test; readlink /tmp/symlink_test", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/etc/motd", "readlink prints target of symbolic link");

    /* 6.12 df and du */
    exec_holy_unix("df", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "holyfs", "df reports VFS filesystem disk statistics");

    exec_holy_unix("du /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/etc/passwd", "du reports file disk space usage");

    /* 6.13 diff line-by-line file comparison */
    exec_holy_unix("echo lineA > /tmp/d1.txt; echo lineB > /tmp/d2.txt; diff /tmp/d1.txt /tmp/d2.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "< lineA", "diff reports removed line from first file");
    ASSERT_STR_CONTAINS(out, "> lineB", "diff reports added line from second file");

    exec_holy_unix("echo lineA > /tmp/d1.txt; diff /tmp/d1.txt /tmp/d1.txt; echo identical_$?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "identical_0", "diff on identical files exits with code 0");
}

/* =========================================================================
 * 7. Linux Shell Scripting, Logical Operators & TempleOS Features
 * ========================================================================= */
static void test_linux_scripting_and_templeos(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 7] Shell Scripting, Logical Operators & TempleOS ===" COLOR_RESET "\n");
    char out[4096];

    /* 7.1 Environment Variables export & $VAR expansion */
    exec_holy_unix("export GREETING=HolyWorld; echo $GREETING", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyWorld", "export sets variable and echo $VAR expands it");

    exec_holy_unix("env", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "USER=terry", "env displays exported environment variables");

    /* 7.2 Input Redirection (<) */
    exec_holy_unix("wc -l < /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "3", "input redirection (<) feeds file to command");

    /* 7.3 Logical AND (&&) */
    exec_holy_unix("true && echo AND_PASSED", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "AND_PASSED", "true && cmd executes right side");

    exec_holy_unix("false && echo AND_FAILED", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "AND_FAILED", "false && cmd short-circuits and skips");

    /* 7.4 Logical OR (||) */
    exec_holy_unix("false || echo OR_PASSED", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "OR_PASSED", "false || cmd executes fallback");

    exec_holy_unix("true || echo OR_FAILED", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "OR_FAILED", "true || cmd skips fallback");

    /* 7.5 TempleOS PC Speaker beep */
    exec_holy_unix("beep 800 100", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "800 Hz", "beep executes PC speaker tone simulation");

    /* 7.6 TempleOS Divine GodSong */
    exec_holy_unix("godsong", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TempleOS Divine GodSong", "godsong generates divine melody & lyrics");

    /* 7.7 TempleOS 3D Donut / Cube */
    exec_holy_unix("donut", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "3D Divine Cube", "donut renders 3D ASCII wireframe");
}

/* =========================================================================
 * 8. Advanced TempleOS & Linux Subsystems
 * ========================================================================= */
static void test_linux_advanced_subsystems(void) {
    printf(COLOR_CYAN "\n=== [TDD Suite 8] Advanced TempleOS & Linux Subsystems ===" COLOR_RESET "\n");
    char out[4096];

    /* 8.1 Shell Aliases (alias, unalias) */
    exec_holy_unix("alias", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "alias ll='ls -l'", "alias command lists default aliases");

    exec_holy_unix("alias mycustom='echo CustomSuccess'; mycustom", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "CustomSuccess", "custom alias definition and expansion works");

    exec_holy_unix("alias tempal=echo; unalias tempal; tempal", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "command not found: tempal", "unalias removes defined alias");

    /* 8.2 Command History & Recall */
    exec_holy_unix("uname -a; history", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "uname -a", "history records and lists past commands");

    exec_holy_unix("whoami; !!", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "terry", "!! history expansion re-executes previous command");

    /* 8.3 Background Job Control (&, jobs) */
    exec_holy_unix("sleep 1 & jobs", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "[1]", "background operator & spawns job and jobs reports it");

    /* 8.4 Kernel Sysctl Tunables & /proc/sys */
    exec_holy_unix("sysctl -a", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "kernel.osname = HolyNix", "sysctl -a reports kernel parameter tunables");

    exec_holy_unix("cat /proc/sys/kernel/hostname", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "holy-unix", "/proc/sys/kernel/hostname returns tunable value");

    /* 8.5 POSIX USTAR Tar Archiver */
    exec_holy_unix("tar -cf /tmp/test_arc.tar /etc/passwd; tar -tf /tmp/test_arc.tar", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "etc/passwd", "tar -cf creates archive and tar -tf lists entries");

    exec_holy_unix("tar -cf /tmp/test_arc2.tar /etc/passwd; tar -xf /tmp/test_arc2.tar /tmp/extract_dest; cat /tmp/extract_dest/etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Terry A. Davis", "tar -xf extracts file and preserves content");

    /* tar must not write outside the destination directory (path traversal) */
    exec_holy_unix("mkdir /tmp/ts; mkdir /tmp/ts/t; echo PWNED > /tmp/ts/x; cd /tmp/ts/t; tar -cf /tmp/trav.tar ../x; tar -tf /tmp/trav.tar", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "terry ../x", "tar -cf strips leading ../ from member names");
    exec_holy_unix("mkdir /tmp/ts; mkdir /tmp/ts/t; echo PWNED > /tmp/ts/x; cd /tmp/ts/t; tar -cf /tmp/trav.tar ../x; mkdir /tmp/td; mkdir /tmp/td/e; tar -xf /tmp/trav.tar /tmp/td/e; cat /tmp/td/x; cat /tmp/td/e/x", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "cat: /tmp/td/x: No such file", "tar -xf never writes above the destination directory");
    ASSERT_STR_CONTAINS(out, "PWNED", "tar -xf puts a stripped ../ member inside the destination");
    exec_holy_unix("cd /home/terry; tar -cf /tmp/abs.tar ../../etc/motd; tar -tf /tmp/abs.tar", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, " etc/motd", "tar -cf stores ../../etc/motd as etc/motd");
    exec_holy_unix("echo not-a-tar-archive-at-all > /tmp/junk.tar; tar -tf /tmp/junk.tar; echo rc=$?; tar -xf /tmp/junk.tar /tmp/jx; echo rc=$?", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "rc=0", "tar rejects a truncated header block");
    exec_holy_unix("i=0; s=; while [ $i -lt 40 ]; do s=${s}0123456789ABCDEF; i=$((i+1)); done; echo $s > /tmp/junk.tar; tar -tf /tmp/junk.tar; echo rc=$?; tar -xf /tmp/junk.tar /tmp/jx; echo rc=$?; ls /tmp/jx", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "rc=0", "tar rejects a file that is not a tar archive (bad header checksum)");

    /* 8.6 Simulated Network & Ping */
    exec_holy_unix("ping -c 2 localhost", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "64 bytes from 127.0.0.1", "ping outputs ICMP echo replies");
    ASSERT_STR_CONTAINS(out, "0.0% packet loss", "ping calculates 0.0% packet loss");

    exec_holy_unix("netstat", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "eth0", "netstat reports active interfaces and sockets");

    /* 8.7 Cron Scheduled Tasks */
    exec_holy_unix("crontab -l", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyNix kernel health check", "crontab -l displays active scheduled jobs");

    /* 8.8 TempleOS DolDoc Markup Renderer */
    exec_holy_unix("doldoc /home/terry/welcome.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Welcome to TempleOS DolDoc", "doldoc renders formatted DolDoc documents");

    /* 8.9 KJV Bible Concordance & Oracle */
    exec_holy_unix("bible Genesis 1:1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "In the beginning God created", "bible looks up scripture chapter and verse");

    exec_holy_unix("bible search light", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Let there be light", "bible search finds matching scripture passages");

    exec_holy_unix("godpassage", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Divine Scripture Oracle", "godpassage returns randomized divine passage");

    /* 8.10 TempleOS God Doodle */
    exec_holy_unix("goddoodle", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "DIVINE TEMPLEOS GOD DOODLE CANVAS", "goddoodle generates 16-color ASCII art");

    /* 8.11 RedSea 64-bit Filesystem Driver */
    exec_holy_unix("redsea inspect /boot/redsea.img", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "VALID REDSEA VOLUME", "redsea inspect validates 64-bit RedSea volume");

    exec_holy_unix("redsea ls /boot/redsea.img", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "KERNEL.BIN", "redsea ls lists directory entries in RedSea image");

    /* 8.12 Ring-0 Memory Peeker & Disassembler */
    exec_holy_unix("memdump 0x1000 16", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "0x0000000000001000", "memdump displays hex and ASCII memory bytes");

    exec_holy_unix("disasm 0x401000 2", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "push    rbp", "disasm decodes x86-64 machine instructions");

    /* 8.13 Holy Package Manager (HPM) */
    exec_holy_unix("hpm list", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Holy Package Manager", "hpm list displays holy package repository");

    exec_holy_unix("hpm install castle", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Successfully installed castle", "hpm install compiles and installs holy package");
}

/*
 * [TDD Suite 9] POSIX Manual System & HTTP Network Client (curl / man)
 */
static void test_posix_manual_and_network_client(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 9] POSIX Manual System & HTTP Network Client ===\n" COLOR_RESET);

    /* 9.1 man pages */
    exec_holy_unix("man ls", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "list directory contents", "man ls displays command description");
    ASSERT_STR_CONTAINS(out, "SYNOPSIS", "man ls displays standard SYNOPSIS section");

    exec_holy_unix("man cat", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "concatenate files", "man cat displays cat manual page");

    /* 9.2 apropos and whatis */
    exec_holy_unix("apropos raycast", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "castle", "apropos raycast locates matching castle utility");

    exec_holy_unix("whatis curl", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "transfer a URL via HTTP", "whatis curl prints one-line summary");

    /* 9.3 HTTP Network Client (curl) */
    exec_holy_unix("curl -i http://localhost/", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HTTP/1.1 200 OK", "curl -i outputs HTTP status line");
    ASSERT_STR_CONTAINS(out, "Server: HolyNix-HTTP/1.0", "curl -i outputs server identification header");

    exec_holy_unix("curl http://god.oracle/verse", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "God Oracle Response:", "curl retrieves payload from divine endpoint");

    /* 9.4 Terminal Line Discipline (stty) */
    exec_holy_unix("stty size", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "24 80", "stty size reports terminal rows and columns");

    exec_holy_unix("stty", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "38400 baud", "stty reports terminal baud rate and flags");
}

/*
 * [TDD Suite 10] Multi-User Security, Scripting Loops & TempleOS Classic Games
 */
static void test_posix_security_and_templeos_games(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 10] Multi-User Security, Scripting Loops & TempleOS Games ===\n" COLOR_RESET);

    /* 10.1 Multi-User Identity and Privileges (id, groups, su, sudo) */
    exec_holy_unix("id", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "uid=1000(terry)", "id reports terry as default UID 1000");

    exec_holy_unix("groups", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "terry", "groups lists groups for current user");

    exec_holy_unix("su root; whoami", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "root", "su root switches active user context to root");

    exec_holy_unix("sudo whoami", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "root", "sudo temporarily escalates execution privileges to root");

    /* 10.2 Conditional Expression Evaluation (test / [ ]) */
    exec_holy_unix("test -f /etc/motd && echo TEST_FILE_OK", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TEST_FILE_OK", "test -f verifies regular file existence");

    exec_holy_unix("[ -d /home/terry ] && echo TEST_DIR_OK", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TEST_DIR_OK", "[ -d evaluates directory presence");

    /* 10.3 Shell Scripting Control Flow (for / in / do / done, if / then / else) */
    exec_holy_unix("for i in 1 2; do echo loop_$i; done", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "loop_1", "for loop executes body for first iteration");
    ASSERT_STR_CONTAINS(out, "loop_2", "for loop executes body for second iteration");

    exec_holy_unix("if [ -f /etc/motd ]; then echo COND_TRUE; else echo COND_FALSE; fi", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "COND_TRUE", "if/then conditional branch evaluates and executes");

    /* 10.4 TempleOS Classic Games & Window Manager */
    exec_holy_unix("castle -m", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "CASTLE FRANKENSTEIN: 2D OVERHEAD MAZE MAP", "castle -m renders 2D overhead maze map");

    exec_holy_unix("afteregypt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "AFTER EGYPT: THE BURNING BUSH & SINAI", "afteregypt renders Moses quest and burning bush");

    exec_holy_unix("flappy", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "FLAPPY BIRD: TEMPLEOS EDITION", "flappy renders terminal obstacle simulation");

    exec_holy_unix("wintile", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "PANE 1: HolyC Shell & Editor", "wintile displays left editor pane");
    ASSERT_STR_CONTAINS(out, "PANE 2: Divine Oracle & System Top", "wintile displays right divine system pane");
}

/*
 * [TDD Suite 11] Linux Core Text Streaming Pipelines (cut, tr, sed, paste, fold, basename, dirname)
 */
static void test_linux_text_streaming_pipelines(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 11] Linux Core Text Streaming Pipelines ===\n" COLOR_RESET);

    /* 11.1 cut delimiter extraction */
    exec_holy_unix("cut -d: -f1 /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "root", "cut -d: -f1 extracts root user");
    ASSERT_STR_CONTAINS(out, "terry", "cut -d: -f1 extracts terry user");

    exec_holy_unix("cut -d: -f3 /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "1000", "cut -d: -f3 extracts numeric UID 1000");

    /* 11.2 tr translation and deletion */
    exec_holy_unix("echo 'holynix operating system' | tr a-z A-Z", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HOLYNIX OPERATING SYSTEM", "tr a-z A-Z translates lowercase to uppercase");

    exec_holy_unix("echo '12345' | tr 0-9 A-J", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "BCDEF", "tr 0-9 A-J translates numeric range to letters");

    exec_holy_unix("echo 'hello divine world' | tr -d 'ei'", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "hllo dvn world", "tr -d deletes specified character set");

    /* 11.3 sed substitution (global and single) */
    exec_holy_unix("echo 'apple banana apple' | sed 's/apple/orange/g'", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "orange banana orange", "sed s/apple/orange/g replaces all occurrences");

    exec_holy_unix("echo 'apple banana apple' | sed 's/apple/orange/'", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "orange banana apple", "sed s/apple/orange/ replaces only first occurrence");

    exec_holy_unix("echo 'line one\nline one' | sed 's/one/two/g'", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "line two", "sed processes multiple lines across stream");

    /* 11.4 basename and dirname */
    exec_holy_unix("basename /usr/share/man/ls.1 .1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "ls", "basename strips directory path and suffix");

    exec_holy_unix("dirname /usr/share/man", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/usr/share", "dirname extracts parent directory path");

    exec_holy_unix("dirname foo.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, ".", "dirname returns . for plain filename");

    /* 11.5 paste and fold */
    exec_holy_unix("echo line1 > /tmp/pst1.txt; echo line2 > /tmp/pst2.txt; paste /tmp/pst1.txt /tmp/pst2.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "line1\tline2", "paste merges files side-by-side");

    exec_holy_unix("echo '1234567890' | fold -w 5", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "12345", "fold wraps long lines to specified width");
}

/*
 * [TDD Suite 12] Microkernel Subsystems, Music & System Badge (holyfetch, play, modules, vmstat)
 */
static void test_microkernel_subsystems_and_music(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 12] Microkernel Subsystems, Music & System Badge ===\n" COLOR_RESET);

    /* 12.1 Kernel Modules (/proc/modules, lsmod, insmod, rmmod) */
    exec_holy_unix("cat /proc/modules", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "god_oracle", "/proc/modules lists preloaded god_oracle module");

    exec_holy_unix("lsmod", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "vga_16color", "lsmod reports active vga_16color module");

    exec_holy_unix("insmod net_filter; lsmod", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "net_filter", "insmod dynamically loads kernel module");

    exec_holy_unix("insmod net_filter; rmmod net_filter", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "unloaded", "rmmod dynamically unloads kernel module");

    /* 12.2 Virtual Memory (/proc/vmstat, vmstat) */
    exec_holy_unix("cat /proc/vmstat", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "nr_free_pages", "/proc/vmstat reports page metrics");

    exec_holy_unix("vmstat", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "procs", "vmstat prints standard memory and processor table");

    /* 12.3 Process Tree & Limits (pstree, ulimit, ipcs) */
    exec_holy_unix("pstree", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "init(1)", "pstree displays hierarchical process tree");

    exec_holy_unix("ulimit -n", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "32", "ulimit -n reports file descriptor limit");

    exec_holy_unix("ipcs", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Message Queues", "ipcs displays IPC facilities");

    /* 12.4 TempleOS System Badge, Music & Screenshot */
    exec_holy_unix("holyfetch", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "terry@holy-unix", "holyfetch displays user and host header");
    ASSERT_STR_CONTAINS(out, "640x480", "holyfetch displays divine 640x480 resolution");

    exec_holy_unix("play '3q.D4DhE2G'", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Frequency:", "play parses music notation and computes note frequencies");

    exec_holy_unix("juke", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "The Promised Land", "juke plays Terry Davis divine hymn");

    exec_holy_unix("screenshot /tmp/sc.DD; cat /tmp/sc.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyNix Framebuffer Screen Capture", "screenshot saves framebuffer state to DolDoc file");
}

/*
 * [TDD Suite 13] System Introspection, Flight Simulation & Code Limit Compliance
 */
static void test_system_introspection_and_templeos_flight(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 13] System Introspection, Flight Simulation & Limits ===\n" COLOR_RESET);

    /* 13.1 TempleOS 3D Flight Simulator (flight) */
    exec_holy_unix("flight", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TEMPLEOS 3D FLIGHT SIMULATOR", "flight renders flight simulator title");
    ASSERT_STR_CONTAINS(out, "RUNWAY", "flight renders 3D wireframe runway");
    ASSERT_STR_CONTAINS(out, "DIVINE PROMISED LAND", "flight displays promised land terrain");

    exec_holy_unix("flight -p 10 -r -5 -a 9000", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "ALT: 9000 ft", "flight updates dynamic altitude");
    ASSERT_STR_CONTAINS(out, "VS: +500 fpm", "flight computes dynamic vertical speed from pitch");

    /* 13.2 TempleOS Digital Rain Visualizer (matrix) */
    exec_holy_unix("matrix", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Divine Digital Rain", "matrix displays digital rain header");
    ASSERT_STR_CONTAINS(out, "HolyC", "matrix drops HolyC symbol tokens");

    /* 13.3 TempleOS 100,000 LOC Divine Limit Verification (linecnt) */
    exec_holy_unix("linecnt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "DIVINE LIMIT VERIFICATION", "linecnt displays 100,000 LOC verification");
    ASSERT_STR_CONTAINS(out, "Live VFS Storage State", "linecnt counts live VFS filesystem storage state");
    ASSERT_STR_CONTAINS(out, "COMPLIANT", "linecnt verifies codebase adheres to divine limit");

    /* 13.4 HolyC JIT Compilation & Benchmark (hcbench) */
    exec_holy_unix("hcbench", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyC JIT Compilation", "hcbench benchmarks compiler engine");
    ASSERT_STR_CONTAINS(out, "lines/sec", "hcbench reports compilation lines per second");

    /* 13.5 Random Divine Word Generator (godword) */
    exec_holy_unix("godword 5", out, sizeof(out));
    ASSERT_TRUE(strlen(out) > 10, "godword outputs multiple divine words from vocabulary");

    /* 13.6 Command Path and Type Resolution (which, type) */
    exec_holy_unix("which ls", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/bin/ls", "which resolves built-in command path");

    exec_holy_unix("which definitely_missing_xyz", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "no definitely_missing_xyz", "which reports error for missing command");

    exec_holy_unix("type cd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "shell builtin", "type identifies cd as shell builtin");

    exec_holy_unix("type which", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "shell builtin", "type identifies which as shell builtin");

    exec_holy_unix("alias testal='echo ok'; type testal", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "alias for", "type identifies alias correctly");

    exec_holy_unix("type missing_binary_foo", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "not found", "type reports not found for nonexistent binary");

    /* 13.7 Hostname and Filesystem Cache Sync (hostname, sync) */
    exec_holy_unix("hostname", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "holy-unix", "hostname displays current system host name");

    exec_holy_unix("su root; hostname myholystation; hostname; cat /proc/sys/kernel/hostname", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "myholystation", "hostname updates kernel hostname and procfs reflects it");

    exec_holy_unix("sync", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "[OK]", "sync confirms dirty VFS buffer flush");

    /* 13.8 Active User Sessions (who, w) */
    exec_holy_unix("who", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "tty1", "who displays active terminal session tty");

    exec_holy_unix("w", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "load average", "w reports system uptime and load averages");

    /* 13.9 Number Lines Filter (nl) */
    exec_holy_unix("nl /etc/passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "1\troot", "nl numbers lines with sequential indices");

    /* 13.10 Canonical Hex Dumper (xxd) */
    exec_holy_unix("echo 'HolyNix' | xxd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "00000000:", "xxd outputs canonical 16-byte hex dump");

    /* 13.11 Execution Timing Builtin (time) */
    exec_holy_unix("time echo quick", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "quick", "time executes target command");
    ASSERT_STR_CONTAINS(out, "real", "time reports real execution duration");
    ASSERT_STR_CONTAINS(out, "user", "time reports user execution duration");
}

/*
 * ============================================================================
 * [TDD Suite 14] Exhaustive Command Line Matrix & Aliases Verification
 * ============================================================================
 */
static void test_exhaustive_command_line_matrix(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 14] Exhaustive Command Line Matrix & Aliases ===\n" COLOR_RESET);

    /* 14.1 Calendar and Sequence Generators (cal, seq) */
    exec_holy_unix("cal", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Su Mo Tu We Th Fr Sa", "cal prints calendar weekday header");
    char this_year[16];
    time_t now = time(NULL);
    strftime(this_year, sizeof(this_year), "%Y", gmtime(&now));
    ASSERT_STR_CONTAINS(out, this_year, "cal outputs current year");

    exec_holy_unix("seq 4", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "1\n2\n3\n4", "seq outputs simple sequence");

    exec_holy_unix("seq 10 2 16", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "10\n12\n14\n16", "seq with custom step increments sequence correctly");

    /* 14.2 Live Process Top and Screen Controls (top, theme, clear, help) */
    exec_holy_unix("top -n 1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyC Unix Process Monitor", "top displays process monitor title");
    ASSERT_STR_CONTAINS(out, "Ring0 Flat", "top reports Ring0 mode");

    exec_holy_unix("theme", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TempleOS VGA Mode", "theme activates TempleOS VGA 16-color palette mode");

    exec_holy_unix("clear", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\033[2J", "clear outputs ANSI clear screen sequence");

    exec_holy_unix("help", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyC Unix Shell (holysh)", "help outputs holysh manual");
    ASSERT_STR_CONTAINS(out, "Pipelines", "help documents Unix pipelines and redirections");

    /* 14.3 Exit Status Evaluation (true, false) */
    exec_holy_unix("true; echo code_$?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "code_0", "true sets last exit code to 0");

    exec_holy_unix("false; echo code_$?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "code_1", "false sets last exit code to 1");

    /* 14.4 PC Speaker Audio & TempleOS Generative Art (beep, godsong, donut) */
    exec_holy_unix("beep 440 100", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "[Beep: 440 Hz, 100 ms]", "beep reports simulated PC speaker frequency and duration");

    exec_holy_unix("godsong", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TempleOS Divine GodSong", "godsong generates divine melody and lyrics");
    ASSERT_STR_CONTAINS(out, "Melody:", "godsong contains melody notes");

    exec_holy_unix("donut", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TempleOS 3D Divine Cube", "donut renders 3D wireframe ASCII cube");
    ASSERT_STR_CONTAINS(out, "God", "donut contains divine inscription");

    /* 14.5 Terminal Line Discipline (stty size, stty -a) */
    exec_holy_unix("stty size", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "24 80", "stty size reports standard terminal dimensions");

    exec_holy_unix("stty -a", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "speed 38400 baud", "stty -a reports line discipline parameters");

    /* 14.6 Command Aliases & Equivalents (whereis, split, toslinecnt, neofetch, fbgrab, more, getgod, music, godwords) */
    exec_holy_unix("whereis ls", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "/bin/ls", "whereis resolves /bin/ls");

    exec_holy_unix("split", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TempleOS Window Manager", "split invokes dual tiled window manager");

    exec_holy_unix("toslinecnt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TEMPLEOS 100,000 LOC DIVINE LIMIT", "toslinecnt alias executes LOC compliance check");

    exec_holy_unix("neofetch", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "terry@holy-unix", "neofetch alias outputs system badge banner");

    exec_holy_unix("fbgrab /tmp/snap.DD; cat /tmp/snap.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyNix Framebuffer Screen Capture", "fbgrab alias captures framebuffer to DolDoc file");

    exec_holy_unix("echo 'Sample $FG,RED$Text$FG$' > /tmp/m.DD; more /tmp/m.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Text", "more alias renders DolDoc text");

    exec_holy_unix("getgod list", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Holy Package Manager", "getgod alias lists available holy packages");

    exec_holy_unix("music 3q.D", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Frequency:", "music alias displays frequency field");
    ASSERT_STR_CONTAINS(out, "146 Hz", "music alias computes note pitch and duration");

    exec_holy_unix("godwords 2", out, sizeof(out));
    ASSERT_TRUE(strlen(out) > 3, "godwords outputs divine vocabulary");

    /* 14.7 Ring-0 Memory Peeker & Machine Disassembler (poke, memdump, peek, u) */
    exec_holy_unix("poke 0x5000 0x42; peek 0x5000 16", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "0x0000000000005000", "peek displays hex memory row for specified address");

    exec_holy_unix("memdump 0x5000 16", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "ADDRESS", "memdump displays memory dump table header");

    exec_holy_unix("u 0x401000 2", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "DISASSEMBLY (x86_64)", "u alias disassembles machine code");

    /* 14.8 Task Scheduler Daemon & Volume Inspector (cron, crontab, redsea) */
    exec_holy_unix("cron", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "ACTIVE (In-Kernel Scheduler)", "cron reports active kernel scheduler");

    exec_holy_unix("crontab -a 30 uptime; crontab -l", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "30", "crontab registers and lists new periodic job");

    exec_holy_unix("redsea inspect /boot/redsea.img", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "VALID REDSEA VOLUME", "redsea inspect verifies TempleOS 64-bit volume header");

    exec_holy_unix("redsea ls /boot/redsea.img", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "KERNEL.BIN", "redsea ls lists directory entries");

    /* 14.9 Bible Oracle & Concordance (bible, godpassage) */
    exec_holy_unix("bible Genesis 1:1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "In the beginning", "bible Genesis 1:1 returns canonical scripture");

    exec_holy_unix("godpassage", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Divine Scripture Oracle", "godpassage provides random divine scripture oracle");

    /* 14.10 Kernel Limits, IPC & Credentials (ulimit, ipcs, passwd) */
    exec_holy_unix("ulimit -s", out, sizeof(out));
struct rlimit rl;
    char want[32] = "8192";
    if (getrlimit(RLIMIT_STACK, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY) {
        snprintf(want, sizeof(want), "%llu", (unsigned long long)rl.rlim_cur / 1024);
    }
    ASSERT_STR_CONTAINS(out, want, "ulimit -s reports the host process's stack limit in kbytes");

    exec_holy_unix("ulimit -u", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "64", "ulimit -u reports max user process limit");

    exec_holy_unix("ipcs", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Message Queues", "ipcs displays message queue facilities");
    ASSERT_STR_CONTAINS(out, "Shared Memory", "ipcs displays shared memory segment facilities");

    exec_holy_unix("passwd", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "has no passwords", "passwd says that there are no passwords instead of pretending to set one");
}

static int exec_raw_cmd(const char *full_cmd, char *out_buf, size_t buf_size) {
    FILE *fp = popen(full_cmd, "r");
    if (!fp) {
        if (out_buf && buf_size > 0) out_buf[0] = '\0';
        return -1;
    }
    size_t total = 0;
    if (out_buf && buf_size > 0) {
        while (total + 1 < buf_size) {
            size_t n = fread(out_buf + total, 1, buf_size - 1 - total, fp);
            if (n == 0) break;
            total += n;
        }
        out_buf[total] = '\0';
    }
    int status = pclose(fp);
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return -1;
}

/*
 * ============================================================================
 * [TDD Suite 15] RedSea 64-Bit Contiguous Cluster Filesystem Engine
 * ============================================================================
 */
static void test_redsea_contiguous_cluster_fs(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 15] RedSea 64-Bit Contiguous Cluster Filesystem ===\n" COLOR_RESET);

    /* 15.1 redsea cat reads actual contiguous cluster data from /boot/redsea.img */
    exec_holy_unix("redsea cat /boot/redsea.img KERNEL.BIN", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "TempleOS 64-Bit HolyC Microkernel Binary", "redsea cat reads real cluster 3 payload for KERNEL.BIN");

    exec_holy_unix("redsea cat /boot/redsea.img ONCE.HC", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Welcome to HolyC! God is watching.", "redsea cat reads real cluster 4 payload for ONCE.HC");

    exec_holy_unix("redsea cat /boot/redsea.img README.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Divine simplicity.", "redsea cat reads real cluster 5 payload for README.DD");

    /* 15.2 redsea put & redsea extract roundtrip */
    exec_holy_unix("echo 'Divine RedSea Roundtrip Data 2026' > /tmp/rs_in.txt; redsea put /boot/redsea.img /tmp/rs_in.txt ROUND.TXT; redsea extract /boot/redsea.img ROUND.TXT /tmp/rs_out.txt; cat /tmp/rs_out.txt", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "wrote 'ROUND.TXT'", "redsea put allocates contiguous cluster and writes entry");
    ASSERT_STR_CONTAINS(out, "Divine RedSea Roundtrip Data 2026", "redsea extract recovers identical payload to VFS");

    /* 15.3 redsea inspect --json and redsea ls --json */
    exec_holy_unix("redsea inspect --json /boot/redsea.img", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"valid\":true", "redsea inspect --json validates volume");
    ASSERT_STR_CONTAINS(out, "\"signature\":\"0x88AA\"", "redsea inspect --json reports 0x88AA signature");

    exec_holy_unix("redsea ls --json /boot/redsea.img", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"name\":\"KERNEL.BIN\"", "redsea ls --json lists KERNEL.BIN entry");
    ASSERT_STR_CONTAINS(out, "\"cluster\":3", "redsea ls --json reports starting cluster 3");

    /* 15.4 redsea fsck consistency verification & hostile input handling */
    exec_holy_unix("redsea fsck --json /boot/redsea.img", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"valid\":true", "redsea fsck --json confirms clean RedSea volume");
    ASSERT_STR_CONTAINS(out, "\"bitmap_consistent\":true", "redsea fsck --json confirms bitmap consistency");
    ASSERT_STR_CONTAINS(out, "\"overlaps\":0", "redsea fsck --json confirms zero cluster overlaps");

    exec_holy_unix("echo 'bad_truncated_img' > /tmp/bad.img; redsea fsck --json /tmp/bad.img; echo code_$?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"valid\":false", "redsea fsck rejects truncated/corrupted image");
    ASSERT_STR_CONTAINS(out, "code_1", "redsea fsck returns non-zero exit code on corrupted volume");
}

/*
 * ============================================================================
 * [TDD Suite 16] HolyC Expression Parser, Control Flow & x86-64 Disassembler
 * ============================================================================
 */
static void test_holyc_parser_and_disassembler(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 16] HolyC Parser, Control Flow & x86-64 Disassembler ===\n" COLOR_RESET);

    /* 16.1 Operator precedence, bitwise shifts, hex/binary literals, and division-by-zero protection */
    exec_raw_cmd("./bin/holy_unix --eval 'I64 a = (12 + 8) * 3 - (0x20 >> 2); I64 b = (0b1100 ^ 0b1010) + (99 / 0); \"a=%d b=%d hex=0x%X\\n\", a, b, 0x777;' 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "a=52 b=6 hex=0x777", "HolyC --eval computes operator precedence, hex/binary, and safe div-by-zero");

    /* 16.2 Control flow (for/while/if/else) and compound assignments (+=, *=, ++) */
    exec_raw_cmd("./bin/holy_unix --eval 'I64 s = 0; for (I64 i = 1; i <= 6; i++) { s += i; }; if (s == 21) { s *= 2; } else { s = 0; }; \"s=%d\\n\", s;' 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "s=42", "HolyC for-loop, if/else, +=, *=, and ++ evaluate accurately");

    /* 16.3 Ring-0 inline assembly register arithmetic & stack push/pop */
    exec_raw_cmd("./bin/holy_unix --eval 'asm { mov rax, 25; mov rbx, 17; add rax, rbx; push rax; pop rdx; }; \"RAX=%d RDX=%d\\n\", RAX, RDX;' 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "RAX=42 RDX=42", "Inline assembly updates CPU registers and exposes them to HolyC expressions");

    /* 16.4 x86-64 machine code hex decoder (disasm --hex & --json) */
    exec_holy_unix("disasm --hex '55 48 89 E5 48 C7 C0 77 07 00 00 48 83 C0 05 0F 05 5D C3'", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "push    rbp", "disasm --hex decodes 0x55 as push rbp");
    ASSERT_STR_CONTAINS(out, "mov     rbp, rsp", "disasm --hex decodes 48 89 E5 as mov rbp, rsp");
    ASSERT_STR_CONTAINS(out, "mov     rax, 0x777", "disasm --hex decodes 48 C7 C0 77 07 00 00 as mov rax, 0x777");
    ASSERT_STR_CONTAINS(out, "add     rax, 0x5", "disasm --hex decodes 48 83 C0 05 as add rax, 0x5");
    ASSERT_STR_CONTAINS(out, "syscall", "disasm --hex decodes 0F 05 as syscall");
    ASSERT_STR_CONTAINS(out, "pop     rbp", "disasm --hex decodes 0x5D as pop rbp");
    ASSERT_STR_CONTAINS(out, "ret", "disasm --hex decodes 0xC3 as ret");

    exec_holy_unix("disasm --json --hex '50 48 31 C0 58 C3'", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"arch\":\"x86_64\"", "disasm --json --hex outputs x86_64 JSON schema");
    ASSERT_STR_CONTAINS(out, "xor     rax, rax", "disasm --json --hex decodes 48 31 C0 as xor rax, rax");

    exec_holy_unix("disasm --json --hex 'ZZ_INVALID_HEX'; echo code_$?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"error\":\"invalid hex byte stream\"", "disasm --hex rejects malformed non-hex input");
    ASSERT_STR_CONTAINS(out, "code_1", "disasm --hex sets exit code 1 on invalid hex");
}

/*
 * ============================================================================
 * [TDD Suite 17] HolyC Compiler & Transpiler Toolchain (tools/holyc)
 * ============================================================================
 */
static void test_holyc_compiler_toolchain(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 17] HolyC Compiler & Transpiler Toolchain ===\n" COLOR_RESET);

    /* 17.1 Compiler version */
    exec_raw_cmd("./tools/holyc --version 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyC Compiler v0.4.1", "tools/holyc --version reports v0.4.1");

    /* 17.2 AST & Transpiler JSON inspection on tests/test_holyc.HC and src/holyc/Kernel.HC */
    exec_raw_cmd("./tools/holyc --ast --json tests/test_holyc.HC 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"valid\":true", "tools/holyc --ast --json validates test_holyc.HC");
    ASSERT_STR_CONTAINS(out, "\"CPerson\"", "tools/holyc --ast --json extracts CPerson class");
    ASSERT_STR_CONTAINS(out, "\"bare_calls\":1", "tools/holyc --ast --json counts bare Yield call");

    exec_raw_cmd("./tools/holyc --ast --json -Isrc/holyc src/holyc/Kernel.HC 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"valid\":true", "tools/holyc --ast --json validates full Kernel.HC tree");
    ASSERT_STR_CONTAINS(out, "\"CTask\"", "tools/holyc --ast --json discovers CTask across includes");

    /* 17.3 Syntax & type verification (--check) */
    int chk_code = exec_raw_cmd("./tools/holyc --check tests/test_holyc.HC 2>&1", out, sizeof(out));
    ASSERT_TRUE(chk_code == 0, "tools/holyc --check verifies syntax and C11 types without linking");

    /* 17.4 Hostile lexical input hardening */
    FILE *fbad = fopen("/tmp/holyc_hostile_unclosed.HC", "w");
    if (fbad) {
        fputs("/* Unterminated comment without closing star-slash\nI64 x = 1;\n", fbad);
        fclose(fbad);
    }
    int bad_code = exec_raw_cmd("./tools/holyc --ast --json /tmp/holyc_hostile_unclosed.HC 2>&1", out, sizeof(out));
    unlink("/tmp/holyc_hostile_unclosed.HC");
    ASSERT_TRUE(bad_code != 0, "tools/holyc rejects file with unterminated block comment");
    ASSERT_STR_CONTAINS(out, "\"valid\":false", "tools/holyc --json reports valid:false on lexical error");
}

/*
 * ============================================================================
 * [TDD Suite 18] Structured JSON Introspection, DolDoc Modes & Benchmark CLI
 * ============================================================================
 */
static void test_json_introspection_and_doldoc_modes(void) {
    char out[8192];
    printf(COLOR_CYAN "\n=== [TDD Suite 18] Structured JSON Introspection, DolDoc & Benchmarks ===\n" COLOR_RESET);

    /* 18.1 CLI --version and --bench --json */
    exec_raw_cmd("./bin/holy_unix --version 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "HolyNix (holy_unix) v0.4.1", "holy_unix --version reports v0.4.1");

    exec_raw_cmd("./bin/holy_unix --bench --json 2>&1", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"version\":\"0.4.1\"", "holy_unix --bench --json reports version 0.4.1");
    ASSERT_STR_CONTAINS(out, "\"ast_lines_per_sec\":", "holy_unix --bench --json reports ast_lines_per_sec");
    ASSERT_STR_CONTAINS(out, "\"vfs_iops\":", "holy_unix --bench --json reports vfs_iops");

    /* 18.2 Shell JSON introspection flags */
    exec_holy_unix("uname --json", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"release\":\"0.4.1-holyc\"", "uname --json outputs kernel release 0.4.1-holyc");

    exec_holy_unix("ps --json", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"tasks\":[", "ps --json outputs structured tasks array");
    ASSERT_STR_CONTAINS(out, "\"command\":\"init\"", "ps --json includes PID 1 init process");

    exec_holy_unix("lsmod --json", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"modules\":[", "lsmod --json outputs loaded kernel modules array");
    ASSERT_STR_CONTAINS(out, "\"name\":\"redsea_fs\"", "lsmod --json includes redsea_fs module");

    exec_holy_unix("vmstat --json", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"mem_free_kb\":65", "vmstat --json outputs the free part of the 64 MiB of file memory");

    exec_holy_unix("linecnt --json", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"compliant\":true", "linecnt --json reports 100k LOC compliance");

    exec_holy_unix("hcbench --json", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"jit_inst_per_sec\":", "hcbench --json outputs JIT throughput");

    /* 18.3 DolDoc --strip and --json modes + hostile unclosed tag handling */
    exec_holy_unix("doldoc --strip /home/terry/welcome.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "Welcome to TempleOS DolDoc on HolyNix", "doldoc --strip preserves visible text");
    ASSERT_STR_NOT_CONTAINS(out, "$FG", "doldoc --strip removes $FG tags");

    exec_holy_unix("doldoc --json /home/terry/welcome.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"links\":3", "doldoc --json counts 3 hyperlinks in welcome.DD");
    ASSERT_STR_CONTAINS(out, "\"trees\":1", "doldoc --json counts 1 collapsible tree in welcome.DD");

    exec_holy_unix("echo '$FG,RED$Unclosed $TAG_WITHOUT_END' > /tmp/unclosed.DD; doldoc --json /tmp/unclosed.DD", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "\"unclosed_tags\":1", "doldoc --json detects unclosed DolDoc tag safely");
}

/*
 * ============================================================================
 * [TDD Suite 19] Shell Expansion, Quoting, Variables & Exit Status
 * ============================================================================
 */
#define ASSERT_OUTPUT(cmd, expected, msg) do { \
    char _o[4096]; \
    exec_holy_unix((cmd), _o, sizeof(_o)); \
    ASSERT_TRUE(strcmp(_o, (expected)) == 0, msg); \
    if (strcmp(_o, (expected)) != 0) printf("      got: [%s]\n      want: [%s]\n", _o, (expected)); \
} while (0)

static void test_shell_expansion_and_status(void) {
    char out[4096];
    printf(COLOR_CYAN "\n=== [TDD Suite 19] Shell Expansion, Quoting, Variables & Exit Status ===\n" COLOR_RESET);

    /* 19.1 Variables */
    ASSERT_OUTPUT("X=5; echo $X", "5\n", "NAME=value sets a shell variable");
    ASSERT_OUTPUT("X=1; X=2 echo inner; echo $X", "inner\n1\n", "NAME=value before a command applies to that command only");
    ASSERT_OUTPUT("Y=temp printenv Y; echo after:$Y", "temp\nafter:\n", "a temporary variable is visible to the command, then removed");
    ASSERT_OUTPUT("X=1; unset X; echo [$X]", "[]\n", "unset removes a variable");
    ASSERT_OUTPUT("echo ${HOME} ${NOPE:-fallback} ${#HOME}", "/home/terry fallback 11\n", "${NAME}, ${NAME:-word} and ${#NAME}");
    ASSERT_OUTPUT("echo $UNSET_VAR end", "end\n", "an unquoted empty expansion is dropped");
    ASSERT_OUTPUT("echo \"$UNSET_VAR\" end", " end\n", "a quoted empty expansion is kept as an empty word");
    ASSERT_OUTPUT("X='$HOME'; echo $X", "$HOME\n", "a value is expanded once, not again by echo");
    ASSERT_OUTPUT("echo cost \\$5", "cost $5\n", "\\$ is a literal dollar sign");

    /* 19.2 Arithmetic expansion */
    ASSERT_OUTPUT("echo $((1+2*3)) $((7/2)) $((7%3)) $((-(2+3))) $((1<<4)) $((3>2))", "7 3 1 -5 16 1\n", "$(( )) follows C precedence");
    ASSERT_OUTPUT("X=10; echo $((X*2)) $(($X-1))", "20 9\n", "$(( )) reads variables with or without $");
    ASSERT_OUTPUT("echo $((9223372036854775807+1)) $((-9223372036854775808/-1))", "-9223372036854775808 -9223372036854775808\n", "$(( )) wraps on overflow instead of crashing");
    ASSERT_OUTPUT("echo $((0 && 1/0)) $((1 || 1/0))", "0 1\n", "&& and || in $(( )) short-circuit");
    int rc = exec_holy_unix("echo $((1/0))", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "division by zero", "$((1/0)) reports division by zero");
    ASSERT_TRUE(rc == 1, "a failed expansion does not run the command and exits 1");
    ASSERT_OUTPUT("i=0; while [ $i -lt 3 ]; do echo i=$i; i=$((i+1)); done", "i=0\ni=1\ni=2\n", "a while loop counts with $(( ))");

    /* 19.3 Command substitution */
    ASSERT_OUTPUT("echo $(echo hi) `echo there`", "hi there\n", "$(command) and `command`");
    ASSERT_OUTPUT("echo \"today: $(echo a b)\"", "today: a b\n", "substitution inside double quotes");
    ASSERT_OUTPUT("echo $(echo $(echo nested))", "nested\n", "nested substitution");
    ASSERT_OUTPUT("N=$(echo 42); echo got $N", "got 42\n", "assigning a substitution");
    ASSERT_OUTPUT("for f in $(echo a b c); do echo item $f; done", "item a\nitem b\nitem c\n", "for over a substitution");
    ASSERT_OUTPUT("echo $(echo a; echo b)", "a b\n", "a ';' inside $( ) does not end the outer command");

    /* 19.4 Quoting protects operators */
    ASSERT_OUTPUT("echo \"a|b\" 'c > d' \"e;f\" 'g && h'", "a|b c > d e;f g && h\n", "| > ; && inside quotes are literal");
    exec_holy_unix("echo 'x > y'; cat y", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "No such file", "a quoted > does not create a file");

    /* 19.5 Exit status */
    ASSERT_OUTPUT("grep zzz /etc/motd && echo WRONG || echo right", "right\n", "a grep with no match fails &&");
    exec_holy_unix("cat /nope && echo WRONG", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "WRONG", "cat of a missing file fails &&");
    ASSERT_OUTPUT("false; echo $?; true; echo $?", "1\n0\n", "$? after false and true");
    exec_holy_unix("ls /nope; echo status=$?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "status=2\n", "ls of a missing path exits 2");
    ASSERT_TRUE(exec_holy_unix("echo a; false", out, sizeof(out)) == 1, "holy_unix -c exits with the last command's status");
    ASSERT_TRUE(exec_holy_unix("false | true", out, sizeof(out)) == 0, "a pipeline's status is its last command's");
    ASSERT_TRUE(exec_holy_unix("if false; then echo x; fi", out, sizeof(out)) == 0, "if with a false condition and no else exits 0");
    ASSERT_OUTPUT("for f in a b; do echo one $f; echo two $f; done", "one a\ntwo a\none b\ntwo b\n", "a loop body runs every ';'-separated command");

    /* 19.6 mv keeps the source when the copy fails */
    exec_holy_unix("mkdir /tmp/mvt; echo data > /tmp/mvt/a; mv /tmp/mvt/a /nonexistent/dir/b; cat /tmp/mvt/a", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "data", "mv to an impossible destination keeps the source");
}

/*
 * ============================================================================
 * [TDD Suite 20] Redirection: Standard Error, Descriptor Duplication & Input
 * ============================================================================
 */
static void test_shell_redirection(void) {
    char out[4096];
    printf(COLOR_CYAN "\n=== [TDD Suite 20] Redirection: stderr, n>&m and input ===\n" COLOR_RESET);

    ASSERT_OUTPUT("cat /nope 2>/tmp/err; echo rc=$?; cat /tmp/err", "rc=1\ncat: /nope: No such file or directory\n", "2>file captures error messages, and the 2 is not an argument");
    ASSERT_OUTPUT("cat /nope 2>/dev/null; echo rc=$?", "rc=1\n", "2>/dev/null silences errors and keeps the status");
    ASSERT_OUTPUT("echo hi 2>/dev/null", "hi\n", "2>/dev/null leaves standard output alone");
    ASSERT_OUTPUT("echo hi 2>&1", "hi\n", "2>&1 does not swallow standard output");
    exec_holy_unix("echo hi 2>&1; ls /home/terry", out, sizeof(out));
    ASSERT_STR_NOT_CONTAINS(out, "&1", "2>&1 does not create a file named &1");
    ASSERT_OUTPUT("cat /nope 2>&1 | grep -c \"No such\"", "1\n", "2>&1 sends errors into a pipe");
    ASSERT_OUTPUT("cat /nope > /tmp/both 2>&1; echo [$(cat /tmp/both)]", "[cat: /nope: No such file or directory]\n", ">file 2>&1 puts errors in the file");
    ASSERT_OUTPUT("cat /nope &> /tmp/amp; echo [$(cat /tmp/amp)]", "[cat: /nope: No such file or directory]\n", "&>file captures output and errors");
    ASSERT_OUTPUT("echo msg >&2 2>/tmp/e2; echo [$(cat /tmp/e2)]", "[msg]\n", ">&2 writes standard output to standard error");
    ASSERT_OUTPUT("echo one > /tmp/o; echo two >> /tmp/o; cat < /tmp/o; wc -l < /tmp/o", "one\ntwo\n2\n", "< reads a file, > and >> write one");
    ASSERT_OUTPUT("echo one > /tmp/o; grep one < /tmp/o > /tmp/p; cat /tmp/p", "one\n", "< and > in one command");
    ASSERT_OUTPUT("cat < /nope; echo rc=$?", "holysh: cannot open input file '/nope': No such file or directory\nrc=1\n", "a missing input file is an error and the command is not run");
    ASSERT_OUTPUT("echo x >/nonexistent/dir/f; echo rc=$?", "holysh: cannot open output file '/nonexistent/dir/f': No such file or directory\nrc=1\n", "an unwritable output file is an error");
    ASSERT_TRUE(exec_holy_unix("echo x >", out, sizeof(out)) == 2, "a redirection without a file name is a syntax error");
    ASSERT_OUTPUT("echo \"a>b\" 'c<d' $((3>2))", "a>b c<d 1\n", "< and > inside quotes and $(( )) are not redirections");
}

/*
 * ============================================================================
 * [TDD Suite 21] Control Flow: Nesting, elif, until, break & continue, Scripts
 * ============================================================================
 */
static void test_shell_control_flow(void) {
    char out[4096];
    printf(COLOR_CYAN "\n=== [TDD Suite 21] Control Flow: nesting, elif, until, break, continue, scripts ===\n" COLOR_RESET);

    ASSERT_OUTPUT("for i in 1 2; do for j in a b; do echo $i$j; done; done", "1a\n1b\n2a\n2b\n", "nested for loops");
    ASSERT_OUTPUT("if true; then if false; then echo A; else echo B; fi; else echo C; fi", "B\n", "nested if with else at both levels");
    ASSERT_OUTPUT("for i in 1 2 3; do if [ $i -eq 2 ]; then echo two; elif [ $i -eq 3 ]; then echo three; else echo other; fi; done", "other\ntwo\nthree\n", "elif chains");
    ASSERT_OUTPUT("i=0; until [ $i -ge 3 ]; do echo u$i; i=$((i+1)); done", "u0\nu1\nu2\n", "until loops while the condition fails");
    ASSERT_OUTPUT("i=0; while [ $i -lt 2 ]; do j=0; while [ $j -lt 2 ]; do echo $i$j; j=$((j+1)); done; i=$((i+1)); done", "00\n01\n10\n11\n", "nested while loops");
    ASSERT_OUTPUT("i=0; while [ $i -lt 250 ]; do i=$((i+1)); done; echo $i", "250\n", "while runs past 100 iterations");
    ASSERT_OUTPUT("i=0; while true; do i=$((i+1)); if [ $i -ge 150 ]; then break; fi; done; echo $i", "150\n", "break leaves a while loop");
    ASSERT_OUTPUT("for i in 1 2 3 4; do if [ $i -eq 2 ]; then continue; fi; echo $i; done", "1\n3\n4\n", "continue skips to the next item");
    ASSERT_OUTPUT("for i in 1 2; do for j in a b c; do [ $j = b ] && break; echo $i$j; done; done", "1a\n2a\n", "break leaves only the innermost loop");
    ASSERT_OUTPUT("break; echo after", "holysh: break: only meaningful in a for, while or until loop\nafter\n", "break outside a loop is reported and ignored");
    ASSERT_OUTPUT("for i in 1 2; do exit; done; echo NOT", "", "exit inside a loop leaves the shell");
    ASSERT_OUTPUT("echo done; echo fi; for f in \"done\" fi; do echo word $f; done", "done\nfi\nword done\nword fi\n", "done and fi as ordinary words");
    int rc = exec_holy_unix("for x in a b", out, sizeof(out));
    ASSERT_TRUE(rc == 2 && strstr(out, "missing 'done'") != NULL, "an unclosed for is a syntax error");
    rc = exec_holy_unix("while do done", out, sizeof(out));
    ASSERT_TRUE(rc == 2 && strstr(out, "syntax error") != NULL, "a while with no condition is a syntax error, not an endless loop");
    ASSERT_OUTPUT("for i in 1 2; do :; done; : ; echo rc=$?", "rc=0\n", ": does nothing and succeeds");
    rc = exec_holy_unix("if true; then echo x", out, sizeof(out));
    ASSERT_TRUE(rc == 2 && strstr(out, "missing 'fi'") != NULL, "an unclosed if is a syntax error");

    /* A multi-line script run with source: blocks span lines, nested if, continue */
    exec_holy_unix("echo 'total=0' > /tmp/t.sh; echo 'for i in 1 2 3' >> /tmp/t.sh; echo 'do' >> /tmp/t.sh; "
                   "echo '  if [ $i -eq 2 ]' >> /tmp/t.sh; echo '  then' >> /tmp/t.sh; echo '    continue' >> /tmp/t.sh; "
                   "echo '  fi' >> /tmp/t.sh; echo '  total=$((total+i))' >> /tmp/t.sh; echo 'done' >> /tmp/t.sh; "
                   "echo 'echo total=$total; echo second; false' >> /tmp/t.sh; source /tmp/t.sh; echo status=$?", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "total=4\nsecond\nstatus=1\n", "a multi-line script with a nested block, continue, and ';' on one line");
}

/*
 * ============================================================================
 * [TDD Suite 22] Shell Functions, return, Positional Parameters & case
 * ============================================================================
 */
static void test_shell_functions_and_case(void) {
    char out[4096];
    printf(COLOR_CYAN "\n=== [TDD Suite 22] Functions, return, $1..$9 $# $@, case ===\n" COLOR_RESET);

    ASSERT_OUTPUT("f() { echo in f $1 $2 n=$#; }; f x y; echo after", "in f x y n=2\nafter\n", "name() { } defines a function with $1, $2 and $#");
    ASSERT_OUTPUT("function g { echo all: $@; }; g a b c", "all: a b c\n", "function name { } and $@");
    ASSERT_OUTPUT("greet() { echo hello $1; return 3; echo never; }; greet bob; echo rc=$?", "hello bob\nrc=3\n", "return N ends the function with status N");
    ASSERT_OUTPUT("fact() { if [ $1 -le 1 ]; then echo 1; return; fi; echo $(( $1 * $(fact $(( $1 - 1 ))) )); }; fact 5", "120\n", "recursion through $( ) inside $(( ))");
    ASSERT_OUTPUT("loop() { for i in 1 2 3; do [ $i -eq 2 ] && return 7; echo $i; done; }; loop; echo rc=$?", "1\nrc=7\n", "return leaves loops inside the function");
    ASSERT_OUTPUT("x() { echo inner $1; }; echo [$1]; x arg; echo [$1]", "[]\ninner arg\n[]\n", "the caller's parameters come back after a call");
    ASSERT_OUTPUT("f() { echo one; }; f() { echo two; }; f", "two\n", "redefining a function replaces it");
    ASSERT_OUTPUT("rec() { rec; }; rec; echo survived", "holysh: rec: maximum function nesting (64) exceeded\nsurvived\n", "runaway recursion is stopped, not a crash");
    int rc = exec_holy_unix("return 5", out, sizeof(out));
    ASSERT_TRUE(rc == 1 && strstr(out, "only be used in a function") != NULL, "return outside a function is an error");
    ASSERT_OUTPUT("for i in 1 2; do f() { break; }; f; echo $i; done", "holysh: break: only meaningful in a for, while or until loop\n1\nholysh: break: only meaningful in a for, while or until loop\n2\n", "break inside a function does not leave the caller's loop");

    ASSERT_OUTPUT("case abc in a*) echo A;; *) echo other;; esac", "A\n", "case with * patterns");
    ASSERT_OUTPUT("case hello.txt in *.c|*.h) echo C;; *.txt) echo TEXT;; esac", "TEXT\n", "case alternatives with |");
    ASSERT_OUTPUT("case x in [a-w]) echo low;; [!a-w]) echo high;; esac", "high\n", "case with [a-w] and [!a-w]");
    ASSERT_OUTPUT("case \"two words\" in \"two words\") echo quoted;; esac", "quoted\n", "case with quoted words");
    ASSERT_OUTPUT("v=dog; case $v in cat) echo meow;; dog) echo woof; echo wag;; esac", "woof\nwag\n", "case arm with several commands");
    ASSERT_OUTPUT("case z in a) echo a;; esac; echo rc=$?", "rc=0\n", "no matching arm succeeds");
    ASSERT_OUTPUT("for w in apple 12; do case $w in [0-9]*) echo num $w;; *) echo word $w;; esac; done", "word apple\nnum 12\n", "case inside a loop");
    ASSERT_OUTPUT("case abc in (abc) echo paren;; esac", "paren\n", "case pattern with a leading (");
    ASSERT_OUTPUT("case a in a) case b in b) echo nested;; esac;; *) echo other;; esac", "nested\n", "a case nested in a case arm");
    ASSERT_OUTPUT("case x in esac; echo rc=$?", "rc=0\n", "an empty case is valid");
    ASSERT_OUTPUT("f() { return abc; }; f; echo $?", "holysh: return: abc: numeric argument required\n2\n", "return with a non-number is an error");
    ASSERT_OUTPUT("case aXbXc in a*b*c) echo glob;; esac; case ab in a?c) echo no;; *) echo fallback;; esac", "glob\nfallback\n", "* backtracks and ? needs a character");

    exec_holy_unix("echo 'classify() {' > /tmp/f.sh; echo '  case $1 in' >> /tmp/f.sh; echo '    [0-9]*)' >> /tmp/f.sh; "
                   "echo '      echo number' >> /tmp/f.sh; echo '      ;;' >> /tmp/f.sh; echo '    *)' >> /tmp/f.sh; "
                   "echo '      echo other' >> /tmp/f.sh; echo '      ;;' >> /tmp/f.sh; echo '  esac' >> /tmp/f.sh; echo '}' >> /tmp/f.sh; "
                   "echo 'for f in 42 x; do echo $f is $(classify $f); done' >> /tmp/f.sh; source /tmp/f.sh", out, sizeof(out));
    ASSERT_STR_CONTAINS(out, "42 is number\nx is other\n", "a multi-line function holding a multi-line case, in a script");
}

/*
 * ============================================================================
 * [TDD Suite 23] Here-documents, exit status, multi-line -c, block limits
 * ============================================================================
 */
static void test_shell_heredocs_and_exit(void) {
    char out[4096];
    printf(COLOR_CYAN "\n=== [TDD Suite 23] Here-documents, exit N, multi-line -c, block limits ===\n" COLOR_RESET);

    ASSERT_OUTPUT("X=world\ncat <<EOF\nhello $X\nsum $((1+2)) and $(echo sub)\nEOF\necho done",
                  "hello world\nsum 3 and sub\ndone\n", "<<EOF expands $VAR, $(( )) and $( )");
    ASSERT_OUTPUT("cat <<'EOF'\nliteral $X $(echo no)\nEOF", "literal $X $(echo no)\n", "<<'EOF' keeps the body as written");
    ASSERT_OUTPUT("cat <<\"EOF\"\nq $HOME\nEOF", "q $HOME\n", "<<\"EOF\" keeps the body as written");
    ASSERT_OUTPUT("cat <<E\\OF\n$x\nEOF", "$x\n", "a backslash in the delimiter also means a literal body");
    ASSERT_OUTPUT("cat <<-EOF\n\t\ttabbed\n\tEOF\necho ok", "tabbed\nok\n", "<<-EOF strips leading tabs from the body and the delimiter");
    ASSERT_OUTPUT("cat <<EOF\nfirst\n\nthird\nEOF", "first\n\nthird\n", "empty lines in the body are kept");
    ASSERT_OUTPUT("cat <<EOF\ncost: \\$5 and \\\\ and `echo tick`\nEOF", "cost: $5 and \\ and tick\n", "\\$ and \\\\ escape, `cmd` expands");
    ASSERT_OUTPUT("cat <<EOF | grep b\na\nb\nc\nEOF", "b\n", "a here-document into a pipe");
    ASSERT_OUTPUT("for i in 1 2; do\ncat <<EOF\npass $i\nEOF\ndone", "pass 1\npass 2\n", "a here-document in a loop is expanded on each pass");
    ASSERT_OUTPUT("greet() {\ncat <<EOF\nhi $1\nEOF\n}\ngreet bob; greet amy", "hi bob\nhi amy\n", "a here-document inside a function");
    ASSERT_OUTPUT("cat <<A <<B\nfrom a\nA\nfrom b\nB", "from b\n", "two here-documents on one line: the last one is the input");
    ASSERT_OUTPUT("v=x; case $v in x) cat <<EOF\nin case\nEOF\n;; esac", "in case\n", "a here-document in a case arm");
    ASSERT_OUTPUT("cat <<EOF > /tmp/hd.txt\nsaved $((6*7))\nEOF\ncat /tmp/hd.txt", "saved 42\n", "a here-document with an output redirection");
    ASSERT_OUTPUT("cat <<EOF\nno end", "holysh: warning: here-document delimited by end of file (wanted 'EOF')\nno end\n",
                  "a missing delimiter warns and uses what was read");
    ASSERT_OUTPUT("cat <<EOF", "holysh: warning: here-document delimited by end of file (wanted 'EOF')\n", "a bare cat <<EOF gives an empty body and the warning");
    ASSERT_OUTPUT("cat <<EOF\nx\nEOF\ncat /tmp/.holysh-heredoc-1", "x\ncat: /tmp/.holysh-heredoc-1: No such file or directory\n",
                  "the temporary file is removed after the command");
    int rc = exec_holy_unix("cat <<\nx", out, sizeof(out));
    ASSERT_TRUE(rc == 2 && strstr(out, "needs a delimiter word") != NULL, "<< without a delimiter word is a syntax error");
    rc = exec_holy_unix("cat <<<word", out, sizeof(out));
    ASSERT_TRUE(rc == 2 && strstr(out, "here-strings (<<<) are not supported") != NULL, "<<< says here-strings are not supported");
    ASSERT_OUTPUT("echo \"a << b\"; echo $((1<<3))", "a << b\n8\n", "quoted << and << in arithmetic are not here-documents");

    {
        /* A body over 4096 characters is an error, and none of its lines run as commands */
        char cmd[8000];
        size_t n = (size_t)snprintf(cmd, sizeof(cmd), "cat <<EOF\n");
        for (int i = 0; i < 700; ++i) n += (size_t)snprintf(cmd + n, sizeof(cmd) - n, "echo R\n");
        snprintf(cmd + n, sizeof(cmd) - n, "EOF\necho after");
        rc = exec_holy_unix(cmd, out, sizeof(out));
        ASSERT_TRUE(rc == 2 && strcmp(out, "holysh: here-document: longer than 4096 characters\n") == 0,
                    "an over-long here-document is an error and its lines never run");
    }
    {
        /* A loop body longer than its buffer is an error, not cut short and partly run */
        char cmd[2048];
        size_t n = (size_t)snprintf(cmd, sizeof(cmd), "for i in 1; do echo ");
        for (int i = 0; i < 1100; ++i) cmd[n++] = 'x';
        snprintf(cmd + n, sizeof(cmd) - n, "; echo after; done");
        rc = exec_holy_unix(cmd, out, sizeof(out));
        ASSERT_TRUE(rc == 2 && strcmp(out, "holysh: syntax error: a command block is longer than 1023 characters\n") == 0,
                    "an over-long loop body is reported, not truncated");
    }

    rc = exec_holy_unix("echo two; exit 3; echo never", out, sizeof(out));
    ASSERT_TRUE(rc == 3 && strcmp(out, "two\n") == 0, "exit 3 ends the shell with status 3");
    rc = exec_holy_unix("false; exit", out, sizeof(out));
    ASSERT_TRUE(rc == 1, "exit without a number keeps the last command's status");
    rc = exec_holy_unix("exit abc", out, sizeof(out));
    ASSERT_TRUE(rc == 2 && strstr(out, "numeric argument required") != NULL, "exit with a non-number is an error with status 2");
    rc = exec_holy_unix("exit 300", out, sizeof(out));
    ASSERT_TRUE(rc == 44, "exit status is taken modulo 256");
    rc = exec_holy_unix("f() { exit 5; }; f; echo no", out, sizeof(out));
    ASSERT_TRUE(rc == 5 && out[0] == '\0', "exit inside a function ends the shell");
    ASSERT_OUTPUT("echo one\necho two\nfor i in a b\ndo echo $i\ndone", "one\ntwo\na\nb\n", "-c runs several lines, including a multi-line loop");
    ASSERT_OUTPUT("echo \"a\nb\"; echo 'c\n\nd'", "a\nb\nc\n\nd\n", "a quoted string keeps the newlines inside it");
    ASSERT_OUTPUT("v=$(echo a\necho b); echo \"[$v]\"", "[a\nb]\n", "a $( ) spanning lines runs every line, and quotes keep its newlines");
    ASSERT_OUTPUT("echo $(cat <<EOF\nx y\nEOF\n)", "x y\n", "a here-document inside $( )");
}

int main(int argc, char **argv) {
    (void)argc; (void)argv;
    printf(COLOR_YELLOW "========================================================\n");
    printf("   HolyC-Unix Linux / POSIX Compliance TDD Test Suite\n");
    printf("========================================================\n" COLOR_RESET);

    test_linux_procfs();
    test_linux_dev_nodes();
    test_linux_vfs_semantics();
    test_linux_pipeline_and_signals();
    test_linux_shell_builtins();
    test_linux_advanced_utilities();
    test_linux_scripting_and_templeos();
    test_linux_advanced_subsystems();
    test_posix_manual_and_network_client();
    test_posix_security_and_templeos_games();
    test_linux_text_streaming_pipelines();
    test_microkernel_subsystems_and_music();
    test_system_introspection_and_templeos_flight();
    test_exhaustive_command_line_matrix();
    test_redsea_contiguous_cluster_fs();
    test_holyc_parser_and_disassembler();
    test_holyc_compiler_toolchain();
    test_json_introspection_and_doldoc_modes();
    test_shell_expansion_and_status();
    test_shell_redirection();
    test_shell_control_flow();
    test_shell_functions_and_case();
    test_shell_heredocs_and_exit();

    printf("\n" COLOR_YELLOW "========================================================\n");
    printf("  TDD Test Results: " COLOR_GREEN "%d Passed" COLOR_RESET ", "
           COLOR_RED "%d Failed" COLOR_RESET " (Total: %d)\n",
           g_tests_passed, g_tests_failed, g_tests_run);
    printf("========================================================\n" COLOR_RESET);

    return (g_tests_failed == 0) ? 0 : 1;
}
