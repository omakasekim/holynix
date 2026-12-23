/*
 * HolyC Unix Kernel - Core Types and Constants (Types.HC)
 * "Simplicity is the ultimate sophistication." - Terry A. Davis
 */

#ifndef TYPES_HC
#define TYPES_HC

/* System Version */
#define HOLYNIX_VERSION        "0.3.1"
#define HOLYNIX_KERNEL_RELEASE "0.3.1-holyc"

/* System Limits */
#define MAX_TASKS          64
#define MAX_FDS            32
#define MAX_PATH_LEN       1024   /* a path, with its terminating NUL */
#define VFS_NAME_MAX       255    /* one path component */
#define VFS_MAX_LINKS      40     /* symbolic links followed in one lookup */
#define VFS_MAX_BYTES      (64LL * 1024 * 1024)  /* file data the RAM file system holds */
#define MAX_INODES         4096
#define MAX_OPEN_FILES     128
#define PIPE_BUFFER_SIZE   4096                  /* a pipe's first allocation ... */
#define PIPE_MAX_SIZE      (16LL * 1024 * 1024)  /* ... and the most it grows to */
#define DMESG_BUFFER_SIZE  8192

/* Task / Process States */
#define TASK_UNUSED        0
#define TASK_READY         1
#define TASK_RUNNING       2
#define TASK_SLEEPING      3
#define TASK_ZOMBIE        4
#define TASK_STOPPED       5

/* File System Node Types */
#define VFS_REGULAR        1
#define VFS_DIRECTORY      2
#define VFS_CHARDEV        3
#define VFS_PIPE           4
#define VFS_PROC           5
#define VFS_SYMLINK        6

/* File Open Flags */
#ifndef O_RDONLY
#define O_RDONLY           0x0000
#endif
#ifndef O_WRONLY
#define O_WRONLY           0x0001
#endif
#ifndef O_RDWR
#define O_RDWR             0x0002
#endif
#ifndef O_CREAT
#define O_CREAT            0x0100
#endif
#ifndef O_TRUNC
#define O_TRUNC            0x0200
#endif
#ifndef O_APPEND
#define O_APPEND           0x0400
#endif
#ifndef O_EXCL
#define O_EXCL             0x0800
#endif

/* Linux / POSIX Errno Constants */
#define K_EPERM            1
#define K_ENOENT           2
#define K_ESRCH            3
#define K_EINTR            4
#define K_EIO              5
#define K_EBADF            9
#define K_ECHILD           10
#define K_EAGAIN           11
#define K_ENOMEM           12
#define K_EACCES           13
#define K_EFAULT           14
#define K_EBUSY            16
#define K_EEXIST           17
#define K_ENODEV           19
#define K_ENOTDIR          20
#define K_EISDIR           21
#define K_EINVAL           22
#define K_ENFILE           23
#define K_EMFILE           24
#define K_EFBIG            27
#define K_ENOSPC           28
#define K_ESPIPE           29
#define K_EPIPE            32
#define K_ERANGE           34
#define K_ENAMETOOLONG     36
#define K_ENOSYS           38
#define K_ENOTEMPTY        39
#define K_ELOOP            40

/* Seek Whence */
#define VFS_SEEK_SET       0
#define VFS_SEEK_CUR       1
#define VFS_SEEK_END       2

/* Standard Signals */
#define SIGHUP             1
#define SIGINT             2
#define SIGQUIT            3
#define SIGKILL            9
#define SIGSEGV            11
#define SIGPIPE            13
#define SIGALRM            14
#define SIGTERM            15

/* Job-control signals have different host numbers on macOS; these are the Linux ones. */
#define K_SIGCHLD          17
#define K_SIGCONT          18
#define K_SIGSTOP          19
#define K_SIGTSTP          20
#define K_NSIG             64

/* Unix System Call Numbers */
#define SYS_EXIT           1
#define SYS_FORK           2
#define SYS_READ           3
#define SYS_WRITE          4
#define SYS_OPEN           5
#define SYS_CLOSE          6
#define SYS_WAITPID        7
#define SYS_KILL           8
#define SYS_GETPID         9
#define SYS_GETPPID        10
#define SYS_SLEEP          11
#define SYS_TIME           12
#define SYS_PIPE           13
#define SYS_SEEK           14
#define SYS_STAT           15
#define SYS_MKDIR          16
#define SYS_UNLINK         17
#define SYS_CHDIR          18
#define SYS_GETCWD         19
#define SYS_DUP2           20
#define SYS_YIELD          21
#define SYS_CHMOD          22
#define SYS_CHOWN          23
#define SYS_SYMLINK        24
#define SYS_READLINK       25
#define SYS_STAT_INODE     26
#define SYS_RMDIR          27
#define SYS_RENAME         28

/* Standard File Descriptors */
#define STDIN_FILENO       0
#define STDOUT_FILENO      1
#define STDERR_FILENO      2

/* Kernel Stat Structure */
#ifdef st_atime
#undef st_atime
#endif
#ifdef st_mtime
#undef st_mtime
#endif
#ifdef st_ctime
#undef st_ctime
#endif
class CKernelStat {
    I64 st_dev;
    I64 st_ino;
    I64 st_mode;
    I64 st_nlink;
    I64 st_uid;
    I64 st_gid;
    I64 st_rdev;
    I64 st_size;
    I64 st_atime;
    I64 st_mtime;
    I64 st_ctime;
};

/* Forward Declarations of Kernel Structures */
class CVFSInode;
class CFileDesc;
class CTask;
class CRingBuffer;

/* Function pointer types */
typedef I64 (*DeviceReadFn)(CVFSInode *inode, U8 *buf, I64 count, I64 offset);
typedef I64 (*DeviceWriteFn)(CVFSInode *inode, const U8 *buf, I64 count, I64 offset);
typedef I64 (*TaskEntryFn)(U0 *arg);

/* Set by Ctrl+C while a command runs; system calls and the shell's loops then stop with -K_EINTR. */
static volatile sig_atomic_t g_interrupted = 0;

/* The message for a (positive or negative) K_E* number. */
static const char *KErrStr(I64 err) {
    switch (err < 0 ? -err : err) {
        case K_EPERM:        return "Operation not permitted";
        case K_ENOENT:       return "No such file or directory";
        case K_ESRCH:        return "No such process";
        case K_EINTR:        return "Interrupted";
        case K_EIO:          return "Input/output error";
        case K_EBADF:        return "Bad file descriptor";
        case K_ECHILD:       return "No child processes";
        case K_EAGAIN:       return "Resource temporarily unavailable";
        case K_ENOMEM:       return "Cannot allocate memory";
        case K_EACCES:       return "Permission denied";
        case K_EFAULT:       return "Bad address";
        case K_EBUSY:        return "Device or resource busy";
        case K_EEXIST:       return "File exists";
        case K_ENODEV:       return "No such device";
        case K_ENOTDIR:      return "Not a directory";
        case K_EISDIR:       return "Is a directory";
        case K_EINVAL:       return "Invalid argument";
        case K_ENFILE:       return "Too many open files in system";
        case K_EMFILE:       return "Too many open files";
        case K_EFBIG:        return "File too large";
        case K_ENOSPC:       return "No space left on device";
        case K_ESPIPE:       return "Illegal seek";
        case K_EPIPE:        return "Broken pipe";
        case K_ERANGE:       return "Result too large";
        case K_ENAMETOOLONG: return "File name too long";
        case K_ENOSYS:       return "Function not implemented";
        case K_ENOTEMPTY:    return "Directory not empty";
        case K_ELOOP:        return "Too many levels of symbolic links";
        default:             return "Unknown error";
    }
}

/* snprintf at buf + at in a buffer of cap bytes. Returns the characters added; text that does not fit is cut. */
I64 BufPrint(char *buf, I64 at, I64 cap, const char *fmt, ...) {
    if (at < 0 || at >= cap) return 0;
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf + at, (size_t)(cap - at), fmt, ap);
    va_end(ap);
    return n < 0 ? 0 : Min((I64)n, cap - 1 - at);
}

#endif /* TYPES_HC */
