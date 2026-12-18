#define _POSIX_C_SOURCE 200809L

#include "look.h"

#include <ctype.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <unistd.h>

#if defined(__i386__) || defined(__x86_64__)
#include <cpuid.h>
#endif
#include <tam.h>
#include <tam_parse.h>

static long long num_or(const char *s, long long fallback)
{
    int64_t v = 0;
    if (!s || tam_parse_i64(s, strlen(s), 10, TAM_PARSE_NEWLINE, &v) != 0)
        return fallback;
    return (long long)v;
}

static void unavailable_add(struct tam_hardware_report *r, const char *key)
{
    size_t i;

    if (!key || !*key || r->unavailable_count >= TAM_HARDWARE_UNAVAIL_MAX)
        return;
    for (i = 0; i < r->unavailable_count; i++) {
        if (strcmp(r->unavailable[i], key) == 0)
            return;
    }
    snprintf(r->unavailable[r->unavailable_count], TAM_HARDWARE_STR, "%s", key);
    r->unavailable_count++;
}

const char *tam_hardware_sysfs_root(void)
{
    const char *p = getenv("TAM_HARDWARE_SYSFS_ROOT");

    return (p && *p) ? p : "";
}

static void trim_inplace(char *s)
{
    char *end;
    char *start = s;

    while (*start && isspace((unsigned char)*start))
        start++;
    if (start != s)
        memmove(s, start, strlen(start) + 1);
    end = s + strlen(s);
    while (end > s && isspace((unsigned char)end[-1]))
        end--;
    *end = '\0';
}

static int read_sysfs_file(const char *path, char *dst, size_t dst_sz)
{
    FILE *f;
    size_t n;

    if (!path || !dst || dst_sz == 0)
        return -1;
    f = fopen(path, "r");
    if (!f)
        return -1;
    if (!fgets(dst, (int)dst_sz, f)) {
        fclose(f);
        dst[0] = '\0';
        return -1;
    }
    fclose(f);
    n = strlen(dst);
    if (n > 0 && dst[n - 1] == '\n')
        dst[n - 1] = '\0';
    trim_inplace(dst);
    return dst[0] ? 0 : -1;
}

static void read_dmi_field(struct tam_hardware_report *r, const char *name,
                           char *dst, size_t dst_sz, const char *unavail_key)
{
    char path[512];
    const char *root = tam_hardware_sysfs_root();

    if (root[0])
        snprintf(path, sizeof(path), "%s/sys/class/dmi/id/%s", root, name);
    else
        snprintf(path, sizeof(path), "/sys/class/dmi/id/%s", name);
    if (read_sysfs_file(path, dst, dst_sz) == 0)
        r->dmi_any = 1;
    else {
        dst[0] = '\0';
        unavailable_add(r, unavail_key);
    }
}

static int feature_cmp(const void *a, const void *b)
{
    return strcmp((const char *)a, (const char *)b);
}

static int load_cpu_fixture(struct tam_hardware_report *r, const char *path)
{
    FILE *f;
    char line[512];

    f = fopen(path, "r");
    if (!f)
        return -1;
    r->cpu_ok = 1;
    r->caches_ok = 0;
    r->family = -1;
    r->model = -1;
    r->stepping = -1;
    r->cores = -1;
    r->logical_cpus = -1;
    r->l1d_kb = r->l1i_kb = r->l2_kb = r->l3_kb = -1;
    while (fgets(line, sizeof(line), f)) {
        char *eq;
        char *key;
        char *val;

        trim_inplace(line);
        if (!line[0] || line[0] == '#')
            continue;
        eq = strchr(line, '=');
        if (!eq)
            continue;
        *eq = '\0';
        key = line;
        val = eq + 1;
        trim_inplace(key);
        trim_inplace(val);
        if (strcmp(key, "vendor") == 0)
            snprintf(r->vendor, sizeof(r->vendor), "%s", val);
        else if (strcmp(key, "brand") == 0)
            snprintf(r->brand, sizeof(r->brand), "%s", val);
        else if (strcmp(key, "codename") == 0)
            snprintf(r->codename, sizeof(r->codename), "%s", val);
        else if (strcmp(key, "family") == 0)
            r->family = (int)num_or(val, 0);
        else if (strcmp(key, "model") == 0)
            r->model = (int)num_or(val, 0);
        else if (strcmp(key, "stepping") == 0)
            r->stepping = (int)num_or(val, 0);
        else if (strcmp(key, "cores") == 0)
            r->cores = (int)num_or(val, 0);
        else if (strcmp(key, "logical_cpus") == 0)
            r->logical_cpus = (int)num_or(val, 0);
        else if (strcmp(key, "l1d_kb") == 0) {
            r->l1d_kb = (int)num_or(val, 0);
            r->caches_ok = 1;
        } else if (strcmp(key, "l1i_kb") == 0) {
            r->l1i_kb = (int)num_or(val, 0);
            r->caches_ok = 1;
        } else if (strcmp(key, "l2_kb") == 0) {
            r->l2_kb = (int)num_or(val, 0);
            r->caches_ok = 1;
        } else if (strcmp(key, "l3_kb") == 0) {
            r->l3_kb = (int)num_or(val, 0);
            r->caches_ok = 1;
        } else if (strcmp(key, "features") == 0) {
            char *tok;
            char *save = NULL;

            for (tok = strtok_r(val, ", \t", &save); tok;
                 tok = strtok_r(NULL, ", \t", &save)) {
                if (r->feature_count >= TAM_HARDWARE_FEATURE_MAX)
                    break;
                snprintf(r->features[r->feature_count], TAM_HARDWARE_STR,
                         "%s", tok);
                r->feature_count++;
            }
        }
    }
    fclose(f);
    if (r->feature_count > 1)
        qsort(r->features, r->feature_count, TAM_HARDWARE_STR, feature_cmp);
    return 0;
}

static int parse_cache_size_kb(const char *s)
{
    char *end = NULL;
    long v;

    if (!s || !*s)
        return -1;
    v = strtol(s, &end, 10);
    if (end == s || v < 0)
        return -1;
    if (*end == 'M' || *end == 'm')
        v *= 1024;
    return (int)v;
}

static void probe_caches_sysfs(struct tam_hardware_report *r)
{
    char dirpath[512];
    const char *root = tam_hardware_sysfs_root();
    DIR *dir;
    struct dirent *entry;

    if (root[0])
        snprintf(dirpath, sizeof(dirpath),
                 "%s/sys/devices/system/cpu/cpu0/cache", root);
    else
        snprintf(dirpath, sizeof(dirpath),
                 "/sys/devices/system/cpu/cpu0/cache");
    dir = opendir(dirpath);
    if (!dir) {
        unavailable_add(r, "caches");
        return;
    }
    while ((entry = readdir(dir)) != NULL) {
        char path[1024];
        char level_s[TAM_HARDWARE_STR];
        char type_s[TAM_HARDWARE_STR];
        char size_s[TAM_HARDWARE_STR];
        int level;
        int kb;

        if (strncmp(entry->d_name, "index", 5) != 0)
            continue;
        snprintf(path, sizeof(path), "%s/%s/level", dirpath, entry->d_name);
        if (read_sysfs_file(path, level_s, sizeof(level_s)) != 0)
            continue;
        snprintf(path, sizeof(path), "%s/%s/type", dirpath, entry->d_name);
        if (read_sysfs_file(path, type_s, sizeof(type_s)) != 0)
            continue;
        snprintf(path, sizeof(path), "%s/%s/size", dirpath, entry->d_name);
        if (read_sysfs_file(path, size_s, sizeof(size_s)) != 0)
            continue;
        level = (int)num_or(level_s, -1);
        kb = parse_cache_size_kb(size_s);
        if (kb < 0)
            continue;
        if (level == 1 && strcmp(type_s, "Data") == 0)
            r->l1d_kb = kb;
        else if (level == 1 && strcmp(type_s, "Instruction") == 0)
            r->l1i_kb = kb;
        else if (level == 2)
            r->l2_kb = kb;
        else if (level == 3)
            r->l3_kb = kb;
    }
    closedir(dir);
    if (r->l1d_kb >= 0 || r->l1i_kb >= 0 || r->l2_kb >= 0 || r->l3_kb >= 0)
        r->caches_ok = 1;
    else
        unavailable_add(r, "caches");
}

static void probe_cores_proc(struct tam_hardware_report *r)
{
    FILE *f;
    char line[512];
    char seen[1024][16];
    size_t seen_count = 0;
    int logical = 0;
    char physical[TAM_HARDWARE_STR] = "";
    int have_physical = 0;

    f = fopen("/proc/cpuinfo", "r");
    if (!f)
        return;
    while (fgets(line, sizeof(line), f)) {
        char *colon = strchr(line, ':');

        if (!colon)
            continue;
        *colon = '\0';
        trim_inplace(line);
        trim_inplace(colon + 1);
        if (strcmp(line, "processor") == 0) {
            logical++;
        } else if (strcmp(line, "physical id") == 0) {
            snprintf(physical, sizeof(physical), "%s", colon + 1);
            have_physical = 1;
        } else if (strcmp(line, "core id") == 0) {
            char key[16];
            size_t i;
            int dup = 0;

            snprintf(key, sizeof(key), "%s:%s",
                     have_physical ? physical : "0", colon + 1);
            for (i = 0; i < seen_count; i++) {
                if (strcmp(seen[i], key) == 0) {
                    dup = 1;
                    break;
                }
            }
            if (!dup && seen_count < sizeof(seen) / sizeof(seen[0])) {
                snprintf(seen[seen_count], sizeof(seen[0]), "%s", key);
                seen_count++;
            }
        }
    }
    fclose(f);
    if (logical > 0)
        r->logical_cpus = logical;
    if (seen_count > 0)
        r->cores = (int)seen_count;
    else if (logical > 0)
        r->cores = logical;
}

#if defined(__i386__) || defined(__x86_64__)
static void add_feature(struct tam_hardware_report *r, const char *name)
{
    if (!name || !*name || r->feature_count >= TAM_HARDWARE_FEATURE_MAX)
        return;
    snprintf(r->features[r->feature_count], TAM_HARDWARE_STR, "%s", name);
    r->feature_count++;
}

static void add_features(struct tam_hardware_report *r, uint32_t value,
                         const char *const *names, size_t count)
{
    size_t i;

    for (i = 0; i < count; i++) {
        if ((value & (1u << i)) && names[i])
            add_feature(r, names[i]);
    }
}

/* Feature bit tables, indexed by bit number. Names follow the Linux
 * kernel's /proc/cpuinfo flags so `tam look` can be checked against it.
 * Leaves 1 and 7 are from the Intel SDM, leaf 0x80000001 from the AMD
 * APM. NULL marks reserved bits, bits the kernel does not show (checked
 * against Linux 6.18 cpufeatures.h) and the AMD duplicates of leaf 1
 * EDX. */
static const char *const leaf1_ecx_features[32] = {
    "pni", "pclmulqdq", "dtes64", "monitor",             /*  0- 3 */
    "ds_cpl", "vmx", "smx", "est",                       /*  4- 7 */
    "tm2", "ssse3", "cid", "sdbg",                       /*  8-11 */
    "fma", "cx16", "xtpr", "pdcm",                       /* 12-15 */
    NULL, "pcid", "dca", "sse4_1",                       /* 16-19 */
    "sse4_2", "x2apic", "movbe", "popcnt",               /* 20-23 */
    "tsc_deadline_timer", "aes", "xsave", "osxsave",     /* 24-27 */
    "avx", "f16c", "rdrand", "hypervisor",               /* 28-31 */
};

static const char *const leaf1_edx_features[32] = {
    "fpu", "vme", "de", "pse",                           /*  0- 3 */
    "tsc", "msr", "pae", "mce",                          /*  4- 7 */
    "cx8", "apic", NULL, "sep",                          /*  8-11 */
    "mtrr", "pge", "mca", "cmov",                        /* 12-15 */
    "pat", "pse36", "pn", "clflush",                     /* 16-19 */
    NULL, "dts", "acpi", "mmx",                          /* 20-23 */
    "fxsr", "sse", "sse2", "ss",                         /* 24-27 */
    "ht", "tm", "ia64", "pbe",                           /* 28-31 */
};

static const char *const leaf7_ebx_features[32] = {
    "fsgsbase", "tsc_adjust", "sgx", "bmi1",             /*  0- 3 */
    "hle", "avx2", "fdp_excptn_only", "smep",            /*  4- 7 */
    "bmi2", "erms", "invpcid", "rtm",                    /*  8-11 */
    "cqm", "zero_fcs_fds", "mpx", "rdt_a",               /* 12-15 */
    "avx512f", "avx512dq", "rdseed", "adx",              /* 16-19 */
    "smap", "avx512ifma", NULL, "clflushopt",            /* 20-23 */
    "clwb", "intel_pt", "avx512pf", "avx512er",          /* 24-27 */
    "avx512cd", "sha_ni", "avx512bw", "avx512vl",        /* 28-31 */
};

static const char *const leaf7_ecx_features[32] = {
    NULL, "avx512vbmi", "umip", "pku",                   /*  0- 3 */
    "ospke", "waitpkg", "avx512_vbmi2", "shstk",         /*  4- 7 */
    "gfni", "vaes", "vpclmulqdq", "avx512_vnni",         /*  8-11 */
    "avx512_bitalg", "tme", "avx512_vpopcntdq", NULL,    /* 12-15 */
    "la57", NULL, NULL, NULL,                            /* 16-19 */
    NULL, NULL, "rdpid", NULL,                           /* 20-23 */
    "bus_lock_detect", "cldemote", NULL, "movdiri",      /* 24-27 */
    "movdir64b", "enqcmd", "sgx_lc", NULL,               /* 28-31 */
};

static const char *const leaf7_edx_features[32] = {
    NULL, NULL, "avx512_4vnniw", "avx512_4fmaps",        /*  0- 3 */
    "fsrm", NULL, NULL, NULL,                            /*  4- 7 */
    "avx512_vp2intersect", "srbds_ctrl", "md_clear",     /*  8-10 */
    "rtm_always_abort",                                  /* 11 */
    NULL, "tsx_force_abort", "serialize", "hybrid_cpu",  /* 12-15 */
    "tsxldtrk", NULL, "pconfig", "arch_lbr",             /* 16-19 */
    "ibt", NULL, "amx_bf16", "avx512_fp16",              /* 20-23 */
    "amx_tile", "amx_int8", "spec_ctrl", "intel_stibp",  /* 24-27 */
    "flush_l1d", "arch_capabilities", "core_capabilities", /* 28-30 */
    "spec_ctrl_ssbd",                                    /* 31 */
};

static const char *const ext_ecx_features[32] = {
    "lahf_lm", "cmp_legacy", "svm", "extapic",           /*  0- 3 */
    "cr8_legacy", "abm", "sse4a", "misalignsse",         /*  4- 7 */
    "3dnowprefetch", "osvw", "ibs", "xop",               /*  8-11 */
    "skinit", "wdt", NULL, "lwp",                        /* 12-15 */
    "fma4", "tce", NULL, "nodeid_msr",                   /* 16-19 */
    NULL, "tbm", "topoext", "perfctr_core",              /* 20-23 */
    "perfctr_nb", NULL, "bpext", "ptsc",                 /* 24-27 */
    "perfctr_llc", "mwaitx", NULL, NULL,                 /* 28-31 */
};

static const char *const ext_edx_features[32] = {
    NULL, NULL, NULL, NULL,                              /*  0- 3 */
    NULL, NULL, NULL, NULL,                              /*  4- 7 */
    NULL, NULL, NULL, "syscall",                         /*  8-11 */
    NULL, NULL, NULL, NULL,                              /* 12-15 */
    NULL, NULL, NULL, "mp",                              /* 16-19 */
    "nx", NULL, "mmxext", NULL,                          /* 20-23 */
    NULL, "fxsr_opt", "pdpe1gb", "rdtscp",               /* 24-27 */
    NULL, "lm", "3dnowext", "3dnow",                     /* 28-31 */
};

static int probe_cpu_live(struct tam_hardware_report *r)
{
    uint32_t max_leaf;
    uint32_t max_ext;
    uint32_t eax, ebx, ecx, edx;
    uint32_t vendor_regs[3];
    char brand_raw[49];
    unsigned family, model, ext_family, ext_model;

    max_leaf = __get_cpuid_max(0, NULL);
    if (max_leaf < 1) {
        unavailable_add(r, "cpuid");
        return -1;
    }
    __cpuid(0, eax, vendor_regs[0], vendor_regs[2], vendor_regs[1]);
    __cpuid(1, eax, ebx, ecx, edx);

    family = (eax >> 8) & 0xf;
    model = (eax >> 4) & 0xf;
    ext_family = (eax >> 20) & 0xff;
    ext_model = (eax >> 16) & 0xf;
    r->stepping = (int)(eax & 0xf);
    r->family = (int)(family == 0xf ? family + ext_family : family);
    r->model = (int)((family == 6 || family == 0xf)
                         ? model + (ext_model << 4)
                         : model);

    memset(brand_raw, 0, sizeof(brand_raw));
    max_ext = __get_cpuid_max(0x80000000, NULL);
    if (max_ext >= 0x80000004) {
        uint32_t *brand_words = (uint32_t *)brand_raw;
        uint32_t leaf;

        for (leaf = 0x80000002; leaf <= 0x80000004; leaf++)
            __cpuid(leaf, brand_words[(leaf - 0x80000002) * 4],
                    brand_words[(leaf - 0x80000002) * 4 + 1],
                    brand_words[(leaf - 0x80000002) * 4 + 2],
                    brand_words[(leaf - 0x80000002) * 4 + 3]);
        brand_raw[48] = '\0';
        trim_inplace(brand_raw);
    }

    r->cpu_ok = 1;
    memcpy(r->vendor, vendor_regs, sizeof(vendor_regs) < sizeof(r->vendor)
                                        ? sizeof(vendor_regs)
                                        : sizeof(r->vendor) - 1);
    r->vendor[sizeof(vendor_regs)] = '\0';
    snprintf(r->brand, sizeof(r->brand), "%s", brand_raw);
    /* No codename table: the brand string takes the codename slot. */
    snprintf(r->codename, sizeof(r->codename), "%s", brand_raw);

    add_features(r, ecx, leaf1_ecx_features, 32);
    add_features(r, edx, leaf1_edx_features, 32);
    if (max_leaf >= 7) {
        __cpuid_count(7, 0, eax, ebx, ecx, edx);
        add_features(r, ebx, leaf7_ebx_features, 32);
        add_features(r, ecx, leaf7_ecx_features, 32);
        add_features(r, edx, leaf7_edx_features, 32);
    }
    if (max_ext >= 0x80000001) {
        __cpuid(0x80000001, eax, ebx, ecx, edx);
        add_features(r, ecx, ext_ecx_features, 32);
        add_features(r, edx, ext_edx_features, 32);
    }
    if (r->feature_count > 1)
        qsort(r->features, r->feature_count, TAM_HARDWARE_STR, feature_cmp);

    probe_cores_proc(r);
    probe_caches_sysfs(r);
    return 0;
}
#else
static int probe_cpu_live(struct tam_hardware_report *r)
{
    /* No CPUID here, but core counts and caches come from the kernel. */
    unavailable_add(r, "cpuid");
    probe_cores_proc(r);
    probe_caches_sysfs(r);
    return -1;
}
#endif

static int str_contains_ci(const char *haystack, const char *needle)
{
    size_t nlen;

    if (!haystack || !needle || !*needle)
        return 0;
    nlen = strlen(needle);
    for (; *haystack; haystack++) {
        size_t i;
        for (i = 0; i < nlen; i++) {
            if (!haystack[i] ||
                tolower((unsigned char)haystack[i]) != tolower((unsigned char)needle[i]))
                break;
        }
        if (i == nlen)
            return 1;
    }
    return 0;
}

static void make_sys_path(char *dst, size_t dst_sz, const char *rel)
{
    const char *root = tam_hardware_sysfs_root();
    if (root[0])
        snprintf(dst, dst_sz, "%s/%s", root, rel);
    else
        snprintf(dst, dst_sz, "/%s", rel);
}

static int path_is_dir(const char *path)
{
    struct stat st;
    return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static void read_driver_name(const char *base_dir, char *dst, size_t dst_sz)
{
    char linkpath[640];
    char target[512];
    ssize_t n;

    dst[0] = '\0';
    snprintf(linkpath, sizeof(linkpath), "%s/device/driver", base_dir);
    n = readlink(linkpath, target, sizeof(target) - 1);
    if (n > 0) {
        char *slash;
        target[n] = '\0';
        slash = strrchr(target, '/');
        snprintf(dst, dst_sz, "%s", slash ? slash + 1 : target);
        return;
    }
    snprintf(linkpath, sizeof(linkpath), "%s/driver", base_dir);
    (void)read_sysfs_file(linkpath, dst, dst_sz);
}

static void probe_storage_sysfs(struct tam_hardware_report *r)
{
    char dirpath[512];
    DIR *dir;
    struct dirent *entry;

    make_sys_path(dirpath, sizeof(dirpath), "sys/block");
    dir = opendir(dirpath);
    if (!dir)
        return;
    while ((entry = readdir(dir)) != NULL) {
        const char *name = entry->d_name;
        char path[640];
        char rem[16];

        if (name[0] == '.' ||
            strncmp(name, "loop", 4) == 0 ||
            strncmp(name, "ram", 3) == 0 ||
            strncmp(name, "zram", 4) == 0 ||
            strncmp(name, "dm-", 3) == 0 ||
            strncmp(name, "sr", 2) == 0)
            continue;
        if (r->storage_count < TAM_HARDWARE_DEV_MAX)
            snprintf(r->storage_devices[r->storage_count],
                     sizeof(r->storage_devices[0]), "%s", name);
        r->storage_count++;
        snprintf(path, sizeof(path), "%s/%s/removable", dirpath, name);
        if (read_sysfs_file(path, rem, sizeof(rem)) == 0 && strcmp(rem, "1") == 0)
            r->storage_removable_count++;
        else
            r->storage_internal_count++;
    }
    closedir(dir);
}

static void probe_network_sysfs(struct tam_hardware_report *r)
{
    char dirpath[512];
    DIR *dir;
    struct dirent *entry;

    make_sys_path(dirpath, sizeof(dirpath), "sys/class/net");
    dir = opendir(dirpath);
    if (!dir)
        return;
    while ((entry = readdir(dir)) != NULL) {
        const char *name = entry->d_name;
        char base[640];
        char wdir[704];
        char drv[64];

        if (name[0] == '.' || strcmp(name, "lo") == 0)
            continue;
        if (r->net_count < TAM_HARDWARE_DEV_MAX)
            snprintf(r->net_interfaces[r->net_count],
                     sizeof(r->net_interfaces[0]), "%s", name);
        r->net_count++;
        snprintf(base, sizeof(base), "%s/%s", dirpath, name);
        snprintf(wdir, sizeof(wdir), "%s/wireless", base);
        if (path_is_dir(wdir))
            r->net_wifi_count++;
        else
            r->net_eth_count++;
        read_driver_name(base, drv, sizeof(drv));
        if (strcmp(drv, "forcedeth") == 0)
            r->has_forcedeth = 1;
    }
    closedir(dir);
}

static void probe_memory_proc(struct tam_hardware_report *r)
{
    char path[512];
    FILE *f;
    char line[256];

    make_sys_path(path, sizeof(path), "proc/meminfo");
    f = fopen(path, "r");
    if (!f)
        return;
    while (fgets(line, sizeof(line), f)) {
        long kb = 0;
        if (sscanf(line, "MemTotal: %ld kB", &kb) == 1)
            r->mem_total_mib = kb / 1024;
        else if (sscanf(line, "SwapTotal: %ld kB", &kb) == 1)
            r->swap_total_mib = kb / 1024;
    }
    fclose(f);
}

static int is_primary_drm_card(const char *name)
{
    if (!name || strncmp(name, "card", 4) != 0 || !name[4])
        return 0;
    for (const char *p = name + 4; *p; p++) {
        if (*p < '0' || *p > '9')
            return 0;
    }
    return 1;
}

static int gpu_info_cmp(const void *a, const void *b)
{
    const struct tam_hw_gpu_info *ga = (const struct tam_hw_gpu_info *)a;
    const struct tam_hw_gpu_info *gb = (const struct tam_hw_gpu_info *)b;
    return strcmp(ga->card, gb->card);
}

static int parse_nouveau_bool(const char *val)
{
    if (!val || !*val)
        return -1;
    if ((val[0] == '1' || val[0] == 'Y' || val[0] == 'y') && val[1] == '\0')
        return 1;
    if ((val[0] == '0' || val[0] == 'N' || val[0] == 'n') && val[1] == '\0')
        return 0;
    return -1;
}

static int probe_nouveau_cmdline(int *out_val)
{
    char path[512];
    char buf[4096];
    FILE *f;
    size_t n;
    char *p;
    int found = 0;
    int val = -1;

    make_sys_path(path, sizeof(path), "proc/cmdline");
    f = fopen(path, "r");
    if (!f)
        return -1;
    n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = '\0';

    p = buf;
    while (*p) {
        char *tok;
        while (*p && isspace((unsigned char)*p))
            p++;
        if (!*p)
            break;
        tok = p;
        while (*p && !isspace((unsigned char)*p))
            p++;
        if (*p)
            *p++ = '\0';
        if (strncmp(tok, "nouveau.atomic=", 15) == 0) {
            int parsed = parse_nouveau_bool(tok + 15);
            if (parsed >= 0) {
                val = parsed;
                found = 1;
            }
        }
    }
    if (!found)
        return -1;
    *out_val = val;
    return 0;
}

struct modprobe_conf_entry {
    char name[256];
    int from_etc;
};

static int modprobe_entry_cmp(const void *a, const void *b)
{
    const struct modprobe_conf_entry *ma = (const struct modprobe_conf_entry *)a;
    const struct modprobe_conf_entry *mb = (const struct modprobe_conf_entry *)b;
    return strcmp(ma->name, mb->name);
}

static int ends_with_conf(const char *name)
{
    size_t len = strlen(name);
    return len > 5 && strcmp(name + len - 5, ".conf") == 0;
}

static void collect_modprobe_dir(const char *rel_dir, int from_etc,
                                 struct modprobe_conf_entry *entries,
                                 size_t *count, size_t max_entries)
{
    char dirpath[512];
    DIR *dir;
    struct dirent *entry;

    make_sys_path(dirpath, sizeof(dirpath), rel_dir);
    dir = opendir(dirpath);
    if (!dir)
        return;
    while ((entry = readdir(dir)) != NULL) {
        size_t i;
        int exists = 0;
        if (entry->d_name[0] == '.' || !ends_with_conf(entry->d_name))
            continue;
        for (i = 0; i < *count; i++) {
            if (strcmp(entries[i].name, entry->d_name) == 0) {
                if (from_etc)
                    entries[i].from_etc = 1;
                exists = 1;
                break;
            }
        }
        if (!exists && *count < max_entries) {
            snprintf(entries[*count].name, sizeof(entries[*count].name),
                     "%s", entry->d_name);
            entries[*count].from_etc = from_etc;
            (*count)++;
        }
    }
    closedir(dir);
}

static int probe_nouveau_modprobe(int *out_val)
{
    struct modprobe_conf_entry entries[128];
    size_t count = 0;
    size_t i;
    int found = 0;
    int val = -1;

    collect_modprobe_dir("usr/lib/modprobe.d", 0, entries, &count, 128);
    collect_modprobe_dir("etc/modprobe.d", 1, entries, &count, 128);
    if (count == 0)
        return -1;
    if (count > 1)
        qsort(entries, count, sizeof(entries[0]), modprobe_entry_cmp);

    for (i = 0; i < count; i++) {
        char rel[320];
        char path[512];
        char line[1024];
        FILE *f;

        snprintf(rel, sizeof(rel), "%s/%s",
                 entries[i].from_etc ? "etc/modprobe.d" : "usr/lib/modprobe.d",
                 entries[i].name);
        make_sys_path(path, sizeof(path), rel);
        f = fopen(path, "r");
        if (!f)
            continue;
        while (fgets(line, sizeof(line), f)) {
            char *hash = strchr(line, '#');
            char *p = line;
            char *tok;
            if (hash)
                *hash = '\0';
            while (*p && isspace((unsigned char)*p))
                p++;
            tok = p;
            while (*p && !isspace((unsigned char)*p))
                p++;
            if (!*tok || (size_t)(p - tok) != 7 || strncmp(tok, "options", 7) != 0)
                continue;
            while (*p && isspace((unsigned char)*p))
                p++;
            tok = p;
            while (*p && !isspace((unsigned char)*p))
                p++;
            if (!*tok || (size_t)(p - tok) != 7 || strncmp(tok, "nouveau", 7) != 0)
                continue;
            while (*p) {
                while (*p && isspace((unsigned char)*p))
                    p++;
                if (!*p)
                    break;
                tok = p;
                while (*p && !isspace((unsigned char)*p))
                    p++;
                if (*p)
                    *p++ = '\0';
                if (strncmp(tok, "atomic=", 7) == 0) {
                    int parsed = parse_nouveau_bool(tok + 7);
                    if (parsed >= 0) {
                        val = parsed;
                        found = 1;
                    }
                }
            }
        }
        fclose(f);
    }

    if (!found)
        return -1;
    *out_val = val;
    return 0;
}

static void probe_graphics_and_pci_sysfs(struct tam_hardware_report *r)
{
    char dirpath[512];
    DIR *dir;
    struct dirent *entry;

    make_sys_path(dirpath, sizeof(dirpath), "sys/class/drm");
    dir = opendir(dirpath);
    if (dir) {
        while ((entry = readdir(dir)) != NULL && r->gpu_count < TAM_HARDWARE_DEV_MAX) {
            char base[640];
            if (!is_primary_drm_card(entry->d_name))
                continue;
            struct tam_hw_gpu_info *g = &r->gpus[r->gpu_count++];
            memset(g, 0, sizeof(*g));
            snprintf(g->card, sizeof(g->card), "%s", entry->d_name);
            snprintf(base, sizeof(base), "%s/%s", dirpath, entry->d_name);
            read_driver_name(base, g->driver, sizeof(g->driver));
            if (strcmp(g->driver, "nouveau") == 0)
                r->has_nouveau = 1;
        }
        closedir(dir);

        if (r->gpu_count > 1)
            qsort(r->gpus, r->gpu_count, sizeof(r->gpus[0]), gpu_info_cmp);

        /* Count connected connectors per card */
        dir = opendir(dirpath);
        if (dir) {
            while ((entry = readdir(dir)) != NULL) {
                for (size_t i = 0; i < r->gpu_count; i++) {
                    size_t clen = strlen(r->gpus[i].card);
                    if (strncmp(entry->d_name, r->gpus[i].card, clen) == 0 &&
                        entry->d_name[clen] == '-') {
                        char spath[704];
                        char status[32];
                        snprintf(spath, sizeof(spath), "%s/%s/status",
                                 dirpath, entry->d_name);
                        if (read_sysfs_file(spath, status, sizeof(status)) == 0 &&
                            strcmp(status, "connected") == 0) {
                            r->gpus[i].connected++;
                        }
                    }
                }
            }
            closedir(dir);
        }
    }

    /* Check nouveau atomic parameter if present */
    {
        char apath[512];
        char moddir[512];
        char aval[32];
        struct stat st;
        make_sys_path(apath, sizeof(apath), "sys/module/nouveau/parameters/atomic");
        make_sys_path(moddir, sizeof(moddir), "sys/module/nouveau");
        if (read_sysfs_file(apath, aval, sizeof(aval)) == 0) {
            r->has_nouveau = 1;
            r->nouveau_atomic = parse_nouveau_bool(aval);
            snprintf(r->nouveau_atomic_source, sizeof(r->nouveau_atomic_source), "sysfs");
        } else {
            int param_exists = (stat(apath, &st) == 0);
            if (param_exists || path_is_dir(moddir))
                r->has_nouveau = 1;
            if (param_exists) {
                r->nouveau_atomic_unreadable = 1;
                unavailable_add(r, "nouveau.atomic");
            }
            if (r->has_nouveau) {
                int req = -1;
                if (probe_nouveau_cmdline(&req) == 0) {
                    r->nouveau_atomic_requested = req;
                    snprintf(r->nouveau_atomic_source, sizeof(r->nouveau_atomic_source), "cmdline");
                } else if (probe_nouveau_modprobe(&req) == 0) {
                    r->nouveau_atomic_requested = req;
                    snprintf(r->nouveau_atomic_source, sizeof(r->nouveau_atomic_source), "modprobe.d");
                }
            }
        }
    }

    /* Scan PCI devices for Broadcom Wi-Fi and older NVIDIA hardware */
    make_sys_path(dirpath, sizeof(dirpath), "sys/bus/pci/devices");
    dir = opendir(dirpath);
    if (dir) {
        while ((entry = readdir(dir)) != NULL) {
            char vpath[640];
            char dpath[640];
            char vend[32];
            char dev[32];
            if (entry->d_name[0] == '.')
                continue;
            snprintf(vpath, sizeof(vpath), "%s/%s/vendor", dirpath, entry->d_name);
            snprintf(dpath, sizeof(dpath), "%s/%s/device", dirpath, entry->d_name);
            if (read_sysfs_file(vpath, vend, sizeof(vend)) != 0 ||
                read_sysfs_file(dpath, dev, sizeof(dev)) != 0)
                continue;
            if (strcmp(vend, "0x14e4") == 0) {
                if (strcmp(dev, "0x43a0") == 0)
                    r->has_bcm4360 = 1;
                else if (strcmp(dev, "0x4331") == 0)
                    r->has_bcm4331 = 1;
                else if (strcmp(dev, "0x432b") == 0)
                    r->has_bcm4322 = 1;
            } else if (strcmp(vend, "0x10de") == 0) {
                if (strcmp(dev, "0x0863") == 0 || strcmp(dev, "0x0861") == 0)
                    r->has_nv50_9400m = 1;
                else if (strcmp(dev, "0x0ab0") == 0 || strcmp(dev, "0x0d7d") == 0)
                    r->has_forcedeth = 1;
            }
        }
        closedir(dir);
    }
}

static void probe_apple_sysfs(struct tam_hardware_report *r)
{
    char dirpath[512];
    DIR *dir;
    struct dirent *entry;

    if (str_contains_ci(r->sys_vendor, "apple") ||
        str_contains_ci(r->board_vendor, "apple") ||
        str_contains_ci(r->product_name, "mac")) {
        r->is_apple = 1;
    }

    make_sys_path(dirpath, sizeof(dirpath), "sys/class/hwmon");
    dir = opendir(dirpath);
    if (dir) {
        while ((entry = readdir(dir)) != NULL) {
            char npath[640];
            char hname[64];
            if (entry->d_name[0] == '.')
                continue;
            snprintf(npath, sizeof(npath), "%s/%s/name", dirpath, entry->d_name);
            if (read_sysfs_file(npath, hname, sizeof(hname)) == 0 &&
                strcmp(hname, "applesmc") == 0) {
                r->has_applesmc = 1;
                r->is_apple = 1;
                break;
            }
        }
        closedir(dir);
    }

    make_sys_path(dirpath, sizeof(dirpath), "sys/module/hid_apple");
    if (path_is_dir(dirpath)) {
        char fpath[640];
        char fval[32];
        r->has_hid_apple = 1;
        snprintf(fpath, sizeof(fpath), "%s/parameters/fnmode", dirpath);
        if (read_sysfs_file(fpath, fval, sizeof(fval)) == 0)
            r->hid_apple_fnmode = (int)num_or(fval, -1);
    }

    make_sys_path(dirpath, sizeof(dirpath), "sys/class/leds/smc::kbd_backlight");
    if (path_is_dir(dirpath))
        r->has_kbd_backlight = 1;

    make_sys_path(dirpath, sizeof(dirpath), "sys/class/backlight");
    dir = opendir(dirpath);
    if (dir) {
        while ((entry = readdir(dir)) != NULL) {
            if (entry->d_name[0] == '.')
                continue;
            snprintf(r->display_backlight, sizeof(r->display_backlight), "%s",
                     entry->d_name);
            break;
        }
        closedir(dir);
    }

    make_sys_path(dirpath, sizeof(dirpath), "usr/bin/mbpfan");
    if (access(dirpath, X_OK) == 0)
        r->has_mbpfan = 1;
}

int tam_hardware_probe(struct tam_hardware_report *out)
{
    struct utsname uts;
    const char *fixture;

    if (!out)
        return -1;
    memset(out, 0, sizeof(*out));
    out->family = out->model = out->stepping = -1;
    out->cores = out->logical_cpus = -1;
    out->l1d_kb = out->l1i_kb = out->l2_kb = out->l3_kb = -1;
    out->mem_total_mib = -1;
    out->swap_total_mib = -1;
    out->nouveau_atomic = -1;
    out->nouveau_atomic_requested = -1;
    out->hid_apple_fnmode = -1;

    if (uname(&uts) != 0 || !uts.machine[0])
        return -1;
    snprintf(out->architecture, sizeof(out->architecture), "%s", uts.machine);

    fixture = getenv("TAM_HARDWARE_FIXTURE_CPU");
    if (fixture && *fixture) {
        if (load_cpu_fixture(out, fixture) != 0)
            unavailable_add(out, "cpuid");
    } else if (probe_cpu_live(out) != 0) {
        /* already recorded */
    }

    read_dmi_field(out, "sys_vendor", out->sys_vendor, sizeof(out->sys_vendor),
                   "dmi.sys_vendor");
    read_dmi_field(out, "product_name", out->product_name, sizeof(out->product_name),
                   "dmi.product_name");
    read_dmi_field(out, "product_family", out->product_family,
                   sizeof(out->product_family), "dmi.product_family");
    read_dmi_field(out, "board_name", out->board_name, sizeof(out->board_name),
                   "dmi.board_name");
    read_dmi_field(out, "board_vendor", out->board_vendor, sizeof(out->board_vendor),
                   "dmi.board_vendor");
    read_dmi_field(out, "bios_vendor", out->bios_vendor, sizeof(out->bios_vendor),
                   "dmi.bios_vendor");
    read_dmi_field(out, "bios_version", out->bios_version, sizeof(out->bios_version),
                   "dmi.bios_version");

    probe_storage_sysfs(out);
    probe_network_sysfs(out);
    probe_memory_proc(out);
    probe_graphics_and_pci_sysfs(out);
    probe_apple_sysfs(out);

    return 0;
}

void tam_hardware_format_human(FILE *out, const struct tam_hardware_report *r)
{
    if (r->cpu_ok) {
        fprintf(out, "  CPU:               %s\n", r->brand[0] ? r->brand : "(unknown)");
        if (r->vendor[0])
            fprintf(out, "  Vendor:            %s\n", r->vendor);
        if (r->codename[0])
            fprintf(out, "  Codename:          %s\n", r->codename);
        if (r->family >= 0)
            fprintf(out, "  Family/Model:      %d / %d (stepping %d)\n", r->family,
                    r->model, r->stepping);
        if (r->cores >= 0 || r->logical_cpus >= 0)
            fprintf(out, "  Cores:             %d physical, %d logical\n",
                    r->cores >= 0 ? r->cores : 0,
                    r->logical_cpus >= 0 ? r->logical_cpus : 0);
        fprintf(out, "  Features:          %zu flags", r->feature_count);
        if (r->feature_count > 0) {
            size_t i;
            size_t show = r->feature_count < 8 ? r->feature_count : 8;

            fprintf(out, " (");
            for (i = 0; i < show; i++) {
                if (i)
                    fputc(',', out);
                fputs(r->features[i], out);
            }
            if (r->feature_count > show)
                fprintf(out, ",...");
            fputc(')', out);
        }
        fputc('\n', out);
    } else {
        fprintf(out, "  CPU:               (unavailable)\n");
    }
    if (r->caches_ok) {
        fprintf(out, "  Caches:            L1d=%d KiB L1i=%d KiB L2=%d KiB L3=%d KiB\n",
                r->l1d_kb, r->l1i_kb, r->l2_kb, r->l3_kb);
    }
    if (r->product_name[0] || r->board_name[0]) {
        fprintf(out, "  Product:           %s\n",
                r->product_name[0] ? r->product_name : "(unknown)");
        if (r->board_name[0])
            fprintf(out, "  Board:             %s%s%s\n", r->board_name,
                    r->board_vendor[0] ? " / " : "",
                    r->board_vendor[0] ? r->board_vendor : "");
    }
    if (r->bios_version[0] || r->bios_vendor[0])
        fprintf(out, "  BIOS:              %s%s%s\n",
                r->bios_vendor[0] ? r->bios_vendor : "",
                r->bios_vendor[0] && r->bios_version[0] ? " " : "",
                r->bios_version[0] ? r->bios_version : "");
    if (r->mem_total_mib >= 0) {
        fprintf(out, "  Memory:            %ld MiB RAM, %ld MiB swap\n",
                r->mem_total_mib, r->swap_total_mib >= 0 ? r->swap_total_mib : 0L);
    }
    if (r->storage_count > 0) {
        fprintf(out, "  Storage:           %d disk(s) (%d internal, %d removable)\n",
                r->storage_count, r->storage_internal_count, r->storage_removable_count);
    }
    if (r->net_count > 0) {
        fprintf(out, "  Network:           %d interface(s) (%d ethernet, %d wifi)\n",
                r->net_count, r->net_eth_count, r->net_wifi_count);
    }
    if (r->gpu_count > 0) {
        fprintf(out, "  GPUs:              %zu DRM card(s)", r->gpu_count);
        for (size_t i = 0; i < r->gpu_count; i++) {
            fprintf(out, "%s%s(%s, %d connected)", i == 0 ? " [" : ", ",
                    r->gpus[i].card,
                    r->gpus[i].driver[0] ? r->gpus[i].driver : "unknown",
                    r->gpus[i].connected);
        }
        fprintf(out, "]\n");
    }
    if (r->is_apple) {
        fprintf(out, "  Apple hardware:    applesmc=%s, mbpfan=%s, hid_apple=%s",
                r->has_applesmc ? "yes" : "no",
                r->has_mbpfan ? "installed" : "missing",
                r->has_hid_apple ? "loaded" : "not-loaded");
        if (r->has_hid_apple && r->hid_apple_fnmode >= 0)
            fprintf(out, "(fnmode=%d)", r->hid_apple_fnmode);
        fputc('\n', out);
    }
}

static void json_null_or_int(tam_str_t *s, const char *key, int value, int first)
{
    *s = tam_str_cat_printf(*s, "%s\"%s\":", first ? "" : ",", key);
    if (value < 0)
        *s = tam_str_cat(*s, "null");
    else
        *s = tam_str_cat_printf(*s, "%d", value);
}

static void json_str_field(tam_str_t *s, const char *key, const char *value, int first)
{
    *s = tam_str_cat_printf(*s, "%s\"%s\":", first ? "" : ",", key);
    if (!value || !*value)
        *s = tam_str_cat(*s, "null");
    else {
        *s = tam_str_cat(*s, "\"");
        *s = tam_str_cat_json(*s, value);
        *s = tam_str_cat(*s, "\"");
    }
}

int tam_hardware_format_json_inline(FILE *out, const struct tam_hardware_report *r)
{
    tam_str_t s = tam_str_new("{");
    size_t i;

    if (!s)
        return -1;
    s = tam_str_cat(s, "\"schema\":1");
    json_str_field(&s, "architecture", r->architecture, 0);

    s = tam_str_cat(s, ",\"cpu\":{");
    if (r->cpu_ok) {
        json_str_field(&s, "vendor", r->vendor, 1);
        json_str_field(&s, "brand", r->brand, 0);
        json_null_or_int(&s, "family", r->family, 0);
        json_null_or_int(&s, "model", r->model, 0);
        json_null_or_int(&s, "stepping", r->stepping, 0);
        json_str_field(&s, "codename", r->codename, 0);
        json_null_or_int(&s, "cores", r->cores, 0);
        json_null_or_int(&s, "logical_cpus", r->logical_cpus, 0);
        s = tam_str_cat(s, ",\"features\":[");
        for (i = 0; i < r->feature_count; i++) {
            if (i)
                s = tam_str_cat(s, ",");
            s = tam_str_cat(s, "\"");
            s = tam_str_cat_json(s, r->features[i]);
            s = tam_str_cat(s, "\"");
        }
        s = tam_str_cat(s, "]");
    } else {
        s = tam_str_cat(s, "\"vendor\":null,\"brand\":null,\"family\":null,"
                           "\"model\":null,\"stepping\":null,\"codename\":null,"
                           "\"cores\":null,\"logical_cpus\":null,\"features\":[]");
    }
    s = tam_str_cat(s, "}");

    s = tam_str_cat(s, ",\"caches\":{");
    json_null_or_int(&s, "l1d_kb", r->caches_ok ? r->l1d_kb : -1, 1);
    json_null_or_int(&s, "l1i_kb", r->caches_ok ? r->l1i_kb : -1, 0);
    json_null_or_int(&s, "l2_kb", r->caches_ok ? r->l2_kb : -1, 0);
    json_null_or_int(&s, "l3_kb", r->caches_ok ? r->l3_kb : -1, 0);
    s = tam_str_cat(s, "}");

    s = tam_str_cat(s, ",\"dmi\":{");
    json_str_field(&s, "sys_vendor", r->sys_vendor, 1);
    json_str_field(&s, "product_name", r->product_name, 0);
    json_str_field(&s, "product_family", r->product_family, 0);
    json_str_field(&s, "board_name", r->board_name, 0);
    json_str_field(&s, "board_vendor", r->board_vendor, 0);
    json_str_field(&s, "bios_vendor", r->bios_vendor, 0);
    json_str_field(&s, "bios_version", r->bios_version, 0);
    s = tam_str_cat(s, "}");

    s = tam_str_cat_printf(s, ",\"storage\":{\"count\":%d,\"internal\":%d,\"removable\":%d}",
                           r->storage_count, r->storage_internal_count,
                           r->storage_removable_count);
    s = tam_str_cat_printf(s, ",\"network\":{\"count\":%d,\"ethernet\":%d,\"wifi\":%d,\"forcedeth\":%s}",
                           r->net_count, r->net_eth_count, r->net_wifi_count,
                           r->has_forcedeth ? "true" : "false");
    s = tam_str_cat(s, ",\"memory\":{");
    json_null_or_int(&s, "total_mib", (int)r->mem_total_mib, 1);
    json_null_or_int(&s, "swap_mib", (int)r->swap_total_mib, 0);
    s = tam_str_cat(s, "}");

    s = tam_str_cat_printf(s, ",\"graphics\":{\"gpu_count\":%zu,\"dual_gpu\":%s,\"nouveau\":%s,",
                           r->gpu_count, r->gpu_count > 1 ? "true" : "false",
                           r->has_nouveau ? "true" : "false");
    json_null_or_int(&s, "nouveau_atomic", r->nouveau_atomic, 1);
    json_null_or_int(&s, "nouveau_atomic_requested", r->nouveau_atomic_requested, 0);
    json_str_field(&s, "nouveau_atomic_source", r->nouveau_atomic_source, 0);
    s = tam_str_cat_printf(s, ",\"geforce_9400m\":%s,\"cards\":[",
                           r->has_nv50_9400m ? "true" : "false");
    for (i = 0; i < r->gpu_count; i++) {
        if (i)
            s = tam_str_cat(s, ",");
        s = tam_str_cat(s, "{");
        json_str_field(&s, "card", r->gpus[i].card, 1);
        json_str_field(&s, "driver", r->gpus[i].driver, 0);
        s = tam_str_cat_printf(s, ",\"connected\":%d}", r->gpus[i].connected);
    }
    s = tam_str_cat(s, "]}");

    s = tam_str_cat_printf(s, ",\"apple\":{\"detected\":%s,\"applesmc\":%s,\"mbpfan\":%s,\"hid_apple\":%s,",
                           r->is_apple ? "true" : "false",
                           r->has_applesmc ? "true" : "false",
                           r->has_mbpfan ? "true" : "false",
                           r->has_hid_apple ? "true" : "false");
    json_null_or_int(&s, "hid_apple_fnmode", r->hid_apple_fnmode, 1);
    s = tam_str_cat_printf(s, ",\"kbd_backlight\":%s",
                           r->has_kbd_backlight ? "true" : "false");
    json_str_field(&s, "display_backlight", r->display_backlight, 0);
    s = tam_str_cat_printf(s, ",\"bcm4360\":%s,\"bcm4331\":%s,\"bcm4322\":%s}",
                           r->has_bcm4360 ? "true" : "false",
                           r->has_bcm4331 ? "true" : "false",
                           r->has_bcm4322 ? "true" : "false");

    s = tam_str_cat(s, ",\"unavailable\":[");
    for (i = 0; i < r->unavailable_count; i++) {
        if (i)
            s = tam_str_cat(s, ",");
        s = tam_str_cat(s, "\"");
        s = tam_str_cat_json(s, r->unavailable[i]);
        s = tam_str_cat(s, "\"");
    }
    s = tam_str_cat(s, "]}");

    fputs(s, out);
    tam_str_free(s);
    return 0;
}

int tam_hardware_format_json(FILE *out, const struct tam_hardware_report *r)
{
    if (tam_hardware_format_json_inline(out, r) != 0)
        return -1;
    fputc('\n', out);
    return 0;
}
