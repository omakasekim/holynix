/*
 * HolyC Unix Kernel - Disk Image (Disk.HC)
 * Keeps the RAM file system across restarts: holy_unix --disk FILE loads FILE at boot (or starts it when it does
 * not exist) and `sync` and a normal exit write the whole tree back to it.
 *
 * Layout, integers little-endian: magic "HNXDISK1", U64 length of the records, U64 FNV-1a of the records, then
 * one record per file, directory and symbolic link, parents first:
 *   U8 type, U32 mode, U32 uid, U32 gid, U64 mtime, U32 path length, U64 data length, path, data
 * /dev and /proc are made anew at every boot and are not stored.
 */

#ifndef DISK_HC
#define DISK_HC

#include "Types.HC"
#include "VFS.HC"

#define DISK_MAGIC      "HNXDISK1"
#define DISK_HEADER     24
#define DISK_RECORD     33
/* The largest valid image: all file data plus every inode with the longest path */
#define DISK_MAX_BYTES  (VFS_MAX_BYTES + (I64)MAX_INODES * (DISK_RECORD + 2 * MAX_PATH_LEN))

static const char *g_disk_path = NULL; /* the image on the host, or NULL when nothing is kept */

class CDiskBuf {
    U8 *data;
    I64 len;
    I64 cap;
};

static U0 DiskPut(CDiskBuf *b, const U0 *src, I64 n) {
    if (b->len + n > b->cap) {
        I64 cap = Max(b->cap * 2, b->len + n);
        U8 *grown = (U8*)MAlloc(cap);
        MemCpy(grown, b->data, b->len);
        Free(b->data);
        b->data = grown;
        b->cap = cap;
    }
    MemCpy(b->data + b->len, src, n);
    b->len += n;
}

static U0 DiskPutInt(CDiskBuf *b, U64 v, I64 bytes) {
    U8 raw[8];
    for (I64 i = 0; i < bytes; ++i) raw[i] = (U8)(v >> (8 * i));
    DiskPut(b, raw, bytes);
}

static U64 DiskGetInt(const U8 *p, I64 bytes) {
    U64 v = 0;
    for (I64 i = bytes - 1; i >= 0; --i) v = (v << 8) | p[i];
    return v;
}

static U64 DiskHash(const U8 *p, I64 n) {
    U64 h = 0xcbf29ce484222325ULL;
    for (I64 i = 0; i < n; ++i) h = (h ^ p[i]) * 0x100000001b3ULL;
    return h;
}

static Bool DiskIsStored(CVFSInode *node) {
    if (node->parent_inode == 0 && (StrCmp(node->name, "dev") == 0 || StrCmp(node->name, "proc") == 0)) return FALSE;
    return node->type == VFS_REGULAR || node->type == VFS_DIRECTORY || node->type == VFS_SYMLINK;
}

/* Adds the entries of a directory. Returns 0, or -K_ENAMETOOLONG for a path that could not be loaded again. */
static I64 DiskPutTree(CDiskBuf *b, CVFSInode *dir) {
    for (I64 i = 0; i < dir->num_children; ++i) {
        CVFSInode *node = VFSGetInode(dir->children[i]);
        if (!node || !DiskIsStored(node)) continue;
        U8 path[MAX_PATH_LEN];
        I64 err = VFSPathOf(node->inode_num, path, sizeof(path));
        if (err < 0) return err;
        DiskPutInt(b, (U64)node->type, 1);
        DiskPutInt(b, (U64)node->permissions, 4);
        DiskPutInt(b, (U64)node->uid, 4);
        DiskPutInt(b, (U64)node->gid, 4);
        DiskPutInt(b, (U64)node->mtime, 8);
        DiskPutInt(b, (U64)StrLen(path), 4);
        DiskPutInt(b, (U64)node->size, 8);
        DiskPut(b, path, StrLen(path));
        DiskPut(b, node->data, node->size);
        if (node->type == VFS_DIRECTORY) {
            err = DiskPutTree(b, node);
            if (err < 0) return err;
        }
    }
    return 0;
}

/*
 * Writes the tree to a new file next to the image and renames it over the image, so a crash or a full host disk
 * leaves the old image whole. Returns 0, or -1 with the reason in err.
 */
I64 DiskSave(const char *host_path, char *err, I64 err_len) {
    CDiskBuf b;
    MemSet(&b, 0, sizeof(b));
    DiskPut(&b, DISK_MAGIC, 8);
    DiskPutInt(&b, 0, 8);
    DiskPutInt(&b, 0, 8);
    I64 res = DiskPutTree(&b, VFSGetInode(0));
    if (res < 0) {
        snprintf(err, err_len, "%s", KErrStr(res));
        Free(b.data);
        return -1;
    }
    I64 total = b.len;
    U64 hash = DiskHash(b.data + DISK_HEADER, total - DISK_HEADER);
    b.len = 8;
    DiskPutInt(&b, (U64)(total - DISK_HEADER), 8);
    DiskPutInt(&b, hash, 8);

    char tmp[4096];
    I64 w = snprintf(tmp, sizeof(tmp), "%s.tmp.%lld", host_path, (long long)getpid());
    if (w >= (I64)sizeof(tmp)) {
        snprintf(err, err_len, "%s", KErrStr(K_ENAMETOOLONG));
        Free(b.data);
        return -1;
    }
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    Bool ok = fd >= 0;
    for (I64 off = 0; ok && off < total; ) {
        ssize_t n = write(fd, b.data + off, (size_t)(total - off));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) ok = FALSE;
        else off += n;
    }
    if (ok && fsync(fd) != 0) ok = FALSE;
    int saved = errno;
    if (fd >= 0 && close(fd) != 0 && ok) { ok = FALSE; saved = errno; }
    if (ok && rename(tmp, host_path) != 0) { ok = FALSE; saved = errno; }
    if (!ok) {
        snprintf(err, err_len, "%s", strerror(saved));
        if (fd >= 0) unlink(tmp);
    }
    Free(b.data);
    return ok ? 0 : -1;
}

/* Checks one record at p with `left` bytes remaining. Returns its length, or -1. */
static I64 DiskCheckRecord(const U8 *p, I64 left) {
    if (left < DISK_RECORD) return -1;
    I64 type = p[0];
    U64 path_len = DiskGetInt(p + 21, 4);
    U64 size = DiskGetInt(p + 25, 8);
    if (type != VFS_REGULAR && type != VFS_DIRECTORY && type != VFS_SYMLINK) return -1;
    if (path_len < 2 || path_len >= MAX_PATH_LEN || size > (U64)VFS_MAX_BYTES) return -1;
    if (type == VFS_DIRECTORY && size != 0) return -1;
    if (type == VFS_SYMLINK && (size == 0 || size >= MAX_PATH_LEN)) return -1;
    if (DiskGetInt(p + 1, 4) > 07777) return -1;
    I64 len = DISK_RECORD + (I64)path_len + (I64)size;
    if (len > left || p[DISK_RECORD] != '/') return -1;
    if (memchr(p + DISK_RECORD, '\0', (size_t)path_len)) return -1;
    for (U64 i = 0; i < path_len; ) { /* no empty, . or .. component: DiskSave never writes one */
        U64 n = 0;
        const U8 *part = p + DISK_RECORD + i + 1;
        while (i + 1 + n < path_len && part[n] != '/') n++;
        if (n == 0 || (part[0] == '.' && (n == 1 || (n == 2 && part[1] == '.')))) return -1;
        i += n + 1;
    }
    if (type == VFS_SYMLINK && memchr(p + DISK_RECORD + path_len, '\0', (size_t)size)) return -1;
    return len;
}

static U0 DiskRemoveTree(CVFSInode *dir) {
    for (I64 i = dir->num_children - 1; i >= 0; --i) {
        CVFSInode *node = VFSGetInode(dir->children[i]);
        if (!node || !DiskIsStored(node)) continue;
        if (node->type == VFS_DIRECTORY) DiskRemoveTree(node);
        VFSRemoveNode(node);
    }
}

/*
 * Replaces the tree made at boot by the one in the image. Returns 1 when loaded, 0 when there is no image yet,
 * -1 with the reason in err when it is damaged; the image file is never changed here.
 */
I64 DiskLoad(const char *host_path, char *err, I64 err_len) {
    int fd = open(host_path, O_RDONLY);
    if (fd < 0) {
        if (errno == ENOENT) return 0;
        snprintf(err, err_len, "%s", strerror(errno));
        return -1;
    }
    off_t end = lseek(fd, 0, SEEK_END);
    if (end < DISK_HEADER || end > DISK_MAX_BYTES || lseek(fd, 0, SEEK_SET) != 0) {
        close(fd);
        snprintf(err, err_len, "not a HolyNix disk image");
        return -1;
    }
    U8 *img = (U8*)MAlloc(end);
    I64 got = 0;
    while (got < end) {
        ssize_t n = read(fd, img + got, (size_t)(end - got));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        got += n;
    }
    close(fd);

    const char *why = NULL;
    I64 body = end - DISK_HEADER;
    const U8 *rec = img + DISK_HEADER;
    if (got < end) why = "cannot read the whole image";
    else if (MemCmp(img, DISK_MAGIC, 8) != 0) why = "not a HolyNix disk image";
    else if (DiskGetInt(img + 8, 8) != (U64)body) why = "the image is cut short or has extra bytes";
    else if (DiskGetInt(img + 16, 8) != DiskHash(rec, body)) why = "the image is damaged (wrong checksum)";
    for (I64 off = 0; !why && off < body; ) {
        I64 n = DiskCheckRecord(rec + off, body - off);
        if (n < 0) why = "the image is damaged (bad record)";
        else off += n;
    }
    if (!why) {
        DiskRemoveTree(VFSGetInode(0));
        for (I64 off = 0; !why && off < body; ) {
            const U8 *p = rec + off;
            I64 path_len = (I64)DiskGetInt(p + 21, 4);
            I64 size = (I64)DiskGetInt(p + 25, 8);
            U8 path[MAX_PATH_LEN];
            MemCpy(path, p + DISK_RECORD, path_len);
            path[path_len] = '\0';
            const U8 *data = p + DISK_RECORD + path_len;
            I64 inum = VFSCreateNode(path, "/", p[0]);
            if (inum >= 0) {
                CVFSInode *node = VFSGetInode(inum);
                if (VFSResize(node, size) < 0) why = "the image holds more than the file system can";
                else MemCpy(node->data, data, size);
                node->permissions = (I64)DiskGetInt(p + 1, 4);
                node->uid = (I64)DiskGetInt(p + 5, 4);
                node->gid = (I64)DiskGetInt(p + 9, 4);
                node->mtime = (I64)DiskGetInt(p + 13, 8);
            } else {
                why = "the image is damaged (a path that cannot be made)";
            }
            off += DISK_RECORD + path_len + size;
        }
    }
    Free(img);
    if (why) {
        snprintf(err, err_len, "%s", why);
        return -1;
    }
    return 1;
}

#endif /* DISK_HC */
