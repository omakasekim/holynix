/*
 * HolyC Unix Kernel - Built-in Terminal Text Editor (Editor.HC)
 * Line-based interactive text editor for creating and modifying files in VFS.
 */

#ifndef EDITOR_HC
#define EDITOR_HC

#include "Types.HC"
#include "VFS.HC"
#include "Terminal.HC"

#define MAX_LINE_WIDTH   4096  /* of a line typed in the editor; lines of the file have any length */

class CEditor {
    U8 **lines;           /* heap strings */
    I64 line_cap;
    I64 line_count;
    U8 filepath[MAX_PATH_LEN];
    Bool modified;
};

static CEditor g_editor;

static U0 EditorAddLine(const U8 *text, I64 len) {
    if (g_editor.line_count == g_editor.line_cap) {
        I64 cap = g_editor.line_cap ? g_editor.line_cap * 2 : 64;
        U8 **grown = (U8**)MAlloc(cap * (I64)sizeof(U8*));
        MemCpy(grown, g_editor.lines, g_editor.line_count * (I64)sizeof(U8*));
        Free(g_editor.lines);
        g_editor.lines = grown;
        g_editor.line_cap = cap;
    }
    U8 *line = (U8*)MAlloc(len + 1);
    MemCpy(line, text, len);
    line[len] = '\0';
    g_editor.lines[g_editor.line_count++] = line;
}

U0 EditorPrintLines() {
    Print("\033[96m--- %s (%lld lines) ---\033[0m\n",
          g_editor.filepath, (long long)g_editor.line_count);
    for (I64 i = 0; i < g_editor.line_count; ++i) {
        Print("\033[90m%3lld | \033[0m%s\n", (long long)(i + 1), g_editor.lines[i]);
    }
    Print("\033[96m------------------------------\033[0m\n");
}

U0 EditorSave() {
    I64 fd = SysOpen(g_editor.filepath, O_CREAT | O_WRONLY | O_TRUNC);
    I64 err = fd < 0 ? fd : 0;
    I64 total_len = 0;
    for (I64 i = 0; i < g_editor.line_count && err == 0; ++i) {
        I64 len = StrLen(g_editor.lines[i]);
        err = SysWriteAll(fd, g_editor.lines[i], len);
        if (err == 0) err = SysWriteAll(fd, (const U8*)"\n", 1);
        total_len += len + 1;
    }
    if (fd >= 0) SysClose(fd);

    if (err == 0) {
        g_editor.modified = FALSE;
        Print("\033[92m[Saved %lld bytes to '%s']\033[0m\n",
              (long long)total_len, g_editor.filepath);
    } else {
        Print("\033[91m[Error: cannot save '%s': %s]\033[0m\n", g_editor.filepath, KErrStr(err));
        g_last_exit_code = 1;
    }
}

U0 EditorRun(const U8 *path) {
    if (!path || path[0] == '\0') {
        Print("Usage: ed <filename>\n");
        return;
    }

    MemSet(&g_editor, 0, sizeof(CEditor));
    StrNCpy(g_editor.filepath, path, MAX_PATH_LEN - 1);
    g_editor.modified = FALSE;

    I64 fd = SysOpen(path, O_RDONLY);
    if (fd < 0 && fd != -K_ENOENT) {
        Print("ed: %s: %s\n", path, KErrStr(fd));
        g_last_exit_code = 1;
        return;
    }
    if (fd >= 0) {
        I64 len = 0;
        U8 *text = SysReadAll(fd, &len);
        SysClose(fd);
        if (!text || (len > 0 && memchr(text, '\0', (size_t)len))) {
            Print("ed: %s: %s\n", path, text ? "not a text file" : "cannot read the file");
            Free(text);
            g_last_exit_code = 1;
            return;
        }
        for (I64 at = 0; at < len; ) {
            I64 end = at;
            while (end < len && text[end] != '\n') end++;
            EditorAddLine(text + at, end - at);
            at = end + 1;
        }
        Free(text);
    }

    Print("\033[93m=== HolyC Editor ('%s') ===\033[0m\n", g_editor.filepath);
    Print("Commands: 'p' (print), 'a' (append), 'd <n>' (delete), 'w' (save), 'wq' (save & exit), 'q' (exit)\n");

    EditorPrintLines();

    U8 cmd_buf[128];
    while (1) {
        I64 n = TermReadLine(cmd_buf, sizeof(cmd_buf), (const U8*)"\033[93med:\033[0m ");
        if (n < 0) break;
        if (n == 0) continue;

        if (StrCmp(cmd_buf, "q") == 0) {
            if (g_editor.modified) {
                Print("\033[91mFile has unsaved changes! Use 'w' to save, or 'q!' to discard.\033[0m\n");
            } else {
                break;
            }
        } else if (StrCmp(cmd_buf, "q!") == 0) {
            Print("\033[90m[Changes discarded]\033[0m\n");
            break;
        } else if (StrCmp(cmd_buf, "w") == 0) {
            EditorSave();
        } else if (StrCmp(cmd_buf, "wq") == 0 || StrCmp(cmd_buf, "x") == 0) {
            EditorSave();
            if (!g_editor.modified) break; /* not saved: stay, so the text is not lost */
        } else if (StrCmp(cmd_buf, "p") == 0 || StrCmp(cmd_buf, "list") == 0) {
            EditorPrintLines();
        } else if (StrCmp(cmd_buf, "a") == 0) {
            Print("\033[90m[Enter text. Type '.' on an empty line to finish]\033[0m\n");
            while (1) {
                U8 in_line[MAX_LINE_WIDTH];
                char pbuf[32];
                snprintf(pbuf, sizeof(pbuf), "%3lld | ", (long long)(g_editor.line_count + 1));
                I64 in_len = TermReadLine(in_line, sizeof(in_line), (const U8*)pbuf);
                if (in_len < 0 || StrCmp(in_line, ".") == 0) break;
                EditorAddLine(in_line, in_len);
                g_editor.modified = TRUE;
            }
        } else if (cmd_buf[0] == 'd' && cmd_buf[1] == ' ') {
            I64 del_idx = atoll((const char*)&cmd_buf[2]) - 1;
            if (del_idx >= 0 && del_idx < g_editor.line_count) {
                Free(g_editor.lines[del_idx]);
                for (I64 i = del_idx; i < g_editor.line_count - 1; ++i) g_editor.lines[i] = g_editor.lines[i + 1];
                g_editor.line_count--;
                g_editor.modified = TRUE;
                Print("\033[92m[Deleted line %lld]\033[0m\n", (long long)(del_idx + 1));
            } else {
                Print("\033[91mInvalid line number.\033[0m\n");
            }
        } else {
            Print("Commands: p (print), a (append), d <line>, w (save), wq (save & exit), q (exit)\n");
        }
    }
    for (I64 i = 0; i < g_editor.line_count; ++i) Free(g_editor.lines[i]);
    Free(g_editor.lines);
    MemSet(&g_editor, 0, sizeof(CEditor));
}

#endif /* EDITOR_HC */
