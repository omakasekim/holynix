/*
 * HolyC Unix Kernel - POSIX USTAR Tar Archiver (Tar.HC)
 * In-kernel tar archive creation, inspection, and extraction for VFS trees.
 * Archives hold regular files and directories; other member types (links, devices) are skipped when extracting.
 */

#ifndef TAR_HC
#define TAR_HC

#include "Types.HC"
#include "VFS.HC"
#include "Syscall.HC"

#define TAR_BLOCK_SIZE 512

class CTarHeader {
    char name[100];
    char mode[8];
    char uid[8];
    char gid[8];
    char size[12];
    char mtime[12];
    char chksum[8];
    char typeflag;
    char linkname[100];
    char magic[6];
    char version[2];
    char uname[32];
    char gname[32];
    char devmajor[8];
    char devminor[8];
    char prefix[155];
    char pad[12];
};

static U32 TarComputeChecksum(const CTarHeader *hdr) {
    const U8 *raw = (const U8*)hdr;
    U32 sum = 0;
    for (I64 i = 0; i < TAR_BLOCK_SIZE; ++i) {
        if (i >= 148 && i < 156) {
            sum += ' '; /* Checksum field is treated as 8 spaces during calculation */
        } else {
            sum += raw[i];
        }
    }
    return sum;
}

/* Parse a NUL- or space-terminated octal field of at most `len` bytes. */
static Bool TarParseOctal(const char *field, I64 len, U64 *out) {
    U64 v = 0;
    I64 i = 0;
    while (i < len && field[i] == ' ') ++i;
    I64 digits = 0;
    for (; i < len && field[i] >= '0' && field[i] <= '7'; ++i, ++digits) {
        if (v > (0x7FFFFFFFFFFFFFFFULL >> 3)) return FALSE;
        v = (v << 3) | (U64)(field[i] - '0');
    }
    if (digits == 0) return FALSE;
    for (; i < len; ++i) {
        if (field[i] != ' ' && field[i] != '\0') return FALSE;
    }
    *out = v;
    return TRUE;
}

/* A header is valid when its stored checksum matches and its size field parses. */
static Bool TarHeaderValid(const CTarHeader *hdr, U64 *size_out) {
    U64 stored = 0;
    if (!TarParseOctal(hdr->chksum, sizeof(hdr->chksum), &stored)) return FALSE;
    if (stored != TarComputeChecksum(hdr)) return FALSE;
    return TarParseOctal(hdr->size, sizeof(hdr->size), size_out);
}

/* Copy the member name (ustar prefix + name) into out, always NUL-terminated. */
static U0 TarMemberName(const CTarHeader *hdr, char *out, I64 out_len) {
    char name[101];
    char prefix[156];
    memcpy(name, hdr->name, 100);
    name[100] = '\0';
    memcpy(prefix, hdr->prefix, 155);
    prefix[155] = '\0';
    if (memcmp(hdr->magic, "ustar", 5) == 0 && prefix[0])
        snprintf(out, out_len, "%s/%s", prefix, name);
    else
        snprintf(out, out_len, "%s", name);
}

/* Drop leading '/', './' and '../' components, as GNU tar does when archiving. */
static const char *TarStripLeading(const char *p) {
    while (1) {
        if (*p == '/') { ++p; continue; }
        if (p[0] == '.' && p[1] == '/') { p += 2; continue; }
        if (p[0] == '.' && p[1] == '.' && (p[2] == '/' || p[2] == '\0')) { p += (p[2] == '/') ? 3 : 2; continue; }
        return p;
    }
}

/* True if any path component is "..". */
static Bool TarHasDotDot(const char *p) {
    while (*p) {
        if (p[0] == '.' && p[1] == '.' && (p[2] == '/' || p[2] == '\0')) return TRUE;
        while (*p && *p != '/') ++p;
        while (*p == '/') ++p;
    }
    return FALSE;
}

/* Appends one file or directory, and what is inside it, to an open archive. Returns 0 or a negative error. */
static I64 TarAppend(I64 tar_fd, I64 tar_inum, const char *src_path) {
    I64 inum = VFSResolvePath((const U8*)src_path, TaskGetCurrent()->cwd);
    CVFSInode *node = VFSGetInode(inum);
    if (!node) return inum;
    if (inum == tar_inum) return 0; /* the archive itself */
    Bool is_dir = node->type == VFS_DIRECTORY;
    if (!is_dir && node->type != VFS_REGULAR) return -K_EINVAL;

    I64 src_fd = SysOpen((const U8*)src_path, O_RDONLY); /* also checks the permissions */
    if (src_fd < 0) return src_fd;

    CTarHeader hdr;
    MemSet(&hdr, 0, sizeof(hdr));
    char rel[MAX_PATH_LEN];
    I64 w = snprintf(rel, sizeof(rel), "%s%s", TarStripLeading(src_path), is_dir ? "/" : "");
    Bool root = strcmp(rel, "/") == 0 || strcmp(rel, "./") == 0; /* only its entries have names */
    I64 err = 0;
    if (w >= MAX_PATH_LEN) err = -K_ENAMETOOLONG;
    else if (!root && TarHasDotDot(rel)) err = -K_EINVAL;
    if (err == 0 && strlen(rel) > sizeof(hdr.name)) {
        /* ustar keeps long names in two parts, split at a '/' */
        const char *cut = strchr(rel + strlen(rel) - sizeof(hdr.name) - 1, '/');
        if (!cut || cut == rel || cut[1] == '\0' || cut - rel > (I64)sizeof(hdr.prefix)) err = -K_ENAMETOOLONG;
        else {
            memcpy(hdr.prefix, rel, cut - rel);
            memcpy(hdr.name, cut + 1, strlen(cut + 1));
        }
    } else if (err == 0) {
        memcpy(hdr.name, rel, strlen(rel));
    }
    I64 size = is_dir ? 0 : node->size;
    snprintf(hdr.mode, sizeof(hdr.mode), "%07o", (unsigned int)(node->permissions & 0777));
    snprintf(hdr.uid, sizeof(hdr.uid), "%07o", (unsigned int)(node->uid & 07777777));
    snprintf(hdr.gid, sizeof(hdr.gid), "%07o", (unsigned int)(node->gid & 07777777));
    snprintf(hdr.size, sizeof(hdr.size), "%011llo", (unsigned long long)size);
    snprintf(hdr.mtime, sizeof(hdr.mtime), "%011llo", (unsigned long long)node->mtime & 077777777777ULL);
    hdr.typeflag = is_dir ? '5' : '0';
    memcpy(hdr.magic, "ustar", 5);
    memcpy(hdr.version, "00", 2);
    const char *owner = node->uid == 0 ? "root" : node->uid == 777 ? "god" : "terry";
    memcpy(hdr.uname, owner, strlen(owner));
    memcpy(hdr.gname, owner, strlen(owner));
    snprintf(hdr.chksum, sizeof(hdr.chksum), "%06o", TarComputeChecksum(&hdr));
    hdr.chksum[7] = ' ';

    if (err == 0 && !root) err = SysWriteAll(tar_fd, (const U8*)&hdr, TAR_BLOCK_SIZE);
    U8 block[TAR_BLOCK_SIZE];
    while (err == 0 && size > 0) {
        MemSet(block, 0, TAR_BLOCK_SIZE);
        I64 n = SysRead(src_fd, block, Min(size, TAR_BLOCK_SIZE));
        if (n <= 0) err = n < 0 ? n : -K_EIO;
        else err = SysWriteAll(tar_fd, block, TAR_BLOCK_SIZE);
        size -= n;
    }
    SysClose(src_fd);

    for (I64 i = 0; is_dir && err == 0 && i < node->num_children; ++i) {
        CVFSInode *child = VFSGetInode(node->children[i]);
        if (child->type != VFS_REGULAR && child->type != VFS_DIRECTORY) continue;
        char path[MAX_PATH_LEN];
        I64 len = snprintf(path, sizeof(path), "%s%s%s", src_path,
                           src_path[strlen(src_path) - 1] == '/' ? "" : "/", (const char*)child->name);
        err = len >= MAX_PATH_LEN ? -K_ENAMETOOLONG : TarAppend(tar_fd, tar_inum, path);
    }
    return err;
}

/* Creates a tar archive of files and directories. Returns 0 or a negative error; a failed archive is removed. */
I64 TarCreate(const char *tar_path, const char **sources, I64 count) {
    if (!tar_path || !sources || count <= 0) return -K_EINVAL;
    for (I64 i = 0; i < count; ++i) { /* before the archive is made, so a typo does not empty an old one */
        CKernelStat st;
        I64 err = SysStat((const U8*)sources[i], &st);
        if (err < 0) return err;
    }
    I64 same = VFSResolvePath((const U8*)tar_path, TaskGetCurrent()->cwd);
    for (I64 i = 0; same >= 0 && i < count; ++i) {
        if (VFSResolvePath((const U8*)sources[i], TaskGetCurrent()->cwd) == same) return -K_EINVAL;
    }
    I64 tar_fd = SysOpen((const U8*)tar_path, O_CREAT | O_WRONLY | O_TRUNC);
    if (tar_fd < 0) return tar_fd;
    I64 tar_inum = VFSResolvePath((const U8*)tar_path, TaskGetCurrent()->cwd);

    I64 err = 0;
    for (I64 i = 0; i < count && err == 0; ++i) err = TarAppend(tar_fd, tar_inum, sources[i]);

    /* Two 512-byte zero blocks end the archive */
    U8 block[TAR_BLOCK_SIZE];
    MemSet(block, 0, TAR_BLOCK_SIZE);
    if (err == 0) err = SysWriteAll(tar_fd, block, TAR_BLOCK_SIZE);
    if (err == 0) err = SysWriteAll(tar_fd, block, TAR_BLOCK_SIZE);
    SysClose(tar_fd);
    if (err < 0) SysUnlink((const U8*)tar_path);
    return err;
}

/* List contents of a tar archive */
I64 TarListFd(const char *tar_path, I64 out_fd, char *out_buf, I64 max_len) {
    /* With out_fd >= 0 each line is written there at once, so an archive of any length is listed whole */
    if (!tar_path || !out_buf || max_len <= 0) return -1;

    I64 tar_fd = SysOpen((const U8*)tar_path, O_RDONLY);
    if (tar_fd < 0) {
        snprintf(out_buf, max_len, "tar: cannot open '%s'\n", tar_path);
        return -1;
    }

    I64 offset = 0;
    out_buf[0] = '\0';
    CTarHeader hdr;

    while (1) {
        I64 n = SysRead(tar_fd, (U8*)&hdr, TAR_BLOCK_SIZE);
        if (n > 0 && n < TAR_BLOCK_SIZE) {
            SysClose(tar_fd);
            snprintf(out_buf + offset, max_len - offset, "tar: truncated header block\n");
            return -1;
        }
        if (n < TAR_BLOCK_SIZE) break;
        if (hdr.name[0] == '\0') break; /* End of archive marker */

        U64 size = 0;
        if (!TarHeaderValid(&hdr, &size)) {
            SysClose(tar_fd);
            snprintf(out_buf + offset, max_len - offset, "tar: invalid header checksum\n");
            return -1;
        }
        char member[MAX_PATH_LEN];
        TarMemberName(&hdr, member, sizeof(member));
        char uname[33];
        memcpy(uname, hdr.uname, 32);
        uname[32] = '\0';

        offset += BufPrint(out_buf, offset, max_len,
                           "%-10s %8llu %s %s\n",
                           (hdr.typeflag == '5') ? "drwxr-xr-x" : "-rw-r--r--",
                           (unsigned long long)size,
                           uname[0] ? uname : "terry",
                           member);
        if (offset >= max_len) offset = max_len - 1;
        if (out_fd >= 0) {
            I64 err = SysWriteAll(out_fd, (const U8*)out_buf, offset);
            offset = 0;
            out_buf[0] = '\0';
            if (err < 0) break;
        } else if (offset >= max_len - 128) break;

        /* Skip file data blocks */
        if (size > (U64)VFS_MAX_BYTES) break; /* longer than any archive here: nothing follows */
        U64 blocks = (size + TAR_BLOCK_SIZE - 1) / TAR_BLOCK_SIZE;
        SysSeek(tar_fd, blocks * TAR_BLOCK_SIZE, VFS_SEEK_CUR);
    }

    SysClose(tar_fd);
    return offset;
}

I64 TarList(const char *tar_path, char *out_buf, I64 max_len) {
    return TarListFd(tar_path, -1, out_buf, max_len);
}

/* Makes the directories above file_path that are missing, as the current user. */
static U0 TarEnsureParentDirs(const char *file_path) {
    char tmp[MAX_PATH_LEN];
    snprintf(tmp, sizeof(tmp), "%s", file_path);
    for (char *p = tmp + 1; *tmp && *p; ++p) {
        if (*p != '/') continue;
        *p = '\0';
        SysMkdir((const U8*)tmp);
        *p = '/';
    }
}

/* Whether some directory of `path` below its first base_len characters is a symbolic link. */
static Bool TarThroughLink(const char *path, size_t base_len) {
    char tmp[MAX_PATH_LEN];
    snprintf(tmp, sizeof(tmp), "%s", path);
    for (char *p = tmp + base_len + 1; ; ++p) {
        if (*p != '/' && *p != '\0') continue;
        char saved = *p;
        *p = '\0';
        CVFSInode *node = VFSGetInode(VFSResolvePathEx((const U8*)tmp, TaskGetCurrent()->cwd, FALSE));
        if (node && node->type == VFS_SYMLINK) return TRUE;
        *p = saved;
        if (!saved) return FALSE;
    }
}

/* Extract files from a tar archive into destination directory.
 * Returns the number of members skipped because their name climbs out of
 * the destination (a ".." component, or a symbolic link on the way), their
 * type is not supported or they cannot be written; or -1 if the archive is
 * unreadable, cut short or has a corrupt header. */
I64 TarExtract(const char *tar_path, const char *dest_dir) {
    if (!tar_path) return -1;
    const char *base_dest = dest_dir ? dest_dir : "/tmp";

    I64 tar_fd = SysOpen((const U8*)tar_path, O_RDONLY);
    if (tar_fd < 0) return -1;

    CTarHeader hdr;
    I64 skipped = 0;
    while (1) {
        I64 n = SysRead(tar_fd, (U8*)&hdr, TAR_BLOCK_SIZE);
        if (n > 0 && n < TAR_BLOCK_SIZE) {
            SysClose(tar_fd);
            return -1;
        }
        if (n < TAR_BLOCK_SIZE) break;
        if (hdr.name[0] == '\0') break;

        U64 size = 0;
        if (!TarHeaderValid(&hdr, &size)) {
            SysClose(tar_fd);
            return -1;
        }
        if (size > (U64)VFS_MAX_BYTES) {
            SysClose(tar_fd);
            return -1;
        }
        U64 data_blocks = (size + TAR_BLOCK_SIZE - 1) / TAR_BLOCK_SIZE;

        char member[MAX_PATH_LEN];
        TarMemberName(&hdr, member, sizeof(member));
        const char *rel = TarStripLeading(member);
        if (!*rel || TarHasDotDot(rel)) {
            if (*rel) skipped++;
            SysSeek(tar_fd, data_blocks * TAR_BLOCK_SIZE, VFS_SEEK_CUR);
            continue;
        }

        char target_full_path[MAX_PATH_LEN];
        I64 w = snprintf(target_full_path, sizeof(target_full_path), "%s/%s", base_dest, rel);
        Bool is_dir = hdr.typeflag == '5';
        Bool is_file = hdr.typeflag == '0' || hdr.typeflag == '\0';
        I64 out_fd = -1;
        if (w < MAX_PATH_LEN && (is_dir || is_file) && !TarThroughLink(target_full_path, strlen(base_dest))) {
            TarEnsureParentDirs(target_full_path);
            if (is_dir) {
                I64 err = SysMkdir((const U8*)target_full_path);
                if (err < 0 && err != -K_EEXIST) skipped++;
                continue;
            }
            out_fd = SysOpen((const U8*)target_full_path, O_CREAT | O_WRONLY | O_TRUNC);
        }
        if (out_fd < 0) {
            skipped++;
            SysSeek(tar_fd, data_blocks * TAR_BLOCK_SIZE, VFS_SEEK_CUR);
            continue;
        }
        I64 remaining = (I64)size;
        Bool failed = FALSE;
        while (remaining > 0) {
            U8 block[TAR_BLOCK_SIZE];
            I64 chunk = Min(remaining, TAR_BLOCK_SIZE);
            if (SysRead(tar_fd, block, TAR_BLOCK_SIZE) < chunk) { /* the archive ends inside the member */
                SysClose(out_fd);
                SysClose(tar_fd);
                return -1;
            }
            if (!failed && SysWriteAll(out_fd, block, chunk) < 0) failed = TRUE;
            remaining -= chunk;
        }
        if (failed) skipped++;
        SysClose(out_fd);
    }

    SysClose(tar_fd);
    return skipped;
}

#endif /* TAR_HC */
