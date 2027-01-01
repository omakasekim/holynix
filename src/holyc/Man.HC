/*
 * HolyC Unix Kernel - POSIX Manual Pages Subsystem (Man.HC)
 * "An idiot admires complexity, a genius admires simplicity." - Terry A. Davis
 *
 * Implements:
 * 1. man <command> / man <section> <command>
 * 2. apropos <keyword> (Search manpage summaries)
 * 3. whatis <command> (Display one-line description)
 * 4. Ramdisk /usr/share/man initialization
 */

#ifndef MAN_HC
#define MAN_HC

#include "Types.HC"
#include "VFS.HC"
#include "Terminal.HC"
#include "Syscall.HC"

typedef struct {
    const char *name;
    int section;
    const char *desc;
    const char *synopsis;
    const char *details;
} ManEntry;

static const ManEntry g_man_pages[] = {
    { "ls", 1, "list directory contents",
      "ls [-l] [-a] [-d] [PATH...]",
      "List information about the FILEs (the current directory by default).\n"
      "Options:\n"
      "  -a    do not ignore entries starting with .\n"
      "  -l    use a long listing format with permissions, owner, and size" },

    { "cat", 1, "concatenate files and print on standard output",
      "cat [FILE]...",
      "Concatenate FILE(s) to standard output. With no FILE, read standard input." },

    { "grep", 1, "print lines that match patterns",
      "grep [-i] [-n] [-v] [-c] [-q] [-E | -F] PATTERN [FILE...]",
      "Search for PATTERN, a basic regular expression, in each FILE or standard input.\n"
      "Options:\n"
      "  -i    ignore case distinctions in patterns and data\n"
      "  -n    prefix each line of output with the 1-based line number\n"
      "  -v    invert the sense of matching, to select non-matching lines\n"
      "  -c    print only the number of matching lines\n"
      "  -q    print nothing; the exit status tells\n"
      "  -E    PATTERN is an extended regular expression\n"
      "  -F    PATTERN is plain text" },

    { "man", 1, "format and display on-line manual pages",
      "man [SECTION] PAGE",
      "Display manual page for PAGE. Searches section 1 (commands) and 2 (syscalls)." },

    { "god", 1, "consult the TempleOS-style word oracle",
      "god [COUNT]",
      "Generate COUNT divine words from the Holy Spirit via TempleOS oracle." },

    { "holyc", 1, "interpret HolyC programs or launch REPL",
      "holyc [SCRIPT.HC]",
      "With no arguments, starts interactive HolyC REPL. Otherwise executes script." },

    { "castle", 1, "3D raycast labyrinth game in HolyC",
      "castle [-m | --map]",
      "Renders a 3D raycast perspective of Castle Frankenstein in ANSI ASCII art.\n"
      "Use -m to display the 2D overhead maze map with player coordinates." },

    { "afteregypt", 1, "Moses at Mount Sinai receiving the commandments",
      "afteregypt",
      "TempleOS Holy Scripture Quest showing the burning bush and falling manna." },

    { "flappy", 1, "terminal obstacle dodging physics simulator",
      "flappy",
      "Terminal ASCII game with gravity, velocity, obstacle columns, and score." },

    { "wintile", 1, "TempleOS tiling dual-pane window manager",
      "wintile [-h | -v]",
      "Splits terminal screen into dual interactive panes (Shell & Divine Top)." },

    { "curl", 1, "transfer a URL via HTTP (simulated)",
      "curl [-i] [-v] [-s] [-o FILE] URL",
      "Prints made-up answers for a URL; HolyNix has no network and nothing leaves the machine.\n"
      "Options:\n"
      "  -i, -v    include protocol response headers in the output\n"
      "  -s        silent mode: don't show transfer meter\n"
      "  -o FILE   write output to specified VFS FILE instead of stdout" },

    { "stty", 1, "print terminal line settings",
      "stty [-a | size]",
      "Print the baud rate, rows and columns. The shell sets the terminal mode itself." },

    { "su", 1, "change user ID or become superuser",
      "su [USER]",
      "Change the user of the shell to root, terry or god (default: root). There are no passwords,\n"
      "so this and sudo guard against mistakes, not against anybody at the keyboard." },

    { "sudo", 1, "execute a command as the superuser (root)",
      "sudo COMMAND [ARGS...]",
      "Execute COMMAND with root (UID 0) privileges, then restore previous user. Asks for no password." },

    { "id", 1, "print real and effective user and group IDs",
      "id [USER]",
      "Print user and group information for current or specified USER." },

    { "redsea", 1, "RedSea-style disk image tool",
      "redsea [inspect | ls | cat | put | extract | fsck] [--json] IMAGE [ARGS...]",
      "Inspect, list files, read/write contiguous clusters, extract files, and run fsck on images in HolyNix's\n"
      "simplified RedSea layout (8 files, 4096 sectors). Real TempleOS disks are not supported." },

    { "disasm", 1, "x86-64 instruction decoder",
      "disasm [--json] [ADDR [COUNT]] | disasm [--json] --hex \"HEX_BYTES\"",
      "Decode the x86-64 instructions in HEX_BYTES. With an address it prints a fixed sample listing." },

    { "tar", 1, "POSIX USTAR archive utility",
      "tar -cf ARCHIVE PATH... | tar -tf ARCHIVE | tar -xf ARCHIVE [DIRECTORY]",
      "Pack files and directories, list, or extract (to /tmp by default) USTAR archives." },

    { "tail", 1, "print the last part of files",
      "tail [-n [+]N] [-c [+]N] [FILE...]",
      "Print the last 10 lines of each FILE or of standard input. -n N prints the last N lines and -c N the last\n"
      "N bytes; +N prints everything from line or byte N on." },

    { "tr", 1, "translate, delete or squeeze characters",
      "tr [-c] [-d] [-s] STRING1 [STRING2]",
      "Copy standard input, with each character of STRING1 replaced by the one at its place in STRING2.\n"
      "Options:\n"
      "  -c    use every character that is not in STRING1\n"
      "  -d    delete the characters of STRING1\n"
      "  -s    write a run of the same character, from the last string given, once\n"
      "Strings may hold ranges (a-z), classes such as [:lower:] and the escapes \\n \\t \\r \\NNN (octal)." },

    { "date", 1, "print the date and time",
      "date [-u] [+FORMAT]",
      "Print the date and time in UTC, or as FORMAT says (%Y-%m-%d, %H:%M:%S, %s and the like)." },

    { "cal", 1, "print a calendar",
      "cal [[MONTH] YEAR]",
      "Print this month, MONTH (1 to 12) of YEAR, or all of YEAR. Years run from 1753 to 9999." },

    { "sysctl", 1, "configure kernel parameters at runtime",
      "sysctl [-a | -w KEY=VALUE]",
      "Examine and modify kernel parameters under /proc/sys." },

    { "ping", 1, "simulated ping",
      "ping [-c COUNT] HOST",
      "Prints made-up round-trip times; HolyNix has no network." },

    { "doldoc", 1, "render TempleOS DolDoc markup documents in ANSI",
      "doldoc FILE.DD",
      "Parse and display DolDoc documents with colors, blinking text, and trees." },

    { "test", 1, "check file types and compare values",
      "test EXPRESSION  or  [ EXPRESSION ]",
      "Evaluate EXPRESSION and return 0 (true) or 1 (false).\n"
      "Supported checks: -e -f -d -L -s -r -w -x FILE, -z -n STR, S1 = S2, S1 != S2,\n"
      "N1 -eq -ne -lt -le -gt -ge N2, and ! before any of them. Status 2 is a usage error." },

    { "open", 2, "open and possibly create a file",
      "int open(const char *pathname, int flags, mode_t mode)",
      "Open the file specified by pathname and return a file descriptor." },

    { "read", 2, "read from a file descriptor",
      "ssize_t read(int fd, void *buf, size_t count)",
      "Attempts to read up to count bytes from file descriptor fd into buf." },

    { "write", 2, "write to a file descriptor",
      "ssize_t write(int fd, const void *buf, size_t count)",
      "Writes up to count bytes from the buffer to the file referred to by fd." },

    { "fork", 2, "create a child process",
      "pid_t fork(void)",
      "Always fails with ENOSYS: tasks share one address space, so there is nothing to duplicate." },

    { "stat", 2, "get file status",
      "int stat(const char *pathname, struct stat *statbuf)",
      "Retrieve information about the file pointed to by pathname." }
};

static const I64 g_man_page_count = sizeof(g_man_pages) / sizeof(g_man_pages[0]);

U0 ManDisplayPage(const ManEntry *e) {
    ShellPrintOut("\033[93m%s(%d)\033[0m                      \033[96mHolyC Unix Manual\033[0m                      \033[93m%s(%d)\033[0m\n\n",
          e->name, e->section, e->name, e->section);

    ShellPrintOut("\033[92mNAME\033[0m\n");
    ShellPrintOut("       %s - %s\n\n", e->name, e->desc);

    ShellPrintOut("\033[92mSYNOPSIS\033[0m\n");
    ShellPrintOut("       \033[97m%s\033[0m\n\n", e->synopsis);

    ShellPrintOut("\033[92mDESCRIPTION\033[0m\n");
    ShellPrintOut("       %s\n\n", e->details);

    ShellPrintOut("\033[92mAUTHOR\033[0m\n");
    ShellPrintOut("       HolyC-Unix Kernel Team (Terry A. Davis Memorial Architecture)\n\n");

    ShellPrintOut("\033[93mHolyC-Unix 0.4.1\033[0m                 \033[90mJanuary 2027\033[0m                      \033[93m%s(%d)\033[0m\n",
          e->name, e->section);
}

I64 ManLookup(const char *page, int sec_filter) {
    for (I64 i = 0; i < g_man_page_count; ++i) {
        if (strcmp(g_man_pages[i].name, page) == 0) {
            if (sec_filter == 0 || g_man_pages[i].section == sec_filter) {
                ManDisplayPage(&g_man_pages[i]);
                return 0;
            }
        }
    }
    Print("No manual entry for %s\n", page);
    return 1;
}

I64 ManApropos(const char *keyword) {
    I64 matches = 0;
    ShellPrintOut("\033[93m=== Manpage Keyword Search for '%s' ===\033[0m\n", keyword);
    for (I64 i = 0; i < g_man_page_count; ++i) {
        if (strcasestr(g_man_pages[i].name, keyword) != NULL ||
            strcasestr(g_man_pages[i].desc, keyword) != NULL ||
            strcasestr(g_man_pages[i].details, keyword) != NULL) {
            ShellPrintOut("  \033[92m%-12s\033[0m (%d) - %s\n",
                  g_man_pages[i].name, g_man_pages[i].section, g_man_pages[i].desc);
            matches++;
        }
    }
    if (matches == 0) {
        ShellPrintOut("  No matching manpages found for '%s'.\n", keyword);
        return 1;
    }
    return 0;
}

I64 ManWhatis(const char *cmd) {
    for (I64 i = 0; i < g_man_page_count; ++i) {
        if (strcmp(g_man_pages[i].name, cmd) == 0) {
            ShellPrintOut("%s (%d) - %s\n", g_man_pages[i].name, g_man_pages[i].section, g_man_pages[i].desc);
            return 0;
        }
    }
    Print("%s: nothing appropriate.\n", cmd);
    return 1;
}

U0 ManInitRamdisk() {
    VFSMkdir("usr", "/");
    VFSMkdir("share", "/usr");
    VFSMkdir("man", "/usr/share");
    VFSMkdir("man1", "/usr/share/man");
    VFSMkdir("man2", "/usr/share/man");

    for (I64 i = 0; i < g_man_page_count; ++i) {
        char path[128];
        snprintf(path, sizeof(path), "/usr/share/man/man%d/%s.%d",
                 g_man_pages[i].section, g_man_pages[i].name, g_man_pages[i].section);
        VFSCreateFile(path, "/", (const U8*)g_man_pages[i].desc, strlen(g_man_pages[i].desc));
    }
}

#endif /* MAN_HC */
