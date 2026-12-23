/*
 * HolyC Unix Kernel - Virtual File System (VFS.HC)
 * Inode table, hierarchical path resolution, device nodes, pipes, and file operations.
 *
 * Every function that can fail returns a negative K_E* number. The VFS* functions trust their caller; the Sys*
 * functions in Syscall.HC check the calling task's permissions first.
 */

#ifndef VFS_HC
#define VFS_HC

#include "Types.HC"
#include "RingBuffer.HC"

class CVFSInode {
    I64 inode_num;
    Bool in_use;
    U8 name[VFS_NAME_MAX + 1];
    I64 type;             /* VFS_REGULAR, VFS_DIRECTORY, VFS_CHARDEV, VFS_PIPE, VFS_PROC, VFS_SYMLINK */
    I64 size;
    I64 capacity;
    U8 *data;             /* a regular file's bytes, or a symbolic link's target */
    I64 parent_inode;
    I64 *children;
    I64 num_children;
    I64 children_cap;
    I64 open_count;       /* open file descriptions that refer to this inode */
    Bool unlinked;        /* removed from its directory; freed when the last description closes */
    DeviceReadFn read_fn;
    DeviceWriteFn write_fn;
    I64 permissions;
    I64 uid;
    I64 gid;
    I64 atime;
    I64 mtime;
    I64 ctime;
};

class CFileDesc {
    I64 inode_num;
    I64 offset;
    I64 flags;
    I64 ref_count;
    CRingBuffer *pipe_rb;
    Bool is_pipe;
    Bool pipe_read_end;
};

static CVFSInode g_inodes[MAX_INODES];
static I64 g_inode_count = 0;   /* slots used so far; freed ones below it are taken again */
static I64 g_inodes_used = 0;
static I64 g_vfs_bytes = 0;     /* bytes of file data held */

static CFileDesc g_open_files[MAX_OPEN_FILES];

/*
 * Whose search permission (x on directories) path lookups check. 0 is the kernel itself or root: no check.
 * The Sys* functions set it to the calling task's user for the length of one call.
 */
static I64 g_walk_uid = 0;
static I64 g_walk_gid = 0;

/* The rwx bits (0-7) that user uid/gid has on an inode. */
I64 VFSAccessBits(CVFSInode *node, I64 uid, I64 gid) {
    if (uid == 0) return 7;
    if (uid == node->uid) return (node->permissions >> 6) & 7;
    if (gid == node->gid) return (node->permissions >> 3) & 7;
    return node->permissions & 7;
}

CVFSInode *VFSGetInode(I64 inum) {
    if (inum < 0 || inum >= g_inode_count || !g_inodes[inum].in_use) return NULL;
    return &g_inodes[inum];
}

/* Adds inode inum to the entries of directory parent. */
static U0 VFSAttach(CVFSInode *parent, I64 inum) {
    if (parent->num_children == parent->children_cap) {
        I64 cap = parent->children_cap ? parent->children_cap * 2 : 8;
        I64 *grown = (I64*)MAlloc(cap * (I64)sizeof(I64));
        MemCpy(grown, parent->children, parent->num_children * (I64)sizeof(I64));
        Free(parent->children);
        parent->children = grown;
        parent->children_cap = cap;
    }
    parent->children[parent->num_children++] = inum;
    parent->mtime = GetTimestampMs() / 1000;
}

I64 VFSAllocInode(const U8 *name, I64 type, I64 parent_num) {
    if (!name || name[0] == '\0') return -K_EINVAL;
    if (StrLen(name) > VFS_NAME_MAX) return -K_ENAMETOOLONG;
    CVFSInode *parent = NULL;
    if (g_inode_count > 0) { /* everything but the root lives in a directory */
        parent = VFSGetInode(parent_num);
        if (!parent) return -K_ENOENT;
        if (parent->type != VFS_DIRECTORY) return -K_ENOTDIR;
    }

    I64 inum = -1;
    if (g_inodes_used < g_inode_count) {
        for (I64 i = 1; i < g_inode_count; ++i) {
            if (!g_inodes[i].in_use) { inum = i; break; }
        }
    }
    if (inum < 0) {
        if (g_inode_count >= MAX_INODES) return -K_ENOSPC;
        inum = g_inode_count++;
    }

    CVFSInode *node = &g_inodes[inum];
    MemSet(node, 0, sizeof(CVFSInode));
    node->inode_num = inum;
    node->in_use = TRUE;
    StrNCpy(node->name, name, VFS_NAME_MAX);
    node->type = type;
    node->parent_inode = parent ? parent_num : 0;
    node->permissions = (type == VFS_DIRECTORY) ? 0755 : 0644;
    I64 now_sec = GetTimestampMs() / 1000;
    node->atime = now_sec;
    node->mtime = now_sec;
    node->ctime = now_sec;
    g_inodes_used++;

    if (parent) VFSAttach(parent, inum);
    return inum;
}

static U0 VFSFreeInode(CVFSInode *node) {
    g_vfs_bytes -= node->size;
    Free(node->data);
    Free(node->children);
    MemSet(node, 0, sizeof(CVFSInode)); /* in_use becomes FALSE */
    g_inodes_used--;
}

/* Takes an inode out of its directory; the inode itself stays. */
static U0 VFSDetach(CVFSInode *node) {
    CVFSInode *parent = VFSGetInode(node->parent_inode);
    if (!parent) return;
    for (I64 i = 0; i < parent->num_children; ++i) {
        if (parent->children[i] != node->inode_num) continue;
        for (I64 j = i; j + 1 < parent->num_children; ++j) parent->children[j] = parent->children[j + 1];
        parent->num_children--;
        parent->mtime = GetTimestampMs() / 1000;
        return;
    }
}

/* Removes an inode from its directory and frees it, at once or when its last open description closes. */
static U0 VFSRemoveNode(CVFSInode *node) {
    VFSDetach(node);
    if (node->open_count > 0) node->unlinked = TRUE;
    else VFSFreeInode(node);
}

/* Sets the length of an inode's data; new bytes are zero. Nothing changes on failure. */
static I64 VFSResize(CVFSInode *node, I64 size) {
    if (size < 0) return -K_EINVAL;
    if (size > VFS_MAX_BYTES) return -K_EFBIG;
    if (size - node->size > VFS_MAX_BYTES - g_vfs_bytes) return -K_ENOSPC;
    if (size + 1 > node->capacity) {
        I64 cap = node->size == 0 ? size + 1 : Min(size + size / 2, VFS_MAX_BYTES) + 1;
        U8 *grown = (U8*)MAlloc(cap);
        MemCpy(grown, node->data, node->size);
        Free(node->data);
        node->data = grown;
        node->capacity = cap;
    }
    if (size > node->size) MemSet(node->data + node->size, 0, size - node->size);
    node->data[size] = '\0';
    g_vfs_bytes += size - node->size;
    node->size = size;
    return 0;
}

I64 VFSFindChild(CVFSInode *parent, const U8 *name) {
    if (!parent || parent->type != VFS_DIRECTORY) return -K_ENOTDIR;
    if (StrCmp(name, ".") == 0) return parent->inode_num;
    if (StrCmp(name, "..") == 0) return parent->parent_inode;

    for (I64 i = 0; i < parent->num_children; ++i) {
        CVFSInode *child = VFSGetInode(parent->children[i]);
        if (child && StrCmp(child->name, name) == 0) return child->inode_num;
    }
    return -K_ENOENT;
}

/*
 * Walks `path` from directory `start` (or from the root when it begins with '/'). Symbolic links on the way are
 * followed, relative ones from the directory that holds them; the last component's only when follow_last is set.
 */
static I64 VFSWalk(const U8 *path, I64 start, Bool follow_last) {
    if (!path || path[0] == '\0') return -K_ENOENT;
    if (StrLen(path) >= MAX_PATH_LEN) return -K_ENAMETOOLONG;

    U8 rest[MAX_PATH_LEN];
    StrNCpy(rest, path, MAX_PATH_LEN - 1);
    I64 curr = (rest[0] == '/') ? 0 : start;
    I64 links = 0;
    U8 *p = rest;
    while (1) {
        Bool had_slash = (*p == '/');
        while (*p == '/') p++;
        CVFSInode *dir = VFSGetInode(curr);
        if (!dir) return -K_ENOENT;
        if (!*p) return (had_slash && dir->type != VFS_DIRECTORY) ? -K_ENOTDIR : curr;
        if (dir->type != VFS_DIRECTORY) return -K_ENOTDIR;
        if (!(VFSAccessBits(dir, g_walk_uid, g_walk_gid) & 1)) return -K_EACCES;

        U8 name[VFS_NAME_MAX + 1];
        I64 n = 0;
        while (*p && *p != '/') {
            if (n >= VFS_NAME_MAX) return -K_ENAMETOOLONG;
            name[n++] = *p++;
        }
        name[n] = '\0';

        I64 next = VFSFindChild(dir, name);
        if (next < 0) return next;
        CVFSInode *node = VFSGetInode(next);
        if (node && node->type == VFS_SYMLINK && (*p || follow_last)) {
            if (++links > VFS_MAX_LINKS) return -K_ELOOP;
            U8 joined[MAX_PATH_LEN];
            I64 w = snprintf((char*)joined, sizeof(joined), "%s%s", (const char*)node->data, (const char*)p);
            if (w >= MAX_PATH_LEN) return -K_ENAMETOOLONG;
            MemCpy(rest, joined, w + 1);
            p = rest;
            if (*p == '/') curr = 0;
            continue;
        }
        curr = next;
    }
}

/* The directory that relative paths start from. */
static I64 VFSStartDir(const U8 *path, const U8 *cwd) {
    if (!path || path[0] == '/' || !cwd || cwd[0] != '/') return 0;
    return VFSWalk(cwd, 0, TRUE);
}

I64 VFSResolvePathEx(const U8 *path, const U8 *cwd, Bool follow_symlink) {
    I64 start = VFSStartDir(path, cwd);
    if (start < 0) return start;
    return VFSWalk(path, start, follow_symlink);
}

I64 VFSResolvePath(const U8 *path, const U8 *cwd) {
    return VFSResolvePathEx(path, cwd, TRUE);
}

/* The directory a new entry `path` would go into; its last component is copied to name (VFS_NAME_MAX + 1 bytes). */
I64 VFSResolveParent(const U8 *path, const U8 *cwd, U8 *name) {
    if (!path || path[0] == '\0') return -K_ENOENT;
    I64 len = StrLen(path);
    if (len >= MAX_PATH_LEN) return -K_ENAMETOOLONG;
    U8 dir[MAX_PATH_LEN];
    StrNCpy(dir, path, MAX_PATH_LEN - 1);
    while (len > 1 && dir[len - 1] == '/') dir[--len] = '\0';
    I64 base = len;
    while (base > 0 && dir[base - 1] != '/') base--;
    if (len - base > VFS_NAME_MAX) return -K_ENAMETOOLONG;
    StrNCpy(name, dir + base, VFS_NAME_MAX);
    if (name[0] == '\0' || StrCmp(name, ".") == 0 || StrCmp(name, "..") == 0) return -K_EINVAL;
    dir[base] = '\0'; /* keeps the '/', so a parent that is a file is reported as such */

    I64 parent = VFSStartDir(path, cwd);
    if (parent >= 0 && dir[0]) parent = VFSWalk(dir, parent, TRUE);
    if (parent < 0) return parent;
    CVFSInode *node = VFSGetInode(parent);
    if (!node) return -K_ENOENT;
    return node->type == VFS_DIRECTORY ? parent : -K_ENOTDIR;
}

/* Writes an inode's absolute path to out. */
I64 VFSPathOf(I64 inum, U8 *out, I64 cap) {
    U8 path[MAX_PATH_LEN];
    I64 at = MAX_PATH_LEN - 1;
    path[at] = '\0';
    for (CVFSInode *n = VFSGetInode(inum); n && n->inode_num != 0; n = VFSGetInode(n->parent_inode)) {
        I64 len = StrLen(n->name);
        if (len + 1 > at) return -K_ENAMETOOLONG;
        at -= len;
        MemCpy(path + at, n->name, len);
        path[--at] = '/';
    }
    if (path[at] == '\0') path[--at] = '/';
    if (MAX_PATH_LEN - at > cap) return -K_ENAMETOOLONG;
    MemCpy(out, path + at, MAX_PATH_LEN - at);
    return 0;
}

/* Adds an entry of `type` at path, which must not exist yet. Returns its inode number. */
static I64 VFSCreateNode(const U8 *path, const U8 *cwd, I64 type) {
    if (VFSResolvePathEx(path, cwd, FALSE) >= 0) return -K_EEXIST;
    U8 name[VFS_NAME_MAX + 1];
    I64 parent = VFSResolveParent(path, cwd, name);
    if (parent < 0) return parent;
    return VFSAllocInode(name, type, parent);
}

I64 VFSMkdir(const U8 *path, const U8 *cwd) {
    return VFSCreateNode(path, cwd, VFS_DIRECTORY);
}

/* Creates a regular file, or replaces the contents of an existing one. Returns its inode number. */
I64 VFSCreateFile(const U8 *path, const U8 *cwd, const U8 *content, I64 len) {
    if (!path || len < 0) return -K_EINVAL;
    I64 inum = VFSResolvePath(path, cwd);
    Bool created = FALSE;
    if (inum == -K_ENOENT) {
        if (path[0] && path[StrLen(path) - 1] == '/') return -K_EISDIR;
        inum = VFSCreateNode(path, cwd, VFS_REGULAR);
        if (inum == -K_EEXIST) return -K_ENOENT; /* a symbolic link to nothing */
        created = TRUE;
    }
    if (inum < 0) return inum;
    CVFSInode *node = VFSGetInode(inum);
    if (node->type == VFS_DIRECTORY) return -K_EISDIR;
    if (node->type != VFS_REGULAR) return -K_EINVAL;
    I64 err = VFSResize(node, len);
    if (err < 0) {
        if (created) VFSRemoveNode(node);
        return err;
    }
    if (content) MemCpy(node->data, content, len);
    node->mtime = GetTimestampMs() / 1000;
    return inum;
}

I64 VFSAllocFileDesc() {
    for (I64 i = 0; i < MAX_OPEN_FILES; ++i) {
        if (g_open_files[i].ref_count == 0) {
            MemSet(&g_open_files[i], 0, sizeof(CFileDesc));
            g_open_files[i].ref_count = 1;
            return i;
        }
    }
    return -K_ENFILE;
}

I64 VFSOpen(const U8 *path, const U8 *cwd, I64 flags) {
    I64 access = flags & 3;
    if (access == 3) return -K_EINVAL;
    I64 fd = VFSAllocFileDesc(); /* first, so a full table does not leave a new empty file behind */
    if (fd < 0) return fd;
    CFileDesc *desc = &g_open_files[fd];
    desc->ref_count = 0;

    I64 inum = VFSResolvePath(path, cwd);
    if (inum >= 0) {
        if ((flags & O_CREAT) && (flags & O_EXCL)) return -K_EEXIST;
    } else {
        if (inum != -K_ENOENT || !(flags & O_CREAT)) return inum;
        inum = VFSCreateFile(path, cwd, NULL, 0);
        if (inum < 0) return inum;
    }

    CVFSInode *inode = VFSGetInode(inum);
    if (!inode) return -K_ENOENT;
    if (inode->type == VFS_DIRECTORY && access != O_RDONLY) return -K_EISDIR;
    if ((flags & O_TRUNC) && access != O_RDONLY && inode->type == VFS_REGULAR) {
        VFSResize(inode, 0);
        inode->mtime = GetTimestampMs() / 1000;
    }

    desc->ref_count = 1;
    desc->inode_num = inum;
    desc->flags = flags;
    desc->offset = (flags & O_APPEND) ? inode->size : 0;
    inode->open_count++;
    return fd;
}

U0 VFSClose(I64 fd) {
    if (fd < 0 || fd >= MAX_OPEN_FILES) return;
    CFileDesc *desc = &g_open_files[fd];
    if (desc->ref_count <= 0 || --desc->ref_count > 0) return;
    if (desc->is_pipe) {
        if (desc->pipe_rb && --desc->pipe_rb->ref_count <= 0) RingBufFree(desc->pipe_rb);
        desc->pipe_rb = NULL;
        return;
    }
    CVFSInode *inode = VFSGetInode(desc->inode_num);
    if (inode && --inode->open_count <= 0 && inode->unlinked) VFSFreeInode(inode);
}

static CFileDesc *VFSGetDesc(I64 fd) {
    if (fd < 0 || fd >= MAX_OPEN_FILES || g_open_files[fd].ref_count <= 0) return NULL;
    return &g_open_files[fd];
}

/*
 * Reads up to count bytes; 0 is the end of the file. An empty pipe also gives 0, even while its write end is
 * open: tasks run one after the other, so nobody could fill it while the reader waited.
 */
I64 VFSRead(I64 fd, U8 *buf, I64 count) {
    CFileDesc *desc = VFSGetDesc(fd);
    if (!desc || (desc->flags & 3) == O_WRONLY) return -K_EBADF;
    if (count < 0) return -K_EINVAL;
    if (count == 0) return 0;
    if (!buf) return -K_EFAULT;

    if (desc->is_pipe) return RingBufRead(desc->pipe_rb, buf, count);

    CVFSInode *inode = VFSGetInode(desc->inode_num);
    if (!inode) return -K_EBADF;

    /* Custom read handler for chardev & proc */
    if (inode->read_fn) {
        I64 n = inode->read_fn(inode, buf, count, desc->offset);
        if (n > 0) desc->offset += n;
        return n;
    }
    if (inode->type == VFS_DIRECTORY) return -K_EISDIR;
    if (inode->type != VFS_REGULAR) return -K_EINVAL;

    if (desc->offset >= inode->size) return 0; /* EOF */
    I64 to_read = Min(inode->size - desc->offset, count);
    MemCpy(buf, inode->data + desc->offset, to_read);
    desc->offset += to_read;
    return to_read;
}

/* Writes count bytes, or as many as still fit on the full disk. */
I64 VFSWrite(I64 fd, const U8 *buf, I64 count) {
    CFileDesc *desc = VFSGetDesc(fd);
    if (!desc || (desc->flags & 3) == O_RDONLY) return -K_EBADF;
    if (count < 0) return -K_EINVAL;
    if (count == 0) return 0;
    if (!buf) return -K_EFAULT;

    if (desc->is_pipe) {
        if (desc->pipe_rb->ref_count < 2) return -K_EPIPE; /* the read end was closed */
        /* The reader runs after the writer, so the pipe grows; only a full pipe refuses. */
        if (!RingBufReserve(desc->pipe_rb, count, PIPE_MAX_SIZE)) return -K_EAGAIN;
        return RingBufWrite(desc->pipe_rb, buf, count);
    }

    CVFSInode *inode = VFSGetInode(desc->inode_num);
    if (!inode) return -K_EBADF;

    /* Custom write handler for chardev */
    if (inode->write_fn) {
        I64 n = inode->write_fn(inode, buf, count, desc->offset);
        if (n > 0) desc->offset += n;
        return n;
    }
    if (inode->type != VFS_REGULAR) return -K_EINVAL;

    if (desc->flags & O_APPEND) desc->offset = inode->size; /* another description may have written meanwhile */
    if (desc->offset >= VFS_MAX_BYTES) return -K_EFBIG;
    count = Min(count, VFS_MAX_BYTES - desc->offset);
    I64 end = desc->offset + count;
    if (end > inode->size) {
        I64 free_bytes = VFS_MAX_BYTES - g_vfs_bytes;
        if (end - inode->size > free_bytes) {
            count = inode->size + free_bytes - desc->offset;
            if (count <= 0) return -K_ENOSPC;
            end = desc->offset + count;
        }
        I64 err = VFSResize(inode, end); /* also zero-fills a gap left by a seek past the end */
        if (err < 0) return err;
    }
    MemCpy(inode->data + desc->offset, buf, count);
    desc->offset = end;
    inode->mtime = GetTimestampMs() / 1000;
    return count;
}

I64 VFSSeek(I64 fd, I64 offset, I64 whence) {
    CFileDesc *desc = VFSGetDesc(fd);
    if (!desc) return -K_EBADF;
    if (desc->is_pipe) return -K_ESPIPE;
    CVFSInode *inode = VFSGetInode(desc->inode_num);
    if (!inode) return -K_EBADF;

    I64 base;
    if (whence == VFS_SEEK_SET) base = 0;
    else if (whence == VFS_SEEK_CUR) base = desc->offset;
    else if (whence == VFS_SEEK_END) base = inode->size;
    else return -K_EINVAL;

    if (offset > INT64_MAX - base || base + offset < 0) return -K_EINVAL; /* base is never negative */
    desc->offset = base + offset;
    return desc->offset;
}

/* Removes a file, device or symbolic link (the link itself, not what it points to). */
I64 VFSUnlink(const U8 *path, const U8 *cwd) {
    I64 inum = VFSResolvePathEx(path, cwd, FALSE);
    if (inum < 0) return inum;
    CVFSInode *node = VFSGetInode(inum);
    if (node->type == VFS_DIRECTORY) return -K_EISDIR;
    VFSRemoveNode(node);
    return 0;
}

I64 VFSRmdir(const U8 *path, const U8 *cwd) {
    I64 inum = VFSResolvePathEx(path, cwd, FALSE);
    if (inum < 0) return inum;
    CVFSInode *node = VFSGetInode(inum);
    if (node->type != VFS_DIRECTORY) return -K_ENOTDIR;
    if (inum == 0) return -K_EBUSY;
    if (node->num_children > 0) return -K_ENOTEMPTY;
    VFSRemoveNode(node);
    return 0;
}

/* Moves old_path to new_path, replacing a file (or an empty directory) that is already there. */
I64 VFSRename(const U8 *old_path, const U8 *new_path, const U8 *cwd) {
    I64 inum = VFSResolvePathEx(old_path, cwd, FALSE);
    if (inum < 0) return inum;
    if (inum == 0) return -K_EBUSY;
    CVFSInode *node = VFSGetInode(inum);
    U8 name[VFS_NAME_MAX + 1];
    I64 parent_num = VFSResolveParent(new_path, cwd, name);
    if (parent_num < 0) return parent_num;
    for (I64 up = parent_num; up != 0; up = g_inodes[up].parent_inode) {
        if (up == inum) return -K_EINVAL; /* a directory cannot move into itself */
    }
    I64 existing = VFSFindChild(VFSGetInode(parent_num), name);
    if (existing == inum) return 0;
    if (existing >= 0) {
        CVFSInode *target = VFSGetInode(existing);
        if (target->type == VFS_DIRECTORY && node->type != VFS_DIRECTORY) return -K_EISDIR;
        if (target->type != VFS_DIRECTORY && node->type == VFS_DIRECTORY) return -K_ENOTDIR;
        if (target->num_children > 0) return -K_ENOTEMPTY;
        VFSRemoveNode(target);
    }
    VFSDetach(node);
    VFSAttach(VFSGetInode(parent_num), inum);
    node->parent_inode = parent_num;
    StrNCpy(node->name, name, VFS_NAME_MAX);
    node->ctime = GetTimestampMs() / 1000;
    return 0;
}

I64 VFSPipe(I64 *pipe_fds) {
    if (!pipe_fds) return -K_EFAULT;

    I64 r_fd = VFSAllocFileDesc();
    if (r_fd < 0) return r_fd;
    I64 w_fd = VFSAllocFileDesc();
    if (w_fd < 0) {
        g_open_files[r_fd].ref_count = 0;
        return w_fd;
    }

    CRingBuffer *rb = RingBufCreate(PIPE_BUFFER_SIZE);
    rb->ref_count = 2;

    g_open_files[r_fd].is_pipe = TRUE;
    g_open_files[r_fd].pipe_rb = rb;
    g_open_files[r_fd].pipe_read_end = TRUE;
    g_open_files[r_fd].flags = O_RDONLY;

    g_open_files[w_fd].is_pipe = TRUE;
    g_open_files[w_fd].pipe_rb = rb;
    g_open_files[w_fd].pipe_read_end = FALSE;
    g_open_files[w_fd].flags = O_WRONLY;

    pipe_fds[0] = r_fd;
    pipe_fds[1] = w_fd;
    return 0;
}

I64 VFSSymlink(const U8 *target, const U8 *linkpath, const U8 *cwd) {
    if (!target || !linkpath) return -K_EFAULT;
    if (target[0] == '\0') return -K_ENOENT;
    if (StrLen(target) >= MAX_PATH_LEN) return -K_ENAMETOOLONG;
    I64 inum = VFSCreateNode(linkpath, cwd, VFS_SYMLINK);
    if (inum < 0) return inum;
    CVFSInode *node = VFSGetInode(inum);
    I64 err = VFSResize(node, StrLen(target));
    if (err < 0) {
        VFSRemoveNode(node);
        return err;
    }
    MemCpy(node->data, target, node->size);
    node->permissions = 0777;
    return 0;
}

I64 VFSReadlink(const U8 *path, const U8 *cwd, U8 *buf, I64 bufsiz) {
    if (!path || !buf) return -K_EFAULT;
    if (bufsiz <= 0) return -K_EINVAL;
    I64 inum = VFSResolvePathEx(path, cwd, FALSE);
    if (inum < 0) return inum;

    CVFSInode *node = VFSGetInode(inum);
    if (node->type != VFS_SYMLINK) return -K_EINVAL;

    I64 to_copy = Min(node->size, bufsiz - 1);
    MemCpy(buf, node->data, to_copy);
    buf[to_copy] = '\0';
    return to_copy;
}

I64 VFSChmod(const U8 *path, const U8 *cwd, I64 mode) {
    I64 inum = VFSResolvePath(path, cwd);
    if (inum < 0) return inum;
    CVFSInode *node = VFSGetInode(inum);
    node->permissions = mode & 07777;
    node->ctime = GetTimestampMs() / 1000;
    return 0;
}

I64 VFSChown(const U8 *path, const U8 *cwd, I64 uid, I64 gid) {
    I64 inum = VFSResolvePath(path, cwd);
    if (inum < 0) return inum;
    CVFSInode *node = VFSGetInode(inum);
    if (uid >= 0) node->uid = uid;
    if (gid >= 0) node->gid = gid;
    node->ctime = GetTimestampMs() / 1000;
    return 0;
}

I64 VFSStat(const U8 *path, const U8 *cwd, CKernelStat *st, Bool follow_symlink) {
    if (!path || !st) return -K_EFAULT;
    I64 inum = VFSResolvePathEx(path, cwd, follow_symlink);
    if (inum < 0) return inum;

    CVFSInode *node = VFSGetInode(inum);
    MemSet(st, 0, sizeof(CKernelStat));
    st->st_dev = 1;
    st->st_ino = node->inode_num;
    st->st_mode = node->permissions;
    if (node->type == VFS_DIRECTORY) st->st_mode |= 0040000;
    else if (node->type == VFS_SYMLINK) st->st_mode |= 0120000;
    else if (node->type == VFS_CHARDEV) st->st_mode |= 0020000;
    else if (node->type == VFS_PIPE) st->st_mode |= 0010000;
    else st->st_mode |= 0100000;

    st->st_nlink = 1;
    if (node->type == VFS_DIRECTORY) {
        st->st_nlink = 2;
        for (I64 i = 0; i < node->num_children; ++i) {
            CVFSInode *child = VFSGetInode(node->children[i]);
            if (child && child->type == VFS_DIRECTORY) st->st_nlink++;
        }
    }
    st->st_uid = node->uid;
    st->st_gid = node->gid;
    st->st_size = node->size;
    st->st_atime = node->atime;
    st->st_mtime = node->mtime;
    st->st_ctime = node->ctime;
    return 0;
}

I64 VFSCountFiles(I64 *out_total_bytes, I64 *out_total_lines) {
    I64 count = 0;
    I64 bytes = 0;
    I64 lines = 0;
    for (I64 i = 0; i < g_inode_count; ++i) {
        if (g_inodes[i].in_use && g_inodes[i].type == VFS_REGULAR) {
            count++;
            bytes += g_inodes[i].size;
            for (I64 j = 0; j < g_inodes[i].size; ++j) {
                if (g_inodes[i].data[j] == '\n') lines++;
            }
        }
    }
    if (out_total_bytes) *out_total_bytes = bytes;
    if (out_total_lines) *out_total_lines = lines;
    return count;
}

U0 VFSInit() {
    g_inode_count = 0;
    g_inodes_used = 0;
    g_vfs_bytes = 0;

    /* Inode 0: Root Directory "/" */
    VFSAllocInode("/", VFS_DIRECTORY, 0);

    /* Create Standard Unix Directory Hierarchy */
    VFSMkdir("bin", "/");
    VFSMkdir("dev", "/");
    VFSMkdir("etc", "/");
    VFSMkdir("proc", "/");
    VFSMkdir("root", "/");
    VFSChmod("root", "/", 0700);
    VFSMkdir("home", "/");
    VFSMkdir("home/terry", "/");
    VFSChown("home/terry", "/", 1000, 1000);
    VFSMkdir("home/god", "/");
    VFSChown("home/god", "/", 777, 777);
    VFSMkdir("tmp", "/");
    VFSChmod("tmp", "/", 01777);
    VFSMkdir("var", "/");
}

#endif /* VFS_HC */
