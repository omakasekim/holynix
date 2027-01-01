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
#include "Disk.HC"

#include <regex.h>
#include <sys/resource.h>

#define MAX_ARGS 65536   /* words of one command; more is an error */
#define MAX_ENV_VARS 256

class CEnvVar {
    char key[64];
    char *val; /* heap */
};

static CEnvVar g_env_vars[MAX_ENV_VARS];
static I64 g_env_count = 0;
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

/* Compound commands that are part of a pipeline or redirected, while they run (see ShellRunWithBlocks) */
#define MAX_BLOCKS 256
static char *g_blocks[MAX_BLOCKS];
static I64 g_block_count = 0;

/* Depth of for/while/if bodies being run; their commands are not added to the history again. */
static I64 g_compound_depth = 0;

I64 ShellExecuteCommand(I64 argc, char **argv);
I64 ShellExecuteCommandLine(char *line);
I64 ShellRunLogicalLine(char *line);
static I64 ShellRunScriptText(char *buf, const char *name);
static I64 ShellCallFunction(I64 idx, I64 argc, char **argv);
static I64 ShellRunBody(char *body);
static char *ShellExpandWord(const char *in);
static char *ShellExpandString(const char *in);
static Bool ShellIsAssignment(const char *word);
static char *ShellFindUnquoted(char *s, const char *needle);
static char *ShellFindKeyword(char *s, const char *kw, Bool after_for);
static Bool ShellGlobMatch(const char *p, const char *s);
static char *HolyCStrDup(const char *s);

#define MAX_ALIASES 32

class CAlias {
    char name[32];
    char value[1024];
    Bool active;
};

static CAlias g_aliases[MAX_ALIASES];
static I64 g_alias_count = 0;

/* Returns FALSE when the alias does not fit. */
Bool ShellSetAlias(const char *name, const char *val) {
    if (!name || !*name || !val) return FALSE;
    if (strlen(name) >= sizeof(g_aliases[0].name) || strlen(val) >= sizeof(g_aliases[0].value)) return FALSE;
    I64 slot = -1;
    for (I64 i = MAX_ALIASES - 1; i >= 0; --i) {
        if (!g_aliases[i].active) slot = i;
    }
    for (I64 i = 0; i < g_alias_count; ++i) {
        if (g_aliases[i].active && strcmp(g_aliases[i].name, name) == 0) slot = i;
    }
    if (slot < 0) return FALSE;
    strcpy(g_aliases[slot].name, name);
    strcpy(g_aliases[slot].value, val);
    g_aliases[slot].active = TRUE;
    if (slot >= g_alias_count) g_alias_count = slot + 1;
    return TRUE;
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

Bool ShellRemoveAlias(const char *name) {
    for (I64 i = 0; i < g_alias_count; ++i) {
        if (g_aliases[i].active && strcmp(g_aliases[i].name, name) == 0) {
            g_aliases[i].active = FALSE;
            return TRUE;
        }
    }
    return FALSE;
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
    char *copy = HolyCStrDup(val ? val : ""); /* first: val may be the variable's own old value */
    for (I64 i = 0; i < g_env_count; ++i) {
        if (strcmp(g_env_vars[i].key, key) == 0) {
            Free(g_env_vars[i].val);
            g_env_vars[i].val = copy;
            return;
        }
    }
    if (g_env_count >= MAX_ENV_VARS || strlen(key) >= sizeof(g_env_vars[0].key)) {
        Print("holysh: %s: %s\n", key, g_env_count >= MAX_ENV_VARS ? "too many variables" : "the name is longer than 63 characters");
        Free(copy);
        g_last_exit_code = 1;
        return;
    }
    strcpy(g_env_vars[g_env_count].key, key);
    g_env_vars[g_env_count++].val = copy;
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
            Free(g_env_vars[i].val);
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


/* A whole decimal number, or FALSE. */
static Bool ShellParseInt(const char *s, I64 *out) {
    if (!s || !(isdigit((unsigned char)*s) || ((*s == '-' || *s == '+') && isdigit((unsigned char)s[1])))) return FALSE;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(s, &end, 10);
    if (*end || errno == ERANGE) return FALSE;
    *out = v;
    return TRUE;
}

/* Like ShellParseInt; a bad number is reported with the command's name and gives status `status`. */
static Bool ShellNumberArg(const char *cmd, const char *s, I64 *out, I64 status) {
    if (ShellParseInt(s, out)) return TRUE;
    Print("%s: '%s' is not a number\n", cmd, s ? s : "");
    g_last_exit_code = status;
    return FALSE;
}

/* A growing heap string. Text past SHELL_TEXT_MAX is an error, so a runaway expansion cannot take all memory. */
#define SHELL_TEXT_MAX (16LL * 1024 * 1024)

class CShellText {
    char *text;
    I64 len;
    I64 cap;
};

static U0 ShellAppendN(CShellText *b, const char *text, I64 n) {
    if (b->len + n > SHELL_TEXT_MAX) {
        if (!g_expand_failed) Print("holysh: an expansion is longer than 16 MiB\n");
        g_expand_failed = TRUE;
        return;
    }
    if (b->len + n + 1 > b->cap) {
        I64 cap = Max(b->cap * 2, 64);
        while (b->len + n + 1 > cap) cap *= 2;
        char *grown = (char*)MAlloc(cap);
        MemCpy(grown, b->text, b->len);
        Free(b->text);
        b->text = grown;
        b->cap = cap;
    }
    MemCpy(b->text + b->len, text, n);
    b->len += n;
    b->text[b->len] = '\0';
}

static U0 ShellAppend(CShellText *b, const char *text) {
    ShellAppendN(b, text, (I64)strlen(text));
}

/* ---------- Helpers for the built-in commands ---------- */

static const char *ShellUserById(I64 uid) {
    if (uid == 0) return "root";
    if (uid == 777) return "god";
    if (uid == 1000) return "terry";
    static char num[24];
    snprintf(num, sizeof(num), "%lld", (long long)uid);
    return num;
}

static const char *ShellUserName() {
    return ShellUserById(TaskGetCurrent()->uid);
}

/*
 * The whole text of a file, or of standard input for NULL and "-", as a heap string the caller frees. Reports a
 * failure under the command's name, sets the status to 1 and returns NULL.
 */
static char *ShellReadInput(const char *cmd, const char *file, I64 *len) {
    Bool use_stdin = !file || strcmp(file, "-") == 0;
    I64 fd = use_stdin ? STDIN_FILENO : SysOpen((const U8*)file, O_RDONLY);
    *len = fd;
    U8 *text = fd < 0 ? NULL : SysReadAll(fd, len);
    if (!use_stdin && fd >= 0) SysClose(fd);
    if (!text) {
        if (!g_interrupted) Print("%s: %s: %s\n", cmd, use_stdin ? "standard input" : file, KErrStr(*len));
        *len = 0;
        g_last_exit_code = 1;
    }
    return (char*)text;
}

/* Moves the file name argv[i] to the front: a command's file names end up in argv[0] to argv[*files - 1]. */
static U0 ShellKeepFile(char **argv, I64 *files, I64 i) {
    char *name = argv[i];
    argv[i] = argv[*files]; /* an exchange, since the caller frees every word of argv */
    argv[(*files)++] = name;
}

/* ShellReadInput for several files in a row; a file whose last line has no newline gets one before the next file. */
static char *ShellReadInputs(const char *cmd, char **names, I64 count, I64 *len) {
    if (count <= 1) return ShellReadInput(cmd, count ? names[0] : NULL, len);
    char *all = (char*)MAlloc(1);
    I64 total = 0;
    for (I64 i = 0; i < count; ++i) {
        I64 n = 0;
        char *text = ShellReadInput(cmd, names[i], &n);
        if (!text) continue;
        char *grown = (char*)MAlloc(total + n + 2);
        MemCpy(grown, all, total);
        if (total > 0 && all[total - 1] != '\n') grown[total++] = '\n';
        MemCpy(grown + total, text, n);
        total += n;
        Free(all);
        Free(text);
        all = grown;
    }
    all[total] = '\0';
    *len = total;
    return all;
}

/* Reports an argument a command has no use for, so that it is never passed over in silence. Returns FALSE. */
static Bool ShellExtraArg(const char *cmd, const char *arg) {
    Print("%s: extra argument '%s'\n", cmd, arg);
    g_last_exit_code = 1;
    return FALSE;
}

/* The end of the line at `line` (its newline, or `stop` when the text ends without one), or NULL after the last. */
static char *ShellNextLine(char *line, char *stop) {
    if (line >= stop) return NULL;
    char *nl = (char*)memchr(line, '\n', (size_t)(stop - line));
    return nl ? nl : stop;
}

static int ShellLsCompare(const void *a, const void *b) {
    return strcmp((const char*)(*(CVFSInode *const *)a)->name, (const char*)(*(CVFSInode *const *)b)->name);
}

/* One entry of ls. `full_line` puts a name on a line of its own even on a terminal. */
static U0 ShellLsEntry(CVFSInode *node, const char *name, Bool opt_l, Bool to_tty, Bool full_line) {
    const char *on = "", *off = "";
    char type_char = '-';
    if (node->type == VFS_DIRECTORY) { type_char = 'd'; on = "\033[96m"; }
    else if (node->type == VFS_CHARDEV) { type_char = 'c'; on = "\033[93m"; }
    else if (node->type == VFS_PIPE) { type_char = 'p'; on = "\033[95m"; }
    else if (node->type == VFS_SYMLINK) { type_char = 'l'; on = "\033[95m"; }
    else if (StrFind((const U8*)name, (const U8*)".HC") != NULL) on = "\033[92m";
    if (!to_tty) on = "";
    else if (*on) off = "\033[0m";

    if (!opt_l) {
        ShellPrintOut("%s%s%s%s", on, name, off, to_tty && !full_line ? "  " : "\n");
        return;
    }
    char mode[10];
    for (I64 i = 0; i < 9; ++i) mode[i] = (node->permissions & (0400 >> i)) ? "rwxrwxrwx"[i] : '-';
    if (node->permissions & 01000) mode[8] = mode[8] == 'x' ? 't' : 'T';
    mode[9] = '\0';
    char when[32];
    time_t mtime = (time_t)node->mtime;
    strftime(when, sizeof(when), "%b %e %H:%M", gmtime(&mtime));
    char owner[24];
    snprintf(owner, sizeof(owner), "%s", ShellUserById(node->uid));
    ShellPrintOut("%c%s 1 %-6s %-6s %8lld %s %s%s%s", type_char, mode, owner, ShellUserById(node->gid),
                  (long long)node->size, when, on, name, off);
    if (node->type == VFS_SYMLINK) ShellPrintOut(" -> %.*s", (int)node->size, (const char*)node->data);
    ShellPrintOut("\n");
}

/* The job named by "%N" or "N", or the newest one without an argument; reports a missing one. */
static CJob *ShellFindJob(const char *cmd, I64 argc, char **argv) {
    CJob *j = NULL;
    if (argc > 1) {
        I64 id = 0;
        if (ShellParseInt(argv[1][0] == '%' ? argv[1] + 1 : argv[1], &id)) j = JobGet(id);
    } else {
        for (I64 i = 0; i < MAX_JOBS; ++i) {
            if (g_jobs[i].active && (!j || g_jobs[i].job_id > j->job_id)) j = &g_jobs[i];
        }
    }
    if (!j) {
        Print("%s: %s: no such job\n", cmd, argc > 1 ? argv[1] : "current");
        g_last_exit_code = 1;
    }
    return j;
}

/*
 * Built-in Command: ls
 */
U0 ShellCmdLs(I64 argc, char **argv) {
    Bool opt_l = FALSE;
    Bool opt_a = FALSE;
    Bool opt_d = FALSE;
    I64 paths = 0;

    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] != '-' || !argv[i][1]) {
            paths++;
            continue;
        }
        for (I64 j = 1; argv[i][j]; ++j) {
            if (argv[i][j] == 'l') opt_l = TRUE;
            else if (argv[i][j] == 'a') opt_a = TRUE;
            else if (argv[i][j] == 'd') opt_d = TRUE;
            else if (argv[i][j] != '1') {
                Print("ls: invalid option -- '%c'\n", argv[i][j]);
                g_last_exit_code = 2;
                return;
            }
        }
    }

    /* Colours and several names on a line are for the terminal; a pipe or file gets one plain name per line */
    Bool to_tty = ShellStdoutIsTty();
    I64 shown = 0;
    for (I64 i = 1; i < argc || paths == 0; ++i) {
        const char *path = paths == 0 ? "." : argv[i];
        if (paths > 0 && path[0] == '-' && path[1]) continue;
        CTask *t = TaskGetCurrent();
        SysEnter(t);
        I64 inum = SysLeave(VFSResolvePathEx((const U8*)path, t->cwd, !opt_l && !opt_d));
        CVFSInode *node = VFSGetInode(inum);
        if (node && node->type == VFS_DIRECTORY && !opt_d && !(VFSAccessBits(node, t->uid, t->gid) & 4)) {
            inum = -K_EACCES;
            node = NULL;
        }
        if (!node) {
            Print("ls: cannot access '%s': %s\n", path, KErrStr(inum));
            g_last_exit_code = 2;
        } else if (node->type != VFS_DIRECTORY || opt_d) {
            ShellLsEntry(node, path, opt_l, to_tty, TRUE);
        } else {
            if (paths > 1) ShellPrintOut("%s%s:\n", shown ? "\n" : "", path);
            if (opt_a) {
                ShellLsEntry(node, ".", opt_l, to_tty, FALSE);
                ShellLsEntry(VFSGetInode(node->parent_inode), "..", opt_l, to_tty, FALSE);
            }
            CVFSInode **list = (CVFSInode**)MAlloc((node->num_children + 1) * (I64)sizeof(CVFSInode*));
            I64 count = 0;
            for (I64 c = 0; c < node->num_children; ++c) {
                CVFSInode *child = VFSGetInode(node->children[c]);
                if (child && (opt_a || child->name[0] != '.')) list[count++] = child;
            }
            qsort(list, (size_t)count, sizeof(CVFSInode*), ShellLsCompare);
            for (I64 c = 0; c < count; ++c) ShellLsEntry(list[c], (const char*)list[c]->name, opt_l, to_tty, FALSE);
            if (!opt_l && to_tty) ShellPrintOut("\n");
            Free(list);
        }
        shown++;
        if (paths == 0) break;
    }
}

/*
 * Built-in Command: cat
 */
U0 ShellCmdCat(I64 argc, char **argv) {
    for (I64 i = 1; i < argc || i == 1; ++i) {
        Bool use_stdin = argc < 2 || strcmp(argv[i], "-") == 0;
        I64 fd = use_stdin ? STDIN_FILENO : SysOpen((const U8*)argv[i], O_RDONLY);
        I64 n = fd;
        if (fd >= 0) {
            U8 buf[4096];
            while ((n = SysRead(fd, buf, sizeof(buf))) > 0) {
                if (!ShellOut((const char*)buf, n)) break; /* already reported */
            }
            if (!use_stdin) SysClose(fd);
        }
        if (n < 0) {
            Print("cat: %s: %s\n", use_stdin ? "-" : argv[i], KErrStr(n));
            g_last_exit_code = 1;
        }
        if (g_out_failed) return;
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

        if (!ShellOut(arg, StrLen((const U8*)arg))) return;
        if (i + 1 < argc) {
            ShellOut(" ", 1);
        }
    }
    if (newline) ShellOut("\n", 1);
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
    U8 buf[16384];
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
    StrCpy(current_dir, t->cwd);

    if (argc > 2) {
        Print("cd: too many arguments\n");
        g_last_exit_code = 1;
        return;
    }
    const char *home = ShellGetEnv("HOME");
    if (!home || !*home) home = "/";
    const char *target = argc < 2 ? home : argv[1];
    if (strcmp(target, "-") == 0) {
        target = (const char*)g_oldpwd;
        ShellPrintOut("%s\n", target);
    }

    I64 err = SysChdir((const U8*)target);
    if (err < 0) {
        Print("cd: %s: %s\n", target, KErrStr(err));
        g_last_exit_code = 1;
    } else {
        StrCpy(g_oldpwd, current_dir);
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
    Bool parents = FALSE;
    I64 made = 0;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-p") == 0) {
            parents = TRUE;
            continue;
        }
        if (argv[i][0] == '-') {
            Print("mkdir: invalid option '%s'\n", argv[i]);
            g_last_exit_code = 1;
            return;
        }
        made++;
        I64 err = 0;
        if (parents) {
            for (char *p = argv[i] + 1; argv[i][0] && *p && err >= 0; ++p) {
                if (*p != '/') continue;
                *p = '\0';
                err = SysMkdir((const U8*)argv[i]);
                if (err == -K_EEXIST) err = 0; /* a file in the way fails at the next component */
                *p = '/';
            }
        }
        if (err >= 0) err = SysMkdir((const U8*)argv[i]);
        if (err == -K_EEXIST && parents) {
            CKernelStat st;
            if (SysStat((const U8*)argv[i], &st) == 0 && (st.st_mode & 0170000) == 0040000) err = 0;
        }
        if (err < 0) {
            Print("mkdir: cannot create directory '%s': %s\n", argv[i], KErrStr(err));
            g_last_exit_code = 1;
        }
    }
    if (made == 0) {
        Print("mkdir: missing operand\n");
        g_last_exit_code = 1;
    }
}

/*
 * Built-in Command: rmdir
 */
U0 ShellCmdRmdir(I64 argc, char **argv) {
    if (argc < 2) {
        Print("rmdir: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        I64 err = SysRmdir((const U8*)argv[i]);
        if (err < 0) {
            Print("rmdir: failed to remove '%s': %s\n", argv[i], KErrStr(err));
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
        if (fd >= 0) {
            CVFSInode *node = VFSGetInode(g_open_files[TaskGetCurrent()->fd_table[fd]].inode_num);
            node->mtime = node->atime = GetTimestampMs() / 1000;
            SysClose(fd);
        } else {
            Print("touch: cannot touch '%s': %s\n", argv[i], KErrStr(fd));
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: rm
 */
/* Removes a file, or a directory and everything in it. Goes on after an error and returns the first one. */
static I64 ShellRemoveTree(const char *path) {
    CKernelStat st;
    I64 err = SysLStat((const U8*)path, &st);
    if (err < 0) return err;
    if ((st.st_mode & 0170000) != 0040000) return SysUnlink((const U8*)path);
    I64 first = 0;
    CVFSInode *dir = VFSGetInode(st.st_ino);
    for (I64 i = dir->num_children - 1; i >= 0; --i) {
        char sub[MAX_PATH_LEN];
        I64 n = snprintf(sub, sizeof(sub), "%s/%s", path, (const char*)VFSGetInode(dir->children[i])->name);
        err = n >= MAX_PATH_LEN ? -K_ENAMETOOLONG : ShellRemoveTree(sub);
        if (err < 0 && first == 0) first = err;
    }
    err = first == 0 ? SysRmdir((const U8*)path) : first;
    return err;
}

U0 ShellCmdRm(I64 argc, char **argv) {
    Bool recursive = FALSE;
    Bool force = FALSE;
    Bool options = TRUE;
    I64 operands = 0;
    for (I64 i = 1; i < argc; ++i) {
        if (options && strcmp(argv[i], "--") == 0) {
            options = FALSE;
            continue;
        }
        if (options && argv[i][0] == '-' && argv[i][1]) {
            for (const char *o = argv[i] + 1; *o; ++o) {
                if (*o == 'r' || *o == 'R') recursive = TRUE;
                else if (*o == 'f') force = TRUE;
                else {
                    Print("rm: invalid option -- '%c'\n", *o);
                    g_last_exit_code = 1;
                    return;
                }
            }
            continue;
        }
        operands++;
        const char *base = strrchr(argv[i], '/');
        base = base ? base + 1 : argv[i];
        I64 err;
        if (recursive && (strcmp(base, ".") == 0 || strcmp(base, "..") == 0 || !*base)) err = -K_EINVAL;
        else err = recursive ? ShellRemoveTree(argv[i]) : SysUnlink((const U8*)argv[i]);
        if (err < 0 && !(force && err == -K_ENOENT)) {
            Print("rm: cannot remove '%s': %s\n", argv[i], KErrStr(err));
            g_last_exit_code = 1;
        }
    }
    if (operands == 0 && !force) {
        Print("rm: missing operand\n");
        g_last_exit_code = 1;
    }
}

/*
 * Built-in Command: cp
 */
/* Where src goes when the target is dst: dst itself, or dst/name when dst is a directory. */
static I64 ShellTargetPath(const char *src, const char *dst, char *out) {
    CKernelStat st;
    I64 n;
    if (SysStat((const U8*)dst, &st) == 0 && (st.st_mode & 0170000) == 0040000) {
        I64 end = StrLen((const U8*)src);
        while (end > 1 && src[end - 1] == '/') end--;
        I64 base = end;
        while (base > 0 && src[base - 1] != '/') base--;
        n = snprintf(out, MAX_PATH_LEN, "%s/%.*s", dst, (int)(end - base), src + base);
    } else {
        n = snprintf(out, MAX_PATH_LEN, "%s", dst);
    }
    return n >= MAX_PATH_LEN ? -K_ENAMETOOLONG : 0;
}

/* Copies a file, or with `recursive` a directory. Reports what fails; returns whether all of it worked. */
static Bool ShellCopy(const char *src, const char *dst, Bool recursive) {
    CKernelStat a, b;
    I64 err = SysStat((const U8*)src, &a);
    if (err < 0) {
        Print("cp: cannot open '%s': %s\n", src, KErrStr(err));
        return FALSE;
    }
    Bool exists = SysStat((const U8*)dst, &b) == 0;
    if (exists && a.st_ino == b.st_ino) {
        Print("cp: '%s' and '%s' are the same file\n", src, dst);
        return FALSE;
    }
    if ((a.st_mode & 0170000) == 0040000) {
        if (!recursive) {
            Print("cp: -r not given; leaving out directory '%s'\n", src);
            return FALSE;
        }
        U8 name[VFS_NAME_MAX + 1];
        I64 up = VFSResolveParent((const U8*)dst, TaskGetCurrent()->cwd, name);
        for (; up > 0 && up != a.st_ino; up = VFSGetInode(up)->parent_inode) {}
        err = up == a.st_ino ? -K_EINVAL : exists ? 0 : SysMkdir((const U8*)dst); /* not into itself */
        if (err < 0) {
            Print("cp: cannot create directory '%s': %s\n", dst, KErrStr(err));
            return FALSE;
        }
        Bool ok = TRUE;
        CVFSInode *dir = VFSGetInode(a.st_ino);
        for (I64 i = 0; i < dir->num_children && !g_interrupted; ++i) {
            const char *name_i = (const char*)VFSGetInode(dir->children[i])->name;
            char from[MAX_PATH_LEN], to[MAX_PATH_LEN];
            if (snprintf(from, sizeof(from), "%s/%s", src, name_i) >= MAX_PATH_LEN ||
                snprintf(to, sizeof(to), "%s/%s", dst, name_i) >= MAX_PATH_LEN) {
                Print("cp: '%s/%s': %s\n", dst, name_i, KErrStr(K_ENAMETOOLONG));
                ok = FALSE;
            } else if (!ShellCopy(from, to, TRUE)) ok = FALSE;
        }
        return ok;
    }

    I64 src_fd = SysOpen((const U8*)src, O_RDONLY);
    if (src_fd < 0) {
        Print("cp: cannot open '%s': %s\n", src, KErrStr(src_fd));
        return FALSE;
    }
    I64 dst_fd = SysOpen((const U8*)dst, O_CREAT | O_WRONLY | O_TRUNC);
    if (dst_fd < 0) {
        Print("cp: cannot create '%s': %s\n", dst, KErrStr(dst_fd));
        SysClose(src_fd);
        return FALSE;
    }
    U8 buf[4096];
    I64 n;
    while ((n = SysRead(src_fd, buf, sizeof(buf))) > 0) {
        n = SysWriteAll(dst_fd, buf, n);
        if (n < 0) break;
    }
    SysClose(src_fd);
    SysClose(dst_fd);
    if (n < 0) Print("cp: error copying '%s' to '%s': %s\n", src, dst, KErrStr(n));
    else if (!exists) SysChmod((const U8*)dst, a.st_mode & 0777);
    return n >= 0;
}

U0 ShellCmdCp(I64 argc, char **argv) {
    Bool recursive = FALSE;
    I64 first = 1;
    while (first < argc && argv[first][0] == '-' && argv[first][1]) {
        if (strcmp(argv[first], "-r") != 0 && strcmp(argv[first], "-R") != 0) {
            Print("cp: invalid option '%s'\n", argv[first]);
            g_last_exit_code = 1;
            return;
        }
        recursive = TRUE;
        first++;
    }
    if (argc - first < 2) {
        Print("Usage: cp [-r] <source...> <dest>\n");
        g_last_exit_code = 1;
        return;
    }
    const char *dst = argv[argc - 1];
    CKernelStat st;
    if (argc - first > 2 && (SysStat((const U8*)dst, &st) < 0 || (st.st_mode & 0170000) != 0040000)) {
        Print("cp: target '%s' is not a directory\n", dst);
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = first; i < argc - 1; ++i) {
        char target[MAX_PATH_LEN];
        I64 err = ShellTargetPath(argv[i], dst, target);
        if (err < 0) Print("cp: '%s': %s\n", dst, KErrStr(err));
        if (err < 0 || !ShellCopy(argv[i], target, recursive)) g_last_exit_code = 1;
    }
}

/*
 * Built-in Command: mv
 */
U0 ShellCmdMv(I64 argc, char **argv) {
    if (argc < 3) {
        Print("Usage: mv <source...> <dest>\n");
        g_last_exit_code = 1;
        return;
    }
    const char *dst = argv[argc - 1];
    CKernelStat st;
    if (argc > 3 && (SysStat((const U8*)dst, &st) < 0 || (st.st_mode & 0170000) != 0040000)) {
        Print("mv: target '%s' is not a directory\n", dst);
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc - 1; ++i) {
        char target[MAX_PATH_LEN];
        I64 err = ShellTargetPath(argv[i], dst, target);
        CKernelStat a, b;
        if (err == 0 && SysLStat((const U8*)argv[i], &a) == 0 && SysLStat((const U8*)target, &b) == 0 &&
            a.st_ino == b.st_ino) {
            Print("mv: '%s' and '%s' are the same file\n", argv[i], target);
            g_last_exit_code = 1;
            continue;
        }
        if (err == 0) err = SysRename((const U8*)argv[i], (const U8*)target);
        if (err < 0) {
            Print("mv: cannot move '%s' to '%s': %s\n", argv[i], target, KErrStr(err));
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: kill
 */


U0 ShellCmdKill(I64 argc, char **argv) {
    static const struct { const char *name; I64 num; } names[] = {
        { "HUP", SIGHUP }, { "INT", SIGINT }, { "QUIT", SIGQUIT }, { "KILL", SIGKILL }, { "SEGV", SIGSEGV },
        { "PIPE", SIGPIPE }, { "ALRM", SIGALRM }, { "TERM", SIGTERM }, { "CHLD", K_SIGCHLD },
        { "CONT", K_SIGCONT }, { "STOP", K_SIGSTOP }, { "TSTP", K_SIGTSTP },
    };
    I64 sig = SIGTERM;
    I64 first = 1;
    if (argc > 1 && argv[1][0] == '-') {
        const char *s = argv[1] + 1;
        first = 2;
        if (!ShellParseInt(s, &sig)) {
            sig = -1;
            if (strncmp(s, "SIG", 3) == 0) s += 3;
            for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
                if (strcmp(s, names[i].name) == 0) sig = names[i].num;
            }
        }
        if (sig < 0 || sig > K_NSIG) {
            Print("kill: %s: invalid signal\n", argv[1] + 1);
            g_last_exit_code = 1;
            return;
        }
    }
    if (first >= argc) {
        Print("Usage: kill [-sig] <pid...>\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = first; i < argc; ++i) {
        I64 pid = 0;
        if (!ShellNumberArg("kill", argv[i], &pid, 1)) continue;
        I64 err = SysKill(pid, sig);
        if (err < 0) {
            Print("kill: (%lld) - %s\n", (long long)pid, KErrStr(err));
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
    Bool want[4] = { FALSE, FALSE, FALSE, FALSE }; /* -s -n -r -m, always printed in this order */
    Bool any = FALSE;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) {
            json_mode = TRUE;
            continue;
        }
        if (argv[i][0] != '-' || !argv[i][1]) {
            ShellExtraArg("uname", argv[i]);
            return;
        }
        for (const char *o = argv[i] + 1; *o; ++o) {
            if (*o == 's') any = want[0] = TRUE;
            else if (*o == 'n') any = want[1] = TRUE;
            else if (*o == 'r') any = want[2] = TRUE;
            else if (*o == 'm') any = want[3] = TRUE;
            else if (*o == 'a') all = TRUE;
            else {
                Print("uname: invalid option -- '%c'\n", *o);
                g_last_exit_code = 1;
                return;
            }
        }
    }

    if (json_mode) {
        ShellPrintOut("{\"sysname\":\"HolyC-Unix\",\"nodename\":\"%s\",\"release\":\"%s\","
                      "\"version\":\"%s\",\"machine\":\"x86_64\",\"os\":\"GNU/TempleOS\"}\n",
                      g_sysctl_hostname, HOLYNIX_KERNEL_RELEASE, HOLYNIX_VERSION);
    } else if (all) {
        ShellPrintOut("HolyC-Unix %s %s Darwin arm64 HolyC-Compiler-v0.4.1 GNU/TempleOS\n",
                      g_sysctl_hostname, HOLYNIX_KERNEL_RELEASE);
    } else {
        const char *values[4] = { "HolyC-Unix", g_sysctl_hostname, HOLYNIX_KERNEL_RELEASE, "x86_64" };
        if (!any) want[0] = TRUE;
        Bool first = TRUE;
        for (I64 i = 0; i < 4; ++i) {
            if (!want[i]) continue;
            ShellPrintOut("%s%s", first ? "" : " ", values[i]);
            first = FALSE;
        }
        ShellPrintOut("\n");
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
    ShellPrintOut(" %02lld:%02lld:%02lld up %lld seconds, %lld ticks, load average: 0.00, 0.00, 0.00\n",
          (long long)hours, (long long)mins, (long long)secs,
          (long long)sec, (long long)KernelGetTicks());
}

/*
 * Built-in Command: whoami
 */
U0 ShellCmdWhoami(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    ShellPrintOut("%s\n", ShellUserName());
}

/*
 * Built-in Command: id
 */
U0 ShellCmdId(I64 argc, char **argv) {
    const char *u = argc > 1 ? argv[1] : ShellUserName();

    if (strcmp(u, "root") == 0) {
        ShellPrintOut("uid=0(root) gid=0(root) groups=0(root),10(wheel)\n");
    } else if (strcmp(u, "god") == 0) {
        ShellPrintOut("uid=777(god) gid=777(god) groups=777(god),1000(terry)\n");
    } else if (strcmp(u, "terry") != 0) {
        Print("id: '%s': no such user\n", u);
        g_last_exit_code = 1;
    } else {
        ShellPrintOut("uid=1000(terry) gid=1000(terry) groups=1000(terry),10(wheel),100(users)\n");
    }
}

/*
 * Built-in Command: groups
 */
U0 ShellCmdGroups(I64 argc, char **argv) {
    const char *u = argc > 1 ? argv[1] : ShellUserName();

    if (strcmp(u, "root") == 0) {
        ShellPrintOut("root wheel\n");
    } else if (strcmp(u, "god") == 0) {
        ShellPrintOut("god divine\n");
    } else if (strcmp(u, "terry") != 0) {
        Print("groups: '%s': no such user\n", u);
        g_last_exit_code = 1;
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
    (U0)argc; (U0)argv;
    Print("passwd: HolyNix has no passwords: su and sudo switch to any user without one\n");
    g_last_exit_code = 1;
}

/*
 * Built-in Command: stty
 */
U0 ShellCmdStty(I64 argc, char **argv) {
    struct winsize ws;
    I64 rows = 24, cols = 80; /* when the output is no terminal */
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_row > 0 && ws.ws_col > 0) {
        rows = ws.ws_row;
        cols = ws.ws_col;
    }
    if (argc > 1 && strcmp(argv[1], "size") == 0) {
        ShellPrintOut("%lld %lld\n", (long long)rows, (long long)cols);
    } else if (argc == 1 || strcmp(argv[1], "-a") == 0) {
        struct termios tio;
        I64 speed = 38400;
        if (tcgetattr(STDIN_FILENO, &tio) == 0) { /* the B constants are not the numbers everywhere */
            speed_t code = cfgetospeed(&tio);
            if (code == B9600) speed = 9600;
            else if (code == B19200) speed = 19200;
            else if (code == B115200) speed = 115200;
        }
        ShellPrintOut("speed %lld baud; rows %lld; columns %lld;\n"
                      "intr = ^C; erase = ^?; eof = ^D;\n",
                      (long long)speed, (long long)rows, (long long)cols);
    } else {
        Print("stty: '%s' is not supported: the shell sets the terminal mode itself (use stty [-a | size])\n", argv[1]);
        g_last_exit_code = 1;
    }
}

/*
 * Built-in Command: test / [
 */
static I64 ShellTestError(const char *cmd, const char *what, const char *arg) {
    Print("%s: %s: %s\n", cmd, arg, what);
    g_last_exit_code = 2;
    return 2;
}

I64 ShellCmdTest(I64 argc, char **argv) {
    const char *cmd = argv[0];
    I64 n = argc - 1;
    if (strcmp(cmd, "[") == 0) {
        if (n < 1 || strcmp(argv[n], "]") != 0) return ShellTestError(cmd, "missing ]", "syntax error");
        n--;
    }
    char **a = argv + 1;
    Bool negate = FALSE;
    while (n > 1 && strcmp(a[0], "!") == 0) {
        negate = !negate;
        a++;
        n--;
    }

    Bool yes = FALSE;
    if (n == 1) {
        yes = a[0][0] != '\0';
    } else if (n == 2) {
        const char *op = a[0];
        if (op[0] != '-' || !op[1] || op[2] || !strchr("fdezsLrwxn", op[1])) return ShellTestError(cmd, "unknown operator", op);
        if (op[1] == 'z') yes = a[1][0] == '\0';
        else if (op[1] == 'n') yes = a[1][0] != '\0';
        else {
            CKernelStat st;
            CTask *t = TaskGetCurrent();
            I64 err = op[1] == 'L' ? SysLStat((const U8*)a[1], &st) : SysStat((const U8*)a[1], &st);
            if (err == 0) {
                I64 type = st.st_mode & 0170000;
                I64 bits = VFSAccessBits(VFSGetInode(st.st_ino), t->uid, t->gid);
                switch (op[1]) {
                    case 'f': yes = type == 0100000; break;
                    case 'd': yes = type == 0040000; break;
                    case 'L': yes = type == 0120000; break;
                    case 's': yes = st.st_size > 0; break;
                    case 'r': yes = (bits & 4) != 0; break;
                    case 'w': yes = (bits & 2) != 0; break;
                    case 'x': yes = (bits & 1) != 0; break;
                    default:  yes = TRUE; break;
                }
            }
        }
    } else if (n == 3) {
        const char *op = a[1];
        if (strcmp(op, "=") == 0 || strcmp(op, "==") == 0) yes = strcmp(a[0], a[2]) == 0;
        else if (strcmp(op, "!=") == 0) yes = strcmp(a[0], a[2]) != 0;
        else {
            static const char *ops[] = { "-eq", "-ne", "-lt", "-le", "-gt", "-ge" };
            I64 which = -1, l = 0, r = 0;
            for (I64 i = 0; i < 6; ++i) {
                if (strcmp(op, ops[i]) == 0) which = i;
            }
            if (which < 0) return ShellTestError(cmd, "unknown operator", op);
            if (!ShellParseInt(a[0], &l)) return ShellTestError(cmd, "not a number", a[0]);
            if (!ShellParseInt(a[2], &r)) return ShellTestError(cmd, "not a number", a[2]);
            Bool results[] = { l == r, l != r, l < r, l <= r, l > r, l >= r };
            yes = results[which];
        }
    } else if (n > 3) {
        return ShellTestError(cmd, "too many arguments (join tests with && and ||)", a[3]);
    }
    g_last_exit_code = (yes != negate) ? 0 : 1;
    return g_last_exit_code;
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
    I64 n = NetCurl(url, flags, out_buf, sizeof(out_buf));
    if (n > 0 && outfile) {
        I64 fd = SysOpen((const U8*)outfile, O_CREAT | O_WRONLY | O_TRUNC);
        I64 err = fd < 0 ? fd : SysWriteAll(fd, (const U8*)out_buf, n);
        if (fd >= 0) SysClose(fd);
        if (err < 0) {
            Print("curl: cannot write '%s': %s\n", outfile, KErrStr(err));
            g_last_exit_code = 1;
        }
    } else if (n > 0) {
        ShellPrintOut("%s", out_buf);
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
    I64 field = 0;
    const char *file = NULL;

    for (I64 i = 1; i < argc; ++i) {
        const char *val = argv[i][0] && argv[i][1] && argv[i][2] ? argv[i] + 2 : NULL;
        if (strncmp(argv[i], "-d", 2) == 0) {
            if (!val && i + 1 < argc) val = argv[++i];
            if (!val || strlen(val) != 1) {
                Print("cut: the delimiter must be a single character\n");
                g_last_exit_code = 1;
                return;
            }
            delim = val[0];
        } else if (strncmp(argv[i], "-f", 2) == 0) {
            if (!val && i + 1 < argc) val = argv[++i];
            if (!ShellParseInt(val, &field) || field < 1) {
                Print("cut: -f needs one field number, from 1\n");
                g_last_exit_code = 1;
                return;
            }
        } else if (argv[i][0] == '-' && argv[i][1]) {
            Print("cut: invalid option '%s'\n", argv[i]);
            g_last_exit_code = 1;
            return;
        } else {
            file = argv[i];
        }
    }
    if (field == 0) {
        Print("usage: cut -f N [-d C] [file]\n");
        g_last_exit_code = 1;
        return;
    }

    I64 len = 0;
    char *text = ShellReadInput("cut", file, &len);
    if (!text) return;
    for (char *line = text, *end; (end = ShellNextLine(line, text + len)) != NULL && !g_out_failed; line = end + 1) {
        *end = '\0';
        char *val = line;
        char *stop = strchr(val, delim);
        if (stop) { /* a line without the delimiter is printed whole */
            for (I64 f = 1; f < field && val; ++f) {
                val = stop ? stop + 1 : NULL;
                stop = val ? strchr(val, delim) : NULL;
            }
            if (stop) *stop = '\0';
        }
        ShellPrintOut("%s\n", val ? val : "");
    }
    Free(text);
}

#define TR_SET_MAX 4096 /* characters in one expanded string */

/* One character of a tr string at *pp, with \n \t \r \a \b \f \v, \NNN (octal) and \c read as escapes. */
static U8 TrCharacter(const char **pp) {
    const char *p = *pp;
    U8 c = (U8)*p++;
    if (c == '\\' && *p) {
        c = (U8)*p++;
        if (c >= '0' && c <= '7') {
            I64 v = c - '0';
            for (I64 i = 0; i < 2 && *p >= '0' && *p <= '7' && v * 8 + (*p - '0') <= 255; ++i) v = v * 8 + (*p++ - '0');
            c = (U8)v;
        } else if (c == 'n') c = '\n';
        else if (c == 't') c = '\t';
        else if (c == 'r') c = '\r';
        else if (c == 'a') c = '\a';
        else if (c == 'b') c = '\b';
        else if (c == 'f') c = '\f';
        else if (c == 'v') c = '\v';
    }
    *pp = p;
    return c;
}

/* Whether the ASCII character c is in the named class, 0 or 1; -1 when there is no such class. */
static I64 TrInClass(const char *name, I64 c) {
    if (strcmp(name, "alpha") == 0) return isalpha((int)c) != 0;
    if (strcmp(name, "digit") == 0) return isdigit((int)c) != 0;
    if (strcmp(name, "alnum") == 0) return isalnum((int)c) != 0;
    if (strcmp(name, "upper") == 0) return isupper((int)c) != 0;
    if (strcmp(name, "lower") == 0) return islower((int)c) != 0;
    if (strcmp(name, "space") == 0) return isspace((int)c) != 0;
    if (strcmp(name, "blank") == 0) return c == ' ' || c == '\t';
    if (strcmp(name, "punct") == 0) return ispunct((int)c) != 0;
    if (strcmp(name, "cntrl") == 0) return iscntrl((int)c) != 0;
    if (strcmp(name, "print") == 0) return isprint((int)c) != 0;
    if (strcmp(name, "graph") == 0) return isgraph((int)c) != 0;
    if (strcmp(name, "xdigit") == 0) return isxdigit((int)c) != 0;
    return -1;
}

/*
 * Expands ranges (a-z), classes ([:lower:]) and escapes into the characters they stand for. Returns their number,
 * or -1 after saying what is wrong with the string.
 */
static I64 TrExpandSet(const char *in, U8 *out, I64 cap) {
    I64 n = 0;
    while (*in) {
        const char *close = in[0] == '[' && in[1] == ':' ? strstr(in + 2, ":]") : NULL;
        if (close) {
            char name[16];
            snprintf(name, sizeof(name), "%.*s", (int)Min((I64)(close - in) - 2, 15), in + 2);
            if (TrInClass(name, 'a') < 0) {
                Print("tr: invalid character class '%s'\n", name);
                return -1;
            }
            for (I64 c = 0; c < 128 && n < cap; ++c) {
                if (TrInClass(name, c)) out[n++] = (U8)c;
            }
            in = close + 2;
        } else if ((in[0] == '[' && in[1] == '=' && in[2]) ||
                   (in[0] == '[' && in[1] && in[2] == '*' && in[3 + strspn(in + 3, "0123456789")] == ']')) {
            Print("tr: [=c=] and [c*n] are not supported\n");
            return -1;
        } else {
            I64 first = TrCharacter(&in), last = first;
            if (in[0] == '-' && in[1]) {
                in++;
                last = TrCharacter(&in);
                if (last < first) {
                    Print("tr: the range from character %lld to %lld runs backwards\n", (long long)first, (long long)last);
                    return -1;
                }
            }
            for (I64 c = first; c <= last && n < cap; ++c) out[n++] = (U8)c;
        }
        if (n >= cap) {
            Print("tr: a string stands for more than %lld characters\n", (long long)cap - 1);
            return -1;
        }
    }
    return n;
}

/*
 * Built-in Command: tr
 */
U0 ShellCmdTr(I64 argc, char **argv) {
    Bool opt_c = FALSE, opt_d = FALSE, opt_s = FALSE;
    I64 first = 1;
    g_last_exit_code = 1; /* until the options and strings prove right */
    for (; first < argc && argv[first][0] == '-' && argv[first][1]; ++first) {
        if (strcmp(argv[first], "--") == 0) { first++; break; }
        for (const char *o = argv[first] + 1; *o; ++o) {
            if (*o == 'c' || *o == 'C') opt_c = TRUE;
            else if (*o == 'd') opt_d = TRUE;
            else if (*o == 's') opt_s = TRUE;
            else {
                Print("tr: invalid option -- '%c'\n", *o);
                return;
            }
        }
    }
    I64 sets = argc - first;
    /* -d takes one string, -s one or two, -d -s both, and a translation both */
    if (sets < 1 || sets > 2 || (opt_d && !opt_s && sets != 1) || (opt_d && opt_s && sets != 2) ||
        (!opt_d && !opt_s && sets != 2)) {
        Print("usage: tr [-c] [-s] string1 string2 | tr [-c] -d string1 | tr [-c] -s string1 | tr [-c] -ds string1 string2\n");
        return;
    }
    U8 from[TR_SET_MAX], to[TR_SET_MAX];
    I64 n_from = TrExpandSet(argv[first], from, sizeof(from));
    I64 n_to = n_from >= 0 && sets == 2 ? TrExpandSet(argv[first + 1], to, sizeof(to)) : 0;
    if (n_from < 0 || n_to < 0) return;
    Bool translate = !opt_d && sets == 2;
    if (translate && n_to == 0) {
        Print("tr: string2 must not be empty when translating\n");
        return;
    }
    if (opt_c) { /* string1 becomes every other character, in order */
        Bool listed[256];
        for (I64 i = 0; i < 256; ++i) listed[i] = FALSE;
        for (I64 i = 0; i < n_from; ++i) listed[from[i]] = TRUE;
        n_from = 0;
        for (I64 i = 0; i < 256; ++i) {
            if (!listed[i]) from[n_from++] = (U8)i;
        }
    }

    /* What each byte becomes, or -1 when it is dropped; a short string2 repeats its last character */
    I64 map[256];
    Bool squeeze[256];
    for (I64 i = 0; i < 256; ++i) {
        map[i] = i;
        squeeze[i] = FALSE;
    }
    for (I64 i = 0; i < n_from && (opt_d || translate); ++i) map[from[i]] = opt_d ? -1 : to[Min(i, n_to - 1)];
    if (opt_s) {
        for (I64 i = 0; i < (sets == 2 ? n_to : n_from); ++i) squeeze[sets == 2 ? to[i] : from[i]] = TRUE;
    }

    g_last_exit_code = 0;
    U8 buf[4096];
    I64 n;
    I64 last = -1;
    while ((n = SysRead(STDIN_FILENO, buf, sizeof(buf))) > 0) {
        I64 out = 0;
        for (I64 i = 0; i < n; ++i) {
            I64 c = map[buf[i]];
            if (c < 0 || (c == last && squeeze[c])) continue;
            buf[out++] = (U8)c;
            last = c;
        }
        if (!ShellOut((const char*)buf, out)) return;
    }
    if (n < 0) {
        Print("tr: %s\n", KErrStr(n));
        g_last_exit_code = 1;
    }
}

/*
 * Built-in Command: sed
 */
/* Copies a part of an s/// command up to the unescaped delimiter; \delim gives the delimiter itself. */
static const char *ShellSedPart(const char *p, char delim, char *out, I64 cap) {
    I64 n = 0;
    while (*p && *p != delim) {
        if (*p == '\\' && p[1] == delim) p++;
        else if (*p == '\\' && p[1] && n < cap - 2) out[n++] = *p++;
        if (n < cap - 1) out[n++] = *p;
        p++;
    }
    out[n] = '\0';
    return *p ? p + 1 : NULL;
}

U0 ShellCmdSed(I64 argc, char **argv) {
    Bool extended = argc > 1 && strcmp(argv[1], "-E") == 0;
    I64 at = extended ? 2 : 1;
    if (argc - at < 1 || argc - at > 2) {
        Print("usage: sed [-E] 's/regex/replacement/[g]' [file]\n");
        g_last_exit_code = 1;
        return;
    }
    const char *expr = argv[at];
    I64 cap = StrLen((const U8*)expr) + 1;
    char *find = (char*)MAlloc(cap);
    char *repl = (char*)MAlloc(cap);
    const char *p = NULL;
    if (expr[0] == 's' && expr[1] && expr[1] != '\\') {
        p = ShellSedPart(expr + 2, expr[1], find, cap);
        if (p) p = ShellSedPart(p, expr[1], repl, cap);
    }
    Bool global = p && strcmp(p, "g") == 0;
    regex_t re;
    if (!p || (*p && !global) || !find[0] || regcomp(&re, find, extended ? REG_EXTENDED : 0) != 0) {
        Print("sed: '%s': only s/regex/replacement/ and s/regex/replacement/g with a valid regex are supported\n", expr);
        g_last_exit_code = 1;
        Free(find);
        Free(repl);
        return;
    }
    I64 len = 0;
    char *text = ShellReadInput("sed", at + 1 < argc ? argv[at + 1] : NULL, &len);
    for (char *line = text, *end; text && (end = ShellNextLine(line, text + len)) != NULL && !g_out_failed; line = end + 1) {
        Bool had_newline = end < text + len;
        *end = '\0';
        char *lp = line;
        regmatch_t m[10];
        Bool after_match = FALSE; /* an empty match right behind another match does not count */
        while (regexec(&re, lp, 10, m, lp == line ? 0 : REG_NOTBOL) == 0) {
            Bool empty = m[0].rm_eo == m[0].rm_so;
            ShellOut(lp, m[0].rm_so);
            for (const char *r = repl; *r && !(empty && after_match && m[0].rm_so == 0); ++r) {
                I64 group = -1;
                if (*r == '&') group = 0;
                else if (*r == '\\' && r[1]) {
                    ++r;
                    if (*r >= '1' && *r <= '9') group = *r - '0';
                }
                if (group < 0) ShellOut(r, 1);
                else if (m[group].rm_so >= 0) ShellOut(lp + m[group].rm_so, m[group].rm_eo - m[group].rm_so);
            }
            lp += m[0].rm_eo;
            if (!global) break;
            after_match = !empty;
            if (empty) {
                if (!*lp) break;
                ShellOut(lp++, 1); /* go on behind the next character */
            }
        }
        ShellOut(lp, StrLen((const U8*)lp));
        if (had_newline) ShellOut("\n", 1);
    }
    regfree(&re);
    Free(text);
    Free(find);
    Free(repl);
}

/*
 * Built-in Command: paste
 */
U0 ShellCmdPaste(I64 argc, char **argv) {
    if (argc != 3) {
        Print("usage: paste file1 file2\n");
        g_last_exit_code = 1;
        return;
    }
    I64 n1 = 0, n2 = 0;
    char *t1 = ShellReadInput("paste", argv[1], &n1);
    char *t2 = t1 ? ShellReadInput("paste", argv[2], &n2) : NULL;
    if (t2) {
        char *l1 = t1, *l2 = t2;
        while (!g_out_failed) {
            char *e1 = ShellNextLine(l1, t1 + n1);
            char *e2 = ShellNextLine(l2, t2 + n2);
            if (!e1 && !e2) break;
            if (e1) *e1 = '\0';
            if (e2) *e2 = '\0';
            ShellPrintOut("%s\t%s\n", e1 ? l1 : "", e2 ? l2 : "");
            if (e1) l1 = e1 + 1;
            if (e2) l2 = e2 + 1;
        }
    }
    Free(t1);
    Free(t2);
}

/*
 * Built-in Command: fold
 */
U0 ShellCmdFold(I64 argc, char **argv) {
    I64 width = 80;
    I64 files = 0; /* ShellKeepFile */
    for (I64 i = 1; i < argc; ++i) {
        if (strncmp(argv[i], "-w", 2) == 0) {
            const char *val = argv[i][2] ? argv[i] + 2 : i + 1 < argc ? argv[++i] : NULL;
            if (!ShellParseInt(val, &width) || width < 1) {
                Print("fold: -w needs a width, from 1\n");
                g_last_exit_code = 1;
                return;
            }
        } else ShellKeepFile(argv, &files, i);
    }
    for (I64 f = 0; (f < files || f == 0) && !g_out_failed; ++f) {
        I64 len = 0;
        char *text = ShellReadInput("fold", f < files ? argv[f] : NULL, &len);
        if (!text) continue;
        I64 start = 0;
        for (I64 i = 0; i < len && !g_out_failed; ++i) {
            if (text[i] == '\n') {
                ShellOut(text + start, i + 1 - start);
                start = i + 1;
            } else if (i - start == width) { /* another character follows a full line */
                ShellOut(text + start, width);
                ShellOut("\n", 1);
                start = i;
            }
        }
        ShellOut(text + start, len - start);
        Free(text);
    }
}

/*
 * Built-in Commands: basename, dirname
 */
U0 ShellCmdBasename(I64 argc, char **argv) {
    if (argc < 2) { Print("usage: basename string [suffix]\n"); g_last_exit_code = 1; return; }
    char *p = argv[1];
    I64 end = strlen(p);
    while (end > 1 && p[end - 1] == '/') end--;
    I64 start = end;
    while (start > 0 && p[start - 1] != '/') start--;
    if (start == end && end > 0) start = 0; /* "/" itself */
    I64 slen = argc > 2 ? (I64)strlen(argv[2]) : 0;
    if (end - start > slen && strncmp(p + end - slen, slen ? argv[2] : "", (size_t)slen) == 0) end -= slen;
    ShellPrintOut("%.*s\n", (int)(end - start), p + start);
}

U0 ShellCmdDirname(I64 argc, char **argv) {
    if (argc < 2) { Print("usage: dirname string...\n"); g_last_exit_code = 1; return; }
    for (I64 i = 1; i < argc; ++i) {
        const char *p = argv[i];
        I64 end = strlen(p);
        while (end > 1 && p[end - 1] == '/') end--;
        while (end > 0 && p[end - 1] != '/') end--;
        while (end > 1 && p[end - 1] == '/') end--;
        if (end == 0) ShellPrintOut(".\n");
        else ShellPrintOut("%.*s\n", (int)end, p);
    }
}

/*
 * Built-in Commands: lsmod, insmod, rmmod
 */
extern I64 ModuleFormatList(char *out_buf, I64 max_len);
extern I64 ModuleFormatJson(char *out_buf, I64 max_len);
extern I64 ModuleAdd(const char *name, I64 size, const char *author);
extern I64 ModuleRemove(const char *name);

/* Whether the user is root; if not, says so under the command's name and sets the status. */
static Bool ShellNeedRoot(const char *cmd) {
    if (TaskGetCurrent()->uid == 0) return TRUE;
    Print("%s: only root may do this (try sudo)\n", cmd);
    g_last_exit_code = 1;
    return FALSE;
}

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
    /* The file system is all the memory the kernel accounts for; the times are those of the host process */
    I64 used_kb = (g_vfs_bytes + 1023) / 1024;
    I64 free_kb = VFS_MAX_BYTES / 1024 - used_kb;
    struct rusage ru;
    getrusage(RUSAGE_SELF, &ru);
    I64 up_ms = Max(GetTimestampMs() - g_kernel_start_time_ms, 1);
    I64 us = Min((ru.ru_utime.tv_sec * 1000 + ru.ru_utime.tv_usec / 1000) * 100 / up_ms, 100);
    I64 sy = Min((ru.ru_stime.tv_sec * 1000 + ru.ru_stime.tv_usec / 1000) * 100 / up_ms, 100 - us);
    if (json_mode) {
        ShellPrintOut("{\"procs_r\":1,\"procs_b\":0,\"mem_swpd_kb\":0,\"mem_free_kb\":%lld,"
                      "\"mem_buff_kb\":0,\"mem_cache_kb\":%lld,\"cpu_us\":%lld,\"cpu_sy\":%lld,\"cpu_id\":%lld}\n",
                      (long long)free_kb, (long long)used_kb, (long long)us, (long long)sy, (long long)(100 - us - sy));
        g_last_exit_code = 0;
        return;
    }
    ShellPrintOut("procs -----------memory---------- ---swap-- -----io---- -system-- ------cpu-----\n"
                  " r  b   swpd   free   buff  cache   si   so    bi    bo   in   cs us sy id wa st\n"
                  " 1  0      0 %6lld      0 %6lld    0    0     0     0    0    0 %2lld %2lld %2lld  0  0\n",
                  (long long)free_kb, (long long)used_kb, (long long)us, (long long)sy, (long long)(100 - us - sy));
    g_last_exit_code = 0;
}

U0 ShellCmdUlimit(I64 argc, char **argv) {
    const char *opt = argc > 1 ? argv[1] : "-a";
    struct rlimit rl; /* the stack is that of the host process */
    I64 stack_kb = getrlimit(RLIMIT_STACK, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY ? (I64)(rl.rlim_cur / 1024) : 8192;
    if (strcmp(opt, "-n") == 0) ShellPrintOut("%d\n", MAX_FDS);
    else if (strcmp(opt, "-u") == 0) ShellPrintOut("%d\n", MAX_TASKS);
    else if (strcmp(opt, "-f") == 0) ShellPrintOut("%lld\n", (long long)(VFS_MAX_BYTES / 512));
    else if (strcmp(opt, "-s") == 0) ShellPrintOut("%lld\n", (long long)stack_kb);
    else if (strcmp(opt, "-a") == 0) {
        ShellPrintOut("file size               (blocks, -f) %lld\n"
                      "open files                      (-n) %d\n"
                      "stack size              (kbytes, -s) %lld\n"
                      "max user processes              (-u) %d\n",
                      (long long)(VFS_MAX_BYTES / 512), MAX_FDS, (long long)stack_kb, MAX_TASKS);
    } else {
        Print("ulimit: '%s': only -a, -f, -n, -s and -u are supported, and the limits are fixed\n", opt);
        g_last_exit_code = 1;
    }
}

extern I64 PSTreeFormat(char *out_buf, I64 max_len);
U0 ShellCmdPstree(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    char buf[8192];
    PSTreeFormat(buf, sizeof(buf));
    ShellPrintOut("%s", buf);
    g_last_exit_code = 0;
}

U0 ShellCmdIpcs(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    /* Tasks talk through pipes; there are no System V objects to list */
    ShellPrintOut("\n------ Message Queues --------\n"
                  "key        msqid      owner      perms      used-bytes   messages\n"
                  "\n------ Shared Memory Segments --------\n"
                  "key        shmid      owner      perms      bytes      nattch     status\n"
                  "\n------ Semaphore Arrays --------\n"
                  "key        semid      owner      perms      nsems\n\n");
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
    "ls", "cd", "pwd", "mkdir", "rmdir", "touch", "rm", "cp", "mv", "cat", "echo",
    "ps", "kill", "uname", "uptime", "whoami", "dmesg", "god", "grep",
    "head", "tail", "wc", "stat", "chmod", "chown", "date", "find",
    "sort", "uniq", "tee", "seq", "ln", "readlink", "df", "du", "diff",
    "hexdump", "cal", "sleep", "exit", "break", "continue", "return", "read", "export", "unset", "env", "printenv",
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
                Print("which: no %s in (/bin:/usr/bin:/sbin)\n", name);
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
                Print("type: %s: not found\n", name);
                not_found++;
            }
        }
    }
    g_last_exit_code = (not_found > 0) ? 1 : 0;
}

/* A host name goes into prompts, /proc and JSON: letters, digits, '-' and '.' only. */
static Bool ShellSetHostname(const char *cmd, const char *name) {
    size_t n = strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.");
    if (n == 0 || name[n] || n >= sizeof(g_sysctl_hostname)) {
        Print("%s: '%s' is not a valid host name (letters, digits, - and ., at most %zu)\n", cmd, name, sizeof(g_sysctl_hostname) - 1);
        g_last_exit_code = 1;
        return FALSE;
    }
    strcpy(g_sysctl_hostname, name);
    return TRUE;
}

U0 ShellCmdHostname(I64 argc, char **argv) {
    if (argc > 1) {
        CTask *t = TaskGetCurrent();
        if (t && t->uid != 0) {
            Print("hostname: you must be root to change the host name\n");
            g_last_exit_code = 1;
            return;
        }
        if (!ShellSetHostname("hostname", argv[1])) return;
        ShellPrintOut("hostname updated to '%s'\n", argv[1]);
    } else {
        ShellPrintOut("%s\n", g_sysctl_hostname);
    }
    g_last_exit_code = 0;
}

U0 ShellCmdSync(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    if (!g_disk_path) {
        ShellPrintOut("sync: nothing to write, files last until this session ends (--disk FILE keeps them) [OK]\n");
        return;
    }
    char err[256];
    if (DiskSave(g_disk_path, err, sizeof(err)) == 0) {
        ShellPrintOut("sync: file system written to %s [OK]\n", g_disk_path);
    } else {
        Print("sync: cannot write %s: %s\n", g_disk_path, err);
        g_last_exit_code = 1;
    }
}

U0 ShellCmdWho(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    time_t boot = (time_t)(g_kernel_start_time_ms / 1000);
    char when[32];
    strftime(when, sizeof(when), "%Y-%m-%d %H:%M", gmtime(&boot));
    ShellPrintOut("%-8s tty1         %s\n", ShellUserName(), when);
}

U0 ShellCmdW(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    time_t now = time(NULL), boot = (time_t)(g_kernel_start_time_ms / 1000);
    char now_s[16], boot_s[16];
    strftime(now_s, sizeof(now_s), "%H:%M:%S", gmtime(&now));
    strftime(boot_s, sizeof(boot_s), "%H:%M", gmtime(&boot));
    ShellPrintOut(" %s up %lld seconds, 1 user, load average: 0.00, 0.00, 0.00\n", now_s, (long long)KernelGetUptimeSec());
    ShellPrintOut("%-8s TTY      LOGIN@   WHAT\n", "USER");
    ShellPrintOut("%-8s tty1     %s    holysh\n", ShellUserName(), boot_s);
}

U0 ShellCmdNl(I64 argc, char **argv) {
    I64 len = 0;
    char *text = ShellReadInputs("nl", argv + 1, argc - 1, &len);
    if (!text) return;
    I64 line_no = 1;
    for (char *line = text, *end; (end = ShellNextLine(line, text + len)) != NULL && !g_out_failed; line = end + 1) {
        *end = '\0';
        if (*line) ShellPrintOut("%6lld\t%s\n", (long long)line_no++, line);
        else ShellPrintOut("       \n"); /* an empty line gets no number */
    }
    Free(text);
}

U0 ShellCmdXxd(I64 argc, char **argv) {
    Bool plain = FALSE;
    const char *file = NULL;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-p") == 0) plain = TRUE;
        else if (argv[i][0] == '-' && argv[i][1]) {
            Print("%s: invalid option '%s'\n", argv[0], argv[i]);
            g_last_exit_code = 1;
            return;
        } else if (file) {
            ShellExtraArg(argv[0], argv[i]);
            return;
        } else file = argv[i];
    }
    I64 len = 0;
    U8 *data = (U8*)ShellReadInput(argv[0], file, &len);
    if (!data) return;
    if (plain) {
        for (I64 i = 0; i < len && !g_out_failed; ++i) {
            ShellPrintOut("%02x%s", data[i], (i % 30 == 29 || i + 1 == len) ? "\n" : "");
        }
    } else {
        for (I64 i = 0; i < len && !g_out_failed; i += 16) {
            char row[96];
            I64 at = snprintf(row, sizeof(row), "%08llx: ", (long long)i);
            for (I64 j = 0; j < 16; ++j) {
                if (i + j < len) at += BufPrint(row, at, sizeof(row), "%02x", data[i + j]);
                else at += BufPrint(row, at, sizeof(row), "  ");
                if (j % 2 == 1) row[at++] = ' ';
            }
            row[at++] = ' ';
            for (I64 j = 0; j < 16 && i + j < len; ++j) {
                row[at++] = (data[i + j] >= 32 && data[i + j] <= 126) ? (char)data[i + j] : '.';
            }
            row[at++] = '\n';
            ShellOut(row, at);
        }
    }
    Free(data);
}

U0 ShellCmdTime(I64 argc, char **argv) {
    if (argc < 2) {
        Print("usage: time command [args...]\n");
        g_last_exit_code = 1;
        return;
    }
    struct rusage before, after;
    I64 start = GetTimestampMs();
    getrusage(RUSAGE_SELF, &before);
    I64 res = ShellExecuteCommand(argc - 1, argv + 1);
    getrusage(RUSAGE_SELF, &after);
    double real = (double)(GetTimestampMs() - start) / 1000.0;
    double user = (double)(after.ru_utime.tv_sec - before.ru_utime.tv_sec) +
                  (double)(after.ru_utime.tv_usec - before.ru_utime.tv_usec) / 1e6;
    double sys = (double)(after.ru_stime.tv_sec - before.ru_stime.tv_sec) +
                 (double)(after.ru_stime.tv_usec - before.ru_stime.tv_usec) / 1e6;
    Print("\nreal\t0m%.3fs\nuser\t0m%.3fs\nsys\t0m%.3fs\n", real, user, sys);
    g_last_exit_code = SHELL_IS_JUMP(res) ? 0 : res;
}

/*
 * Built-in Command: dmesg
 */
U0 ShellCmdDmesg(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    U8 dmesg_buf[DMESG_BUFFER_SIZE + 1];
    I64 n = DmesgRead(dmesg_buf, sizeof(dmesg_buf));
    if (n > 0) ShellOut((const char*)dmesg_buf, n);
}

/*
 * Built-in Command: god (TempleOS Oracle)
 */
U0 ShellCmdGod(I64 argc, char **argv) {
    I64 words = 7;
    if (argc > 1 && !ShellNumberArg("god", argv[1], &words, 1)) return;
    if (words < 1 || words > 100000) {
        Print("god: the number of words must be from 1 to 100000\n");
        g_last_exit_code = 1;
        return;
    }
    GodSpeak(words);
}

/*
 * Built-in Command: grep
 */
U0 ShellCmdGrep(I64 argc, char **argv) {
    Bool invert = FALSE;
    Bool count_only = FALSE;
    Bool line_numbers = FALSE;
    Bool quiet = FALSE;
    Bool fixed = FALSE;
    int cflags = REG_NOSUB;
    const char *pattern = NULL;
    I64 first_file = argc;

    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] == '-' && argv[i][1] && !pattern) {
            for (const char *o = argv[i] + 1; *o; ++o) {
                if (*o == 'v') invert = TRUE;
                else if (*o == 'i') cflags |= REG_ICASE;
                else if (*o == 'c') count_only = TRUE;
                else if (*o == 'n') line_numbers = TRUE;
                else if (*o == 'q') quiet = TRUE;
                else if (*o == 'E') cflags |= REG_EXTENDED;
                else if (*o == 'F') fixed = TRUE;
                else if (*o == 'e' && !o[1] && i + 1 < argc) pattern = argv[++i];
                else {
                    Print("grep: invalid option -- '%c'\n", *o);
                    g_last_exit_code = 2;
                    return;
                }
                if (pattern) break;
            }
        } else if (!pattern) {
            pattern = argv[i];
        } else {
            first_file = i;
            break;
        }
    }
    if (!pattern) {
        Print("Usage: grep [-v] [-i] [-c] [-n] [-q] [-E | -F] <pattern> [file...]\n");
        g_last_exit_code = 2;
        return;
    }
    regex_t re;
    if (!fixed && pattern[0] && regcomp(&re, pattern, cflags) != 0) {
        Print("grep: invalid regular expression '%s'\n", pattern);
        g_last_exit_code = 2;
        return;
    }

    I64 total = 0;
    Bool failed = FALSE;
    Bool names = argc - first_file > 1;
    for (I64 f = first_file; f < argc || f == first_file; ++f) {
        const char *file = f < argc ? argv[f] : NULL;
        I64 len = 0;
        char *text = ShellReadInput("grep", file, &len);
        if (!text) {
            failed = TRUE;
            continue;
        }
        I64 matches = 0, line_no = 0;
        for (char *line = text, *end; (end = ShellNextLine(line, text + len)) != NULL && !g_out_failed; line = end + 1) {
            *end = '\0';
            line_no++;
            Bool hit = !pattern[0];
            if (!hit && fixed) hit = ((cflags & REG_ICASE) ? strcasestr(line, pattern) : strstr(line, pattern)) != NULL;
            else if (!hit) hit = regexec(&re, line, 0, NULL, 0) == 0;
            if (hit == invert) continue;
            matches++;
            if (count_only || quiet) continue;
            if (names) ShellPrintOut("%s:", file);
            if (line_numbers) ShellPrintOut("%lld:", (long long)line_no);
            ShellPrintOut("%s\n", line);
        }
        if (count_only && !quiet) {
            if (names) ShellPrintOut("%s:", file);
            ShellPrintOut("%lld\n", (long long)matches);
        }
        total += matches;
        Free(text);
    }
    if (!fixed && pattern[0]) regfree(&re);
    if (!g_out_failed) g_last_exit_code = failed ? 2 : total > 0 ? 0 : 1;
}

/* Before the text of one of several files, head and tail name it. */
static U0 ShellFileTitle(const char *name, I64 *shown) {
    ShellPrintOut("%s==> %s <==\n", (*shown)++ ? "\n" : "", strcmp(name, "-") == 0 ? "standard input" : name);
}

/*
 * Built-in Command: head
 */
U0 ShellCmdHead(I64 argc, char **argv) {
    I64 max_lines = 10;
    I64 max_bytes = -1;
    I64 files = 0; /* ShellKeepFile */

    for (I64 i = 1; i < argc; ++i) {
        Bool bytes = strncmp(argv[i], "-c", 2) == 0;
        if (bytes || strncmp(argv[i], "-n", 2) == 0) {
            const char *val = argv[i][2] ? argv[i] + 2 : i + 1 < argc ? argv[++i] : NULL;
            if (!ShellNumberArg("head", val, bytes ? &max_bytes : &max_lines, 1)) return;
            if ((bytes ? max_bytes : max_lines) < 0) {
                Print("head: a negative count is not supported\n");
                g_last_exit_code = 1;
                return;
            }
            if (!bytes) max_bytes = -1; /* the last of -n and -c counts */
        } else if (argv[i][0] == '-' && isdigit((unsigned char)argv[i][1])) {
            if (!ShellNumberArg("head", argv[i] + 1, &max_lines, 1)) return;
            max_bytes = -1;
        } else {
            ShellKeepFile(argv, &files, i);
        }
    }

    I64 shown = 0; /* file titles */
    for (I64 f = 0; (f < files || f == 0) && !g_out_failed && !g_interrupted; ++f) {
        const char *filepath = f < files && strcmp(argv[f], "-") != 0 ? argv[f] : NULL;
        I64 fd = filepath ? SysOpen((const U8*)filepath, O_RDONLY) : STDIN_FILENO;
        I64 n = fd;
        I64 lines_seen = 0;
        I64 bytes_seen = 0;
        if (fd >= 0 && files > 1) ShellFileTitle(argv[f], &shown);
        while (fd >= 0 && (max_bytes >= 0 ? bytes_seen < max_bytes : lines_seen < max_lines)) {
            U8 ch;
            n = SysRead(fd, &ch, 1);
            if (n <= 0 || !ShellOut((const char*)&ch, 1)) break;
            bytes_seen++;
            if (ch == '\n') lines_seen++;
        }
        if (filepath && fd >= 0) SysClose(fd);
        if (n < 0) {
            Print("head: cannot open '%s': %s\n", filepath ? filepath : "-", KErrStr(n));
            g_last_exit_code = 1;
        }
    }
}

/* Prints the chosen counts of wc, then the name when there is one. */
static U0 ShellWcLine(const I64 *counts, const Bool *wanted, const char *name) {
    Bool only_one = wanted[0] + wanted[1] + wanted[2] == 1;
    for (I64 i = 0; i < 3; ++i) {
        if (wanted[i]) ShellPrintOut(only_one ? "%lld" : " %5lld", (long long)counts[i]);
    }
    if (name) ShellPrintOut(" %s", name);
    ShellPrintOut("\n");
}

/*
 * Built-in Command: wc
 */
U0 ShellCmdWc(I64 argc, char **argv) {
    Bool wanted[3] = { FALSE, FALSE, FALSE }; /* lines, words, bytes */
    I64 files = 0; /* ShellKeepFile */

    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] == '-' && argv[i][1]) {
            for (I64 j = 1; argv[i][j]; ++j) {
                if (argv[i][j] == 'l') wanted[0] = TRUE;
                else if (argv[i][j] == 'w') wanted[1] = TRUE;
                else if (argv[i][j] == 'c') wanted[2] = TRUE;
                else {
                    Print("wc: invalid option -- '%c'\n", argv[i][j]);
                    g_last_exit_code = 1;
                    return;
                }
            }
        } else {
            ShellKeepFile(argv, &files, i);
        }
    }
    if (!wanted[0] && !wanted[1] && !wanted[2]) wanted[0] = wanted[1] = wanted[2] = TRUE;

    I64 total[3] = { 0, 0, 0 };
    for (I64 f = 0; (f < files || f == 0) && !g_out_failed && !g_interrupted; ++f) {
        const char *filepath = f < files && strcmp(argv[f], "-") != 0 ? argv[f] : NULL;
        I64 fd = filepath ? SysOpen((const U8*)filepath, O_RDONLY) : STDIN_FILENO;
        U8 buf[4096];
        I64 counts[3] = { 0, 0, 0 };
        Bool in_word = FALSE;
        I64 n = fd;

        while (fd >= 0 && (n = SysRead(fd, buf, sizeof(buf))) > 0) {
            counts[2] += n;
            for (I64 i = 0; i < n; ++i) {
                if (buf[i] == '\n') counts[0]++;
                if (isspace(buf[i])) {
                    in_word = FALSE;
                } else if (!in_word) {
                    in_word = TRUE;
                    counts[1]++;
                }
            }
        }
        if (filepath && fd >= 0) SysClose(fd);
        if (n < 0) {
            Print("wc: %s: %s\n", filepath ? filepath : "standard input", KErrStr(n));
            g_last_exit_code = 1;
            continue;
        }
        for (I64 i = 0; i < 3; ++i) total[i] += counts[i];
        ShellWcLine(counts, wanted, f < files ? argv[f] : NULL);
    }
    if (files > 1) ShellWcLine(total, wanted, "total");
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
    Bool bytes = FALSE;
    Bool from_start = FALSE; /* +N: from line or byte N on, instead of the last N */
    I64 files = 0;           /* ShellKeepFile */

    for (I64 i = 1; i < argc; ++i) {
        const char *val = NULL;
        if (strncmp(argv[i], "-n", 2) == 0 || strncmp(argv[i], "-c", 2) == 0) {
            bytes = argv[i][1] == 'c';
            val = argv[i][2] ? argv[i] + 2 : i + 1 < argc ? argv[++i] : "";
        } else if (argv[i][0] == '-' && isdigit((unsigned char)argv[i][1])) {
            bytes = FALSE;
            val = argv[i] + 1;
        } else {
            ShellKeepFile(argv, &files, i);
        }
        if (!val) continue;
        from_start = val[0] == '+';
        if (!ShellNumberArg("tail", from_start && isdigit((unsigned char)val[1]) ? val + 1 : val, &count, 1)) return;
        if (count < 0) count = count == INT64_MIN ? INT64_MAX : -count; /* tail -n -5 is tail -n 5 */
    }

    I64 shown = 0; /* file titles */
    for (I64 f = 0; (f < files || f == 0) && !g_out_failed && !g_interrupted; ++f) {
        I64 len = 0;
        char *text = ShellReadInput("tail", f < files ? argv[f] : NULL, &len);
        if (!text) continue;
        I64 at = 0;
        if (from_start && bytes) {
            at = Min(Max(count - 1, 0), len);
        } else if (from_start) {
            for (I64 line = 1; line < count && at < len; ++line) {
                const char *nl = (const char*)memchr(text + at, '\n', (size_t)(len - at));
                at = nl ? (I64)(nl - text) + 1 : len;
            }
        } else if (bytes) {
            at = count < len ? len - count : 0;
        } else if (count == 0) {
            at = len;
        } else {
            at = len;
            if (at > 0 && text[at - 1] == '\n') at--; /* the end of the last line, not the start of an empty one */
            for (I64 left = count; at > 0; at--) {
                if (text[at - 1] == '\n' && --left == 0) break;
            }
        }
        if (files > 1) ShellFileTitle(argv[f], &shown);
        if (at < len) ShellOut(text + at, len - at);
        Free(text);
    }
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
        I64 err = SysLStat((const U8*)argv[i], &st);
        if (err < 0) {
            Print("stat: cannot stat '%s': %s\n", argv[i], KErrStr(err));
            g_last_exit_code = 1;
            continue;
        }
        const char *type_str = "regular file";
        switch (st.st_mode & 0170000) {
            case 0040000: type_str = "directory"; break;
            case 0120000: type_str = "symbolic link"; break;
            case 0020000: type_str = "character device"; break;
            case 0010000: type_str = "fifo / pipe"; break;
        }

        ShellPrintOut("  File: %s\n", argv[i]);
        ShellPrintOut("  Size: %-10lld Blocks: %-10lld IO Block: 4096   %s\n",
              (long long)st.st_size, (long long)((st.st_size + 511) / 512), type_str);
        ShellPrintOut("Device: 1          Inode: %-10lld Links: %lld\n",
              (long long)st.st_ino, (long long)st.st_nlink);
        ShellPrintOut("Access: (%04o)  Uid: (%4lld)   Gid: (%4lld)\n",
              (unsigned int)(st.st_mode & 07777), (long long)st.st_uid, (long long)st.st_gid);
        ShellPrintOut("Modify: %lld\n", (long long)st.st_mtime);
        ShellPrintOut("Change: %lld\n", (long long)st.st_ctime);
    }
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
    char *end = NULL;
    I64 mode = strtol(argv[1], &end, 8);
    if (!isdigit((unsigned char)argv[1][0]) || *end || mode > 07777) {
        Print("chmod: invalid mode '%s' (an octal number up to 7777)\n", argv[1]);
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 2; i < argc; ++i) {
        I64 err = SysChmod((const U8*)argv[i], mode);
        if (err < 0) {
            Print("chmod: cannot change '%s': %s\n", argv[i], KErrStr(err));
            g_last_exit_code = 1;
        }
    }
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
    char *colon = strchr(argv[1], ':');
    if (colon) *colon = '\0';
    I64 ids[2] = { -1, -1 };
    const char *parts[2] = { argv[1], colon ? colon + 1 : "" };
    for (I64 i = 0; i < 2; ++i) {
        if (!parts[i][0]) continue; /* uid: and :gid leave the other one */
        if (strcmp(parts[i], "root") == 0) ids[i] = 0;
        else if (strcmp(parts[i], "terry") == 0) ids[i] = 1000;
        else if (strcmp(parts[i], "god") == 0) ids[i] = 777;
        else if (!ShellParseInt(parts[i], &ids[i]) || ids[i] < 0 || ids[i] > 0x7FFFFFFF) {
            Print("chown: invalid user or group '%s'\n", parts[i]);
            g_last_exit_code = 1;
            return;
        }
    }
    for (I64 i = 2; i < argc; ++i) {
        I64 err = SysChown((const U8*)argv[i], ids[0], ids[1]);
        if (err < 0) {
            Print("chown: cannot change '%s': %s\n", argv[i], KErrStr(err));
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: date
 */
U0 ShellCmdDate(I64 argc, char **argv) {
    const char *format = NULL;
    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-u") == 0) continue; /* the clock is UTC already */
        if (argv[i][0] != '+' || format) {
            Print("date: '%s' is not supported (usage: date [-u] [+FORMAT])\n", argv[i]);
            g_last_exit_code = 1;
            return;
        }
        format = argv[i] + 1;
    }
    time_t now = time(NULL);
    struct tm tm_info = *gmtime(&now);
    /* strftime would call the zone GMT, and count %s in the host's own time zone */
    char seconds[32];
    snprintf(seconds, sizeof(seconds), "%lld", (long long)now);
    CShellText out = { NULL, 0, 0 };
    for (const char *f = format ? format : "%a %b %d %H:%M:%S %Z %Y"; *f; ++f) {
        if (*f != '%' || !f[1]) ShellAppendN(&out, f, 1);
        else if (*++f == 's') ShellAppend(&out, seconds);
        else if (*f == 'Z') ShellAppend(&out, "UTC");
        else {
            char spec[3] = { '%', *f, '\0' };
            char piece[128];
            if (!strchr("aAbBcCdDeFgGhHIjklmMnpPrRStTuUVwWxXyYz%", *f)) {
                Print("date: %%%c is not supported\n", *f);
                g_last_exit_code = 1;
                Free(out.text);
                return;
            }
            ShellAppendN(&out, piece, (I64)strftime(piece, sizeof(piece), spec, &tm_info));
        }
    }
    ShellAppend(&out, "\n");
    ShellOut(out.text, out.len);
    Free(out.text);
}

/*
 * Built-in Command: find
 */
static U0 ShellFindRecursive(CVFSInode *dir, const char *cur_path, const char *pat) {
    CTask *t = TaskGetCurrent();
    if ((VFSAccessBits(dir, t->uid, t->gid) & 5) != 5) {
        Print("find: '%s': %s\n", cur_path, KErrStr(K_EACCES));
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 0; i < dir->num_children && !g_out_failed; ++i) {
        CVFSInode *child = VFSGetInode(dir->children[i]);
        if (!child) continue;
        char subpath[MAX_PATH_LEN + VFS_NAME_MAX];
        snprintf(subpath, sizeof(subpath), "%s%s%s", cur_path,
                 cur_path[strlen(cur_path) - 1] == '/' ? "" : "/", (const char*)child->name);
        if (!pat || ShellGlobMatch(pat, (const char*)child->name)) ShellPrintOut("%s\n", subpath);
        if (child->type == VFS_DIRECTORY && strlen(subpath) < MAX_PATH_LEN) ShellFindRecursive(child, subpath, pat);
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
        } else {
            Print("find: only find [path] [-name pattern] is supported, not '%s'\n", argv[i]);
            g_last_exit_code = 1;
            return;
        }
    }

    CKernelStat st;
    I64 err = SysStat((const U8*)start_path, &st);
    if (err < 0) {
        Print("find: '%s': %s\n", start_path, KErrStr(err));
        g_last_exit_code = 1;
        return;
    }
    CVFSInode *node = VFSGetInode(st.st_ino);
    if (!pat || ShellGlobMatch(pat, (const char*)node->name)) ShellPrintOut("%s\n", start_path);
    if (node->type == VFS_DIRECTORY) ShellFindRecursive(node, start_path, pat);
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
    I64 files = 0; /* ShellKeepFile */

    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] != '-' || !argv[i][1]) {
            ShellKeepFile(argv, &files, i);
            continue;
        }
        for (const char *o = argv[i] + 1; *o; ++o) {
            if (*o == 'r') opt_r = TRUE;
            else if (*o == 'n') opt_n = TRUE;
            else {
                Print("sort: invalid option -- '%c'\n", *o);
                g_last_exit_code = 2;
                return;
            }
        }
    }

    I64 len = 0;
    char *text = ShellReadInputs("sort", argv, files, &len);
    if (!text) return;
    I64 cap = 1, count = 0;
    for (I64 i = 0; i < len; ++i) cap += text[i] == '\n';
    char **lines = (char**)MAlloc(cap * (I64)sizeof(char*));
    for (char *line = text, *end; (end = ShellNextLine(line, text + len)) != NULL; line = end + 1) {
        *end = '\0';
        lines[count++] = line;
    }
    if (opt_n) qsort(lines, (size_t)count, sizeof(char*), opt_r ? NumCompareDesc : NumCompareAsc);
    else qsort(lines, (size_t)count, sizeof(char*), opt_r ? StrCompareDesc : StrCompareAsc);
    for (I64 i = 0; i < count && !g_out_failed; ++i) ShellPrintOut("%s\n", lines[i]);
    Free(lines);
    Free(text);
}

/*
 * Built-in Command: uniq
 */
U0 ShellCmdUniq(I64 argc, char **argv) {
    Bool opt_c = FALSE;
    Bool opt_d = FALSE;
    const char *filepath = NULL;

    for (I64 i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-c") == 0) opt_c = TRUE;
        else if (strcmp(argv[i], "-d") == 0) opt_d = TRUE;
        else if (argv[i][0] == '-' && argv[i][1]) {
            Print("uniq: invalid option '%s'\n", argv[i]);
            g_last_exit_code = 1;
            return;
        } else if (filepath) {
            ShellExtraArg("uniq", argv[i]);
            return;
        } else filepath = argv[i];
    }

    I64 len = 0;
    char *text = ShellReadInput("uniq", filepath, &len);
    if (!text) return;
    char *prev = NULL;
    I64 repeat = 0;
    for (char *line = text; !g_out_failed; ) {
        char *end = ShellNextLine(line, text + len);
        if (end) *end = '\0';
        if (end && prev && strcmp(prev, line) == 0) {
            repeat++;
        } else {
            if (prev && (!opt_d || repeat > 1)) {
                if (opt_c) ShellPrintOut("%4lld %s\n", (long long)repeat, prev);
                else ShellPrintOut("%s\n", prev);
            }
            prev = line;
            repeat = 1;
        }
        if (!end) break;
        line = end + 1;
    }
    Free(text);
}

/*
 * Built-in Command: tee
 */
U0 ShellCmdTee(I64 argc, char **argv) {
    Bool append = argc > 1 && strcmp(argv[1], "-a") == 0;
    I64 flags = O_CREAT | O_WRONLY | (append ? O_APPEND : O_TRUNC);
    I64 fds[MAX_FDS];
    I64 num_fds = 0;
    for (I64 i = append ? 2 : 1; i < argc; ++i) {
        I64 fd = SysOpen((const U8*)argv[i], flags);
        if (fd >= 0) {
            fds[num_fds++] = fd; /* SysOpen never gives more than MAX_FDS */
        } else {
            Print("tee: %s: %s\n", argv[i], KErrStr(fd));
            g_last_exit_code = 1;
        }
    }

    U8 buf[4096];
    I64 n;
    while ((n = SysRead(STDIN_FILENO, buf, sizeof(buf))) > 0) {
        for (I64 i = 0; i < num_fds; ++i) {
            I64 err = fds[i] < 0 ? 0 : SysWriteAll(fds[i], buf, n);
            if (err < 0) {
                Print("tee: %s\n", KErrStr(err));
                g_last_exit_code = 1;
                SysClose(fds[i]);
                fds[i] = -1;
            }
        }
        if (!ShellOut((const char*)buf, n)) break;
    }
    for (I64 i = 0; i < num_fds; ++i) {
        if (fds[i] >= 0) SysClose(fds[i]);
    }
}

/*
 * Built-in Command: sleep
 */
U0 ShellCmdSleep(I64 argc, char **argv) {
    char *end = NULL;
    double sec = argc > 1 ? strtod(argv[1], &end) : -1;
    if (!end || end == argv[1] || *end || !(sec >= 0)) {
        if (argc > 1) Print("sleep: invalid time interval '%s'\n", argv[1]);
        else Print("sleep: missing operand\n");
        g_last_exit_code = 1;
        return;
    }
    SysSleep(sec > 1e9 ? 1000000000000LL : (I64)(sec * 1000));
}

/*
 * Built-in Command: df
 */
/* A size in KiB: as it is, or for -h as 12K, 3.4M. */
static U0 ShellSizeText(char *out, size_t cap, I64 kib, Bool human) {
    if (!human) snprintf(out, cap, "%lld", (long long)kib);
    else if (kib < 1024) snprintf(out, cap, "%lldK", (long long)kib);
    else snprintf(out, cap, "%.1fM", (double)kib / 1024.0);
}

U0 ShellCmdDf(I64 argc, char **argv) {
    Bool human = FALSE;
    for (I64 i = 1; i < argc; ++i) { /* there is one file system, so a path changes nothing */
        if (strcmp(argv[i], "-h") == 0) human = TRUE;
        else if (argv[i][0] == '-' && strcmp(argv[i], "-k") != 0) {
            Print("df: invalid option '%s'\n", argv[i]);
            g_last_exit_code = 1;
            return;
        }
    }
    I64 used = (g_vfs_bytes + 1023) / 1024, total = VFS_MAX_BYTES / 1024;
    char sizes[3][32];
    ShellSizeText(sizes[0], sizeof(sizes[0]), total, human);
    ShellSizeText(sizes[1], sizeof(sizes[1]), used, human);
    ShellSizeText(sizes[2], sizeof(sizes[2]), total - used, human);
    ShellPrintOut("Filesystem     %9s      Used Available Use%% Mounted on\n", human ? "Size" : "1K-blocks");
    ShellPrintOut("%-14s %9s %9s %9s %3lld%% /\n", g_disk_path ? "holyfs(disk)" : "holyfs(ram)",
                  sizes[0], sizes[1], sizes[2], (long long)((used * 100 + total - 1) / total));
    ShellPrintOut("Inodes: %lld of %d used\n", (long long)g_inodes_used, MAX_INODES);
}

/*
 * Built-in Command: du
 */
/* Bytes of the files at and below an inode. */
static I64 ShellTreeSize(CVFSInode *node) {
    I64 total = node->size;
    for (I64 i = 0; i < node->num_children; ++i) total += ShellTreeSize(VFSGetInode(node->children[i]));
    return total;
}

U0 ShellCmdDu(I64 argc, char **argv) {
    Bool human = FALSE;
    I64 files = 0; /* ShellKeepFile */
    for (I64 i = 1; i < argc; ++i) {
        if (argv[i][0] != '-' || !argv[i][1]) {
            ShellKeepFile(argv, &files, i);
        } else if (argv[i][1 + strspn(argv[i] + 1, "skh")]) { /* it always prints one total for each path, as -s does */
            Print("du: invalid option '%s'\n", argv[i]);
            g_last_exit_code = 1;
            return;
        } else if (strchr(argv[i], 'h')) {
            human = TRUE;
        }
    }
    for (I64 f = 0; f < files || f == 0; ++f) {
        const char *target = f < files ? argv[f] : ".";
        CKernelStat st;
        I64 err = SysLStat((const U8*)target, &st);
        if (err < 0) {
            Print("du: cannot access '%s': %s\n", target, KErrStr(err));
            g_last_exit_code = 1;
            continue;
        }
        char size[32];
        ShellSizeText(size, sizeof(size), (ShellTreeSize(VFSGetInode(st.st_ino)) + 1023) / 1024, human);
        ShellPrintOut("%s\t%s\n", size, target);
    }
}

/*
 * Built-in Command: diff
 */
U0 ShellCmdDiff(I64 argc, char **argv) {
    if (argc != 3) {
        Print("diff: needs two files\nUsage: diff <file1> <file2>\n");
        g_last_exit_code = 2;
        return;
    }
    I64 len[2] = { 0, 0 };
    char *text[2] = { NULL, NULL };
    char **lines[2] = { NULL, NULL };
    I64 count[2] = { 0, 0 };
    for (I64 f = 0; f < 2; ++f) {
        text[f] = ShellReadInput("diff", argv[f + 1], &len[f]);
        if (!text[f]) {
            Free(text[0]);
            Free(lines[0]);
            g_last_exit_code = 2;
            return;
        }
        I64 cap = 1;
        for (I64 i = 0; i < len[f]; ++i) cap += text[f][i] == '\n';
        lines[f] = (char**)MAlloc(cap * (I64)sizeof(char*));
        for (char *line = text[f], *end; (end = ShellNextLine(line, text[f] + len[f])) != NULL; line = end + 1) {
            *end = '\0';
            lines[f][count[f]++] = line;
        }
    }
    /*
     * After a difference the files are matched up again at the nearest pair of equal lines, so one added line is
     * one change and not a change of every line after it.
     */
    Bool differ = FALSE;
    I64 a = 0, b = 0;
    while ((a < count[0] || b < count[1]) && !g_out_failed && !g_interrupted) {
        if (a < count[0] && b < count[1] && strcmp(lines[0][a], lines[1][b]) == 0) {
            a++;
            b++;
            continue;
        }
        I64 na = count[0], nb = count[1];
        I64 rest = (count[0] - a) + (count[1] - b);
        for (I64 d = 1; d < Min(rest, 2000) && na == count[0] && nb == count[1]; ++d) {
            for (I64 i = Max(0, d - (count[1] - b) + 1); i <= d && a + i < count[0]; ++i) {
                if (strcmp(lines[0][a + i], lines[1][b + d - i]) == 0) {
                    na = a + i;
                    nb = b + d - i;
                    break;
                }
            }
        }
        differ = TRUE;
        char left[48], right[48];
        I64 ca = na - a, cb = nb - b;
        snprintf(left, sizeof(left), ca > 1 ? "%lld,%lld" : "%lld", (long long)(ca ? a + 1 : a), (long long)na);
        snprintf(right, sizeof(right), cb > 1 ? "%lld,%lld" : "%lld", (long long)(cb ? b + 1 : b), (long long)nb);
        ShellPrintOut("%s%c%s\n", left, ca == 0 ? 'a' : cb == 0 ? 'd' : 'c', right);
        for (; a < na; ++a) ShellPrintOut("< %s\n", lines[0][a]);
        if (ca && cb) ShellPrintOut("---\n");
        for (; b < nb; ++b) ShellPrintOut("> %s\n", lines[1][b]);
    }
    for (I64 f = 0; f < 2; ++f) {
        Free(text[f]);
        Free(lines[f]);
    }
    if (!g_out_failed) g_last_exit_code = differ ? 1 : 0;
}

/*
 * Built-in Command: hexdump / xxd
 */
U0 ShellCmdHexdump(I64 argc, char **argv) {
    I64 len = 0;
    if (argc > 2) {
        ShellExtraArg("hexdump", argv[2]);
        return;
    }
    U8 *data = (U8*)ShellReadInput("hexdump", argc > 1 ? argv[1] : NULL, &len);
    if (!data) return;
    for (I64 at = 0; at < len && !g_out_failed; at += 16) {
        ShellPrintOut("%08llx: ", (long long)at);
        for (I64 i = 0; i < 16; ++i) {
            if (at + i < len) ShellPrintOut("%02x ", data[at + i]);
            else ShellPrintOut("   ");
            if (i == 7) ShellPrintOut(" ");
        }
        ShellPrintOut(" |");
        for (I64 i = 0; i < 16 && at + i < len; ++i) {
            ShellPrintOut("%c", (data[at + i] >= 32 && data[at + i] < 127) ? data[at + i] : '.');
        }
        ShellPrintOut("|\n");
    }
    Free(data);
}

/*
 * Built-in Command: cal
 */
static U0 ShellCalMonth(I64 month, I64 year) {
    static const char *names[] = { "January", "February", "March", "April", "May", "June", "July", "August",
                                   "September", "October", "November", "December" };
    static const I64 month_days[] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    Bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    I64 days = month_days[month - 1] + (month == 2 && leap ? 1 : 0);
    /* The days from Monday 1 January of year 1 to the 1st of this month give its weekday, 0 for Sunday */
    I64 before = year - 1;
    I64 first = 1 + before * 365 + before / 4 - before / 100 + before / 400;
    for (I64 m = 1; m < month; ++m) first += month_days[m - 1] + (m == 2 && leap ? 1 : 0);
    first %= 7;
    ShellPrintOut("     %s %lld\n", names[month - 1], (long long)year);
    ShellPrintOut("Su Mo Tu We Th Fr Sa\n");
    for (I64 i = 0; i < first; ++i) ShellPrintOut("   ");
    for (I64 day = 1; day <= days; ++day) {
        ShellPrintOut("%2lld%s", (long long)day, ((first + day) % 7 == 0 || day == days) ? "\n" : " ");
    }
}

U0 ShellCmdCal(I64 argc, char **argv) {
    time_t now = time(NULL);
    struct tm t = *gmtime(&now);
    I64 month = t.tm_mon + 1;
    I64 year = t.tm_year + 1900;
    if (argc > 3) {
        Print("usage: cal [[MONTH] YEAR]\n");
        g_last_exit_code = 1;
        return;
    }
    if (argc > 1 && !ShellNumberArg("cal", argv[argc - 1], &year, 1)) return;
    if (argc > 2 && !ShellNumberArg("cal", argv[1], &month, 1)) return;
    if (month < 1 || month > 12) {
        Print("cal: the month must be 1 to 12\n");
        g_last_exit_code = 1;
        return;
    }
    if (year < 1753 || year > 9999) { /* before, the calendar in use depended on the country */
        Print("cal: the year must be 1753 to 9999\n");
        g_last_exit_code = 1;
        return;
    }
    if (argc != 2) {
        ShellCalMonth(month, year);
        return;
    }
    for (month = 1; month <= 12 && !g_out_failed; ++month) { /* cal YEAR: every month */
        if (month > 1) ShellPrintOut("\n");
        ShellCalMonth(month, year);
    }
}

/*
 * Built-in Command: seq
 */
U0 ShellCmdSeq(I64 argc, char **argv) {
    if (argc < 2 || argc > 4) {
        Print("usage: seq [first [step]] last\n");
        g_last_exit_code = 1;
        return;
    }
    I64 first = 1, step = 1, last = 1;
    if (!ShellNumberArg("seq", argv[argc - 1], &last, 1)) return;
    if (argc > 2 && !ShellNumberArg("seq", argv[1], &first, 1)) return;
    if (argc > 3 && !ShellNumberArg("seq", argv[2], &step, 1)) return;
    if (step == 0) {
        Print("seq: the step must not be 0\n");
        g_last_exit_code = 1;
        return;
    }
    I64 i = first;
    while (step > 0 ? i <= last : i >= last) {
        ShellPrintOut("%lld\n", (long long)i);
        if (g_out_failed || __builtin_add_overflow(i, step, &i)) break;
    }
}

/*
 * Built-in Command: ln
 */
U0 ShellCmdLn(I64 argc, char **argv) {
    if (argc != 4 || strcmp(argv[1], "-s") != 0) {
        Print("Usage: ln -s <target> <linkname> (hard links are not supported)\n");
        g_last_exit_code = 1;
        return;
    }
    char path[MAX_PATH_LEN];
    I64 err = ShellTargetPath(argv[2], argv[3], path);
    if (err == 0) err = SysSymlink((const U8*)argv[2], (const U8*)path);
    if (err < 0) {
        Print("ln: failed to create symbolic link '%s': %s\n", argv[3], KErrStr(err));
        g_last_exit_code = 1;
    }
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
        Print("readlink: %s: %s\n", argv[1], KErrStr(len));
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
            if (!ShellGetEnv(argv[i])) ShellSetEnv(argv[i], ""); /* every variable is exported already */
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
    /* env [NAME=VALUE...] [COMMAND...]: the variables hold for the command, or for the list when there is none */
    I64 n = 0;
    while (n + 1 < argc && ShellIsAssignment(argv[n + 1])) n++;
    if (n + 1 < argc && argv[n + 1][0] == '-') {
        Print("env: invalid option '%s'\n", argv[n + 1]);
        g_last_exit_code = 1;
        return;
    }
    char **saved = (char**)MAlloc((n + 1) * (I64)sizeof(char*));
    for (I64 i = 0; i < n; ++i) {
        char *word = argv[i + 1];
        char *eq = strchr(word, '=');
        *eq = '\0';
        const char *old = ShellGetEnv(word);
        saved[i] = old ? HolyCStrDup(old) : NULL;
        ShellSetEnv(word, eq + 1);
        *eq = '=';
    }
    if (n + 1 < argc) {
        I64 res = ShellExecuteCommand(argc - n - 1, argv + n + 1);
        g_last_exit_code = SHELL_IS_JUMP(res) ? 0 : res;
    } else {
        for (I64 i = 0; i < g_env_count; ++i) ShellPrintOut("%s=%s\n", g_env_vars[i].key, g_env_vars[i].val);
        g_last_exit_code = 0;
    }
    for (I64 i = n - 1; i >= 0; --i) { /* backwards, so that a name given twice gets its first old value */
        char *word = argv[i + 1];
        char *eq = strchr(word, '=');
        *eq = '\0';
        if (saved[i]) ShellSetEnv(word, saved[i]);
        else ShellUnsetEnv(word);
        *eq = '=';
        Free(saved[i]);
    }
    Free(saved);
}

/* Forward declarations */
I64 ShellRunLogicalLine(char *line);
I64 ShellExecutePipeline(char *cmdline);

/*
 * Built-in Command: read (a line of standard input into variables; the last one takes the rest)
 */
U0 ShellCmdRead(I64 argc, char **argv) {
    I64 first = argc > 1 && strcmp(argv[1], "-r") == 0 ? 2 : 1;
    CShellText line = { NULL, 0, 0 };
    ShellAppend(&line, "");
    U8 c = 0;
    I64 n;
    while ((n = SysRead(STDIN_FILENO, &c, 1)) == 1 && c != '\n') ShellAppendN(&line, (const char*)&c, 1);
    char *p = line.text;
    for (I64 i = first; i < argc || i == first; ++i) {
        while (isspace((unsigned char)*p)) p++;
        char *end = p;
        if (i + 1 < argc) while (*end && !isspace((unsigned char)*end)) end++;
        else {
            end += strlen(end);
            while (end > p && isspace((unsigned char)end[-1])) end--;
        }
        char *rest = *end ? end + 1 : end;
        *end = '\0';
        ShellSetEnv(i < argc ? argv[i] : "REPLY", p);
        p = rest;
    }
    Free(line.text);
    if (n != 1) g_last_exit_code = 1; /* the end of the input */
}

/*
 * Built-in Command: source / .
 */
U0 ShellCmdSource(I64 argc, char **argv) {
    if (argc < 2) {
        Print("source: filename argument required\n");
        g_last_exit_code = 1;
        return;
    }
    I64 len = 0;
    char *text = ShellReadInput("source", argv[1], &len);
    if (!text) return;
    static I64 depth = 0;
    if (depth >= MAX_FUNC_DEPTH) {
        Print("source: %s: nested more than %d deep\n", argv[1], MAX_FUNC_DEPTH);
        g_last_exit_code = 1;
    } else {
        depth++;
        g_last_exit_code = ShellRunScriptText(text, argv[1]);
        depth--;
    }
    Free(text);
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
    g_last_exit_code = HolyCRunScript((const U8*)argv[1]);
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
            if (!ShellNumberArg("top", argv[++i], &max_iter, 1)) return;
        } else if (argv[i][0] != '-') {
            if (!ShellNumberArg("top", argv[i], &max_iter, 1)) return;
        }
    }
    if (max_iter <= 0) max_iter = 1;

    Print("\033[?25l"); /* Hide cursor */
    for (I64 iter = 0; iter < max_iter; ++iter) {
        I64 tasks = 0;
        for (I64 i = 0; i < MAX_TASKS; ++i) tasks += g_tasks[i].state != TASK_UNUSED;
        if (ShellStdoutIsTty()) TermClearScreen();
        ShellPrintOut("\033[93m================= HolyC Unix Process Monitor (top) =================\033[0m\n");
        ShellPrintOut("Uptime: %llds | Tasks: %lld | Mode: Ring0 Flat (simulated)\n\n",
              (long long)KernelGetUptimeSec(), (long long)tasks);
        U8 buf[8192];
        TaskFormatProcTasks(buf, sizeof(buf));
        ShellPrintOut("%s\n", buf);
        if (iter + 1 < max_iter) {
            ShellPrintOut("\033[90m(Auto-refreshing... Press Ctrl+C or wait to exit)\033[0m\n");
            SysSleep(500);
        }
        if (g_interrupted) break;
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
        char *eq = strchr(argv[i], '='); /* the shell has removed the quotes */
        if (eq) {
            *eq = '\0';
            if (!ShellSetAlias(argv[i], eq + 1)) {
                Print("alias: %s: not set: no name, too long, or more than %d aliases\n", argv[i], MAX_ALIASES);
                g_last_exit_code = 1;
            }
        } else {
            const char *val = ShellGetAlias(argv[i]);
            if (val) ShellPrintOut("alias %s='%s'\n", argv[i], val);
            else {
                Print("alias: %s: not found\n", argv[i]);
                g_last_exit_code = 1;
            }
        }
    }
}

U0 ShellCmdUnalias(I64 argc, char **argv) {
    if (argc < 2) {
        ShellPrintOut("Usage: unalias <name>\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = 1; i < argc; ++i) {
        if (!ShellRemoveAlias(argv[i])) {
            Print("unalias: %s: not found\n", argv[i]);
            g_last_exit_code = 1;
        }
    }
}

/*
 * Built-in Command: history
 */
U0 ShellCmdHistory(I64 argc, char **argv) {
    I64 count = TermGetHistoryCount();
    I64 shown = count; /* history N: the last N */
    if (argc > 2) {
        ShellExtraArg("history", argv[2]);
        return;
    }
    if (argc > 1 && !ShellNumberArg("history", argv[1], &shown, 1)) return;
    if (shown < 0) {
        Print("history: the number of entries must not be negative\n");
        g_last_exit_code = 1;
        return;
    }
    for (I64 i = shown < count ? count - shown : 0; i < count; ++i) {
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
    char buf[4096];
    JobFormatList(buf, sizeof(buf));
    if (buf[0]) ShellPrintOut("%s", buf);
    else ShellPrintOut("No active background jobs.\n");
    JobForgetDone();
}

U0 ShellCmdFg(I64 argc, char **argv) {
    CJob *j = ShellFindJob("fg", argc, argv);
    if (!j) return;
    ShellPrintOut("%s\n", j->comm);
    I64 status = 0;
    I64 err = TaskWaitPid(j->pid, &status);
    JobRemove(j->job_id);
    g_last_exit_code = err < 0 ? 1 : (status & 0xFF);
}

U0 ShellCmdBg(I64 argc, char **argv) {
    CJob *j = ShellFindJob("bg", argc, argv);
    if (!j) return;
    if (j->status == JOB_DONE) {
        Print("bg: job %lld has already finished\n", (long long)j->job_id);
        g_last_exit_code = 1;
        return;
    }
    TaskKill(j->pid, K_SIGCONT);
    j->status = JOB_RUNNING;
    ShellPrintOut("[%lld]+ %s &\n", (long long)j->job_id, j->comm);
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
    if (argc == 3 && strcmp(argv[1], "-w") == 0 && strchr(argv[2], '=')) {
        char *eq = strchr(argv[2], '=');
        *eq = '\0';
        const char *key = argv[2], *val = eq + 1;
        char *dst = NULL;
        size_t cap = 0;
        if (strcmp(key, "kernel.osname") == 0) { dst = g_sysctl_osname; cap = sizeof(g_sysctl_osname); }
        else if (strcmp(key, "kernel.version") == 0) { dst = g_sysctl_version; cap = sizeof(g_sysctl_version); }
        else if (strcmp(key, "kernel.hostname") != 0) {
            Print("sysctl: unknown or read-only key '%s'\n", key);
            g_last_exit_code = 1;
            return;
        }
        if (!ShellNeedRoot("sysctl")) return;
        if (!dst) {
            if (!ShellSetHostname("sysctl", val)) return;
        } else if (strlen(val) >= cap) {
            Print("sysctl: %s: longer than %zu characters\n", key, cap - 1);
            g_last_exit_code = 1;
            return;
        } else {
            strcpy(dst, val);
        }
        ShellPrintOut("%s = %s\n", key, val);
        return;
    }
    Print("Usage: sysctl [-a | -w key=value]\n");
    g_last_exit_code = 1;
}

/*
 * Built-in Command: tar
 */
U0 ShellCmdTar(I64 argc, char **argv) {
    const char *mode = argc > 1 ? argv[1] : "";
    if (*mode == '-') mode++;
    if (strcmp(mode, "cf") == 0 && argc >= 4) {
        I64 err = TarCreate(argv[2], (const char**)(argv + 3), argc - 3);
        if (err == 0) {
            ShellPrintOut("Created tar archive '%s' from '%s'%s\n", argv[2], argv[3], argc > 4 ? " and others" : "");
        } else {
            Print("tar: failed to create archive '%s': %s\n", argv[2], KErrStr(err));
            g_last_exit_code = 1;
        }
    } else if (strcmp(mode, "tf") == 0 && argc == 3) {
        char buf[MAX_PATH_LEN + 256];
        if (TarListFd(argv[2], STDOUT_FILENO, buf, sizeof(buf)) < 0) {
            Print("%star: cannot read archive '%s'\n", buf, argv[2]);
            g_last_exit_code = 1;
        }
    } else if (strcmp(mode, "xf") == 0 && (argc == 3 || argc == 4)) {
        const char *dest = (argc > 3) ? argv[3] : "/tmp";
        I64 tar_rc = TarExtract(argv[2], dest);
        if (tar_rc < 0) {
            Print("tar: failed to extract '%s': not a whole tar archive\n", argv[2]);
            g_last_exit_code = 1;
            return;
        }
        if (tar_rc > 0) {
            Print("tar: skipped %lld member(s): '..' or a link in the name, a type that is not supported, or no permission or space\n",
                  (long long)tar_rc);
            g_last_exit_code = 2;
        }
        ShellPrintOut("Extracted tar archive '%s' to '%s'\n", argv[2], dest);
    } else {
        Print("Usage: tar -cf <tarfile> <path...> | tar -tf <tarfile> | tar -xf <tarfile> [directory]\n");
        g_last_exit_code = 1;
    }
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
        if (!ShellNumberArg("ping", argv[2], &count, 1)) return;
        if (count < 1 || count > 20) {
            Print("ping: the count must be from 1 to 20\n");
            g_last_exit_code = 1;
            return;
        }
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
        I64 sec = 0;
        if (!ShellNumberArg("crontab", argv[2], &sec, 1)) return;
        const char *cmd = (argc > 3) ? argv[3] : "uptime";
        if (CronAdd(sec, cmd) >= 0) {
            ShellPrintOut("Added scheduled job every %llds: %s\n", (long long)sec, cmd);
            g_last_exit_code = 0;
        } else {
            Print("crontab: not added: the interval must be positive, the command shorter than 128 characters, at most %d jobs\n", MAX_CRON_JOBS);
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
    ShellPrintOut("Daemon Status : ACTIVE (In-Kernel Scheduler), due jobs run before each prompt\n");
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
    I64 len = 0;
    char *raw = ShellReadInput(argv[0], file, &len);
    if (!raw) return;
    I64 cap = len * 8 + 4096; /* a tag is never shorter than an eighth of the escape codes it becomes */
    char *rendered = (char*)MAlloc(cap);
    rendered[0] = '\0';
    if (json_mode) DolDocAnalyzeJson(raw, rendered, cap);
    else if (strip_mode) DolDocStrip(raw, rendered, cap);
    else DolDocRender(raw, rendered, cap);
    ShellPrintOut(json_mode ? "%s" : "%s\n", rendered);
    Free(rendered);
    Free(raw);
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
        I64 size = RedSeaFileSize(img_path, pos_args[1]);
        char *buf = size < 0 ? NULL : (char*)MAlloc(size + 1);
        I64 n = size < 0 ? size : RedSeaCat(img_path, pos_args[1], buf, size + 1);
        if (n >= 0) {
            ShellOut(buf, n);
        } else {
            Print("redsea cat: cannot read '%s' from '%s': %s\n", pos_args[1], img_path, KErrStr(n));
            g_last_exit_code = 1;
        }
        Free(buf);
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
        I64 fn = 0;
        U8 *fbuf = (U8*)ShellReadInput("redsea put", vfs_src, &fn);
        if (!fbuf) return;
        I64 clus = RedSeaPut(img_path, rs_name, fbuf, fn);
        Free(fbuf);
        if (clus >= 3) {
            ShellPrintOut("redsea put: wrote '%s' (%lld bytes) to cluster %lld in '%s'\n",
                          rs_name, (long long)fn, (long long)clus, img_path);
            g_last_exit_code = 0;
        } else {
            Print("redsea put: failed to write '%s' to '%s': %s\n", rs_name, img_path, KErrStr(clus));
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
            Print("redsea extract: failed to extract '%s' from '%s': %s\n",
                  pos_args[1], img_path, KErrStr(res));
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
    Print("redsea: unknown command '%s'\n", subcmd);
    g_last_exit_code = 1;
}

/*
 * Built-in Command: memdump, peek, poke, disasm
 */
/*
 * The memory these commands show is a simulated 1 MiB of RAM, not the memory of the kernel or the host: its bytes
 * start out as a fixed pattern and keep what poke writes until the session ends.
 */
#define SIM_RAM_SIZE 0x100000
static U8 *g_sim_ram = NULL;

static Bool ShellSimAddr(const char *cmd, const char *text, U64 *addr) {
    char *end = NULL;
    errno = 0;
    if (text) *addr = strtoull(text, &end, 16);
    if (text && (!isxdigit((unsigned char)text[0]) || *end || errno == ERANGE)) {
        Print("%s: '%s' is not a hexadecimal address\n", cmd, text);
        g_last_exit_code = 1;
        return FALSE;
    }
    if (*addr >= SIM_RAM_SIZE) {
        Print("%s: 0x%llX is outside the simulated memory (0 to 0x%X)\n", cmd, (unsigned long long)*addr, SIM_RAM_SIZE - 1);
        g_last_exit_code = 1;
        return FALSE;
    }
    if (!g_sim_ram) {
        g_sim_ram = (U8*)MAlloc(SIM_RAM_SIZE);
        for (U64 a = 0; a < SIM_RAM_SIZE; ++a) g_sim_ram[a] = (U8)((a * 37) ^ (a >> 8) ^ 0x5A);
    }
    return TRUE;
}

U0 ShellCmdMemDump(I64 argc, char **argv) {
    U64 addr = 0x1000;
    I64 len = 64;
    if (!ShellSimAddr(argv[0], argc > 1 ? argv[1] : NULL, &addr)) return;
    if (argc > 2) {
        if (!ShellNumberArg(argv[0], argv[2], &len, 1)) return;
        len = Clamp(len, 1, 65536);
    }
    len = Min(len, SIM_RAM_SIZE - (I64)addr);

    ShellPrintOut("\033[93mADDRESS            00 01 02 03 04 05 06 07  08 09 0A 0B 0C 0D 0E 0F  ASCII\033[0m\n");
    ShellPrintOut("----------------------------------------------------------------------\n");
    for (I64 offset = 0; offset < len && !g_out_failed; offset += 16) {
        ShellPrintOut("\033[96m0x%016llX\033[0m ", (unsigned long long)(addr + (U64)offset));
        char ascii_str[17] = "                ";
        for (I64 b = 0; b < 16; ++b) {
            if (offset + b < len) {
                U8 val = g_sim_ram[addr + (U64)(offset + b)];
                ShellPrintOut("%02X ", val);
                ascii_str[b] = (val >= 32 && val <= 126) ? (char)val : '.';
            } else {
                ShellPrintOut("   ");
            }
            if (b == 7) ShellPrintOut(" ");
        }
        ShellPrintOut(" |%s|\n", ascii_str);
    }
}

U0 ShellCmdPoke(I64 argc, char **argv) {
    if (argc != 3) {
        Print("Usage: poke <hex_addr> <hex_byte>\n");
        g_last_exit_code = 1;
        return;
    }
    U64 addr = 0;
    if (!ShellSimAddr("poke", argv[1], &addr)) return;
    char *end = NULL;
    U64 val = strtoull(argv[2], &end, 16);
    if (!isxdigit((unsigned char)argv[2][0]) || *end || val > 0xFF) {
        Print("poke: '%s' is not a hexadecimal byte\n", argv[2]);
        g_last_exit_code = 1;
        return;
    }
    g_sim_ram[addr] = (U8)val;
    ShellPrintOut("Poked [0x%016llX] = 0x%02X (simulated memory)\n", (unsigned long long)addr, (unsigned int)val);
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
        boff += BufPrint(bytes_str, boff, bmax, "%s%02X", (i > 0) ? " " : "", (unsigned int)code[i]);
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
        static const char *packages[] = { "bible", "doldoc-demos", "castle", "flight", "matrix", "hymns", NULL };
        Bool known = FALSE;
        for (I64 i = 0; packages[i]; ++i) known = known || strcmp(pkg, packages[i]) == 0;
        if (!known) {
            Print("hpm: there is no package '%s' (see hpm list)\n", pkg);
            g_last_exit_code = 1;
            return;
        }
        /* There is no network and no repository: a package is a small demo script made here */
        char pkg_path[MAX_PATH_LEN];
        snprintf(pkg_path, sizeof(pkg_path), "/home/terry/%s.HC", pkg);
        char script_body[512];
        I64 len = snprintf(script_body, sizeof(script_body),
                           "// %s - Installed via HPM\n\"Running %s (God's Glory)...\\n\";\nGod;\n", pkg, pkg);
        I64 fd = SysOpen((const U8*)pkg_path, O_CREAT | O_WRONLY | O_TRUNC);
        I64 err = fd < 0 ? fd : SysWriteAll(fd, (const U8*)script_body, len);
        if (fd >= 0) SysClose(fd);
        if (err < 0) {
            Print("hpm: cannot write %s: %s\n", pkg_path, KErrStr(err));
            g_last_exit_code = 1;
            return;
        }
        ShellPrintOut("\033[92mSuccessfully installed %s to %s!\033[0m\n", pkg, pkg_path);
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
    Print("hpm: unknown command '%s'\nUsage: hpm [list | install <pkg> | search <query>]\n", argv[1]);
    g_last_exit_code = 1;
}

/*
 * Built-in Command: help
 */
U0 ShellCmdHelp(I64 argc, char **argv) {
    (U0)argc; (U0)argv;
    ShellPrintOut("\033[93m======================= HolyC Unix Shell (holysh) =======================\033[0m\n");
    ShellPrintOut("Built-in Unix Commands:\n");
    ShellPrintOut("  \033[92mls [-l, -a] [dir]\033[0m   List directory contents with color\n");
    ShellPrintOut("  \033[92mcd [dir]\033[0m            Change current working directory\n");
    ShellPrintOut("  \033[92mpwd\033[0m                 Print current working directory\n");
    ShellPrintOut("  \033[92mcat [file...]\033[0m       Concatenate and display files or devices\n");
    ShellPrintOut("  \033[92mecho [args...]\033[0m      Display text, expand $USER, $HOME, $VAR\n");
    ShellPrintOut("  \033[92mmkdir [-p] / rmdir\033[0m  Create directories / remove empty ones\n");
    ShellPrintOut("  \033[92mtouch [file]\033[0m        Create empty files or update timestamps\n");
    ShellPrintOut("  \033[92mrm [-r] [-f] [file]\033[0m Remove files and directories\n");
    ShellPrintOut("  \033[92mcp [-r] <src> <dst>\033[0m Copy files and directories\n");
    ShellPrintOut("  \033[92mmv <src> <dst>\033[0m      Move / rename files\n");
    ShellPrintOut("  \033[92mps\033[0m                  Report snapshot of current processes\n");
    ShellPrintOut("  \033[92mkill <pid>\033[0m          Send termination signal to process\n");
    ShellPrintOut("  \033[92mtop\033[0m                 Live process and resource monitor\n");
    ShellPrintOut("  \033[92mgrep [-ivcnqEF] <p> [f]\033[0m Search pattern in file or stream\n");
    ShellPrintOut("  \033[92mhead [-n N] [file]\033[0m  Output the first lines of files\n");
    ShellPrintOut("  \033[92mtail [-n N] [file]\033[0m  Output the last lines of files\n");
    ShellPrintOut("  \033[92mwc [file]\033[0m           Count lines, words, and bytes\n");
    ShellPrintOut("  \033[92mstat <file>\033[0m         Display detailed inode status\n");
    ShellPrintOut("  \033[92mchmod <octal> <f>\033[0m   Change file permission bits\n");
    ShellPrintOut("  \033[92mchown <uid:gid> <f>\033[0m Change file owner and group\n");
    ShellPrintOut("  \033[92mdate [+FORMAT]\033[0m      Display current system date and time\n");
    ShellPrintOut("  \033[92mfind [dir] [-name]\033[0m  Search for files in a directory hierarchy\n");
    ShellPrintOut("  \033[92msort [-n, -r] [f]\033[0m   Sort lines of text files\n");
    ShellPrintOut("  \033[92muniq [-c] [file]\033[0m    Report or omit repeated lines\n");
    ShellPrintOut("  \033[92mtee [-a] [file...]\033[0m  Read from stdin and write to stdout & files\n");
    ShellPrintOut("  \033[92msleep <seconds>\033[0m     Delay for a specified amount of time\n");
    ShellPrintOut("  \033[92mdf / du\033[0m             Report filesystem disk space usage\n");
    ShellPrintOut("  \033[92mdiff <f1> <f2>\033[0m      Compare two files line by line\n");
    ShellPrintOut("  \033[92mhexdump / xxd\033[0m       ASCII / Hexadecimal dump\n");
    ShellPrintOut("  \033[92mcal [[M] Y] / seq\033[0m   Display calendar / print number sequence\n");
    ShellPrintOut("  \033[92mln [-s] <tgt> <lnk>\033[0m Create symbolic link\n");
    ShellPrintOut("  \033[92mreadlink <link>\033[0m     Print value of a symbolic link\n");
    ShellPrintOut("  \033[92mexport [K=V] / env\033[0m  Set or print environment variables\n");
    ShellPrintOut("  \033[92mK=V / unset K\033[0m       Set or remove a shell variable\n");
    ShellPrintOut("  \033[92mread [-r] [name...]\033[0m Read a line of input into variables\n");
    ShellPrintOut("  \033[92msource <script.sh>\033[0m  Execute shell commands from a script\n");
    ShellPrintOut("  \033[92mrun <script.HC>\033[0m     Execute a HolyC script with the in-kernel interpreter\n");
    ShellPrintOut("  \033[92mbeep [freq] [ms]\033[0m    Simulate PC Speaker terminal audio\n");
    ShellPrintOut("  \033[92mgodsong\033[0m             TempleOS Divine melody and lyric generator\n");
    ShellPrintOut("  \033[92mdonut\033[0m               Render TempleOS 3D wireframe ASCII cube\n");
    ShellPrintOut("  \033[92malias [K=V] / unalias\033[0m Shell aliases subsystem (e.g. alias ll='ls -l')\n");
    ShellPrintOut("  \033[92mhistory / !n / !!\033[0m   Command history listing & event recall\n");
    ShellPrintOut("  \033[92mjobs / fg / bg\033[0m      Background job control (a job runs to its end at once)\n");
    ShellPrintOut("  \033[92msysctl [-a | -w]\033[0m    Kernel runtime parameter tunables (/proc/sys/*)\n");
    ShellPrintOut("  \033[92mtar [-c, -t, -x]\033[0m    POSIX USTAR archive packaging & extraction\n");
    ShellPrintOut("  \033[92mping / netstat\033[0m      Simulated network diagnostics\n");
    ShellPrintOut("  \033[92mcrontab / cron\033[0m      Commands repeated at the prompt, between two others\n");
    ShellPrintOut("  \033[92mdoldoc / holyless\033[0m   Render TempleOS DolDoc ($FG$, $TR$, $LK$, $BK$)\n");
    ShellPrintOut("  \033[92mbible / godpassage\033[0m  King James Bible search & Divine random oracle\n");
    ShellPrintOut("  \033[92mgoddoodle\033[0m           TempleOS 16-color VGA ASCII graphic canvas\n");
    ShellPrintOut("  \033[92mredsea [inspect,ls]\033[0m 64-bit flat cluster RedSea filesystem inspector\n");
    ShellPrintOut("  \033[92mmemdump / peek/poke\033[0m Inspect and edit 1 MiB of simulated memory\n");
    ShellPrintOut("  \033[92mdisasm / u [addr]\033[0m   x86-64 disassembler (--hex) and a sample listing\n");
    ShellPrintOut("  \033[92mhpm [list,install]\033[0m  Holy Package Manager (Terry Davis repository)\n");
    ShellPrintOut("  \033[92mcastle [-m]\033[0m         TempleOS Castle Frankenstein 3D raycaster\n");
    ShellPrintOut("  \033[92mafteregypt\033[0m          Moses at Mount Sinai, Burning Bush & Manna\n");
    ShellPrintOut("  \033[92mflappy\033[0m              Terminal ASCII physics obstacle game\n");
    ShellPrintOut("  \033[92mwintile / split\033[0m     TempleOS dual split-pane window manager\n");
    ShellPrintOut("  \033[92mman / apropos / whatis\033[0m POSIX online manual pages & syscall docs\n");
    ShellPrintOut("  \033[92mcurl / fetch [URL]\033[0m  Simulated HTTP client (nothing leaves the machine)\n");
    ShellPrintOut("  \033[92msu / sudo / id\033[0m      Switch users (there are no passwords)\n");
    ShellPrintOut("  \033[92mstty [-a, size]\033[0m     Terminal size and keys\n");
    ShellPrintOut("  \033[92mtest / [ ... ]\033[0m      POSIX conditional expression evaluation\n");
    ShellPrintOut("  \033[92mflight\033[0m              TempleOS 3D wireframe terrain & cockpit flight simulator\n");
    ShellPrintOut("  \033[92mmatrix\033[0m              TempleOS green digital code rain visualizer\n");
    ShellPrintOut("  \033[92mlinecnt\033[0m             TempleOS 100,000 LOC divine limit compliance checker\n");
    ShellPrintOut("  \033[92mhcbench\033[0m             HolyC interpreter throughput & system benchmark\n");
    ShellPrintOut("  \033[92mgodword [N]\033[0m         Direct random divine vocabulary word generator\n");
    ShellPrintOut("  \033[92mwhich / type <cmd>\033[0m  Locate command path or show command type\n");
    ShellPrintOut("  \033[92mhostname [name]\033[0m     Display or update system hostname\n");
    ShellPrintOut("  \033[92msync\033[0m                Write the file system to the --disk image\n");
    ShellPrintOut("  \033[92mwho / w\033[0m             Show active terminal user sessions & uptime\n");
    ShellPrintOut("  \033[92mnl [file]\033[0m           Number lines of files or stdin stream\n");
    ShellPrintOut("  \033[92mxxd [-p] [file]\033[0m     Canonical hex dump and ASCII display\n");
    ShellPrintOut("  \033[92mtime <cmd>\033[0m          Measure command real, user, and sys execution time\n");
    ShellPrintOut("  \033[92mclear\033[0m               Clear terminal screen (also Ctrl+L)\n");
    ShellPrintOut("  \033[92muname [-a]\033[0m          Print operating system name & hardware info\n");
    ShellPrintOut("  \033[92muptime / whoami\033[0m     Show uptime / print effective user\n");
    ShellPrintOut("  \033[92mdmesg\033[0m               Print kernel message buffer & boot logs\n");
    ShellPrintOut("  \033[92med <file>\033[0m           Built-in terminal text editor (ed/nano style)\n");
    ShellPrintOut("  \033[92mgod [n]\033[0m             Consult Terry Davis's TempleOS Divine Oracle\n");
    ShellPrintOut("  \033[92mholyc [file.HC]\033[0m     Run HolyC scripts or enter interactive HolyC REPL\n");
    ShellPrintOut("  \033[92mtheme\033[0m               Toggle TempleOS 16-Color VGA Blue / Dark Unix theme\n");
    ShellPrintOut("  \033[92mexit / reboot\033[0m       Shut down or reboot the operating system\n");
    ShellPrintOut("Features: Pipelines (\033[96mcmd1 | cmd2\033[0m), Redirections (\033[96m< in\033[0m, \033[96m> out\033[0m, \033[96m>> out\033[0m), Logical (\033[96m&&\033[0m, \033[96m||\033[0m), Background (\033[96m&\033[0m)\n");
    ShellPrintOut("\033[93m=========================================================================\033[0m\n");
    g_last_exit_code = 0;
}

/*
 * Dispatch a single command with argv
 */
I64 ShellExecuteCommand(I64 argc, char **argv) {
    if (argc == 0) return 0;
    const char *cmd = argv[0];

    if (cmd[0] == '\001') {
        I64 block = atoll(cmd + 1);
        if (block < 0 || block >= g_block_count) return 0;
        char *text = HolyCStrDup(g_blocks[block]); /* running it cuts it up */
        I64 res = ShellRunBody(text);
        Free(text);
        return res;
    }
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
    g_out_failed = FALSE;

    if (strcmp(cmd, "ls") == 0)          ShellCmdLs(argc, argv);
    else if (strcmp(cmd, "cat") == 0)    ShellCmdCat(argc, argv);
    else if (strcmp(cmd, "echo") == 0)   ShellCmdEcho(argc, argv);
    else if (strcmp(cmd, "cd") == 0)     ShellCmdCd(argc, argv);
    else if (strcmp(cmd, "pwd") == 0)    ShellCmdPwd(argc, argv);
    else if (strcmp(cmd, "mkdir") == 0)  ShellCmdMkdir(argc, argv);
    else if (strcmp(cmd, "rmdir") == 0)  ShellCmdRmdir(argc, argv);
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
    else if (strcmp(cmd, "hexdump") == 0) ShellCmdHexdump(argc, argv);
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
    else if (strcmp(cmd, "read") == 0)   ShellCmdRead(argc, argv);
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
        else {
            Print("Usage: ed <filename>\n");
            g_last_exit_code = 1;
        }
    } else if (strcmp(cmd, "holyc") == 0) {
        if (argc > 2 && (strcmp(argv[1], "-e") == 0 || strcmp(argv[1], "--eval") == 0)) {
            g_last_exit_code = HolyCEvalString(argv[2]);
        } else if (argc > 1) {
            g_last_exit_code = HolyCRunScript((const U8*)argv[1]);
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
        CKernelStat st;
        if (SysStat((const U8*)cmd, &st) == 0) {
            if ((st.st_mode & 0170000) != 0100000) {
                Print("holysh: %s: is not a script\n", cmd);
                g_last_exit_code = 126;
                return 126;
            }
            size_t n = strlen(cmd);
            if (n > 3 && strcmp(cmd + n - 3, ".sh") == 0) {
                char *src_argv[] = { (char*)"source", (char*)cmd, NULL };
                ShellCmdSource(2, src_argv);
            } else {
                g_last_exit_code = HolyCRunScript((const U8*)cmd);
            }
        } else {
            Print("holysh: command not found: %s (type 'help' for commands)\n", cmd);
            g_last_exit_code = 127;
            return 127;
        }
    }
    if (g_out_failed && g_last_exit_code == 0) g_last_exit_code = 1;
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

/* A heap copy of n characters. */
static char *ShellSlice(const char *from, I64 n) {
    char *out = (char*)MAlloc(n + 1);
    MemCpy(out, from, n);
    out[n] = '\0';
    return out;
}

/*
 * Runs `cmd` with its standard output going into a pipe and appends what it wrote, without the newlines at the
 * end, to `b`. The command sees and may change the shell's variables (there is no separate process to fork).
 */
static U0 ShellCaptureOutput(const char *cmd, CShellText *b) {
    if (g_subst_depth >= MAX_SUBST_DEPTH) {
        Print("holysh: command substitution nested too deeply\n");
        g_expand_failed = TRUE;
        return;
    }
    CTask *t = TaskGetCurrent();
    I64 fds[2];
    if (SysPipe(fds) < 0) {
        Print("holysh: command substitution: cannot create pipe\n");
        g_expand_failed = TRUE;
        return;
    }
    char *script = HolyCStrDup(cmd);
    I64 saved_stdout = t->fd_table[STDOUT_FILENO];
    t->fd_table[STDOUT_FILENO] = t->fd_table[fds[1]];
    g_subst_depth++;
    g_subst_count++;
    /* A substitution written over several lines (one holding a here-document, say) runs like a script */
    if (strchr(cmd, '\n')) ShellRunScriptText(script, "$(...)");
    else ShellExecuteCommandLine(script);
    Free(script);
    g_subst_depth--;
    t->fd_table[STDOUT_FILENO] = saved_stdout;
    SysClose(fds[1]);

    I64 n = 0;
    char *text = (char*)SysReadAll(fds[0], &n);
    SysClose(fds[0]);
    if (!text) {
        g_expand_failed = TRUE;
        return;
    }
    n = (I64)strlen(text); /* a NUL byte cannot be part of a word */
    while (n > 0 && (text[n - 1] == '\n' || text[n - 1] == '\r')) n--;
    ShellAppendN(b, text, n);
    Free(text);
}

/* The } that closes a ${ whose text starts at `s`, skipping nested ${...}; or NULL. */
static const char *ShellMatchBrace(const char *s) {
    I64 depth = 1;
    for (; *s; ++s) {
        if (*s == '\\' && s[1]) ++s;
        else if (*s == '$' && s[1] == '{') { depth++; ++s; }
        else if (*s == '}' && --depth == 0) return s;
    }
    return NULL;
}

/*
 * Expands the $-construct or `command` at *pp, appends the result to b and advances *pp past it.
 * Handles $NAME, $?, $0-$9, ${NAME}, ${NAME:-word}, ${#NAME}, $((expression)), $(command) and `command`.
 * Returns FALSE, consuming nothing, when *pp does not start one (a lone '$', or an unclosed construct).
 */
static Bool ShellExpandAt(const char **pp, CShellText *b) {
    const char *p = *pp;
    if (*p == '`') {
        const char *close = strchr(p + 1, '`');
        if (!close) return FALSE;
        char *cmd = ShellSlice(p + 1, close - (p + 1));
        ShellCaptureOutput(cmd, b);
        Free(cmd);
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
            /* $(( expression )): $VAR, ${...} and $(command) inside it expand first, as in other shells */
            char *expr = ShellSlice(inner + 1, n - 2);
            char *expanded = ShellExpandString(expr);
            I64 v = 0;
            char err[64];
            if (!g_expand_failed && ShellArith(expanded, &v, err, sizeof(err))) {
                char num[32];
                snprintf(num, sizeof(num), "%lld", (long long)v);
                ShellAppend(b, num);
            } else if (!g_expand_failed) {
                Print("holysh: $((%s)): %s\n", expr, err);
                g_expand_failed = TRUE;
            }
            Free(expanded);
            Free(expr);
        } else {
            char *cmd = ShellSlice(inner, n);
            ShellCaptureOutput(cmd, b);
            Free(cmd);
        }
        *pp = close + 1;
        return TRUE;
    }

    if (p[1] == '{') {
        const char *close = ShellMatchBrace(p + 2);
        if (!close) return FALSE;
        char *body = ShellSlice(p + 2, close - (p + 2));
        char *name = body[0] == '#' && body[1] ? body + 1 : body;
        char *dflt = NULL;
        size_t n = strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789");
        if (n == 0 && *name && strchr("?#@*", *name)) n = 1;
        if (name == body && n > 0 && strncmp(name + n, ":-", 2) == 0) {
            dflt = name + n + 2;
        } else if (n == 0 || name[n]) {
            Print("holysh: ${%s}: not supported (only ${NAME}, ${NAME:-word} and ${#NAME} are)\n", body);
            g_expand_failed = TRUE;
            Free(body);
            *pp = close + 1;
            return TRUE;
        }
        name[n] = '\0';
        const char *val = ShellGetEnv(name[0] == '*' ? "@" : name);
        if (name != body) {
            char num[32];
            snprintf(num, sizeof(num), "%zu", val ? strlen(val) : (size_t)0);
            ShellAppend(b, num);
        } else if ((!val || !*val) && dflt) {
            char *word = ShellExpandWord(dflt);
            ShellAppend(b, word);
            Free(word);
        } else if (val) {
            ShellAppend(b, val);
        }
        Free(body);
        *pp = close + 1;
        return TRUE;
    }

    const char *q = p + 1;
    if (*q == '?' || *q == '#' || *q == '@' || *q == '*' || isdigit((unsigned char)*q)) {
        q++;
    } else if (isalpha((unsigned char)*q) || *q == '_') {
        while (isalnum((unsigned char)*q) || *q == '_') q++;
    } else {
        return FALSE;
    }
    char *name = ShellSlice(p + 1, q - (p + 1));
    const char *val = ShellGetEnv(name[0] == '*' ? "@" : name); /* $* and $@ both give the arguments joined by spaces */
    if (val) ShellAppend(b, val);
    Free(name);
    *pp = q;
    return TRUE;
}

/* The arguments of the running function: $@ inside double quotes gives each of them as a word of its own. */
static char **g_func_args = NULL;
static I64 g_func_argc = 0;

/* The length of a $@ or ${@} at p, or 0. */
static I64 ShellAllArgsLength(const char *p) {
    return strncmp(p, "$@", 2) == 0 ? 2 : strncmp(p, "${@}", 4) == 0 ? 4 : 0;
}

/* Whether a backslash inside double quotes, before this character, is dropped and the character kept as it is. */
static Bool ShellIsEscapable(char c) {
    return c == '$' || c == '`' || c == '"' || c == '\\';
}

/*
 * Expands `in` to a new heap string the caller frees: removes quotes, expands $-constructs and `command` outside
 * single quotes, and keeps whitespace (used where one word is wanted: a case word, a file name, ${NAME:-word}).
 */
static char *ShellExpandString(const char *in) {
    CShellText b = { NULL, 0, 0 };
    ShellAppend(&b, "");
    char quote = 0;
    const char *p = in;
    while (*p) {
        if (quote != '\'' && *p == '\\' && p[1] && (!quote || ShellIsEscapable(p[1]))) {
            ShellAppendN(&b, p + 1, 1);
            p += 2;
            continue;
        }
        if (!quote && (*p == '\'' || *p == '"')) { quote = *p++; continue; }
        if (quote && *p == quote) { quote = 0; p++; continue; }
        if (quote != '\'' && (*p == '$' || *p == '`') && ShellExpandAt(&p, &b)) continue;
        ShellAppendN(&b, p++, 1);
    }
    return b.text;
}

/* ShellExpandString for a file name or a value: an unquoted ~ or ~/ at the start is the home directory. */
static char *ShellExpandWord(const char *in) {
    char *text = ShellExpandString(in);
    const char *home = ShellGetEnv("HOME");
    if (!text || !home || in[0] != '~' || (in[1] && in[1] != '/')) return text;
    CShellText b = { NULL, 0, 0 };
    ShellAppend(&b, home);
    ShellAppend(&b, text + 1);
    Free(text);
    return b.text;
}

/* Like ShellExpandString for a case pattern: a quoted * ? [ or \\ gets a backslash, so it stands for itself. */
static char *ShellExpandPattern(const char *in) {
    CShellText b = { NULL, 0, 0 };
    ShellAppend(&b, "");
    char quote = 0;
    const char *p = in;
    while (*p) {
        if (quote != '\'' && *p == '\\' && p[1] && (!quote || ShellIsEscapable(p[1]))) {
            ShellAppendN(&b, p, 2);
            p += 2;
            continue;
        }
        if (!quote && (*p == '\'' || *p == '"')) { quote = *p++; continue; }
        if (quote && *p == quote) { quote = 0; p++; continue; }
        I64 from = b.len;
        if (quote != '\'' && (*p == '$' || *p == '`') && ShellExpandAt(&p, &b)) {
            if (!quote) continue;
            char *val = ShellSlice(b.text + from, b.len - from); /* a quoted value is literal */
            b.len = from;
            for (const char *v = val; *v; ++v) {
                if (strchr("*?[\\", *v)) ShellAppendN(&b, "\\", 1);
                ShellAppendN(&b, v, 1);
            }
            Free(val);
            continue;
        }
        if (quote && strchr("*?[\\", *p)) ShellAppendN(&b, "\\", 1);
        ShellAppendN(&b, p++, 1);
    }
    return b.text;
}

/* The words of a command, each a heap string. */
class CShellWords {
    char **v; /* ends with NULL */
    I64 n;
    I64 cap;
};

static U0 ShellAddWord(CShellWords *w, const char *text) {
    if (w->n >= MAX_ARGS) {
        if (!g_expand_failed) Print("holysh: more than %d words in a command\n", MAX_ARGS);
        g_expand_failed = TRUE;
        return;
    }
    if (w->n + 2 > w->cap) {
        w->cap = Max(w->cap * 2, 16);
        char **grown = (char**)MAlloc(w->cap * (I64)sizeof(char*));
        MemCpy(grown, w->v, w->n * (I64)sizeof(char*));
        Free(w->v);
        w->v = grown;
    }
    w->v[w->n++] = HolyCStrDup(text);
    w->v[w->n] = NULL;
}

static U0 ShellFreeWords(CShellWords *w) {
    for (I64 i = 0; i < w->n; ++i) Free(w->v[i]);
    Free(w->v);
}

static int ShellWordCompare(const void *a, const void *b) {
    return strcmp(*(char *const *)a, *(char *const *)b);
}

/* Adds every existing path that `pat`, a pattern with \ before literal characters, matches from `done` on. */
static U0 ShellGlobWalk(CShellWords *w, const char *done, const char *pat) {
    while (*pat == '/') { /* keep the slashes as they are written */
        char *next = (char*)MAlloc((I64)strlen(done) + 2);
        sprintf(next, "%s/", done);
        ShellGlobWalk(w, next, pat + 1);
        Free(next);
        return;
    }
    const char *slash = strchr(pat, '/');
    char *part = ShellSlice(pat, slash ? slash - pat : (I64)strlen(pat));
    CTask *t = TaskGetCurrent();
    SysEnter(t);
    CVFSInode *dir = VFSGetInode(SysLeave(VFSResolvePath((const U8*)(*done ? done : "."), t->cwd)));
    if (dir && dir->type == VFS_DIRECTORY && (VFSAccessBits(dir, t->uid, t->gid) & 5) == 5) {
        for (I64 i = 0; i < dir->num_children && !g_expand_failed; ++i) {
            const char *name = (const char*)VFSGetInode(dir->children[i])->name;
            if (name[0] == '.' && part[0] != '.') continue;
            if (!ShellGlobMatch(part, name)) continue;
            char *path = (char*)MAlloc((I64)(strlen(done) + strlen(name)) + 1);
            sprintf(path, "%s%s", done, name);
            if (slash) ShellGlobWalk(w, path, slash);
            else ShellAddWord(w, path);
            Free(path);
        }
        /* . and .. are not entries of the directory */
        if (slash && (strcmp(part, ".") == 0 || strcmp(part, "..") == 0)) {
            char *path = (char*)MAlloc((I64)strlen(done) + 3);
            sprintf(path, "%s%s", done, part);
            ShellGlobWalk(w, path, slash);
            Free(path);
        }
    }
    Free(part);
}

/* Ends the word being built: adds it, or when it is a pattern the files that match it (itself when none does). */
static U0 ShellEndWord(CShellWords *w, CShellText *word, CShellText *pat, Bool is_glob) {
    I64 before = w->n;
    if (is_glob) {
        ShellGlobWalk(w, "", pat->text);
        qsort(w->v + before, (size_t)(w->n - before), sizeof(char*), ShellWordCompare);
    }
    if (w->n == before) ShellAddWord(w, word->text);
    word->len = pat->len = 0;
}

/* ShellEndWord for a word that may be empty. */
static U0 ShellFinishWord(CShellWords *w, CShellText *word, CShellText *pat, Bool is_glob) {
    ShellAppend(word, ""); /* an empty word still needs its NUL */
    ShellAppend(pat, "");
    if (word->len == 0) word->text[0] = pat->text[0] = '\0';
    ShellEndWord(w, word, pat, is_glob);
}

/*
 * Splits a command into words. Single quotes keep text literal; double quotes keep spaces but expand $ and `; a
 * backslash keeps the next character. The result of an unquoted $-construct or `command` is split at whitespace,
 * except in NAME=value, and an unquoted * ? or [ makes a word a file name pattern. A word that came only from an
 * unquoted expansion which produced nothing is dropped, as in POSIX shells.
 */
static CShellWords ShellSplitWords(const char *p) {
    CShellWords w = { NULL, 0, 0 };
    CShellText word = { NULL, 0, 0 }, pat = { NULL, 0, 0 }; /* pat is word with its literal * ? [ \ escaped */
    Bool leading = TRUE; /* only assignments so far */
    ShellAddWord(&w, "");
    Free(w.v[0]);
    w.v[w.n = 0] = NULL; /* an empty list still has its NULL */
    while (*p && !g_expand_failed) {
        while (*p && isspace((unsigned char)*p)) p++;
        if (!*p) break;
        Bool have = FALSE;     /* there is a word, even if it is empty */
        Bool is_glob = FALSE;
        Bool assign = ShellIsAssignment(p);
        leading = leading && assign;
        char quote = 0;
        if (leading) { /* NAME=~/file: the name first, so that the ~ is at the start of what follows */
            I64 name_len = (I64)(strchr(p, '=') - p) + 1;
            ShellAppendN(&word, p, name_len);
            ShellAppendN(&pat, p, name_len);
            have = TRUE;
            p += name_len;
        }
        const char *home = ShellGetEnv("HOME");
        if (*p == '~' && (!p[1] || p[1] == '/' || isspace((unsigned char)p[1])) && home) { /* ~ and ~/file */
            ShellAppend(&word, home);
            ShellAppend(&pat, home);
            have = TRUE;
            p++;
        }
        while (*p && (quote || !isspace((unsigned char)*p)) && !g_expand_failed) {
            char c = *p;
            Bool literal = quote != 0;
            if (quote != '\'' && c == '\\' && p[1] && (!quote || ShellIsEscapable(p[1]))) {
                c = p[1];
                literal = TRUE;
                p += 2;
            } else if (!quote && (c == '\'' || c == '"')) {
                I64 all = c == '"' && g_func_argc == 0 ? ShellAllArgsLength(p + 1) : 0;
                if (all && p[1 + all] == '"') { /* "$@" without arguments is no word at all */
                    p += all + 2;
                    continue;
                }
                quote = c;
                have = TRUE;
                p++;
                continue;
            } else if (quote && c == quote) {
                quote = 0;
                p++;
                continue;
            } else if (quote == '"' && !assign && ShellAllArgsLength(p)) {
                p += ShellAllArgsLength(p);
                for (I64 i = 0; i < g_func_argc; ++i) {
                    if (i > 0) {
                        ShellFinishWord(&w, &word, &pat, is_glob);
                        is_glob = FALSE;
                    }
                    for (const char *v = g_func_args[i]; *v; ++v) {
                        if (strchr("*?[\\", *v)) ShellAppendN(&pat, "\\", 1);
                        ShellAppendN(&word, v, 1);
                        ShellAppendN(&pat, v, 1);
                    }
                }
                continue;
            } else if (quote != '\'' && (c == '$' || c == '`')) {
                CShellText val = { NULL, 0, 0 };
                if (ShellExpandAt(&p, &val)) {
                    for (I64 i = 0; i < val.len; ++i) {
                        char v = val.text[i];
                        if (!quote && !assign && isspace((unsigned char)v)) {
                            if (have) ShellEndWord(&w, &word, &pat, is_glob);
                            have = is_glob = FALSE;
                            continue;
                        }
                        have = TRUE;
                        if (v == '*' || v == '?' || v == '[' || v == '\\') {
                            if (quote || assign || v == '\\') ShellAppendN(&pat, "\\", 1);
                            else is_glob = TRUE;
                        }
                        ShellAppendN(&word, &v, 1);
                        ShellAppendN(&pat, &v, 1);
                    }
                    Free(val.text);
                    continue;
                }
                Free(val.text);
                p++;
            } else {
                p++;
            }
            have = TRUE;
            if (c == '*' || c == '?' || c == '[' || c == '\\') {
                if (literal || assign || c == '\\') ShellAppendN(&pat, "\\", 1);
                else is_glob = TRUE;
            }
            ShellAppendN(&word, &c, 1);
            ShellAppendN(&pat, &c, 1);
        }
        if (have) ShellFinishWord(&w, &word, &pat, is_glob && !g_expand_failed);
    }
    Free(word.text);
    Free(pat.text);
    return w;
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
 * a backslash before a newline joins the lines; quotes are ordinary characters. Returns a heap string.
 */
static char *ShellExpandHeredoc(const char *in) {
    CShellText b = { NULL, 0, 0 };
    ShellAppend(&b, "");
    const char *p = in;
    while (*p) {
        if (*p == '\\' && (p[1] == '$' || p[1] == '`' || p[1] == '\\')) {
            ShellAppendN(&b, p + 1, 1);
            p += 2;
            continue;
        }
        if (*p == '\\' && p[1] == '\n') {
            p += 2;
            continue;
        }
        if ((*p == '$' || *p == '`') && ShellExpandAt(&p, &b)) continue;
        ShellAppendN(&b, p++, 1);
    }
    return b.text;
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
        expanded = ShellExpandHeredoc(body);
        if ((I64)strlen(expanded) >= HEREDOC_EXPANDED_MAX) {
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
    char *saved[11];
    for (I64 i = 0; i < n_params; ++i) {
        const char *v = ShellGetEnv(params[i]);
        saved[i] = v ? HolyCStrDup(v) : NULL;
    }
    for (I64 i = 1; i <= 9; ++i) {
        if (i < argc) ShellSetEnv(params[i - 1], argv[i]);
        else ShellUnsetEnv(params[i - 1]);
    }
    char count[16];
    snprintf(count, sizeof(count), "%lld", (long long)(argc - 1));
    ShellSetEnv("#", count);
    CShellText all = { NULL, 0, 0 };
    for (I64 i = 1; i < argc; ++i) {
        if (i > 1) ShellAppend(&all, " ");
        ShellAppend(&all, argv[i]);
    }
    ShellSetEnv("@", all.text);
    Free(all.text);

    char body[1024];
    snprintf(body, sizeof(body), "%s", g_funcs[idx].body);
    I64 saved_loop_depth = g_loop_depth;
    g_loop_depth = 0; /* break and continue do not reach the caller's loops */
    char **saved_args = g_func_args;
    I64 saved_argc = g_func_argc;
    g_func_args = argv + 1;
    g_func_argc = argc - 1;
    g_func_depth++;
    I64 r = ShellRunBody(body);
    g_func_depth--;
    g_func_args = saved_args;
    g_func_argc = saved_argc;
    g_loop_depth = saved_loop_depth;

    for (I64 i = 0; i < n_params; ++i) {
        if (saved[i]) ShellSetEnv(params[i], saved[i]);
        else ShellUnsetEnv(params[i]);
        Free(saved[i]);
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
 * cmd &: there is no preemption, so the job runs to its end before the prompt comes back. It then stays in the job
 * list as Done, with its exit status, until jobs or fg reports it.
 */
static U0 ShellRunJob(const char *cmdline, I64 argc, char **argv) {
    I64 pid = TaskSpawn((const U8*)argv[0], NULL, NULL, TaskGetCurrent()->pid);
    I64 jid = pid > 0 ? JobAdd(pid, cmdline) : -1;
    if (jid < 0) {
        Print("holysh: cannot start a job: %s\n", KErrStr(pid > 0 ? K_EAGAIN : pid));
        g_last_exit_code = 1;
        return;
    }
    ShellPrintOut("[%lld] %lld\n", (long long)jid, (long long)pid);
    I64 res = ShellExecuteCommand(argc, argv);
    if (SHELL_IS_JUMP(res)) res = g_last_exit_code; /* exit in a job ends the job only */
    TaskFinish(pid, g_interrupted ? 130 : res);
    CJob *j = JobGet(jid);
    if (j) j->status = JOB_DONE;
    g_last_exit_code = 0;
}

/*
 * Parse and execute command with pipe and redirection support
 */
I64 ShellExecutePipeline(char *cmdline) {
    while (*cmdline && isspace((unsigned char)*cmdline)) cmdline++;
    if (!*cmdline) return 0;
    if (g_interrupted) { /* Ctrl+C ends the whole command line */
        g_last_exit_code = 130;
        return 130;
    }

    /* ! pipeline: its status the other way round */
    if (cmdline[0] == '!' && isspace((unsigned char)cmdline[1])) {
        I64 r = ShellExecutePipeline(cmdline + 1);
        if (!SHELL_IS_JUMP(r) && !g_interrupted) g_last_exit_code = r = r == 0;
        return r;
    }

    /* Check for trailing background operator '&' */
    Bool is_bg = FALSE;
    I64 clen = strlen(cmdline);
    while (clen > 0 && isspace((unsigned char)cmdline[clen - 1])) clen--;
    if (clen > 0 && cmdline[clen - 1] == '&') {
        is_bg = TRUE;
        while (clen > 1 && isspace((unsigned char)cmdline[clen - 2])) clen--;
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
            g_last_exit_code = 1;
            return 1;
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
            const char *from = q;
            char quote = 0;
            while (*q && (quote || (!isspace((unsigned char)*q) && *q != '<' && *q != '>' && *q != ';' && *q != '|'))) {
                if (quote != '\'' && *q == '\\' && q[1]) q++;
                else if (quote ? *q == quote : (*q == '\'' || *q == '"')) quote = quote ? 0 : *q;
                else if (quote != '\'' && *q == '$' && q[1] == '(') {
                    const char *close = ShellMatchParen(q + 2);
                    if (close) q = (char*)close;
                }
                q++;
            }
            Bool written = q > from;
            if (written) {
                char *raw = ShellSlice(from, q - from);
                g_expand_failed = FALSE;
                char *name = ShellExpandWord(raw);
                if (g_expand_failed) redirect_failed = TRUE;
                else if (strlen(name) >= sizeof(target) || !*name) {
                    Print("holysh: '%.60s': %s\n", raw, *name ? KErrStr(K_ENAMETOOLONG) : "the file name is empty");
                    redirect_failed = TRUE;
                } else strcpy(target, name);
                Free(name);
                Free(raw);
            }
            if (!written) {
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
        redir_in_fd = redirect_failed ? -1 : SysOpen((const U8*)in_file, O_RDONLY);
        if (redir_in_fd >= 0 && t) {
            t->fd_table[STDIN_FILENO] = t->fd_table[redir_in_fd];
        } else if (!redirect_failed) {
            Print("holysh: cannot open input file '%s': %s\n", in_file, KErrStr(redir_in_fd));
            redirect_failed = TRUE;
        }
    }

    if (out_file[0] != '\0' && !redirect_failed) {
        I64 flags = O_CREAT | O_WRONLY | (is_append ? O_APPEND : O_TRUNC);
        redir_fd = SysOpen((const U8*)out_file, flags);
        if (redir_fd >= 0 && t) {
            t->fd_table[STDOUT_FILENO] = t->fd_table[redir_fd];
        } else {
            Print("holysh: cannot open output file '%s': %s\n", out_file, KErrStr(redir_fd));
            redirect_failed = TRUE;
        }
    }

    if (err_file[0] != '\0' && !redirect_failed) {
        I64 flags = O_CREAT | O_WRONLY | (err_append ? O_APPEND : O_TRUNC);
        redir_err_fd = SysOpen((const U8*)err_file, flags);
        if (redir_err_fd < 0) {
            Print("holysh: cannot open output file '%s': %s\n", err_file, KErrStr(redir_err_fd));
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

    I64 subst_before = g_subst_count;
    g_expand_failed = FALSE;
    CShellWords words = redirect_failed ? ShellSplitWords("") : ShellSplitWords(cmdline);
    char **argv = words.v;
    I64 argc = words.n;

    if (g_expand_failed || redirect_failed) {
        /* The expansion or redirection already said what went wrong; do not run the command. */
        g_expand_failed = FALSE;
        argc = 0;
        g_last_exit_code = 1;
    }

    /* Leading NAME=value words: alone they set shell variables; before a command, only for that command. */
    I64 n_assign = 0;
    while (n_assign < argc && ShellIsAssignment(argv[n_assign])) n_assign++;
    char **saved_vals = NULL;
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
        saved_vals = (char**)MAlloc(n_assign * (I64)sizeof(char*));
        for (I64 i = 0; i < n_assign; ++i) {
            char *eq = strchr(argv[i], '=');
            *eq = '\0';
            const char *old = ShellGetEnv(argv[i]);
            saved_vals[i] = old ? HolyCStrDup(old) : NULL;
            ShellSetEnv(argv[i], eq + 1);
        }
    }
    char **cmd_argv = argv + n_assign;
    I64 cmd_argc = argc - n_assign;
    if (cmd_argc < 0) cmd_argc = 0;

    I64 res = argc == 0 ? g_last_exit_code : 0;
    if (cmd_argc > 0) {
        const char *alias_val = ShellGetAlias(cmd_argv[0]);
        CShellWords with_alias = { NULL, 0, 0 };
        if (alias_val && *alias_val) {
            char *alias_text = HolyCStrDup(alias_val);
            with_alias = ShellSplitWords(alias_text);
            Free(alias_text);
            for (I64 i = 1; i < cmd_argc; ++i) ShellAddWord(&with_alias, cmd_argv[i]);
            cmd_argv = with_alias.v;
            cmd_argc = with_alias.n;
        }
        if (g_expand_failed) {
            g_expand_failed = FALSE;
            g_last_exit_code = res = 1;
        } else if (is_bg) {
            ShellRunJob(cmdline, cmd_argc, cmd_argv);
        } else {
            res = ShellExecuteCommand(cmd_argc, cmd_argv);
        }
        ShellFreeWords(&with_alias);
        if (g_interrupted) g_last_exit_code = res = 130;
    }
    if (res_assign >= 0) res = res_assign;

    /* Undo assignments that applied to this command only */
    if (saved_vals) {
        for (I64 i = n_assign - 1; i >= 0; --i) {
            if (saved_vals[i]) ShellSetEnv(argv[i], saved_vals[i]);
            else ShellUnsetEnv(argv[i]);
            Free(saved_vals[i]);
        }
        Free(saved_vals);
    }
    ShellFreeWords(&words);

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
        } else if (WORD_IS("!")) {
            cmd_pos = TRUE; /* ! while ...: still the start of a command */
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
    if (line[0] == '!' && line[1] != '\0' && !isspace((unsigned char)line[1])) { /* "! command" negates its status */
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
            char *hline = HolyCStrDup(hist_cmd);
            I64 r = hline[0] == '!' ? 1 : ShellExecuteCommandLine(hline);
            Free(hline);
            return r;
        } else {
            Print("holysh: event not found: %s\n", line);
            g_last_exit_code = 1;
            return 1;
        }
    }

    /* At the prompt the line editor has added the whole line already */
    if (!g_raw_mode_active && g_subst_depth == 0 && g_compound_depth == 0) TermAddHistory(line);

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
        char arms[2048];
        if (!ShellCopyPart(arms, sizeof(arms), p_in + 4, p_esac)) return ShellBlockTooLong(sizeof(arms));
        g_expand_failed = FALSE;
        char *word = ShellExpandWord(word_raw);

        char *a = arms;
        while (*a) {
            while (*a && (isspace((unsigned char)*a) || *a == ';')) a++;
            if (!*a) break;
            if (*a == '(') a++;
            char *close = ShellFindUnquoted(a, ")");
            if (!close) {
                Print("holysh: syntax error: case pattern without ')'\n");
                Free(word);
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
                if (!ShellCopyPart(pat_raw, sizeof(pat_raw), pat, pat + strlen(pat))) {
                    Free(word);
                    return ShellBlockTooLong(sizeof(pat_raw));
                }
                char *pat_exp = ShellExpandPattern(pat_raw);
                if (ShellGlobMatch(pat_exp, word)) matched = TRUE;
                Free(pat_exp);
                pat = bar ? bar + 1 : NULL;
            }
            if (matched) {
                Free(word);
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
        Free(word);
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
            char body[1024];
            if (!ShellCopyPart(body, sizeof(body), p_do + 2, p_done)) return ShellBlockTooLong(sizeof(body));
            if (var_name[0] == '\0' || body[0] == '\0') {
                Print("holysh: syntax error: expected 'for NAME in WORDS; do COMMANDS; done'\n");
                g_last_exit_code = 2;
                return 2;
            }

            g_expand_failed = FALSE;
            CShellWords items = ShellSplitWords(items_raw);
            if (g_expand_failed) {
                g_expand_failed = FALSE;
                ShellFreeWords(&items);
                g_last_exit_code = 1;
                return 1;
            }
            I64 last_res = 0;
            g_loop_depth++;
            for (I64 i = 0; i < items.n; ++i) {
                ShellSetEnv(var_name, items.v[i]);
                char body_copy[1024];
                snprintf(body_copy, sizeof(body_copy), "%s", body);
                last_res = ShellRunBody(body_copy);
                if (last_res == SHELL_EXIT || last_res == SHELL_RETURN) break;
                if (last_res == SHELL_BREAK) { last_res = 0; break; }
                if (last_res == SHELL_CONTINUE) last_res = 0;
                if (g_interrupted) break;
            }
            g_loop_depth--;
            ShellFreeWords(&items);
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
            char else_part[1024 + 8]; /* room for the "if" and "; fi" around an elif */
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
                    last_res = 1;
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
                if (g_interrupted) break;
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
    I64 len = 0;
    char *text = ShellReadInput("holysh", path, &len);
    if (!text) return 127;
    ShellRunScriptText(text, path);
    Free(text);
    return g_last_exit_code & 0xff;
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
            if (res == SHELL_EXIT || g_interrupted) break;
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

/* If a for/while/until/if/case starts at `s`, the end of its closing keyword; NULL when none does or it is open. */
static char *ShellCompoundEnd(char *s) {
    static const struct { const char *open; const char *close; } kinds[] = {
        { "for ", "done" }, { "while ", "done" }, { "until ", "done" }, { "if ", "fi" }, { "case ", "esac" },
    };
    for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); ++i) {
        size_t n = strlen(kinds[i].open);
        if (strncmp(s, kinds[i].open, n) != 0) continue;
        char *close = ShellFindKeyword(s + n - 1, kinds[i].close, s[0] == 'f' || s[0] == 'c');
        return close ? close + strlen(kinds[i].close) : NULL;
    }
    return NULL;
}

/*
 * Runs a command in which a compound command is part of a pipeline or has redirections, such as
 *   cat f | while read l; do ...; done > out
 * Each compound command is kept aside and replaced by the word \x01N, which ShellExecuteCommand runs, so the
 * pipeline code sees simple commands only. Returns FALSE, doing nothing, when the text at `line` has none; else
 * *next is where the text after the command starts and *res its result.
 */
static Bool ShellRunWithBlocks(char *line, char **next, I64 *res) {
    CShellText text = { NULL, 0, 0 };
    I64 first = g_block_count;
    char *p = line, *from = line;
    while (*p) {
        while (isspace((unsigned char)*p) || (p[0] == '!' && isspace((unsigned char)p[1]))) p++;
        char *end = ShellCompoundEnd(p);
        if (end) {
            char *q = end;
            while (isspace((unsigned char)*q)) q++;
            if (p == line && (!*q || *q == ';')) break; /* the usual case: it stands alone */
            if (g_block_count >= MAX_BLOCKS) break;
            char word[32];
            snprintf(word, sizeof(word), "\001%lld ", (long long)g_block_count);
            g_blocks[g_block_count++] = ShellSlice(p, end - p);
            ShellAppendN(&text, from, p - from);
            ShellAppend(&text, word);
            p = from = end;
        }
        /* on to the next place where a command can start, but not past this command's ';' */
        char *semi = ShellFindUnquoted(p, ";");
        char *bar = ShellFindUnquoted(p, "|");
        char *amp = ShellFindUnquoted(p, "&&");
        char *op = !bar || (amp && amp < bar) ? amp : bar;
        if (!op || (semi && semi < op)) {
            p = semi ? semi : p + strlen(p);
            break;
        }
        p = op + (op[1] == op[0] ? 2 : 1);
    }
    Bool found = g_block_count > first;
    if (found) {
        ShellAppendN(&text, from, p - from);
        g_compound_depth++; /* keeps the rewritten text out of the history */
        *res = ShellRunLogicalLine(text.text);
        g_compound_depth--;
        *next = *p == ';' ? p + 1 : p;
        while (g_block_count > first) Free(g_blocks[--g_block_count]);
    }
    Free(text.text);
    return found;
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

        if (ShellRunWithBlocks(curr, &curr, &last_res)) {
            if (SHELL_IS_JUMP(last_res)) return last_res;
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
    static U8 more[4096];
    (void)ctx;
    I64 n = TermReadLine(more, sizeof(more), (const U8*)"> ");
    if (n < 0) return NULL;
    return (char*)more;
}

#define HISTORY_PATH "/home/terry/.holysh_history"

/* The history file is part of the file system, so it outlives the session when there is a disk image. */
static U0 ShellLoadHistory() {
    I64 fd = SysOpen((const U8*)HISTORY_PATH, O_RDONLY);
    if (fd < 0) return;
    I64 len = 0;
    char *text = (char*)SysReadAll(fd, &len);
    SysClose(fd);
    if (!text) return;
    for (char *line = text, *end; (end = ShellNextLine(line, text + len)) != NULL; line = end + 1) {
        *end = '\0';
        TermAddHistory(line);
    }
    Free(text);
}

static U0 ShellSaveHistory() {
    I64 fd = SysOpen((const U8*)HISTORY_PATH, O_CREAT | O_WRONLY | O_TRUNC);
    if (fd < 0) return; /* another user's session: the file is terry's */
    for (I64 i = 0; i < TermGetHistoryCount(); ++i) {
        const char *entry = (const char*)TermGetHistoryEntry(i);
        if (SysWriteAll(fd, (const U8*)entry, (I64)strlen(entry)) < 0 || SysWriteAll(fd, (const U8*)"\n", 1) < 0) break;
    }
    SysClose(fd);
}

/* Runs the cron jobs that are due; the shell calls this before each prompt, as nothing can run beside a command. */
static U0 ShellRunCron() {
    for (I64 i = 0; i < MAX_CRON_JOBS; ++i) {
        CCronEntry *c = &g_cron_entries[i];
        I64 now = KernelGetUptimeSec();
        if (!c->active || now - c->last_run_sec < c->interval_sec) continue;
        c->last_run_sec = now;
        I64 status = g_last_exit_code;
        char *cmd = HolyCStrDup(c->cmd);
        g_compound_depth++; /* keeps it out of the history */
        ShellExecuteCommandLine(cmd);
        g_compound_depth--;
        Free(cmd);
        g_last_exit_code = status;
    }
}

U0 ShellRun() {
    ShellInitEnv();
    ShellLoadHistory();
    static U8 line[HISTORY_LINE_LEN];
    CTask *t = TaskGetCurrent();

    while (1) {
        TaskYield();

        /* Format Prompt */
        ShellRunCron();
        U8 prompt[MAX_PATH_LEN + 128];
        const char *user = ShellUserName();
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

        TermCommandMode(TRUE);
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
        if (g_interrupted) {
            g_interrupted = 0;
            Print("\n");
        }
        if (r == SHELL_EXIT) {
            break;
        }
    }
    ShellSaveHistory();
}

#endif /* SHELL_HC */
