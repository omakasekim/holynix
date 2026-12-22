/*
 * HolyC Unix Kernel - POSIX USTAR Tar Archiver (Tar.HC)
 * In-kernel tar archive creation, inspection, and extraction for VFS trees.
 * Fully compatible with standard POSIX tar / GNU tar archives.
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

/* Create a tar archive from an existing file in VFS */
I64 TarCreate(const char *tar_path, const char *src_path) {
    if (!tar_path || !src_path) return -1;

    I64 src_fd = SysOpen((const U8*)src_path, O_RDONLY);
    if (src_fd < 0) return -1;

    I64 tar_fd = SysOpen((const U8*)tar_path, O_CREAT | O_WRONLY | O_TRUNC);
    if (tar_fd < 0) {
        SysClose(src_fd);
        return -1;
    }

    CKernelStat st;
    if (SysStat((const U8*)src_path, &st) != 0) {
        SysClose(src_fd);
        SysClose(tar_fd);
        return -1;
    }

    CTarHeader hdr;
    MemSet(&hdr, 0, sizeof(hdr));

    /* Strip leading slash for relative tar path */
    const char *rel_name = TarStripLeading(src_path);
    if (!*rel_name || TarHasDotDot(rel_name)) {
        SysClose(src_fd);
        SysClose(tar_fd);
        return -1;
    }
    strncpy(hdr.name, rel_name, sizeof(hdr.name) - 1);
    snprintf(hdr.mode, sizeof(hdr.mode), "%07o", (unsigned int)(st.st_mode & 0777));
    snprintf(hdr.uid, sizeof(hdr.uid), "%07o", (unsigned int)st.st_uid);
    snprintf(hdr.gid, sizeof(hdr.gid), "%07o", (unsigned int)st.st_gid);
    snprintf(hdr.size, sizeof(hdr.size), "%011llo", (unsigned long long)st.st_size);
    snprintf(hdr.mtime, sizeof(hdr.mtime), "%011llo", (unsigned long long)st.st_mtime);
    hdr.typeflag = '0'; /* Regular file */
    memcpy(hdr.magic, "ustar", 5);
    memcpy(hdr.version, "00", 2);
    strncpy(hdr.uname, "terry", sizeof(hdr.uname) - 1);
    strncpy(hdr.gname, "terry", sizeof(hdr.gname) - 1);

    U32 sum = TarComputeChecksum(&hdr);
    snprintf(hdr.chksum, sizeof(hdr.chksum), "%06o", sum);
    hdr.chksum[6] = '\0';
    hdr.chksum[7] = ' ';

    /* Write Header */
    SysWrite(tar_fd, (const U8*)&hdr, TAR_BLOCK_SIZE);

    /* Write Data blocks */
    U8 block[TAR_BLOCK_SIZE];
    I64 remaining = st.st_size;
    while (remaining > 0) {
        I64 chunk = (remaining > TAR_BLOCK_SIZE) ? TAR_BLOCK_SIZE : remaining;
        MemSet(block, 0, TAR_BLOCK_SIZE);
        SysRead(src_fd, block, chunk);
        SysWrite(tar_fd, block, TAR_BLOCK_SIZE);
        remaining -= chunk;
    }

    /* Write two 512-byte zero blocks (end of archive) */
    MemSet(block, 0, TAR_BLOCK_SIZE);
    SysWrite(tar_fd, block, TAR_BLOCK_SIZE);
    SysWrite(tar_fd, block, TAR_BLOCK_SIZE);

    SysClose(src_fd);
    SysClose(tar_fd);
    return 0;
}

/* List contents of a tar archive */
I64 TarList(const char *tar_path, char *out_buf, I64 max_len) {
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

        offset += snprintf(out_buf + offset, max_len - offset,
                           "%-10s %8llu %s %s\n",
                           (hdr.typeflag == '5') ? "drwxr-xr-x" : "-rw-r--r--",
                           (unsigned long long)size,
                           uname[0] ? uname : "terry",
                           member);
        if (offset >= max_len) offset = max_len - 1;

        if (offset >= max_len - 128) break;

        /* Skip file data blocks */
        U64 blocks = (size + TAR_BLOCK_SIZE - 1) / TAR_BLOCK_SIZE;
        SysSeek(tar_fd, blocks * TAR_BLOCK_SIZE, VFS_SEEK_CUR);
    }

    SysClose(tar_fd);
    return offset;
}

static U0 TarEnsureParentDirs(const char *file_path) {
    if (!file_path) return;
    char tmp[MAX_PATH_LEN];
    strncpy(tmp, file_path, sizeof(tmp) - 1);
    char *slash = strrchr(tmp, '/');
    if (!slash) return;
    *slash = '\0';

    char *p = tmp;
    if (*p == '/') p++;
    while (*p) {
        if (*p == '/') {
            *p = '\0';
            VFSMkdir((const U8*)tmp, "/");
            *p = '/';
        }
        p++;
    }
    VFSMkdir((const U8*)tmp, "/");
}

/* Extract files from a tar archive into destination directory.
 * Returns the number of members skipped because their name climbs out of
 * the destination (a ".." component), or -1 if the archive is unreadable
 * or has a corrupt header. */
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
        snprintf(target_full_path, sizeof(target_full_path), "%s/%s", base_dest, rel);
        TarEnsureParentDirs(target_full_path);

        if (hdr.typeflag == '5') {
            SysMkdir((const U8*)target_full_path);
        } else {
            I64 out_fd = SysOpen((const U8*)target_full_path, O_CREAT | O_WRONLY | O_TRUNC);
            if (out_fd >= 0) {
                U8 block[TAR_BLOCK_SIZE];
                I64 remaining = (I64)size;
                while (remaining > 0) {
                    I64 chunk = (remaining > TAR_BLOCK_SIZE) ? TAR_BLOCK_SIZE : remaining;
                    SysRead(tar_fd, block, TAR_BLOCK_SIZE);
                    SysWrite(out_fd, block, chunk);
                    remaining -= chunk;
                }
                SysClose(out_fd);
            } else {
                /* Skip content blocks */
                SysSeek(tar_fd, data_blocks * TAR_BLOCK_SIZE, VFS_SEEK_CUR);
            }
        }
    }

    SysClose(tar_fd);
    return skipped;
}

#endif /* TAR_HC */
