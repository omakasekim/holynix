/*
 * HolyC Unix Kernel - System Call Interface (Syscall.HC)
 * Dispatches POSIX-compatible Unix syscalls to the HolyC kernel core.
 */

#ifndef SYSCALL_HC
#define SYSCALL_HC

#include "Types.HC"
#include "VFS.HC"
#include "Task.HC"
#include "Terminal.HC"
#include "GodWords.HC"

/*
 * What the checks here can and cannot do: NULL pointers, negative lengths, bad descriptors and missing
 * permissions are refused. The kernel, the shell and every program share one address space, so a pointer that is
 * not NULL but points nowhere cannot be told from a good one and crashes the whole system.
 */

I64 SysRead(I64 fd, U8 *buf, I64 count) {
    if (g_interrupted) return -K_EINTR;
    if (count < 0) return -K_EINVAL;
    CTask *t = TaskGetCurrent();
    if (t && fd >= 0 && fd < MAX_FDS && t->fd_table[fd] >= 0) return VFSRead(t->fd_table[fd], buf, count);
    if (fd == STDIN_FILENO) return buf ? TermRead(buf, count) : -K_EFAULT;
    return -K_EBADF;
}

I64 SysWrite(I64 fd, const U8 *buf, I64 count) {
    if (g_interrupted) return -K_EINTR;
    if (count < 0) return -K_EINVAL;
    CTask *t = TaskGetCurrent();
    if (t && fd >= 0 && fd < MAX_FDS && t->fd_table[fd] >= 0) return VFSWrite(t->fd_table[fd], buf, count);
    if (fd == STDOUT_FILENO || fd == STDERR_FILENO) return buf ? TermWrite(buf, count) : -K_EFAULT;
    return -K_EBADF;
}

/* Writes all of buf; returns 0, or the error that stopped it. */
I64 SysWriteAll(I64 fd, const U8 *buf, I64 count) {
    while (count > 0) {
        I64 n = SysWrite(fd, buf, count);
        if (n < 0) return n;
        if (n == 0) return -K_EIO;
        buf += n;
        count -= n;
    }
    return 0;
}

/* Set when a command could not write all its output; the shell then stops it and gives status 1. */
static Bool g_out_failed = FALSE;

/* Writes to the command's standard output. The first failure is reported; returns FALSE from then on. */
static Bool ShellOut(const char *text, I64 len) {
    if (g_out_failed) return FALSE;
    I64 err = len > 0 ? SysWriteAll(STDOUT_FILENO, (const U8*)text, len) : 0;
    if (err == 0) return TRUE;
    g_out_failed = TRUE;
    if (err != -K_EINTR && err != -K_EPIPE) {
        Print("holysh: write error: %s\n", err == -K_EAGAIN ? "the pipe is full (16 MiB)" : KErrStr(err));
    }
    return FALSE;
}

/* Prints to the command's standard output, whatever the length. */
static inline U0 ShellPrintOut(const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if (n < (int)sizeof(buf)) {
        ShellOut(buf, n);
        return;
    }
    char *big = (char*)MAlloc((I64)n + 1);
    va_start(ap, fmt);
    vsnprintf(big, (size_t)n + 1, fmt, ap);
    va_end(ap);
    ShellOut(big, n);
    Free(big);
}

U0 GodSpeak(I64 count) {
    if (count <= 0) count = 7;
    ShellPrintOut("God says: \033[93m");
    for (I64 i = 0; i < count && !g_out_failed; ++i) {
        ShellPrintOut("%s%s", GodGetWord(), (i + 1 < count) ? " " : "");
    }
    ShellPrintOut("\033[0m\n");
}

/* Whether standard output is the terminal, not a pipe, a file or a redirected session. */
static Bool ShellStdoutIsTty() {
    I64 fd = TaskGetCurrent()->fd_table[STDOUT_FILENO];
    if (fd >= 0) {
        CVFSInode *node = g_open_files[fd].is_pipe ? NULL : VFSGetInode(g_open_files[fd].inode_num);
        if (!node || StrCmp(node->name, (const U8*)"tty") != 0) return FALSE;
    }
    return isatty(STDOUT_FILENO) != 0;
}

/*
 * Reads everything up to the end of the file into a new heap buffer, which ends with an extra NUL. Returns NULL,
 * with *len set to the error, when a read fails or an endless input (/dev/zero) passes the size of the disk.
 */
U8 *SysReadAll(I64 fd, I64 *len) {
    I64 cap = 4096, got = 0;
    U8 *buf = (U8*)MAlloc(cap);
    while (1) {
        if (got + 1 >= cap) {
            U8 *grown = (U8*)MAlloc(cap * 2);
            MemCpy(grown, buf, got);
            Free(buf);
            buf = grown;
            cap *= 2;
        }
        I64 n = SysRead(fd, buf + got, cap - 1 - got);
        if (n == 0) break;
        if (n > 0) got += n;
        if (n > 0 && got > VFS_MAX_BYTES) n = -K_EFBIG;
        if (n < 0) {
            Free(buf);
            *len = n;
            return NULL;
        }
    }
    buf[got] = '\0';
    *len = got;
    return buf;
}

/* Path lookups check the task's search permission between SysEnter and SysLeave. */
static U0 SysEnter(CTask *t) {
    g_walk_uid = t->uid;
    g_walk_gid = t->gid;
}

static I64 SysLeave(I64 result) {
    g_walk_uid = 0;
    g_walk_gid = 0;
    return result;
}

static I64 SysCheckAccess(CVFSInode *inode, I64 flags, I64 uid, I64 gid) {
    if (!inode) return -K_ENOENT;
    I64 req = 0;
    I64 acc = flags & 3;
    if (acc == O_RDONLY) req = 4;
    else if (acc == O_WRONLY) req = 2;
    else if (acc == O_RDWR) req = 6;
    return ((VFSAccessBits(inode, uid, gid) & req) == req) ? 0 : -K_EACCES;
}

/* Whether the task may add entries to, or take them from, the directory that holds `path`. */
static I64 SysCheckParent(CTask *t, const U8 *path) {
    U8 name[VFS_NAME_MAX + 1];
    I64 parent = VFSResolveParent(path, t->cwd, name);
    if (parent < 0) return parent;
    return ((VFSAccessBits(VFSGetInode(parent), t->uid, t->gid) & 3) == 3) ? 0 : -K_EACCES;
}

/* The same for removing or renaming an existing entry: in a sticky directory (/tmp) only one's own. */
static I64 SysCheckRemove(CTask *t, const U8 *path) {
    I64 inum = VFSResolvePathEx(path, t->cwd, FALSE);
    if (inum < 0) return inum;
    CVFSInode *node = VFSGetInode(inum);
    CVFSInode *parent = VFSGetInode(node->parent_inode);
    if (t->uid == 0) return 0;
    if ((VFSAccessBits(parent, t->uid, t->gid) & 3) != 3) return -K_EACCES;
    if ((parent->permissions & 01000) && node->uid != t->uid && parent->uid != t->uid) return -K_EPERM;
    return 0;
}

static U0 SysOwn(CTask *t, I64 inum) {
    CVFSInode *node = VFSGetInode(inum);
    if (!node) return;
    node->uid = t->uid;
    node->gid = t->gid;
}

I64 SysOpen(const U8 *path, I64 flags) {
    CTask *t = TaskGetCurrent();
    if (!t || !path) return -K_EFAULT;

    I64 pfd = -1;
    for (I64 i = 0; i < MAX_FDS; ++i) {
        if (t->fd_table[i] < 0) {
            pfd = i;
            break;
        }
    }
    if (pfd < 0) return -K_EMFILE;

    SysEnter(t);
    I64 inum = VFSResolvePath(path, t->cwd);
    if (inum >= 0) {
        I64 err = SysCheckAccess(VFSGetInode(inum), flags, t->uid, t->gid);
        if (err < 0) return SysLeave(err);
    } else if (inum == -K_ENOENT && (flags & O_CREAT)) {
        I64 err = SysCheckParent(t, path);
        if (err < 0) return SysLeave(err);
    }
    I64 vfs_fd = VFSOpen(path, t->cwd, flags);
    SysLeave(0);
    if (vfs_fd < 0) return vfs_fd;
    if (inum < 0) SysOwn(t, g_open_files[vfs_fd].inode_num);
    t->fd_table[pfd] = vfs_fd;
    return pfd;
}

I64 SysClose(I64 fd) {
    CTask *t = TaskGetCurrent();
    if (!t || fd < 0 || fd >= MAX_FDS) return -K_EBADF;
    I64 vfs_fd = t->fd_table[fd];
    if (vfs_fd < 0) return -K_EBADF;

    VFSClose(vfs_fd);
    t->fd_table[fd] = -1;
    return 0;
}

I64 SysSeek(I64 fd, I64 offset, I64 whence) {
    CTask *t = TaskGetCurrent();
    if (!t || fd < 0 || fd >= MAX_FDS) return -K_EBADF;
    I64 vfs_fd = t->fd_table[fd];
    if (vfs_fd < 0) return -K_EBADF;
    return VFSSeek(vfs_fd, offset, whence);
}

I64 SysGetPid() {
    CTask *t = TaskGetCurrent();
    return t ? t->pid : 0;
}

I64 SysGetPPid() {
    CTask *t = TaskGetCurrent();
    return t ? t->ppid : 0;
}

I64 SysKill(I64 pid, I64 sig) {
    CTask *t = TaskGetByPid(pid);
    if (!t) return -K_ESRCH;
    if (sig < 0 || sig > K_NSIG) return -K_EINVAL;
    CTask *self = TaskGetCurrent();
    if (self->uid != 0 && self->uid != t->uid) return -K_EPERM;
    if (sig == 0) return 0;
    return TaskKill(pid, sig);
}

I64 SysSleep(I64 ms) {
    if (ms < 0) return -K_EINVAL;
    if (ms == 0) return 0;
    if (ms > 1000LL * 60 * 60 * 24 * 365 * 100) ms = 1000LL * 60 * 60 * 24 * 365 * 100; /* a century */
    CTask *t = TaskGetCurrent();
    if (t) {
        t->state = TASK_SLEEPING;
        t->sleep_until_ms = GetTimestampMs() + ms;
    }
    SleepMs(ms);
    if (t && t->state == TASK_SLEEPING) {
        t->state = TASK_RUNNING;
    }
    return g_interrupted ? -K_EINTR : 0;
}

I64 SysTime() {
    return GetTimestampMs() / 1000;
}

I64 SysPipe(I64 *pipe_fds) {
    CTask *t = TaskGetCurrent();
    if (!t || !pipe_fds) return -K_EFAULT;

    I64 pfd0 = -1, pfd1 = -1;
    for (I64 i = 0; i < MAX_FDS; ++i) {
        if (t->fd_table[i] < 0) {
            if (pfd0 < 0) pfd0 = i;
            else if (pfd1 < 0) { pfd1 = i; break; }
        }
    }
    if (pfd0 < 0 || pfd1 < 0) return -K_EMFILE;

    I64 vfs_pipe[2];
    I64 err = VFSPipe(vfs_pipe);
    if (err < 0) return err;

    t->fd_table[pfd0] = vfs_pipe[0];
    t->fd_table[pfd1] = vfs_pipe[1];
    pipe_fds[0] = pfd0;
    pipe_fds[1] = pfd1;
    return 0;
}

I64 SysMkdir(const U8 *path) {
    CTask *t = TaskGetCurrent();
    if (!t || !path) return -K_EFAULT;
    SysEnter(t);
    if (VFSResolvePathEx(path, t->cwd, FALSE) >= 0) return SysLeave(-K_EEXIST);
    I64 res = SysCheckParent(t, path);
    if (res == 0) {
        res = VFSMkdir(path, t->cwd);
        if (res >= 0) SysOwn(t, res);
    }
    return SysLeave(res < 0 ? res : 0);
}

I64 SysRmdir(const U8 *path) {
    CTask *t = TaskGetCurrent();
    if (!t || !path) return -K_EFAULT;
    SysEnter(t);
    I64 res = SysCheckRemove(t, path);
    if (res == 0) res = VFSRmdir(path, t->cwd);
    return SysLeave(res);
}

I64 SysUnlink(const U8 *path) {
    CTask *t = TaskGetCurrent();
    if (!t || !path) return -K_EFAULT;
    SysEnter(t);
    I64 res = SysCheckRemove(t, path);
    if (res == 0) res = VFSUnlink(path, t->cwd);
    return SysLeave(res);
}

I64 SysRename(const U8 *old_path, const U8 *new_path) {
    CTask *t = TaskGetCurrent();
    if (!t || !old_path || !new_path) return -K_EFAULT;
    SysEnter(t);
    I64 res = SysCheckRemove(t, old_path);
    if (res == 0) {
        res = VFSResolvePathEx(new_path, t->cwd, FALSE) >= 0 ? SysCheckRemove(t, new_path) : SysCheckParent(t, new_path);
    }
    if (res == 0) res = VFSRename(old_path, new_path, t->cwd);
    return SysLeave(res);
}

I64 SysChdir(const U8 *path) {
    CTask *t = TaskGetCurrent();
    if (!t || !path) return -K_EFAULT;
    SysEnter(t);
    I64 inum = SysLeave(VFSResolvePath(path, t->cwd));
    if (inum < 0) return inum;
    CVFSInode *inode = VFSGetInode(inum);
    if (inode->type != VFS_DIRECTORY) return -K_ENOTDIR;
    if (!(VFSAccessBits(inode, t->uid, t->gid) & 1)) return -K_EACCES;
    return VFSPathOf(inum, t->cwd, MAX_PATH_LEN);
}

I64 SysGetCwd(U8 *buf, I64 size) {
    CTask *t = TaskGetCurrent();
    if (!t || !buf) return -K_EFAULT;
    if (size <= 0) return -K_EINVAL;
    if (StrLen(t->cwd) >= size) return -K_ERANGE;
    StrCpy(buf, t->cwd);
    return 0;
}

I64 SysDup2(I64 oldfd, I64 newfd) {
    CTask *t = TaskGetCurrent();
    if (!t || oldfd < 0 || oldfd >= MAX_FDS || newfd < 0 || newfd >= MAX_FDS) return -K_EBADF;
    if (t->fd_table[oldfd] < 0) return -K_EBADF;

    if (oldfd == newfd) return newfd;

    if (t->fd_table[newfd] >= 0) {
        SysClose(newfd);
    }

    t->fd_table[newfd] = t->fd_table[oldfd];
    g_open_files[t->fd_table[oldfd]].ref_count++;
    return newfd;
}

I64 SysChmod(const U8 *path, I64 mode) {
    CTask *t = TaskGetCurrent();
    if (!t || !path) return -K_EFAULT;
    if (mode < 0 || mode > 07777) return -K_EINVAL;
    SysEnter(t);
    I64 inum = VFSResolvePath(path, t->cwd);
    if (inum >= 0) inum = (t->uid == 0 || t->uid == VFSGetInode(inum)->uid) ? VFSChmod(path, t->cwd, mode) : -K_EPERM;
    return SysLeave(inum);
}

/* Only root gives files away; an id of -1 leaves that one as it is. */
I64 SysChown(const U8 *path, I64 uid, I64 gid) {
    CTask *t = TaskGetCurrent();
    if (!t || !path) return -K_EFAULT;
    SysEnter(t);
    I64 inum = VFSResolvePath(path, t->cwd);
    if (inum >= 0) inum = t->uid == 0 ? VFSChown(path, t->cwd, uid, gid) : -K_EPERM;
    return SysLeave(inum);
}

I64 SysSymlink(const U8 *target, const U8 *linkpath) {
    CTask *t = TaskGetCurrent();
    if (!t || !target || !linkpath) return -K_EFAULT;
    SysEnter(t);
    I64 res = VFSResolvePathEx(linkpath, t->cwd, FALSE) >= 0 ? -K_EEXIST : SysCheckParent(t, linkpath);
    if (res == 0) res = VFSSymlink(target, linkpath, t->cwd);
    if (res == 0) SysOwn(t, VFSResolvePathEx(linkpath, t->cwd, FALSE));
    return SysLeave(res);
}

I64 SysReadlink(const U8 *path, U8 *buf, I64 bufsiz) {
    CTask *t = TaskGetCurrent();
    if (!t || !path || !buf) return -K_EFAULT;
    SysEnter(t);
    return SysLeave(VFSReadlink(path, t->cwd, buf, bufsiz));
}

I64 SysStat(const U8 *path, CKernelStat *st) {
    CTask *t = TaskGetCurrent();
    if (!t || !path || !st) return -K_EFAULT;
    SysEnter(t);
    return SysLeave(VFSStat(path, t->cwd, st, TRUE));
}

I64 SysLStat(const U8 *path, CKernelStat *st) {
    CTask *t = TaskGetCurrent();
    if (!t || !path || !st) return -K_EFAULT;
    SysEnter(t);
    return SysLeave(VFSStat(path, t->cwd, st, FALSE));
}

I64 Syscall(I64 sys_num, I64 a1, I64 a2, I64 a3, I64 a4) {
    (U0)a4;
    switch (sys_num) {
        case SYS_EXIT:       TaskExit(a1); return 0;
        case SYS_READ:       return SysRead(a1, (U8*)a2, a3);
        case SYS_WRITE:      return SysWrite(a1, (const U8*)a2, a3);
        case SYS_OPEN:       return SysOpen((const U8*)a1, a2);
        case SYS_CLOSE:      return SysClose(a1);
        case SYS_WAITPID:    return TaskWaitPid(a1, (I64*)a2);
        case SYS_KILL:       return SysKill(a1, a2);
        case SYS_GETPID:     return SysGetPid();
        case SYS_GETPPID:    return SysGetPPid();
        case SYS_SLEEP:      return SysSleep(a1);
        case SYS_TIME:       return SysTime();
        case SYS_PIPE:       return SysPipe((I64*)a1);
        case SYS_SEEK:       return SysSeek(a1, a2, a3);
        case SYS_MKDIR:      return SysMkdir((const U8*)a1);
        case SYS_UNLINK:     return SysUnlink((const U8*)a1);
        case SYS_CHDIR:      return SysChdir((const U8*)a1);
        case SYS_GETCWD:     return SysGetCwd((U8*)a1, a2);
        case SYS_DUP2:       return SysDup2(a1, a2);
        case SYS_CHMOD:      return SysChmod((const U8*)a1, a2);
        case SYS_CHOWN:      return SysChown((const U8*)a1, a2, a3);
        case SYS_SYMLINK:    return SysSymlink((const U8*)a1, (const U8*)a2);
        case SYS_READLINK:   return SysReadlink((const U8*)a1, (U8*)a2, a3);
        case SYS_STAT:
        case SYS_STAT_INODE: return SysStat((const U8*)a1, (CKernelStat*)a2);
        case SYS_RMDIR:      return SysRmdir((const U8*)a1);
        case SYS_RENAME:     return SysRename((const U8*)a1, (const U8*)a2);
        case SYS_YIELD:      TaskYield(); return 0;
        default:
            return -K_ENOSYS; /* SYS_FORK too: there are no separate address spaces to copy */
    }
}

#endif /* SYSCALL_HC */
