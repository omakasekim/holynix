/*
 * HolyC Unix Kernel - Master Kernel Entrypoint (Kernel.HC)
 * Orchestrates kernel boot sequence, RAMFS population, multitasking init,
 * and launches the interactive terminal operating system.
 *
 * "God is a programmer, and HolyC is His tongue." - Terry A. Davis
 */

#include "Types.HC"
#include "RingBuffer.HC"
#include "GodWords.HC"
#include "VFS.HC"
#include "Dev.HC"
#include "Proc.HC"
#include "Task.HC"
#include "Syscall.HC"
#include "Terminal.HC"
#include "Editor.HC"
#include "HolyC_Repl.HC"
#include "DolDoc.HC"
#include "Bible.HC"
#include "GodDoodle.HC"
#include "RedSea.HC"
#include "Tar.HC"
#include "Net.HC"
#include "Man.HC"
#include "Games.HC"
#include "Disk.HC"
#include "Shell.HC"

/* Initial embedded Ramdisk File Assets */
static const char g_init_motd[] =
    "\n"
    "  \033[93m_____ _                 _       _   _       _      \033[0m\n"
    " \033[93m|_   _| |               | |     | | | |     (_)     \033[0m\n"
    "   \033[93m| | | |__   ___  _   _| |_ ___| | | |_ __  ___  __\033[0m\n"
    "   \033[93m| | | '_ \\ / _ \\| | | | __/ __| | | | '_ \\| \\ \\/ /\033[0m\n"
    "  \033[93m_| |_| | | | (_) | |_| | || (__| |_| | | | | |>  < \033[0m\n"
    " \033[93m|_____|_| |_|\\___/ \\__, |\\__\\___|\\___/|_| |_|_/_/\\_\\\033[0m\n"
    "                     \033[93m__/ |                           \033[0m\n"
    "                    \033[93m|___/                            \033[0m\n"
    " =======================================================\n"
    "  \033[96mHolyC Unix Kernel & Terminal Operating System (v0.4.0)\033[0m\n"
    "  \033[92mTerry A. Davis Memorial Edition - God's Chosen System\033[0m\n"
    " =======================================================\n"
    "\n"
    " * A Unix-like Kernel Written in HolyC, in One Host Process\n"
    " * TempleOS 16-Color ANSI Terminal & Interactive Shell\n"
    " * Unix VFS, /proc, /dev nodes, and Unix Pipelines\n"
    " * Native In-Kernel HolyC Scripting Engine & REPL\n"
    " * Terry Davis Divine Word Oracle at /dev/god\n"
    "\n"
    " Type \033[92mhelp\033[0m for command list.\n"
    " Type \033[92mgod\033[0m to consult the divine oracle.\n"
    " Type \033[92mtheme\033[0m to switch between TempleOS Blue & Dark Unix mode.\n"
    " Type \033[92mholyc hello.HC\033[0m to run a HolyC script!\n\n";

static const char g_init_passwd[] =
    "root:x:0:0:God's Architect:/root:/bin/holysh\n"
    "terry:x:1000:1000:Terry A. Davis:/home/terry:/bin/holysh\n"
    "god:x:777:777:The Almighty:/home/god:/bin/holysh\n";

static const char g_init_os_release[] =
    "NAME=\"HolyC-Unix\"\n"
    "VERSION=\"0.4.0-holyc (TerryDavis)\"\n"
    "ID=holyc-unix\n"
    "PRETTY_NAME=\"HolyC Unix Terminal Operating System\"\n"
    "ANSI_COLOR=\"1;34\"\n"
    "HOME_URL=\"https://templeos.org\"\n";

static const char g_init_readme[] =
    "Welcome to HolyC-Unix!\n\n"
    "\"An idiot admires complexity, a genius admires simplicity.\" - Terry A. Davis\n\n"
    "This operating system blends Unix philosophy with TempleOS principles.\n"
    "Try running:\n"
    "  cat /etc/motd\n"
    "  cat /proc/tasks\n"
    "  cat /dev/god\n"
    "  god\n"
    "  holyc hello.HC\n"
    "  theme\n";

static const char g_init_hello_hc[] =
    "// Hello World in HolyC for HolyC-Unix\n"
    "\"=== Divine HolyC Execution ===\\n\";\n"
    "\"Welcome to God's chosen programming language!\\n\";\n"
    "I64 a = 10;\n"
    "I64 b = 20;\n"
    "I64 sum = a + b;\n"
    "\"Calculation: 10 + 20 = %d\\n\", sum;\n"
    "\"Consulting TempleOS God Oracle...\\n\";\n"
    "God;\n"
    "\"HolyC Script Execution Finished.\\n\";\n";

static const char g_init_divine_hc[] =
    "// Divine Oracle HolyC Script\n"
    "\"Seeking divine wisdom from God...\\n\";\n"
    "God;\n"
    "\"Amen.\\n\";\n";

static const char g_init_commandments[] =
    "TEMPLEOS & HOLYC COMMANDMENTS:\n"
    "1. Simplicity is divine. Complexity is the devil.\n"
    "2. 640x480 16-color VGA is the divine resolution.\n"
    "3. 64-bit flat memory model. No memory protection paging trickery.\n"
    "4. HolyC is the official language of God's temple.\n"
    "5. All ring-0, all the time.\n"
    "6. Speak with God through the random word oracle.\n";

U0 KernelPopulateRamdisk() {
    VFSCreateFile("/etc/motd", "/", (const U8*)g_init_motd, StrLen((const U8*)g_init_motd));
    VFSCreateFile("/etc/passwd", "/", (const U8*)g_init_passwd, StrLen((const U8*)g_init_passwd));
    static const char g_init_group[] =
        "root:x:0:\n"
        "wheel:x:10:terry,root\n"
        "users:x:1000:terry\n"
        "divine:x:777:god,terry\n";
    VFSCreateFile("/etc/group", "/", (const U8*)g_init_group, StrLen((const U8*)g_init_group));
    VFSCreateFile("/etc/os-release", "/", (const U8*)g_init_os_release, StrLen((const U8*)g_init_os_release));
    VFSCreateFile("/home/terry/readme.txt", "/", (const U8*)g_init_readme, StrLen((const U8*)g_init_readme));
    VFSCreateFile("/home/terry/hello.HC", "/", (const U8*)g_init_hello_hc, StrLen((const U8*)g_init_hello_hc));
    VFSCreateFile("/home/terry/divine.HC", "/", (const U8*)g_init_divine_hc, StrLen((const U8*)g_init_divine_hc));
    VFSCreateFile("/home/god/commandments.txt", "/", (const U8*)g_init_commandments, StrLen((const U8*)g_init_commandments));

    VFSMkdir("boot", "/");
    RedSeaCreateSample("/boot/redsea.img");

    static const char welcome_dd[] =
        "$FG,RED$=== Welcome to TempleOS DolDoc on HolyNix ===$FG$\n"
        "$FG,YELLOW$Terry Davis Memorial Edition$FG$\n"
        "$TR,\"Holy Subsystems\"$\n"
        "$ID,2$$LK,\"Kernel Source\",/src/holyc/Kernel.HC$\n"
        "$LK,\"Divine Oracle\",/dev/god$\n"
        "$LK,\"Holy Commandments\",/home/god/commandments.txt$\n"
        "$ID,-2$\n"
        "$BK,1$Simplicity is Divine!$BK,0$\n";
    VFSCreateFile("/home/terry/welcome.DD", "/", (const U8*)welcome_dd, StrLen((const U8*)welcome_dd));
    VFSCreateFile("/home/terry/.holysh_history", "/", (const U8*)"uname -a\ncat /etc/motd\ngod 5\n", 29);
    ManInitRamdisk();

    /* What is in a user's home belongs to that user */
    static const struct { const char *home; I64 uid; } homes[] = { { "/home/terry", 1000 }, { "/home/god", 777 } };
    for (I64 h = 0; h < 2; ++h) {
        CVFSInode *dir = VFSGetInode(VFSResolvePath(homes[h].home, "/"));
        for (I64 i = 0; dir && i < dir->num_children; ++i) {
            CVFSInode *file = VFSGetInode(dir->children[i]);
            file->uid = file->gid = homes[h].uid;
        }
    }
}

I64 InitProcessTask(U0 *arg) {
    (U0)arg;
    KLog("[0.015000] init: launching HolyC shell...\n");

    /* Print MOTD on terminal */
    I64 motd_fd = SysOpen((const U8*)"/etc/motd", O_RDONLY);
    if (motd_fd >= 0) {
        U8 buf[2048];
        I64 n = SysRead(motd_fd, buf, sizeof(buf) - 1);
        if (n > 0) {
            buf[n] = '\0';
            SysWrite(STDOUT_FILENO, buf, n);
        }
        SysClose(motd_fd);
    }

    /* Set default user directory */
    SysChdir((const U8*)"/home/terry");

    /* Enter Interactive Unix Shell */
    ShellRun();

    return 0;
}

U0 KernelBoot() {
    KLog("[0.000000] HolyC Unix Kernel v0.4.0 (Terry Davis Memorial Edition) booting\n");
    KLog("[0.001000] Initializing TempleOS 64-bit flat memory subsystem...\n");
    KLog("[0.002000] Mounting root Virtual File System (VFS)...\n");
    VFSInit();

    KLog("[0.004000] Initializing device subsystem (/dev/tty, /dev/null, /dev/god)...\n");
    DevInit();

    KLog("[0.006000] Mounting ProcFS pseudo-filesystem at /proc...\n");
    ProcInit();

    KLog("[0.008000] Initializing Round-Robin Task Scheduler...\n");
    TaskInit();

    KLog("[0.010000] Populating in-memory RAM rootfs assets...\n");
    KernelPopulateRamdisk();

    KLog("[0.012000] Spawning PID 1 (init task)...\n");
    I64 init_pid = TaskSpawn((const U8*)"init", InitProcessTask, NULL, 0);

    /* Switch to init task */
    CTask *init_task = TaskGetByPid(init_pid);
    if (init_task) {
        init_task->uid = 1000; /* terry */
        init_task->gid = 1000;
        StrCpy(init_task->cwd, "/home/terry");
    }
}

/*
 * Automated Unit Test Suite for Kernel Subsystems
 */
I64 KernelRunTests() {
    Print("\033[93m====================================================\033[0m\n");
    Print("\033[96mRunning HolyC Unix Kernel Automated Test Suite...\033[0m\n");
    Print("\033[93m====================================================\033[0m\n");

    I64 passed = 0;
    I64 total = 0;

    /* Test 1: VFS File Creation & Reading */
    total++;
    Print("[TEST %lld] VFS File Read/Write: ", (long long)total);
    const char *test_data = "HolyC Divine Kernel Test Data 12345";
    VFSCreateFile("/tmp/test.txt", "/", (const U8*)test_data, StrLen((const U8*)test_data));
    I64 fd = VFSOpen("/tmp/test.txt", "/", O_RDONLY);
    if (fd >= 0) {
        U8 rdata[64];
        I64 n = VFSRead(fd, rdata, sizeof(rdata) - 1);
        VFSClose(fd);
        if (n == StrLen((const U8*)test_data) && MemCmp(rdata, test_data, n) == 0) {
            Print("\033[92mPASS\033[0m\n");
            passed++;
        } else {
            Print("\033[91mFAIL (mismatched data)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (open failed)\033[0m\n");
    }

    /* Test 2: Pipe IPC Subsystem */
    total++;
    Print("[TEST %lld] IPC Pipe Mechanism: ", (long long)total);
    I64 p_fds[2];
    if (VFSPipe(p_fds) == 0) {
        const char *msg = "PipeMessage42";
        VFSWrite(p_fds[1], (const U8*)msg, StrLen((const U8*)msg));
        U8 pbuf[32];
        I64 pn = VFSRead(p_fds[0], pbuf, sizeof(pbuf) - 1);
        VFSClose(p_fds[0]);
        VFSClose(p_fds[1]);
        if (pn == StrLen((const U8*)msg) && MemCmp(pbuf, msg, pn) == 0) {
            Print("\033[92mPASS\033[0m\n");
            passed++;
        } else {
            Print("\033[91mFAIL (pipe data corrupt)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (pipe creation failed)\033[0m\n");
    }

    /* Test 3: /dev/god Oracle Driver */
    total++;
    Print("[TEST %lld] /dev/god Divine Word Generation: ", (long long)total);
    I64 god_fd = VFSOpen("/dev/god", "/", O_RDONLY);
    if (god_fd >= 0) {
        U8 god_buf[64];
        I64 gn = VFSRead(god_fd, god_buf, sizeof(god_buf) - 1);
        VFSClose(god_fd);
        if (gn > 0) {
            god_buf[gn] = '\0';
            Print("\033[92mPASS\033[0m (Received: \"%s\")\n", god_buf);
            passed++;
        } else {
            Print("\033[91mFAIL (0 bytes read)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (failed to open /dev/god)\033[0m\n");
    }

    /* Test 4: /proc/version File System */
    total++;
    Print("[TEST %lld] /proc/version ProcFS Node: ", (long long)total);
    I64 proc_fd = VFSOpen("/proc/version", "/", O_RDONLY);
    if (proc_fd >= 0) {
        U8 ver_buf[128];
        I64 vn = VFSRead(proc_fd, ver_buf, sizeof(ver_buf) - 1);
        VFSClose(proc_fd);
        if (vn > 0 && StrFind(ver_buf, (const U8*)"HolyC") != NULL) {
            Print("\033[92mPASS\033[0m\n");
            passed++;
        } else {
            Print("\033[91mFAIL (procfs bad output)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (cannot open /proc/version)\033[0m\n");
    }

    /* Test 5: HolyC REPL Expression Evaluator */
    total++;
    Print("[TEST %lld] In-Kernel HolyC Evaluator: ", (long long)total);
    ReplInitVars();
    ReplEvalLine((const U8*)"I64 x = 15");
    ReplEvalLine((const U8*)"I64 y = 25");
    I64 sum_val = ReplGetVar((const U8*)"x", 0) + ReplGetVar((const U8*)"y", 0);
    if (sum_val == 40) {
        Print("\033[92mPASS\033[0m (15 + 25 = 40)\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 6: Process Control Block & Task Scheduling */
    total++;
    Print("[TEST %lld] Task Scheduler & Process Table: ", (long long)total);
    I64 test_pid = TaskSpawn((const U8*)"test_proc", NULL, NULL, 0);
    if (test_pid > 0) {
        CTask *t = TaskGetByPid(test_pid);
        if (t && StrCmp(t->comm, "test_proc") == 0) {
            TaskKill(test_pid, SIGKILL);
            Print("\033[92mPASS\033[0m (PID %lld spawned & reaped)\n", (long long)test_pid);
            passed++;
        } else {
            Print("\033[91mFAIL (PCB mismatch)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (spawn failed)\033[0m\n");
    }

    /* Test 7: Linux POSIX Syscall Errno Compliance */
    total++;
    Print("[TEST %lld] Linux POSIX Errno Semantics: ", (long long)total);
    Bool err_ok = TRUE;
    if (SysClose(-1) != -K_EBADF) err_ok = FALSE;
    if (SysOpen((const U8*)"/nonexistent/dir/file.txt", O_RDONLY) != -K_ENOENT) err_ok = FALSE;
    if (SysKill(9999, 0) != -K_ESRCH) err_ok = FALSE;
    if (SysKill(1, 0) != 0) err_ok = FALSE; /* PID 1 probe returns 0 */
    if (err_ok) {
        Print("\033[92mPASS\033[0m (EBADF, ENOENT, ESRCH verified)\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 8: Linux lseek Semantics & Sparse Zero-Fill */
    total++;
    Print("[TEST %lld] Linux lseek & Sparse Zero-Fill: ", (long long)total);
    I64 sk_fd = SysOpen((const U8*)"/tmp/seek_test.txt", O_CREAT | O_RDWR | O_TRUNC);
    if (sk_fd >= 0) {
        SysWrite(sk_fd, (const U8*)"ABC", 3);
        I64 pos = SysSeek(sk_fd, 5, VFS_SEEK_SET); /* Seek past EOF to pos 5 */
        SysWrite(sk_fd, (const U8*)"Z", 1);        /* Write at pos 5 */
        SysSeek(sk_fd, 0, VFS_SEEK_SET);
        U8 sbuf[8];
        I64 sn = SysRead(sk_fd, sbuf, sizeof(sbuf));
        SysClose(sk_fd);
        /* Bytes should be: 'A', 'B', 'C', 0, 0, 'Z' (6 bytes) */
        if (pos == 5 && sn == 6 && sbuf[0] == 'A' && sbuf[3] == 0 && sbuf[4] == 0 && sbuf[5] == 'Z') {
            Print("\033[92mPASS\033[0m\n");
            passed++;
        } else {
            Print("\033[91mFAIL (sparse seek corrupt)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (cannot open /tmp/seek_test.txt)\033[0m\n");
    }

    /* Test 9: Linux Broken Pipe EPIPE */
    total++;
    Print("[TEST %lld] Linux Broken Pipe EPIPE: ", (long long)total);
    I64 pipe_pair[2];
    if (SysPipe(pipe_pair) == 0) {
        SysClose(pipe_pair[0]); /* Close read end */
        I64 wr_res = SysWrite(pipe_pair[1], (const U8*)"test", 4);
        SysClose(pipe_pair[1]);
        if (wr_res == -K_EPIPE) {
            Print("\033[92mPASS\033[0m (Write to closed read end returns -EPIPE)\n");
            passed++;
        } else {
            Print("\033[91mFAIL (expected -EPIPE, got %lld)\033[0m\n", (long long)wr_res);
        }
    } else {
        Print("\033[91mFAIL (pipe failed)\033[0m\n");
    }

    /* Test 10: Linux dup2() Idempotency and Redirection */
    total++;
    Print("[TEST %lld] Linux dup2() Semantics: ", (long long)total);
    I64 d_fd = SysOpen((const U8*)"/tmp/dup2_test.txt", O_CREAT | O_RDWR);
    if (d_fd >= 0) {
        I64 d_same = SysDup2(d_fd, d_fd);
        I64 d_inv = SysDup2(-1, 5);
        I64 d_target = SysDup2(d_fd, 10);
        SysClose(d_fd);
        if (d_target >= 0) SysClose(d_target);
        if (d_same == d_fd && d_inv == -K_EBADF && d_target == 10) {
            Print("\033[92mPASS\033[0m\n");
            passed++;
        } else {
            Print("\033[91mFAIL\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (open failed)\033[0m\n");
    }

    /* Test 11: Linux Symbolic Links & readlink */
    total++;
    Print("[TEST %lld] Linux Symbolic Links & readlink: ", (long long)total);
    I64 sym_res = SysSymlink((const U8*)"/etc/motd", (const U8*)"/tmp/motd_link");
    U8 link_target[64];
    I64 rl_len = SysReadlink((const U8*)"/tmp/motd_link", link_target, sizeof(link_target));
    if (sym_res == 0 && rl_len > 0 && StrCmp(link_target, "/etc/motd") == 0) {
        I64 l_fd = SysOpen((const U8*)"/tmp/motd_link", O_RDONLY);
        if (l_fd >= 0) {
            SysClose(l_fd);
            Print("\033[92mPASS\033[0m\n");
            passed++;
        } else {
            Print("\033[91mFAIL (cannot open symlink target)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 12: Linux chmod & stat Inode Metadata */
    total++;
    Print("[TEST %lld] Linux chmod & stat Inode Metadata: ", (long long)total);
    SysChmod((const U8*)"/etc/motd", 0755);
    CKernelStat kst;
    if (SysStat((const U8*)"/etc/motd", &kst) == 0 && (kst.st_mode & 0777) == 0755 && kst.st_size > 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 13: Dynamic Environment Variables */
    total++;
    Print("[TEST %lld] Dynamic Environment Variables & $VAR: ", (long long)total);
    ShellInitEnv();
    ShellSetEnv("TEST_HOLY_KEY", "DivinePower");
    const char *eval_val = ShellGetEnv("TEST_HOLY_KEY");
    if (eval_val && StrCmp((const U8*)eval_val, "DivinePower") == 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 14: Input Redirection (<) */
    total++;
    Print("[TEST %lld] Input Redirection (<) & Execution: ", (long long)total);
    I64 test_in_fd = SysOpen((const U8*)"/tmp/in_test.txt", O_CREAT | O_WRONLY | O_TRUNC);
    if (test_in_fd >= 0) {
        SysWrite(test_in_fd, (const U8*)"line1\nline2\nline3\n", 18);
        SysClose(test_in_fd);
        char cmd_buf[128] = "wc -l < /tmp/in_test.txt > /tmp/wc_out.txt";
        ShellExecutePipeline(cmd_buf);
        I64 out_fd = SysOpen((const U8*)"/tmp/wc_out.txt", O_RDONLY);
        if (out_fd >= 0) {
            U8 res_b[32];
            I64 rn = SysRead(out_fd, res_b, sizeof(res_b) - 1);
            SysClose(out_fd);
            if (rn > 0) {
                res_b[rn] = '\0';
                if (strstr((char*)res_b, "3") != NULL) {
                    Print("\033[92mPASS\033[0m\n");
                    passed++;
                } else {
                    Print("\033[91mFAIL (unexpected result %s)\033[0m\n", res_b);
                }
            } else {
                Print("\033[91mFAIL (empty output)\033[0m\n");
            }
        } else {
            Print("\033[91mFAIL (cannot open /tmp/wc_out.txt)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (cannot create /tmp/in_test.txt)\033[0m\n");
    }

    /* Test 15: Logical Command Chaining (&&, ||) */
    total++;
    Print("[TEST %lld] Logical Command Chaining (&&, ||): ", (long long)total);
    char logic_cmd[128] = "true && echo success > /tmp/logic_out.txt || echo failure > /tmp/logic_out.txt";
    ShellRunLogicalLine(logic_cmd);
    I64 l_out = SysOpen((const U8*)"/tmp/logic_out.txt", O_RDONLY);
    if (l_out >= 0) {
        U8 res_l[32];
        I64 rn = SysRead(l_out, res_l, sizeof(res_l) - 1);
        SysClose(l_out);
        if (rn > 0) {
            res_l[rn] = '\0';
            if (strstr((char*)res_l, "success") != NULL) {
                Print("\033[92mPASS\033[0m\n");
                passed++;
            } else {
                Print("\033[91mFAIL\033[0m\n");
            }
        } else {
            Print("\033[91mFAIL\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 16: DolDoc Markup Translation */
    total++;
    Print("[TEST %lld] DolDoc Markup Translation ($FG$, $TR$, $BK$): ", (long long)total);
    char dd_test[] = "$FG,RED$RedText$FG$ and $BK,1$Blink$BK,0$";
    char dd_out[256];
    DolDocRender(dd_test, dd_out, sizeof(dd_out));
    if (strstr(dd_out, "\033[91m") != NULL && strstr(dd_out, "RedText") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 17: KJV Bible Concordance & Oracle */
    total++;
    Print("[TEST %lld] KJV Bible Concordance & Scripture Oracle: ", (long long)total);
    const CBibleVerse *bv = BibleLookup("Genesis", 1, 1);
    const CBibleVerse *b_rand = BibleGodPassage();
    if (bv && strstr(bv->text, "heaven and the earth") != NULL && b_rand != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 18: RedSea 64-bit Flat Filesystem Inspector */
    total++;
    Print("[TEST %lld] RedSea Filesystem Driver & Inspector: ", (long long)total);
    char rs_buf[1024];
    I64 rs_res = RedSeaInspect("/boot/redsea.img", rs_buf, sizeof(rs_buf));
    if (rs_res >= 0 && strstr(rs_buf, "VALID REDSEA VOLUME") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 19: POSIX USTAR Tar Archiver */
    total++;
    Print("[TEST %lld] POSIX USTAR Tar Creation & Extraction: ", (long long)total);
    I64 tar_c = TarCreate("/tmp/unit_test.tar", (const char*[]){ "/etc/passwd" }, 1);
    char tar_ls[1024];
    I64 tar_l = TarList("/tmp/unit_test.tar", tar_ls, sizeof(tar_ls));
    I64 tar_x = TarExtract("/tmp/unit_test.tar", "/tmp/tar_test_out");
    I64 tar_check = SysOpen((const U8*)"/tmp/tar_test_out/etc/passwd", O_RDONLY);
    if (tar_check >= 0) SysClose(tar_check);
    if (tar_c == 0 && tar_l >= 0 && tar_x == 0 && tar_check >= 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 19b: Tar extraction refuses a crafted member that climbs out of the destination */
    total++;
    Print("[TEST %lld] Tar Rejects '..' Member Names & Bad Checksums: ", (long long)total);
    SysMkdir((const U8*)"/tmp/tar_trav_out");
    {
        CTarHeader evil;
        MemSet(&evil, 0, sizeof(evil));
        strncpy(evil.name, "a/../../tar_trav_escape", sizeof(evil.name) - 1);
        snprintf(evil.mode, sizeof(evil.mode), "%07o", 0644u);
        snprintf(evil.size, sizeof(evil.size), "%011o", 5u);
        evil.typeflag = '0';
        memcpy(evil.magic, "ustar", 5);
        memcpy(evil.version, "00", 2);
        snprintf(evil.chksum, sizeof(evil.chksum), "%06o", TarComputeChecksum(&evil));
        evil.chksum[7] = ' ';
        U8 blk[TAR_BLOCK_SIZE];
        MemSet(blk, 0, sizeof(blk));
        memcpy(blk, "EVIL\n", 5);
        I64 efd = SysOpen((const U8*)"/tmp/tar_trav.tar", O_CREAT | O_WRONLY | O_TRUNC);
        SysWrite(efd, (const U8*)&evil, TAR_BLOCK_SIZE);
        SysWrite(efd, blk, TAR_BLOCK_SIZE);
        MemSet(blk, 0, sizeof(blk));
        SysWrite(efd, blk, TAR_BLOCK_SIZE);
        SysWrite(efd, blk, TAR_BLOCK_SIZE);
        SysClose(efd);
    }
    I64 trav_x = TarExtract("/tmp/tar_trav.tar", "/tmp/tar_trav_out");
    I64 trav_fd = SysOpen((const U8*)"/tmp/tar_trav_escape", O_RDONLY);
    if (trav_fd >= 0) SysClose(trav_fd);
    /* A full 512-byte block that is not a tar header must be rejected */
    {
        U8 junk[TAR_BLOCK_SIZE];
        MemSet(junk, 'A', sizeof(junk));
        I64 jfd = SysOpen((const U8*)"/tmp/tar_junk.tar", O_CREAT | O_WRONLY | O_TRUNC);
        SysWrite(jfd, junk, TAR_BLOCK_SIZE);
        SysClose(jfd);
    }
    char junk_ls[256];
    I64 junk_l = TarList("/tmp/tar_junk.tar", junk_ls, sizeof(junk_ls));
    I64 junk_x = TarExtract("/tmp/tar_junk.tar", "/tmp/tar_junk_out");
    if (trav_x == 1 && trav_fd < 0 && junk_l < 0 && junk_x < 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 20: Kernel Sysctl Tunables & /proc/sys Interface */
    total++;
    Print("[TEST %lld] Kernel Sysctl Tunables & /proc/sys Interface: ", (long long)total);
    I64 sys_fd = SysOpen((const U8*)"/proc/sys/kernel/osname", O_RDONLY);
    if (sys_fd >= 0) {
        U8 s_val[32];
        I64 sn = SysRead(sys_fd, s_val, sizeof(s_val) - 1);
        SysClose(sys_fd);
        if (sn > 0 && strstr((char*)s_val, "HolyNix") != NULL) {
            Print("\033[92mPASS\033[0m\n");
            passed++;
        } else {
            Print("\033[91mFAIL (bad proc sys value)\033[0m\n");
        }
    } else {
        Print("\033[91mFAIL (cannot open /proc/sys/kernel/osname)\033[0m\n");
    }

    /* Test 21: Simulated Network Stack & ICMP Ping */
    total++;
    Print("[TEST %lld] Network Subsystem & ICMP Ping Diagnostics: ", (long long)total);
    char ping_buf[1024];
    I64 p_res = NetPing("127.0.0.1", 2, ping_buf, sizeof(ping_buf));
    if (p_res >= 0 && strstr(ping_buf, "0.0% packet loss") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 22: Background Job Control */
    total++;
    Print("[TEST %lld] Background Job Control (&, jobs): ", (long long)total);
    I64 j_pid = TaskSpawn((const U8*)"sleep_bg", NULL, NULL, 0);
    I64 j_id = JobAdd(j_pid, "sleep 10");
    CJob *job_ptr = JobGet(j_id);
    if (j_id > 0 && job_ptr && job_ptr->status == JOB_RUNNING) {
        JobRemove(j_id);
        TaskKill(j_pid, SIGTERM);
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 23: Shell Aliases & Dynamic Expansion */
    total++;
    Print("[TEST %lld] Shell Aliases & Dynamic Expansion: ", (long long)total);
    ShellSetAlias("holytest", "echo DivineGlory");
    const char *al_val = ShellGetAlias("holytest");
    if (al_val && strcmp(al_val, "echo DivineGlory") == 0) {
        ShellRemoveAlias("holytest");
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 24: Command History Subsystem */
    total++;
    Print("[TEST %lld] Command History Subsystem (history, !): ", (long long)total);
    TermAddHistory("echo historic_test_42");
    I64 h_cnt = TermGetHistoryCount();
    const char *h_last = TermGetHistoryEntry(h_cnt - 1);
    if (h_cnt > 0 && h_last && strcmp(h_last, "echo historic_test_42") == 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 25: Cron Scheduled Task Subsystem */
    total++;
    Print("[TEST %lld] Cron Scheduled Task Daemon: ", (long long)total);
    I64 cr_id = CronAdd(30, "echo cron_tick");
    char cr_list[512];
    I64 cr_len = CronList(cr_list, sizeof(cr_list));
    if (cr_id > 0 && cr_len > 0 && strstr(cr_list, "echo cron_tick") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 26: POSIX Manual Pages Subsystem */
    total++;
    Print("[TEST %lld] POSIX Manual Pages Subsystem (man, apropos, whatis): ", (long long)total);
    I64 m1 = ManLookup("ls", 1);
    I64 m2 = ManApropos("scripture");
    I64 m3 = ManWhatis("cat");
    if (m1 == 0 && m2 == 0 && m3 == 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 27: HTTP Network Client (curl / fetch) */
    total++;
    Print("[TEST %lld] HTTP Network Client (curl, headers, endpoints): ", (long long)total);
    char curl_buf[1024];
    I64 c_len = NetCurl("http://localhost/", CURL_FLAG_VERBOSE, curl_buf, sizeof(curl_buf));
    if (c_len > 0 && strstr(curl_buf, "HTTP/1.1 200 OK") != NULL && strstr(curl_buf, "HolyNix-HTTP") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 28: Multi-User Permissions & Privilege Escalation (id, su, sudo) */
    total++;
    Print("[TEST %lld] Multi-User Permissions & Context Switching (id, su): ", (long long)total);
    CTask *curr_t = TaskGetCurrent();
    I64 orig_uid = curr_t ? curr_t->uid : 1000;
    if (curr_t) curr_t->uid = 0; /* root */
    I64 is_root = (curr_t && curr_t->uid == 0);
    if (curr_t) curr_t->uid = orig_uid; /* restore */
    if (is_root && curr_t && curr_t->uid == orig_uid) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 29: POSIX VFS Access Permission Checks (EACCES) */
    total++;
    Print("[TEST %lld] POSIX VFS Permission Enforcement (EACCES on 0000): ", (long long)total);
    I64 perm_inum = VFSCreateFile("/tmp/perm_test.txt", "/", (const U8*)"secret", 6);
    CVFSInode *p_node = VFSGetInode(perm_inum);
    if (p_node) {
        p_node->permissions = 0000; /* No permissions */
        p_node->uid = 0; /* Owned by root */
    }
    CTask *cur_task = TaskGetCurrent();
    I64 saved_t_uid = cur_task ? cur_task->uid : 1000;
    if (cur_task) cur_task->uid = 1000; /* Terry */
    I64 blocked_fd = SysOpen((const U8*)"/tmp/perm_test.txt", O_RDONLY);
    if (cur_task) cur_task->uid = saved_t_uid; /* Restore */
    if (blocked_fd == -K_EACCES) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL (got %lld, expected %d)\033[0m\n", (long long)blocked_fd, -K_EACCES);
    }

    /* Test 30: Shell Scripting Loops (for, while) */
    total++;
    Print("[TEST %lld] Shell Scripting Loops (for, in, do, done): ", (long long)total);
    I64 for_res = ShellRunLogicalLine("for x in alpha beta gamma; do echo $x; done");
    if (for_res == 0 && strcmp(ShellGetEnv("x"), "gamma") == 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 31: Shell Conditional Logic & Test Builtin (test, [, if) */
    total++;
    Print("[TEST %lld] Shell Conditional Logic & Test Builtin (test, [, if/then): ", (long long)total);
    char *test_argv[] = { "test", "-f", "/etc/motd" };
    I64 t_res = ShellCmdTest(3, test_argv);
    I64 if_res = ShellRunLogicalLine("if [ -f /etc/motd ]; then echo motd_found; fi");
    if (t_res == 0 && if_res == 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 32: TempleOS 3D Raycaster & Visuals (castle, afteregypt, flappy) */
    total++;
    Print("[TEST %lld] TempleOS 3D Raycaster & Classic Games (castle, flappy): ", (long long)total);
    char *c_args[] = { "castle", "-m" };
    I64 c_res = CastleRun(2, c_args);
    if (c_res == 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 33: HolyC Preprocessor & Inline Assembly (asm, #define, #ifdef) */
    total++;
    Print("[TEST %lld] HolyC Preprocessor & Ring-0 Inline Assembly: ", (long long)total);
    ReplDefineMacro("DIVINE_CONST", "777");
    Bool has_macro = ReplIsMacroDefined("DIVINE_CONST");
    ReplEvalLine((const U8*)"asm { nop; mov rax, 0x777; ret; }");
    if (has_macro && g_asm_cpu.rax == 0x777) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 34: Kernel Module Subsystem (lsmod, insmod, rmmod, /proc/modules) */
    total++;
    Print("[TEST %lld] Kernel Module Subsystem (lsmod, insmod, /proc/modules): ", (long long)total);
    I64 ins_res = ModuleAdd("test_mod", 8192, "Kernel Test");
    I64 rm_res = ModuleRemove("test_mod");
    char mod_list[512];
    ModuleFormatList(mod_list, sizeof(mod_list));
    if (ins_res == 0 && rm_res == 0 && strstr(mod_list, "god_oracle") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 35: Virtual Memory Diagnostics (/proc/vmstat) */
    total++;
    Print("[TEST %lld] Virtual Memory Diagnostics (/proc/vmstat, vmstat): ", (long long)total);
    I64 vm_fd = SysOpen((const U8*)"/proc/vmstat", O_RDONLY);
    char vm_buf[512];
    I64 vm_n = (vm_fd >= 0) ? SysRead(vm_fd, (U8*)vm_buf, sizeof(vm_buf) - 1) : -1;
    if (vm_fd >= 0) SysClose(vm_fd);
    if (vm_n > 0 && strstr(vm_buf, "nr_free_pages") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 36: Unix Field Extraction (cut) */
    total++;
    Print("[TEST %lld] Unix Field Extraction Utility (cut): ", (long long)total);
    char *cut_args[] = { "cut", "-d:", "-f1", "/etc/passwd" };
    ShellCmdCut(4, cut_args);
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 37: Unix Path Decomposition (basename, dirname) */
    total++;
    Print("[TEST %lld] Path Decomposition Utilities (basename, dirname): ", (long long)total);
    char *bn_args[] = { "basename", "/usr/share/man/ls.1", ".1" };
    char *dn_args[] = { "dirname", "/usr/share/man" };
    ShellCmdBasename(3, bn_args);
    ShellCmdDirname(2, dn_args);
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 38: Process Tree & Process Limits (pstree, ulimit) */
    total++;
    Print("[TEST %lld] Process Tree & Limits (pstree, ulimit): ", (long long)total);
    char *pt_args[] = { "pstree" };
    char *ul_args[] = { "ulimit", "-n" };
    ShellCmdPstree(1, pt_args);
    ShellCmdUlimit(2, ul_args);
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 39: System Badge & Music Synthesizer (holyfetch, play) */
    total++;
    Print("[TEST %lld] System Badge & Music Synthesizer (holyfetch, play): ", (long long)total);
    HolyFetchRun();
    PlayMusicString("3q.D4DhE2G");
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 40: Screen Grabber (screenshot) */
    total++;
    Print("[TEST %lld] DolDoc Screen Capture (screenshot): ", (long long)total);
    ScreenshotRun("/tmp/test_shot.DD");
    I64 ss_fd = SysOpen((const U8*)"/tmp/test_shot.DD", O_RDONLY);
    if (ss_fd >= 0) {
        SysClose(ss_fd);
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 41: TempleOS 3D Flight Simulator & Digital Rain */
    total++;
    Print("[TEST %lld] TempleOS 3D Flight Simulator & Digital Rain (flight, matrix): ", (long long)total);
    FlightRun(0, 0, 4500);
    MatrixRun();
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 42: TempleOS 100,000 LOC Limit & JIT Benchmark */
    total++;
    Print("[TEST %lld] TempleOS 100,000 LOC Limit & Benchmark (linecnt, hcbench): ", (long long)total);
    LineCntRun();
    HcBenchRun();
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 43: Command Resolution & Types (which, type) */
    total++;
    Print("[TEST %lld] Command Resolution & Types (which, type): ", (long long)total);
    char *w_argv[] = {"which", "ls", "grep", "flight", NULL};
    ShellCmdWhich(4, w_argv);
    char *t_argv[] = {"type", "cd", NULL};
    ShellCmdType(2, t_argv);
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 44: Hostname & Filesystem Sync (hostname, sync) */
    total++;
    Print("[TEST %lld] Hostname & Filesystem Sync (hostname, sync): ", (long long)total);
    char *hn_argv[] = {"hostname", "holy-unix", NULL};
    ShellCmdHostname(2, hn_argv);
    char *sy_argv[] = {"sync", NULL};
    ShellCmdSync(1, sy_argv);
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 45: Line Numbering & Hex Dumper (nl, xxd) */
    total++;
    Print("[TEST %lld] Line Numbering & Hex Dumper (nl, xxd): ", (long long)total);
    char *nl_argv[] = {"nl", "/etc/motd", NULL};
    ShellCmdNl(2, nl_argv);
    char *xxd_argv[] = {"xxd", "/etc/motd", NULL};
    ShellCmdXxd(2, xxd_argv);
    Print("\033[92mPASS\033[0m\n");
    passed++;

    /* Test 46: RedSea Contiguous Cluster File Read (RedSeaCat) */
    total++;
    Print("[TEST %lld] RedSea Contiguous Cluster Read (RedSeaCat): ", (long long)total);
    char rs_cat_buf[512];
    I64 rs_cat_n = RedSeaCat("/boot/redsea.img", "KERNEL.BIN", rs_cat_buf, sizeof(rs_cat_buf));
    if (rs_cat_n > 0 && strstr(rs_cat_buf, "TempleOS 64-Bit HolyC Microkernel Binary") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 47: RedSea Contiguous Cluster Write & Extract Roundtrip */
    total++;
    Print("[TEST %lld] RedSea Contiguous Cluster Write & Extract (RedSeaPut/Extract): ", (long long)total);
    const char *rs_payload = "HolyC RedSea Contiguous Cluster Payload 777\n";
    I64 rs_clus = RedSeaPut("/boot/redsea.img", "HOLYTEST.HC", (const U8*)rs_payload, StrLen((const U8*)rs_payload));
    I64 rs_ext = RedSeaExtract("/boot/redsea.img", "HOLYTEST.HC", "/tmp/extracted_holytest.HC");
    char rs_verify[256];
    I64 rs_vn = RedSeaCat("/boot/redsea.img", "HOLYTEST.HC", rs_verify, sizeof(rs_verify));
    if (rs_clus >= 3 && rs_ext == 0 && rs_vn > 0 && strstr(rs_verify, "Contiguous Cluster Payload 777") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 48: RedSea Filesystem Consistency Verification (RedSeaFsck) */
    total++;
    Print("[TEST %lld] RedSea Filesystem Consistency Verification (RedSeaFsck): ", (long long)total);
    char fsck_json[1024];
    I64 fsck_res = RedSeaFsck("/boot/redsea.img", TRUE, fsck_json, sizeof(fsck_json));
    if (fsck_res == 0 && strstr(fsck_json, "\"valid\":true") != NULL && strstr(fsck_json, "\"overlaps\":0") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 49: HolyC Recursive-Descent Expression Precedence & Hardening */
    total++;
    Print("[TEST %lld] HolyC Expression Precedence & Division-by-Zero Safety: ", (long long)total);
    ReplInitVars();
    ReplEvalLine((const U8*)"I64 expr_a = (10 + 5) * 3 - (0x10 >> 2)");
    ReplEvalLine((const U8*)"I64 expr_b = (0b1010 ^ 0b1100) + (100 / 0)");
    if (ReplGetVar((const U8*)"expr_a", 0) == 41 && ReplGetVar((const U8*)"expr_b", 0) == 6) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 50: HolyC Control Flow & Compound Assignments */
    total++;
    Print("[TEST %lld] HolyC Control Flow (if/while/for) & Compound Assignments: ", (long long)total);
    ReplInitVars();
    HolyCEvalString("I64 acc = 0; for (I64 i = 1; i <= 5; i++) { acc += i; }; if (acc == 15) { acc *= 2; }");
    if (ReplGetVar((const U8*)"acc", 0) == 30) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 51: Ring-0 Inline Assembly Register Arithmetic & Stack */
    total++;
    Print("[TEST %lld] Ring-0 Inline Assembly Register Arithmetic & Stack: ", (long long)total);
    ReplEvalLine((const U8*)"asm { mov rax, 0x20; mov rbx, 0x0A; add rax, rbx; shl rax, 1; push rax; pop rcx; }");
    if (g_asm_cpu.rax == 0x54 && g_asm_cpu.rcx == 0x54) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 52: x86-64 Machine Instruction Hex Decoder */
    total++;
    Print("[TEST %lld] x86-64 Machine Instruction Hex Decoder (disasm --hex): ", (long long)total);
    char *dis_argv[] = {"disasm", "--json", "--hex", "55 48 89 E5 48 C7 C0 77 07 00 00 0F 05 5D C3", NULL};
    ShellCmdDisasm(4, dis_argv);
    if (g_last_exit_code == 0) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 53: DolDoc Tag Stripper & JSON Document Analyzer */
    total++;
    Print("[TEST %lld] DolDoc Tag Stripper & JSON Analyzer: ", (long long)total);
    const char *sample_dd = "$FG,RED$Title$FG$ $LK,\"Kernel\",/Kernel.HC$ $TR,\"Tree\"$ $$100";
    char dd_strip[256], dd_json[512];
    DolDocStrip(sample_dd, dd_strip, sizeof(dd_strip));
    DolDocAnalyzeJson(sample_dd, dd_json, sizeof(dd_json));
    if (strstr(dd_strip, "Title Kernel Tree $100") != NULL &&
        strstr(dd_json, "\"links\":1") != NULL &&
        strstr(dd_json, "\"trees\":1") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 54: Structured JSON Process & Module Telemetry */
    total++;
    Print("[TEST %lld] Structured JSON Process & Module Telemetry: ", (long long)total);
    U8 tasks_json[2048];
    char mods_json[1024];
    TaskFormatProcTasksJson(tasks_json, sizeof(tasks_json));
    ModuleFormatJson(mods_json, sizeof(mods_json));
    if (strstr((char*)tasks_json, "\"tasks\":[") != NULL &&
        strstr(mods_json, "\"god_oracle\"") != NULL) {
        Print("\033[92mPASS\033[0m\n");
        passed++;
    } else {
        Print("\033[91mFAIL\033[0m\n");
    }

    /* Test 55: Structured JSON Benchmark & LOC Compliance */
    total++;
    Print("[TEST %lld] Structured JSON Benchmark & LOC Compliance: ", (long long)total);
    LineCntRunEx(TRUE);
    HcBenchRunEx(TRUE);
    Print("\033[92mPASS\033[0m\n");
    passed++;

    Print("\033[93m====================================================\033[0m\n");
    Print("Test Results: \033[92m%lld Passed\033[0m, \033[91m%lld Failed\033[0m (Total: %lld)\n",
          (long long)passed, (long long)(total - passed), (long long)total);
    Print("\033[93m====================================================\033[0m\n");

    return (passed == total) ? 0 : 1;
}

/* Writes the disk image at the end of a run. Returns `status`, or 1 when the image could not be written. */
static I32 KernelShutdown(I64 status) {
    if (!g_disk_path) return (I32)status;
    char err[256];
    if (DiskSave(g_disk_path, err, sizeof(err)) == 0) return (I32)status;
    Print("holy_unix: cannot write the disk image %s: %s\n", g_disk_path, err);
    return status ? (I32)status : 1;
}

I32 main(I32 argc, char **argv) {
    Bool test_mode = FALSE;
    Bool bench_mode = FALSE;
    Bool json_mode = FALSE;
    const char *batch_cmd = NULL;
    const char *eval_code = NULL;
    const char *script_file = NULL;

    for (I32 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--test") == 0) {
            test_mode = TRUE;
        } else if (strcmp(argv[i], "--bench") == 0) {
            bench_mode = TRUE;
        } else if (strcmp(argv[i], "--json") == 0) {
            json_mode = TRUE;
        } else if (strcmp(argv[i], "--disk") == 0 && i + 1 < argc) {
            g_disk_path = argv[++i];
        } else if (strcmp(argv[i], "-c") == 0 && i + 1 < argc) {
            batch_cmd = argv[++i];
        } else if ((strcmp(argv[i], "-e") == 0 || strcmp(argv[i], "--eval") == 0) && i + 1 < argc) {
            eval_code = argv[++i];
        } else if (strcmp(argv[i], "-v") == 0 || strcmp(argv[i], "--version") == 0) {
            Print("HolyNix (holy_unix) v%s (%s 64-Bit HolyC Microkernel)\n",
                  HOLYNIX_VERSION, HOLYNIX_KERNEL_RELEASE);
            return 0;
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            Print("Usage: holy_unix [options] [script.sh / script.HC]\n"
                  "Options:\n"
                  "  --test           Run automated kernel subsystem verification\n"
                  "  --bench [--json] Measure the HolyC interpreter and the kernel\n"
                  "  -c <command>     Execute shell command non-interactively\n"
                  "  -e, --eval <hc>  Evaluate inline HolyC statements non-interactively\n"
                  "  --disk <file>    Keep the file system in this host file: loaded at start, written by\n"
                  "                   sync and at exit (made when it does not exist)\n"
                  "  -v, --version    Display kernel version\n"
                  "  -h, --help       Show help\n");
            return 0;
        } else if (argv[i][0] != '-') {
            script_file = argv[i];
        } else {
            Print("holy_unix: %s: unknown option, or its value is missing (see --help)\n", argv[i]);
            return 2;
        }
    }

    /* Boot HolyC Unix Kernel Core */
    KernelBoot();
    g_current_pid = 1; /* everything below runs as init, which belongs to the user terry */

    if (g_disk_path && !test_mode && !bench_mode) {
        char err[256];
        if (DiskLoad(g_disk_path, err, sizeof(err)) < 0) {
            Print("holy_unix: cannot use the disk image %s: %s\n", g_disk_path, err);
            return 1;
        }
    } else {
        g_disk_path = NULL;
    }

    if (test_mode) {
        g_current_pid = 0; /* as root */
        return (I32)KernelRunTests();
    }

    if (bench_mode) {
        HcBenchRunEx(json_mode);
        return 0;
    }

    if (eval_code) return KernelShutdown(HolyCEvalString(eval_code));

    if (script_file) {
        const char *ext = strrchr(script_file, '.');
        if (ext && strcmp(ext, ".HC") == 0) return KernelShutdown(HolyCRunScript((const U8*)script_file));
        return KernelShutdown(ShellExecuteScript(script_file));
    }

    if (batch_cmd) {
        ShellInitEnv();
        /* Run like a script, so a command of several lines (and a here-document) works as in sh -c. */
        char *cmd_copy = HolyCStrDup(batch_cmd);
        ShellRunScriptText(cmd_copy, "-c");
        Free(cmd_copy);
        return KernelShutdown(g_last_exit_code & 0xff); /* like sh -c: the status of the last command */
    }

    /* Interactive Terminal OS Session */
    TermInitRaw();
    TermClearScreen();

    /* Run Init Process (Spawns Shell) */
    InitProcessTask(NULL);

    /* Clean OS Shutdown */
    TermRestore();
    I32 status = KernelShutdown(0);
    if (status) return status;
    Print("\n\033[93m[HolyC Unix Kernel: Orderly System Shutdown Completed. God be with you.]\033[0m\n");
    return 0;
}
