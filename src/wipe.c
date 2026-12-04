/* Offline drive sanitization for the Tamlinux live console (`tam wipe`).
 * Implements NIST SP 800-88 Rev. 2 Purge and IEEE 2883-2022 NVMe/SATA methods
 * directly in C without Python runtime dependencies. */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include "wipe.h"
#include "version.h"

#include <tam.h>

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/random.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>

#define WIPE_BOOT_MNT     "/run/archiso/bootmnt"
#define WIPE_LOWER_MNT    "/run/archiso/airootfs"
#define WIPE_COW_MNT      "/run/archiso/cowspace"
#define WIPE_PROFILES_IMG "/run/archiso/airootfs/usr/share/tamlinux/wipe/profiles.json"
#define WIPE_LOCK_PATH    "/run/lock/tam-wipe.lock"
#define WIPE_MAX_RECORD   (1024u * 1024u)
#define WIPE_MAX_MOUNTS   512
#define WIPE_MAX_TARGETS  64
#define WIPE_MAX_PROFILES 256

#define WIPE_NVME_ADMIN    0xC0484E41UL /* linux/nvme_ioctl.h, x86-64 */
#define WIPE_BLKGETDISKSEQ 0x80081280UL /* linux/fs.h, x86-64 */
#define WIPE_SG_IO         0x2285UL

#define WIPE_ATA_BLOCK_FEAT     0x12u
#define WIPE_ATA_BLOCK_KEY      0x426B4572ULL
#define WIPE_ATA_OVERWRITE_FEAT 0x14u
#define WIPE_ATA_OVERWRITE_KEY  0x4F57ULL

struct wipe_nvme_cmd {
    uint8_t opcode;
    uint8_t flags;
    uint16_t reserved;
    uint32_t nsid;
    uint32_t cdw2;
    uint32_t cdw3;
    uint64_t metadata;
    uint64_t addr;
    uint32_t metadata_len;
    uint32_t data_len;
    uint32_t cdw10;
    uint32_t cdw11;
    uint32_t cdw12;
    uint32_t cdw13;
    uint32_t cdw14;
    uint32_t cdw15;
    uint32_t timeout_ms;
    uint32_t result;
};

struct wipe_sg_io {
    int interface_id;
    int dxfer_direction;
    unsigned char cmd_len;
    unsigned char mx_sb_len;
    unsigned short iovec_count;
    unsigned int dxfer_len;
    void *dxferp;
    unsigned char *cmdp;
    unsigned char *sbp;
    unsigned int timeout;
    unsigned int flags;
    int pack_id;
    void *usr_ptr;
    unsigned char status;
    unsigned char masked_status;
    unsigned char msg_status;
    unsigned char sb_len_wr;
    unsigned short host_status;
    unsigned short driver_status;
    int resid;
    unsigned int duration;
    unsigned int info;
};

_Static_assert(sizeof(struct wipe_nvme_cmd) == 72, "NVMe admin ioctl struct must be 72 bytes");
_Static_assert(sizeof(struct wipe_sg_io) == 88, "SG_IO struct must be 88 bytes on x86-64");

static volatile sig_atomic_t g_interrupted = 0;

static void on_signal(int sig)
{
    (void)sig;
    g_interrupted = 1;
}

static void set_err(char *err, size_t cap, const char *fmt, ...)
{
    if (!err || cap == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, cap, fmt, ap);
    va_end(ap);
}

static void sanitize_printable(const char *src, char *dst, size_t cap)
{
    if (!dst || cap == 0) return;
    size_t j = 0;
    for (size_t i = 0; src && src[i] && j + 1 < cap; i++) {
        unsigned char ch = (unsigned char)src[i];
        dst[j++] = (ch >= 0x20 && ch <= 0x7e) ? (char)ch : '?';
    }
    dst[j] = '\0';
}

static bool is_all_printable(const char *s)
{
    if (!s) return false;
    for (size_t i = 0; s[i]; i++) {
        unsigned char ch = (unsigned char)s[i];
        if (ch < 0x20 || ch > 0x7e) return false;
    }
    return true;
}

static int identify_string(const uint8_t *raw, size_t len, char *out, size_t cap,
                           char *err, size_t err_cap)
{
    size_t start = 0;
    while (start < len && (raw[start] == ' ' || raw[start] == '\t' || raw[start] == '\0'))
        start++;
    size_t end = len;
    while (end > start && (raw[end - 1] == ' ' || raw[end - 1] == '\t' ||
                           raw[end - 1] == '\r' || raw[end - 1] == '\n' ||
                           raw[end - 1] == '\0'))
        end--;
    size_t n = end - start;
    if (n == 0 || n + 1 > cap) {
        set_err(err, err_cap, "Invalid drive identity");
        return -1;
    }
    for (size_t i = 0; i < n; i++) {
        uint8_t ch = raw[start + i];
        if (ch < 0x20 || ch > 0x7e) {
            set_err(err, err_cap, "Invalid drive identity");
            return -1;
        }
        out[i] = (char)ch;
    }
    out[n] = '\0';
    return 0;
}

static void utc_timestamp(char *out, size_t cap)
{
    time_t now = time(NULL);
    struct tm tm_utc;
    gmtime_r(&now, &tm_utc);
    strftime(out, cap, "%Y-%m-%dT%H:%M:%S+00:00", &tm_utc);
}

static void random_hex16(char out[33])
{
    uint8_t buf[16];
    ssize_t n = getrandom(buf, sizeof(buf), 0);
    if (n != (ssize_t)sizeof(buf)) {
        int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            (void)read(fd, buf, sizeof(buf));
            close(fd);
        } else {
            uint64_t t = (uint64_t)time(NULL) ^ ((uint64_t)getpid() << 32);
            memcpy(buf, &t, 8);
            memcpy(buf + 8, &t, 8);
        }
    }
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < 16; i++) {
        out[i * 2] = hex[buf[i] >> 4];
        out[i * 2 + 1] = hex[buf[i] & 0x0f];
    }
    out[32] = '\0';
}

static void bytes_to_hex(const uint8_t *buf, size_t len, char *out, size_t cap)
{
    static const char hex[] = "0123456789abcdef";
    size_t j = 0;
    for (size_t i = 0; i < len && j + 2 < cap; i++) {
        out[j++] = hex[buf[i] >> 4];
        out[j++] = hex[buf[i] & 0x0f];
    }
    if (cap > 0) out[j] = '\0';
}

static uint16_t read_le16(const uint8_t *p)
{
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t read_le32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t read_le64(const uint8_t *p)
{
    return (uint64_t)read_le32(p) | ((uint64_t)read_le32(p + 4) << 32);
}

static const char *proto_name(wipe_proto_t p)
{
    switch (p) {
    case WIPE_PROTO_NVME:     return "nvme";
    case WIPE_PROTO_ATA:      return "ata";
    case WIPE_PROTO_EXTERNAL: return "external";
    default:                  return "unknown";
    }
}

static const char *path_basename(const char *p)
{
    const char *s = strrchr(p, '/');
    return s ? s + 1 : p;
}

static void path_dirname(const char *p, char *out, size_t cap)
{
    const char *s = strrchr(p, '/');
    if (!s || s == p) {
        snprintf(out, cap, "/");
        return;
    }
    size_t len = (size_t)(s - p);
    if (len >= cap) len = cap - 1;
    memcpy(out, p, len);
    out[len] = '\0';
}

/* Device identity paths must survive the copy in full. */
static bool copy_device_path(char *dst, size_t cap, const char *src)
{
    size_t len = strnlen(src, cap);
    if (len == cap) return false;
    memcpy(dst, src, len + 1);
    return true;
}

static bool path_is_relative_to(const char *path, const char *base)
{
    size_t blen = strlen(base);
    if (blen == 1 && base[0] == '/') return path[0] == '/';
    if (strncmp(path, base, blen) != 0) return false;
    return path[blen] == '\0' || path[blen] == '/';
}

static void unescape_octal(const char *src, char *dst, size_t cap)
{
    size_t j = 0;
    for (size_t i = 0; src[i] && j + 1 < cap; ) {
        if (src[i] == '\\' && src[i + 1] >= '0' && src[i + 1] <= '7' &&
            src[i + 2] >= '0' && src[i + 2] <= '7' &&
            src[i + 3] >= '0' && src[i + 3] <= '7') {
            int val = ((src[i + 1] - '0') << 6) | ((src[i + 2] - '0') << 3) | (src[i + 3] - '0');
            dst[j++] = (char)val;
            i += 4;
        } else {
            dst[j++] = src[i++];
        }
    }
    dst[j] = '\0';
}

static int read_attr(const char *dir, const char *name, char *out, size_t cap)
{
    char path[PATH_MAX];
    int n = snprintf(path, sizeof(path), "%s/%s", dir, name);
    if (n < 0 || (size_t)n >= sizeof(path)) return -1;
    size_t len = 0;
    char *raw = tam_fs_read(path, 4096, &len);
    if (!raw) return -1;
    while (len > 0 && (raw[len - 1] == '\n' || raw[len - 1] == '\r' ||
                       raw[len - 1] == ' ' || raw[len - 1] == '\t'))
        len--;
    size_t start = 0;
    while (start < len && (raw[start] == ' ' || raw[start] == '\t'))
        start++;
    size_t out_len = len - start;
    if (out_len >= cap) out_len = cap - 1;
    memcpy(out, raw + start, out_len);
    out[out_len] = '\0';
    free(raw);
    return 0;
}

static void fmt_dev_id(dev_t d, char *out, size_t cap)
{
    snprintf(out, cap, "%u:%u", major(d), minor(d));
}

static bool csv_has_token(const char *csv, const char *tok)
{
    size_t tlen = strlen(tok);
    const char *p = csv;
    while (*p) {
        const char *c = strchr(p, ',');
        size_t len = c ? (size_t)(c - p) : strlen(p);
        if (len == tlen && memcmp(p, tok, tlen) == 0) return true;
        if (!c) break;
        p = c + 1;
    }
    return false;
}

static bool csv_get_kv(const char *csv, const char *key, char *out, size_t cap)
{
    size_t klen = strlen(key);
    const char *p = csv;
    while (*p) {
        const char *c = strchr(p, ',');
        size_t len = c ? (size_t)(c - p) : strlen(p);
        if (len > klen + 1 && memcmp(p, key, klen) == 0 && p[klen] == '=') {
            size_t vlen = len - klen - 1;
            if (vlen >= cap) vlen = cap - 1;
            memcpy(out, p + klen + 1, vlen);
            out[vlen] = '\0';
            return true;
        }
        if (!c) break;
        p = c + 1;
    }
    return false;
}

/* --- Mount table & live boot verification --- */

static int load_mounts(wipe_mount_t *out, size_t max_out, size_t *out_count)
{
    *out_count = 0;
    size_t len = 0;
    char *text = tam_fs_read("/proc/self/mountinfo", 2 * 1024 * 1024, &len);
    if (!text) return -1;

    char *save = NULL;
    for (char *line = strtok_r(text, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
        if (*out_count >= max_out) break;
        char *sep = strstr(line, " - ");
        if (!sep) continue;
        *sep = '\0';
        char *right = sep + 3;

        char *lfields[8];
        int lf = 0;
        char *lsave = NULL;
        for (char *tok = strtok_r(line, " ", &lsave); tok && lf < 8; tok = strtok_r(NULL, " ", &lsave))
            lfields[lf++] = tok;
        if (lf < 6) continue;

        char *rfields[4];
        int rf = 0;
        char *rsave = NULL;
        for (char *tok = strtok_r(right, " ", &rsave); tok && rf < 4; tok = strtok_r(NULL, " ", &rsave))
            rfields[rf++] = tok;
        if (rf < 3) continue;

        wipe_mount_t *m = &out[*out_count];
        memset(m, 0, sizeof(*m));
        m->id = atoi(lfields[0]);
        snprintf(m->dev, sizeof(m->dev), "%s", lfields[2]);
        unescape_octal(lfields[3], m->root, sizeof(m->root));
        unescape_octal(lfields[4], m->path, sizeof(m->path));
        snprintf(m->flags, sizeof(m->flags), "%s", lfields[5]);
        snprintf(m->kind, sizeof(m->kind), "%s", rfields[0]);
        unescape_octal(rfields[2], m->options, sizeof(m->options));
        (*out_count)++;
    }
    free(text);
    return 0;
}

static int get_mount_id(int fd, char *err, size_t err_cap)
{
    char path[64];
    snprintf(path, sizeof(path), "/proc/self/fdinfo/%d", fd);
    size_t len = 0;
    char *text = tam_fs_read(path, 16384, &len);
    if (!text) {
        set_err(err, err_cap, "Cannot determine mount identity");
        return -1;
    }
    int mid = -1;
    char *save = NULL;
    for (char *line = strtok_r(text, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
        if (strncmp(line, "mnt_id:", 7) == 0) {
            mid = atoi(line + 7);
            break;
        }
    }
    free(text);
    if (mid < 0) set_err(err, err_cap, "Cannot determine mount identity");
    return mid;
}

static const wipe_mount_t *mounted_here(const wipe_mount_t *table, size_t count,
                                        const char *path, char *err, size_t err_cap)
{
    const wipe_mount_t *found = NULL;
    int matches = 0;
    for (size_t i = 0; i < count; i++) {
        if (strcmp(table[i].path, path) == 0) {
            found = &table[i];
            matches++;
        }
    }
    if (matches != 1 || !found) {
        set_err(err, err_cap, "Cannot resolve mount at %s", path);
        return NULL;
    }
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        set_err(err, err_cap, "Cannot open mount at %s", path);
        return NULL;
    }
    int mid = get_mount_id(fd, err, err_cap);
    close(fd);
    if (mid < 0 || mid != found->id) {
        set_err(err, err_cap, "Mount changed at %s", path);
        return NULL;
    }
    return found;
}

static bool has_bus(const char *path, const char *name)
{
    char cur[PATH_MAX];
    snprintf(cur, sizeof(cur), "%s", path);
    for (;;) {
        char sub[PATH_MAX];
        char resolved[PATH_MAX];
        if (snprintf(sub, sizeof(sub), "%s/subsystem", cur) < (int)sizeof(sub)) {
            struct stat st;
            if (lstat(sub, &st) == 0 && S_ISLNK(st.st_mode) && realpath(sub, resolved)) {
                if (strcmp(path_basename(resolved), name) == 0) return true;
            }
        }
        if (strcmp(cur, "/") == 0) break;
        char parent[PATH_MAX];
        path_dirname(cur, parent, sizeof(parent));
        if (strcmp(parent, cur) == 0) break;
        snprintf(cur, sizeof(cur), "%s", parent);
    }
    return false;
}

static int resolve_block_dev(const char *sys_root, const char *dev, char *out, size_t cap)
{
    char p[PATH_MAX];
    char r[PATH_MAX];
    if (snprintf(p, sizeof(p), "%s/dev/block/%s", sys_root, dev) >= (int)sizeof(p)) return -1;
    if (!realpath(p, r)) return -1;
    snprintf(out, cap, "%s", r);
    return 0;
}

static void whole_disk_path(const char *path, char *out, size_t cap)
{
    char part[PATH_MAX];
    struct stat st;
    if (snprintf(part, sizeof(part), "%s/partition", path) < (int)sizeof(part) &&
        stat(part, &st) == 0) {
        path_dirname(path, out, cap);
    } else {
        snprintf(out, cap, "%s", path);
    }
}

static int live_boot(const wipe_mount_t *table, size_t count,
                     char *boot_disk, size_t boot_cap,
                     char *err, size_t err_cap)
{
    struct stat ns_self, ns_init;
    if (stat("/proc/self/ns/mnt", &ns_self) != 0 ||
        stat("/proc/1/ns/mnt", &ns_init) != 0 ||
        ns_self.st_dev != ns_init.st_dev || ns_self.st_ino != ns_init.st_ino) {
        set_err(err, err_cap, "Use the live system mount namespace");
        return -1;
    }

    size_t clen = 0;
    char *cmdline = tam_fs_read("/proc/cmdline", 65536, &clen);
    if (!cmdline) {
        set_err(err, err_cap, "Cannot read /proc/cmdline");
        return -1;
    }
    int copytoram_n = 0;
    int copytoram_other = 0;
    char *save = NULL;
    for (char *tok = strtok_r(cmdline, " \t\r\n", &save); tok; tok = strtok_r(NULL, " \t\r\n", &save)) {
        if (strncmp(tok, "copytoram=", 10) == 0) {
            if (strcmp(tok, "copytoram=n") == 0) copytoram_n++;
            else copytoram_other++;
        }
    }
    free(cmdline);
    if (copytoram_n != 1 || copytoram_other != 0) {
        set_err(err, err_cap, "Use the wipe ISO boot entry with copytoram=n");
        return -1;
    }

    const wipe_mount_t *root = mounted_here(table, count, "/", err, err_cap);
    const wipe_mount_t *lower = root ? mounted_here(table, count, WIPE_LOWER_MNT, err, err_cap) : NULL;
    const wipe_mount_t *boot = lower ? mounted_here(table, count, WIPE_BOOT_MNT, err, err_cap) : NULL;
    const wipe_mount_t *cow = boot ? mounted_here(table, count, WIPE_COW_MNT, err, err_cap) : NULL;
    if (!cow) return -1;

    char lowerdir[512] = "", upperdir[512] = "", workdir[512] = "";
    char upper_r[PATH_MAX], work_r[PATH_MAX];
    if (strcmp(root->kind, "overlay") != 0 ||
        !csv_get_kv(root->options, "lowerdir", lowerdir, sizeof(lowerdir)) ||
        strcmp(lowerdir, WIPE_LOWER_MNT) != 0 ||
        strcmp(cow->kind, "tmpfs") != 0 ||
        !csv_get_kv(root->options, "upperdir", upperdir, sizeof(upperdir)) ||
        !csv_get_kv(root->options, "workdir", workdir, sizeof(workdir)) ||
        !realpath(upperdir, upper_r) || !realpath(workdir, work_r) ||
        !path_is_relative_to(upper_r, cow->path) ||
        !path_is_relative_to(work_r, cow->path)) {
        set_err(err, err_cap, "Live root must use the Archiso RAM-backed overlay");
        return -1;
    }

    if (strcmp(boot->kind, "iso9660") != 0 || strcmp(lower->kind, "squashfs") != 0 ||
        strcmp(boot->root, "/") != 0 || strcmp(lower->root, "/") != 0 ||
        !csv_has_token(boot->flags, "ro") || !csv_has_token(lower->flags, "ro")) {
        set_err(err, err_cap, "Live image must use a read-only ISO and squashfs");
        return -1;
    }

    char boot_blk[PATH_MAX], disk[PATH_MAX];
    if (resolve_block_dev("/sys", boot->dev, boot_blk, sizeof(boot_blk)) != 0) {
        set_err(err, err_cap, "Cannot resolve boot block device");
        return -1;
    }
    whole_disk_path(boot_blk, disk, sizeof(disk));
    if (!has_bus(disk, "usb")) {
        set_err(err, err_cap, "Live image must originate on USB");
        return -1;
    }

    char lower_blk[PATH_MAX], backing[PATH_MAX], backing_r[PATH_MAX];
    if (resolve_block_dev("/sys", lower->dev, lower_blk, sizeof(lower_blk)) != 0 ||
        read_attr(lower_blk, "loop/backing_file", backing, sizeof(backing)) != 0 ||
        !realpath(backing, backing_r) ||
        !path_is_relative_to(backing_r, WIPE_BOOT_MNT)) {
        set_err(err, err_cap, "Live image loop is outside the boot mount");
        return -1;
    }

    int img_fd = open(backing_r, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (img_fd < 0) {
        set_err(err, err_cap, "Live image loop is outside the boot mount");
        return -1;
    }
    int img_mid = get_mount_id(img_fd, err, err_cap);
    close(img_fd);
    if (img_mid != boot->id) {
        set_err(err, err_cap, "Live image loop is outside the boot mount");
        return -1;
    }

    const char *ov_dirs[2] = { upperdir, workdir };
    for (int i = 0; i < 2; i++) {
        int dfd = open(ov_dirs[i], O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
        if (dfd < 0) {
            set_err(err, err_cap, "Live overlay is outside its RAM mount");
            return -1;
        }
        int dmid = get_mount_id(dfd, err, err_cap);
        close(dfd);
        if (dmid != cow->id) {
            set_err(err, err_cap, "Live overlay is outside its RAM mount");
            return -1;
        }
    }

    if (!copy_device_path(boot_disk, boot_cap, disk)) {
        set_err(err, err_cap, "Boot device path is too long");
        return -1;
    }
    return 0;
}

/* --- Sysfs block inventory --- */

static bool is_nvme_ns_name(const char *name)
{
    if (strncmp(name, "nvme", 4) != 0) return false;
    const char *p = name + 4;
    if (!isdigit((unsigned char)*p)) return false;
    while (isdigit((unsigned char)*p)) p++;
    if (*p == 'c') {
        p++;
        if (!isdigit((unsigned char)*p)) return false;
        while (isdigit((unsigned char)*p)) p++;
    }
    if (*p != 'n') return false;
    p++;
    if (!isdigit((unsigned char)*p)) return false;
    while (isdigit((unsigned char)*p)) p++;
    return *p == '\0';
}

static bool is_nvme_subsys_name(const char *name)
{
    if (strncmp(name, "nvme-subsys", 11) != 0) return false;
    const char *p = name + 11;
    if (!isdigit((unsigned char)*p)) return false;
    while (isdigit((unsigned char)*p)) p++;
    return *p == '\0';
}

static bool is_nvme_ctrl_name(const char *name)
{
    if (strncmp(name, "nvme", 4) != 0) return false;
    const char *p = name + 4;
    if (!isdigit((unsigned char)*p)) return false;
    while (isdigit((unsigned char)*p)) p++;
    return *p == '\0';
}

static bool is_removable_disk(const char *path)
{
    if (has_bus(path, "usb") || has_bus(path, "thunderbolt")) return true;
    char val[32];
    if (read_attr(path, "removable", val, sizeof(val)) == 0 && strcmp(val, "1") == 0)
        return true;
    char cur[PATH_MAX];
    path_dirname(path, cur, sizeof(cur));
    for (;;) {
        if (read_attr(cur, "removable", val, sizeof(val)) == 0 && strcmp(val, "removable") == 0)
            return true;
        if (strcmp(cur, "/") == 0) break;
        char parent[PATH_MAX];
        path_dirname(cur, parent, sizeof(parent));
        if (strcmp(parent, cur) == 0) break;
        snprintf(cur, sizeof(cur), "%s", parent);
    }
    return false;
}

static int cmp_target(const void *a, const void *b)
{
    const wipe_target_t *ta = (const wipe_target_t *)a;
    const wipe_target_t *tb = (const wipe_target_t *)b;
    const char *na = ta->disk_count ? path_basename(ta->disks[0]) : "";
    const char *nb = tb->disk_count ? path_basename(tb->disks[0]) : "";
    return strcmp(na, nb);
}

int wipe_inventory_from_sys(const char *sys_root,
                            wipe_target_t *out, size_t max_out,
                            size_t *out_count)
{
    *out_count = 0;

    char controllers[32][PATH_MAX];
    size_t ctrl_count = 0;
    char dir_path[PATH_MAX];
    snprintf(dir_path, sizeof(dir_path), "%s/class/nvme", sys_root);
    DIR *d = opendir(dir_path);
    if (d) {
        struct dirent *e;
        while ((e = readdir(d)) != NULL && ctrl_count < 32) {
            if (!is_nvme_ctrl_name(e->d_name)) continue;
            char p[PATH_MAX];
            if (snprintf(p, sizeof(p), "%s/%s", dir_path, e->d_name) < (int)sizeof(p) &&
                realpath(p, controllers[ctrl_count])) {
                ctrl_count++;
            }
        }
        closedir(d);
    }

    char ata_ports[64][PATH_MAX];
    size_t ata_count = 0;
    snprintf(dir_path, sizeof(dir_path), "%s/class/ata_port", sys_root);
    d = opendir(dir_path);
    if (d) {
        struct dirent *e;
        while ((e = readdir(d)) != NULL && ata_count < 64) {
            if (strncmp(e->d_name, "ata", 3) != 0) continue;
            char p[PATH_MAX], r[PATH_MAX], p1[PATH_MAX];
            if (snprintf(p, sizeof(p), "%s/%s", dir_path, e->d_name) < (int)sizeof(p) &&
                realpath(p, r)) {
                path_dirname(r, p1, sizeof(p1));
                path_dirname(p1, ata_ports[ata_count], sizeof(ata_ports[ata_count]));
                ata_count++;
            }
        }
        closedir(d);
    }

    char nvme_disks[64][PATH_MAX];
    const char *nvme_disk_ctrl[64];
    bool nvme_covered[64];
    size_t nvme_disk_count = 0;

    snprintf(dir_path, sizeof(dir_path), "%s/class/block", sys_root);
    d = opendir(dir_path);
    if (!d) return -1;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (e->d_name[0] == '.') continue;
        char p[PATH_MAX], r[PATH_MAX], w[PATH_MAX];
        if (snprintf(p, sizeof(p), "%s/%s", dir_path, e->d_name) >= (int)sizeof(p)) continue;
        if (!realpath(p, r)) continue;
        whole_disk_path(r, w, sizeof(w));
        if (strcmp(w, r) != 0 || strstr(r, "/virtual/block/") != NULL) continue;

        if (is_removable_disk(r)) {
            if (*out_count < max_out) {
                wipe_target_t *t = &out[(*out_count)++];
                memset(t, 0, sizeof(*t));
                t->protocol = WIPE_PROTO_EXTERNAL;
                if (!copy_device_path(t->disks[0], sizeof(t->disks[0]), r)) goto long_open_path;
                t->disk_count = 1;
                snprintf(t->reason, sizeof(t->reason), "USB/removable media protected");
            }
        } else if (is_nvme_ns_name(path_basename(r))) {
            if (nvme_disk_count < 64) {
                snprintf(nvme_disks[nvme_disk_count], PATH_MAX, "%s", r);
                nvme_disk_ctrl[nvme_disk_count] = NULL;
                for (size_t c = 0; c < ctrl_count; c++) {
                    if (path_is_relative_to(r, controllers[c])) {
                        nvme_disk_ctrl[nvme_disk_count] = controllers[c];
                        break;
                    }
                }
                nvme_covered[nvme_disk_count] = false;
                nvme_disk_count++;
            }
        } else {
            bool is_ata = false;
            for (size_t a = 0; a < ata_count; a++) {
                if (path_is_relative_to(r, ata_ports[a]) && has_bus(r, "pci")) {
                    is_ata = true;
                    break;
                }
            }
            if (*out_count < max_out) {
                wipe_target_t *t = &out[(*out_count)++];
                memset(t, 0, sizeof(*t));
                t->protocol = is_ata ? WIPE_PROTO_ATA : WIPE_PROTO_UNKNOWN;
                if (!copy_device_path(t->disks[0], sizeof(t->disks[0]), r)) goto long_open_path;
                t->disk_count = 1;
                if (!is_ata)
                    snprintf(t->reason, sizeof(t->reason), "Unsupported storage transport");
            }
        }
    }
    closedir(d);

    /* Group NVMe namespaces by nvme-subsystem */
    snprintf(dir_path, sizeof(dir_path), "%s/class/nvme-subsystem", sys_root);
    d = opendir(dir_path);
    if (d) {
        while ((e = readdir(d)) != NULL) {
            if (!is_nvme_subsys_name(e->d_name)) continue;
            char gp[PATH_MAX], gr[PATH_MAX];
            if (snprintf(gp, sizeof(gp), "%s/%s", dir_path, e->d_name) >= (int)sizeof(gp)) continue;
            if (!realpath(gp, gr)) continue;

            const char *gctrls[8];
            size_t gctrl_count = 0;
            DIR *gd = opendir(gr);
            if (gd) {
                struct dirent *ge;
                while ((ge = readdir(gd)) != NULL && gctrl_count < 8) {
                    if (!is_nvme_ctrl_name(ge->d_name)) continue;
                    char cp[PATH_MAX], cr[PATH_MAX];
                    if (snprintf(cp, sizeof(cp), "%s/%s", gr, ge->d_name) < (int)sizeof(cp) &&
                        realpath(cp, cr)) {
                        for (size_t c = 0; c < ctrl_count; c++) {
                            if (strcmp(cr, controllers[c]) == 0) {
                                gctrls[gctrl_count++] = controllers[c];
                                break;
                            }
                        }
                    }
                }
                closedir(gd);
            }

            if (*out_count >= max_out) continue;
            wipe_target_t *t = &out[(*out_count)++];
            memset(t, 0, sizeof(*t));
            t->protocol = WIPE_PROTO_NVME;

            for (size_t i = 0; i < nvme_disk_count && t->disk_count < 16; i++) {
                bool match = path_is_relative_to(nvme_disks[i], gr);
                if (!match && nvme_disk_ctrl[i]) {
                    for (size_t c = 0; c < gctrl_count; c++) {
                        if (strcmp(nvme_disk_ctrl[i], gctrls[c]) == 0) {
                            match = true;
                            break;
                        }
                    }
                }
                if (match) {
                    if (!copy_device_path(t->disks[t->disk_count], sizeof(t->disks[0]),
                                          nvme_disks[i])) goto long_open_path;
                    t->disk_count++;
                    nvme_covered[i] = true;
                }
            }

            char transport[32] = "";
            if (gctrl_count == 1 && t->disk_count > 0 &&
                read_attr(gctrls[0], "transport", transport, sizeof(transport)) == 0 &&
                strcmp(transport, "pcie") == 0) {
                if (!copy_device_path(t->controller, sizeof(t->controller), gctrls[0]))
                    goto long_open_path;
                t->has_controller = true;
            } else {
                if (t->disk_count == 0) {
                    if (!copy_device_path(t->disks[0], sizeof(t->disks[0]), gr))
                        goto long_open_path;
                    t->disk_count = 1;
                }
                snprintf(t->reason, sizeof(t->reason), "Unresolved NVMe subsystem");
            }
        }
        closedir(d);
    }

    for (size_t i = 0; i < nvme_disk_count && *out_count < max_out; i++) {
        if (nvme_covered[i]) continue;
        wipe_target_t *t = &out[(*out_count)++];
        memset(t, 0, sizeof(*t));
        t->protocol = WIPE_PROTO_NVME;
        if (!copy_device_path(t->disks[0], sizeof(t->disks[0]), nvme_disks[i]))
            goto long_path;
        t->disk_count = 1;
        snprintf(t->reason, sizeof(t->reason), "NVMe subsystem not resolved");
    }

    if (*out_count > 1)
        qsort(out, *out_count, sizeof(out[0]), cmp_target);
    return 0;

long_open_path:
    closedir(d);
long_path:
    *out_count = 0;
    errno = ENAMETOOLONG;
    return -1;
}

static bool dir_has_entries(const char *path)
{
    DIR *d = opendir(path);
    if (!d) return false;
    struct dirent *e;
    bool any = false;
    while ((e = readdir(d)) != NULL) {
        if (strcmp(e->d_name, ".") != 0 && strcmp(e->d_name, "..") != 0) {
            any = true;
            break;
        }
    }
    closedir(d);
    return any;
}

int wipe_check_idle_with_swaps(const wipe_target_t *target,
                               const wipe_mount_t *mounts, size_t mount_count,
                               const char (*protected_disks)[512],
                               size_t protected_count,
                               const char *swaps_path,
                               const char *sys_root,
                               char *err, size_t err_cap)
{
    for (size_t i = 0; i < target->disk_count; i++) {
        for (size_t p = 0; p < protected_count; p++) {
            if (strcmp(target->disks[i], protected_disks[p]) == 0) {
                set_err(err, err_cap, "Boot or report drive protected");
                return -1;
            }
        }
    }

    char ids[128][32];
    size_t id_count = 0;

    for (size_t i = 0; i < target->disk_count; i++) {
        const char *disk = target->disks[i];
        char holders[PATH_MAX];
        if (snprintf(holders, sizeof(holders), "%s/holders", disk) < (int)sizeof(holders) &&
            dir_has_entries(holders)) {
            set_err(err, err_cap, "Target has a block-device holder");
            return -1;
        }
        if (id_count < 128 && read_attr(disk, "dev", ids[id_count], sizeof(ids[0])) == 0)
            id_count++;

        DIR *d = opendir(disk);
        if (d) {
            struct dirent *e;
            while ((e = readdir(d)) != NULL) {
                if (e->d_name[0] == '.') continue;
                char child[PATH_MAX], part[PATH_MAX];
                struct stat st;
                if (snprintf(child, sizeof(child), "%s/%s", disk, e->d_name) >= (int)sizeof(child))
                    continue;
                if (snprintf(part, sizeof(part), "%s/partition", child) >= (int)sizeof(part))
                    continue;
                if (stat(part, &st) != 0 || !S_ISREG(st.st_mode)) continue;
                if (snprintf(holders, sizeof(holders), "%s/holders", child) < (int)sizeof(holders) &&
                    dir_has_entries(holders)) {
                    closedir(d);
                    set_err(err, err_cap, "Target has a block-device holder");
                    return -1;
                }
                if (id_count < 128 && read_attr(child, "dev", ids[id_count], sizeof(ids[0])) == 0)
                    id_count++;
            }
            closedir(d);
        }
    }

    for (size_t m = 0; m < mount_count; m++) {
        for (size_t k = 0; k < id_count; k++) {
            if (strcmp(mounts[m].dev, ids[k]) == 0) {
                set_err(err, err_cap, "Target is mounted");
                return -1;
            }
        }
    }

    if (swaps_path && swaps_path[0]) {
        size_t slen = 0;
        char *swaps = tam_fs_read(swaps_path, 262144, &slen);
        if (swaps) {
            char *save = NULL;
            char *line = strtok_r(swaps, "\n", &save); /* header */
            while ((line = strtok_r(NULL, "\n", &save)) != NULL) {
                char *sp = line;
                while (*sp && !isspace((unsigned char)*sp)) sp++;
                *sp = '\0';
                if (!line[0]) continue;
                char decoded[PATH_MAX];
                unescape_octal(line, decoded, sizeof(decoded));
                struct stat st;
                if (stat(decoded, &st) == 0) {
                    char did[32];
                    fmt_dev_id(S_ISBLK(st.st_mode) ? st.st_rdev : st.st_dev, did, sizeof(did));
                    for (size_t k = 0; k < id_count; k++) {
                        if (strcmp(did, ids[k]) == 0) {
                            free(swaps);
                            set_err(err, err_cap, "Target provides active swap");
                            return -1;
                        }
                    }
                }
            }
            free(swaps);
        }
    }

    if (sys_root && sys_root[0]) {
        char blkdir[PATH_MAX];
        snprintf(blkdir, sizeof(blkdir), "%s/class/block", sys_root);
        DIR *d = opendir(blkdir);
        if (d) {
            struct dirent *e;
            while ((e = readdir(d)) != NULL) {
                if (strncmp(e->d_name, "loop", 4) != 0) continue;
                char lp[PATH_MAX], bf[PATH_MAX], decoded[PATH_MAX];
                if (snprintf(lp, sizeof(lp), "%s/%s", blkdir, e->d_name) >= (int)sizeof(lp)) continue;
                if (read_attr(lp, "loop/backing_file", bf, sizeof(bf)) != 0) continue;
                unescape_octal(bf, decoded, sizeof(decoded));
                struct stat st;
                if (stat(decoded, &st) != 0) {
                    closedir(d);
                    set_err(err, err_cap, "Cannot resolve an active loop backing file");
                    return -1;
                }
                char did[32];
                fmt_dev_id(st.st_dev, did, sizeof(did));
                for (size_t k = 0; k < id_count; k++) {
                    if (strcmp(did, ids[k]) == 0) {
                        closedir(d);
                        set_err(err, err_cap, "Target backs an active loop device");
                        return -1;
                    }
                }
            }
            closedir(d);
        }
    }

    return 0;
}

/* --- NVMe & ATA-over-SCSI protocol helpers --- */

int wipe_nvme_parse_status(const uint8_t log[512], wipe_status_t *out)
{
    memset(out, 0, sizeof(*out));
    out->progress = read_le16(log + 0);
    out->raw = read_le16(log + 2);
    out->action = read_le32(log + 4);
    unsigned int state = out->raw & 7u;
    out->running = (state == 2u);
    out->failed = (state == 3u);
    out->success = (state == 1u && out->progress == 0xffffu &&
                    (out->raw & 0x100u) != 0 && out->action == 2u);
    out->idle = ((state == 0u || state == 1u) && out->progress == 0xffffu);
    return 0;
}

int wipe_nvme_validate_namespaces(const uint32_t active[1024],
                                  const uint32_t *visible_nsids,
                                  size_t visible_count,
                                  char *err, size_t err_cap)
{
    size_t first_zero = 1024;
    for (size_t i = 0; i < 1024; i++) {
        if (active[i] == 0) {
            first_zero = i;
            break;
        }
    }
    if (first_zero >= 1024 || first_zero != visible_count) {
        set_err(err, err_cap, "NVMe namespace scope differs from visible block devices");
        return -1;
    }
    for (size_t i = first_zero; i < 1024; i++) {
        if (active[i] != 0) {
            set_err(err, err_cap, "NVMe namespace scope differs from visible block devices");
            return -1;
        }
    }
    for (size_t i = 0; i < visible_count; i++) {
        if (active[i] != visible_nsids[i]) {
            set_err(err, err_cap, "NVMe namespace scope differs from visible block devices");
            return -1;
        }
        if (i > 0 && visible_nsids[i] == visible_nsids[i - 1]) {
            set_err(err, err_cap, "NVMe namespace scope differs from visible block devices");
            return -1;
        }
    }
    return 0;
}

int wipe_ata_descriptor(const uint8_t *sense, size_t sense_len,
                        uint8_t out_desc[14], char *err, size_t err_cap)
{
    if (sense_len < 8 || sense[0] != 0x72 ||
        !((sense[1] == 0x00 || sense[1] == 0x01) && sense[2] == 0x00 && sense[3] == 0x1d)) {
        set_err(err, err_cap, "ATA pass-through did not return ATA status");
        return -1;
    }
    size_t end = 8u + (size_t)sense[7];
    if (end != sense_len) {
        set_err(err, err_cap, "Truncated ATA sense data");
        return -1;
    }
    size_t pos = 8;
    while (pos + 2 <= end) {
        size_t next = pos + 2u + (size_t)sense[pos + 1];
        if (next > end) {
            set_err(err, err_cap, "Truncated ATA descriptor");
            return -1;
        }
        if (sense[pos] == 9) {
            if (next - pos != 14) {
                set_err(err, err_cap, "Invalid ATA return descriptor");
                return -1;
            }
            memcpy(out_desc, sense + pos, 14);
            return 0;
        }
        pos = next;
    }
    set_err(err, err_cap, "Missing ATA return descriptor");
    return -1;
}

void wipe_ata_parse_status(const uint8_t r[14], wipe_status_t *out)
{
    memset(out, 0, sizeof(*out));
    bytes_to_hex(r, 14, out->registers_hex, sizeof(out->registers_hex));
    out->running = (r[5] & 0x40u) != 0;
    bool frozen = (r[5] & 0x20u) != 0;
    out->progress = (uint16_t)(((uint16_t)r[9] << 8) | r[7]);
    out->idle = !out->running && !frozen;
    out->success = ((r[4] & 0x80u) != 0) && !out->running && !frozen;
}

void wipe_build_ata_start_args(const wipe_profile_t *profile,
                               uint8_t *out_feature,
                               uint16_t *out_sector_count,
                               uint64_t *out_lba)
{
    if (strcmp(profile->method, "ata-overwrite") == 0) {
        *out_feature = WIPE_ATA_OVERWRITE_FEAT;
        *out_sector_count = (uint16_t)profile->passes;
        *out_lba = (WIPE_ATA_OVERWRITE_KEY << 32) | (uint64_t)profile->pattern;
    } else {
        *out_feature = WIPE_ATA_BLOCK_FEAT;
        *out_sector_count = 0;
        *out_lba = WIPE_ATA_BLOCK_KEY;
    }
}

static int nvme_admin_cmd(int fd, uint8_t opcode, uint32_t cdw10,
                          void *buf, uint32_t size, uint32_t nsid,
                          char *err, size_t err_cap)
{
    struct wipe_nvme_cmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.opcode = opcode;
    cmd.nsid = nsid;
    cmd.cdw10 = cdw10;
    cmd.data_len = size;
    cmd.addr = (uint64_t)(uintptr_t)buf;
    cmd.timeout_ms = 30000;
    int rc = ioctl(fd, WIPE_NVME_ADMIN, &cmd);
    if (rc < 0) {
        set_err(err, err_cap, "NVMe ioctl failed: %s", strerror(errno));
        return -1;
    }
    if (rc != 0) {
        set_err(err, err_cap, "NVMe status 0x%x for opcode 0x%x", rc, opcode);
        return -1;
    }
    return 0;
}

static int nvme_get_log(int fd, uint8_t page, uint8_t out[512], char *err, size_t err_cap)
{
    memset(out, 0, 512);
    return nvme_admin_cmd(fd, 0x02, (127u << 16) | page, out, 512, 0xFFFFFFFFu, err, err_cap);
}

static int scsi_cmd(int fd, const uint8_t *cdb, uint8_t cdb_len,
                    const uint8_t *tx, uint32_t tx_len,
                    uint8_t *rx, uint32_t rx_len, size_t *rx_got,
                    uint8_t sense[96], size_t *sense_len,
                    struct wipe_sg_io *out_hdr,
                    char *err, size_t err_cap)
{
    struct wipe_sg_io hdr;
    memset(&hdr, 0, sizeof(hdr));
    memset(sense, 0, 96);
    uint8_t cdb_copy[16];
    memcpy(cdb_copy, cdb, cdb_len);

    uint32_t size = rx_len ? rx_len : tx_len;
    hdr.interface_id = 'S';
    hdr.dxfer_direction = rx_len ? -3 : (tx_len ? -2 : -1);
    hdr.cmd_len = cdb_len;
    hdr.mx_sb_len = 96;
    hdr.dxfer_len = size;
    hdr.dxferp = rx_len ? (void *)rx : (tx_len ? (void *)(uintptr_t)tx : NULL);
    hdr.cmdp = cdb_copy;
    hdr.sbp = sense;
    hdr.timeout = 30000;

    if (ioctl(fd, WIPE_SG_IO, &hdr) != 0 || hdr.host_status != 0 ||
        hdr.resid < 0 || (uint32_t)hdr.resid > size) {
        set_err(err, err_cap, "SCSI transport failed");
        return -1;
    }
    if (rx_got) *rx_got = size - (uint32_t)hdr.resid;
    if (sense_len) *sense_len = hdr.sb_len_wr;
    if (out_hdr) *out_hdr = hdr;
    return 0;
}

static int control_page_get(int fd, uint8_t page[12], char *err, size_t err_cap)
{
    uint8_t cdb[6] = { 0x1a, 8, 0x0a, 0, 16, 0 };
    uint8_t data[16];
    size_t got = 0;
    uint8_t sense[96];
    struct wipe_sg_io hdr;
    if (scsi_cmd(fd, cdb, 6, NULL, 0, data, 16, &got, sense, NULL, &hdr, err, err_cap) != 0)
        return -1;
    if (hdr.status != 0 || hdr.driver_status != 0 || got != 16 ||
        data[0] != 15 || data[3] != 0 || data[4] != 0x0a || data[5] != 0x0a) {
        set_err(err, err_cap, "Cannot read libata Control mode page");
        return -1;
    }
    memcpy(page, data + 4, 12);
    return 0;
}

static int control_page_set(int fd, const uint8_t page[12], char *err, size_t err_cap)
{
    uint8_t data[16];
    memset(data, 0, 4);
    memcpy(data + 4, page, 12);
    uint8_t cdb[6] = { 0x15, 0x10, 0, 0, 16, 0 };
    uint8_t sense[96];
    struct wipe_sg_io hdr;
    if (scsi_cmd(fd, cdb, 6, data, 16, NULL, 0, NULL, sense, NULL, &hdr, err, err_cap) != 0)
        return -1;
    if (hdr.status != 0 || hdr.driver_status != 0 || hdr.resid != 0) {
        set_err(err, err_cap, "Cannot select libata descriptor sense format");
        return -1;
    }
    return 0;
}

static int ata_cmd(int fd, uint8_t opcode, uint16_t feature, uint16_t sector_count,
                   uint64_t lba, bool extend, bool read_data,
                   uint8_t *out_512, uint8_t out_desc[14],
                   char *err, size_t err_cap)
{
    uint8_t cdb[16] = {
        0x85,
        (uint8_t)((read_data ? 8 : 6) | (extend ? 1 : 0)),
        read_data ? 0x0e : 0x20,
        (uint8_t)(feature >> 8), (uint8_t)(feature & 0xff),
        (uint8_t)(sector_count >> 8), (uint8_t)(sector_count & 0xff),
        (uint8_t)((lba >> 24) & 0xff), (uint8_t)(lba & 0xff),
        (uint8_t)((lba >> 32) & 0xff), (uint8_t)((lba >> 8) & 0xff),
        (uint8_t)((lba >> 40) & 0xff), (uint8_t)((lba >> 16) & 0xff),
        extend ? 0x40 : 0x00,
        opcode,
        0
    };
    uint8_t sense[96];
    size_t slen = 0;
    struct wipe_sg_io hdr;
    if (read_data) {
        size_t got = 0;
        if (scsi_cmd(fd, cdb, 16, NULL, 0, out_512, 512, &got, sense, &slen, &hdr, err, err_cap) != 0)
            return -1;
        if (hdr.status != 0 || hdr.driver_status != 0 || hdr.resid != 0) {
            set_err(err, err_cap, "ATA read failed");
            return -1;
        }
        return 0;
    }
    if (scsi_cmd(fd, cdb, 16, NULL, 0, NULL, 0, NULL, sense, &slen, &hdr, err, err_cap) != 0)
        return -1;
    if ((hdr.driver_status != 0 && hdr.driver_status != 8) || hdr.status != 2) {
        set_err(err, err_cap, "ATA transport or sense status failed");
        return -1;
    }
    uint8_t desc[14];
    if (wipe_ata_descriptor(sense, slen, desc, err, err_cap) != 0) return -1;
    if ((desc[13] & 0xa9u) != 0 || (extend && (desc[2] & 1u) == 0)) {
        set_err(err, err_cap, "ATA command failed or returned invalid taskfile registers");
        return -1;
    }
    if (out_desc) memcpy(out_desc, desc, 14);
    return 0;
}

static int ata_string(const uint8_t raw[512], size_t start_word, size_t words,
                      char *out, size_t cap, char *err, size_t err_cap)
{
    uint8_t swapped[64];
    if (words * 2 > sizeof(swapped)) {
        set_err(err, err_cap, "Invalid drive identity");
        return -1;
    }
    for (size_t i = 0; i < words; i++) {
        swapped[i * 2] = raw[(start_word + i) * 2 + 1];
        swapped[i * 2 + 1] = raw[(start_word + i) * 2];
    }
    return identify_string(swapped, words * 2, out, cap, err, err_cap);
}

static int ata_capacity(int fd, const uint16_t words[256], bool verify_limits,
                        uint64_t *out_bytes, char *err, size_t err_cap)
{
    if ((words[83] & 0xc400u) != 0x4400u) {
        set_err(err, err_cap, "ATA LBA48 capacity unavailable");
        return -1;
    }
    uint64_t sectors = (uint64_t)words[100] |
                       ((uint64_t)words[101] << 16) |
                       ((uint64_t)words[102] << 32) |
                       ((uint64_t)words[103] << 48);
    uint8_t native_max = 0;
    if ((words[86] & 0x8000u) && (words[119] & 0xc100u) == 0x4100u)
        native_max = 0x78;
    else if (words[82] & (1u << 10))
        native_max = 0x27;

    if (native_max && verify_limits) {
        uint8_t r[14];
        if (ata_cmd(fd, native_max, 0, 0, 0, true, false, NULL, r, err, err_cap) != 0)
            return -1;
        uint64_t lba = (uint64_t)r[7] | ((uint64_t)r[9] << 8) | ((uint64_t)r[11] << 16) |
                       ((uint64_t)r[6] << 24) | ((uint64_t)r[8] << 32) | ((uint64_t)r[10] << 40);
        if (sectors != lba + 1) {
            set_err(err, err_cap, "ATA capacity is restricted by HPA or AMAX");
            return -1;
        }
    }
    if (verify_limits && (words[83] & (1u << 11))) {
        uint8_t dco[512];
        if (ata_cmd(fd, 0xb1, 0xc2, 1, 0, false, true, dco, NULL, err, err_cap) != 0)
            return -1;
        unsigned int sum = 0;
        for (size_t i = 0; i < 512; i++) sum += dco[i];
        if (dco[510] != 0xa5 || (sum & 0xffu) != 0) {
            set_err(err, err_cap, "Invalid ATA DCO checksum");
            return -1;
        }
        uint64_t max_lba = 0;
        for (int i = 0; i < 6; i++) max_lba |= ((uint64_t)dco[6 + i] << (8 * i));
        if (sectors != max_lba + 1) {
            set_err(err, err_cap, "ATA capacity is restricted by a device configuration overlay");
            return -1;
        }
    }
    uint64_t logical_size = ((words[106] & 0xd000u) == 0x5000u)
        ? ((uint64_t)words[117] | ((uint64_t)words[118] << 16)) * 2ULL
        : 512ULL;
    *out_bytes = sectors * logical_size;
    return 0;
}

/* --- Drive handle --- */

typedef struct {
    wipe_target_t target;
    int block_fds[16];
    uint64_t sequences[16];
    size_t block_count;
    int fd;
    bool owns_ctrl_fd;
    bool exclusive;
    bool restore_dsense;
    uint8_t saved_ctrl_page[12];
    wipe_identity_t identity;
    unsigned int supported;
} wipe_drive_t;

static void drive_close(wipe_drive_t *d)
{
    if (d->restore_dsense && d->fd >= 0) {
        char ebuf[128] = "";
        if (control_page_set(d->fd, d->saved_ctrl_page, ebuf, sizeof(ebuf)) != 0) {
            char pbuf[256];
            sanitize_printable(ebuf, pbuf, sizeof(pbuf));
            fprintf(stderr, "Could not restore the live kernel's sense format: %s\n", pbuf);
        }
        d->restore_dsense = false;
    }
    if (d->owns_ctrl_fd && d->fd >= 0) {
        close(d->fd);
        d->fd = -1;
    }
    for (size_t i = 0; i < d->block_count; i++) {
        if (d->block_fds[i] >= 0) {
            close(d->block_fds[i]);
            d->block_fds[i] = -1;
        }
    }
    d->block_count = 0;
}

static int device_node_path(const char *sys_path, bool want_blk, char *out, size_t cap,
                            char *err, size_t err_cap)
{
    const char *name = path_basename(sys_path);
    for (const char *p = name; *p; p++) {
        if (!isalnum((unsigned char)*p) && *p != '_' && *p != '!' && *p != '-') {
            set_err(err, err_cap, "Unrecognized device name");
            return -1;
        }
    }
    snprintf(out, cap, "/dev/%s", name);
    struct stat st;
    if (lstat(out, &st) != 0) {
        set_err(err, err_cap, "Cannot stat %s", out);
        return -1;
    }
    char expected[32], actual[32];
    fmt_dev_id(st.st_rdev, actual, sizeof(actual));
    if ((want_blk ? !S_ISBLK(st.st_mode) : !S_ISCHR(st.st_mode)) ||
        read_attr(sys_path, "dev", expected, sizeof(expected)) != 0 ||
        strcmp(actual, expected) != 0) {
        set_err(err, err_cap, "Device node identity mismatch");
        return -1;
    }
    return 0;
}

static int disk_sequence(int fd, const char *sys_path, uint64_t *out_seq,
                         char *err, size_t err_cap)
{
    uint64_t seq = 0;
    if (ioctl(fd, WIPE_BLKGETDISKSEQ, &seq) != 0) {
        set_err(err, err_cap, "BLKGETDISKSEQ failed");
        return -1;
    }
    char attr_seq[64], seq_str[64];
    snprintf(seq_str, sizeof(seq_str), "%" PRIu64, seq);
    if (read_attr(sys_path, "diskseq", attr_seq, sizeof(attr_seq)) != 0 ||
        strcmp(seq_str, attr_seq) != 0) {
        set_err(err, err_cap, "Block device was replaced");
        return -1;
    }
    *out_seq = seq;
    return 0;
}

static int cmp_u32(const void *a, const void *b)
{
    uint32_t x = *(const uint32_t *)a;
    uint32_t y = *(const uint32_t *)b;
    return (x > y) - (x < y);
}

static int drive_identify(wipe_drive_t *d, wipe_identity_t *out, unsigned int *out_supp,
                          char *err, size_t err_cap)
{
    memset(out, 0, sizeof(*out));
    *out_supp = 0;
    uint64_t capacity = 0;
    for (size_t i = 0; i < d->target.disk_count; i++) {
        char sz[64];
        if (read_attr(d->target.disks[i], "size", sz, sizeof(sz)) != 0) {
            set_err(err, err_cap, "Cannot read disk size");
            return -1;
        }
        capacity += strtoull(sz, NULL, 10) * 512ULL;
    }
    out->capacity = capacity;

    if (d->target.protocol == WIPE_PROTO_NVME) {
        uint8_t ctrl[4096];
        if (nvme_admin_cmd(d->fd, 0x06, 1, ctrl, sizeof(ctrl), 0, err, err_cap) != 0)
            return -1;
        if (ctrl[76] & 3u) {
            set_err(err, err_cap, "NVMe controller supports shared or multi-port scope");
            return -1;
        }
        if (read_le32(ctrl + 328) & 2u)
            *out_supp |= WIPE_SUPP_NVME_BLOCK;

        uint8_t ns_raw[4096];
        if (nvme_admin_cmd(d->fd, 0x06, 2, ns_raw, sizeof(ns_raw), 0, err, err_cap) != 0)
            return -1;
        uint32_t active[1024];
        for (size_t i = 0; i < 1024; i++) active[i] = read_le32(ns_raw + i * 4);

        uint32_t ids[64];
        size_t n = d->target.disk_count;
        if (n > 64) n = 64;
        for (size_t i = 0; i < n; i++) {
            char ns_str[32];
            if (read_attr(d->target.disks[i], "nsid", ns_str, sizeof(ns_str)) != 0) {
                set_err(err, err_cap, "Cannot read NVMe namespace ID");
                return -1;
            }
            ids[i] = (uint32_t)strtoul(ns_str, NULL, 10);
        }
        qsort(ids, n, sizeof(ids[0]), cmp_u32);
        if (wipe_nvme_validate_namespaces(active, ids, n, err, err_cap) != 0)
            return -1;
        memcpy(out->namespaces, ids, n * sizeof(uint32_t));
        out->ns_count = n;
        if (identify_string(ctrl + 24, 40, out->model, sizeof(out->model), err, err_cap) != 0 ||
            identify_string(ctrl + 4, 20, out->serial, sizeof(out->serial), err, err_cap) != 0 ||
            identify_string(ctrl + 64, 8, out->firmware, sizeof(out->firmware), err, err_cap) != 0)
            return -1;
        snprintf(out->media, sizeof(out->media), "ssd");
        return 0;
    }

    uint8_t raw[512];
    if (ata_cmd(d->fd, 0xec, 0, 1, 0, false, true, raw, NULL, err, err_cap) != 0)
        return -1;
    uint16_t words[256];
    for (size_t i = 0; i < 256; i++) words[i] = read_le16(raw + i * 2);
    if (words[76] == 0 || words[76] == 0xffffu) {
        set_err(err, err_cap, "SATA transport not identified");
        return -1;
    }
    if (words[59] & 0x1000u) {
        if (words[59] & 0x8000u) *out_supp |= WIPE_SUPP_ATA_BLOCK;
        if (words[59] & 0x4000u) *out_supp |= WIPE_SUPP_ATA_OVERWRITE;
    }
    if (words[128] & 4u) {
        set_err(err, err_cap, "ATA Security is locked");
        return -1;
    }
    uint64_t ata_cap = 0;
    if (ata_capacity(d->fd, words, d->exclusive, &ata_cap, err, err_cap) != 0)
        return -1;
    if (capacity != ata_cap) {
        set_err(err, err_cap, "ATA capacity mismatch");
        return -1;
    }
    if (words[217] == 1) snprintf(out->media, sizeof(out->media), "ssd");
    else if (words[217] >= 0x401 && words[217] <= 0xfffe) snprintf(out->media, sizeof(out->media), "hdd");
    else snprintf(out->media, sizeof(out->media), "unknown");

    if (ata_string(raw, 27, 20, out->model, sizeof(out->model), err, err_cap) != 0 ||
        ata_string(raw, 10, 10, out->serial, sizeof(out->serial), err, err_cap) != 0 ||
        ata_string(raw, 23, 4, out->firmware, sizeof(out->firmware), err, err_cap) != 0)
        return -1;
    return 0;
}

static bool identity_equal(const wipe_identity_t *a, const wipe_identity_t *b)
{
    if (strcmp(a->model, b->model) != 0 ||
        strcmp(a->serial, b->serial) != 0 ||
        strcmp(a->firmware, b->firmware) != 0 ||
        strcmp(a->media, b->media) != 0 ||
        a->capacity != b->capacity ||
        a->ns_count != b->ns_count)
        return false;
    for (size_t i = 0; i < a->ns_count; i++) {
        if (a->namespaces[i] != b->namespaces[i]) return false;
    }
    return true;
}

static int drive_verify_identity(wipe_drive_t *d, char *err, size_t err_cap)
{
    for (size_t i = 0; i < d->block_count; i++) {
        uint64_t seq = 0;
        if (disk_sequence(d->block_fds[i], d->target.disks[i], &seq, err, err_cap) != 0 ||
            seq != d->sequences[i]) {
            set_err(err, err_cap, "Target identity changed");
            return -1;
        }
    }
    wipe_identity_t cur;
    unsigned int supp = 0;
    if (drive_identify(d, &cur, &supp, err, err_cap) != 0) return -1;
    if (!identity_equal(&cur, &d->identity)) {
        set_err(err, err_cap, "Target identity changed");
        return -1;
    }
    d->supported = supp;
    return 0;
}

static int drive_open(wipe_drive_t *d, const wipe_target_t *target,
                      const wipe_identity_t *expected, char *err, size_t err_cap)
{
    memset(d, 0, sizeof(*d));
    d->target = *target;
    d->fd = -1;
    for (size_t i = 0; i < 16; i++) d->block_fds[i] = -1;

    bool excl = (expected != NULL);
    for (size_t i = 0; i < target->disk_count; i++) {
        char node[PATH_MAX];
        if (device_node_path(target->disks[i], true, node, sizeof(node), err, err_cap) != 0)
            goto fail;
        int flags = (excl ? (O_RDWR | O_EXCL) : O_RDONLY) | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW;
        int fd = open(node, flags);
        if (fd < 0) {
            set_err(err, err_cap, "Cannot open %s: %s", node, strerror(errno));
            goto fail;
        }
        d->block_fds[d->block_count++] = fd;
        struct stat st;
        char actual[32], exp_dev[32];
        if (fstat(fd, &st) != 0 ||
            read_attr(target->disks[i], "dev", exp_dev, sizeof(exp_dev)) != 0 ||
            (fmt_dev_id(st.st_rdev, actual, sizeof(actual)), strcmp(actual, exp_dev) != 0)) {
            set_err(err, err_cap, "Block device changed");
            goto fail;
        }
        if (disk_sequence(fd, target->disks[i], &d->sequences[i], err, err_cap) != 0)
            goto fail;
    }
    d->fd = d->block_fds[0];
    if (target->protocol == WIPE_PROTO_NVME) {
        char cnode[PATH_MAX];
        if (!target->has_controller ||
            device_node_path(target->controller, false, cnode, sizeof(cnode), err, err_cap) != 0)
            goto fail;
        int flags = (excl ? O_RDWR : O_RDONLY) | O_CLOEXEC | O_NOFOLLOW;
        int cfd = open(cnode, flags);
        if (cfd < 0) {
            set_err(err, err_cap, "Cannot open %s: %s", cnode, strerror(errno));
            goto fail;
        }
        d->fd = cfd;
        d->owns_ctrl_fd = true;
        struct stat st;
        char actual[32], exp_dev[32];
        if (fstat(cfd, &st) != 0 ||
            read_attr(target->controller, "dev", exp_dev, sizeof(exp_dev)) != 0 ||
            (fmt_dev_id(st.st_rdev, actual, sizeof(actual)), strcmp(actual, exp_dev) != 0)) {
            set_err(err, err_cap, "NVMe controller changed");
            goto fail;
        }
    }

    if (drive_identify(d, &d->identity, &d->supported, err, err_cap) != 0)
        goto fail;

    if (excl) {
        if (!identity_equal(&d->identity, expected)) {
            set_err(err, err_cap, "Selected drive changed");
            goto fail;
        }
        if (target->protocol == WIPE_PROTO_ATA) {
            uint8_t page[12];
            if (control_page_get(d->fd, page, err, err_cap) != 0) goto fail;
            if ((page[2] & 4u) == 0) {
                memcpy(d->saved_ctrl_page, page, 12);
                d->restore_dsense = true;
                uint8_t en[12];
                memcpy(en, page, 12);
                en[2] |= 4u;
                if (control_page_set(d->fd, en, err, err_cap) != 0) goto fail;
                uint8_t verify_pg[12];
                if (control_page_get(d->fd, verify_pg, err, err_cap) != 0 ||
                    (verify_pg[2] & 4u) == 0) {
                    set_err(err, err_cap, "libata did not enable descriptor sense");
                    goto fail;
                }
            }
        }
        d->exclusive = true;
        if (drive_verify_identity(d, err, err_cap) != 0) goto fail;
    }
    return 0;

fail:
    drive_close(d);
    return -1;
}

static int drive_status(wipe_drive_t *d, wipe_status_t *out, char *err, size_t err_cap)
{
    if (d->target.protocol == WIPE_PROTO_NVME) {
        uint8_t log[512];
        if (nvme_get_log(d->fd, 0x81, log, err, err_cap) != 0) return -1;
        return wipe_nvme_parse_status(log, out);
    }
    uint8_t r[14];
    if (ata_cmd(d->fd, 0xb4, 0, 0, 0, true, false, NULL, r, err, err_cap) != 0)
        return -1;
    wipe_ata_parse_status(r, out);
    return 0;
}

static int drive_health(wipe_drive_t *d, wipe_health_t *out, char *err, size_t err_cap)
{
    memset(out, 0, sizeof(*out));
    if (d->target.protocol == WIPE_PROTO_NVME) {
        uint8_t log[512];
        if (nvme_get_log(d->fd, 2, log, err, err_cap) != 0) return -1;
        out->is_nvme = true;
        out->warning = log[0];
        out->media_errors = read_le64(log + 160);
        out->error_log_entries = read_le64(log + 176);
        return 0;
    }
    uint8_t r[14];
    if (ata_cmd(d->fd, 0xb0, 0xda, 0, 0xc24f00ULL, false, false, NULL, r, err, err_cap) != 0)
        return -1;
    bool ok_sig = (r[9] == 0x4f && r[11] == 0xc2);
    bool bad_sig = (r[9] == 0xf4 && r[11] == 0x2c);
    if (!ok_sig && !bad_sig) {
        set_err(err, err_cap, "Unrecognized ATA SMART result");
        return -1;
    }
    out->warning = ok_sig ? 0u : 1u;
    bytes_to_hex(r, 14, out->registers_hex, sizeof(out->registers_hex));
    return 0;
}

static int drive_start_sanitize(wipe_drive_t *d, const wipe_profile_t *profile,
                                char *err, size_t err_cap)
{
    if (strcmp(profile->method, "nvme-block") == 0) {
        return nvme_admin_cmd(d->fd, 0x84, 2, NULL, 0, 0, err, err_cap);
    }
    uint8_t feat = 0;
    uint16_t sc = 0;
    uint64_t lba = 0;
    wipe_build_ata_start_args(profile, &feat, &sc, &lba);
    return ata_cmd(d->fd, 0xb4, feat, sc, lba, true, false, NULL, NULL, err, err_cap);
}

/* --- Profile loading & matching --- */

static bool valid_trimmed_string(const char *s, size_t max_len)
{
    size_t len = strlen(s);
    if (len == 0 || len > max_len) return false;
    if (isspace((unsigned char)s[0]) || isspace((unsigned char)s[len - 1])) return false;
    return is_all_printable(s);
}

static int read_fd_bounded(int fd, char **out_data, size_t *out_len,
                           char digest_hex[65], char *err, size_t err_cap)
{
    char *buf = malloc(WIPE_MAX_RECORD + 2);
    if (!buf) {
        set_err(err, err_cap, "Out of memory");
        return -1;
    }
    size_t total = 0;
    for (;;) {
        ssize_t n = read(fd, buf + total, (WIPE_MAX_RECORD + 1) - total);
        if (n < 0) {
            if (errno == EINTR) continue;
            free(buf);
            set_err(err, err_cap, "Read failed: %s", strerror(errno));
            return -1;
        }
        if (n == 0) break;
        total += (size_t)n;
        if (total > WIPE_MAX_RECORD) {
            free(buf);
            set_err(err, err_cap, "Record exceeds size limit");
            return -1;
        }
    }
    buf[total] = '\0';
    if (digest_hex) {
        tam_sha256_t ctx;
        uint8_t dig[TAM_SHA256_LEN];
        tam_sha256_init(&ctx);
        tam_sha256_update(&ctx, buf, total);
        tam_sha256_final(&ctx, dig);
        tam_sha256_hex(dig, digest_hex);
    }
    *out_data = buf;
    *out_len = total;
    return 0;
}

static int parse_profile_object(tam_json_t *j, wipe_profile_t *p, char *err, size_t err_cap)
{
    memset(p, 0, sizeof(*p));
    bool has_cap = false, has_deadline = false;
    tam_json_type_t t;
    while ((t = tam_json_next(j)) != TAM_JSON_OBJECT_END) {
        if (t != TAM_JSON_KEY) {
            set_err(err, err_cap, "Invalid drive profile");
            return -1;
        }
        char key[64];
        if (tam_json_string_buf(j, key, sizeof(key), NULL) != 0) {
            set_err(err, err_cap, "Invalid drive profile key");
            return -1;
        }
        tam_json_type_t vt = tam_json_next(j);
        if (vt == TAM_JSON_STRING) {
            char *dst = NULL;
            size_t cap = 0;
            if (strcmp(key, "id") == 0) { dst = p->id; cap = sizeof(p->id); }
            else if (strcmp(key, "approved_by") == 0) { dst = p->approved_by; cap = sizeof(p->approved_by); }
            else if (strcmp(key, "vendor") == 0) { dst = p->vendor; cap = sizeof(p->vendor); }
            else if (strcmp(key, "model") == 0) { dst = p->model; cap = sizeof(p->model); }
            else if (strcmp(key, "firmware") == 0) { dst = p->firmware; cap = sizeof(p->firmware); }
            else if (strcmp(key, "media") == 0) { dst = p->media; cap = sizeof(p->media); }
            else if (strcmp(key, "method") == 0) { dst = p->method; cap = sizeof(p->method); }
            else if (strcmp(key, "ieee_clause") == 0) { dst = p->ieee_clause; cap = sizeof(p->ieee_clause); }
            else if (strcmp(key, "vendor_evidence") == 0) { dst = p->vendor_evidence; cap = sizeof(p->vendor_evidence); }
            else if (strcmp(key, "coverage") == 0) { dst = p->coverage; cap = sizeof(p->coverage); }
            if (dst && tam_json_string_buf(j, dst, cap, NULL) != 0) {
                set_err(err, err_cap, "Invalid %s", key);
                return -1;
            }
        } else if (vt == TAM_JSON_NUMBER) {
            uint64_t val = 0;
            if (tam_json_u64(j, &val) != 0) {
                set_err(err, err_cap, "Invalid %s", key);
                return -1;
            }
            if (strcmp(key, "capacity") == 0) { p->capacity = val; has_cap = true; }
            else if (strcmp(key, "deadline_seconds") == 0) { p->deadline_seconds = val; has_deadline = true; }
            else if (strcmp(key, "passes") == 0) { p->passes = (unsigned int)val; p->has_passes = true; }
            else if (strcmp(key, "pattern") == 0) { p->pattern = (uint32_t)val; p->has_pattern = true; }
        } else {
            if (tam_json_skip(j) != 0) {
                set_err(err, err_cap, "Invalid drive profile");
                return -1;
            }
        }
    }

    if (!valid_trimmed_string(p->id, 500) || !valid_trimmed_string(p->vendor, 500) ||
        !valid_trimmed_string(p->model, 500) || !valid_trimmed_string(p->firmware, 500) ||
        !valid_trimmed_string(p->ieee_clause, 500) || !valid_trimmed_string(p->vendor_evidence, 500) ||
        !valid_trimmed_string(p->coverage, 500) || !valid_trimmed_string(p->approved_by, 500)) {
        set_err(err, err_cap, "Invalid drive profile string field");
        return -1;
    }
    if (strcmp(p->method, "nvme-block") == 0 && strcmp(p->media, "ssd") == 0) {
        p->protocol = WIPE_PROTO_NVME;
    } else if (strcmp(p->method, "ata-block") == 0 && strcmp(p->media, "ssd") == 0) {
        p->protocol = WIPE_PROTO_ATA;
    } else if (strcmp(p->method, "ata-overwrite") == 0 && strcmp(p->media, "hdd") == 0) {
        p->protocol = WIPE_PROTO_ATA;
        if (!p->has_passes || p->passes < 1 || p->passes > 7 || !p->has_pattern) {
            set_err(err, err_cap, "Invalid ata-overwrite parameters");
            return -1;
        }
    } else {
        set_err(err, err_cap, "Invalid method for media");
        return -1;
    }
    if (!has_cap || p->capacity == 0 || !has_deadline ||
        p->deadline_seconds < 1 || p->deadline_seconds > 7ULL * 86400ULL) {
        set_err(err, err_cap, "Invalid capacity or deadline_seconds");
        return -1;
    }
    return 0;
}

static int load_profiles(const wipe_mount_t *table, size_t table_count,
                         wipe_profile_t *out, size_t max_out, size_t *out_count,
                         char digest_hex[65], char *err, size_t err_cap)
{
    *out_count = 0;
    const wipe_mount_t *lower = mounted_here(table, table_count, WIPE_LOWER_MNT, err, err_cap);
    if (!lower) return -1;

    int fd = open(WIPE_PROFILES_IMG, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        set_err(err, err_cap, "Approval list must be on the immutable live image");
        return -1;
    }
    struct stat st;
    int mid = get_mount_id(fd, err, err_cap);
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != 0 ||
        (st.st_mode & 0022) != 0 || mid != lower->id) {
        close(fd);
        set_err(err, err_cap, "Approval list must be on the immutable live image");
        return -1;
    }
    char *raw = NULL;
    size_t len = 0;
    int rc = read_fd_bounded(fd, &raw, &len, digest_hex, err, err_cap);
    close(fd);
    if (rc != 0) return -1;

    tam_json_t j;
    if (tam_json_init(&j, raw, len, NULL) != 0 || tam_json_next(&j) != TAM_JSON_OBJECT_START) {
        free(raw);
        set_err(err, err_cap, "Invalid approval list");
        return -1;
    }
    bool schema_ok = false, have_profiles = false;
    tam_json_type_t t;
    while ((t = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
        if (t != TAM_JSON_KEY) { free(raw); set_err(err, err_cap, "Invalid approval list"); return -1; }
        if (tam_json_string_eq_cstr(&j, "schema")) {
            uint64_t s = 0;
            if (tam_json_next(&j) == TAM_JSON_NUMBER && tam_json_u64(&j, &s) == 0 && s == 1)
                schema_ok = true;
        } else if (tam_json_string_eq_cstr(&j, "profiles")) {
            if (tam_json_next(&j) != TAM_JSON_ARRAY_START) {
                free(raw);
                set_err(err, err_cap, "Invalid approval list");
                return -1;
            }
            have_profiles = true;
            tam_json_type_t pt;
            while ((pt = tam_json_next(&j)) != TAM_JSON_ARRAY_END) {
                if (pt != TAM_JSON_OBJECT_START || *out_count >= max_out) {
                    free(raw);
                    set_err(err, err_cap, "Invalid drive profile");
                    return -1;
                }
                if (parse_profile_object(&j, &out[*out_count], err, err_cap) != 0) {
                    free(raw);
                    return -1;
                }
                for (size_t k = 0; k < *out_count; k++) {
                    if (out[k].protocol == out[*out_count].protocol &&
                        strcmp(out[k].model, out[*out_count].model) == 0 &&
                        strcmp(out[k].firmware, out[*out_count].firmware) == 0 &&
                        strcmp(out[k].media, out[*out_count].media) == 0 &&
                        out[k].capacity == out[*out_count].capacity) {
                        free(raw);
                        set_err(err, err_cap, "Ambiguous drive approval");
                        return -1;
                    }
                }
                (*out_count)++;
            }
        } else {
            if (tam_json_skip(&j) != 0) { free(raw); set_err(err, err_cap, "Invalid approval list"); return -1; }
        }
    }
    free(raw);
    if (!schema_ok || !have_profiles) {
        set_err(err, err_cap, "Invalid approval list");
        return -1;
    }
    return 0;
}

const wipe_profile_t *wipe_profile_find(const wipe_profile_t *profiles,
                                        size_t count,
                                        wipe_proto_t protocol,
                                        const wipe_identity_t *id,
                                        unsigned int supported_mask,
                                        char *err, size_t err_cap)
{
    for (size_t i = 0; i < count; i++) {
        const wipe_profile_t *p = &profiles[i];
        if (p->protocol == protocol &&
            strcmp(p->model, id->model) == 0 &&
            strcmp(p->firmware, id->firmware) == 0 &&
            strcmp(p->media, id->media) == 0 &&
            p->capacity == id->capacity) {
            unsigned int need = 0;
            if (strcmp(p->method, "nvme-block") == 0) need = WIPE_SUPP_NVME_BLOCK;
            else if (strcmp(p->method, "ata-block") == 0) need = WIPE_SUPP_ATA_BLOCK;
            else if (strcmp(p->method, "ata-overwrite") == 0) need = WIPE_SUPP_ATA_OVERWRITE;
            if ((supported_mask & need) == 0) {
                set_err(err, err_cap, "Approved method unavailable on drive");
                return NULL;
            }
            return p;
        }
    }
    set_err(err, err_cap, "Model, firmware and capacity lack a reviewed profile");
    return NULL;
}

/* --- Journaling, atomic publish, and validation --- */

static int write_new_file(int dir_fd, const char *name, const char *data, size_t len,
                          char *err, size_t err_cap)
{
    int fd = openat(dir_fd, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        set_err(err, err_cap, "Cannot create %s: %s", name, strerror(errno));
        return -1;
    }
    size_t written = 0;
    while (written < len) {
        ssize_t n = write(fd, data + written, len - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            int saved = errno;
            close(fd);
            set_err(err, err_cap, "Write failed for %s: %s", name, strerror(saved));
            return -1;
        }
        written += (size_t)n;
    }
    if (fsync(fd) != 0) {
        int saved = errno;
        close(fd);
        set_err(err, err_cap, "fsync failed for %s: %s", name, strerror(saved));
        return -1;
    }
    close(fd);
    if (fsync(dir_fd) != 0) {
        set_err(err, err_cap, "Directory fsync failed: %s", strerror(errno));
        return -1;
    }
    return 0;
}

static bool event_present(int dir_fd, const char *name)
{
    char fname[128];
    snprintf(fname, sizeof(fname), "%s.json", name);
    struct stat st;
    return fstatat(dir_fd, fname, &st, AT_SYMLINK_NOFOLLOW) == 0;
}

static int read_event_raw(int dir_fd, const char *name, char **out_raw, size_t *out_len,
                          char *err, size_t err_cap)
{
    char fname[128];
    snprintf(fname, sizeof(fname), "%s.json", name);
    int fd = openat(dir_fd, fname, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        set_err(err, err_cap, "Cannot open %s: %s", fname, strerror(errno));
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        set_err(err, err_cap, "Evidence must be a regular file");
        return -1;
    }
    int rc = read_fd_bounded(fd, out_raw, out_len, NULL, err, err_cap);
    close(fd);
    return rc;
}

int wipe_publish_result(int dir_fd, const char *record_json,
                        const char *certificate, char *err, size_t err_cap)
{
    struct stat st;
    if (fstatat(dir_fd, "result", &st, AT_SYMLINK_NOFOLLOW) == 0) {
        set_err(err, err_cap, "Attempt already has a validation decision");
        return -1;
    }
    char hex[33];
    random_hex16(hex);
    char staging[64];
    snprintf(staging, sizeof(staging), ".result-%s", hex);
    if (mkdirat(dir_fd, staging, 0700) != 0) {
        set_err(err, err_cap, "Cannot create staging directory: %s", strerror(errno));
        return -1;
    }
    int stage_fd = openat(dir_fd, staging, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (stage_fd < 0) {
        set_err(err, err_cap, "Cannot open staging directory: %s", strerror(errno));
        return -1;
    }
    int rc = write_new_file(stage_fd, "record.json", record_json, strlen(record_json), err, err_cap);
    if (rc == 0 && certificate && certificate[0]) {
        rc = write_new_file(stage_fd, "certificate.txt", certificate, strlen(certificate), err, err_cap);
    }
    close(stage_fd);
    if (rc != 0) return -1;

    if (renameat(dir_fd, staging, dir_fd, "result") != 0) {
        set_err(err, err_cap, "Cannot publish result directory: %s", strerror(errno));
        return -1;
    }
    (void)fsync(dir_fd);
    return 0;
}

static char *default_prompt(const char *label, bool empty, void *ctx,
                            char *buf, size_t cap)
{
    (void)ctx;
    fputs(label, stdout);
    fflush(stdout);
    if (!fgets(buf, (int)cap, stdin)) return NULL;
    size_t len = strlen(buf);
    if (len == 0 || buf[len - 1] != '\n') return NULL;
    buf[--len] = '\0';
    while (len > 0 && isspace((unsigned char)buf[len - 1])) buf[--len] = '\0';
    size_t start = 0;
    while (buf[start] && isspace((unsigned char)buf[start])) start++;
    if (start > 0) memmove(buf, buf + start, len - start + 1);
    if ((!empty && buf[0] == '\0') || !is_all_printable(buf)) return NULL;
    return buf;
}

static bool json_get_top_str(const char *json, size_t len, const char *want_key,
                             char *out, size_t cap)
{
    tam_json_t j;
    if (tam_json_init(&j, json, len, NULL) != 0 || tam_json_next(&j) != TAM_JSON_OBJECT_START)
        return false;
    tam_json_type_t t;
    while ((t = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
        if (t != TAM_JSON_KEY) return false;
        if (tam_json_string_eq_cstr(&j, want_key)) {
            if (tam_json_next(&j) == TAM_JSON_STRING &&
                tam_json_string_buf(&j, out, cap, NULL) == 0)
                return true;
            return false;
        }
        if (tam_json_skip(&j) != 0) return false;
    }
    return false;
}

static bool json_get_top_u64(const char *json, size_t len, const char *want_key, uint64_t *out)
{
    tam_json_t j;
    if (tam_json_init(&j, json, len, NULL) != 0 || tam_json_next(&j) != TAM_JSON_OBJECT_START)
        return false;
    tam_json_type_t t;
    while ((t = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
        if (t != TAM_JSON_KEY) return false;
        if (tam_json_string_eq_cstr(&j, want_key)) {
            return tam_json_next(&j) == TAM_JSON_NUMBER && tam_json_u64(&j, out) == 0;
        }
        if (tam_json_skip(&j) != 0) return false;
    }
    return false;
}

static bool json_get_nested_str(const char *json, size_t len,
                                const char *obj_key, const char *sub_key,
                                char *out, size_t cap)
{
    tam_json_t j;
    if (tam_json_init(&j, json, len, NULL) != 0 || tam_json_next(&j) != TAM_JSON_OBJECT_START)
        return false;
    tam_json_type_t t;
    while ((t = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
        if (t != TAM_JSON_KEY) return false;
        if (tam_json_string_eq_cstr(&j, obj_key)) {
            if (tam_json_next(&j) != TAM_JSON_OBJECT_START) return false;
            tam_json_type_t st;
            while ((st = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
                if (st != TAM_JSON_KEY) return false;
                if (tam_json_string_eq_cstr(&j, sub_key)) {
                    if (tam_json_next(&j) == TAM_JSON_STRING &&
                        tam_json_string_buf(&j, out, cap, NULL) == 0)
                        return true;
                    return false;
                }
                if (tam_json_skip(&j) != 0) return false;
            }
            return false;
        }
        if (tam_json_skip(&j) != 0) return false;
    }
    return false;
}

static bool json_get_nested_u64(const char *json, size_t len,
                                const char *obj_key, const char *sub_key,
                                uint64_t *out)
{
    tam_json_t j;
    if (tam_json_init(&j, json, len, NULL) != 0 || tam_json_next(&j) != TAM_JSON_OBJECT_START)
        return false;
    tam_json_type_t t;
    while ((t = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
        if (t != TAM_JSON_KEY) return false;
        if (tam_json_string_eq_cstr(&j, obj_key)) {
            if (tam_json_next(&j) != TAM_JSON_OBJECT_START) return false;
            tam_json_type_t st;
            while ((st = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
                if (st != TAM_JSON_KEY) return false;
                if (tam_json_string_eq_cstr(&j, sub_key)) {
                    return tam_json_next(&j) == TAM_JSON_NUMBER && tam_json_u64(&j, out) == 0;
                }
                if (tam_json_skip(&j) != 0) return false;
            }
            return false;
        }
        if (tam_json_skip(&j) != 0) return false;
    }
    return false;
}

static bool json_get_nested_bool(const char *json, size_t len,
                                 const char *obj_key, const char *sub_key,
                                 bool *out)
{
    tam_json_t j;
    if (tam_json_init(&j, json, len, NULL) != 0 || tam_json_next(&j) != TAM_JSON_OBJECT_START)
        return false;
    tam_json_type_t t;
    while ((t = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
        if (t != TAM_JSON_KEY) return false;
        if (tam_json_string_eq_cstr(&j, obj_key)) {
            if (tam_json_next(&j) != TAM_JSON_OBJECT_START) return false;
            tam_json_type_t st;
            while ((st = tam_json_next(&j)) != TAM_JSON_OBJECT_END) {
                if (st != TAM_JSON_KEY) return false;
                if (tam_json_string_eq_cstr(&j, sub_key)) {
                    tam_json_type_t vt = tam_json_next(&j);
                    if (vt == TAM_JSON_TRUE) { *out = true; return true; }
                    if (vt == TAM_JSON_FALSE) { *out = false; return true; }
                    return false;
                }
                if (tam_json_skip(&j) != 0) return false;
            }
            return false;
        }
        if (tam_json_skip(&j) != 0) return false;
    }
    return false;
}

int wipe_validate_dir(int dir_fd, const char *approval_digest,
                      char *(*prompt_fn)(const char *label, bool empty, void *ctx,
                                         char *buf, size_t cap),
                      void *prompt_ctx,
                      char *outcome, size_t outcome_cap,
                      char *err, size_t err_cap)
{
    if (!prompt_fn) prompt_fn = default_prompt;
    char *attempt = NULL;
    size_t alen = 0;
    if (read_event_raw(dir_fd, "attempt", &attempt, &alen, err, err_cap) != 0)
        return -1;

    uint64_t schema = 0;
    char sha[128] = "";
    if (!json_get_top_u64(attempt, alen, "schema", &schema) || schema != 1 ||
        !json_get_top_str(attempt, alen, "profile_sha256", sha, sizeof(sha)) ||
        strcmp(sha, approval_digest) != 0) {
        free(attempt);
        set_err(err, err_cap, "Evidence does not match this wipe image");
        return -1;
    }

    if (!event_present(dir_fd, "verified")) {
        free(attempt);
        if (event_present(dir_fd, "reviewed")) {
            set_err(err, err_cap, "Attempt already reviewed");
            return -1;
        }
        puts("This attempt has no verified outcome. Firmware may still be sanitizing.");
        if (event_present(dir_fd, "failure")) {
            char *fail_raw = NULL;
            size_t flen = 0;
            if (read_event_raw(dir_fd, "failure", &fail_raw, &flen, err, err_cap) == 0) {
                char reason[512] = "";
                if (json_get_top_str(fail_raw, flen, "reason", reason, sizeof(reason))) {
                    char pbuf[512];
                    sanitize_printable(reason, pbuf, sizeof(pbuf));
                    puts(pbuf);
                }
                free(fail_raw);
            }
        }
        char ack[64], reviewer[256], findings[512];
        if (!prompt_fn("Type REVIEWED to acknowledge investigation of this attempt: ",
                       false, prompt_ctx, ack, sizeof(ack)) ||
            strcmp(ack, "REVIEWED") != 0) {
            set_err(err, err_cap, "Review cancelled");
            return -1;
        }
        if (!prompt_fn("Reviewer: ", false, prompt_ctx, reviewer, sizeof(reviewer)) ||
            !prompt_fn("Findings and retry rationale: ", false, prompt_ctx, findings, sizeof(findings))) {
            set_err(err, err_cap, "Enter printable text");
            return -1;
        }
        char ts[64];
        utc_timestamp(ts, sizeof(ts));
        tam_str_t rec = tam_str_new("{\n  ");
        rec = tam_str_cat_json_kv(rec, "findings", findings);
        rec = tam_str_cat(rec, ",\n  ");
        rec = tam_str_cat_json_kv(rec, "reviewer", reviewer);
        rec = tam_str_cat(rec, ",\n  ");
        rec = tam_str_cat_json_kv(rec, "time", ts);
        rec = tam_str_cat(rec, "\n}\n");
        int wrc = write_new_file(dir_fd, "reviewed.json", rec, strlen(rec), err, err_cap);
        tam_str_free(rec);
        if (wrc != 0) return -1;
        snprintf(outcome, outcome_cap, "reviewed-indeterminate");
        return 0;
    }

    char *verified = NULL, *intent = NULL, *submitted = NULL;
    size_t vlen = 0, ilen = 0, slen = 0;
    if (read_event_raw(dir_fd, "verified", &verified, &vlen, err, err_cap) != 0 ||
        read_event_raw(dir_fd, "submission-intent", &intent, &ilen, err, err_cap) != 0 ||
        read_event_raw(dir_fd, "submitted", &submitted, &slen, err, err_cap) != 0) {
        free(attempt); free(verified); free(intent); free(submitted);
        return -1;
    }

    char aid[128] = "", vid[128] = "";
    char t_start[64] = "", t_intent[64] = "", t_sub[64] = "", t_ver[64] = "";
    bool v_ok = false;
    bool consistent = json_get_top_str(attempt, alen, "id", aid, sizeof(aid)) &&
                      json_get_top_str(verified, vlen, "id", vid, sizeof(vid)) &&
                      strcmp(aid, vid) == 0 &&
                      !event_present(dir_fd, "failure") &&
                      json_get_top_str(attempt, alen, "started", t_start, sizeof(t_start)) &&
                      json_get_top_str(intent, ilen, "time", t_intent, sizeof(t_intent)) &&
                      json_get_top_str(submitted, slen, "time", t_sub, sizeof(t_sub)) &&
                      json_get_top_str(verified, vlen, "time", t_ver, sizeof(t_ver)) &&
                      strcmp(t_start, t_intent) <= 0 &&
                      strcmp(t_intent, t_sub) <= 0 &&
                      strcmp(t_sub, t_ver) <= 0 &&
                      json_get_nested_bool(verified, vlen, "status", "success", &v_ok) && v_ok;
    free(intent);
    free(submitted);
    if (!consistent) {
        free(attempt); free(verified);
        set_err(err, err_cap, "Inconsistent verification evidence");
        return -1;
    }

    struct stat rst;
    if (fstatat(dir_fd, "result", &rst, AT_SYMLINK_NOFOLLOW) == 0) {
        free(attempt); free(verified);
        set_err(err, err_cap, "Attempt already has a validation decision");
        return -1;
    }

    char d_model[128] = "", d_serial[128] = "", d_fw[64] = "", d_media[32] = "";
    uint64_t d_cap = 0;
    char p_id[128] = "", p_by[256] = "", p_method[32] = "", p_vendor[256] = "";
    char p_clause[256] = "", p_ev[512] = "";
    char m_asset[256] = "", m_source[256] = "", m_class[256] = "", m_loc[256] = "";
    char m_op[256] = "", m_org[256] = "", m_contact[256] = "";

    (void)json_get_nested_str(attempt, alen, "drive", "model", d_model, sizeof(d_model));
    (void)json_get_nested_str(attempt, alen, "drive", "serial", d_serial, sizeof(d_serial));
    (void)json_get_nested_str(attempt, alen, "drive", "firmware", d_fw, sizeof(d_fw));
    (void)json_get_nested_str(attempt, alen, "drive", "media", d_media, sizeof(d_media));
    (void)json_get_nested_u64(attempt, alen, "drive", "capacity", &d_cap);
    (void)json_get_nested_str(attempt, alen, "profile", "id", p_id, sizeof(p_id));
    (void)json_get_nested_str(attempt, alen, "profile", "approved_by", p_by, sizeof(p_by));
    (void)json_get_nested_str(attempt, alen, "profile", "method", p_method, sizeof(p_method));
    (void)json_get_nested_str(attempt, alen, "profile", "vendor", p_vendor, sizeof(p_vendor));
    (void)json_get_nested_str(attempt, alen, "profile", "ieee_clause", p_clause, sizeof(p_clause));
    (void)json_get_nested_str(attempt, alen, "profile", "vendor_evidence", p_ev, sizeof(p_ev));
    (void)json_get_top_str(attempt, alen, "asset", m_asset, sizeof(m_asset));
    (void)json_get_top_str(attempt, alen, "source", m_source, sizeof(m_source));
    (void)json_get_top_str(attempt, alen, "classification", m_class, sizeof(m_class));
    (void)json_get_top_str(attempt, alen, "location", m_loc, sizeof(m_loc));
    (void)json_get_top_str(attempt, alen, "operator", m_op, sizeof(m_op));
    (void)json_get_top_str(attempt, alen, "organization", m_org, sizeof(m_org));
    (void)json_get_top_str(attempt, alen, "contact", m_contact, sizeof(m_contact));

    char summary[512];
    snprintf(summary, sizeof(summary), "%s serial %s completed %s.", d_model, d_serial, p_method);
    char psum[512];
    sanitize_printable(summary, psum, sizeof(psum));
    puts(psum);

    char decision[64];
    if (!prompt_fn("Type ACCEPT or REJECT (Enter to defer): ", true, prompt_ctx,
                   decision, sizeof(decision))) {
        free(attempt); free(verified);
        set_err(err, err_cap, "Validation cancelled");
        return -1;
    }
    if (decision[0] == '\0') {
        free(attempt); free(verified);
        snprintf(outcome, outcome_cap, "verified, validation pending");
        return 0;
    }
    if (strcmp(decision, "ACCEPT") != 0 && strcmp(decision, "REJECT") != 0) {
        free(attempt); free(verified);
        set_err(err, err_cap, "Validation cancelled");
        return -1;
    }

    char reviewer[256], rationale[512], disp[256], rcontact[256];
    if (!prompt_fn("Reviewer name and role: ", false, prompt_ctx, reviewer, sizeof(reviewer)) ||
        !prompt_fn("Validation rationale: ", false, prompt_ctx, rationale, sizeof(rationale)) ||
        !prompt_fn("Media disposition: ", false, prompt_ctx, disp, sizeof(disp)) ||
        !prompt_fn("Reviewer contact: ", false, prompt_ctx, rcontact, sizeof(rcontact))) {
        free(attempt); free(verified);
        set_err(err, err_cap, "Enter printable text");
        return -1;
    }

    char vtime[64];
    utc_timestamp(vtime, sizeof(vtime));

    /* Build combined record.json */
    tam_str_t rec = tam_str_new("{\n  \"attempt\": ");
    rec = tam_str_cat(rec, attempt);
    rec = tam_str_cat(rec, ",\n  \"verification\": ");
    rec = tam_str_cat(rec, verified);
    rec = tam_str_cat(rec, ",\n  \"validation\": {\n    ");
    rec = tam_str_cat_json_kv(rec, "contact", rcontact);
    rec = tam_str_cat(rec, ",\n    ");
    rec = tam_str_cat_json_kv(rec, "decision", decision);
    rec = tam_str_cat(rec, ",\n    ");
    rec = tam_str_cat_json_kv(rec, "disposition", disp);
    rec = tam_str_cat(rec, ",\n    ");
    rec = tam_str_cat_json_kv(rec, "rationale", rationale);
    rec = tam_str_cat(rec, ",\n    ");
    rec = tam_str_cat_json_kv(rec, "reviewer", reviewer);
    rec = tam_str_cat(rec, ",\n    ");
    rec = tam_str_cat_json_kv(rec, "time", vtime);
    rec = tam_str_cat(rec, "\n  }\n}\n");

    char cert[4096] = "";
    if (strcmp(decision, "ACCEPT") == 0) {
        snprintf(cert, sizeof(cert),
            "Certificate of Sanitization\n"
            "NIST SP 800-88 Rev. 2 | Method: Purge | Record: %s\n"
            "Asset: %s | Source: %s\n"
            "Classification: %s | Location: %s\n"
            "Vendor: %s | Media: %s | Capacity: %" PRIu64 " bytes\n"
            "Model: %s | Serial: %s | Firmware: %s\n"
            "Technique: %s | IEEE 2883-2022 clause: %s\n"
            "Approval: %s (%s)\n"
            "Vendor evidence: %s\n"
            "Media condition: Operational, device health checks completed\n"
            "Started: %s | Verified: %s\n"
            "Validation: accepted by %s at %s\n"
            "Rationale: %s\n"
            "Disposition: %s\n"
            "Operator: %s | Organization: %s\n"
            "Operator contact: %s | Reviewer contact: %s\n"
            "Operator signature and date: __________________________________\n"
            "Reviewer signature and date: __________________________________\n",
            aid, m_asset, m_source, m_class, m_loc, p_vendor, d_media, d_cap,
            d_model, d_serial, d_fw, p_method, p_clause, p_id, p_by, p_ev,
            t_start, t_ver, reviewer, vtime, rationale, disp, m_op, m_org,
            m_contact, rcontact);
    }

    int prc = wipe_publish_result(dir_fd, rec, cert[0] ? cert : NULL, err, err_cap);
    tam_str_free(rec);
    free(attempt);
    free(verified);
    if (prc != 0) return -1;

    snprintf(outcome, outcome_cap, "%s", strcmp(decision, "ACCEPT") == 0 ? "accepted" : "rejected");
    return 0;
}

/* --- Interactive session & CLI --- */

static int check_console(char *err, size_t err_cap)
{
    struct utsname u;
    if (getuid() != 0 || geteuid() != 0 || uname(&u) != 0 || strcmp(u.machine, "x86_64") != 0) {
        set_err(err, err_cap, "Use a root login on the x86-64 wipe ISO");
        return -1;
    }
    int tty = open("/dev/tty", O_RDONLY | O_CLOEXEC);
    if (tty < 0) {
        set_err(err, err_cap, "Use the foreground on a local kernel VT");
        return -1;
    }
    struct stat st0, st1;
    bool ok = isatty(0) && isatty(1) &&
              fstat(0, &st0) == 0 && fstat(1, &st1) == 0 &&
              major(st0.st_rdev) == 4 && minor(st0.st_rdev) >= 1 && minor(st0.st_rdev) <= 63 &&
              st0.st_rdev == st1.st_rdev && tcgetpgrp(tty) == getpgrp();
    close(tty);
    if (!ok) {
        set_err(err, err_cap, "Use the foreground on a local kernel VT");
        return -1;
    }
    return 0;
}

static int open_output_dir(const char *path, const wipe_mount_t *table, size_t table_count,
                           const char *boot_disk, char *report_disk, size_t report_cap,
                           char *err, size_t err_cap)
{
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        set_err(err, err_cap, "Cannot open report directory %s: %s", path, strerror(errno));
        return -1;
    }
    int mid = get_mount_id(fd, err, err_cap);
    if (mid < 0) { close(fd); return -1; }
    const wipe_mount_t *m = NULL;
    for (size_t i = 0; i < table_count; i++) {
        if (table[i].id == mid) { m = &table[i]; break; }
    }
    if (!m || (strcmp(m->kind, "ext4") != 0 && strcmp(m->kind, "vfat") != 0) ||
        !csv_has_token(m->flags, "rw")) {
        close(fd);
        set_err(err, err_cap, "Select a writable ext4 or FAT USB volume");
        return -1;
    }
    char blk[PATH_MAX], disk[PATH_MAX];
    if (resolve_block_dev("/sys", m->dev, blk, sizeof(blk)) != 0) {
        close(fd);
        set_err(err, err_cap, "Cannot resolve report block device");
        return -1;
    }
    whole_disk_path(blk, disk, sizeof(disk));
    if (strcmp(disk, boot_disk) == 0 || !has_bus(disk, "usb")) {
        close(fd);
        set_err(err, err_cap, "Select a separate report USB drive");
        return -1;
    }
    struct stat st;
    char actual[32];
    if (fstat(fd, &st) != 0 ||
        (fmt_dev_id(st.st_dev, actual, sizeof(actual)), strcmp(actual, m->dev) != 0)) {
        close(fd);
        set_err(err, err_cap, "Report mount changed");
        return -1;
    }
    if (!copy_device_path(report_disk, report_cap, disk)) {
        close(fd);
        set_err(err, err_cap, "Report device path is too long");
        return -1;
    }
    return fd;
}

typedef struct {
    wipe_target_t target;
    wipe_identity_t identity;
    bool has_identity;
    const wipe_profile_t *profile;
    char reason[256];
} scan_row_t;

static size_t scan_targets(const wipe_mount_t *table, size_t table_count,
                           const char (*protected_disks)[512], size_t protected_count,
                           const wipe_profile_t *profiles, size_t profile_count,
                           scan_row_t *rows, size_t max_rows)
{
    wipe_target_t targets[WIPE_MAX_TARGETS];
    size_t tcount = 0;
    if (wipe_inventory_from_sys("/sys", targets, WIPE_MAX_TARGETS, &tcount) != 0)
        return SIZE_MAX;

    size_t rcount = 0;
    for (size_t i = 0; i < tcount && rcount < max_rows; i++) {
        scan_row_t *r = &rows[rcount++];
        memset(r, 0, sizeof(*r));
        r->target = targets[i];
        snprintf(r->reason, sizeof(r->reason), "%s", targets[i].reason);
        if (r->reason[0] == '\0') {
            wipe_drive_t drv;
            if (drive_open(&drv, &targets[i], NULL, r->reason, sizeof(r->reason)) == 0) {
                r->identity = drv.identity;
                r->has_identity = true;
                r->profile = wipe_profile_find(profiles, profile_count, targets[i].protocol,
                                               &drv.identity, drv.supported,
                                               r->reason, sizeof(r->reason));
                if (r->profile) {
                    (void)wipe_check_idle_with_swaps(&targets[i], table, table_count,
                                                     protected_disks, protected_count,
                                                     "/proc/swaps", "/sys",
                                                     r->reason, sizeof(r->reason));
                }
                drive_close(&drv);
            }
        }
    }
    /* Duplicate serial detection */
    for (size_t i = 0; i < rcount; i++) {
        if (!rows[i].has_identity) continue;
        for (size_t j = i + 1; j < rcount; j++) {
            if (rows[j].has_identity &&
                strcmp(rows[i].identity.serial, rows[j].identity.serial) == 0) {
                snprintf(rows[i].reason, sizeof(rows[i].reason), "Duplicate serial");
                snprintf(rows[j].reason, sizeof(rows[j].reason), "Duplicate serial");
            }
        }
    }
    return rcount;
}

static void display_rows(const scan_row_t *rows, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        char paths[512] = "";
        for (size_t d = 0; d < rows[i].target.disk_count; d++) {
            if (d > 0) strncat(paths, ", ", sizeof(paths) - strlen(paths) - 1);
            strncat(paths, path_basename(rows[i].target.disks[d]),
                    sizeof(paths) - strlen(paths) - 1);
        }
        char desc[512] = "";
        if (rows[i].has_identity) {
            snprintf(desc, sizeof(desc), "%s %s %s %" PRIu64,
                     rows[i].identity.model, rows[i].identity.serial,
                     rows[i].identity.firmware, rows[i].identity.capacity);
        }
        const char *status = rows[i].reason[0]
            ? rows[i].reason
            : (rows[i].profile ? rows[i].profile->method : "Inventory only");
        char line[1024], clean[1024];
        snprintf(line, sizeof(line), "%zu. %s  %s  [%s]", i + 1, paths, desc, status);
        sanitize_printable(line, clean, sizeof(clean));
        puts(clean);
    }
}

static void print_wipe_help(void)
{
    fputs(
        "usage: tam wipe [--list | --review RUN_DIR | --help]\n\n"
        "Purge approved internal drives from the live USB so they can be partitioned\n"
        "and a new rootstock can be installed.\n\n"
        "Options:\n"
        "  --list            show detected storage without modifying it\n"
        "  --review RUN_DIR  review an existing attempt on the report USB\n"
        "  --help, -h        show this help and exit\n",
        stdout);
}

int tam_cmd_wipe(int argc, char **argv)
{
    bool list_mode = false;
    const char *review_dir = NULL;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_wipe_help();
            return 0;
        } else if (strcmp(argv[i], "--list") == 0) {
            list_mode = true;
        } else if (strcmp(argv[i], "--review") == 0 && i + 1 < argc) {
            review_dir = argv[++i];
        } else if (strncmp(argv[i], "--review=", 9) == 0) {
            review_dir = argv[i] + 9;
        } else {
            fprintf(stderr, "tam wipe: unrecognized argument '%s'\n", argv[i]);
            return 2;
        }
    }
    if (list_mode && review_dir) {
        fprintf(stderr, "tam wipe: --list and --review cannot be used together\n");
        return 2;
    }

    signal(SIGTERM, on_signal);
    signal(SIGHUP, on_signal);
    signal(SIGINT, on_signal);

    char err[256] = "";
    wipe_mount_t *table = calloc(WIPE_MAX_MOUNTS, sizeof(*table));
    wipe_profile_t *profiles = calloc(WIPE_MAX_PROFILES, sizeof(*profiles));
    scan_row_t *rows = calloc(WIPE_MAX_TARGETS, sizeof(*rows));
    if (!table || !profiles || !rows) {
        free(table); free(profiles); free(rows);
        fprintf(stderr, "tam wipe: out of memory\n");
        return 1;
    }

    size_t table_count = 0;
    (void)load_mounts(table, WIPE_MAX_MOUNTS, &table_count);

    if (list_mode) {
        char boot_disk[512] = "";
        size_t profile_count = 0;
        char digest[65] = "";
        if (live_boot(table, table_count, boot_disk, sizeof(boot_disk), err, sizeof(err)) == 0 &&
            load_profiles(table, table_count, profiles, WIPE_MAX_PROFILES, &profile_count,
                          digest, err, sizeof(err)) == 0) {
            char prot[1][512];
            snprintf(prot[0], sizeof(prot[0]), "%s", boot_disk);
            size_t rcount = scan_targets(table, table_count, (const char (*)[512])prot, 1,
                                         profiles, profile_count, rows, WIPE_MAX_TARGETS);
            if (rcount == SIZE_MAX) {
                set_err(err, sizeof(err), "Cannot inventory block devices: %s", strerror(errno));
                goto fail;
            }
            display_rows(rows, rcount);
        } else {
            wipe_target_t targets[WIPE_MAX_TARGETS];
            size_t tcount = 0;
            if (wipe_inventory_from_sys("/sys", targets, WIPE_MAX_TARGETS, &tcount) == 0) {
                for (size_t i = 0; i < tcount; i++) {
                    char paths[512] = "";
                    for (size_t d = 0; d < targets[i].disk_count; d++) {
                        if (d > 0) strncat(paths, ", ", sizeof(paths) - strlen(paths) - 1);
                        strncat(paths, path_basename(targets[i].disks[d]),
                                sizeof(paths) - strlen(paths) - 1);
                    }
                    char line[640], clean[640];
                    snprintf(line, sizeof(line), "%s [%s]", paths, proto_name(targets[i].protocol));
                    sanitize_printable(line, clean, sizeof(clean));
                    puts(clean);
                }
            } else {
                set_err(err, sizeof(err), "Cannot inventory block devices: %s", strerror(errno));
                goto fail;
            }
            char msg[320], clean[320];
            snprintf(msg, sizeof(msg), "Live wipe readiness unavailable: %s", err);
            sanitize_printable(msg, clean, sizeof(clean));
            puts(clean);
        }
        free(table); free(profiles); free(rows);
        return 0;
    }

    if (check_console(err, sizeof(err)) != 0) goto fail;

    int lock_fd = open(WIPE_LOCK_PATH, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (lock_fd < 0 || flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
        if (lock_fd >= 0) close(lock_fd);
        set_err(err, sizeof(err), "Another tam wipe session holds %s", WIPE_LOCK_PATH);
        goto fail;
    }

    char boot_disk[512] = "";
    size_t profile_count = 0;
    char digest[65] = "";
    if (live_boot(table, table_count, boot_disk, sizeof(boot_disk), err, sizeof(err)) != 0 ||
        load_profiles(table, table_count, profiles, WIPE_MAX_PROFILES, &profile_count,
                      digest, err, sizeof(err)) != 0) {
        close(lock_fd);
        goto fail;
    }

    if (review_dir) {
        char report_disk[512] = "";
        int dfd = open_output_dir(review_dir, table, table_count, boot_disk,
                                  report_disk, sizeof(report_disk), err, sizeof(err));
        if (dfd < 0) { close(lock_fd); goto fail; }
        if (flock(dfd, LOCK_EX | LOCK_NB) != 0) {
            close(dfd); close(lock_fd);
            set_err(err, sizeof(err), "Report directory is locked");
            goto fail;
        }
        char outcome[64] = "";
        int vrc = wipe_validate_dir(dfd, digest, default_prompt, NULL,
                                    outcome, sizeof(outcome), err, sizeof(err));
        close(dfd);
        close(lock_fd);
        if (vrc != 0) goto fail;
        free(table); free(profiles); free(rows);
        return strcmp(outcome, "accepted") == 0 ? 0 : 1;
    }

    /* Interactive live session */
    printf("Boot media: %s (protected)\n", path_basename(boot_disk));
    char prot_boot[1][512];
    snprintf(prot_boot[0], sizeof(prot_boot[0]), "%s", boot_disk);
    size_t rcount = scan_targets(table, table_count, (const char (*)[512])prot_boot, 1,
                                 profiles, profile_count, rows, WIPE_MAX_TARGETS);
    if (rcount == SIZE_MAX) {
        set_err(err, sizeof(err), "Cannot inventory block devices: %s", strerror(errno));
        close(lock_fd);
        goto fail;
    }
    display_rows(rows, rcount);

    bool any_eligible = false;
    for (size_t i = 0; i < rcount; i++) {
        if (rows[i].reason[0] == '\0' && rows[i].profile != NULL) any_eligible = true;
    }
    if (!any_eligible) {
        close(lock_fd);
        set_err(err, sizeof(err), "No drive is eligible for Purge");
        goto fail;
    }

    char rpath[512], report_disk[512];
    if (!default_prompt("Report directory on separate USB: ", false, NULL, rpath, sizeof(rpath))) {
        close(lock_fd);
        set_err(err, sizeof(err), "Enter printable text");
        goto fail;
    }
    int export_fd = open_output_dir(rpath, table, table_count, boot_disk,
                                    report_disk, sizeof(report_disk), err, sizeof(err));
    if (export_fd < 0) { close(lock_fd); goto fail; }
    printf("Report media: %s (protected)\n", path_basename(report_disk));

    char probe_hex[33], probe_name[64];
    random_hex16(probe_hex);
    snprintf(probe_name, sizeof(probe_name), ".tam-wipe-%s", probe_hex);
    if (write_new_file(export_fd, probe_name, "tam wipe report volume\n", 23, err, sizeof(err)) != 0 ||
        unlinkat(export_fd, probe_name, 0) != 0 || fsync(export_fd) != 0) {
        close(export_fd); close(lock_fd);
        goto fail;
    }

    wipe_metadata_t meta;
    memset(&meta, 0, sizeof(meta));
    if (!default_prompt("Laptop asset ID: ", false, NULL, meta.asset, sizeof(meta.asset)) ||
        !default_prompt("Media source: ", false, NULL, meta.source, sizeof(meta.source)) ||
        !default_prompt("Data classification (or Unknown): ", false, NULL, meta.classification, sizeof(meta.classification)) ||
        !default_prompt("Operator name and role: ", false, NULL, meta.operator_name, sizeof(meta.operator_name)) ||
        !default_prompt("Organization: ", false, NULL, meta.organization, sizeof(meta.organization)) ||
        !default_prompt("Location: ", false, NULL, meta.location, sizeof(meta.location)) ||
        !default_prompt("Operator contact: ", false, NULL, meta.contact, sizeof(meta.contact))) {
        close(export_fd); close(lock_fd);
        set_err(err, sizeof(err), "Enter printable text");
        goto fail;
    }

    char prot_both[2][512];
    snprintf(prot_both[0], sizeof(prot_both[0]), "%s", boot_disk);
    snprintf(prot_both[1], sizeof(prot_both[1]), "%s", report_disk);

    char done_serials[WIPE_MAX_TARGETS][128];
    char done_outcomes[WIPE_MAX_TARGETS][64];
    size_t done_count = 0;

    for (;;) {
        (void)load_mounts(table, WIPE_MAX_MOUNTS, &table_count);
        rcount = scan_targets(table, table_count, (const char (*)[512])prot_both, 2,
                              profiles, profile_count, rows, WIPE_MAX_TARGETS);
        if (rcount == SIZE_MAX) {
            set_err(err, sizeof(err), "Cannot inventory block devices: %s", strerror(errno));
            close(export_fd);
            close(lock_fd);
            goto fail;
        }
        display_rows(rows, rcount);

        char opt[32];
        if (!default_prompt("Select a drive number (Enter to finish): ", true, NULL, opt, sizeof(opt))) {
            close(export_fd); close(lock_fd);
            set_err(err, sizeof(err), "Input ended");
            goto fail;
        }
        if (opt[0] == '\0') {
            bool all_accepted = true;
            for (size_t i = 0; i < rcount; i++) {
                if (rows[i].target.protocol == WIPE_PROTO_EXTERNAL) continue;
                bool acc = false;
                for (size_t d = 0; d < done_count; d++) {
                    if (rows[i].has_identity &&
                        strcmp(done_serials[d], rows[i].identity.serial) == 0 &&
                        strcmp(done_outcomes[d], "accepted") == 0) {
                        acc = true;
                        break;
                    }
                }
                if (!acc) all_accepted = false;
            }
            close(export_fd);
            close(lock_fd);
            free(table); free(profiles); free(rows);
            if (!all_accepted) {
                puts("Some detected internal drives lack an accepted Purge result.");
                return 1;
            }
            puts("Every detected internal drive has an accepted result. Reconcile the physical inventory.");
            return 0;
        }

        char *endp = NULL;
        unsigned long idx = strtoul(opt, &endp, 10);
        if (!endp || *endp != '\0' || idx < 1 || idx > rcount) {
            close(export_fd); close(lock_fd);
            set_err(err, sizeof(err), "Unknown drive selection");
            goto fail;
        }
        scan_row_t *sel = &rows[idx - 1];
        if (sel->reason[0] != '\0' || !sel->profile || !sel->has_identity) {
            close(export_fd); close(lock_fd);
            set_err(err, sizeof(err), "%s", sel->reason[0] ? sel->reason : "Drive not eligible");
            goto fail;
        }

        char confirm[256], expected_confirm[256];
        snprintf(expected_confirm, sizeof(expected_confirm), "PURGE %s", sel->identity.serial);
        printf("Purge %s serial %s using %s.\n",
               sel->identity.model, sel->identity.serial, sel->profile->method);
        printf("Type %s to proceed: ", expected_confirm);
        fflush(stdout);
        if (!default_prompt("", false, NULL, confirm, sizeof(confirm)) ||
            strcmp(confirm, expected_confirm) != 0) {
            close(export_fd); close(lock_fd);
            set_err(err, sizeof(err), "Purge cancelled");
            goto fail;
        }

        wipe_drive_t drv;
        if (drive_open(&drv, &sel->target, &sel->identity, err, sizeof(err)) != 0) {
            close(export_fd); close(lock_fd);
            goto fail;
        }
        wipe_health_t h_before;
        wipe_status_t baseline;
        if (drive_health(&drv, &h_before, err, sizeof(err)) != 0 || h_before.warning != 0) {
            drive_close(&drv); close(export_fd); close(lock_fd);
            if (!err[0]) set_err(err, sizeof(err), "Drive reports a health warning");
            goto fail;
        }
        if (drive_status(&drv, &baseline, err, sizeof(err)) != 0 || !baseline.idle) {
            drive_close(&drv); close(export_fd); close(lock_fd);
            if (!err[0]) set_err(err, sizeof(err), "Drive is busy, frozen, or reports a failed sanitize");
            goto fail;
        }

        char run_hex[33], run_name[64];
        random_hex16(run_hex);
        snprintf(run_name, sizeof(run_name), "wipe-%s", run_hex);
        if (mkdirat(export_fd, run_name, 0700) != 0) {
            drive_close(&drv); close(export_fd); close(lock_fd);
            set_err(err, sizeof(err), "Cannot create attempt directory");
            goto fail;
        }
        int run_fd = openat(export_fd, run_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
        if (run_fd < 0) {
            drive_close(&drv); close(export_fd); close(lock_fd);
            set_err(err, sizeof(err), "Cannot open attempt directory");
            goto fail;
        }

        char started[64];
        utc_timestamp(started, sizeof(started));
        struct utsname u;
        uname(&u);

        tam_str_t att = tam_str_new("{\n  \"schema\": 1,\n  ");
        att = tam_str_cat_json_kv(att, "id", run_name);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "started", started);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "profile_sha256", digest);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "asset", meta.asset);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "source", meta.source);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "classification", meta.classification);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "operator", meta.operator_name);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "organization", meta.organization);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "location", meta.location);
        att = tam_str_cat(att, ",\n  ");
        att = tam_str_cat_json_kv(att, "contact", meta.contact);
        att = tam_str_cat(att, ",\n  \"tools\": {");
        att = tam_str_cat_json_kv(att, "tam", TAM_COMMAND_VERSION);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "kernel", u.release);
        att = tam_str_cat(att, "},\n  \"drive\": {");
        att = tam_str_cat_json_kv(att, "model", sel->identity.model);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "serial", sel->identity.serial);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "firmware", sel->identity.firmware);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "media", sel->identity.media);
        char capbuf[64];
        snprintf(capbuf, sizeof(capbuf), ", \"capacity\": %" PRIu64 "},\n  \"profile\": {", sel->identity.capacity);
        att = tam_str_cat(att, capbuf);
        att = tam_str_cat_json_kv(att, "id", sel->profile->id);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "approved_by", sel->profile->approved_by);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "vendor", sel->profile->vendor);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "method", sel->profile->method);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "ieee_clause", sel->profile->ieee_clause);
        att = tam_str_cat(att, ", ");
        att = tam_str_cat_json_kv(att, "vendor_evidence", sel->profile->vendor_evidence);
        att = tam_str_cat(att, "}\n}\n");

        if (write_new_file(run_fd, "attempt.json", att, strlen(att), err, sizeof(err)) != 0) {
            tam_str_free(att); close(run_fd); drive_close(&drv); close(export_fd); close(lock_fd);
            goto fail;
        }
        tam_str_free(att);
        (void)fsync(export_fd);
        printf("Attempt directory: %s\n", run_name);
        fflush(stdout);

        /* Record submission-intent, submit sanitize, poll to completion */
        char ts[64];
        utc_timestamp(ts, sizeof(ts));
        char intent_json[128];
        snprintf(intent_json, sizeof(intent_json), "{\"time\": \"%s\"}\n", ts);
        if (drive_verify_identity(&drv, err, sizeof(err)) != 0 ||
            write_new_file(run_fd, "submission-intent.json", intent_json, strlen(intent_json), err, sizeof(err)) != 0 ||
            drive_verify_identity(&drv, err, sizeof(err)) != 0 ||
            drive_start_sanitize(&drv, sel->profile, err, sizeof(err)) != 0) {
            utc_timestamp(ts, sizeof(ts));
            tam_str_t fj = tam_str_new("{\"time\": \"");
            fj = tam_str_cat(fj, ts);
            fj = tam_str_cat(fj, "\", \"status\": \"indeterminate\", ");
            fj = tam_str_cat_json_kv(fj, "reason", err[0] ? err : "Submission failed");
            fj = tam_str_cat(fj, "}\n");
            (void)write_new_file(run_fd, "failure.json", fj, strlen(fj), NULL, 0);
            tam_str_free(fj);
            close(run_fd); drive_close(&drv);
            fprintf(stderr, "%s: indeterminate. Preserve the attempt record.\n", run_name);
            continue;
        }

        utc_timestamp(ts, sizeof(ts));
        char sub_json[128];
        snprintf(sub_json, sizeof(sub_json), "{\"time\": \"%s\"}\n", ts);
        (void)write_new_file(run_fd, "submitted.json", sub_json, strlen(sub_json), err, sizeof(err));

        struct timespec mono_start, mono_now;
        clock_gettime(CLOCK_MONOTONIC, &mono_start);
        bool running_seen = false;
        unsigned int interval = (drv.target.protocol == WIPE_PROTO_NVME) ? 120u : 5u;
        wipe_status_t fin_st;
        bool completed = false;
        for (;;) {
            if (g_interrupted) {
                set_err(err, sizeof(err), "Interrupted");
                break;
            }
            clock_gettime(CLOCK_MONOTONIC, &mono_now);
            uint64_t elapsed = (uint64_t)(mono_now.tv_sec - mono_start.tv_sec);
            if (elapsed > sel->profile->deadline_seconds) {
                set_err(err, sizeof(err), "Sanitize exceeded the reviewed completion deadline");
                break;
            }
            if (drive_status(&drv, &fin_st, err, sizeof(err)) != 0) break;
            if (fin_st.running) {
                if (drv.target.protocol == WIPE_PROTO_NVME && fin_st.action != 2) {
                    set_err(err, sizeof(err), "Unexpected NVMe action in progress");
                    break;
                }
                if (!running_seen) {
                    utc_timestamp(ts, sizeof(ts));
                    char ipj[256];
                    snprintf(ipj, sizeof(ipj),
                             "{\"time\": \"%s\", \"status\": {\"running\": true, \"progress\": %u, \"action\": %u}}\n",
                             ts, fin_st.progress, fin_st.action);
                    (void)write_new_file(run_fd, "in-progress.json", ipj, strlen(ipj), NULL, 0);
                    running_seen = true;
                }
                printf("Sanitize in progress (%u%%)\n", (unsigned int)fin_st.progress * 100u / 65536u);
                fflush(stdout);
                sleep(interval);
                continue;
            }
            if (fin_st.failed) {
                set_err(err, sizeof(err), "Firmware reported sanitize failure");
                break;
            }
            if (!fin_st.success || (baseline.success && !running_seen)) {
                set_err(err, sizeof(err), "Sanitize completion failed or could not be distinguished from baseline");
                break;
            }
            completed = true;
            break;
        }

        wipe_health_t h_after;
        if (completed &&
            drive_verify_identity(&drv, err, sizeof(err)) == 0 &&
            drive_health(&drv, &h_after, err, sizeof(err)) == 0 &&
            h_after.warning == 0 &&
            h_after.media_errors == h_before.media_errors &&
            h_after.error_log_entries == h_before.error_log_entries) {
            utc_timestamp(ts, sizeof(ts));
            char vj[512];
            snprintf(vj, sizeof(vj),
                     "{\"id\": \"%s\", \"time\": \"%s\", \"status\": {\"success\": true, \"progress\": %u, \"action\": %u}}\n",
                     run_name, ts, fin_st.progress, fin_st.action);
            if (write_new_file(run_fd, "verified.json", vj, strlen(vj), err, sizeof(err)) == 0) {
                char outcome[64] = "";
                if (wipe_validate_dir(run_fd, digest, default_prompt, NULL,
                                      outcome, sizeof(outcome), err, sizeof(err)) == 0 &&
                    done_count < WIPE_MAX_TARGETS) {
                    snprintf(done_serials[done_count], sizeof(done_serials[0]), "%s", sel->identity.serial);
                    snprintf(done_outcomes[done_count], sizeof(done_outcomes[0]), "%s", outcome);
                    done_count++;
                }
            }
        } else {
            utc_timestamp(ts, sizeof(ts));
            tam_str_t fj = tam_str_new("{\"time\": \"");
            fj = tam_str_cat(fj, ts);
            fj = tam_str_cat(fj, "\", \"status\": \"failed\", ");
            fj = tam_str_cat_json_kv(fj, "reason", err[0] ? err : "Verification failed");
            fj = tam_str_cat(fj, "}\n");
            (void)write_new_file(run_fd, "failure.json", fj, strlen(fj), NULL, 0);
            tam_str_free(fj);
            fprintf(stderr, "%s: failed. Preserve the attempt record.\n", run_name);
        }
        close(run_fd);
        drive_close(&drv);
    }

fail:
    free(table);
    free(profiles);
    free(rows);
    char pbuf[300];
    sanitize_printable(err[0] ? err : "Interrupted", pbuf, sizeof(pbuf));
    fprintf(stderr, "tam wipe: %s\n", pbuf);
    return 1;
}
