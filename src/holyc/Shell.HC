/*
 * HolyC Unix Kernel - Interactive Unix Shell: "holysh" (Shell.HC)
 * Command parser, pipelines, redirection, environment expansion, and built-in Unix utilities.
 */

#ifndef SHELL_HC
#define SHELL_HC

#include "Types.HC"
#include "VFS.HC"
#include "Task.HC"
#include "Syscall.HC"
#include "Terminal.HC"
#include "GodWords.HC"
#include "Editor.HC"
#include "HolyC_Repl.HC"

#define MAX_ARGS 32
#define MAX_ENV_VARS 64

class CEnvVar {
    char key[64];
    char val[MAX_PATH_LEN];
};

static CEnvVar g_env_vars[MAX_ENV_VARS];
static I64 g_env_count = 0;
static I64 g_last_exit_code = 0;
static U8 g_oldpwd[MAX_PATH_LEN] = "/home/terry";

/* Command substitution nesting ($(...) inside $(...)), capped so a runaway expansion cannot exhaust the stack. */
#define MAX_SUBST_DEPTH 8
static I64 g_subst_depth = 0;
/* Number of command substitutions run so far; an assignment-only command keeps their exit status. */
static I64 g_subst_count = 0;
/* Set when an expansion fails (bad arithmetic, nesting too deep); the command is then not run. */
static Bool g_expand_failed = FALSE;
/*
 * Where the console stream (Print: messages and diagnostics, the shell's standard error) goes while a command
 * runs with 2> redirection: ERR_TERMINAL (unchanged), ERR_TO_FD (a task file descriptor) or ERR_TO_STDOUT (2>&1).
 */
#define ERR_TERMINAL  0
#define ERR_TO_FD     1
#define ERR_TO_STDOUT 2
static I64 g_err_mode = ERR_TERMINAL;
static I64 g_err_fd = -1;

static U0 ShellErrHook(const char *text, I64 len) {
    if (g_err_mode == ERR_TO_FD && g_err_fd >= 0) SysWrite(g_err_fd, (const U8*)text, len);
    else if (g_err_mode == ERR_TO_STDOUT) SysWrite(STDOUT_FILENO, (const U8*)text, len);
}

/*
 * Results that unwind through the command runners instead of being exit statuses: exit (leave the shell),
 * and break / continue (leave or restart the innermost loop).
 */
#define SHELL_EXIT     -999
#define SHELL_BREAK    -998
#define SHELL_CONTINUE -997
#define SHELL_RETURN   -996
#define SHELL_IS_JUMP(r) ((r) >= SHELL_EXIT && (r) <= SHELL_RETURN)
/* Number of for/while/until loops being run, so break and continue know whether they are inside one. */
static I64 g_loop_depth = 0;

/* Shell functions: name() { body; } or function name { body; } */
#define MAX_SHELL_FUNCS 32
#define MAX_FUNC_DEPTH 64
class CShellFunc {
    char name[32];
    char body[1024];
};
static CShellFunc g_funcs[MAX_SHELL_FUNCS];
static I64 g_func_count = 0;
static I64 g_func_depth = 0;

/* Depth of for/while/if bodies being run; their commands are not added to the history again. */
static I64 g_compound_depth = 0;

I64 ShellExecuteCommand(I64 argc, char **argv);
I64 ShellExecuteCommandLine(char *line);
static I64 ShellRunScriptText(char *buf, const char *name);
static I64 ShellCallFunction(I64 idx, I64 argc, char **argv);
static I64 ShellRunBody(char *body);

#define MAX_ALIASES 32

class CAlias {
    char name[32];
    char value[128];
    Bool active;
};

static CAlias g_aliases[MAX_ALIASES];
static I64 g_alias_count = 0;

U0 ShellSetAlias(const char *name, const char *val) {
    if (!name || !*name || !val) return;
    for (I64 i = 0; i < g_alias_count; ++i) {
        if (g_aliases[i].active && strcmp(g_aliases[i].name, name) == 0) {
            strncpy(g_aliases[i].value, val, sizeof(g_aliases[i].value) - 1);
            return;
        }
    }
    for (I64 i = 0; i < MAX_ALIASES; ++i) {
        if (!g_aliases[i].active) {
            strncpy(g_aliases[i].name, name, sizeof(g_aliases[i].name) - 1);
            strncpy(g_aliases[i].value, val, sizeof(g_aliases[i].value) - 1);
            g_aliases[i].active = TRUE;
            if (i >= g_alias_count) g_alias_count = i + 1;
            return;
        }
    }
}

const char *ShellGetAlias(const char *name) {
    if (!name || !*name) return NULL;
    for (I64 i = 0; i < g_alias_count; ++i) {
        if (g_aliases[i].active && strcmp(g_aliases[i].name, name) == 0) {
            return g_aliases[i].value;
        }
    }
    return NULL;
}

U0 ShellRemoveAlias(const char *name) {
    if (!name) return;
    for (I64 i = 0; i < g_alias_count; ++i) {
        if (g_aliases[i].active && strcmp(g_aliases[i].name, name) == 0) {
            g_aliases[i].active = FALSE;
            return;
        }
    }
}

U0 ShellInitAliases() {
    static Bool initialized = FALSE;
    if (initialized) return;
    initialized = TRUE;
    ShellSetAlias("ll", "ls -l");
    ShellSetAlias("la", "ls -a");
    ShellSetAlias("cls", "clear");
    ShellSetAlias("h", "history");
    ShellSetAlias("..", "cd ..");
    ShellSetAlias("godword", "god 1");
}

U0 ShellSetEnv(const char *key, const char *val) {
    if (!key || !*key) return;
    for (I64 i = 0; i < g_env_count; ++i) {
        if (strcmp(g_env_vars[i].key, key) == 0) {
            if (val) StrNCpy((U8*)g_env_vars[i].val, (const U8*)val, MAX_PATH_LEN - 1);
            else g_env_vars[i].val[0] = '\0';
            return;
        }
    }
    if (g_env_count < MAX_ENV_VARS) {
        StrNCpy((U8*)g_env_vars[g_env_count].key, (const U8*)key, 63);
        if (val) StrNCpy((U8*)g_env_vars[g_env_count].val, (const U8*)val, MAX_PATH_LEN - 1);
        else g_env_vars[g_env_count].val[0] = '\0';
        g_env_count++;
    }
}

const char *ShellGetEnv(const char *key) {
    if (!key) return NULL;
    CTask *t = TaskGetCurrent();
    if (strcmp(key, "?") == 0) {
        static char code_buf[16];
        snprintf(code_buf, sizeof(code_buf), "%lld", (long long)g_last_exit_code);
        return code_buf;
    }
    if (strcmp(key, "PWD") == 0) {
        return t ? (const char*)t->cwd : "/";
    }
    if (strcmp(key, "OLDPWD") == 0) {
        return (const char*)g_oldpwd;
    }
    for (I64 i = 0; i < g_env_count; ++i) {
        if (strcmp(g_env_vars[i].key, key) == 0) {
            return g_env_vars[i].val;
        }
    }
    return NULL;
}

U0 ShellUnsetEnv(const char *key) {
    if (!key) return;
    for (I64 i = 0; i < g_env_count; ++i) {
        if (strcmp(g_env_vars[i].key, key) == 0) {
            for (I64 j = i; j + 1 < g_env_count; ++j) g_env_vars[j] = g_env_vars[j + 1];
            g_env_count--;
            return;
        }
    }
}

U0 ShellInitEnv() {
    ShellInitAliases();
    if (g_env_count > 0) return;
    ShellSetEnv("USER", "terry");
    ShellSetEnv("HOME", "/home/terry");
    ShellSetEnv("SHELL", "/bin/holysh");
    ShellSetEnv("PATH", "/bin:/usr/bin");
    ShellSetEnv("TERM", "xterm-256color");
    ShellSetEnv("OS", "HolyC-Unix");
    ShellSetEnv("ARCH", "x86_64");
    ShellSetEnv("EDITOR", "ed");
}

static inline U0 ShellPrintOut(const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    SysWrite(STDOUT_FILENO, (const U8*)buf, strlen(buf));
}

/*
 * Built-in Command: ls
 */
U0 ShellCmdLs(I64 argc, char **argv) {
    CTask *t = TaskGetCurrent();
    const U8 *target_path = ".";
    Bool opt_l = FALSE;
    Bool opt_a = FALSE;

    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] == '-') {
            for (I64 j = 1; argv[i][j]; ++j) {
                if (argv[i][j] == 'l') opt_l = TRUE;
                if (argv[i][j] == 'a') opt_a = TRUE;
            }
        } else {
            target_path = (const U8*)argv[i];
        }
    }

    I64 inum = VFSResolvePath(target_path, t ? t->cwd : (const U8*)"/");
    if (inum < 0) {
        Print("ls: cannot access '%s': No such file or directory\n", target_path);
        g_last_exit_code = 2;
        return;
    }

    CVFSInode *node = VFSGetInode(inum);
    if (!node) return;

    if (node->type != VFS_DIRECTORY) {
        /* Single file */
        Print("%s\n", node->name);
        return;
    }

    for (I64 i = 0; i < node->num_children; ++i) {
        I64 cinum = node->children[i];
        CVFSInode *child = VFSGetInode(cinum);
        if (!child) continue;

        if (!opt_a && child->name[0] == '.') continue;

        if (opt_l) {
            char type_char = '-';
            const char *color_code = "\033[0m";
            if (child->type == VFS_DIRECTORY) { type_char = 'd'; color_code = "\033[96m"; }
            else if (child->type == VFS_CHARDEV) { type_char = 'c'; color_code = "\033[93m"; }
            else if (child->type == VFS_PIPE) { type_char = 'p'; color_code = "\033[95m"; }
            else if (child->type == VFS_PROC) { type_char = 'r'; color_code = "\033[92m"; }
            else if (StrFind(child->name, (const U8*)".HC") != NULL) { color_code = "\033[92m"; }

            Print("%crwxr-xr-x  1 terry  wheel %6lld Oct 24 %s%s\033[0m\n",
                  type_char, (long long)child->size, color_code, child->name);
        } else {
            const char *color_code = "\033[0m";
            if (child->type == VFS_DIRECTORY) color_code = "\033[96m";
            else if (child->type == VFS_CHARDEV) color_code = "\033[93m";
            else if (child->type == VFS_PIPE) color_code = "\033[95m";
            else if (StrFind(child->name, (const U8*)".HC") != NULL) color_code = "\033[92m";

            Print("%s%s\033[0m  ", color_code, child->name);
        }
    }
    if (!opt_l) Print("\n");
}

/*
 * Built-in Command: cat
 */
U0 ShellCmdCat(I64 argc, char **argv) {
    if (argc < 2) {
        /* Read from STDIN */
        U8 buf[256];
        I64 n;
        while ((n = SysRead(STDIN_FILENO, buf, sizeof(buf) - 1)) > 0) {
            buf[n] = '\0';
            SysWrite(STDOUT_FILENO, buf, n);
        }
        return;
    }

    for (I64 i = 1; i < argc; ++i) {
        I64 fd = SysOpen((const U8*)argv[i], O_RDONLY);
        if (fd < 0) {
            Print("cat: %s: No such file or directory\n", argv[i]);
            g_last_exit_code = 1;
            continue;
        }

        U8 buf[1024];
        I64 n;
        while ((n = SysRead(fd, buf, sizeof(buf) - 1)) > 0) {
            buf[n] = '\0';
            SysWrite(STDOUT_FILENO, buf, n);
        }
        SysClose(fd);
    }
}

/*
 * Built-in Command: echo
 */
U0 ShellCmdEcho(I64 argc, char **argv) {
    Bool newline = TRUE;
    I64 start = 1;
    if (argc > 1 && StrCmp((const U8*)argv[1], "-n") == 0) {
        newline = FALSE;
        start = 2;
    }

    for (I64 i = start; i < argc; ++i) {
        const char *arg = argv[i]; /* already expanded by the shell */

        SysWrite(STDOUT_FILENO, (const U8*)arg, StrLen((const U8*)arg));
        if (i + 1 < argc) {
            SysWrite(STDOUT_FILENO, (const U8*)" ", 1);
        }
    }
    if (newline) SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: ps
 */
U0 ShellCmdPs(I64 argc, char **argv) {
    Bool json_mode = FALSE;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) json_mode = TRUE;
    }
    U8 buf[4096];
    I64 n = json_mode ? TaskFormatProcTasksJson(buf, sizeof(buf)) : TaskFormatProcTasks(buf, sizeof(buf));
    if (n > 0) {
        ShellPrintOut("%s", buf);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: cd
 */
U0 ShellCmdCd(I64 argc, char **argv) {
    CTask *t = TaskGetCurrent();
    U8 current_dir[MAX_PATH_LEN];
    if (t) StrNCpy(current_dir, t->cwd, MAX_PATH_LEN - 1);
    else StrCpy(current_dir, "/");

    const char *target = "/home/terry";
    if (argc < 2) {
        target = "/home/terry";
    } else if (strcmp(argv[1], "~") == 0) {
        target = "/home/terry";
    } else if (strcmp(argv[1], "-") == 0) {
        target = (const char*)g_oldpwd;
        Print("%s\n", target);
    } else {
        target = argv[1];
    }

    if (SysChdir((const U8*)target) < 0) {
        Print("cd: %s: No such file or directory\n", target);
        g_last_exit_code = 1;
    } else {
        StrNCpy(g_oldpwd, current_dir, MAX_PATH_LEN - 1);
        g_last_exit_code = 0;
    }
}

/*
 * Built-in Command: pwd
 */
U0 ShellCmdPwd(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    CTask *t = TaskGetCurrent();
    ShellPrintOut("%s\n", t ? (const char*)t->cwd : "/");
}

/*
 * Built-in Command: mkdir
 */
U0 ShellCmdMkdir(I64 argc, char **argv) {
    if (argc < 2) {
        Print("mkdir: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        if (SysMkdir((const U8*)argv[i]) < 0) {
            Print("mkdir: cannot create directory '%s'\n", argv[i]);
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: touch
 */
U0 ShellCmdTouch(I64 argc, char **argv) {
    if (argc < 2) {
        Print("touch: missing file operand\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        I64 fd = SysOpen((const U8*)argv[i], O_CREAT | O_WRONLY);
        if (fd >= 0) SysClose(fd);
        else {
            Print("touch: cannot touch '%s'\n", argv[i]);
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: rm
 */
U0 ShellCmdRm(I64 argc, char **argv) {
    if (argc < 2) {
        Print("rm: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] == '-') continue;
        if (SysUnlink((const U8*)argv[i]) < 0) {
            Print("rm: cannot remove '%s'\n", argv[i]);
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: cp
 */
U0 ShellCmdCp(I64 argc, char **argv) {
    if (argc < 3) {
        Print("Usage: cp <source> <dest>\n");
        g_last_exit_code = 1;
        return;
    }
    I64 src_fd = SysOpen((const U8*)argv[1], O_RDONLY);
    if (src_fd < 0) {
        Print("cp: cannot open '%s'\n", argv[1]);
        g_last_exit_code = 1;
        return;
    }
    I64 dst_fd = SysOpen((const U8*)argv[2], O_CREAT | O_WRONLY | O_TRUNC);
    if (dst_fd < 0) {
        Print("cp: cannot create '%s'\n", argv[2]);
        SysClose(src_fd);
        g_last_exit_code = 1;
        return;
    }

    U8 buf[1024];
    I64 n;
    while ((n = SysRead(src_fd, buf, sizeof(buf))) > 0) {
        SysWrite(dst_fd, buf, n);
    }
    SysClose(src_fd);
    SysClose(dst_fd);
}

/*
 * Built-in Command: mv
 */
U0 ShellCmdMv(I64 argc, char **argv) {
    if (argc < 3) {
        Print("Usage: mv <source> <dest>\n");
        g_last_exit_code = 1;
        return;
    }
    g_last_exit_code = 0;
    ShellCmdCp(argc, argv);
    if (g_last_exit_code != 0) return; /* the copy failed: keep the source */
    if (SysUnlink((const U8*)argv[1]) < 0) {
        Print("mv: cannot remove '%s'\n", argv[1]);
        g_last_exit_code = 1;
    }
}

/*
 * Built-in Command: kill
 */
U0 ShellCmdKill(I64 argc, char **argv) {
    if (argc < 2) {
        Print("Usage: kill [-sig] <pid>\n");
        g_last_exit_code = 1;
        return;
    }
    I64 sig = SIGTERM;
    I64 pid_idx = 1;
    if (argv[1][0] == '-') {
        sig = atoll(&argv[1][1]);
        pid_idx = 2;
    }
    if (pid_idx < argc) {
        I64 pid = atoll(argv[pid_idx]);
        if (SysKill(pid, sig) < 0) {
            Print("kill: (%lld) - No such process\n", (long long)pid);
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: uname
 */
U0 ShellCmdUname(I64 argc, char **argv) {
    Bool all = FALSE;
    Bool json_mode = FALSE;
    for (I64 i = 1; i < argc; ++i) {
        if (StrCmp((const U8*)argv[i], "-a") == 0) all = TRUE;
        else if (StrCmp((const U8*)argv[i], "--json") == 0) json_mode = TRUE;
    }

    if (json_mode) {
        ShellPrintOut("{\"sysname\":\"HolyC-Unix\",\"nodename\":\"%s\",\"release\":\"%s\","
                      "\"version\":\"%s\",\"machine\":\"x86_64\",\"os\":\"GNU/TempleOS\"}\n",
                      g_sysctl_hostname, HOLYNIX_KERNEL_RELEASE, HOLYNIX_VERSION);
    } else if (all) {
        ShellPrintOut("HolyC-Unix %s %s Darwin arm64 HolyC-Compiler-v0.3.0 GNU/TempleOS\n",
                      g_sysctl_hostname, HOLYNIX_KERNEL_RELEASE);
    } else {
        ShellPrintOut("HolyC-Unix\n");
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: uptime
 */
U0 ShellCmdUptime(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    I64 sec = KernelGetUptimeSec();
    I64 mins = (sec / 60) % 60;
    I64 hours = (sec / 3600);
    I64 secs = sec % 60;
    ShellPrintOut(" %02lld:%02lld:%02lld up %lld seconds, %lld ticks, load average: 0.08, 0.02, 0.01\n",
          (long long)hours, (long long)mins, (long long)secs,
          (long long)sec, (long long)KernelGetTicks());
}

/*
 * Built-in Command: whoami
 */
U0 ShellCmdWhoami(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    CTask *t = TaskGetCurrent();
    ShellPrintOut("%s\n", (t && t->uid == 0) ? "root" : (t && t->uid == 777 ? "god" : "terry"));
}

/*
 * Built-in Command: id
 */
U0 ShellCmdId(I64 argc, char **argv) {
    CTask *t = TaskGetCurrent();
    const char *u = "terry";
    if (argc > 1) {
        u = argv[1];
    } else if (t) {
        if (t->uid == 0) u = "root";
        else if (t->uid == 777) u = "god";
    }

    if (strcmp(u, "root") == 0) {
        ShellPrintOut("uid=0(root) gid=0(root) groups=0(root),10(wheel)\n");
    } else if (strcmp(u, "god") == 0) {
        ShellPrintOut("uid=777(god) gid=777(god) groups=777(god),1000(terry)\n");
    } else {
        ShellPrintOut("uid=1000(terry) gid=1000(terry) groups=1000(terry),10(wheel),100(users)\n");
    }
}

/*
 * Built-in Command: groups
 */
U0 ShellCmdGroups(I64 argc, char **argv) {
    CTask *t = TaskGetCurrent();
    const char *u = "terry";
    if (argc > 1) {
        u = argv[1];
    } else if (t && t->uid == 0) {
        u = "root";
    }

    if (strcmp(u, "root") == 0) {
        ShellPrintOut("root wheel\n");
    } else {
        ShellPrintOut("terry wheel users divine\n");
    }
}

/*
 * Built-in Command: su
 */
U0 ShellCmdSu(I64 argc, char **argv) {
    CTask *t = TaskGetCurrent();
    const char *u = (argc > 1) ? argv[1] : "root";

    if (strcmp(u, "root") == 0) {
        if (t) { t->uid = 0; t->gid = 0; }
        ShellSetEnv("USER", "root");
        ShellSetEnv("HOME", "/root");
        ShellPrintOut("Switched to superuser root (UID 0)\n");
    } else if (strcmp(u, "terry") == 0) {
        if (t) { t->uid = 1000; t->gid = 1000; }
        ShellSetEnv("USER", "terry");
        ShellSetEnv("HOME", "/home/terry");
        ShellPrintOut("Switched to user terry (UID 1000)\n");
    } else if (strcmp(u, "god") == 0) {
        if (t) { t->uid = 777; t->gid = 777; }
        ShellSetEnv("USER", "god");
        ShellSetEnv("HOME", "/home/god");
        ShellPrintOut("Switched to user god (UID 777)\n");
    } else {
        ShellPrintOut("su: user '%s' does not exist\n", u);
        g_last_exit_code = 1;
        return;
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: sudo
 */
I64 ShellCmdSudo(I64 argc, char **argv) {
    if (argc < 2) {
        ShellPrintOut("usage: sudo command [args...]\n");
        g_last_exit_code = 1;
        return 1;
    }
    CTask *t = TaskGetCurrent();
    I64 saved_uid = t ? t->uid : 1000;
    I64 saved_gid = t ? t->gid : 1000;

    if (t) {
        t->uid = 0;
        t->gid = 0;
    }

    I64 res = ShellExecuteCommand(argc - 1, argv + 1);

    if (t) {
        t->uid = saved_uid;
        t->gid = saved_gid;
    }
    return res;
}

/*
 * Built-in Command: passwd
 */
U0 ShellCmdPasswd(I64 argc, char **argv) {
    const char *u = (argc > 1) ? argv[1] : "terry";
    ShellPrintOut("passwd: password updated successfully for %s\n", u);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: stty
 */
U0 ShellCmdStty(I64 argc, char **argv) {
    if (argc > 1) {
        if (strcmp(argv[1], "size") == 0) {
            ShellPrintOut("24 80\n");
            g_last_exit_code = 0;
            return;
        } else if (strcmp(argv[1], "raw") == 0) {
            ShellPrintOut("stty: terminal mode set to raw (-icanon -echo)\n");
            g_last_exit_code = 0;
            return;
        } else if (strcmp(argv[1], "cooked") == 0) {
            ShellPrintOut("stty: terminal mode set to cooked (+icanon +echo)\n");
            g_last_exit_code = 0;
            return;
        } else if (strcmp(argv[1], "echo") == 0) {
            ShellPrintOut("stty: echo enabled\n");
            g_last_exit_code = 0;
            return;
        } else if (strcmp(argv[1], "-echo") == 0) {
            ShellPrintOut("stty: echo disabled\n");
            g_last_exit_code = 0;
            return;
        }
    }

    ShellPrintOut("speed 38400 baud; rows 24; columns 80; line = 0;\n"
                  "intr = ^C; quit = ^\\; erase = ^?; kill = ^U; eof = ^D; eol = <undef>;\n"
                  "-parenb -parodd +cs8 -hupcl +cstopb -cread -clocal -crtscts\n"
                  "-ignbrk -brkint -ignpar -parmrk -inpck -istrip -inlcr -igncr -icrnl\n"
                  "-isig -icanon -iexten -echo -echoe -echok -echonl -noflsh\n");
    g_last_exit_code = 0;
}

/*
 * Built-in Command: test / [
 */
I64 ShellCmdTest(I64 argc, char **argv) {
    if (argc <= 1) {
        g_last_exit_code = 1;
        return 1;
    }

    I64 end_idx = argc - 1;
    if (strcmp(argv[0], "[") == 0) {
        if (strcmp(argv[end_idx], "]") == 0) {
            end_idx--;
        }
    }

    I64 num_args = end_idx;
    if (num_args < 1) {
        g_last_exit_code = 1;
        return 1;
    }

    I64 res = 1;
    CTask *t = TaskGetCurrent();
    const U8 *cwd = t ? t->cwd : (const U8*)"/";

    if (num_args == 1) {
        res = (argv[1][0] != '\0') ? 0 : 1;
    } else if (num_args == 2) {
        const char *op = argv[1];
        const char *arg = argv[2];
        if (strcmp(op, "-f") == 0) {
            I64 inum = VFSResolvePath((const U8*)arg, cwd);
            CVFSInode *inode = VFSGetInode(inum);
            res = (inode && inode->type == VFS_REGULAR) ? 0 : 1;
        } else if (strcmp(op, "-d") == 0) {
            I64 inum = VFSResolvePath((const U8*)arg, cwd);
            CVFSInode *inode = VFSGetInode(inum);
            res = (inode && inode->type == VFS_DIRECTORY) ? 0 : 1;
        } else if (strcmp(op, "-e") == 0) {
            I64 inum = VFSResolvePath((const U8*)arg, cwd);
            res = (inum >= 0) ? 0 : 1;
        } else if (strcmp(op, "-z") == 0) {
            res = (arg[0] == '\0') ? 0 : 1;
        } else if (strcmp(op, "-n") == 0) {
            res = (arg[0] != '\0') ? 0 : 1;
        }
    } else if (num_args == 3) {
        const char *left = argv[1];
        const char *op = argv[2];
        const char *right = argv[3];

        if (strcmp(op, "=") == 0 || strcmp(op, "==") == 0) {
            res = (strcmp(left, right) == 0) ? 0 : 1;
        } else if (strcmp(op, "!=") == 0) {
            res = (strcmp(left, right) != 0) ? 0 : 1;
        } else if (strcmp(op, "-eq") == 0) {
            res = (atoll(left) == atoll(right)) ? 0 : 1;
        } else if (strcmp(op, "-ne") == 0) {
            res = (atoll(left) != atoll(right)) ? 0 : 1;
        } else if (strcmp(op, "-lt") == 0) {
            res = (atoll(left) < atoll(right)) ? 0 : 1;
        } else if (strcmp(op, "-le") == 0) {
            res = (atoll(left) <= atoll(right)) ? 0 : 1;
        } else if (strcmp(op, "-gt") == 0) {
            res = (atoll(left) > atoll(right)) ? 0 : 1;
        } else if (strcmp(op, "-ge") == 0) {
            res = (atoll(left) >= atoll(right)) ? 0 : 1;
        }
    }

    g_last_exit_code = res;
    return res;
}

/*
 * Built-in Commands: man, apropos, whatis
 */
U0 ShellCmdMan(I64 argc, char **argv) {
    if (argc == 2) {
        g_last_exit_code = ManLookup(argv[1], 0);
    } else if (argc >= 3) {
        g_last_exit_code = ManLookup(argv[2], atoi(argv[1]));
    } else {
        Print("What manual page do you want?\n");
        g_last_exit_code = 1;
    }
}

U0 ShellCmdApropos(I64 argc, char **argv) {
    if (argc < 2) {
        Print("apropos what?\n");
        g_last_exit_code = 1;
        return;
    }
    g_last_exit_code = ManApropos(argv[1]);
}

U0 ShellCmdWhatis(I64 argc, char **argv) {
    if (argc < 2) {
        Print("whatis what?\n");
        g_last_exit_code = 1;
        return;
    }
    g_last_exit_code = ManWhatis(argv[1]);
}

/*
 * Built-in Command: curl / fetch
 */
U0 ShellCmdCurl(I64 argc, char **argv) {
    if (argc < 2) {
        Print("curl: try 'curl --help' or 'curl <url>'\n");
        g_last_exit_code = 1;
        return;
    }

    I64 flags = 0;
    const char *url = NULL;
    const char *outfile = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-i") == 0 || strcmp(argv[i], "-v") == 0) {
            flags |= CURL_FLAG_VERBOSE;
        } else if (strcmp(argv[i], "-I") == 0 || strcmp(argv[i], "--head") == 0) {
            flags |= CURL_FLAG_HEAD_ONLY;
        } else if (strcmp(argv[i], "-s") == 0) {
            flags |= CURL_FLAG_SILENT;
        } else if (strcmp(argv[i], "-o") == 0 && i + 1 < argc) {
            outfile = argv[++i];
        } else if (!url) {
            url = argv[i];
        }
    }

    if (!url) {
        Print("curl: no URL specified\n");
        g_last_exit_code = 1;
        return;
    }

    char out_buf[4096];
    I64 n = NetCurl(url, flags, outfile, out_buf, sizeof(out_buf));
    if (n > 0) {
        ShellPrintOut("%s", out_buf);
        g_last_exit_code = 0;
    } else {
        Print("curl: failed to retrieve %s\n", url);
        g_last_exit_code = 1;
    }
}

/*
 * Built-in Commands: castle, afteregypt, flappy, wintile
 */
U0 ShellCmdCastle(I64 argc, char **argv) {
    g_last_exit_code = CastleRun(argc, argv);
}

U0 ShellCmdAfterEgypt(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    AfterEgyptRun();
    g_last_exit_code = 0;
}

U0 ShellCmdFlappy(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    FlappyRun();
    g_last_exit_code = 0;
}

U0 ShellCmdWinTile(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    WinTileRun();
    g_last_exit_code = 0;
}

/*
 * Built-in Command: cut
 */
U0 ShellCmdCut(I64 argc, char **argv) {
    char delim = '\t';
    I64 field = 1;
    const char *file = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strncmp(argv[i], "-d", 2) == 0) {
            if (strlen(argv[i]) > 2) delim = argv[i][2];
            else if (i + 1 < argc) delim = argv[++i][0];
        } else if (strncmp(argv[i], "-f", 2) == 0) {
            if (strlen(argv[i]) > 2) field = atoll(argv[i] + 2);
            else if (i + 1 < argc) field = atoll(argv[++i]);
        } else if (argv[i][0] != '-') {
            file = argv[i];
        }
    }

    I64 fd = STDIN_FILENO;
    if (file) {
        fd = SysOpen((const U8*)file, O_RDONLY);
        if (fd < 0) {
            ShellPrintOut("cut: %s: No such file or directory\n", file);
            g_last_exit_code = 1;
            return;
        }
    }

    char buf[8192];
    I64 n = SysRead(fd, (U8*)buf, sizeof(buf) - 1);
    if (file) SysClose(fd);
    if (n <= 0) return;
    buf[n] = '\0';

    char *cur = buf;
    while (*cur) {
        char *eol = strchr(cur, '\n');
        if (eol) *eol = '\0';

        /* If line does not contain delimiter, POSIX cut prints entire line */
        if (strchr(cur, delim) == NULL) {
            ShellPrintOut("%s\n", cur);
        } else {
            char *line_p = cur;
            I64 f = 1;
            char *val = line_p;
            Bool found_field = FALSE;

            while (*line_p) {
                if (*line_p == delim) {
                    if (f == field) {
                        *line_p = '\0';
                        found_field = TRUE;
                        break;
                    }
                    f++;
                    val = line_p + 1;
                }
                line_p++;
            }
            if (!found_field && f == field) {
                found_field = TRUE;
            }
            if (found_field) {
                ShellPrintOut("%s\n", val);
            } else {
                ShellPrintOut("\n");
            }
        }
        if (eol) cur = eol + 1;
        else break;
    }
    g_last_exit_code = 0;
}

static U0 ExpandCharRange(const char *in, char *out, size_t out_max) {
    if (!in || !out || out_max == 0) return;
    size_t oi = 0;
    size_t ilen = strlen(in);
    for (size_t i = 0; i < ilen && oi + 1 < out_max; ++i) {
        if (i + 2 < ilen && in[i + 1] == '-' && in[i] <= in[i + 2]) {
            char start = in[i];
            char end = in[i + 2];
            for (char c = start; c <= end && oi + 1 < out_max; ++c) {
                out[oi++] = c;
            }
            i += 2;
        } else {
            out[oi++] = in[i];
        }
    }
    out[oi] = '\0';
}

/*
 * Built-in Command: tr
 */
U0 ShellCmdTr(I64 argc, char **argv) {
    if (argc < 2) {
        Print("usage: tr [-d] string1 [string2]\n");
        g_last_exit_code = 1;
        return;
    }
    Bool delete_mode = FALSE;
    const char *s1 = NULL;
    const char *s2 = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-d") == 0) {
            delete_mode = TRUE;
        } else if (!s1) {
            s1 = argv[i];
        } else if (!s2) {
            s2 = argv[i];
        }
    }

    char buf[4096];
    I64 n = SysRead(STDIN_FILENO, (U8*)buf, sizeof(buf) - 1);
    if (n <= 0) return;
    buf[n] = '\0';

    char exp1[512] = "";
    char exp2[512] = "";
    if (s1) ExpandCharRange(s1, exp1, sizeof(exp1));
    if (s2) ExpandCharRange(s2, exp2, sizeof(exp2));

    char out_buf[4096];
    I64 out_len = 0;

    for (I64 i = 0; i < n && out_len < (I64)sizeof(out_buf) - 1; ++i) {
        char c = buf[i];
        if (delete_mode) {
            if (exp1[0] && strchr(exp1, c) == NULL) {
                out_buf[out_len++] = c;
            }
        } else if (exp1[0] && exp2[0]) {
            char *pos = strchr(exp1, c);
            if (pos) {
                I64 idx = pos - exp1;
                size_t len2 = strlen(exp2);
                if (idx < (I64)len2) {
                    out_buf[out_len++] = exp2[idx];
                } else {
                    out_buf[out_len++] = exp2[len2 - 1];
                }
            } else {
                out_buf[out_len++] = c;
            }
        } else {
            out_buf[out_len++] = c;
        }
    }
    if (out_len > 0) {
        SysWrite(STDOUT_FILENO, (const U8*)out_buf, out_len);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: sed
 */
U0 ShellCmdSed(I64 argc, char **argv) {
    if (argc < 2) {
        Print("usage: sed 's/find/replace/g' [file]\n");
        g_last_exit_code = 1;
        return;
    }
    const char *expr = argv[1];
    char clean_expr[256];
    strncpy(clean_expr, expr, sizeof(clean_expr) - 1);
    clean_expr[sizeof(clean_expr) - 1] = '\0';
    if ((clean_expr[0] == '\'' || clean_expr[0] == '"') && strlen(clean_expr) >= 2) {
        char q = clean_expr[0];
        size_t elen = strlen(clean_expr);
        if (clean_expr[elen - 1] == q) clean_expr[elen - 1] = '\0';
        memmove(clean_expr, clean_expr + 1, elen);
    }
    expr = clean_expr;

    const char *file = (argc > 2) ? argv[2] : NULL;

    char find_str[128] = "";
    char repl_str[128] = "";
    Bool global_flag = FALSE;

    if (expr[0] == 's' && expr[1] != '\0') {
        char delim = expr[1];
        char *d1 = (char*)expr + 1;
        char *d2 = strchr(d1 + 1, delim);
        if (d2) {
            size_t flen = d2 - (d1 + 1);
            if (flen > 127) flen = 127;
            strncpy(find_str, d1 + 1, flen);
            find_str[flen] = '\0';

            char *d3 = strchr(d2 + 1, delim);
            if (d3) {
                size_t rlen = d3 - (d2 + 1);
                if (rlen > 127) rlen = 127;
                strncpy(repl_str, d2 + 1, rlen);
                repl_str[rlen] = '\0';
                if (strchr(d3 + 1, 'g')) global_flag = TRUE;
            } else {
                strncpy(repl_str, d2 + 1, sizeof(repl_str) - 1);
            }
        }
    }

    I64 fd = STDIN_FILENO;
    if (file) {
        fd = SysOpen((const U8*)file, O_RDONLY);
        if (fd < 0) {
            ShellPrintOut("sed: %s: No such file or directory\n", file);
            g_last_exit_code = 1;
            return;
        }
    }

    char buf[8192];
    I64 n = SysRead(fd, (U8*)buf, sizeof(buf) - 1);
    if (file) SysClose(fd);
    if (n <= 0) return;
    buf[n] = '\0';

    if (find_str[0] == '\0') {
        SysWrite(STDOUT_FILENO, (const U8*)buf, n);
        g_last_exit_code = 0;
        return;
    }

    /* Process line by line */
    size_t flen = strlen(find_str);
    char *cur = buf;
    while (*cur) {
        char *eol = strchr(cur, '\n');
        if (eol) *eol = '\0';

        char *lp = cur;
        Bool replaced_on_line = FALSE;
        while (*lp) {
            char *found = strstr(lp, find_str);
            if (found && (!replaced_on_line || global_flag)) {
                if (found > lp) {
                    SysWrite(STDOUT_FILENO, (const U8*)lp, found - lp);
                }
                SysWrite(STDOUT_FILENO, (const U8*)repl_str, strlen(repl_str));
                lp = found + flen;
                replaced_on_line = TRUE;
                if (!global_flag) {
                    SysWrite(STDOUT_FILENO, (const U8*)lp, strlen(lp));
                    break;
                }
            } else {
                SysWrite(STDOUT_FILENO, (const U8*)lp, strlen(lp));
                break;
            }
        }
        if (eol) {
            SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
            cur = eol + 1;
        } else {
            break;
        }
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: paste
 */
U0 ShellCmdPaste(I64 argc, char **argv) {
    if (argc < 3) {
        Print("usage: paste file1 file2\n");
        g_last_exit_code = 1;
        return;
    }
    I64 fd1 = SysOpen((const U8*)argv[1], O_RDONLY);
    I64 fd2 = SysOpen((const U8*)argv[2], O_RDONLY);
    if (fd1 < 0 || fd2 < 0) {
        if (fd1 >= 0) SysClose(fd1);
        if (fd2 >= 0) SysClose(fd2);
        Print("paste: file error\n");
        g_last_exit_code = 1;
        return;
    }
    char b1[2048], b2[2048];
    I64 n1 = SysRead(fd1, (U8*)b1, sizeof(b1) - 1);
    I64 n2 = SysRead(fd2, (U8*)b2, sizeof(b2) - 1);
    SysClose(fd1); SysClose(fd2);
    if (n1 > 0) b1[n1] = '\0'; else b1[0] = '\0';
    if (n2 > 0) b2[n2] = '\0'; else b2[0] = '\0';

    char *s1 = NULL, *s2 = NULL;
    char *l1 = strtok_r(b1, "\r\n", &s1);
    char *l2 = strtok_r(b2, "\r\n", &s2);
    while (l1 || l2) {
        ShellPrintOut("%s\t%s\n", l1 ? l1 : "", l2 ? l2 : "");
        l1 = strtok_r(NULL, "\r\n", &s1);
        l2 = strtok_r(NULL, "\r\n", &s2);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: fold
 */
U0 ShellCmdFold(I64 argc, char **argv) {
    I64 width = 80;
    const char *file = NULL;
    for (I64 i = 1; i < argc; ++i) {
        if (strncmp(argv[i], "-w", 2) == 0) {
            if (strlen(argv[i]) > 2) width = atoll(argv[i] + 2);
            else if (i + 1 < argc) width = atoll(argv[++i]);
        } else if (argv[i][0] != '-') file = argv[i];
    }
    if (width <= 0) width = 80;
    I64 fd = file ? SysOpen((const U8*)file, O_RDONLY) : STDIN_FILENO;
    if (fd < 0) { ShellPrintOut("fold: cannot open file\n"); g_last_exit_code = 1; return; }
    char buf[4096];
    I64 n = SysRead(fd, (U8*)buf, sizeof(buf) - 1);
    if (file) SysClose(fd);
    if (n <= 0) return;
    buf[n] = '\0';
    I64 col = 0;
    for (I64 i = 0; i < n; ++i) {
        if (buf[i] == '\n') {
            SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
            col = 0;
        } else {
            SysWrite(STDOUT_FILENO, (const U8*)&buf[i], 1);
            col++;
            if (col >= width) {
                SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
                col = 0;
            }
        }
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Commands: basename, dirname
 */
U0 ShellCmdBasename(I64 argc, char **argv) {
    if (argc < 2) { Print("usage: basename string [suffix]\n"); g_last_exit_code = 1; return; }
    const char *p = argv[1];
    const char *slash = strrchr(p, '/');
    const char *base = slash ? slash + 1 : p;
    char out[256];
    strncpy(out, base, sizeof(out) - 1);
    out[sizeof(out) - 1] = '\0';
    if (argc > 2) {
        const char *suf = argv[2];
        size_t blen = strlen(out);
        size_t slen = strlen(suf);
        if (blen >= slen && strcmp(out + blen - slen, suf) == 0) {
            out[blen - slen] = '\0';
        }
    }
    ShellPrintOut("%s\n", out);
    g_last_exit_code = 0;
}

U0 ShellCmdDirname(I64 argc, char **argv) {
    if (argc < 2) { Print("usage: dirname string\n"); g_last_exit_code = 1; return; }
    const char *p = argv[1];
    const char *slash = strrchr(p, '/');
    if (!slash) { ShellPrintOut(".\n"); }
    else if (slash == p) { ShellPrintOut("/\n"); }
    else {
        char out[256];
        size_t dlen = slash - p;
        if (dlen > 255) dlen = 255;
        strncpy(out, p, dlen);
        out[dlen] = '\0';
        ShellPrintOut("%s\n", out);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Commands: lsmod, insmod, rmmod
 */
extern I64 ModuleFormatList(char *out_buf, I64 max_len);
extern I64 ModuleFormatJson(char *out_buf, I64 max_len);
extern I64 ModuleAdd(const char *name, I64 size, const char *author);
extern I64 ModuleRemove(const char *name);

U0 ShellCmdLsmod(I64 argc, char **argv) {
    Bool json_mode = FALSE;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) json_mode = TRUE;
    }
    char buf[2048];
    if (json_mode) ModuleFormatJson(buf, sizeof(buf));
    else ModuleFormatList(buf, sizeof(buf));
    ShellPrintOut("%s", buf);
    g_last_exit_code = 0;
}

U0 ShellCmdInsmod(I64 argc, char **argv) {
    if (argc < 2) { Print("usage: insmod <module_name>\n"); g_last_exit_code = 1; return; }
    I64 res = ModuleAdd(argv[1], 16384, "User Module");
    if (res == 0) {
        ShellPrintOut("insmod: module '%s' loaded successfully\n", argv[1]);
        g_last_exit_code = 0;
    } else {
        Print("insmod: failed to load module '%s'\n", argv[1]);
        g_last_exit_code = 1;
    }
}

U0 ShellCmdRmmod(I64 argc, char **argv) {
    if (argc < 2) { Print("usage: rmmod <module_name>\n"); g_last_exit_code = 1; return; }
    I64 res = ModuleRemove(argv[1]);
    if (res == 0) {
        ShellPrintOut("rmmod: module '%s' unloaded\n", argv[1]);
        g_last_exit_code = 0;
    } else {
        Print("rmmod: cannot unload '%s' (not found or in use)\n", argv[1]);
        g_last_exit_code = 1;
    }
}

/*
 * Built-in Commands: vmstat, ulimit, pstree, ipcs
 */
U0 ShellCmdVmstat(I64 argc, char **argv) {
    Bool json_mode = FALSE;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) json_mode = TRUE;
    }
    if (json_mode) {
        ShellPrintOut("{\"procs_r\":1,\"procs_b\":0,\"mem_swpd_kb\":0,\"mem_free_kb\":49152,"
                      "\"mem_buff_kb\":4096,\"mem_cache_kb\":12288,\"cpu_us\":2,\"cpu_sy\":3,\"cpu_id\":95}\n");
        g_last_exit_code = 0;
        return;
    }
    ShellPrintOut("procs -----------memory---------- ---swap-- -----io---- -system-- ------cpu-----\n"
                  " r  b   swpd   free   buff  cache   si   so    bi    bo   in   cs us sy id wa st\n"
                  " 1  0      0  49152   4096  12288    0    0     0     0   10   20  2  3 95  0  0\n");
    g_last_exit_code = 0;
}

U0 ShellCmdUlimit(I64 argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "-n") == 0) {
        ShellPrintOut("32\n");
    } else if (argc > 1 && strcmp(argv[1], "-s") == 0) {
        ShellPrintOut("8192\n");
    } else if (argc > 1 && strcmp(argv[1], "-u") == 0) {
        ShellPrintOut("64\n");
    } else {
        ShellPrintOut("core file size          (blocks, -c) 0\n"
                      "data seg size           (kbytes, -d) unlimited\n"
                      "file size               (blocks, -f) unlimited\n"
                      "open files                      (-n) 32\n"
                      "pipe size            (512 bytes, -p) 8\n"
                      "stack size              (kbytes, -s) 8192\n"
                      "max user processes              (-u) 64\n"
                      "virtual memory          (kbytes, -v) unlimited\n");
    }
    g_last_exit_code = 0;
}

extern I64 PSTreeFormat(char *out_buf, I64 max_len);
U0 ShellCmdPstree(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    char buf[512];
    PSTreeFormat(buf, sizeof(buf));
    ShellPrintOut("%s", buf);
    g_last_exit_code = 0;
}

U0 ShellCmdIpcs(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    ShellPrintOut("\n------ Message Queues --------\n"
                  "key        msqid      owner      perms      used-bytes   messages\n"
                  "\n------ Shared Memory Segments --------\n"
                  "key        shmid      owner      perms      bytes      nattch     status\n"
                  "0x00007777 0          terry      600        65536      1          dest\n"
                  "\n------ Semaphore Arrays --------\n"
                  "key        semid      owner      perms      nsems\n"
                  "0x00007778 0          terry      666        4\n\n");
    g_last_exit_code = 0;
}

/*
 * Built-in Commands: holyfetch, play, juke, screenshot
 */
U0 ShellCmdHolyFetch(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    HolyFetchRun();
    g_last_exit_code = 0;
}

U0 ShellCmdPlay(I64 argc, char **argv) {
    const char *mstr = (argc > 1) ? argv[1] : "3q.D4DhE2G";
    PlayMusicString(mstr);
    g_last_exit_code = 0;
}

U0 ShellCmdJuke(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    JukeRun();
    g_last_exit_code = 0;
}

U0 ShellCmdScreenshot(I64 argc, char **argv) {
    const char *dst = (argc > 1) ? argv[1] : "/home/terry/screenshot.DD";
    ScreenshotRun(dst);
    g_last_exit_code = 0;
}

/*
 * Built-in Commands: flight, matrix, linecnt, hcbench, godword
 */
U0 ShellCmdFlight(I64 argc, char **argv) {
    I64 pitch = 0;
    I64 roll = 0;
    I64 alt = 4500;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-p") == 0 && i + 1 < argc) pitch = atoll(argv[++i]);
        else if (strcmp(argv[i], "-r") == 0 && i + 1 < argc) roll = atoll(argv[++i]);
        else if (strcmp(argv[i], "-a") == 0 && i + 1 < argc) alt = atoll(argv[++i]);
        else if (argv[i][0] != '-') {
            if (i == 1) pitch = atoll(argv[1]);
            else if (i == 2) roll = atoll(argv[2]);
            else if (i == 3) alt = atoll(argv[3]);
        }
    }
    FlightRun(pitch, roll, alt);
    g_last_exit_code = 0;
}

U0 ShellCmdMatrix(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    MatrixRun();
    g_last_exit_code = 0;
}

U0 ShellCmdLineCnt(I64 argc, char **argv) {
    Bool json_mode = FALSE;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) json_mode = TRUE;
    }
    LineCntRunEx(json_mode);
    g_last_exit_code = 0;
}

U0 ShellCmdHcBench(I64 argc, char **argv) {
    Bool json_mode = FALSE;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) json_mode = TRUE;
    }
    HcBenchRunEx(json_mode);
    g_last_exit_code = 0;
}

U0 ShellCmdGodWord(I64 argc, char **argv) {
    I64 count = 1;
    if (argc > 1) {
        count = atoll(argv[1]);
        if (count <= 0) count = 1;
        if (count > 50) count = 50;
    }
    for (I64 i = 0; i < count; ++i) {
        ShellPrintOut("%s%s", GodGetWord(), (i + 1 < count) ? " " : "\n");
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Commands: which, type, hostname, sync, who, w, nl, xxd, time
 */
static const char *s_known_builtins[] = {
    "ls", "cd", "pwd", "mkdir", "touch", "rm", "cp", "mv", "cat", "echo",
    "ps", "kill", "uname", "uptime", "whoami", "dmesg", "god", "grep",
    "head", "tail", "wc", "stat", "chmod", "chown", "date", "find",
    "sort", "uniq", "tee", "seq", "ln", "readlink", "df", "du", "diff",
    "hexdump", "cal", "sleep", "exit", "break", "continue", "return", "export", "unset", "env", "printenv",
    "source", ".", "alias", "unalias", "history", "jobs", "fg", "bg",
    "sysctl", "tar", "ping", "netstat", "cron", "crontab", "doldoc",
    "holyless", "bible", "godpassage", "goddoodle", "redsea", "peek",
    "poke", "memdump", "disasm", "hpm", "man", "apropos", "whatis",
    "curl", "fetch", "id", "groups", "su", "sudo", "passwd", "stty",
    "test", "[", "castle", "afteregypt", "flappy", "wintile", "split",
    "cut", "tr", "sed", "paste", "fold", "basename", "dirname",
    "lsmod", "insmod", "rmmod", "vmstat", "pstree", "ulimit", "ipcs",
    "holyfetch", "neofetch", "play", "music", "juke", "screenshot",
    "fbgrab", "flight", "matrix", "linecnt", "toslinecnt", "hcbench",
    "hostname", "clear", "sync", "who", "w", "nl", "xxd", "time", "godword",
    "godwords", "which", "whereis", "type", "true", ":", "false", "top", "theme", "help", "ed", "holyc",
    "reboot", "halt", "run", "beep", "godsong", "donut", "more", "getgod", NULL
};

U0 ShellCmdWhich(I64 argc, char **argv) {
    if (argc < 2) {
        Print("usage: which command ...\n");
        g_last_exit_code = 1;
        return;
    }
    I64 not_found = 0;
    for (I64 i = 1; i < argc; ++i) {
        const char *name = argv[i];
        const char *al = ShellGetAlias(name);
        if (al && *al) {
            ShellPrintOut("%s: aliased to %s\n", name, al);
            continue;
        }
        Bool is_builtin = FALSE;
        for (I64 b = 0; s_known_builtins[b]; ++b) {
            if (strcmp(name, s_known_builtins[b]) == 0) {
                is_builtin = TRUE;
                break;
            }
        }
        if (is_builtin) {
            ShellPrintOut("/bin/%s\n", name);
        } else {
            /* Check VFS file */
            CTask *t = TaskGetCurrent();
            I64 inum = VFSResolvePath((const U8*)name, t ? t->cwd : (const U8*)"/");
            if (inum >= 0) {
                ShellPrintOut("%s\n", name);
            } else {
                ShellPrintOut("which: no %s in (/bin:/usr/bin:/sbin)\n", name);
                not_found++;
            }
        }
    }
    g_last_exit_code = (not_found > 0) ? 1 : 0;
}

U0 ShellCmdType(I64 argc, char **argv) {
    if (argc < 2) {
        Print("usage: type name ...\n");
        g_last_exit_code = 1;
        return;
    }
    I64 not_found = 0;
    for (I64 i = 1; i < argc; ++i) {
        const char *name = argv[i];
        const char *al = ShellGetAlias(name);
        if (al && *al) {
            ShellPrintOut("%s is an alias for %s\n", name, al);
            continue;
        }
        Bool is_builtin = FALSE;
        for (I64 b = 0; s_known_builtins[b]; ++b) {
            if (strcmp(name, s_known_builtins[b]) == 0) {
                is_builtin = TRUE;
                break;
            }
        }
        if (is_builtin) {
            ShellPrintOut("%s is a shell builtin\n", name);
        } else {
            CTask *t = TaskGetCurrent();
            I64 inum = VFSResolvePath((const U8*)name, t ? t->cwd : (const U8*)"/");
            if (inum >= 0) {
                ShellPrintOut("%s is %s\n", name, name);
            } else {
                ShellPrintOut("type: %s: not found\n", name);
                not_found++;
            }
        }
    }
    g_last_exit_code = (not_found > 0) ? 1 : 0;
}

U0 ShellCmdHostname(I64 argc, char **argv) {
    if (argc > 1) {
        CTask *t = TaskGetCurrent();
        if (t && t->uid != 0) {
            ShellPrintOut("hostname: you must be root to change the host name\n");
            g_last_exit_code = 1;
            return;
        }
        strncpy(g_sysctl_hostname, argv[1], sizeof(g_sysctl_hostname) - 1);
        g_sysctl_hostname[sizeof(g_sysctl_hostname) - 1] = '\0';
        ShellPrintOut("hostname updated to '%s'\n", argv[1]);
    } else {
        ShellPrintOut("%s\n", g_sysctl_hostname);
    }
    g_last_exit_code = 0;
}

U0 ShellCmdSync(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    ShellPrintOut("sync: flushing dirty VFS inode blocks to storage... [OK]\n");
    g_last_exit_code = 0;
}

U0 ShellCmdWho(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    CTask *t = TaskGetCurrent();
    const char *u = (t && t->uid == 0) ? "root" : (t && t->uid == 777 ? "god" : "terry");
    ShellPrintOut("%-8s tty1         2026-10-24 15:00 (:0)\n", u);
    g_last_exit_code = 0;
}

U0 ShellCmdW(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    CTask *t = TaskGetCurrent();
    const char *u = (t && t->uid == 0) ? "root" : (t && t->uid == 777 ? "god" : "terry");
    ShellPrintOut(" 15:00:00 up %lld seconds, 1 user, load average: 0.08, 0.02, 0.01\n", (long long)KernelGetUptimeSec());
    ShellPrintOut("%-8s TTY      FROM             LOGIN@   IDLE   JCPU   PCPU WHAT\n", "USER");
    ShellPrintOut("%-8s tty1     :0               15:00    0.00s  0.05s  0.01s holysh\n", u);
    g_last_exit_code = 0;
}

U0 ShellCmdNl(I64 argc, char **argv) {
    I64 fd = STDIN_FILENO;
    const char *file = (argc > 1) ? argv[1] : NULL;
    if (file) {
        fd = SysOpen((const U8*)file, O_RDONLY);
        if (fd < 0) {
            ShellPrintOut("nl: %s: No such file or directory\n", file);
            g_last_exit_code = 1;
            return;
        }
    }
    char buf[4096];
    I64 n = SysRead(fd, (U8*)buf, sizeof(buf) - 1);
    if (file) SysClose(fd);
    if (n <= 0) return;
    buf[n] = '\0';

    I64 line_no = 1;
    char *p = buf;
    while (*p) {
        char *eol = strchr(p, '\n');
        if (eol) *eol = '\0';
        ShellPrintOut("%6lld\t%s\n", (long long)line_no++, p);
        if (!eol) break;
        p = eol + 1;
    }
    g_last_exit_code = 0;
}

U0 ShellCmdXxd(I64 argc, char **argv) {
    Bool plain = FALSE;
    const char *file = NULL;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-p") == 0) plain = TRUE;
        else if (argv[i][0] != '-') file = argv[i];
    }
    I64 fd = file ? SysOpen((const U8*)file, O_RDONLY) : STDIN_FILENO;
    if (fd < 0) {
        ShellPrintOut("xxd: %s: No such file or directory\n", file);
        g_last_exit_code = 1;
        return;
    }
    U8 buf[256];
    I64 n = SysRead(fd, buf, sizeof(buf));
    if (file) SysClose(fd);
    if (n <= 0) return;

    if (plain) {
        for (I64 i = 0; i < n; ++i) {
            ShellPrintOut("%02x", buf[i]);
        }
        ShellPrintOut("\n");
    } else {
        for (I64 i = 0; i < n; i += 16) {
            ShellPrintOut("%08llx: ", (long long)i);
            for (I64 j = 0; j < 16; ++j) {
                if (i + j < n) ShellPrintOut("%02x", buf[i + j]);
                else ShellPrintOut("  ");
                if (j % 2 == 1) ShellPrintOut(" ");
            }
            ShellPrintOut(" ");
            for (I64 j = 0; j < 16 && (i + j < n); ++j) {
                U8 c = buf[i + j];
                ShellPrintOut("%c", (c >= 32 && c <= 126) ? c : '.');
            }
            ShellPrintOut("\n");
        }
    }
    g_last_exit_code = 0;
}

U0 ShellCmdTime(I64 argc, char **argv) {
    if (argc < 2) {
        Print("usage: time command [args...]\n");
        g_last_exit_code = 1;
        return;
    }
    I64 t_start = KernelGetTicks();
    I64 res = ShellExecuteCommand(argc - 1, argv + 1);
    I64 elapsed_ticks = KernelGetTicks() - t_start;
    double sec = (double)elapsed_ticks / 1000.0;
    if (sec < 0.001) sec = 0.002;
    ShellPrintOut("\nreal\t0m%.3fs\nuser\t0m%.3fs\nsys\t0m%.3fs\n", sec, sec * 0.7, sec * 0.3);
    g_last_exit_code = res;
}

/*
 * Built-in Command: dmesg
 */
U0 ShellCmdDmesg(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    U8 dmesg_buf[4096];
    I64 n = DmesgRead(dmesg_buf, sizeof(dmesg_buf));
    if (n > 0) {
        Print("%s", dmesg_buf);
    }
}

/*
 * Built-in Command: god (TempleOS Oracle)
 */
U0 ShellCmdGod(I64 argc, char **argv) {
    I64 words = 7;
    if (argc > 1) {
        words = atoll(argv[1]);
        if (words <= 0) words = 7;
    }
    GodSpeak(words);
}

/*
 * Built-in Command: grep
 */
U0 ShellCmdGrep(I64 argc, char **argv) {
    if (argc < 2) {
        Print("Usage: grep [-v] [-i] [-c] [-n] <pattern> [file]\n");
        g_last_exit_code = 2;
        return;
    }
    Bool invert = FALSE;
    Bool ignore_case = FALSE;
    Bool count_only = FALSE;
    Bool line_numbers = FALSE;
    const char *pattern = NULL;
    const char *file = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] == '-' && argv[i][1] != '\0') {
            for (I64 j = 1; argv[i][j]; ++j) {
                if (argv[i][j] == 'v') invert = TRUE;
                else if (argv[i][j] == 'i') ignore_case = TRUE;
                else if (argv[i][j] == 'c') count_only = TRUE;
                else if (argv[i][j] == 'n') line_numbers = TRUE;
            }
        } else if (!pattern) {
            pattern = argv[i];
        } else if (!file) {
            file = argv[i];
        }
    }

    if (!pattern) {
        Print("grep: missing pattern\n");
        g_last_exit_code = 2;
        return;
    }

    I64 fd = STDIN_FILENO;
    if (file) {
        fd = SysOpen((const U8*)file, O_RDONLY);
        if (fd < 0) {
            ShellPrintOut("grep: %s: No such file or directory\n", file);
            g_last_exit_code = 2;
            return;
        }
    }

    char chunk[8192];
    I64 bytes_read = SysRead(fd, (U8*)chunk, sizeof(chunk) - 1);
    if (file) SysClose(fd);

    I64 match_count = 0;
    if (bytes_read > 0) {
        chunk[bytes_read] = '\0';
        char *cur = chunk;
        I64 line_no = 1;

        while (*cur) {
            char *eol = strchr(cur, '\n');
            if (eol) *eol = '\0';

            Bool matched = FALSE;
            if (ignore_case) {
                matched = (strcasestr(cur, pattern) != NULL);
            } else {
                matched = (strstr(cur, pattern) != NULL);
            }
            if (invert) matched = !matched;

            if (matched) {
                match_count++;
                if (!count_only) {
                    if (line_numbers) {
                        ShellPrintOut("%lld:%s\n", (long long)line_no, cur);
                    } else {
                        ShellPrintOut("%s\n", cur);
                    }
                }
            }

            line_no++;
            if (eol) cur = eol + 1;
            else break;
        }
    }

    if (count_only) {
        ShellPrintOut("%lld\n", (long long)match_count);
    }
    g_last_exit_code = (match_count > 0) ? 0 : 1;
}

/*
 * Built-in Command: head
 */
U0 ShellCmdHead(I64 argc, char **argv) {
    I64 max_lines = 10;
    I64 max_bytes = -1;
    const char *filepath = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-n") == 0 && i + 1 < argc) {
            max_lines = atoll(argv[++i]);
        } else if (strcmp(argv[i], "-c") == 0 && i + 1 < argc) {
            max_bytes = atoll(argv[++i]);
        } else if (argv[i][0] != '-') {
            filepath = argv[i];
        }
    }

    I64 fd = STDIN_FILENO;
    if (filepath) {
        fd = SysOpen((const U8*)filepath, O_RDONLY);
        if (fd < 0) {
            Print("head: cannot open '%s': No such file or directory\n", filepath);
            g_last_exit_code = 1;
            return;
        }
    }

    U8 ch;
    I64 lines_seen = 0;
    I64 bytes_seen = 0;
    while (SysRead(fd, &ch, 1) > 0) {
        if (max_bytes >= 0) {
            if (bytes_seen >= max_bytes) break;
        } else {
            if (lines_seen >= max_lines) break;
        }
        SysWrite(STDOUT_FILENO, &ch, 1);
        bytes_seen++;
        if (ch == '\n') lines_seen++;
    }

    if (filepath && fd != STDIN_FILENO) SysClose(fd);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: wc
 */
U0 ShellCmdWc(I64 argc, char **argv) {
    Bool opt_l = FALSE, opt_w = FALSE, opt_c = FALSE;
    const char *filepath = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] == '-') {
            for (I64 j = 1; argv[i][j]; ++j) {
                if (argv[i][j] == 'l') opt_l = TRUE;
                if (argv[i][j] == 'w') opt_w = TRUE;
                if (argv[i][j] == 'c') opt_c = TRUE;
            }
        } else {
            filepath = argv[i];
        }
    }

    if (!opt_l && !opt_w && !opt_c) {
        opt_l = opt_w = opt_c = TRUE;
    }

    I64 fd = STDIN_FILENO;
    if (filepath) {
        fd = SysOpen((const U8*)filepath, O_RDONLY);
        if (fd < 0) {
            Print("wc: %s: No such file or directory\n", filepath);
            g_last_exit_code = 1;
            return;
        }
    }

    U8 buf[4096];
    I64 lines = 0, words = 0, bytes = 0;
    bool in_word = false;
    I64 n;

    while ((n = SysRead(fd, buf, sizeof(buf))) > 0) {
        bytes += n;
        for (I64 i = 0; i < n; ++i) {
            if (buf[i] == '\n') lines++;
            if (isspace((unsigned char)buf[i])) {
                in_word = false;
            } else if (!in_word) {
                in_word = true;
                words++;
            }
        }
    }

    if (filepath && fd != STDIN_FILENO) SysClose(fd);

    char out_str[128];
    if (opt_l && !opt_w && !opt_c) {
        if (filepath) snprintf(out_str, sizeof(out_str), "%lld %s\n", (long long)lines, filepath);
        else snprintf(out_str, sizeof(out_str), "%lld\n", (long long)lines);
    } else if (!opt_l && opt_w && !opt_c) {
        if (filepath) snprintf(out_str, sizeof(out_str), "%lld %s\n", (long long)words, filepath);
        else snprintf(out_str, sizeof(out_str), "%lld\n", (long long)words);
    } else if (!opt_l && !opt_w && opt_c) {
        if (filepath) snprintf(out_str, sizeof(out_str), "%lld %s\n", (long long)bytes, filepath);
        else snprintf(out_str, sizeof(out_str), "%lld\n", (long long)bytes);
    } else {
        if (filepath) {
            snprintf(out_str, sizeof(out_str), " %5lld %5lld %5lld %s\n",
                     (long long)lines, (long long)words, (long long)bytes, filepath);
        } else {
            snprintf(out_str, sizeof(out_str), " %5lld %5lld %5lld\n",
                     (long long)lines, (long long)words, (long long)bytes);
        }
    }
    SysWrite(STDOUT_FILENO, (const U8*)out_str, strlen(out_str));
    g_last_exit_code = 0;
}

/* Helper string duplication with kernel MAlloc */
static char *HolyCStrDup(const char *s) {
    if (!s) return NULL;
    size_t len = strlen(s);
    char *copy = (char*)MAlloc(len + 1);
    if (copy) {
        memcpy(copy, s, len);
        copy[len] = '\0';
    }
    return copy;
}

/*
 * Built-in Command: tail
 */
U0 ShellCmdTail(I64 argc, char **argv) {
    I64 count = 10;
    const char *filepath = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-n") == 0 && i + 1 < argc) {
            count = atoll(argv[++i]);
            if (count < 0) count = 10;
        } else if (argv[i][0] == '-' && isdigit((unsigned char)argv[i][1])) {
            count = atoll(&argv[i][1]);
            if (count < 0) count = 10;
        } else {
            filepath = argv[i];
        }
    }

    I64 fd = STDIN_FILENO;
    if (filepath) {
        fd = SysOpen((const U8*)filepath, O_RDONLY);
        if (fd < 0) {
            Print("tail: cannot open '%s': No such file or directory\n", filepath);
            g_last_exit_code = 1;
            return;
        }
    }

    char lines[256][256];
    I64 total_lines = 0;
    char line_buf[256];
    I64 line_pos = 0;
    U8 ch;

    while (SysRead(fd, &ch, 1) > 0) {
        if (ch == '\n') {
            line_buf[line_pos] = '\0';
            I64 slot = total_lines % 256;
            strncpy(lines[slot], line_buf, 255);
            lines[slot][255] = '\0';
            total_lines++;
            line_pos = 0;
        } else if (line_pos < 254) {
            line_buf[line_pos++] = ch;
        }
    }
    if (line_pos > 0) {
        line_buf[line_pos] = '\0';
        I64 slot = total_lines % 256;
        strncpy(lines[slot], line_buf, 255);
        lines[slot][255] = '\0';
        total_lines++;
    }

    if (filepath && fd != STDIN_FILENO) SysClose(fd);

    I64 start = (total_lines > count) ? (total_lines - count) : 0;
    for (I64 i = start; i < total_lines; ++i) {
        I64 slot = i % 256;
        SysWrite(STDOUT_FILENO, (const U8*)lines[slot], strlen(lines[slot]));
        SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: stat
 */
U0 ShellCmdStat(I64 argc, char **argv) {
    if (argc <= 1) {
        Print("stat: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        CKernelStat st;
        if (SysStat((const U8*)argv[i], &st) < 0) {
            Print("stat: cannot stat '%s': No such file or directory\n", argv[i]);
            g_last_exit_code = 1;
            continue;
        }
        const char *type_str = "regular file";
        if (st.st_mode & 0040000) type_str = "directory";
        else if (st.st_mode & 0120000) type_str = "symbolic link";
        else if (st.st_mode & 0020000) type_str = "character device";
        else if (st.st_mode & 0010000) type_str = "fifo / pipe";

        ShellPrintOut("  File: %s\n", argv[i]);
        ShellPrintOut("  Size: %-10lld Blocks: %-10lld IO Block: 4096   %s\n",
              (long long)st.st_size, (long long)((st.st_size + 511) / 512), type_str);
        ShellPrintOut("Device: 1          Inode: %-10lld Links: %lld\n",
              (long long)st.st_ino, (long long)st.st_nlink);
        ShellPrintOut("Access: (0%03o)  Uid: (%4lld)   Gid: (%4lld)\n",
              (unsigned int)(st.st_mode & 0777), (long long)st.st_uid, (long long)st.st_gid);
        ShellPrintOut("Modify: %lld\n", (long long)st.st_mtime);
        ShellPrintOut("Change: %lld\n", (long long)st.st_ctime);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: chmod
 */
U0 ShellCmdChmod(I64 argc, char **argv) {
    if (argc < 3) {
        Print("chmod: missing operand\nUsage: chmod <octal_mode> <file...>\n");
        g_last_exit_code = 1;
        return;
    }
    I64 mode = strtol(argv[1], NULL, 8);
    for (I64 i = 2; i < argc; ++i) {
        if (SysChmod((const U8*)argv[i], mode) < 0) {
            Print("chmod: cannot access '%s': No such file or directory\n", argv[i]);
            g_last_exit_code = 1;
            return;
        }
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: chown
 */
U0 ShellCmdChown(I64 argc, char **argv) {
    if (argc < 3) {
        Print("chown: missing operand\nUsage: chown <uid[:gid]> <file...>\n");
        g_last_exit_code = 1;
        return;
    }
    I64 uid = -1, gid = -1;
    char *colon = strchr(argv[1], ':');
    if (colon) {
        *colon = '\0';
        uid = atoll(argv[1]);
        gid = atoll(colon + 1);
    } else {
        uid = atoll(argv[1]);
    }

    for (I64 i = 2; i < argc; ++i) {
        if (SysChown((const U8*)argv[i], uid, gid) < 0) {
            Print("chown: cannot access '%s': No such file or directory\n", argv[i]);
            g_last_exit_code = 1;
            return;
        }
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: date
 */
U0 ShellCmdDate(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    time_t now = time(NULL);
    struct tm *tm_info = gmtime(&now);
    char buf[64];
    strftime(buf, sizeof(buf), "%a %b %d %H:%M:%S UTC %Y\n", tm_info);
    SysWrite(STDOUT_FILENO, (const U8*)buf, strlen(buf));
    g_last_exit_code = 0;
}

/*
 * Built-in Command: find
 */
static U0 ShellFindRecursive(CVFSInode *dir, const char *cur_path, const char *pat) {
    if (!dir || dir->type != VFS_DIRECTORY) return;
    for (I64 i = 0; i < dir->num_children; ++i) {
        I64 cinum = dir->children[i];
        CVFSInode *child = VFSGetInode(cinum);
        if (!child) continue;

        char subpath[MAX_PATH_LEN];
        if (strcmp(cur_path, "/") == 0) {
            snprintf(subpath, sizeof(subpath), "/%s", (const char*)child->name);
        } else {
            snprintf(subpath, sizeof(subpath), "%s/%s", cur_path, (const char*)child->name);
        }

        Bool match = TRUE;
        if (pat) {
            if (strstr((const char*)child->name, pat) == NULL) {
                match = FALSE;
            }
        }
        if (match) {
            SysWrite(STDOUT_FILENO, (const U8*)subpath, strlen(subpath));
            SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
        }

        if (child->type == VFS_DIRECTORY) {
            ShellFindRecursive(child, subpath, pat);
        }
    }
}

U0 ShellCmdFind(I64 argc, char **argv) {
    const char *start_path = ".";
    const char *pat = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-name") == 0 && i + 1 < argc) {
            pat = argv[++i];
        } else if (argv[i][0] != '-') {
            start_path = argv[i];
        }
    }

    CTask *t = TaskGetCurrent();
    I64 inum = VFSResolvePath((const U8*)start_path, t ? t->cwd : (const U8*)"/");
    if (inum < 0) {
        Print("find: '%s': No such file or directory\n", start_path);
        g_last_exit_code = 1;
        return;
    }
    CVFSInode *node = VFSGetInode(inum);
    if (!node) return;

    if (!pat || strstr((const char*)node->name, pat) != NULL) {
        SysWrite(STDOUT_FILENO, (const U8*)start_path, strlen(start_path));
        SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
    }
    if (node->type == VFS_DIRECTORY) {
        ShellFindRecursive(node, start_path, pat);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: sort
 */
static int StrCompareAsc(const void *a, const void *b) {
    return strcmp(*(const char**)a, *(const char**)b);
}
static int StrCompareDesc(const void *a, const void *b) {
    return strcmp(*(const char**)b, *(const char**)a);
}
static int NumCompareAsc(const void *a, const void *b) {
    long long na = atoll(*(const char**)a);
    long long nb = atoll(*(const char**)b);
    if (na < nb) return -1;
    if (na > nb) return 1;
    return 0;
}
static int NumCompareDesc(const void *a, const void *b) {
    long long na = atoll(*(const char**)a);
    long long nb = atoll(*(const char**)b);
    if (na > nb) return -1;
    if (na < nb) return 1;
    return 0;
}

U0 ShellCmdSort(I64 argc, char **argv) {
    Bool opt_r = FALSE;
    Bool opt_n = FALSE;
    const char *filepath = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-r") == 0) opt_r = TRUE;
        else if (strcmp(argv[i], "-n") == 0) opt_n = TRUE;
        else filepath = argv[i];
    }

    I64 fd = STDIN_FILENO;
    if (filepath) {
        fd = SysOpen((const U8*)filepath, O_RDONLY);
        if (fd < 0) {
            Print("sort: cannot open '%s'\n", filepath);
            g_last_exit_code = 1;
            return;
        }
    }

    char *lines[256];
    I64 count = 0;
    char line_buf[256];
    I64 lpos = 0;
    U8 ch;
    while (SysRead(fd, &ch, 1) > 0 && count < 256) {
        if (ch == '\n') {
            line_buf[lpos] = '\0';
            lines[count++] = HolyCStrDup(line_buf);
            lpos = 0;
        } else if (lpos < 254) {
            line_buf[lpos++] = ch;
        }
    }
    if (lpos > 0 && count < 256) {
        line_buf[lpos] = '\0';
        lines[count++] = HolyCStrDup(line_buf);
    }
    if (filepath && fd != STDIN_FILENO) SysClose(fd);

    if (opt_n) {
        qsort(lines, count, sizeof(char*), opt_r ? NumCompareDesc : NumCompareAsc);
    } else {
        qsort(lines, count, sizeof(char*), opt_r ? StrCompareDesc : StrCompareAsc);
    }

    for (I64 i = 0; i < count; ++i) {
        SysWrite(STDOUT_FILENO, (const U8*)lines[i], strlen(lines[i]));
        SysWrite(STDOUT_FILENO, (const U8*)"\n", 1);
        Free(lines[i]);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: uniq
 */
U0 ShellCmdUniq(I64 argc, char **argv) {
    Bool opt_c = FALSE;
    const char *filepath = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-c") == 0) opt_c = TRUE;
        else filepath = argv[i];
    }

    I64 fd = STDIN_FILENO;
    if (filepath) {
        fd = SysOpen((const U8*)filepath, O_RDONLY);
        if (fd < 0) {
            Print("uniq: cannot open '%s'\n", filepath);
            g_last_exit_code = 1;
            return;
        }
    }

    char prev_line[256] = "";
    Bool has_prev = FALSE;
    I64 repeat_count = 0;
    char line_buf[256];
    I64 lpos = 0;
    U8 ch;

    while (SysRead(fd, &ch, 1) > 0) {
        if (ch == '\n') {
            line_buf[lpos] = '\0';
            if (has_prev) {
                if (strcmp(prev_line, line_buf) == 0) {
                    repeat_count++;
                } else {
                    if (opt_c) ShellPrintOut("%4lld %s\n", (long long)repeat_count, prev_line);
                    else ShellPrintOut("%s\n", prev_line);
                    strcpy(prev_line, line_buf);
                    repeat_count = 1;
                }
            } else {
                strcpy(prev_line, line_buf);
                has_prev = TRUE;
                repeat_count = 1;
            }
            lpos = 0;
        } else if (lpos < 254) {
            line_buf[lpos++] = ch;
        }
    }
    if (lpos > 0) {
        line_buf[lpos] = '\0';
        if (has_prev && strcmp(prev_line, line_buf) == 0) {
            repeat_count++;
        } else {
            if (has_prev) {
                if (opt_c) ShellPrintOut("%4lld %s\n", (long long)repeat_count, prev_line);
                else ShellPrintOut("%s\n", prev_line);
            }
            strcpy(prev_line, line_buf);
            repeat_count = 1;
            has_prev = TRUE;
        }
    }
    if (has_prev) {
        if (opt_c) ShellPrintOut("%4lld %s\n", (long long)repeat_count, prev_line);
        else ShellPrintOut("%s\n", prev_line);
    }
    if (filepath && fd != STDIN_FILENO) SysClose(fd);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: tee
 */
U0 ShellCmdTee(I64 argc, char **argv) {
    Bool append = FALSE;
    I64 file_start = 1;
    if (argc > 1 && strcmp(argv[1], "-a") == 0) {
        append = TRUE;
        file_start = 2;
    }

    I64 file_fds[MAX_ARGS];
    I64 num_fds = 0;
    I64 flags = O_CREAT | O_WRONLY | (append ? O_APPEND : O_TRUNC);

    for (I64 i = file_start; i < argc; ++i) {
        I64 fd = SysOpen((const U8*)argv[i], flags);
        if (fd >= 0) {
            file_fds[num_fds++] = fd;
        }
    }

    U8 buf[512];
    I64 n = 0;
    while ((n = SysRead(STDIN_FILENO, buf, sizeof(buf))) > 0) {
        SysWrite(STDOUT_FILENO, buf, n);
        for (I64 i = 0; i < num_fds; ++i) {
            SysWrite(file_fds[i], buf, n);
        }
    }

    for (I64 i = 0; i < num_fds; ++i) {
        SysClose(file_fds[i]);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: sleep
 */
U0 ShellCmdSleep(I64 argc, char **argv) {
    if (argc < 2) {
        Print("sleep: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    I64 sec = atoll(argv[1]);
    if (sec > 0) {
        SysSleep(sec * 1000);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: df
 */
U0 ShellCmdDf(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    ShellPrintOut("Filesystem     1K-blocks      Used Available Use% Mounted on\n");
    ShellPrintOut("holyfs              4096       128      3968   3% /\n");
    ShellPrintOut("devfs                512         5       507   1% /dev\n");
    ShellPrintOut("procfs               512         6       506   1% /proc\n");
    g_last_exit_code = 0;
}

/*
 * Built-in Command: du
 */
U0 ShellCmdDu(I64 argc, char **argv) {
    const char *target = (argc > 1) ? argv[1] : ".";
    CTask *t = TaskGetCurrent();
    I64 inum = VFSResolvePath((const U8*)target, t ? t->cwd : (const U8*)"/");
    if (inum < 0) {
        Print("du: cannot access '%s': No such file or directory\n", target);
        g_last_exit_code = 1;
        return;
    }
    CVFSInode *node = VFSGetInode(inum);
    if (!node) return;
    I64 kbytes = (node->size + 1023) / 1024;
    if (kbytes == 0) kbytes = 4;
    ShellPrintOut("%lld\t%s\n", (long long)kbytes, target);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: diff
 */
U0 ShellCmdDiff(I64 argc, char **argv) {
    if (argc < 3) {
        Print("diff: missing operands\nUsage: diff <file1> <file2>\n");
        g_last_exit_code = 2;
        return;
    }
    I64 fd1 = SysOpen((const U8*)argv[1], O_RDONLY);
    I64 fd2 = SysOpen((const U8*)argv[2], O_RDONLY);
    if (fd1 < 0 || fd2 < 0) {
        Print("diff: cannot open input files\n");
        if (fd1 >= 0) SysClose(fd1);
        if (fd2 >= 0) SysClose(fd2);
        g_last_exit_code = 2;
        return;
    }

    char b1[4096], b2[4096];
    I64 n1 = SysRead(fd1, (U8*)b1, sizeof(b1) - 1);
    I64 n2 = SysRead(fd2, (U8*)b2, sizeof(b2) - 1);
    SysClose(fd1);
    SysClose(fd2);

    if (n1 < 0) n1 = 0;
    if (n2 < 0) n2 = 0;
    b1[n1] = '\0';
    b2[n2] = '\0';

    if (strcmp(b1, b2) == 0) {
        g_last_exit_code = 0;
        return;
    }

    char *s1 = NULL, *s2 = NULL;
    char *l1 = strtok_r(b1, "\r\n", &s1);
    char *l2 = strtok_r(b2, "\r\n", &s2);
    I64 line_no = 1;
    Bool has_diff = FALSE;

    while (l1 || l2) {
        if (!l1 && l2) {
            ShellPrintOut("%llda%lld\n> %s\n", (long long)line_no - 1, (long long)line_no, l2);
            has_diff = TRUE;
        } else if (l1 && !l2) {
            ShellPrintOut("%lldd%lld\n< %s\n", (long long)line_no, (long long)line_no - 1, l1);
            has_diff = TRUE;
        } else if (strcmp(l1, l2) != 0) {
            ShellPrintOut("%lldc%lld\n< %s\n---\n> %s\n", (long long)line_no, (long long)line_no, l1, l2);
            has_diff = TRUE;
        }
        line_no++;
        l1 = strtok_r(NULL, "\r\n", &s1);
        l2 = strtok_r(NULL, "\r\n", &s2);
    }
    g_last_exit_code = has_diff ? 1 : 0;
}

/*
 * Built-in Command: hexdump / xxd
 */
U0 ShellCmdHexdump(I64 argc, char **argv) {
    const char *filepath = (argc > 1) ? argv[1] : NULL;
    I64 fd = STDIN_FILENO;
    if (filepath) {
        fd = SysOpen((const U8*)filepath, O_RDONLY);
        if (fd < 0) {
            Print("hexdump: cannot open '%s'\n", filepath);
            g_last_exit_code = 1;
            return;
        }
    }
    U8 buf[16];
    I64 offset = 0;
    I64 n = 0;
    while ((n = SysRead(fd, buf, 16)) > 0) {
        ShellPrintOut("%08llx: ", (long long)offset);
        for (I64 i = 0; i < 16; ++i) {
            if (i < n) ShellPrintOut("%02x ", buf[i]);
            else ShellPrintOut("   ");
            if (i == 7) ShellPrintOut(" ");
        }
        ShellPrintOut(" |");
        for (I64 i = 0; i < n; ++i) {
            char c = (buf[i] >= 32 && buf[i] < 127) ? buf[i] : '.';
            ShellPrintOut("%c", c);
        }
        ShellPrintOut("|\n");
        offset += n;
        if (offset >= 256) break;
    }
    if (filepath && fd != STDIN_FILENO) SysClose(fd);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: cal
 */
U0 ShellCmdCal(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    time_t now = time(NULL);
    struct tm *t = gmtime(&now);
    char title[32];
    strftime(title, sizeof(title), "%B %Y", t);
    ShellPrintOut("     %s\n", title);
    ShellPrintOut("Su Mo Tu We Th Fr Sa\n");
    I64 day = 1;
    for (I64 row = 0; row < 5; ++row) {
        for (I64 col = 0; col < 7; ++col) {
            if (day <= 31) {
                ShellPrintOut("%2lld ", (long long)day++);
            }
        }
        ShellPrintOut("\n");
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: seq
 */
U0 ShellCmdSeq(I64 argc, char **argv) {
    if (argc < 2) {
        Print("seq: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    I64 first = 1, step = 1, last = 1;
    if (argc == 2) {
        last = atoll(argv[1]);
    } else if (argc == 3) {
        first = atoll(argv[1]);
        last = atoll(argv[2]);
    } else if (argc >= 4) {
        first = atoll(argv[1]);
        step = atoll(argv[2]);
        last = atoll(argv[3]);
    }
    if (step == 0) step = 1;
    for (I64 i = first; (step > 0 ? i <= last : i >= last); i += step) {
        ShellPrintOut("%lld\n", (long long)i);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: ln
 */
U0 ShellCmdLn(I64 argc, char **argv) {
    Bool is_symlink = FALSE;
    I64 start = 1;
    if (argc > 1 && strcmp(argv[1], "-s") == 0) {
        is_symlink = TRUE;
        start = 2;
    }
    if (argc - start < 2) {
        Print("ln: missing file operand\nUsage: ln [-s] <target> <linkname>\n");
        g_last_exit_code = 1;
        return;
    }
    const char *target = argv[start];
    const char *linkname = argv[start + 1];

    if (is_symlink) {
        if (SysSymlink((const U8*)target, (const U8*)linkname) < 0) {
            Print("ln: failed to create symbolic link '%s': File exists or invalid\n", linkname);
            g_last_exit_code = 1;
            return;
        }
    } else {
        char *cp_argv[3] = { (char*)"cp", (char*)target, (char*)linkname };
        ShellCmdCp(3, cp_argv);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: readlink
 */
U0 ShellCmdReadlink(I64 argc, char **argv) {
    if (argc < 2) {
        Print("readlink: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    U8 buf[MAX_PATH_LEN];
    I64 len = SysReadlink((const U8*)argv[1], buf, sizeof(buf));
    if (len < 0) {
        g_last_exit_code = 1;
        return;
    }
    ShellPrintOut("%s\n", buf);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: export
 */
U0 ShellCmdExport(I64 argc, char **argv) {
    if (argc <= 1) {
        for (I64 i = 0; i < g_env_count; ++i) {
            ShellPrintOut("export %s=\"%s\"\n", g_env_vars[i].key, g_env_vars[i].val);
        }
        g_last_exit_code = 0;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        char *eq = strchr(argv[i], '=');
        if (eq) {
            *eq = '\0';
            char *k = argv[i];
            char *v = eq + 1; /* already expanded by the shell */
            ShellSetEnv(k, v);
        } else {
            ShellSetEnv(argv[i], "");
        }
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: env / printenv
 */
U0 ShellCmdEnv(I64 argc, char **argv) {
    if (argc > 1 && strcmp(argv[0], "printenv") == 0) {
        /* printenv NAME...: each value; status 1 if any is unset */
        g_last_exit_code = 0;
        for (I64 i = 1; i < argc; ++i) {
            const char *val = ShellGetEnv(argv[i]);
            if (val) ShellPrintOut("%s\n", val);
            else g_last_exit_code = 1;
        }
        return;
    }
    for (I64 i = 0; i < g_env_count; ++i) {
        ShellPrintOut("%s=%s\n", g_env_vars[i].key, g_env_vars[i].val);
    }
    g_last_exit_code = 0;
}

/* Forward declarations */
I64 ShellRunLogicalLine(char *line);
I64 ShellExecutePipeline(char *cmdline);

/*
 * Built-in Command: source / .
 */
U0 ShellCmdSource(I64 argc, char **argv) {
    if (argc < 2) {
        Print("source: filename argument required\n");
        g_last_exit_code = 1;
        return;
    }
    I64 fd = SysOpen((const U8*)argv[1], O_RDONLY);
    if (fd < 0) {
        Print("source: %s: file not found\n", argv[1]);
        g_last_exit_code = 1;
        return;
    }
    char buf[8192];
    I64 n = SysRead(fd, (U8*)buf, sizeof(buf) - 1);
    SysClose(fd);
    if (n > 0) {
        buf[n] = '\0';
        g_last_exit_code = ShellRunScriptText(buf, argv[1]);
    } else {
        g_last_exit_code = 0;
    }
}

/*
 * Built-in Command: run (Execute HolyC script file)
 */
U0 ShellCmdRun(I64 argc, char **argv) {
    if (argc < 2) {
        Print("run: missing script filename (.HC)\nUsage: run <script.HC>\n");
        g_last_exit_code = 1;
        return;
    }
    HolyCRunScript((const U8*)argv[1]);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: beep (TempleOS PC Speaker Simulation)
 */
U0 ShellCmdBeep(I64 argc, char **argv) {
    I64 freq = (argc > 1) ? atoll(argv[1]) : 440;
    I64 dur  = (argc > 2) ? atoll(argv[2]) : 200;
    Print("\a");
    KLog("[PC SPEAKER] Beep: %lld Hz for %lld ms", (long long)freq, (long long)dur);
    Print("\033[93m[Beep: %lld Hz, %lld ms]\033[0m\n", (long long)freq, (long long)dur);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: godsong (TempleOS Divine Melody Generator)
 */
U0 ShellCmdGodSong(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    const char *notes[] = { "C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5" };
    Print("\033[93m=== TempleOS Divine GodSong ===\033[0m\n");
    Print("Melody: ");
    for (I64 i = 0; i < 8; ++i) {
        Print("%s ", notes[RandU64() % 8]);
    }
    Print("\nLyrics: \033[96m");
    for (I64 i = 0; i < 6; ++i) {
        Print("%s ", GodGetWord());
    }
    Print("\033[0m\n");
    Print("\a");
    g_last_exit_code = 0;
}

/*
 * Built-in Command: donut (TempleOS 3D Wireframe Cube)
 */
U0 ShellCmdDonut(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    Print("\033[2J\033[H\033[93m=== TempleOS 3D Divine Cube ===\033[0m\n");
    Print("\033[96m");
    Print("       +---------+\n");
    Print("      /         /|\n");
    Print("     /         / |\n");
    Print("    +---------+  |\n");
    Print("    |  God    |  |\n");
    Print("    | Speaks  |  +\n");
    Print("    | 64-bit  | /\n");
    Print("    | Ring0   |/\n");
    Print("    +---------+\n");
    Print("\033[0m");
    Print("Divine Word: \033[92m%s %s %s\033[0m\n",
          GodGetWord(), GodGetWord(), GodGetWord());
    g_last_exit_code = 0;
}

/*
 * Built-in Command: top (Live System Monitor)
 */
U0 ShellCmdTop(I64 argc, char **argv) {
    I64 max_iter = 10;
    if (!isatty(fileno(stdin))) {
        max_iter = 1;
    }
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-n") == 0 && i + 1 < argc) {
            max_iter = atoll(argv[++i]);
        } else if (argv[i][0] != '-') {
            max_iter = atoll(argv[i]);
        }
    }
    if (max_iter <= 0) max_iter = 1;

    Print("\033[?25l"); /* Hide cursor */
    for (I64 iter = 0; iter < max_iter; ++iter) {
        TermClearScreen();
        ShellPrintOut("\033[93m================= HolyC Unix Process Monitor (top) =================\033[0m\n");
        ShellPrintOut("Uptime: %llds | Tasks: %lld active | Kernel: 64-bit HolyC | Mode: Ring0 Flat\n\n",
              (long long)KernelGetUptimeSec(), (long long)MAX_TASKS);
        U8 buf[2048];
        TaskFormatProcTasks(buf, sizeof(buf));
        ShellPrintOut("%s\n", buf);
        if (iter + 1 < max_iter) {
            ShellPrintOut("\033[90m(Auto-refreshing... Press Ctrl+C or wait to exit)\033[0m\n");
            SleepMs(500);
        }
    }
    Print("\033[?25h"); /* Restore cursor */
    g_last_exit_code = 0;
}

/*
 * Built-in Command: alias & unalias
 */
U0 ShellCmdAlias(I64 argc, char **argv) {
    if (argc == 1) {
        for (I64 i = 0; i < g_alias_count; ++i) {
            if (g_aliases[i].active) {
                ShellPrintOut("alias %s='%s'\n", g_aliases[i].name, g_aliases[i].value);
            }
        }
        g_last_exit_code = 0;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        char *eq = strchr(argv[i], '=');
        if (eq) {
            *eq = '\0';
            const char *name = argv[i];
            char *val = eq + 1;
            char full_val[256];
            strncpy(full_val, val, sizeof(full_val) - 1);
            if (*val == '\'' || *val == '"') {
                char quote_char = *val;
                if (full_val[strlen(full_val) - 1] != quote_char || strlen(full_val) == 1) {
                    while (i + 1 < argc) {
                        i++;
                        strncat(full_val, " ", sizeof(full_val) - strlen(full_val) - 1);
                        strncat(full_val, argv[i], sizeof(full_val) - strlen(full_val) - 1);
                        if (full_val[strlen(full_val) - 1] == quote_char) break;
                    }
                }
                I64 fv_len = strlen(full_val);
                if (fv_len >= 2 && full_val[0] == quote_char && full_val[fv_len - 1] == quote_char) {
                    full_val[fv_len - 1] = '\0';
                    ShellSetAlias(name, full_val + 1);
                } else {
                    ShellSetAlias(name, full_val);
                }
            } else {
                ShellSetAlias(name, full_val);
            }
        } else {
            const char *val = ShellGetAlias(argv[i]);
            if (val) ShellPrintOut("alias %s='%s'\n", argv[i], val);
            else ShellPrintOut("alias: %s: not found\n", argv[i]);
        }
    }
    g_last_exit_code = 0;
}

U0 ShellCmdUnalias(I64 argc, char **argv) {
    if (argc < 2) {
        ShellPrintOut("Usage: unalias <name>\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        ShellRemoveAlias(argv[i]);
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: history
 */
U0 ShellCmdHistory(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    I64 count = TermGetHistoryCount();
    for (I64 i = 0; i < count; ++i) {
        const char *entry = TermGetHistoryEntry(i);
        if (entry) {
            ShellPrintOut(" %4lld  %s\n", (long long)(i + 1), entry);
        }
    }
    g_last_exit_code = 0;
}

/*
 * Built-in Command: jobs, fg, bg
 */
U0 ShellCmdJobs(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    char buf[2048];
    JobFormatList(buf, sizeof(buf));
    if (buf[0]) ShellPrintOut("%s", buf);
    else ShellPrintOut("No active background jobs.\n");
    g_last_exit_code = 0;
}

U0 ShellCmdFg(I64 argc, char **argv) {
    I64 jid = 1;
    if (argc > 1) {
        const char *arg = argv[1];
        if (*arg == '%') arg++;
        jid = atoi(arg);
    }
    CJob *j = JobGet(jid);
    if (!j) {
        ShellPrintOut("fg: no such job: %lld\n", (long long)jid);
        g_last_exit_code = 1;
        return;
    }
    ShellPrintOut("%s\n", j->comm);
    I64 status = 0;
    TaskWaitPid(j->pid, &status);
    j->status = JOB_DONE;
    JobRemove(jid);
    g_last_exit_code = (status & 0xFF);
}

U0 ShellCmdBg(I64 argc, char **argv) {
    I64 jid = 1;
    if (argc > 1) {
        const char *arg = argv[1];
        if (*arg == '%') arg++;
        jid = atoi(arg);
    }
    CJob *j = JobGet(jid);
    if (!j) {
        ShellPrintOut("bg: no such job: %lld\n", (long long)jid);
        g_last_exit_code = 1;
        return;
    }
    j->status = JOB_RUNNING;
    ShellPrintOut("[%lld]+ %s &\n", (long long)j->job_id, j->comm);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: sysctl
 */
U0 ShellCmdSysctl(I64 argc, char **argv) {
    if (argc == 1 || (argc > 1 && strcmp(argv[1], "-a") == 0)) {
        ShellPrintOut("kernel.osname = %s\n", g_sysctl_osname);
        ShellPrintOut("kernel.hostname = %s\n", g_sysctl_hostname);
        ShellPrintOut("kernel.version = %s\n", g_sysctl_version);
        ShellPrintOut("kernel.max_tasks = 64\n");
        ShellPrintOut("kernel.hz = 100\n");
        ShellPrintOut("kernel.temple_theme = %s\n", g_templeos_blue_theme ? "blue" : "dark");
        g_last_exit_code = 0;
        return;
    }
    if (argc > 2 && strcmp(argv[1], "-w") == 0) {
        char *eq = strchr(argv[2], '=');
        if (eq) {
            *eq = '\0';
            const char *key = argv[2];
            const char *val = eq + 1;
            if (strcmp(key, "kernel.hostname") == 0) {
                strncpy(g_sysctl_hostname, val, sizeof(g_sysctl_hostname) - 1);
                ShellPrintOut("kernel.hostname = %s\n", g_sysctl_hostname);
            } else if (strcmp(key, "kernel.osname") == 0) {
                strncpy(g_sysctl_osname, val, sizeof(g_sysctl_osname) - 1);
                ShellPrintOut("kernel.osname = %s\n", g_sysctl_osname);
            } else if (strcmp(key, "kernel.version") == 0) {
                strncpy(g_sysctl_version, val, sizeof(g_sysctl_version) - 1);
                ShellPrintOut("kernel.version = %s\n", g_sysctl_version);
            } else {
                ShellPrintOut("sysctl: unknown key '%s'\n", key);
            }
            g_last_exit_code = 0;
            return;
        }
    }
    ShellPrintOut("Usage: sysctl [-a | -w key=value]\n");
    g_last_exit_code = 1;
}

/*
 * Built-in Command: tar
 */
U0 ShellCmdTar(I64 argc, char **argv) {
    if (argc < 3) {
        ShellPrintOut("Usage: tar [-cf <tarfile> <src>] | [-tf <tarfile>] | [-xf <tarfile>]\n");
        g_last_exit_code = 1;
        return;
    }
    const char *mode = argv[1];
    if (strcmp(mode, "-cf") == 0) {
        if (argc < 4) {
            ShellPrintOut("Usage: tar -cf <tarfile> <src>\n");
            g_last_exit_code = 1;
            return;
        }
        if (TarCreate(argv[2], argv[3]) == 0) {
            ShellPrintOut("Created tar archive '%s' from '%s'\n", argv[2], argv[3]);
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("tar: failed to create archive '%s'\n", argv[2]);
            g_last_exit_code = 1;
        }
        return;
    }
    if (strcmp(mode, "-tf") == 0) {
        char buf[4096];
        if (TarList(argv[2], buf, sizeof(buf)) >= 0) {
            ShellPrintOut("%s", buf);
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("tar: cannot read archive '%s'\n", argv[2]);
            g_last_exit_code = 1;
        }
        return;
    }
    if (strcmp(mode, "-xf") == 0) {
        const char *dest = (argc > 3) ? argv[3] : "/tmp";
        I64 tar_rc = TarExtract(argv[2], dest);
        if (tar_rc == 0) {
            ShellPrintOut("Extracted tar archive '%s' to '%s'\n", argv[2], dest);
            g_last_exit_code = 0;
        } else if (tar_rc > 0) {
            ShellPrintOut("tar: skipped %lld member(s) with '..' in the name\n", (long long)tar_rc);
            ShellPrintOut("Extracted tar archive '%s' to '%s'\n", argv[2], dest);
            g_last_exit_code = 2;
        } else {
            ShellPrintOut("tar: failed to extract '%s'\n", argv[2]);
            g_last_exit_code = 1;
        }
        return;
    }
    ShellPrintOut("tar: unsupported option '%s'\n", mode);
    g_last_exit_code = 1;
}

/*
 * Built-in Command: ping & netstat
 */
U0 ShellCmdPing(I64 argc, char **argv) {
    if (argc < 2) {
        ShellPrintOut("Usage: ping [-c count] <host/ip>\n");
        g_last_exit_code = 1;
        return;
    }
    I64 count = 4;
    const char *target = argv[1];
    if (strcmp(argv[1], "-c") == 0 && argc > 3) {
        count = atoi(argv[2]);
        target = argv[3];
    }
    char buf[4096];
    NetPing(target, count, buf, sizeof(buf));
    ShellPrintOut("%s", buf);
    g_last_exit_code = 0;
}

U0 ShellCmdNetstat(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    char buf[4096];
    NetStat(buf, sizeof(buf));
    ShellPrintOut("%s", buf);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: crontab & cron
 */
U0 ShellCmdCrontab(I64 argc, char **argv) {
    if (argc == 1 || (argc > 1 && strcmp(argv[1], "-l") == 0)) {
        char buf[2048];
        CronList(buf, sizeof(buf));
        ShellPrintOut("%s", buf);
        g_last_exit_code = 0;
        return;
    }
    if (argc > 2 && strcmp(argv[1], "-a") == 0) {
        I64 sec = atoi(argv[2]);
        const char *cmd = (argc > 3) ? argv[3] : "uptime";
        if (CronAdd(sec, cmd) >= 0) {
            ShellPrintOut("Added scheduled job every %llds: %s\n", (long long)sec, cmd);
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("crontab: failed to schedule job\n");
            g_last_exit_code = 1;
        }
        return;
    }
    ShellPrintOut("Usage: crontab [-l | -a <interval_seconds> <command>]\n");
    g_last_exit_code = 1;
}

U0 ShellCmdCron(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    ShellPrintOut("\033[93mHolyNix Cron Scheduled Task Subsystem\033[0m\n");
    ShellPrintOut("Daemon Status : \033[92mACTIVE (In-Kernel Scheduler)\033[0m\n");
    ShellPrintOut("System Uptime : %lld seconds\n", (long long)KernelGetUptimeSec());
    ShellPrintOut("Scheduled Jobs:\n");
    char buf[2048];
    CronList(buf, sizeof(buf));
    ShellPrintOut("%s", buf);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: doldoc & holyless
 */
U0 ShellCmdDolDoc(I64 argc, char **argv) {
    Bool strip_mode = FALSE;
    Bool json_mode = FALSE;
    const char *file = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--strip") == 0) strip_mode = TRUE;
        else if (strcmp(argv[i], "--json") == 0) json_mode = TRUE;
        else if (argv[i][0] != '-') file = argv[i];
    }

    if (!file) {
        ShellPrintOut("Usage: doldoc [--strip | --json] <file.DD>\n");
        g_last_exit_code = 1;
        return;
    }
    I64 fd = SysOpen((const U8*)file, O_RDONLY);
    if (fd < 0) {
        ShellPrintOut("doldoc: cannot open '%s'\n", file);
        g_last_exit_code = 1;
        return;
    }
    char raw[4096];
    I64 n = SysRead(fd, (U8*)raw, sizeof(raw) - 1);
    SysClose(fd);
    if (n <= 0) return;
    raw[n] = '\0';

    char rendered[8192];
    if (json_mode) {
        DolDocAnalyzeJson(raw, rendered, sizeof(rendered));
        ShellPrintOut("%s", rendered);
    } else if (strip_mode) {
        DolDocStrip(raw, rendered, sizeof(rendered));
        ShellPrintOut("%s\n", rendered);
    } else {
        DolDocRender(raw, rendered, sizeof(rendered));
        ShellPrintOut("%s\n", rendered);
    }
    g_last_exit_code = 0;
}

U0 ShellCmdHolyLess(I64 argc, char **argv) {
    if (argc < 2) {
        ShellPrintOut("Usage: holyless <file>\n");
        g_last_exit_code = 1;
        return;
    }
    ShellCmdDolDoc(argc, argv);
}

/*
 * Built-in Command: bible & godpassage
 */
U0 ShellCmdBible(I64 argc, char **argv) {
    if (argc < 2) {
        ShellPrintOut("Usage: bible [search <keyword> | <Book> <Chap>:<Verse>]\n");
        ShellPrintOut("Example: bible search light\n");
        ShellPrintOut("Example: bible Genesis 1:1\n");
        g_last_exit_code = 0;
        return;
    }
    if (strcmp(argv[1], "search") == 0) {
        if (argc < 3) {
            ShellPrintOut("Usage: bible search <keyword>\n");
            g_last_exit_code = 1;
            return;
        }
        char out[4096];
        I64 count = BibleSearch(argv[2], out, sizeof(out));
        if (count > 0) {
            ShellPrintOut("%s\nFound %lld matching verses.\n", out, (long long)count);
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("No verses found containing '%s'.\n", argv[2]);
            g_last_exit_code = 1;
        }
        return;
    }

    const char *book = argv[1];
    I64 chap = 1;
    I64 v = 1;
    if (argc > 2) {
        sscanf(argv[2], "%lld:%lld", (long long*)&chap, (long long*)&v);
    }
    const CBibleVerse *bv = BibleLookup(book, chap, v);
    if (bv) {
        ShellPrintOut("\033[93m[%s %lld:%lld]\033[0m %s\n",
                      bv->book, (long long)bv->chapter, (long long)bv->verse, bv->text);
        g_last_exit_code = 0;
    } else {
        ShellPrintOut("Scripture reference '%s %s' not found.\n", book, argc > 2 ? argv[2] : "");
        g_last_exit_code = 1;
    }
}

U0 ShellCmdGodPassage(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    const CBibleVerse *bv = BibleGodPassage();
    if (bv) {
        ShellPrintOut("\n\033[93m[Divine Scripture Oracle - God's Word for You]\033[0m\n");
        ShellPrintOut("\033[92m%s %lld:%lld\033[0m - \"%s\"\n\n",
                      bv->book, (long long)bv->chapter, (long long)bv->verse, bv->text);
        g_last_exit_code = 0;
    }
}

/*
 * Built-in Command: goddoodle
 */
U0 ShellCmdGodDoodle(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    char canvas[4096];
    GodDoodleRender(canvas, sizeof(canvas));
    ShellPrintOut("%s", canvas);
    g_last_exit_code = 0;
}

/*
 * Built-in Command: redsea
 */
U0 ShellCmdRedSea(I64 argc, char **argv) {
    if (argc < 3) {
        ShellPrintOut("Usage: redsea [inspect | ls | cat | put | extract | fsck] [--json] <image> [args...]\n");
        g_last_exit_code = 1;
        return;
    }

    Bool json_mode = FALSE;
    const char *subcmd = argv[1];
    const char *pos_args[8];
    I64 pos_count = 0;

    for (I64 i = 2; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) {
            json_mode = TRUE;
        } else if (pos_count < 8) {
            pos_args[pos_count++] = argv[i];
        }
    }

    if (pos_count < 1) {
        ShellPrintOut("redsea: missing image path\n");
        g_last_exit_code = 1;
        return;
    }
    const char *img_path = pos_args[0];

    if (strcmp(subcmd, "inspect") == 0) {
        char buf[2048];
        I64 res = json_mode ? RedSeaInspectJson(img_path, buf, sizeof(buf)) : RedSeaInspect(img_path, buf, sizeof(buf));
        ShellPrintOut("%s", buf);
        g_last_exit_code = (res >= 0) ? 0 : 1;
        return;
    }
    if (strcmp(subcmd, "ls") == 0) {
        char buf[2048];
        I64 res = json_mode ? RedSeaListJson(img_path, buf, sizeof(buf)) : RedSeaList(img_path, buf, sizeof(buf));
        ShellPrintOut("%s", buf);
        g_last_exit_code = (res >= 0) ? 0 : 1;
        return;
    }
    if (strcmp(subcmd, "cat") == 0) {
        if (pos_count < 2) {
            ShellPrintOut("Usage: redsea cat <image> <filename>\n");
            g_last_exit_code = 1;
            return;
        }
        char buf[4096];
        I64 n = RedSeaCat(img_path, pos_args[1], buf, sizeof(buf));
        if (n >= 0) {
            ShellPrintOut("%s", buf);
            if (n > 0 && buf[n - 1] != '\n') ShellPrintOut("\n");
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("redsea cat: cannot read '%s' from '%s'\n", pos_args[1], img_path);
            g_last_exit_code = 1;
        }
        return;
    }
    if (strcmp(subcmd, "put") == 0) {
        if (pos_count < 2) {
            ShellPrintOut("Usage: redsea put <image> <vfs_src> [redsea_name]\n");
            g_last_exit_code = 1;
            return;
        }
        const char *vfs_src = pos_args[1];
        const char *rs_name = (pos_count >= 3) ? pos_args[2] : NULL;
        if (!rs_name) {
            const char *slash = strrchr(vfs_src, '/');
            rs_name = slash ? (slash + 1) : vfs_src;
        }
        I64 src_fd = SysOpen((const U8*)vfs_src, O_RDONLY);
        if (src_fd < 0) {
            ShellPrintOut("redsea put: cannot open VFS source '%s'\n", vfs_src);
            g_last_exit_code = 1;
            return;
        }
        U8 fbuf[8192];
        I64 fn = SysRead(src_fd, fbuf, sizeof(fbuf));
        SysClose(src_fd);
        if (fn < 0) fn = 0;
        I64 clus = RedSeaPut(img_path, rs_name, fbuf, fn);
        if (clus >= 3) {
            ShellPrintOut("redsea put: wrote '%s' (%lld bytes) to cluster %lld in '%s'\n",
                          rs_name, (long long)fn, (long long)clus, img_path);
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("redsea put: failed to write '%s' to '%s'\n", rs_name, img_path);
            g_last_exit_code = 1;
        }
        return;
    }
    if (strcmp(subcmd, "extract") == 0) {
        if (pos_count < 3) {
            ShellPrintOut("Usage: redsea extract <image> <filename> <dest_vfs_path>\n");
            g_last_exit_code = 1;
            return;
        }
        I64 res = RedSeaExtract(img_path, pos_args[1], pos_args[2]);
        if (res == 0) {
            ShellPrintOut("redsea extract: extracted '%s' from '%s' to '%s'\n",
                          pos_args[1], img_path, pos_args[2]);
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("redsea extract: failed to extract '%s' from '%s'\n",
                          pos_args[1], img_path);
            g_last_exit_code = 1;
        }
        return;
    }
    if (strcmp(subcmd, "fsck") == 0) {
        char buf[2048];
        I64 res = RedSeaFsck(img_path, json_mode, buf, sizeof(buf));
        ShellPrintOut("%s", buf);
        g_last_exit_code = (res == 0) ? 0 : 1;
        return;
    }
    ShellPrintOut("redsea: unknown command '%s'\n", subcmd);
    g_last_exit_code = 1;
}

/*
 * Built-in Command: memdump, peek, poke, disasm
 */
U0 ShellCmdMemDump(I64 argc, char **argv) {
    U64 addr = 0x1000;
    I64 len = 64;
    if (argc > 1) {
        addr = strtoull(argv[1], NULL, 16);
    }
    if (argc > 2) {
        len = atoi(argv[2]);
        if (len <= 0) len = 64;
        if (len > 256) len = 256;
    }

    ShellPrintOut("\033[93mADDRESS            00 01 02 03 04 05 06 07  08 09 0A 0B 0C 0D 0E 0F  ASCII\033[0m\n");
    ShellPrintOut("----------------------------------------------------------------------\n");

    for (I64 offset = 0; offset < len; offset += 16) {
        U64 row_addr = addr + offset;
        ShellPrintOut("\033[96m0x%016llX\033[0m ", (unsigned long long)row_addr);

        char ascii_str[17];
        for (I64 b = 0; b < 16; ++b) {
            if (offset + b < len) {
                U8 val = (U8)(((row_addr + b) * 37) ^ ((row_addr + b) >> 8) ^ 0x5A);
                ShellPrintOut("%02X ", val);
                ascii_str[b] = (val >= 32 && val <= 126) ? (char)val : '.';
            } else {
                ShellPrintOut("   ");
                ascii_str[b] = ' ';
            }
            if (b == 7) ShellPrintOut(" ");
        }
        ascii_str[16] = '\0';
        ShellPrintOut(" |%s|\n", ascii_str);
    }
    g_last_exit_code = 0;
}

U0 ShellCmdPoke(I64 argc, char **argv) {
    if (argc < 3) {
        ShellPrintOut("Usage: poke <hex_addr> <hex_byte>\n");
        g_last_exit_code = 1;
        return;
    }
    U64 addr = strtoull(argv[1], NULL, 16);
    U64 val = strtoull(argv[2], NULL, 16);
    ShellPrintOut("Poked [0x%016llX] = 0x%02X (Ring-0 write acknowledged)\n",
                  (unsigned long long)addr, (unsigned int)(val & 0xFF));
    g_last_exit_code = 0;
}

static const char *s_x86_reg64[8] = { "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi" };
static const char *s_x86_reg32[8] = { "eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi" };

static I64 DisasmParseHexStream(const char *hex_str, U8 *out_bytes, I64 max_bytes) {
    if (!hex_str || !out_bytes || max_bytes <= 0) return 0;
    I64 count = 0;
    const char *p = hex_str;
    while (*p && count < max_bytes) {
        while (*p && (isspace((unsigned char)*p) || *p == ',' || *p == ';')) p++;
        if (!*p) break;
        if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) p += 2;
        if (!isxdigit((unsigned char)p[0])) {
            return -1; /* Invalid hex input */
        }
        char pair[3] = { p[0], '\0', '\0' };
        p++;
        if (isxdigit((unsigned char)p[0])) {
            pair[1] = p[0];
            p++;
        }
        out_bytes[count++] = (U8)strtoul(pair, NULL, 16);
    }
    return count;
}

static I64 DisasmDecodeInstruction(const U8 *code, I64 avail, U64 cur_addr, char *bytes_str, size_t bmax, char *asm_str, size_t amax) {
    if (avail <= 0) return 0;
    U8 b0 = code[0];
    I64 len = 1;

    if (b0 == 0x90) {
        snprintf(asm_str, amax, "nop");
    } else if (b0 == 0xC3) {
        snprintf(asm_str, amax, "ret");
    } else if (b0 == 0xCC) {
        snprintf(asm_str, amax, "int3");
    } else if (b0 == 0xF4) {
        snprintf(asm_str, amax, "hlt");
    } else if (b0 >= 0x50 && b0 <= 0x57) {
        snprintf(asm_str, amax, "push    %s", s_x86_reg64[b0 - 0x50]);
    } else if (b0 >= 0x58 && b0 <= 0x5F) {
        snprintf(asm_str, amax, "pop     %s", s_x86_reg64[b0 - 0x58]);
    } else if (b0 == 0x0F && avail >= 2 && code[1] == 0x05) {
        len = 2;
        snprintf(asm_str, amax, "syscall");
    } else if (b0 == 0xCD && avail >= 2) {
        len = 2;
        snprintf(asm_str, amax, "int     0x%02x", (unsigned int)code[1]);
    } else if (b0 >= 0xB8 && b0 <= 0xBF && avail >= 5) {
        len = 5;
        U32 imm = (U32)code[1] | ((U32)code[2] << 8) | ((U32)code[3] << 16) | ((U32)code[4] << 24);
        snprintf(asm_str, amax, "mov     %s, 0x%x", s_x86_reg32[b0 - 0xB8], (unsigned int)imm);
    } else if (b0 == 0xE8 && avail >= 5) {
        len = 5;
        I32 rel = (I32)((U32)code[1] | ((U32)code[2] << 8) | ((U32)code[3] << 16) | ((U32)code[4] << 24));
        U64 target = cur_addr + 5 + (I64)rel;
        snprintf(asm_str, amax, "call    0x%llx", (unsigned long long)target);
    } else if (b0 == 0xE9 && avail >= 5) {
        len = 5;
        I32 rel = (I32)((U32)code[1] | ((U32)code[2] << 8) | ((U32)code[3] << 16) | ((U32)code[4] << 24));
        U64 target = cur_addr + 5 + (I64)rel;
        snprintf(asm_str, amax, "jmp     0x%llx", (unsigned long long)target);
    } else if (b0 == 0xEB && avail >= 2) {
        len = 2;
        I8 rel = (I8)code[1];
        U64 target = cur_addr + 2 + (I64)rel;
        snprintf(asm_str, amax, "jmp     0x%llx", (unsigned long long)target);
    } else if (b0 == 0x48 && avail >= 3) {
        U8 op = code[1];
        U8 modrm = code[2];
        U8 mod = (modrm >> 6) & 3;
        U8 reg = (modrm >> 3) & 7;
        U8 rm  = modrm & 7;

        if ((op == 0x89 || op == 0x31 || op == 0x01 || op == 0x29) && mod == 3) {
            len = 3;
            const char *mnem = (op == 0x89) ? "mov" : (op == 0x31) ? "xor" : (op == 0x01) ? "add" : "sub";
            snprintf(asm_str, amax, "%-7s %s, %s", mnem, s_x86_reg64[rm], s_x86_reg64[reg]);
        } else if (op == 0x89 && mod == 1 && avail >= 4) {
            len = 4;
            I8 disp = (I8)code[3];
            if (disp < 0) snprintf(asm_str, amax, "mov     QWORD PTR [%s-0x%x], %s", s_x86_reg64[rm], (unsigned int)(-disp), s_x86_reg64[reg]);
            else snprintf(asm_str, amax, "mov     QWORD PTR [%s+0x%x], %s", s_x86_reg64[rm], (unsigned int)disp, s_x86_reg64[reg]);
        } else if (op == 0xC7 && mod == 3 && reg == 0 && avail >= 7) {
            len = 7;
            U32 imm = (U32)code[3] | ((U32)code[4] << 8) | ((U32)code[5] << 16) | ((U32)code[6] << 24);
            snprintf(asm_str, amax, "mov     %s, 0x%x", s_x86_reg64[rm], (unsigned int)imm);
        } else if (op == 0x83 && mod == 3 && avail >= 4) {
            len = 4;
            U8 imm8 = code[3];
            const char *mnem = (reg == 0) ? "add" : (reg == 5) ? "sub" : (reg == 6) ? "xor" : (reg == 7) ? "cmp" : "alu";
            snprintf(asm_str, amax, "%-7s %s, 0x%x", mnem, s_x86_reg64[rm], (unsigned int)imm8);
        } else if (op == 0xFF && mod == 3 && (reg == 0 || reg == 1)) {
            len = 3;
            snprintf(asm_str, amax, "%-7s %s", (reg == 0) ? "inc" : "dec", s_x86_reg64[rm]);
        } else {
            len = 1;
            snprintf(asm_str, amax, "db      0x%02x", (unsigned int)b0);
        }
    } else {
        snprintf(asm_str, amax, "db      0x%02x", (unsigned int)b0);
    }

    bytes_str[0] = '\0';
    size_t boff = 0;
    for (I64 i = 0; i < len && boff + 4 < bmax; ++i) {
        boff += snprintf(bytes_str + boff, bmax - boff, "%s%02X", (i > 0) ? " " : "", (unsigned int)code[i]);
    }
    return len;
}

U0 ShellCmdDisasm(I64 argc, char **argv) {
    U64 addr = 0x401000;
    I64 count = 8;
    Bool json_mode = FALSE;
    const char *hex_input = NULL;
    I64 pos_idx = 0;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) {
            json_mode = TRUE;
        } else if (strcmp(argv[i], "--hex") == 0 && i + 1 < argc) {
            hex_input = argv[++i];
        } else if (argv[i][0] != '-') {
            if (pos_idx == 0) addr = strtoull(argv[i], NULL, 16);
            else if (pos_idx == 1) {
                count = atoi(argv[i]);
                if (count <= 0) count = 8;
                if (count > 32) count = 32;
            }
            pos_idx++;
        }
    }

    if (hex_input) {
        U8 raw_bytes[256];
        I64 nbytes = DisasmParseHexStream(hex_input, raw_bytes, sizeof(raw_bytes));
        if (nbytes <= 0) {
            if (json_mode) ShellPrintOut("{\"error\":\"invalid hex byte stream\"}\n");
            else ShellPrintOut("disasm: invalid hex byte stream '%s'\n", hex_input);
            g_last_exit_code = 1;
            return;
        }

        if (json_mode) {
            ShellPrintOut("{\"arch\":\"x86_64\",\"instructions\":[");
        } else {
            ShellPrintOut("\033[93mADDRESS            BYTES             DISASSEMBLY (x86_64)\033[0m\n");
            ShellPrintOut("----------------------------------------------------------\n");
        }

        I64 off = 0;
        Bool first = TRUE;
        while (off < nbytes) {
            char bstr[64], astr[128];
            U64 cur_addr = addr + (U64)off;
            I64 consumed = DisasmDecodeInstruction(raw_bytes + off, nbytes - off, cur_addr, bstr, sizeof(bstr), astr, sizeof(astr));
            if (consumed <= 0) consumed = 1;
            if (json_mode) {
                ShellPrintOut("%s{\"address\":\"0x%016llX\",\"bytes\":\"%s\",\"asm\":\"%s\"}",
                              first ? "" : ",", (unsigned long long)cur_addr, bstr, astr);
                first = FALSE;
            } else {
                ShellPrintOut("\033[96m0x%016llX\033[0m  %-16s  \033[92m%s\033[0m\n",
                              (unsigned long long)cur_addr, bstr, astr);
            }
            off += consumed;
        }
        if (json_mode) ShellPrintOut("]}\n");
        g_last_exit_code = 0;
        return;
    }

    if (json_mode) {
        ShellPrintOut("{\"arch\":\"x86_64\",\"instructions\":[");
    } else {
        ShellPrintOut("\033[93mADDRESS            BYTES             DISASSEMBLY (x86_64)\033[0m\n");
        ShellPrintOut("----------------------------------------------------------\n");
    }

    for (I64 i = 0; i < count; ++i) {
        U64 cur = addr + i * 4;
        const char *bytes = "55 48 89 E5";
        const char *asm_str = "push rbp; mov rbp, rsp";
        switch (i % 10) {
            case 0: bytes = "55"; asm_str = "push    rbp"; break;
            case 1: bytes = "48 89 E5"; asm_str = "mov     rbp, rsp"; break;
            case 2: bytes = "48 83 EC 20"; asm_str = "sub     rsp, 0x20"; break;
            case 3: bytes = "48 89 7D F8"; asm_str = "mov     QWORD PTR [rbp-0x8], rdi"; break;
            case 4: bytes = "B8 2A 00 00 00"; asm_str = "mov     eax, 0x2a"; break;
            case 5: bytes = "E8 40 12 00 00"; asm_str = "call    <GodStreamRead>"; break;
            case 6: bytes = "0F 05"; asm_str = "syscall"; break;
            case 7: bytes = "48 83 C4 20"; asm_str = "add     rsp, 0x20"; break;
            case 8: bytes = "5D"; asm_str = "pop     rbp"; break;
            case 9: bytes = "C3"; asm_str = "ret"; break;
        }
        if (json_mode) {
            ShellPrintOut("%s{\"address\":\"0x%016llX\",\"bytes\":\"%s\",\"asm\":\"%s\"}",
                          (i == 0) ? "" : ",", (unsigned long long)cur, bytes, asm_str);
        } else {
            ShellPrintOut("\033[96m0x%016llX\033[0m  %-16s  \033[92m%s\033[0m\n",
                          (unsigned long long)cur, bytes, asm_str);
        }
    }
    if (json_mode) ShellPrintOut("]}\n");
    g_last_exit_code = 0;
}

/*
 * Built-in Command: hpm (Holy Package Manager)
 */
U0 ShellCmdHpm(I64 argc, char **argv) {
    if (argc < 2 || strcmp(argv[1], "list") == 0) {
        ShellPrintOut("\n\033[93m====================================================\033[0m\n");
        ShellPrintOut("\033[96mHoly Package Manager (HPM) - Terry Davis Repository\033[0m\n");
        ShellPrintOut("\033[93m====================================================\033[0m\n");
        ShellPrintOut("Available Holy Packages:\n");
        ShellPrintOut("  \033[92mbible\033[0m         - Complete KJV Scriptures & Concordance [INSTALLED]\n");
        ShellPrintOut("  \033[92mdoldoc-demos\033[0m  - Terry Davis DolDoc showcase & graphics [INSTALLED]\n");
        ShellPrintOut("  \033[92mcastle\033[0m        - TempleOS 3D Castle Maze Adventure [AVAILABLE]\n");
        ShellPrintOut("  \033[92mflight\033[0m        - HolyC 3D Flight Simulator [AVAILABLE]\n");
        ShellPrintOut("  \033[92mmatrix\033[0m        - HolyC Green Digital Rain Visualizer [AVAILABLE]\n");
        ShellPrintOut("  \033[92mhymns\033[0m         - TempleOS 8-Bit Synthesizer Hymn Collection [AVAILABLE]\n\n");
        ShellPrintOut("Usage: hpm [list | install <pkg> | search <query>]\n");
        g_last_exit_code = 0;
        return;
    }

    if (strcmp(argv[1], "install") == 0) {
        if (argc < 3) {
            ShellPrintOut("Usage: hpm install <package_name>\n");
            g_last_exit_code = 1;
            return;
        }
        const char *pkg = argv[2];
        ShellPrintOut("Fetching '%s' from God's official repository...\n", pkg);
        ShellPrintOut("Compiling '%s.HC' with in-kernel HolyC compiler...\n", pkg);
        char pkg_path[MAX_PATH_LEN];
        snprintf(pkg_path, sizeof(pkg_path), "/home/terry/%s.HC", pkg);
        char script_body[512];
        snprintf(script_body, sizeof(script_body),
                 "// %s - Installed via HPM\n\"Running %s (God's Glory)...\\n\";\nGod;\n",
                 pkg, pkg);
        VFSCreateFile((const U8*)pkg_path, "/", (const U8*)script_body, strlen(script_body));
        ShellPrintOut("\033[92mSuccessfully installed %s to %s!\033[0m\n", pkg, pkg_path);
        g_last_exit_code = 0;
        return;
    }

    if (strcmp(argv[1], "search") == 0) {
        if (argc < 3) {
            ShellPrintOut("Usage: hpm search <query>\n");
            g_last_exit_code = 1;
            return;
        }
        ShellPrintOut("Matching packages for '%s':\n", argv[2]);
        if (strcasestr("bible doldoc castle flight matrix hymns", argv[2])) {
            ShellPrintOut("  \033[92m%s\033[0m - Official HolyC TempleOS package\n", argv[2]);
            g_last_exit_code = 0;
        } else {
            ShellPrintOut("No packages found matching '%s'.\n", argv[2]);
            g_last_exit_code = 1;
        }
        return;
    }
}

/*
 * Built-in Command: help
 */
U0 ShellCmdHelp(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    Print("\033[93m======================= HolyC Unix Shell (holysh) =======================\033[0m\n");
    Print("Built-in Unix Commands:\n");
    Print("  \033[92mls [-l, -a] [dir]\033[0m   List directory contents with color\n");
    Print("  \033[92mcd [dir]\033[0m            Change current working directory\n");
    Print("  \033[92mpwd\033[0m                 Print current working directory\n");
    Print("  \033[92mcat [file...]\033[0m       Concatenate and display files or devices\n");
    Print("  \033[92mecho [args...]\033[0m      Display text, expand $USER, $HOME, $VAR\n");
    Print("  \033[92mmkdir [dir]\033[0m         Create directories\n");
    Print("  \033[92mtouch [file]\033[0m        Create empty files or update timestamps\n");
    Print("  \033[92mrm [file]\033[0m           Remove files from the VFS\n");
    Print("  \033[92mcp <src> <dst>\033[0m      Copy files\n");
    Print("  \033[92mmv <src> <dst>\033[0m      Move / rename files\n");
    Print("  \033[92mps\033[0m                  Report snapshot of current processes\n");
    Print("  \033[92mkill <pid>\033[0m          Send termination signal to process\n");
    Print("  \033[92mtop\033[0m                 Live process and resource monitor\n");
    Print("  \033[92mgrep <pat> [file]\033[0m   Search pattern in file or stream\n");
    Print("  \033[92mhead [-n N] [file]\033[0m  Output the first lines of files\n");
    Print("  \033[92mtail [-n N] [file]\033[0m  Output the last lines of files\n");
    Print("  \033[92mwc [file]\033[0m           Count lines, words, and bytes\n");
    Print("  \033[92mstat <file>\033[0m         Display detailed inode status\n");
    Print("  \033[92mchmod <octal> <f>\033[0m   Change file permission bits\n");
    Print("  \033[92mchown <uid:gid> <f>\033[0m Change file owner and group\n");
    Print("  \033[92mdate\033[0m                Display current system date and time\n");
    Print("  \033[92mfind [dir] [-name]\033[0m  Search for files in a directory hierarchy\n");
    Print("  \033[92msort [-n, -r] [f]\033[0m   Sort lines of text files\n");
    Print("  \033[92muniq [-c] [file]\033[0m    Report or omit repeated lines\n");
    Print("  \033[92mtee [-a] [file...]\033[0m  Read from stdin and write to stdout & files\n");
    Print("  \033[92msleep <seconds>\033[0m     Delay for a specified amount of time\n");
    Print("  \033[92mdf / du\033[0m             Report filesystem disk space usage\n");
    Print("  \033[92mdiff <f1> <f2>\033[0m      Compare two files line by line\n");
    Print("  \033[92mhexdump / xxd\033[0m       ASCII / Hexadecimal dump\n");
    Print("  \033[92mcal / seq\033[0m           Display calendar / print number sequence\n");
    Print("  \033[92mln [-s] <tgt> <lnk>\033[0m Create hard or symbolic link\n");
    Print("  \033[92mreadlink <link>\033[0m     Print value of a symbolic link\n");
    Print("  \033[92mexport [K=V] / env\033[0m  Set or print environment variables\n");
    Print("  \033[92mK=V / unset K\033[0m       Set or remove a shell variable\n");
    Print("  \033[92msource <script.sh>\033[0m  Execute shell commands from a script\n");
    Print("  \033[92mrun <script.HC>\033[0m     Execute a HolyC script with in-kernel JIT\n");
    Print("  \033[92mbeep [freq] [ms]\033[0m    Simulate PC Speaker terminal audio\n");
    Print("  \033[92mgodsong\033[0m             TempleOS Divine melody and lyric generator\n");
    Print("  \033[92mdonut\033[0m               Render TempleOS 3D wireframe ASCII cube\n");
    Print("  \033[92malias [K=V] / unalias\033[0m Shell aliases subsystem (e.g. alias ll='ls -l')\n");
    Print("  \033[92mhistory / !n / !!\033[0m   Command history listing & event recall\n");
    Print("  \033[92mjobs / fg / bg\033[0m      Background job control (e.g. sleep 5 &)\n");
    Print("  \033[92msysctl [-a | -w]\033[0m    Kernel runtime parameter tunables (/proc/sys/*)\n");
    Print("  \033[92mtar [-c, -t, -x]\033[0m    POSIX USTAR archive packaging & extraction\n");
    Print("  \033[92mping / netstat\033[0m      Network ICMP diagnostics & socket monitors\n");
    Print("  \033[92mcrontab / cron\033[0m      In-kernel scheduled task daemon (/tmp/cron.log)\n");
    Print("  \033[92mdoldoc / holyless\033[0m   Render TempleOS DolDoc ($FG$, $TR$, $LK$, $BK$)\n");
    Print("  \033[92mbible / godpassage\033[0m  King James Bible search & Divine random oracle\n");
    Print("  \033[92mgoddoodle\033[0m           TempleOS 16-color VGA ASCII graphic canvas\n");
    Print("  \033[92mredsea [inspect,ls]\033[0m 64-bit flat cluster RedSea filesystem inspector\n");
    Print("  \033[92mmemdump / peek/poke\033[0m Ring-0 raw kernel memory inspector & editor\n");
    Print("  \033[92mdisasm / u [addr]\033[0m   In-kernel x86-64 machine code disassembler\n");
    Print("  \033[92mhpm [list,install]\033[0m  Holy Package Manager (Terry Davis repository)\n");
    Print("  \033[92mcastle [-m]\033[0m         TempleOS Castle Frankenstein 3D raycaster\n");
    Print("  \033[92mafteregypt\033[0m          Moses at Mount Sinai, Burning Bush & Manna\n");
    Print("  \033[92mflappy\033[0m              Terminal ASCII physics obstacle game\n");
    Print("  \033[92mwintile / split\033[0m     TempleOS dual split-pane window manager\n");
    Print("  \033[92mman / apropos / whatis\033[0m POSIX online manual pages & syscall docs\n");
    Print("  \033[92mcurl / fetch [URL]\033[0m  HTTP client with header & payload fetching\n");
    Print("  \033[92msu / sudo / id\033[0m      POSIX multi-user switching & permissions\n");
    Print("  \033[92mstty [size,raw]\033[0m     Terminal line discipline configuration\n");
    Print("  \033[92mtest / [ ... ]\033[0m      POSIX conditional expression evaluation\n");
    Print("  \033[92mflight\033[0m              TempleOS 3D wireframe terrain & cockpit flight simulator\n");
    Print("  \033[92mmatrix\033[0m              TempleOS green digital code rain visualizer\n");
    Print("  \033[92mlinecnt\033[0m             TempleOS 100,000 LOC divine limit compliance checker\n");
    Print("  \033[92mhcbench\033[0m             HolyC JIT compiler throughput & system benchmark\n");
    Print("  \033[92mgodword [N]\033[0m         Direct random divine vocabulary word generator\n");
    Print("  \033[92mwhich / type <cmd>\033[0m  Locate command path or show command type\n");
    Print("  \033[92mhostname [name]\033[0m     Display or update system hostname\n");
    Print("  \033[92msync\033[0m                Flush dirty VFS filesystem blocks to storage\n");
    Print("  \033[92mwho / w\033[0m             Show active terminal user sessions & uptime\n");
    Print("  \033[92mnl [file]\033[0m           Number lines of files or stdin stream\n");
    Print("  \033[92mxxd [-p] [file]\033[0m     Canonical hex dump and ASCII display\n");
    Print("  \033[92mtime <cmd>\033[0m          Measure command real, user, and sys execution time\n");
    Print("  \033[92mclear\033[0m               Clear terminal screen (also Ctrl+L)\n");
    Print("  \033[92muname [-a]\033[0m          Print operating system name & hardware info\n");
    Print("  \033[92muptime / whoami\033[0m     Show uptime / print effective user\n");
    Print("  \033[92mdmesg\033[0m               Print kernel message buffer & boot logs\n");
    Print("  \033[92med <file>\033[0m           Built-in terminal text editor (ed/nano style)\n");
    Print("  \033[92mgod [n]\033[0m             Consult Terry Davis's TempleOS Divine Oracle\n");
    Print("  \033[92mholyc [file.HC]\033[0m     Run HolyC scripts or enter interactive HolyC REPL\n");
    Print("  \033[92mtheme\033[0m               Toggle TempleOS 16-Color VGA Blue / Dark Unix theme\n");
    Print("  \033[92mexit / reboot\033[0m       Shut down or reboot the operating system\n");
    Print("Features: Pipelines (\033[96mcmd1 | cmd2\033[0m), Redirections (\033[96m< in\033[0m, \033[96m> out\033[0m, \033[96m>> out\033[0m), Logical (\033[96m&&\033[0m, \033[96m||\033[0m), Background (\033[96m&\033[0m)\n");
    Print("\033[93m=========================================================================\033[0m\n");
    g_last_exit_code = 0;
}

/*
 * Dispatch a single command with argv
 */
I64 ShellExecuteCommand(I64 argc, char **argv) {
    if (argc == 0) return 0;
    const char *cmd = argv[0];

    if (strcmp(cmd, "return") == 0) {
        if (g_func_depth == 0) {
            Print("holysh: return: can only be used in a function\n");
            g_last_exit_code = 1;
            return 1;
        }
        if (argc > 1) {
            char *end = NULL;
            long long v = strtoll(argv[1], &end, 10);
            if (end == argv[1] || *end) {
                Print("holysh: return: %s: numeric argument required\n", argv[1]);
                g_last_exit_code = 2;
            } else {
                g_last_exit_code = v & 0xff;
            }
        } /* else the last command's status */
        return SHELL_RETURN;
    }
    for (I64 i = 0; i < g_func_count; ++i) {
        if (strcmp(g_funcs[i].name, cmd) == 0) return ShellCallFunction(i, argc, argv);
    }

    if (strcmp(cmd, "exit") == 0) {
        /* exit [n]: the shell's status is n, or the last command's status when n is left out (as in sh) */
        if (argc > 1) {
            const char *a = argv[1];
            Bool numeric = *a != '\0';
            for (const char *c = (*a == '-' || *a == '+') ? a + 1 : a; *c; ++c) {
                if (!isdigit((unsigned char)*c)) numeric = FALSE;
            }
            if ((*a == '-' || *a == '+') && a[1] == '\0') numeric = FALSE;
            if (!numeric) {
                Print("holysh: exit: %s: numeric argument required\n", a);
                g_last_exit_code = 2;
            } else {
                g_last_exit_code = (I64)(strtoll(a, NULL, 10) & 0xff);
            }
        }
        return SHELL_EXIT;
    }

    g_last_exit_code = 0; /* a built-in that reports no failure succeeded */

    if (strcmp(cmd, "ls") == 0)          ShellCmdLs(argc, argv);
    else if (strcmp(cmd, "cat") == 0)    ShellCmdCat(argc, argv);
    else if (strcmp(cmd, "echo") == 0)   ShellCmdEcho(argc, argv);
    else if (strcmp(cmd, "cd") == 0)     ShellCmdCd(argc, argv);
    else if (strcmp(cmd, "pwd") == 0)    ShellCmdPwd(argc, argv);
    else if (strcmp(cmd, "mkdir") == 0)  ShellCmdMkdir(argc, argv);
    else if (strcmp(cmd, "touch") == 0)  ShellCmdTouch(argc, argv);
    else if (strcmp(cmd, "rm") == 0)     ShellCmdRm(argc, argv);
    else if (strcmp(cmd, "cp") == 0)     ShellCmdCp(argc, argv);
    else if (strcmp(cmd, "mv") == 0)     ShellCmdMv(argc, argv);
    else if (strcmp(cmd, "ps") == 0)     ShellCmdPs(argc, argv);
    else if (strcmp(cmd, "kill") == 0)   ShellCmdKill(argc, argv);
    else if (strcmp(cmd, "uname") == 0)  ShellCmdUname(argc, argv);
    else if (strcmp(cmd, "uptime") == 0) ShellCmdUptime(argc, argv);
    else if (strcmp(cmd, "whoami") == 0) ShellCmdWhoami(argc, argv);
    else if (strcmp(cmd, "dmesg") == 0)  ShellCmdDmesg(argc, argv);
    else if (strcmp(cmd, "god") == 0)    ShellCmdGod(argc, argv);
    else if (strcmp(cmd, "grep") == 0)   ShellCmdGrep(argc, argv);
    else if (strcmp(cmd, "head") == 0)   ShellCmdHead(argc, argv);
    else if (strcmp(cmd, "tail") == 0)   ShellCmdTail(argc, argv);
    else if (strcmp(cmd, "wc") == 0)     ShellCmdWc(argc, argv);
    else if (strcmp(cmd, "stat") == 0)   ShellCmdStat(argc, argv);
    else if (strcmp(cmd, "chmod") == 0)  ShellCmdChmod(argc, argv);
    else if (strcmp(cmd, "chown") == 0)  ShellCmdChown(argc, argv);
    else if (strcmp(cmd, "date") == 0)   ShellCmdDate(argc, argv);
    else if (strcmp(cmd, "find") == 0)   ShellCmdFind(argc, argv);
    else if (strcmp(cmd, "sort") == 0)   ShellCmdSort(argc, argv);
    else if (strcmp(cmd, "uniq") == 0)   ShellCmdUniq(argc, argv);
    else if (strcmp(cmd, "tee") == 0)    ShellCmdTee(argc, argv);
    else if (strcmp(cmd, "sleep") == 0)  ShellCmdSleep(argc, argv);
    else if (strcmp(cmd, "df") == 0)     ShellCmdDf(argc, argv);
    else if (strcmp(cmd, "du") == 0)     ShellCmdDu(argc, argv);
    else if (strcmp(cmd, "diff") == 0)   ShellCmdDiff(argc, argv);
    else if (strcmp(cmd, "hexdump") == 0 || strcmp(cmd, "xxd") == 0) ShellCmdHexdump(argc, argv);
    else if (strcmp(cmd, "cal") == 0)    ShellCmdCal(argc, argv);
    else if (strcmp(cmd, "seq") == 0)    ShellCmdSeq(argc, argv);
    else if (strcmp(cmd, "ln") == 0)     ShellCmdLn(argc, argv);
    else if (strcmp(cmd, "readlink") == 0) ShellCmdReadlink(argc, argv);
    else if (strcmp(cmd, "export") == 0) ShellCmdExport(argc, argv);
    else if (strcmp(cmd, "unset") == 0) {
        for (I64 i = 1; i < argc; ++i) ShellUnsetEnv(argv[i]);
    }
    else if (strcmp(cmd, "env") == 0 || strcmp(cmd, "printenv") == 0) ShellCmdEnv(argc, argv);
    else if (strcmp(cmd, "source") == 0 || strcmp(cmd, ".") == 0) ShellCmdSource(argc, argv);
    else if (strcmp(cmd, "run") == 0)    ShellCmdRun(argc, argv);
    else if (strcmp(cmd, "beep") == 0)   ShellCmdBeep(argc, argv);
    else if (strcmp(cmd, "godsong") == 0) ShellCmdGodSong(argc, argv);
    else if (strcmp(cmd, "donut") == 0)  ShellCmdDonut(argc, argv);
    else if (strcmp(cmd, "alias") == 0)  ShellCmdAlias(argc, argv);
    else if (strcmp(cmd, "unalias") == 0) ShellCmdUnalias(argc, argv);
    else if (strcmp(cmd, "history") == 0) ShellCmdHistory(argc, argv);
    else if (strcmp(cmd, "jobs") == 0)   ShellCmdJobs(argc, argv);
    else if (strcmp(cmd, "fg") == 0)     ShellCmdFg(argc, argv);
    else if (strcmp(cmd, "bg") == 0)     ShellCmdBg(argc, argv);
    else if (strcmp(cmd, "sysctl") == 0) ShellCmdSysctl(argc, argv);
    else if (strcmp(cmd, "tar") == 0)    ShellCmdTar(argc, argv);
    else if (strcmp(cmd, "ping") == 0)   ShellCmdPing(argc, argv);
    else if (strcmp(cmd, "netstat") == 0) ShellCmdNetstat(argc, argv);
    else if (strcmp(cmd, "crontab") == 0) ShellCmdCrontab(argc, argv);
    else if (strcmp(cmd, "cron") == 0)   ShellCmdCron(argc, argv);
    else if (strcmp(cmd, "doldoc") == 0) ShellCmdDolDoc(argc, argv);
    else if (strcmp(cmd, "holyless") == 0 || strcmp(cmd, "more") == 0) ShellCmdHolyLess(argc, argv);
    else if (strcmp(cmd, "bible") == 0)  ShellCmdBible(argc, argv);
    else if (strcmp(cmd, "godpassage") == 0) ShellCmdGodPassage(argc, argv);
    else if (strcmp(cmd, "goddoodle") == 0) ShellCmdGodDoodle(argc, argv);
    else if (strcmp(cmd, "redsea") == 0) ShellCmdRedSea(argc, argv);
    else if (strcmp(cmd, "memdump") == 0 || strcmp(cmd, "peek") == 0) ShellCmdMemDump(argc, argv);
    else if (strcmp(cmd, "poke") == 0)   ShellCmdPoke(argc, argv);
    else if (strcmp(cmd, "disasm") == 0 || strcmp(cmd, "u") == 0) ShellCmdDisasm(argc, argv);
    else if (strcmp(cmd, "hpm") == 0 || strcmp(cmd, "getgod") == 0) ShellCmdHpm(argc, argv);
    else if (strcmp(cmd, "test") == 0 || strcmp(cmd, "[") == 0) return ShellCmdTest(argc, argv);
    else if (strcmp(cmd, "id") == 0)     ShellCmdId(argc, argv);
    else if (strcmp(cmd, "groups") == 0) ShellCmdGroups(argc, argv);
    else if (strcmp(cmd, "su") == 0)     ShellCmdSu(argc, argv);
    else if (strcmp(cmd, "sudo") == 0)   return ShellCmdSudo(argc, argv);
    else if (strcmp(cmd, "passwd") == 0) ShellCmdPasswd(argc, argv);
    else if (strcmp(cmd, "stty") == 0)   ShellCmdStty(argc, argv);
    else if (strcmp(cmd, "curl") == 0 || strcmp(cmd, "fetch") == 0) ShellCmdCurl(argc, argv);
    else if (strcmp(cmd, "man") == 0)    ShellCmdMan(argc, argv);
    else if (strcmp(cmd, "apropos") == 0) ShellCmdApropos(argc, argv);
    else if (strcmp(cmd, "whatis") == 0) ShellCmdWhatis(argc, argv);
    else if (strcmp(cmd, "castle") == 0) ShellCmdCastle(argc, argv);
    else if (strcmp(cmd, "afteregypt") == 0) ShellCmdAfterEgypt(argc, argv);
    else if (strcmp(cmd, "flappy") == 0) ShellCmdFlappy(argc, argv);
    else if (strcmp(cmd, "wintile") == 0 || strcmp(cmd, "split") == 0) ShellCmdWinTile(argc, argv);
    else if (strcmp(cmd, "cut") == 0)    ShellCmdCut(argc, argv);
    else if (strcmp(cmd, "tr") == 0)     ShellCmdTr(argc, argv);
    else if (strcmp(cmd, "sed") == 0)    ShellCmdSed(argc, argv);
    else if (strcmp(cmd, "paste") == 0)  ShellCmdPaste(argc, argv);
    else if (strcmp(cmd, "fold") == 0)   ShellCmdFold(argc, argv);
    else if (strcmp(cmd, "basename") == 0) ShellCmdBasename(argc, argv);
    else if (strcmp(cmd, "dirname") == 0)  ShellCmdDirname(argc, argv);
    else if (strcmp(cmd, "lsmod") == 0)  ShellCmdLsmod(argc, argv);
    else if (strcmp(cmd, "insmod") == 0) ShellCmdInsmod(argc, argv);
    else if (strcmp(cmd, "rmmod") == 0)  ShellCmdRmmod(argc, argv);
    else if (strcmp(cmd, "vmstat") == 0) ShellCmdVmstat(argc, argv);
    else if (strcmp(cmd, "ulimit") == 0) ShellCmdUlimit(argc, argv);
    else if (strcmp(cmd, "pstree") == 0) ShellCmdPstree(argc, argv);
    else if (strcmp(cmd, "ipcs") == 0)   ShellCmdIpcs(argc, argv);
    else if (strcmp(cmd, "holyfetch") == 0 || strcmp(cmd, "neofetch") == 0) ShellCmdHolyFetch(argc, argv);
    else if (strcmp(cmd, "play") == 0 || strcmp(cmd, "music") == 0) ShellCmdPlay(argc, argv);
    else if (strcmp(cmd, "juke") == 0)   ShellCmdJuke(argc, argv);
    else if (strcmp(cmd, "screenshot") == 0 || strcmp(cmd, "fbgrab") == 0) ShellCmdScreenshot(argc, argv);
    else if (strcmp(cmd, "flight") == 0) ShellCmdFlight(argc, argv);
    else if (strcmp(cmd, "matrix") == 0) ShellCmdMatrix(argc, argv);
    else if (strcmp(cmd, "linecnt") == 0 || strcmp(cmd, "toslinecnt") == 0) ShellCmdLineCnt(argc, argv);
    else if (strcmp(cmd, "hcbench") == 0) ShellCmdHcBench(argc, argv);
    else if (strcmp(cmd, "godword") == 0 || strcmp(cmd, "godwords") == 0) ShellCmdGodWord(argc, argv);
    else if (strcmp(cmd, "which") == 0 || strcmp(cmd, "whereis") == 0) ShellCmdWhich(argc, argv);
    else if (strcmp(cmd, "type") == 0)   ShellCmdType(argc, argv);
    else if (strcmp(cmd, "hostname") == 0) ShellCmdHostname(argc, argv);
    else if (strcmp(cmd, "sync") == 0)   ShellCmdSync(argc, argv);
    else if (strcmp(cmd, "who") == 0)    ShellCmdWho(argc, argv);
    else if (strcmp(cmd, "w") == 0)      ShellCmdW(argc, argv);
    else if (strcmp(cmd, "nl") == 0)     ShellCmdNl(argc, argv);
    else if (strcmp(cmd, "xxd") == 0)    ShellCmdXxd(argc, argv);
    else if (strcmp(cmd, "time") == 0)   ShellCmdTime(argc, argv);
    else if (strcmp(cmd, "true") == 0 || strcmp(cmd, ":") == 0) { g_last_exit_code = 0; return 0; }
    else if (strcmp(cmd, "false") == 0)  { g_last_exit_code = 1; return 1; }
    else if (strcmp(cmd, "top") == 0)    ShellCmdTop(argc, argv);
    else if (strcmp(cmd, "clear") == 0)  { TermClearScreen(); g_last_exit_code = 0; }
    else if (strcmp(cmd, "theme") == 0)  { TermToggleTheme(); g_last_exit_code = 0; }
    else if (strcmp(cmd, "help") == 0)   ShellCmdHelp(argc, argv);
    else if (strcmp(cmd, "ed") == 0) {
        if (argc > 1) EditorRun((const U8*)argv[1]);
        else Print("Usage: ed <filename>\n");
    } else if (strcmp(cmd, "holyc") == 0) {
        if (argc > 2 && (strcmp(argv[1], "-e") == 0 || strcmp(argv[1], "--eval") == 0)) {
            HolyCEvalString(argv[2]);
            g_last_exit_code = 0;
        } else if (argc > 1) {
            HolyCRunScript((const U8*)argv[1]);
            g_last_exit_code = 0;
        } else {
            HolyCRepl();
        }
    } else if (strcmp(cmd, "break") == 0 || strcmp(cmd, "continue") == 0) {
        if (g_loop_depth == 0) {
            Print("holysh: %s: only meaningful in a for, while or until loop\n", cmd);
            return 0;
        }
        return cmd[0] == 'b' ? SHELL_BREAK : SHELL_CONTINUE;
    } else if (strcmp(cmd, "reboot") == 0 || strcmp(cmd, "halt") == 0) {
        return SHELL_EXIT; /* Signal to exit shell loop */
    } else {
        /* Check if argv[0] is a HolyC script in VFS */
        CTask *t = TaskGetCurrent();
        I64 inum = VFSResolvePath((const U8*)cmd, t ? t->cwd : (const U8*)"/");
        if (inum >= 0) {
            HolyCRunScript((const U8*)cmd);
            g_last_exit_code = 0;
        } else {
            Print("holysh: command not found: %s (type 'help' for commands)\n", cmd);
            g_last_exit_code = 127;
            return 127;
        }
    }
    return g_last_exit_code;
}

/*
 * The first occurrence of `needle` in `s` that is outside quotes, $(...), ${...} and `...`, or NULL.
 * Used to find the shell's operators (; && || & | < >) without splitting quoted text or substitutions.
 */
static char *ShellFindUnquoted(char *s, const char *needle) {
    size_t nlen = strlen(needle);
    char quote = 0;
    I64 depth = 0;
    Bool in_backtick = FALSE;
    for (char *p = s; *p; ++p) {
        if (quote == '\'') {
            if (*p == '\'') quote = 0;
            continue;
        }
        if (*p == '\\' && p[1]) {
            ++p;
            continue;
        }
        if (in_backtick) {
            if (*p == '`') in_backtick = FALSE;
            continue;
        }
        if (*p == '`') {
            in_backtick = TRUE;
            continue;
        }
        if (*p == '$' && (p[1] == '(' || p[1] == '{')) {
            depth++;
            ++p;
            continue;
        }
        if (quote == '"') {
            if (*p == '"') quote = 0;
            else if (depth > 0 && (*p == ')' || *p == '}')) depth--;
            continue;
        }
        if (*p == '\'' || *p == '"') {
            quote = *p;
            continue;
        }
        if (depth > 0) {
            if (*p == '(' || *p == '{') depth++;
            else if (*p == ')' || *p == '}') depth--;
            continue;
        }
        if (strncmp(p, needle, nlen) == 0) return p;
    }
    return NULL;
}

static U0 ShellExpandString(const char *in, char *out, I64 cap);

/* The ')' that closes a '(' whose contents start at `s`, skipping quoted text, or NULL if it is never closed. */
static const char *ShellMatchParen(const char *s) {
    I64 depth = 1;
    char quote = 0;
    for (const char *p = s; *p; ++p) {
        if (quote) {
            if (*p == quote) quote = 0;
            else if (quote == '"' && *p == '\\' && p[1]) ++p;
            continue;
        }
        if (*p == '\\' && p[1]) {
            ++p;
            continue;
        }
        if (*p == '\'' || *p == '"') quote = *p;
        else if (*p == '(') depth++;
        else if (*p == ')' && --depth == 0) return p;
    }
    return NULL;
}

/* ---------------- Arithmetic expansion: $(( expression )) ---------------- */

class CArith {
    const char *s;
    Bool failed;
    I64 skip;          /* > 0 while evaluating the side of && or || whose value is not needed */
    char msg[64];
};

enum {
    ARITH_NONE = 0, ARITH_OR, ARITH_AND, ARITH_BOR, ARITH_BXOR, ARITH_BAND, ARITH_EQ, ARITH_NE,
    ARITH_LT, ARITH_LE, ARITH_GT, ARITH_GE, ARITH_SHL, ARITH_SHR, ARITH_ADD, ARITH_SUB,
    ARITH_MUL, ARITH_DIV, ARITH_MOD
};

static I64 ArithFail(CArith *a, const char *msg) {
    if (!a->failed) {
        a->failed = TRUE;
        snprintf(a->msg, sizeof(a->msg), "%s", msg);
    }
    return 0;
}

static U0 ArithSkipSpace(CArith *a) {
    while (*a->s && isspace((unsigned char)*a->s)) a->s++;
}

/* The binary operator at `s`, its precedence (higher binds tighter) and its length; ARITH_NONE if there is none. */
static I64 ArithOperator(const char *s, I64 *prec, I64 *len) {
    static const struct { const char *text; I64 op; I64 prec; } ops[] = {
        { "||", ARITH_OR, 1 }, { "&&", ARITH_AND, 2 }, { "==", ARITH_EQ, 6 }, { "!=", ARITH_NE, 6 },
        { "<=", ARITH_LE, 7 }, { ">=", ARITH_GE, 7 }, { "<<", ARITH_SHL, 8 }, { ">>", ARITH_SHR, 8 },
        { "|", ARITH_BOR, 3 }, { "^", ARITH_BXOR, 4 }, { "&", ARITH_BAND, 5 }, { "<", ARITH_LT, 7 },
        { ">", ARITH_GT, 7 }, { "+", ARITH_ADD, 9 }, { "-", ARITH_SUB, 9 }, { "*", ARITH_MUL, 10 },
        { "/", ARITH_DIV, 10 }, { "%", ARITH_MOD, 10 },
    };
    for (size_t i = 0; i < sizeof(ops) / sizeof(ops[0]); ++i) {
        size_t n = strlen(ops[i].text);
        if (strncmp(s, ops[i].text, n) == 0) {
            *prec = ops[i].prec;
            *len = (I64)n;
            return ops[i].op;
        }
    }
    return ARITH_NONE;
}

static I64 ArithExpr(CArith *a, I64 min_prec);

static I64 ArithPrimary(CArith *a) {
    ArithSkipSpace(a);
    char c = *a->s;
    if (c == '(') {
        a->s++;
        I64 v = ArithExpr(a, 1);
        ArithSkipSpace(a);
        if (*a->s != ')') return ArithFail(a, "missing ')'");
        a->s++;
        return v;
    }
    if (c == '-') { a->s++; return (I64)(0ULL - (U64)ArithPrimary(a)); }
    if (c == '+') { a->s++; return ArithPrimary(a); }
    if (c == '!') { a->s++; return ArithPrimary(a) == 0; }
    if (c == '~') { a->s++; return ~ArithPrimary(a); }
    if (isdigit((unsigned char)c)) {
        char *end = NULL;
        errno = 0;
        U64 v = strtoull(a->s, &end, 0);
        if (errno == ERANGE) return ArithFail(a, "number too large");
        if (isalnum((unsigned char)*end) || *end == '_') return ArithFail(a, "invalid number");
        a->s = end;
        return (I64)v;
    }
    if (c == '$' || isalpha((unsigned char)c) || c == '_') {
        if (c == '$') a->s++;
        char name[64];
        I64 n = 0;
        while ((isalnum((unsigned char)*a->s) || *a->s == '_') && n < 63) name[n++] = *a->s++;
        name[n] = '\0';
        if (n == 0) return ArithFail(a, "syntax error");
        const char *val = ShellGetEnv(name);
        if (!val || !*val) return 0;
        char *end = NULL;
        errno = 0;
        I64 v = strtoll(val, &end, 10);
        while (*end && isspace((unsigned char)*end)) end++;
        if (errno == ERANGE || *end || end == val) return ArithFail(a, "variable is not a number");
        return v;
    }
    return ArithFail(a, "syntax error");
}

static I64 ArithApply(CArith *a, I64 op, I64 l, I64 r) {
    U64 ul = (U64)l, ur = (U64)r;
    switch (op) {
        case ARITH_OR:   return l || r;
        case ARITH_AND:  return l && r;
        case ARITH_BOR:  return l | r;
        case ARITH_BXOR: return l ^ r;
        case ARITH_BAND: return l & r;
        case ARITH_EQ:   return l == r;
        case ARITH_NE:   return l != r;
        case ARITH_LT:   return l < r;
        case ARITH_LE:   return l <= r;
        case ARITH_GT:   return l > r;
        case ARITH_GE:   return l >= r;
        case ARITH_SHL:  return (I64)(ul << (ur & 63));
        case ARITH_SHR:  return l >> (ur & 63);
        case ARITH_ADD:  return (I64)(ul + ur);
        case ARITH_SUB:  return (I64)(ul - ur);
        case ARITH_MUL:  return (I64)(ul * ur);
        case ARITH_DIV:
        case ARITH_MOD:
            if (r == 0) return a->skip ? 0 : ArithFail(a, "division by zero");
            if (l == INT64_MIN && r == -1) return op == ARITH_DIV ? INT64_MIN : 0;
            return op == ARITH_DIV ? l / r : l % r;
        default:
            return ArithFail(a, "syntax error");
    }
}

static I64 ArithExpr(CArith *a, I64 min_prec) {
    I64 lhs = ArithPrimary(a);
    while (!a->failed) {
        ArithSkipSpace(a);
        I64 prec = 0, len = 0;
        I64 op = ArithOperator(a->s, &prec, &len);
        if (op == ARITH_NONE || prec < min_prec) break;
        a->s += len;
        /* && and || evaluate their right side only for its syntax when the left side decides the result */
        Bool decided = (op == ARITH_AND && lhs == 0) || (op == ARITH_OR && lhs != 0);
        if (decided) a->skip++;
        I64 rhs = ArithExpr(a, prec + 1);
        if (decided) a->skip--;
        lhs = ArithApply(a, op, lhs, rhs);
    }
    return lhs;
}

/* Evaluates `expr` with 64-bit wrapping arithmetic. On failure returns FALSE and puts the reason in `err`. */
static Bool ShellArith(const char *expr, I64 *out, char *err, size_t err_len) {
    CArith a;
    a.s = expr;
    a.failed = FALSE;
    a.skip = 0;
    a.msg[0] = '\0';
    ArithSkipSpace(&a);
    I64 v = 0;
    if (*a.s) {
        v = ArithExpr(&a, 1);
        ArithSkipSpace(&a);
        if (!a.failed && *a.s) ArithFail(&a, "syntax error");
    }
    if (a.failed) {
        snprintf(err, err_len, "%s", a.msg);
        return FALSE;
    }
    *out = v;
    return TRUE;
}

/* ---------------- Command substitution: $(command) and `command` ---------------- */

/* Runs `cmd` with its standard output captured into `out`: trailing newlines removed, other newlines as spaces. */
static U0 ShellCaptureOutput(const char *cmd, char *out, size_t cap) {
    out[0] = '\0';
    if (g_subst_depth >= MAX_SUBST_DEPTH) {
        Print("holysh: command substitution nested too deeply\n");
        g_expand_failed = TRUE;
        return;
    }
    CTask *t = TaskGetCurrent();
    if (!t) return;
    I64 fds[2];
    if (SysPipe(fds) < 0) {
        Print("holysh: command substitution: cannot create pipe\n");
        g_expand_failed = TRUE;
        return;
    }
    char line[512];
    snprintf(line, sizeof(line), "%s", cmd);
    /* A substitution written over several lines (one holding a here-document, say) runs like a script */
    char *script = strchr(cmd, '\n') ? HolyCStrDup(cmd) : NULL;

    I64 saved_stdout = t->fd_table[STDOUT_FILENO];
    t->fd_table[STDOUT_FILENO] = t->fd_table[fds[1]];
    g_subst_depth++;
    g_subst_count++;
    if (script) {
        ShellRunScriptText(script, "$(...)");
        Free(script);
    } else {
        ShellExecuteCommandLine(line);
    }
    g_subst_depth--;
    t->fd_table[STDOUT_FILENO] = saved_stdout;
    SysClose(fds[1]);

    size_t n = 0;
    while (n + 1 < cap) {
        I64 r = SysRead(fds[0], (U8*)out + n, (I64)(cap - 1 - n));
        if (r <= 0) break;
        n += (size_t)r;
    }
    SysClose(fds[0]);
    out[n] = '\0';
    while (n > 0 && (out[n - 1] == '\n' || out[n - 1] == '\r')) out[--n] = '\0';
    for (size_t i = 0; i < n; ++i) {
        if (out[i] == '\n' || out[i] == '\r' || out[i] == '\t') out[i] = ' ';
    }
}

static U0 ShellAppend(char *buf, I64 *len, I64 cap, const char *text) {
    while (*text && *len < cap - 1) buf[(*len)++] = *text++;
    buf[*len] = '\0';
}

/*
 * Expands the $-construct or `command` at *pp into buf (length *len, capacity cap) and advances *pp past it.
 * Handles $NAME, $?, $0-$9, ${NAME}, ${NAME:-word}, ${#NAME}, $((expression)), $(command) and `command`.
 * Returns FALSE, consuming nothing, when *pp does not start one (a lone '$', or an unclosed construct).
 */
static Bool ShellExpandAt(const char **pp, char *buf, I64 *len, I64 cap) {
    const char *p = *pp;
    if (*p == '`') {
        const char *close = strchr(p + 1, '`');
        if (!close) return FALSE;
        char cmd[512];
        I64 n = (I64)(close - (p + 1));
        if (n > (I64)sizeof(cmd) - 1) n = sizeof(cmd) - 1;
        memcpy(cmd, p + 1, (size_t)n);
        cmd[n] = '\0';
        char result[1024];
        ShellCaptureOutput(cmd, result, sizeof(result));
        ShellAppend(buf, len, cap, result);
        *pp = close + 1;
        return TRUE;
    }
    if (*p != '$') return FALSE;

    if (p[1] == '(') {
        const char *close = ShellMatchParen(p + 2);
        if (!close) return FALSE;
        const char *inner = p + 2;
        I64 n = (I64)(close - inner);
        if (p[2] == '(' && n >= 2 && inner[n - 1] == ')') {
            /* $(( expression )) */
            char expr[512];
            I64 en = n - 2;
            if (en > (I64)sizeof(expr) - 1) en = sizeof(expr) - 1;
            memcpy(expr, inner + 1, (size_t)en);
            expr[en] = '\0';
            /* $VAR, ${...} and $(command) inside the expression expand first, as in other shells */
            char expanded[512];
            ShellExpandString(expr, expanded, sizeof(expanded));
            I64 v = 0;
            char err[64];
            if (!g_expand_failed && ShellArith(expanded, &v, err, sizeof(err))) {
                char num[32];
                snprintf(num, sizeof(num), "%lld", (long long)v);
                ShellAppend(buf, len, cap, num);
            } else if (!g_expand_failed) {
                Print("holysh: $((%s)): %s\n", expr, err);
                g_expand_failed = TRUE;
            }
        } else {
            char cmd[512];
            if (n > (I64)sizeof(cmd) - 1) n = sizeof(cmd) - 1;
            memcpy(cmd, inner, (size_t)n);
            cmd[n] = '\0';
            char result[1024];
            ShellCaptureOutput(cmd, result, sizeof(result));
            ShellAppend(buf, len, cap, result);
        }
        *pp = close + 1;
        return TRUE;
    }

    if (p[1] == '{') {
        const char *close = strchr(p + 2, '}');
        if (!close) return FALSE;
        char body[256];
        I64 n = (I64)(close - (p + 2));
        if (n > (I64)sizeof(body) - 1) n = sizeof(body) - 1;
        memcpy(body, p + 2, (size_t)n);
        body[n] = '\0';
        if (body[0] == '#') {
            const char *val = ShellGetEnv(body + 1);
            char num[32];
            snprintf(num, sizeof(num), "%zu", val ? strlen(val) : (size_t)0);
            ShellAppend(buf, len, cap, num);
        } else {
            char *dflt = strstr(body, ":-");
            if (dflt) *dflt = '\0';
            const char *val = ShellGetEnv(body);
            if ((!val || !*val) && dflt) {
                char word[256];
                ShellExpandString(dflt + 2, word, sizeof(word));
                ShellAppend(buf, len, cap, word);
            } else if (val) {
                ShellAppend(buf, len, cap, val);
            }
        }
        *pp = close + 1;
        return TRUE;
    }

    char name[64];
    I64 ni = 0;
    const char *q = p + 1;
    if (*q == '?' || *q == '#' || *q == '@' || *q == '*' || isdigit((unsigned char)*q)) {
        name[ni++] = (*q == '*') ? '@' : *q; /* $* and $@ both give the arguments joined by spaces */
        q++;
    } else if (isalpha((unsigned char)*q) || *q == '_') {
        while ((isalnum((unsigned char)*q) || *q == '_') && ni < 63) name[ni++] = *q++;
    } else {
        return FALSE;
    }
    name[ni] = '\0';
    const char *val = ShellGetEnv(name);
    if (val) ShellAppend(buf, len, cap, val);
    *pp = q;
    return TRUE;
}

/*
 * Expands `in` into `out`: removes quotes, expands $-constructs and `command` outside single quotes, and keeps
 * whitespace (used for the word list of `for`, and for ${NAME:-word}).
 */
static U0 ShellExpandString(const char *in, char *out, I64 cap) {
    I64 oi = 0;
    char quote = 0;
    const char *p = in;
    out[0] = '\0';
    while (*p) {
        if (quote != '\'' && *p == '\\' && (p[1] == '$' || p[1] == '`' || p[1] == '"' || p[1] == '\\')) {
            p++;
            if (oi < cap - 1) out[oi++] = *p;
            p++;
            continue;
        }
        if (!quote && (*p == '\'' || *p == '"')) { quote = *p++; continue; }
        if (quote && *p == quote) { quote = 0; p++; continue; }
        if (quote != '\'' && (*p == '$' || *p == '`') && ShellExpandAt(&p, out, &oi, cap)) continue;
        if (oi < cap - 1) out[oi++] = *p;
        p++;
    }
    out[oi] = '\0';
}

/*
 * ---------- Here-documents ----------
 * In a script, with -c, or at the prompt, a line such as  cat <<EOF  takes the lines after it, up to a line that
 * holds just EOF, as the command's standard input. When the text is read, each body is moved into the command
 * line itself as  <<#E<hex digits>  (expanded every time the command runs: $NAME, ${...}, $(command),
 * $((expression)), `command`) or  <<#L<hex digits>  (used as written, for a quoted delimiter such as <<'EOF').
 * Hex digits hold no quotes, operators or keywords, so a body passes unchanged through the parsing of loops,
 * ifs, case and functions, and a body inside a loop is expanded again on each pass, as in sh.
 */
#define HEREDOC_MAX 4096            /* bytes of one body as written */
#define HEREDOC_EXPANDED_MAX 16384  /* bytes of one body after expansion */

static Bool ShellIsHexDigit(char c) {
    return isdigit((unsigned char)c) || (c >= 'a' && c <= 'f');
}

static I64 ShellHexValue(char c) {
    return isdigit((unsigned char)c) ? c - '0' : c - 'a' + 10;
}

/*
 * Expands a here-document body: $-constructs and `command` are replaced; \$ \` and \\ stand for the character;
 * a backslash before a newline joins the lines; quotes are ordinary characters. Returns FALSE if the result
 * does not fit in `out`.
 */
static Bool ShellExpandHeredoc(const char *in, char *out, I64 cap) {
    I64 oi = 0;
    const char *p = in;
    out[0] = '\0';
    while (*p) {
        if (*p == '\\' && (p[1] == '$' || p[1] == '`' || p[1] == '\\')) {
            if (oi >= cap - 1) return FALSE;
            out[oi++] = p[1];
            p += 2;
            continue;
        }
        if (*p == '\\' && p[1] == '\n') {
            p += 2;
            continue;
        }
        if ((*p == '$' || *p == '`') && ShellExpandAt(&p, out, &oi, cap)) {
            if (oi >= cap - 1) return FALSE;
            continue;
        }
        if (oi >= cap - 1) return FALSE;
        out[oi++] = *p++;
    }
    out[oi] = '\0';
    return TRUE;
}

/*
 * Writes the here-document encoded at `hex` (mode 'E' expands it, 'L' keeps it as written; `len` hex digits)
 * to a new temporary file and puts its path in `path`. Returns FALSE after reporting the problem.
 */
static Bool ShellMaterializeHeredoc(char mode, const char *hex, I64 len, char *path, I64 path_cap) {
    static I64 serial = 0;
    char *body = (char*)MAlloc(len / 2 + 1);
    for (I64 i = 0; i + 1 < len; i += 2) body[i / 2] = (char)(ShellHexValue(hex[i]) * 16 + ShellHexValue(hex[i + 1]));
    body[len / 2] = '\0';
    const char *text = body;
    char *expanded = NULL;
    if (mode == 'E') {
        expanded = (char*)MAlloc(HEREDOC_EXPANDED_MAX);
        if (!ShellExpandHeredoc(body, expanded, HEREDOC_EXPANDED_MAX)) {
            Print("holysh: here-document: longer than %d characters once expanded\n", HEREDOC_EXPANDED_MAX - 1);
            Free(expanded);
            Free(body);
            return FALSE;
        }
        text = expanded;
    }
    snprintf(path, (size_t)path_cap, "/tmp/.holysh-heredoc-%lld", (long long)++serial);
    I64 fd = SysOpen((const U8*)path, O_CREAT | O_WRONLY | O_TRUNC);
    Bool ok = fd >= 0;
    if (ok) {
        I64 n = (I64)strlen(text);
        ok = n == 0 || SysWrite(fd, (const U8*)text, n) == n;
        SysClose(fd);
        if (!ok) SysUnlink((const U8*)path);
    }
    if (!ok) Print("holysh: here-document: cannot write a temporary file in /tmp\n");
    if (expanded) Free(expanded);
    Free(body);
    return ok;
}

/* Whether character `c` matches the pattern element at `p` (?, [set], \x or a literal). Returns the element's
 * length when it matches, 0 when it does not. */
static I64 ShellGlobOne(const char *p, char c) {
    if (*p == '?') return 1;
    if (*p == '\\' && p[1]) return p[1] == c ? 2 : 0;
    if (*p == '[') {
        const char *q = p + 1;
        Bool negate = FALSE;
        if (*q == '!' || *q == '^') { negate = TRUE; q++; }
        const char *first = q;
        Bool hit = FALSE;
        while (*q && (*q != ']' || q == first)) {
            if (q[1] == '-' && q[2] && q[2] != ']') {
                if ((unsigned char)c >= (unsigned char)q[0] && (unsigned char)c <= (unsigned char)q[2]) hit = TRUE;
                q += 3;
            } else {
                if (*q == c) hit = TRUE;
                q++;
            }
        }
        if (*q != ']') return *p == c ? 1 : 0; /* no closing ]: a literal [ */
        return (hit != negate) ? (I64)(q - p + 1) : 0;
    }
    return *p == c ? 1 : 0;
}

/* Shell pattern matching for case: * ? [abc] [a-z] [!x] and \x, over the whole string. */
static Bool ShellGlobMatch(const char *p, const char *s) {
    const char *star_p = NULL;
    const char *star_s = NULL;
    while (*s) {
        if (*p == '*') {
            while (*p == '*') p++;
            star_p = p;
            star_s = s;
            continue;
        }
        I64 adv = *p ? ShellGlobOne(p, *s) : 0;
        if (adv > 0) {
            p += adv;
            s++;
            continue;
        }
        if (star_p) {
            p = star_p;
            s = ++star_s;
            continue;
        }
        return FALSE;
    }
    while (*p == '*') p++;
    return *p == '\0';
}

/* If `s` starts a function definition, its name goes into `name` and the result points just past the '{'. */
static char *ShellFunctionHeader(char *s, char *name, size_t cap) {
    char *p = s;
    Bool keyword = FALSE;
    if (strncmp(p, "function ", 9) == 0) {
        keyword = TRUE;
        p += 9;
        while (*p && isspace((unsigned char)*p)) p++;
    }
    if (!(isalpha((unsigned char)*p) || *p == '_')) return NULL;
    size_t n = 0;
    while ((isalnum((unsigned char)*p) || *p == '_' || *p == '-') && n < cap - 1) name[n++] = *p++;
    name[n] = '\0';
    if (isalnum((unsigned char)*p) || *p == '_' || *p == '-') return NULL; /* name too long */
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p == '(') {
        p++;
        while (*p && isspace((unsigned char)*p)) p++;
        if (*p != ')') return NULL;
        p++;
    } else if (!keyword) {
        return NULL;
    }
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p != '{') return NULL;
    p++;
    if (*p && !isspace((unsigned char)*p)) return NULL;
    return p;
}

static Bool ShellDefineFunction(const char *name, const char *body) {
    if (body[0] == '\0') {
        Print("holysh: syntax error: function %s has an empty body\n", name);
        return FALSE;
    }
    I64 slot = -1;
    for (I64 i = 0; i < g_func_count; ++i) {
        if (strcmp(g_funcs[i].name, name) == 0) slot = i;
    }
    if (slot < 0) {
        if (g_func_count >= MAX_SHELL_FUNCS) {
            Print("holysh: %s: too many functions (at most %d)\n", name, MAX_SHELL_FUNCS);
            return FALSE;
        }
        slot = g_func_count++;
    }
    snprintf(g_funcs[slot].name, sizeof(g_funcs[slot].name), "%s", name);
    snprintf(g_funcs[slot].body, sizeof(g_funcs[slot].body), "%s", body);
    return TRUE;
}

/* Calls function `idx` with argv[1..] as $1..$9, $# and $@; the caller's parameters come back afterwards. */
static I64 ShellCallFunction(I64 idx, I64 argc, char **argv) {
    if (g_func_depth >= MAX_FUNC_DEPTH) {
        Print("holysh: %s: maximum function nesting (%d) exceeded\n", argv[0], MAX_FUNC_DEPTH);
        g_last_exit_code = 1;
        return 1;
    }
    static const char *params[] = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "#", "@" };
    const I64 n_params = (I64)(sizeof(params) / sizeof(params[0]));
    char saved[11][MAX_PATH_LEN];
    Bool had[11];
    for (I64 i = 0; i < n_params; ++i) {
        const char *v = ShellGetEnv(params[i]);
        had[i] = v != NULL;
        snprintf(saved[i], sizeof(saved[i]), "%s", v ? v : "");
    }
    for (I64 i = 1; i <= 9; ++i) {
        if (i < argc) ShellSetEnv(params[i - 1], argv[i]);
        else ShellUnsetEnv(params[i - 1]);
    }
    char count[16];
    snprintf(count, sizeof(count), "%lld", (long long)(argc - 1));
    ShellSetEnv("#", count);
    char all[MAX_PATH_LEN];
    all[0] = '\0';
    for (I64 i = 1; i < argc; ++i) {
        size_t len = strlen(all);
        snprintf(all + len, sizeof(all) - len, "%s%s", i > 1 ? " " : "", argv[i]);
    }
    ShellSetEnv("@", all);

    char body[1024];
    snprintf(body, sizeof(body), "%s", g_funcs[idx].body);
    I64 saved_loop_depth = g_loop_depth;
    g_loop_depth = 0; /* break and continue do not reach the caller's loops */
    g_func_depth++;
    I64 r = ShellRunBody(body);
    g_func_depth--;
    g_loop_depth = saved_loop_depth;

    for (I64 i = 0; i < n_params; ++i) {
        if (had[i]) ShellSetEnv(params[i], saved[i]);
        else ShellUnsetEnv(params[i]);
    }
    if (r == SHELL_EXIT) return SHELL_EXIT;
    if (r == SHELL_RETURN || SHELL_IS_JUMP(r)) r = g_last_exit_code;
    g_last_exit_code = r;
    return r;
}

/* Whether `word` is an assignment NAME=value. */
static Bool ShellIsAssignment(const char *word) {
    if (!(isalpha((unsigned char)word[0]) || word[0] == '_')) return FALSE;
    const char *p = word + 1;
    while (isalnum((unsigned char)*p) || *p == '_') p++;
    return *p == '=';
}

/*
 * Parse and execute command with pipe and redirection support
 */
I64 ShellExecutePipeline(char *cmdline) {
    while (*cmdline && isspace((unsigned char)*cmdline)) cmdline++;
    if (!*cmdline) return 0;

    /* Check for trailing background operator '&' */
    Bool is_bg = FALSE;
    I64 clen = strlen(cmdline);
    while (clen > 0 && isspace((unsigned char)cmdline[clen - 1])) clen--;
    if (clen > 0 && cmdline[clen - 1] == '&') {
        is_bg = TRUE;
        cmdline[clen - 1] = '\0';
    }

    /* Check for pipe '|' (outside quotes and substitutions) */
    char *pipe_pos = ShellFindUnquoted(cmdline, "|");
    if (pipe_pos) {
        *pipe_pos = '\0';
        char *cmd1_str = cmdline;
        char *cmd2_str = pipe_pos + 1;

        /* Create pipe */
        I64 pipe_fds[2];
        if (SysPipe(pipe_fds) < 0) {
            Print("holysh: error creating pipe\n");
            return -1;
        }

        /* Save stdout and stdin */
        CTask *t = TaskGetCurrent();
        I64 saved_stdout = t->fd_table[STDOUT_FILENO];
        I64 saved_stdin  = t->fd_table[STDIN_FILENO];

        /* Redirect stdout to pipe write end */
        t->fd_table[STDOUT_FILENO] = t->fd_table[pipe_fds[1]];
        ShellExecutePipeline(cmd1_str);
        SysClose(pipe_fds[1]);

        /* Redirect stdin to pipe read end */
        t->fd_table[STDOUT_FILENO] = saved_stdout;
        t->fd_table[STDIN_FILENO]  = t->fd_table[pipe_fds[0]];
        I64 last_res = ShellExecutePipeline(cmd2_str);
        SysClose(pipe_fds[0]);

        /* Restore stdin */
        t->fd_table[STDIN_FILENO]  = saved_stdin;
        return last_res; /* a pipeline's status is its last command's */
    }

    CTask *t = TaskGetCurrent();
    I64 saved_stdout = t ? t->fd_table[STDOUT_FILENO] : -1;
    I64 saved_stdin  = t ? t->fd_table[STDIN_FILENO]  : -1;
    I64 redir_fd = -1;
    I64 redir_in_fd = -1;

    /*
     * Redirections, anywhere in the command: [n]<file, [n]>file, [n]>>file, n>&m and &>file, where n is 0, 1
     * or 2 written right before the operator. Each one is cut out of the command line, so a 2 in "2>err" is
     * never passed to the command as an argument.
     */
    char in_file[MAX_PATH_LEN] = "";
    char out_file[MAX_PATH_LEN] = "";
    char err_file[MAX_PATH_LEN] = "";
    Bool is_append = FALSE;
    Bool err_append = FALSE;
    Bool err_to_stdout = FALSE;   /* 2>&1 */
    Bool out_to_err = FALSE;      /* >&2 */
    I64 redir_err_fd = -1;
    Bool redirect_failed = FALSE;
    char heredoc_path[64] = "";   /* the temporary file holding a here-document, removed after the command */
    for (;;) {
        char *lt = ShellFindUnquoted(cmdline, "<");
        char *gt = ShellFindUnquoted(cmdline, ">");
        char *op = (lt && (!gt || lt < gt)) ? lt : gt;
        if (!op) break;
        char opch = *op; /* the operator text is blanked out below */

        /* An fd number (or &) written right before the operator, at the start of a word */
        char *cut = op;
        I64 fdn = (*op == '<') ? 0 : 1;
        Bool both = FALSE;
        if (op > cmdline && isdigit((unsigned char)op[-1]) && (op - 1 == cmdline || isspace((unsigned char)op[-2]))) {
            fdn = op[-1] - '0';
            cut = op - 1;
        } else if (*op == '>' && op > cmdline && op[-1] == '&' && (op - 1 == cmdline || isspace((unsigned char)op[-2]))) {
            both = TRUE;
            cut = op - 1;
        }

        /* A here-document, encoded as <<#E<hex> or <<#L<hex> when the text was read (see ShellAttachHeredocs) */
        if (opch == '<' && op[1] == '<') {
            if (op[2] != '#' || (op[3] != 'E' && op[3] != 'L') || fdn != 0) {
                if (op[2] == '<') Print("holysh: syntax error: here-strings (<<<) are not supported; use a here-document or echo ... |\n");
                else Print("holysh: syntax error: a here-document (<<WORD) needs its lines after the command, in a script, with -c or at the prompt\n");
                if (heredoc_path[0]) SysUnlink((const U8*)heredoc_path);
                g_last_exit_code = 2;
                return 2;
            }
            const char *hex = op + 4;
            I64 hlen = 0;
            while (ShellIsHexDigit(hex[hlen])) hlen++;
            if (heredoc_path[0]) SysUnlink((const U8*)heredoc_path); /* only the last one is used, as in sh */
            heredoc_path[0] = '\0';
            if (!ShellMaterializeHeredoc(op[3], hex, hlen, heredoc_path, sizeof(heredoc_path))) {
                heredoc_path[0] = '\0';
                redirect_failed = TRUE;
            } else {
                snprintf(in_file, sizeof(in_file), "%s", heredoc_path);
            }
            for (char *z = cut; z < hex + hlen; ++z) *z = ' ';
            continue;
        }

        char *q = op + 1;
        Bool append = FALSE;
        if (*op == '>' && *q == '>') {
            append = TRUE;
            q++;
        }
        Bool dup = FALSE;
        I64 dup_to = -1;
        if (*q == '&' && isdigit((unsigned char)q[1])) {
            dup = TRUE;
            dup_to = q[1] - '0';
            q += 2;
        }
        char target[MAX_PATH_LEN] = "";
        if (!dup) {
            while (*q && isspace((unsigned char)*q)) q++;
            I64 ti = 0;
            char quote = 0;
            while (*q && (quote || (!isspace((unsigned char)*q) && *q != '<' && *q != '>' && *q != ';' && *q != '|'))) {
                if (!quote && (*q == '\'' || *q == '"')) { quote = *q++; continue; }
                if (quote && *q == quote) { quote = 0; q++; continue; }
                if (ti < MAX_PATH_LEN - 1) target[ti++] = *q;
                q++;
            }
            target[ti] = '\0';
            if (ti == 0) {
                Print("holysh: syntax error: redirection without a file name\n");
                if (heredoc_path[0]) SysUnlink((const U8*)heredoc_path);
                g_last_exit_code = 2;
                return 2;
            }
        }
        for (char *z = cut; z < q; ++z) *z = ' ';

        if (fdn > 2) {
            Print("holysh: %lld: bad file descriptor\n", (long long)fdn);
            if (heredoc_path[0]) SysUnlink((const U8*)heredoc_path);
            g_last_exit_code = 1;
            return 1;
        }
        if (opch == '<') {
            snprintf(in_file, sizeof(in_file), "%s", target);
        } else if (dup) {
            if (fdn == 2 && dup_to == 1) err_to_stdout = TRUE;
            else if (fdn == 1 && dup_to == 2) out_to_err = TRUE;
        } else if (both) {
            snprintf(out_file, sizeof(out_file), "%s", target);
            is_append = append;
            err_to_stdout = TRUE;
        } else if (fdn == 2) {
            snprintf(err_file, sizeof(err_file), "%s", target);
            err_append = append;
            err_to_stdout = FALSE;
        } else {
            snprintf(out_file, sizeof(out_file), "%s", target);
            is_append = append;
            out_to_err = FALSE;
        }
    }

    if (in_file[0] != '\0') {
        redir_in_fd = SysOpen((const U8*)in_file, O_RDONLY);
        if (redir_in_fd >= 0 && t) {
            t->fd_table[STDIN_FILENO] = t->fd_table[redir_in_fd];
        } else {
            Print("holysh: cannot open input file '%s'\n", in_file);
            redirect_failed = TRUE;
        }
    }

    if (out_file[0] != '\0') {
        I64 flags = O_CREAT | O_WRONLY | (is_append ? O_APPEND : O_TRUNC);
        redir_fd = SysOpen((const U8*)out_file, flags);
        if (redir_fd >= 0 && t) {
            t->fd_table[STDOUT_FILENO] = t->fd_table[redir_fd];
        } else {
            Print("holysh: cannot open output file '%s'\n", out_file);
            redirect_failed = TRUE;
        }
    }

    if (err_file[0] != '\0') {
        I64 flags = O_CREAT | O_WRONLY | (err_append ? O_APPEND : O_TRUNC);
        redir_err_fd = SysOpen((const U8*)err_file, flags);
        if (redir_err_fd < 0) {
            Print("holysh: cannot open output file '%s'\n", err_file);
            redirect_failed = TRUE;
        }
    }

    /* >&2: standard output goes where the console stream goes (a 2> file, else the terminal) */
    if (out_to_err && t) {
        t->fd_table[STDOUT_FILENO] = redir_err_fd >= 0 ? t->fd_table[redir_err_fd] : t->fd_table[STDERR_FILENO];
    }

    /* Route Print for this command; the previous routing comes back afterwards (nested pipelines, $(...)) */
    U0 (*saved_hook)(const char *, I64) = g_print_hook;
    I64 saved_err_mode = g_err_mode;
    I64 saved_err_fd = g_err_fd;
    if (redir_err_fd >= 0) {
        g_err_mode = ERR_TO_FD;
        g_err_fd = redir_err_fd;
        g_print_hook = ShellErrHook;
    } else if (err_to_stdout) {
        g_err_mode = ERR_TO_STDOUT;
        g_err_fd = -1;
        g_print_hook = ShellErrHook;
    }

    /*
     * Split into words. Single quotes keep text literal; double quotes keep spaces but expand $ and `;
     * unquoted $-constructs and `command` expand in place. A word that came only from an unquoted expansion
     * which produced nothing is dropped, as in POSIX shells. The words live on this call's stack, because a
     * command substitution runs a nested pipeline while this one is still being split.
     */
    char words[MAX_ARGS][256];
    char *argv[MAX_ARGS];
    I64 argc = 0;
    I64 subst_before = g_subst_count;
    g_expand_failed = FALSE;
    const char *p = cmdline;
    while (*p && argc < MAX_ARGS - 1) {
        while (*p && isspace((unsigned char)*p)) p++;
        if (!*p) break;

        char *w = words[argc];
        I64 wi = 0;
        I64 cap = (I64)sizeof(words[argc]);
        Bool quoted = FALSE;
        Bool expanded = FALSE;
        w[0] = '\0';

        while (*p && !isspace((unsigned char)*p)) {
            if (*p == '\'') {
                quoted = TRUE;
                p++;
                while (*p && *p != '\'') {
                    if (wi < cap - 1) w[wi++] = *p;
                    p++;
                }
                if (*p == '\'') p++;
            } else if (*p == '"') {
                quoted = TRUE;
                p++;
                while (*p && *p != '"') {
                    if (*p == '\\' && (p[1] == '$' || p[1] == '`' || p[1] == '"' || p[1] == '\\')) {
                        p++;
                        if (wi < cap - 1) w[wi++] = *p;
                        p++;
                        continue;
                    }
                    if ((*p == '$' || *p == '`') && ShellExpandAt(&p, w, &wi, cap)) {
                        expanded = TRUE;
                        continue;
                    }
                    if (wi < cap - 1) w[wi++] = *p;
                    p++;
                }
                if (*p == '"') p++;
            } else if (*p == '\\' && (p[1] == '$' || p[1] == '`')) {
                p++;
                if (wi < cap - 1) w[wi++] = *p;
                p++;
            } else if ((*p == '$' || *p == '`') && ShellExpandAt(&p, w, &wi, cap)) {
                expanded = TRUE;
            } else {
                if (wi < cap - 1) w[wi++] = *p;
                p++;
            }
            w[wi] = '\0';
        }
        w[wi] = '\0';
        if (wi == 0 && expanded && !quoted) continue;
        argv[argc++] = w;
    }
    argv[argc] = NULL;

    if (g_expand_failed || redirect_failed) {
        /* The expansion or redirection already said what went wrong; do not run the command. */
        g_expand_failed = FALSE;
        argc = 0;
        g_last_exit_code = 1;
    }

    /* Leading NAME=value words: alone they set shell variables; before a command, only for that command. */
    I64 n_assign = 0;
    while (n_assign < argc && ShellIsAssignment(argv[n_assign])) n_assign++;
    char saved_vals[MAX_ARGS][MAX_PATH_LEN];
    Bool had_val[MAX_ARGS];
    I64 res_assign = -1;
    if (n_assign > 0 && n_assign == argc) {
        for (I64 i = 0; i < n_assign; ++i) {
            char *eq = strchr(argv[i], '=');
            *eq = '\0';
            ShellSetEnv(argv[i], eq + 1);
        }
        if (g_subst_count == subst_before) g_last_exit_code = 0; /* else keep the substitution's status */
        res_assign = g_last_exit_code;
        argc = 0;
    } else if (n_assign > 0) {
        for (I64 i = 0; i < n_assign; ++i) {
            char *eq = strchr(argv[i], '=');
            *eq = '\0';
            const char *old = ShellGetEnv(argv[i]);
            had_val[i] = old != NULL;
            snprintf(saved_vals[i], sizeof(saved_vals[i]), "%s", old ? old : "");
            ShellSetEnv(argv[i], eq + 1);
        }
    }
    char **cmd_argv = argv + n_assign;
    I64 cmd_argc = argc - n_assign;
    if (cmd_argc < 0) cmd_argc = 0;

    I64 res = 0;
    if (cmd_argc > 0) {
        const char *alias_val = ShellGetAlias(cmd_argv[0]);
        if (alias_val && *alias_val) {
            char abuf[256];
            strncpy(abuf, alias_val, sizeof(abuf) - 1);
            char *asave = NULL;
            char *at = strtok_r(abuf, " \t", &asave);
            char *new_argv[MAX_ARGS];
            I64 new_argc = 0;
            while (at && new_argc < MAX_ARGS - 1) {
                new_argv[new_argc++] = at;
                at = strtok_r(NULL, " \t", &asave);
            }
            for (I64 a = 1; a < cmd_argc && new_argc < MAX_ARGS - 1; ++a) {
                new_argv[new_argc++] = cmd_argv[a];
            }
            new_argv[new_argc] = NULL;

            if (is_bg) {
                I64 child_pid = TaskSpawn((const U8*)new_argv[0], NULL, NULL, t ? t->pid : 0);
                if (child_pid > 0) {
                    I64 jid = JobAdd(child_pid, cmdline);
                    ShellPrintOut("[%lld] %lld\n", (long long)jid, (long long)child_pid);
                    res = ShellExecuteCommand(new_argc, new_argv);
                    CJob *jb = JobGet(jid);
                    if (jb) jb->status = JOB_DONE;
                }
            } else {
                res = ShellExecuteCommand(new_argc, new_argv);
            }
        } else {
            if (is_bg) {
                I64 child_pid = TaskSpawn((const U8*)cmd_argv[0], NULL, NULL, t ? t->pid : 0);
                if (child_pid > 0) {
                    I64 jid = JobAdd(child_pid, cmdline);
                    ShellPrintOut("[%lld] %lld\n", (long long)jid, (long long)child_pid);
                    res = ShellExecuteCommand(cmd_argc, cmd_argv);
                    CJob *jb = JobGet(jid);
                    if (jb) jb->status = JOB_DONE;
                }
            } else {
                res = ShellExecuteCommand(cmd_argc, cmd_argv);
            }
        }
    }
    if (res_assign >= 0) res = res_assign;

    /* Undo assignments that applied to this command only */
    if (n_assign > 0 && cmd_argc > 0) {
        for (I64 i = n_assign - 1; i >= 0; --i) {
            if (had_val[i]) ShellSetEnv(argv[i], saved_vals[i]);
            else ShellUnsetEnv(argv[i]);
        }
    }

    /* Restore the console stream and stdout if redirected */
    g_print_hook = saved_hook;
    g_err_mode = saved_err_mode;
    g_err_fd = saved_err_fd;
    if (redir_err_fd >= 0) SysClose(redir_err_fd);
    if ((out_file[0] != '\0' || out_to_err) && t) {
        if (redir_fd >= 0) SysClose(redir_fd);
        t->fd_table[STDOUT_FILENO] = saved_stdout;
    }
    /* Restore stdin if redirected */
    if (in_file[0] != '\0' && t) {
        if (redir_in_fd >= 0) SysClose(redir_in_fd);
        t->fd_table[STDIN_FILENO] = saved_stdin;
    }
    if (heredoc_path[0]) SysUnlink((const U8*)heredoc_path);

    return res;
}

/*
 * Execute logical line with && and ||
 */
/* A while/until loop stops after this many iterations, so a runaway loop cannot hang the system. */
#define MAX_LOOP_ITERATIONS 1000000

/*
 * The first `kw` (do, done, then, elif, else, fi) at command position and nesting depth 0, scanning from `s`, which
 * points just past an opening for/while/until/if (`after_for` says it was for) or a do/then. Words inside quotes, $(...), ${...} and `...` are skipped, and
 * nested for/while/until/if blocks are passed over whole, so their own keywords do not count. NULL if none.
 */
static char *ShellScanKeywords(char *s, const char *kw, Bool after_for, I64 *depth_out) {
    I64 depth = 0;
    /* The word after for is its variable name; after while/until/if/do/then a command starts. */
    Bool cmd_pos = !after_for;
    /* After "case WORD", the word "in" is followed by a pattern (or esac), not by more words */
    Bool case_header = after_for && strcmp(kw ? kw : "", "esac") == 0;
    char *p = s;
    while (*p) {
        if (isspace((unsigned char)*p)) { p++; continue; }
        if (*p == ';' || *p == '\n') { cmd_pos = TRUE; p++; continue; }
        if ((p[0] == '&' && p[1] == '&') || (p[0] == '|' && p[1] == '|')) { cmd_pos = TRUE; p += 2; continue; }
        if (*p == '|' || *p == '&') { cmd_pos = TRUE; p++; continue; }

        /* One word, with quotes and substitutions inside it */
        char *w = p;
        char quote = 0;
        I64 sub = 0;
        while (*p) {
            if (quote) {
                if (*p == quote) quote = 0;
                else if (quote == '"' && *p == '\\' && p[1]) p++;
                p++;
                continue;
            }
            if (*p == '\\' && p[1]) { p += 2; continue; }
            if (*p == '\'' || *p == '"' || *p == '`') { quote = *p++; continue; }
            if (*p == '$' && (p[1] == '(' || p[1] == '{')) { sub++; p += 2; continue; }
            if (sub > 0) {
                if (*p == '(' || *p == '{') sub++;
                else if (*p == ')' || *p == '}') sub--;
                p++;
                continue;
            }
            if (isspace((unsigned char)*p) || *p == ';' || *p == '|' || *p == '&') break;
            p++;
        }
        I64 n = (I64)(p - w);
        /* A case pattern ("a*)") or a function name ("f()") is followed by commands */
        if (n > 0 && w[n - 1] == ')' && memchr(w, '(', (size_t)n) == NULL) {
            cmd_pos = TRUE;
            continue;
        }
        if (n > 2 && w[n - 2] == '(' && w[n - 1] == ')') {
            cmd_pos = TRUE;
            continue;
        }
        if (case_header && n == 2 && strncmp(w, "in", 2) == 0) {
            case_header = FALSE;
            cmd_pos = TRUE;
            continue;
        }
        if (!cmd_pos) continue;

        #define WORD_IS(k) (n == (I64)strlen(k) && strncmp(w, (k), (size_t)n) == 0)
        if (WORD_IS("for") || WORD_IS("case")) {
            depth++;
            cmd_pos = FALSE;
            if (WORD_IS("case")) case_header = TRUE;
        } else if (WORD_IS("while") || WORD_IS("until") || WORD_IS("if") || WORD_IS("{")) {
            depth++;
            cmd_pos = TRUE;
        } else if (WORD_IS("done") || WORD_IS("fi") || WORD_IS("esac") || WORD_IS("}")) {
            if (kw && depth == 0 && WORD_IS(kw)) return w;
            depth--;
            cmd_pos = FALSE;
        } else if (WORD_IS("do") || WORD_IS("then") || WORD_IS("else") || WORD_IS("elif")) {
            if (kw && depth == 0 && WORD_IS(kw)) return w;
            cmd_pos = TRUE;
        } else {
            cmd_pos = FALSE;
        }
        #undef WORD_IS
    }
    if (depth_out) *depth_out = depth;
    return NULL;
}

static char *ShellFindKeyword(char *s, const char *kw, Bool after_for) {
    return ShellScanKeywords(s, kw, after_for, NULL);
}

/* How many for/while/until/if blocks `s` opens and does not close (negative if it closes more than it opens). */
static I64 ShellOpenBlocks(char *s) {
    I64 depth = 0;
    ShellScanKeywords(s, NULL, FALSE, &depth);
    return depth;
}

/* Whether the command text ends with a word or operator after which the next line continues it. */
static Bool ShellEndsWithContinuation(const char *s) {
    size_t n = strlen(s);
    while (n > 0 && isspace((unsigned char)s[n - 1])) n--;
    if (n == 0) return TRUE;
    if (s[n - 1] == '|' || s[n - 1] == '&' || s[n - 1] == ';') return TRUE;
    /* a case pattern line such as "a|b)" has more ')' than '(' */
    I64 parens = 0;
    for (size_t i = 0; i < n; ++i) {
        if (s[i] == '(') parens++;
        else if (s[i] == ')') parens--;
    }
    if (parens < 0) return TRUE;
    static const char *words[] = { "do", "then", "else", "elif", "in", "{", NULL };
    for (I64 i = 0; words[i]; ++i) {
        size_t k = strlen(words[i]);
        if (n >= k && strncmp(s + n - k, words[i], k) == 0 && (n == k || isspace((unsigned char)s[n - k - 1]) || s[n - k - 1] == ';')) {
            return TRUE;
        }
    }
    return FALSE;
}

/*
 * Copies the text from `from` up to `to` into dst, without surrounding whitespace or a trailing ';'. Returns
 * FALSE, leaving dst empty, when it does not fit: a block cut short would run only part of its commands.
 */
static Bool ShellCopyPart(char *dst, size_t cap, const char *from, const char *to) {
    while (from < to && isspace((unsigned char)*from)) from++;
    while (to > from && (isspace((unsigned char)to[-1]) || to[-1] == ';')) to--;
    size_t n = (size_t)(to - from);
    if (n > cap - 1) {
        dst[0] = '\0';
        return FALSE;
    }
    memcpy(dst, from, n);
    dst[n] = '\0';
    return TRUE;
}

/* Reports a block that is too long for its buffer (see ShellCopyPart); returns the status 2. */
static I64 ShellBlockTooLong(size_t cap) {
    Print("holysh: syntax error: a command block is longer than %zu characters\n", cap - 1);
    g_last_exit_code = 2;
    return 2;
}

/* Runs the body of a for/while/if, which may hold several commands separated by ';'. */
static I64 ShellRunBody(char *body) {
    g_compound_depth++;
    I64 r = ShellExecuteCommandLine(body);
    g_compound_depth--;
    return r;
}

I64 ShellRunLogicalLine(char *line) {
    while (*line && isspace((unsigned char)*line)) line++;
    if (!*line) return 0;

    /* Expand history: !n or !! */
    if (line[0] == '!' && line[1] != '\0') {
        const char *hist_cmd = NULL;
        if (line[1] == '!') {
            I64 hcount = TermGetHistoryCount();
            if (hcount > 0) hist_cmd = TermGetHistoryEntry(hcount - 1);
        } else if (isdigit((unsigned char)line[1])) {
            I64 hidx = atoi(line + 1) - 1;
            hist_cmd = TermGetHistoryEntry(hidx);
        }
        if (hist_cmd) {
            ShellPrintOut("%s\n", hist_cmd);
            char hline[512];
            strncpy(hline, hist_cmd, sizeof(hline) - 1);
            return ShellRunLogicalLine(hline);
        } else {
            ShellPrintOut("holysh: event not found: %s\n", line);
            return 1;
        }
    }

    if (g_subst_depth == 0 && g_compound_depth == 0) TermAddHistory(line);

    /* Scripting: case <word> in <pattern>[|<pattern>]) <cmds> ;; ... esac */
    if (strncmp(line, "case ", 5) == 0) {
        char *p_in = ShellFindUnquoted(line + 5, " in ");
        char *p_esac = ShellFindKeyword(line + 4, "esac", TRUE);
        if (!p_in || !p_esac || p_in > p_esac) {
            Print("holysh: syntax error: expected 'case WORD in PATTERN) COMMANDS;; esac'\n");
            g_last_exit_code = 2;
            return 2;
        }
        char word_raw[256];
        if (!ShellCopyPart(word_raw, sizeof(word_raw), line + 5, p_in)) return ShellBlockTooLong(sizeof(word_raw));
        char word[1024];
        ShellExpandString(word_raw, word, sizeof(word));
        char arms[2048];
        if (!ShellCopyPart(arms, sizeof(arms), p_in + 4, p_esac)) return ShellBlockTooLong(sizeof(arms));

        char *a = arms;
        while (*a) {
            while (*a && (isspace((unsigned char)*a) || *a == ';')) a++;
            if (!*a) break;
            if (*a == '(') a++;
            char *close = ShellFindUnquoted(a, ")");
            if (!close) {
                Print("holysh: syntax error: case pattern without ')'\n");
                g_last_exit_code = 2;
                return 2;
            }
            *close = '\0';
            char *body = close + 1;
            /* The arm ends at the first ;; outside any block it opens (a nested case has its own ;;) */
            char *end = NULL;
            char *scan = body;
            char *cand;
            while ((cand = ShellFindUnquoted(scan, ";;")) != NULL) {
                char saved_c = *cand;
                *cand = '\0';
                I64 open = ShellOpenBlocks(body);
                *cand = saved_c;
                if (open <= 0) {
                    end = cand;
                    break;
                }
                scan = cand + 2;
            }
            char *next;
            if (end) {
                *end = '\0';
                next = end + 2;
            } else {
                next = body + strlen(body);
            }

            Bool matched = FALSE;
            char *pat = a;
            while (pat && !matched) {
                char *bar = ShellFindUnquoted(pat, "|");
                if (bar) *bar = '\0';
                char pat_raw[256];
                if (!ShellCopyPart(pat_raw, sizeof(pat_raw), pat, pat + strlen(pat))) return ShellBlockTooLong(sizeof(pat_raw));
                char pat_exp[1024];
                ShellExpandString(pat_raw, pat_exp, sizeof(pat_exp));
                if (ShellGlobMatch(pat_exp, word)) matched = TRUE;
                pat = bar ? bar + 1 : NULL;
            }
            if (matched) {
                char cmds[1024];
                if (!ShellCopyPart(cmds, sizeof(cmds), body, body + strlen(body))) return ShellBlockTooLong(sizeof(cmds));
                if (cmds[0] == '\0') {
                    g_last_exit_code = 0;
                    return 0;
                }
                return ShellRunBody(cmds);
            }
            a = next;
        }
        g_last_exit_code = 0; /* no pattern matched */
        return 0;
    }

    /* Scripting: for <var> in <words>; do <cmds>; done */
    if (strncmp(line, "for ", 4) == 0) {
        char *p_in = strstr(line, " in ");
        char *p_do = ShellFindKeyword(line + 3, "do", TRUE);
        char *p_done = p_do ? ShellFindKeyword(p_do + 2, "done", FALSE) : NULL;
        if (p_in && p_do && p_done && p_in < p_do) {
            char var_name[64];
            if (!ShellCopyPart(var_name, sizeof(var_name), line + 4, p_in)) return ShellBlockTooLong(sizeof(var_name));
            char items_raw[1024];
            if (!ShellCopyPart(items_raw, sizeof(items_raw), p_in + 4, p_do)) return ShellBlockTooLong(sizeof(items_raw));
            char items_str[1024];
            ShellExpandString(items_raw, items_str, sizeof(items_str));
            char body[1024];
            if (!ShellCopyPart(body, sizeof(body), p_do + 2, p_done)) return ShellBlockTooLong(sizeof(body));
            if (var_name[0] == '\0' || body[0] == '\0') {
                Print("holysh: syntax error: expected 'for NAME in WORDS; do COMMANDS; done'\n");
                g_last_exit_code = 2;
                return 2;
            }

            I64 last_res = 0;
            char *saveptr = NULL;
            char *item = strtok_r(items_str, " \t\r\n", &saveptr);
            g_loop_depth++;
            while (item) {
                ShellSetEnv(var_name, item);
                char body_copy[1024];
                snprintf(body_copy, sizeof(body_copy), "%s", body);
                last_res = ShellRunBody(body_copy);
                if (last_res == SHELL_EXIT || last_res == SHELL_RETURN) break;
                if (last_res == SHELL_BREAK) { last_res = 0; break; }
                if (last_res == SHELL_CONTINUE) last_res = 0;
                item = strtok_r(NULL, " \t\r\n", &saveptr);
            }
            g_loop_depth--;
            if (last_res == SHELL_EXIT || last_res == SHELL_RETURN) return last_res;
            g_last_exit_code = last_res;
            return last_res;
        }
        Print("holysh: syntax error: expected 'for NAME in WORDS; do COMMANDS; done'\n");
        g_last_exit_code = 2;
        return 2;
    }

    /* Scripting: if <cond>; then <cmds>; [elif <cond>; then <cmds>;]... [else <cmds>;] fi */
    if (strncmp(line, "if ", 3) == 0) {
        char *p_then = ShellFindKeyword(line + 2, "then", FALSE);
        char *p_fi = p_then ? ShellFindKeyword(p_then + 4, "fi", FALSE) : NULL;
        if (p_then && p_fi) {
            char *p_else = ShellFindKeyword(p_then + 4, "else", FALSE);
            char *p_elif = ShellFindKeyword(p_then + 4, "elif", FALSE);
            if (p_else && p_else > p_fi) p_else = NULL;
            if (p_elif && p_elif > p_fi) p_elif = NULL;
            if (p_elif && p_else && p_else < p_elif) p_elif = NULL; /* an elif after else is part of nothing */
            char *then_end = p_elif ? p_elif : (p_else ? p_else : p_fi);

            char cond[1024];
            if (!ShellCopyPart(cond, sizeof(cond), line + 3, p_then)) return ShellBlockTooLong(sizeof(cond));
            char then_part[1024];
            if (!ShellCopyPart(then_part, sizeof(then_part), p_then + 4, then_end)) return ShellBlockTooLong(sizeof(then_part));
            char else_part[1024];
            else_part[0] = '\0';
            if (p_elif) {
                /* "elif C; then X; ... fi" runs as the nested "if C; then X; ... fi" */
                char rest[1024];
                if (!ShellCopyPart(rest, sizeof(rest), p_elif + 4, p_fi)) return ShellBlockTooLong(sizeof(rest));
                snprintf(else_part, sizeof(else_part), "if %s; fi", rest);
            } else if (p_else) {
                if (!ShellCopyPart(else_part, sizeof(else_part), p_else + 4, p_fi)) return ShellBlockTooLong(sizeof(else_part));
            }
            if (cond[0] == '\0' || then_part[0] == '\0' || (p_else && else_part[0] == '\0')) {
                Print("holysh: syntax error: expected 'if COMMANDS; then COMMANDS; fi'\n");
                g_last_exit_code = 2;
                return 2;
            }

            I64 c_res = ShellRunBody(cond);
            if (SHELL_IS_JUMP(c_res)) return c_res;
            if (c_res == 0) {
                return ShellRunBody(then_part);
            } else if (else_part[0] != '\0') {
                return ShellRunBody(else_part);
            }
            g_last_exit_code = 0; /* a false condition with no else is not a failure */
            return 0;
        }
        Print("holysh: syntax error: expected 'if COMMANDS; then COMMANDS; fi'\n");
        g_last_exit_code = 2;
        return 2;
    }

    /* Scripting: while <cond>; do <cmds>; done, and until <cond>; do <cmds>; done */
    Bool is_until = strncmp(line, "until ", 6) == 0;
    if (strncmp(line, "while ", 6) == 0 || is_until) {
        char *p_do = ShellFindKeyword(line + 5, "do", FALSE);
        char *p_done = p_do ? ShellFindKeyword(p_do + 2, "done", FALSE) : NULL;
        if (p_do && p_done) {
            char cond[1024];
            if (!ShellCopyPart(cond, sizeof(cond), line + 6, p_do)) return ShellBlockTooLong(sizeof(cond));
            char body[1024];
            if (!ShellCopyPart(body, sizeof(body), p_do + 2, p_done)) return ShellBlockTooLong(sizeof(body));
            if (cond[0] == '\0' || body[0] == '\0') {
                Print("holysh: syntax error: expected '%s COMMANDS; do COMMANDS; done'\n", is_until ? "until" : "while");
                g_last_exit_code = 2;
                return 2;
            }

            I64 last_res = 0;
            I64 loop_iters = 0;
            g_loop_depth++;
            for (;;) {
                if (loop_iters++ >= MAX_LOOP_ITERATIONS) {
                    Print("holysh: %s: stopped after %lld iterations\n", is_until ? "until" : "while",
                          (long long)MAX_LOOP_ITERATIONS);
                    break;
                }
                char cond_copy[1024];
                snprintf(cond_copy, sizeof(cond_copy), "%s", cond);
                I64 c_res = ShellRunBody(cond_copy);
                if (c_res == SHELL_EXIT || c_res == SHELL_RETURN) { last_res = c_res; break; }
                if (c_res == SHELL_BREAK) { last_res = 0; break; }
                if (c_res == SHELL_CONTINUE) continue;
                if (is_until ? (c_res == 0) : (c_res != 0)) break;

                char body_copy[1024];
                snprintf(body_copy, sizeof(body_copy), "%s", body);
                last_res = ShellRunBody(body_copy);
                if (last_res == SHELL_EXIT || last_res == SHELL_RETURN) break;
                if (last_res == SHELL_BREAK) { last_res = 0; break; }
                if (last_res == SHELL_CONTINUE) last_res = 0;
            }
            g_loop_depth--;
            if (last_res == SHELL_EXIT || last_res == SHELL_RETURN) return last_res;
            g_last_exit_code = last_res; /* the loop's status is its body's, not the final condition's */
            return last_res;
        }
        Print("holysh: syntax error: expected '%s COMMANDS; do COMMANDS; done'\n", is_until ? "until" : "while");
        g_last_exit_code = 2;
        return 2;
    }

    char *p = line;
    I64 last_res = 0;
    while (*p) {
        while (*p && isspace((unsigned char)*p)) p++;
        if (!*p) break;

        /* Check for single '&' background separator (not '&&', not part of a redirection like 2>&1) */
        char *single_amp = NULL;
        char *scan = p;
        while ((scan = ShellFindUnquoted(scan, "&")) != NULL) {
            if (*(scan + 1) == '&') {
                scan += 2;
                continue;
            }
            if ((scan > p && (*(scan - 1) == '>' || *(scan - 1) == '<')) || *(scan + 1) == '>') {
                scan++;
                continue;
            }
            single_amp = scan;
            break;
        }

        char *cand_and = ShellFindUnquoted(p, "&&");
        char *cand_or  = ShellFindUnquoted(p, "||");
        char *next_op = NULL;
        Bool is_and = FALSE;

        if (single_amp && (!cand_and || single_amp < cand_and) && (!cand_or || single_amp < cand_or)) {
            char next_char = *(single_amp + 1);
            *(single_amp + 1) = '\0';
            last_res = ShellExecutePipeline(p);
            *(single_amp + 1) = next_char;
            p = single_amp + 1;
            continue;
        }

        if (cand_and && cand_or) {
            if (cand_and < cand_or) { next_op = cand_and; is_and = TRUE; }
            else { next_op = cand_or; is_and = FALSE; }
        } else if (cand_and) {
            next_op = cand_and;
            is_and = TRUE;
        } else if (cand_or) {
            next_op = cand_or;
            is_and = FALSE;
        }

        if (next_op) {
            *next_op = '\0';
            last_res = ShellExecutePipeline(p);
            p = next_op + 2;
            if (SHELL_IS_JUMP(last_res)) return last_res;

            if (is_and && last_res != 0) {
                char *skip_or = ShellFindUnquoted(p, "||");
                if (skip_or) p = skip_or + 2;
                else break;
            } else if (!is_and && last_res == 0) {
                char *skip_and = ShellFindUnquoted(p, "&&");
                if (skip_and) p = skip_and + 2;
                else break;
            }
        } else {
            last_res = ShellExecutePipeline(p);
            break;
        }
    }
    return last_res;
}

/*
 * Execute batch script file line-by-line
 */
I64 ShellExecuteScript(const char *path) {
    ShellInitEnv();
    I64 fd = SysOpen((const U8*)path, O_RDONLY);
    if (fd < 0) {
        Print("holysh: cannot open '%s'\n", path);
        return 1;
    }
    char buf[8192];
    I64 n = SysRead(fd, (U8*)buf, sizeof(buf) - 1);
    SysClose(fd);
    if (n <= 0) return 0;
    buf[n] = '\0';
    return ShellRunScriptText(buf, path);
}

/* Where the lines of a here-document body come from: the rest of a script, or the terminal. */
typedef struct {
    /* The next line without its newline, or NULL at the end of the input. The text stays valid until the next call. */
    char *(*next)(void *ctx);
    void *ctx;
} ShellLineSource;

/* A growing heap string for ShellAttachHeredocs. */
static U0 ShellGrowAppend(char **buf, I64 *len, I64 *cap, const char *text, I64 n) {
    if (*len + n + 1 > *cap) {
        I64 ncap = *cap * 2;
        while (*len + n + 1 > ncap) ncap *= 2;
        char *grown = (char*)MAlloc(ncap);
        memcpy(grown, *buf, (size_t)*len);
        Free(*buf);
        *buf = grown;
        *cap = ncap;
    }
    memcpy(*buf + *len, text, (size_t)n);
    *len += n;
    (*buf)[*len] = '\0';
}

/* The first here-document operator (<<WORD or <<-WORD, not <<< or an already encoded <<#) in `s`, or NULL. */
static char *ShellFindHeredoc(char *s) {
    char *p = s;
    for (;;) {
        char *op = ShellFindUnquoted(p, "<<");
        if (!op) return NULL;
        if (op[2] == '<') {
            p = op + 3;
            while (*p == '<') p++;
            continue;
        }
        if (op[2] == '#') {
            p = op + 3;
            continue;
        }
        return op;
    }
}

/*
 * Moves the bodies of the here-documents in `line` into the line itself (see "Here-documents" above): reads each
 * body from `src` up to its delimiter line and replaces <<WORD with <<#E<hex> (or <<#L<hex> for a quoted
 * delimiter). Returns a new heap string for the caller to Free, or NULL after reporting a syntax error; a body
 * that is too long is still read to its delimiter, so its lines never run as commands.
 */
static char *ShellAttachHeredocs(const char *line, ShellLineSource *src) {
    char *work = HolyCStrDup(line);
    I64 cap = (I64)strlen(line) + 64, len = 0;
    char *out = (char*)MAlloc(cap);
    out[0] = '\0';
    char *pos = work;
    for (;;) {
        char *op = ShellFindHeredoc(pos);
        if (!op) {
            ShellGrowAppend(&out, &len, &cap, pos, (I64)strlen(pos));
            break;
        }
        ShellGrowAppend(&out, &len, &cap, pos, (I64)(op - pos));
        char *q = op + 2;
        Bool strip_tabs = FALSE;
        if (*q == '-') {
            strip_tabs = TRUE;
            q++;
        }
        while (*q == ' ' || *q == '\t') q++;
        char delim[256];
        I64 di = 0;
        Bool literal = FALSE;
        char quote = 0;
        Bool delim_too_long = FALSE;
        while (*q && (quote || (!isspace((unsigned char)*q) && !strchr(";|&<>()", *q)))) {
            char c;
            if (!quote && (*q == '\'' || *q == '"')) { quote = *q++; literal = TRUE; continue; }
            if (quote && *q == quote) { quote = 0; q++; continue; }
            if (!quote && *q == '\\' && q[1]) { literal = TRUE; c = q[1]; q += 2; }
            else c = *q++;
            if (di < (I64)sizeof(delim) - 1) delim[di++] = c;
            else delim_too_long = TRUE;
        }
        delim[di] = '\0';
        if (quote || di == 0 || delim_too_long) {
            Print("holysh: syntax error: %s\n", quote ? "unterminated quote in a here-document delimiter"
                  : di == 0 ? "a here-document (<<) needs a delimiter word"
                  : "a here-document delimiter is longer than 255 characters");
            g_last_exit_code = 2;
            Free(out);
            Free(work);
            return NULL;
        }

        I64 bcap = 256, blen = 0;
        char *body = (char*)MAlloc(bcap);
        body[0] = '\0';
        Bool too_long = FALSE;
        for (;;) {
            char *l = src->next(src->ctx);
            if (!l) {
                Print("holysh: warning: here-document delimited by end of file (wanted '%s')\n", delim);
                break;
            }
            const char *text = l;
            if (strip_tabs) while (*text == '\t') text++;
            if (strcmp(text, delim) == 0) break;
            I64 n = (I64)strlen(text);
            if (blen + n + 1 > HEREDOC_MAX) {
                too_long = TRUE; /* keep reading, so the rest of the body is not run as commands */
                continue;
            }
            ShellGrowAppend(&body, &blen, &bcap, text, n);
            ShellGrowAppend(&body, &blen, &bcap, "\n", 1);
        }
        if (too_long) {
            Print("holysh: here-document: longer than %d characters\n", HEREDOC_MAX);
            g_last_exit_code = 2;
            Free(body);
            Free(out);
            Free(work);
            return NULL;
        }
        char enc[5] = { '<', '<', '#', literal ? 'L' : 'E', '\0' };
        ShellGrowAppend(&out, &len, &cap, enc, 4);
        static const char digits[] = "0123456789abcdef";
        for (I64 i = 0; i < blen; ++i) {
            char pair[2] = { digits[((unsigned char)body[i]) >> 4], digits[((unsigned char)body[i]) & 15] };
            ShellGrowAppend(&out, &len, &cap, pair, 2);
        }
        Free(body);
        pos = q;
    }
    Free(work);
    return out;
}

/* Line source over script text: splits on '\n' in place, keeping empty lines and dropping a trailing '\r'. */
typedef struct {
    char *cursor;
} ShellTextLines;

static char *ShellNextTextLine(void *ctx) {
    ShellTextLines *tl = (ShellTextLines*)ctx;
    char *p = tl->cursor;
    if (!p || !*p) return NULL;
    char *nl = strchr(p, '\n');
    if (nl) {
        *nl = '\0';
        tl->cursor = nl + 1;
    } else {
        tl->cursor = p + strlen(p);
    }
    size_t n = strlen(p);
    if (n > 0 && p[n - 1] == '\r') p[n - 1] = '\0';
    return p;
}

#define SCRIPT_BLOCK_MAX 16384

/*
 * Whether `s` ends inside a '...' or "..." string, a $( ... ) or a `...`, so the newline after it belongs to
 * that text, as in sh. (An unclosed ${ is not continued: it is an error on its own line.)
 */
static Bool ShellUnclosedText(const char *s) {
    char quote = 0;
    I64 depth = 0;
    Bool in_backtick = FALSE;
    for (const char *p = s; *p; ++p) {
        if (quote == '\'') {
            if (*p == '\'') quote = 0;
            continue;
        }
        if (*p == '\\' && p[1]) {
            ++p;
            continue;
        }
        if (in_backtick) {
            if (*p == '`') in_backtick = FALSE;
            continue;
        }
        if (*p == '`') {
            in_backtick = TRUE;
            continue;
        }
        if (*p == '$' && p[1] == '(') {
            depth++;
            ++p;
            continue;
        }
        if (quote == '"') {
            if (*p == '"') quote = 0;
            else if (depth > 0 && *p == ')') depth--;
            continue;
        }
        if (*p == '\'' || *p == '"') {
            quote = *p;
            continue;
        }
        if (depth > 0) {
            if (*p == '(') depth++;
            else if (*p == ')') depth--;
        }
    }
    return quote != 0 || depth > 0 || in_backtick;
}

/*
 * Runs the shell script text in `buf` (modified in place); `name` is used in messages. Returns the last status.
 */
static I64 ShellRunScriptText(char *buf, const char *name) {
    /*
     * Lines are gathered until every for/while/until/if they open is closed, then run as one command line;
     * lines are joined with "; ", or with a space after do/then/else/elif and operators that continue a line.
     * A line with a here-document takes its body from the lines that follow.
     */
    ShellTextLines lines = { buf };
    ShellLineSource src = { ShellNextTextLine, &lines };
    I64 res = 0;
    char *composite = (char*)MAlloc(SCRIPT_BLOCK_MAX);
    composite[0] = '\0';
    Bool overflow = FALSE;
    Bool prev_continues = FALSE;
    char *line;

    while ((line = src.next(src.ctx)) != NULL) {
        while (*line && isspace((unsigned char)*line)) line++;
        if (!*line || *line == '#') continue;
        /* A quoted string, $( ... ) or `...` that spans lines: the newlines are part of it, as in sh */
        char *joined = NULL;
        if (ShellUnclosedText(line)) {
            I64 jcap = (I64)strlen(line) + 64, jlen = 0;
            joined = (char*)MAlloc(jcap);
            joined[0] = '\0';
            ShellGrowAppend(&joined, &jlen, &jcap, line, (I64)strlen(line));
            char *more;
            while (ShellUnclosedText(joined) && (more = src.next(src.ctx)) != NULL) {
                ShellGrowAppend(&joined, &jlen, &jcap, "\n", 1);
                ShellGrowAppend(&joined, &jlen, &jcap, more, (I64)strlen(more));
            }
            line = joined;
        }
        char *attached = NULL;
        if (ShellFindHeredoc(line)) {
            attached = ShellAttachHeredocs(line, &src);
            if (joined) Free(joined);
            joined = NULL;
            if (!attached) {
                Free(composite);
                return 2;
            }
            line = attached;
        }
        size_t clen = strlen(composite);
        const char *sep = clen == 0 ? "" : (prev_continues ? " " : "; ");
        if (clen + strlen(sep) + strlen(line) + 1 > SCRIPT_BLOCK_MAX) {
            if (attached) Free(attached);
            if (joined) Free(joined);
            overflow = TRUE;
            break;
        }
        strcat(composite, sep);
        strcat(composite, line);
        prev_continues = ShellEndsWithContinuation(line);
        if (attached) Free(attached);
        if (joined) Free(joined);
        if (ShellOpenBlocks(composite) <= 0) {
            res = ShellExecuteCommandLine(composite);
            composite[0] = '\0';
            if (res == SHELL_EXIT) break;
        }
    }
    if (overflow) {
        Print("holysh: %s: a command block is longer than %d characters\n", name, SCRIPT_BLOCK_MAX - 1);
        Free(composite);
        g_last_exit_code = 2;
        return 2;
    }
    if (res != SHELL_EXIT && composite[0]) {
        res = ShellExecuteCommandLine(composite); /* an unclosed block: reports the missing done/fi */
    }
    Free(composite);
    if (res == SHELL_EXIT) return g_last_exit_code; /* exit [n] already set the status */
    return SHELL_IS_JUMP(res) ? 0 : res;
}

/*
 * Parse and execute a full command line preserving compound control flow blocks
 */
I64 ShellExecuteCommandLine(char *line) {
    while (*line && isspace((unsigned char)*line)) line++;
    if (!*line) return 0;

    char *curr = line;
    I64 last_res = 0;
    while (*curr) {
        while (*curr && isspace((unsigned char)*curr)) curr++;
        if (!*curr) break;

        /* Function definition: name() { body; } or function name { body; } */
        char fname[32];
        char *fbody = ShellFunctionHeader(curr, fname, sizeof(fname));
        if (fbody) {
            char *p_close = ShellFindKeyword(fbody, "}", FALSE);
            if (!p_close) {
                Print("holysh: syntax error: missing '}' in function %s\n", fname);
                g_last_exit_code = 2;
                return 2;
            }
            char body[1024];
            if (!ShellCopyPart(body, sizeof(body), fbody, p_close)) return ShellBlockTooLong(sizeof(body));
            if (!ShellDefineFunction(fname, body)) {
                g_last_exit_code = 1;
                return 1;
            }
            last_res = 0;
            g_last_exit_code = 0;
            char *after = p_close + 1;
            while (*after && isspace((unsigned char)*after)) after++;
            if (*after == ';') after++;
            curr = after;
            continue;
        }

        /* Compound command (for/while/until ... done, if ... fi, case ... esac): runs up to its closing keyword */
        const char *closer = NULL;
        I64 open_len = 0;
        if (strncmp(curr, "for ", 4) == 0) { closer = "done"; open_len = 3; }
        else if (strncmp(curr, "while ", 6) == 0) { closer = "done"; open_len = 5; }
        else if (strncmp(curr, "until ", 6) == 0) { closer = "done"; open_len = 5; }
        else if (strncmp(curr, "if ", 3) == 0) { closer = "fi"; open_len = 2; }
        else if (strncmp(curr, "case ", 5) == 0) { closer = "esac"; open_len = 4; }
        if (closer) {
            Bool word_follows = (open_len == 3 && curr[0] == 'f') || (open_len == 4 && curr[0] == 'c');
            char *p_close = ShellFindKeyword(curr + open_len, closer, word_follows);
            if (!p_close) {
                Print("holysh: syntax error: missing '%s'\n", closer);
                g_last_exit_code = 2;
                return 2;
            }
            char *block_end = p_close + strlen(closer);
            char next_c = *block_end;
            *block_end = '\0';
            last_res = ShellRunLogicalLine(curr);
            *block_end = next_c;
            if (SHELL_IS_JUMP(last_res)) return last_res;
            while (*block_end && isspace((unsigned char)*block_end)) block_end++;
            if (*block_end == ';') block_end++;
            curr = block_end;
            continue;
        }

        /* Normal command up to the first semicolon outside quotes and substitutions */
        char *semi = ShellFindUnquoted(curr, ";");
        if (semi) {
            *semi = '\0';
            last_res = ShellRunLogicalLine(curr);
            curr = semi + 1;
            if (SHELL_IS_JUMP(last_res)) return last_res;
        } else {
            last_res = ShellRunLogicalLine(curr);
            break;
        }
    }
    return last_res;
}

/*
 * Main Shell REPL Loop
 */
/* Line source over the terminal, for a here-document typed at the prompt: each line is read after a "> " prompt. */
static char *ShellNextTerminalLine(void *ctx) {
    static U8 more[512];
    (void)ctx;
    I64 n = TermReadLine(more, sizeof(more), (const U8*)"> ");
    if (n < 0) return NULL;
    return (char*)more;
}

U0 ShellRun() {
    ShellInitEnv();
    U8 line[512];
    CTask *t = TaskGetCurrent();

    while (1) {
        TaskYield();

        /* Format Prompt */
        U8 prompt[128];
        const char *user = (t && t->uid == 0) ? "root" : "terry";
        const char *prompt_char = (t && t->uid == 0) ? "#" : "$";
        const char *cwd = t ? (const char*)t->cwd : "/";

        if (g_templeos_blue_theme) {
            snprintf((char*)prompt, sizeof(prompt),
                     "\033[93m%s@holy-unix\033[97m:\033[96m%s\033[97m%s ",
                     user, cwd, prompt_char);
        } else {
            snprintf((char*)prompt, sizeof(prompt),
                     "\033[92m%s@holy-unix\033[0m:\033[94m%s\033[0m%s ",
                     user, cwd, prompt_char);
        }

        I64 n = TermReadLine(line, sizeof(line), prompt);
        if (n < 0) {
            break;
        }
        if (n == 0) continue;

        I64 r;
        if (ShellFindHeredoc((char*)line)) {
            ShellLineSource src = { ShellNextTerminalLine, NULL };
            char *attached = ShellAttachHeredocs((const char*)line, &src);
            if (!attached) continue;
            r = ShellExecuteCommandLine(attached);
            Free(attached);
        } else {
            r = ShellExecuteCommandLine((char*)line);
        }
        if (r == SHELL_EXIT) {
            return;
        }
    }
}

#endif /* SHELL_HC */
