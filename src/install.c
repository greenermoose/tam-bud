#include <tam.h>

#include "install.h"
#include "look.h"
#include "upgrade.h"
#include "version.h"

#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/utsname.h>
#include <unistd.h>

#define TAM_EXIT_USAGE 2
#define TAM_EXIT_FAILURE 1

#define NUM_CHECKS 14

typedef enum {
    SEV_INFO = 0,
    SEV_WARN,
    SEV_ERROR,
    SEV_CRITICAL
} severity_t;

static const char *severity_str(severity_t sev)
{
    switch (sev) {
    case SEV_INFO: return "info";
    case SEV_WARN: return "warn";
    case SEV_ERROR: return "error";
    case SEV_CRITICAL: return "critical";
    default: return "info";
    }
}

typedef struct {
    char task_id[64];
    char name[128];
    char status[16]; /* "pass", "fail", "unknown" */
    bool pass;
    bool fail;
    severity_t severity;
    char help_ref[128];
    char summary[128];
    char evidence_text[256];
    char evidence_json[512];
} check_item_t;

typedef struct {
    char name[128];
    char pretty_name[128];
    char id[64];
    char id_like[64];
    char version_id[64];
    char build_id[64];
} os_release_t;

/* Copy a value into a JSON string body, escaping quotes, backslashes and
 * control characters; truncates to fit. */
static void json_escape_into(char *out, size_t size, const char *in)
{
    size_t used = 0;
    for (const unsigned char *c = (const unsigned char *)in; *c != '\0'; c++) {
        char piece[8];
        if (*c == '"' || *c == '\\') {
            snprintf(piece, sizeof(piece), "\\%c", *c);
        } else if (*c < 0x20) {
            snprintf(piece, sizeof(piece), "\\u%04x", *c);
        } else {
            piece[0] = (char)*c;
            piece[1] = '\0';
        }
        size_t len = strlen(piece);
        if (used + len + 1 > size) {
            break;
        }
        memcpy(out + used, piece, len);
        used += len;
    }
    out[used] = '\0';
}

static bool is_whitelisted_probe(const char *cmd)
{
    if (cmd == NULL) {
        return false;
    }
    const char *base = strrchr(cmd, '/');
    if (base != NULL) {
        base++;
    } else {
        base = cmd;
    }
    return (strcmp(base, "findmnt") == 0 ||
            strcmp(base, "systemctl") == 0 ||
            strcmp(base, "udevadm") == 0 ||
            strcmp(base, "pkexec") == 0);
}

static tam_exec_result_t safe_probe_exec(const char *const argv[])
{
    tam_exec_result_t res;
    memset(&res, 0, sizeof(res));
    res.exit_code = -1;

    if (argv == NULL || argv[0] == NULL) {
        return res;
    }

    if (!is_whitelisted_probe(argv[0])) {
        return res;
    }

    /* Safe Execution Envelope: LC_ALL=C, bounded timeout <= 500ms, detached TTY */
    setenv("LC_ALL", "C", 1);
    return tam_exec(argv, 500);
}

/* TAM_INSPECT_ROOT prefixes the os-release paths so tests can supply
 * fixture files; it is unset in normal use. */
static char *os_release_read(const char *path)
{
    const char *root = getenv("TAM_INSPECT_ROOT");
    if (root == NULL || root[0] == '\0') {
        return tam_fs_read(path, 0, NULL);
    }
    char full[4096];
    snprintf(full, sizeof(full), "%s%s", root, path);
    return tam_fs_read(full, 0, NULL);
}

static void parse_os_release_data(os_release_t *info, char *data);

/* One os-release file; false when it is missing. */
static bool parse_os_release_file(const char *path, os_release_t *info)
{
    memset(info, 0, sizeof(*info));
    char *data = os_release_read(path);
    if (data == NULL) {
        return false;
    }
    parse_os_release_data(info, data);
    return true;
}

/* The effective identity: /etc/os-release, else the vendor file (os-release(5)). */
static void parse_os_release(os_release_t *info)
{
    if (parse_os_release_file("/etc/os-release", info) ||
        parse_os_release_file("/usr/lib/os-release", info)) {
        return;
    }
    snprintf(info->name, sizeof(info->name), "Linux");
    snprintf(info->id, sizeof(info->id), "unknown");
}

static void parse_os_release_data(os_release_t *info, char *data)
{

    char *line = data;
    while (*line != '\0') {
        char *eol = strchr(line, '\n');
        if (eol != NULL) {
            *eol = '\0';
        }

        while (*line == ' ' || *line == '\t') {
            line++;
        }
        if (*line != '#' && *line != '\0') {
            char *eq = strchr(line, '=');
            if (eq != NULL) {
                *eq = '\0';
                char *key = line;
                char *val = eq + 1;

                char *k_end = eq - 1;
                while (k_end >= key && (*k_end == ' ' || *k_end == '\t')) {
                    *k_end-- = '\0';
                }

                while (*val == ' ' || *val == '\t') {
                    val++;
                }
                if (*val == '"' || *val == '\'') {
                    char quote = *val;
                    val++;
                    char *close_q = strchr(val, quote);
                    if (close_q != NULL) {
                        *close_q = '\0';
                    }
                } else {
                    char *v_end = val + strlen(val) - 1;
                    while (v_end >= val && (*v_end == ' ' || *v_end == '\t' || *v_end == '\r')) {
                        *v_end-- = '\0';
                    }
                }

                if (strcmp(key, "NAME") == 0) {
                    snprintf(info->name, sizeof(info->name), "%s", val);
                } else if (strcmp(key, "PRETTY_NAME") == 0) {
                    snprintf(info->pretty_name, sizeof(info->pretty_name), "%s", val);
                } else if (strcmp(key, "ID") == 0) {
                    snprintf(info->id, sizeof(info->id), "%s", val);
                } else if (strcmp(key, "ID_LIKE") == 0) {
                    snprintf(info->id_like, sizeof(info->id_like), "%s", val);
                } else if (strcmp(key, "VERSION_ID") == 0) {
                    snprintf(info->version_id, sizeof(info->version_id), "%s", val);
                } else if (strcmp(key, "BUILD_ID") == 0) {
                    snprintf(info->build_id, sizeof(info->build_id), "%s", val);
                }
            }
        }

        if (eol == NULL) {
            break;
        }
        line = eol + 1;
    }

    free(data);

    if (info->name[0] == '\0') {
        if (info->pretty_name[0] != '\0') {
            snprintf(info->name, sizeof(info->name), "%s", info->pretty_name);
        } else {
            snprintf(info->name, sizeof(info->name), "Linux");
        }
    }
    if (info->id[0] == '\0') {
        snprintf(info->id, sizeof(info->id), "unknown");
    }
}

static bool is_command_available(const char *cmd)
{
    if (cmd == NULL || cmd[0] == '\0') {
        return false;
    }
    if (strchr(cmd, '/') != NULL) {
        return access(cmd, X_OK) == 0;
    }
    const char *path_env = getenv("PATH");
    if (path_env == NULL || path_env[0] == '\0') {
        path_env = "/usr/local/bin:/usr/bin:/bin";
    }
    char *copy = strdup(path_env);
    if (copy == NULL) {
        return false;
    }
    bool found = false;
    char *token = copy;
    while (*token != '\0') {
        char *colon = strchr(token, ':');
        if (colon != NULL) {
            *colon = '\0';
        }
        if (token[0] != '\0') {
            char full[1024];
            snprintf(full, sizeof(full), "%s/%s", token, cmd);
            if (access(full, X_OK) == 0) {
                found = true;
                break;
            }
        }
        if (colon == NULL) {
            break;
        }
        token = colon + 1;
    }
    free(copy);
    return found;
}

static void get_package_tools(char *out, size_t maxlen)
{
    static const char *tools[] = {
        "pacman",
        "nix",
        "home-manager",
        "mise",
        "xbps-install",
        "xbps-query",
        "apt",
        "dpkg",
        NULL
    };
    out[0] = '\0';
    size_t cur_len = 0;
    for (int i = 0; tools[i] != NULL; i++) {
        if (is_command_available(tools[i])) {
            if (cur_len > 0) {
                cur_len += snprintf(out + cur_len, maxlen > cur_len ? maxlen - cur_len : 0, ", ");
            }
            cur_len += snprintf(out + cur_len, maxlen > cur_len ? maxlen - cur_len : 0, "%s", tools[i]);
        }
    }
    if (out[0] == '\0') {
        snprintf(out, maxlen, "none detected");
    }
}

static void get_privilege_tools(char *out, size_t maxlen)
{
    static const char *tools[] = {
        "pkexec",
        "sudo",
        "doas",
        NULL
    };
    out[0] = '\0';
    size_t cur_len = 0;
    for (int i = 0; tools[i] != NULL; i++) {
        if (is_command_available(tools[i])) {
            if (cur_len > 0) {
                cur_len += snprintf(out + cur_len, maxlen > cur_len ? maxlen - cur_len : 0, ", ");
            }
            cur_len += snprintf(out + cur_len, maxlen > cur_len ? maxlen - cur_len : 0, "%s", tools[i]);
        }
    }
    if (out[0] == '\0') {
        snprintf(out, maxlen, "none");
    }
}

static void get_root_filesystem(char *out, size_t maxlen)
{
    snprintf(out, maxlen, "unknown");

    if (is_command_available("findmnt")) {
        const char *const argv[] = {"findmnt", "-n", "-o", "FSTYPE", "/", NULL};
        tam_exec_result_t res = safe_probe_exec(argv);
        if (res.exit_code == 0 && res.stdout_buf != NULL && res.stdout_len > 0) {
            char *nl = strchr(res.stdout_buf, '\n');
            if (nl != NULL) {
                *nl = '\0';
            }
            char *p = res.stdout_buf;
            while (*p == ' ' || *p == '\t') {
                p++;
            }
            if (*p != '\0') {
                snprintf(out, maxlen, "%s", p);
                tam_exec_result_free(&res);
                return;
            }
        }
        tam_exec_result_free(&res);
    }

    FILE *f = fopen("/proc/mounts", "r");
    if (f == NULL) {
        return;
    }
    char line[1024];
    while (fgets(line, sizeof(line), f) != NULL) {
        char dev[256], mnt[256], fstype[64];
        if (sscanf(line, "%255s %255s %63s", dev, mnt, fstype) == 3) {
            if (strcmp(mnt, "/") == 0) {
                snprintf(out, maxlen, "%s", fstype);
                break;
            }
        }
    }
    fclose(f);
}

static void get_graphics_device(char *out, size_t maxlen)
{
    snprintf(out, maxlen, "none detected");
    char path[64];
    for (int i = 0; i < 8; i++) {
        snprintf(path, sizeof(path), "/dev/dri/card%d", i);
        if (access(path, F_OK) == 0) {
            snprintf(out, maxlen, "%s (available)", path);
            return;
        }
    }
}

static const char *get_init_system(void)
{
    if (access("/run/systemd/system", F_OK) == 0) {
        return "systemd";
    }
    if (access("/run/runit", F_OK) == 0) {
        return "runit";
    }
    size_t len = 0;
    char *comm = tam_fs_read("/proc/1/comm", 0, &len);
    if (comm != NULL) {
        char *nl = strchr(comm, '\n');
        if (nl != NULL) {
            *nl = '\0';
        }
        if (strcmp(comm, "systemd") == 0) {
            free(comm);
            return "systemd";
        }
        if (strcmp(comm, "runit") == 0) {
            free(comm);
            return "runit";
        }
        free(comm);
    }
    return "unknown";
}

static void get_profiles(const os_release_t *info, char *supported, size_t s_len, char *target_base, size_t t_len)
{
    if (strcasecmp(info->id, "arch") == 0 ||
        strcasestr(info->id_like, "arch") != NULL) {
        snprintf(supported, s_len, "arch");
        snprintf(target_base, t_len, "arch");
    } else if (strcasecmp(info->id, "void") == 0) {
        snprintf(supported, s_len, "void");
        snprintf(target_base, t_len, "void");
    } else if (strcasecmp(info->id, "antix") == 0 ||
               strcasecmp(info->id, "debian") == 0 ||
               strcasestr(info->id_like, "debian") != NULL) {
        snprintf(supported, s_len, "antix");
        snprintf(target_base, t_len, "antix");
    } else {
        snprintf(supported, s_len, "none (unsupported host distribution)");
        snprintf(target_base, t_len, "unknown");
    }
}

static const char *detect_container(void)
{
    const char *root = getenv("TAM_INSPECT_ROOT");
    if (root != NULL && root[0] != '\0') {
        char path[4096];
        snprintf(path, sizeof(path), "%s/run/.containerenv", root);
        if (access(path, F_OK) == 0) {
            return "podman";
        }
        snprintf(path, sizeof(path), "%s/.dockerenv", root);
        if (access(path, F_OK) == 0) {
            return "docker";
        }
    } else {
        if (access("/run/.containerenv", F_OK) == 0) {
            return "podman";
        }
        if (access("/.dockerenv", F_OK) == 0) {
            return "docker";
        }
    }
    const char *env = getenv("container");
    if (env != NULL && env[0] != '\0') {
        return env;
    }
    return NULL;
}

static void collect_checks(check_item_t *checks, size_t max_checks,
                           const os_release_t *os, const struct utsname *uts,
                           const char *pkg_tools, const char *priv_tools,
                           const char *root_fs, const char *gpu_dev,
                           const struct tam_hardware_report *hw,
                           const char *container)
{
    (void)os;
    (void)priv_tools;
    if (max_checks < NUM_CHECKS) {
        return;
    }

    char container_json[64] = "";
    if (container != NULL) {
        json_escape_into(container_json, sizeof(container_json), container);
    }

    /* Check 0: privilege_pkexec (detect-and-degrade, R-A5) */
    snprintf(checks[0].task_id, sizeof(checks[0].task_id), "privilege_pkexec");
    snprintf(checks[0].name, sizeof(checks[0].name), "Privilege tool presence");
    snprintf(checks[0].help_ref, sizeof(checks[0].help_ref), "systems/recovery/recovery.html");
    if (container != NULL) {
        snprintf(checks[0].status, sizeof(checks[0].status), "pass");
        checks[0].pass = true;
        checks[0].fail = false;
        checks[0].severity = SEV_INFO;
        snprintf(checks[0].summary, sizeof(checks[0].summary),
                 "pkexec check does not apply in a container");
        snprintf(checks[0].evidence_text, sizeof(checks[0].evidence_text),
                 "container (%s); pkexec not required", container);
        snprintf(checks[0].evidence_json, sizeof(checks[0].evidence_json),
                 "\"tool\": \"pkexec\", \"container\": \"%s\", \"applicable\": false", container_json);
    } else if (is_command_available("pkexec")) {
        snprintf(checks[0].status, sizeof(checks[0].status), "pass");
        checks[0].pass = true;
        checks[0].fail = false;
        checks[0].severity = SEV_INFO;
        snprintf(checks[0].summary, sizeof(checks[0].summary),
                 "polkit pkexec is available for non-interactive privileged reads");
        snprintf(checks[0].evidence_text, sizeof(checks[0].evidence_text),
                 "/usr/bin/pkexec available");
        snprintf(checks[0].evidence_json, sizeof(checks[0].evidence_json),
                 "\"tool\": \"pkexec\", \"available\": true, \"path\": \"/usr/bin/pkexec\"");
    } else {
        snprintf(checks[0].status, sizeof(checks[0].status), "unknown");
        checks[0].pass = false;
        checks[0].fail = true;
        checks[0].severity = SEV_WARN;
        snprintf(checks[0].summary, sizeof(checks[0].summary),
                 "privilege tool unavailable: limited inspection");
        snprintf(checks[0].evidence_text, sizeof(checks[0].evidence_text),
                 "pkexec not found in PATH");
        snprintf(checks[0].evidence_json, sizeof(checks[0].evidence_json),
                 "\"tool\": \"pkexec\", \"available\": false, \"detail\": \"pkexec not found in PATH\"");
    }

    /* Check 1: storage_btrfs */
    snprintf(checks[1].task_id, sizeof(checks[1].task_id), "storage_btrfs");
    snprintf(checks[1].name, sizeof(checks[1].name), "Root filesystem Btrfs snapshot support");
    snprintf(checks[1].help_ref, sizeof(checks[1].help_ref), "systems/recovery/rollback.html");
    if (container != NULL) {
        snprintf(checks[1].status, sizeof(checks[1].status), "pass");
        checks[1].pass = true;
        checks[1].fail = false;
        checks[1].severity = SEV_INFO;
        snprintf(checks[1].summary, sizeof(checks[1].summary),
                 "Btrfs snapshot check does not apply in a container");
        snprintf(checks[1].evidence_text, sizeof(checks[1].evidence_text),
                 "container (%s); root filesystem is %s", container, root_fs);
        snprintf(checks[1].evidence_json, sizeof(checks[1].evidence_json),
                 "\"mount\": \"/\", \"fstype\": \"%s\", \"container\": \"%s\", \"applicable\": false",
                 root_fs, container_json);
    } else if (strcasecmp(root_fs, "btrfs") == 0) {
        snprintf(checks[1].status, sizeof(checks[1].status), "pass");
        checks[1].pass = true;
        checks[1].fail = false;
        checks[1].severity = SEV_INFO;
        snprintf(checks[1].summary, sizeof(checks[1].summary),
                 "root filesystem supports Copy-on-Write snapshots");
        snprintf(checks[1].evidence_text, sizeof(checks[1].evidence_text),
                 "root filesystem is btrfs");
        snprintf(checks[1].evidence_json, sizeof(checks[1].evidence_json),
                 "\"mount\": \"/\", \"fstype\": \"btrfs\", \"snapshot_capable\": true");
    } else {
        snprintf(checks[1].status, sizeof(checks[1].status), "fail");
        checks[1].pass = false;
        checks[1].fail = true;
        checks[1].severity = SEV_WARN;
        snprintf(checks[1].summary, sizeof(checks[1].summary),
                 "root filesystem does not support Btrfs snapshot generation rollbacks");
        snprintf(checks[1].evidence_text, sizeof(checks[1].evidence_text),
                 "root filesystem is %s", root_fs);
        snprintf(checks[1].evidence_json, sizeof(checks[1].evidence_json),
                 "\"mount\": \"/\", \"fstype\": \"%s\", \"snapshot_capable\": false", root_fs);
    }

    /* Check 2: storage_root_space */
    snprintf(checks[2].task_id, sizeof(checks[2].task_id), "storage_root_space");
    snprintf(checks[2].name, sizeof(checks[2].name), "Root filesystem free space");
    snprintf(checks[2].help_ref, sizeof(checks[2].help_ref), "systems/recovery/rollback.html");
    struct statvfs sv;
    if (statvfs("/", &sv) == 0) {
        uint64_t total = (uint64_t)sv.f_blocks * sv.f_frsize;
        uint64_t avail = (uint64_t)sv.f_bavail * sv.f_frsize;
        double pct = total > 0 ? ((double)avail / (double)total) * 100.0 : 0.0;
        double gib = (double)avail / (1024.0 * 1024.0 * 1024.0);
        if (pct >= 10.0 && gib >= 1.0) {
            snprintf(checks[2].status, sizeof(checks[2].status), "pass");
            checks[2].pass = true;
            checks[2].fail = false;
            checks[2].severity = SEV_INFO;
            snprintf(checks[2].summary, sizeof(checks[2].summary),
                     "root filesystem has sufficient free space");
            snprintf(checks[2].evidence_text, sizeof(checks[2].evidence_text),
                     "%.1f GiB available (%.1f%% free)", gib, pct);
            snprintf(checks[2].evidence_json, sizeof(checks[2].evidence_json),
                     "\"mount\": \"/\", \"total_bytes\": %" PRIu64 ", \"avail_bytes\": %" PRIu64 ", \"free_percent\": %.1f, \"avail_gib\": %.1f",
                     total, avail, pct, gib);
        } else {
            snprintf(checks[2].status, sizeof(checks[2].status), "fail");
            checks[2].pass = false;
            checks[2].fail = true;
            checks[2].severity = (pct < 5.0 || gib < 0.5) ? SEV_CRITICAL : SEV_WARN;
            snprintf(checks[2].summary, sizeof(checks[2].summary),
                     "root filesystem storage space is low");
            snprintf(checks[2].evidence_text, sizeof(checks[2].evidence_text),
                     "%.1f GiB available (%.1f%% free) - low space", gib, pct);
            snprintf(checks[2].evidence_json, sizeof(checks[2].evidence_json),
                     "\"mount\": \"/\", \"total_bytes\": %" PRIu64 ", \"avail_bytes\": %" PRIu64 ", \"free_percent\": %.1f, \"avail_gib\": %.1f, \"warning\": \"low_space\"",
                     total, avail, pct, gib);
        }
    } else {
        snprintf(checks[2].status, sizeof(checks[2].status), "unknown");
        checks[2].pass = false;
        checks[2].fail = true;
        checks[2].severity = SEV_WARN;
        snprintf(checks[2].summary, sizeof(checks[2].summary),
                 "unable to query filesystem statistics");
        snprintf(checks[2].evidence_text, sizeof(checks[2].evidence_text), "statvfs failed");
        snprintf(checks[2].evidence_json, sizeof(checks[2].evidence_json),
                 "\"mount\": \"/\", \"error\": \"statvfs failed\"");
    }

    /* Check 3: init_systemd */
    snprintf(checks[3].task_id, sizeof(checks[3].task_id), "init_systemd");
    snprintf(checks[3].name, sizeof(checks[3].name), "System init and journal supervision");
    snprintf(checks[3].help_ref, sizeof(checks[3].help_ref), "systems/maintenance/logs.html");
    const char *init = get_init_system();
    if (container != NULL) {
        snprintf(checks[3].status, sizeof(checks[3].status), "pass");
        checks[3].pass = true;
        checks[3].fail = false;
        checks[3].severity = SEV_INFO;
        snprintf(checks[3].summary, sizeof(checks[3].summary),
                 "systemd init check does not apply in a container");
        snprintf(checks[3].evidence_text, sizeof(checks[3].evidence_text),
                 "container (%s); init is %s", container, init);
        snprintf(checks[3].evidence_json, sizeof(checks[3].evidence_json),
                 "\"init\": \"%s\", \"container\": \"%s\", \"applicable\": false",
                 init, container_json);
    } else if (strcmp(init, "systemd") == 0) {
        snprintf(checks[3].status, sizeof(checks[3].status), "pass");
        checks[3].pass = true;
        checks[3].fail = false;
        checks[3].severity = SEV_INFO;
        snprintf(checks[3].summary, sizeof(checks[3].summary),
                 "systemd init system and journal diagnostics active");
        snprintf(checks[3].evidence_text, sizeof(checks[3].evidence_text), "systemd active");
        snprintf(checks[3].evidence_json, sizeof(checks[3].evidence_json),
                 "\"init\": \"systemd\", \"journal\": true");
    } else if (strcmp(init, "runit") == 0) {
        snprintf(checks[3].status, sizeof(checks[3].status), "pass");
        checks[3].pass = true;
        checks[3].fail = false;
        checks[3].severity = SEV_INFO;
        snprintf(checks[3].summary, sizeof(checks[3].summary),
                 "runit process supervision active");
        snprintf(checks[3].evidence_text, sizeof(checks[3].evidence_text), "runit active");
        snprintf(checks[3].evidence_json, sizeof(checks[3].evidence_json),
                 "\"init\": \"runit\", \"journal\": false");
    } else {
        snprintf(checks[3].status, sizeof(checks[3].status), "unknown");
        checks[3].pass = false;
        checks[3].fail = true;
        checks[3].severity = SEV_WARN;
        snprintf(checks[3].summary, sizeof(checks[3].summary),
                 "unrecognized or unmonitored init system");
        snprintf(checks[3].evidence_text, sizeof(checks[3].evidence_text), "init unknown");
        snprintf(checks[3].evidence_json, sizeof(checks[3].evidence_json),
                 "\"init\": \"unknown\"");
    }

    /* Check 4: graphics_card */
    snprintf(checks[4].task_id, sizeof(checks[4].task_id), "graphics_card");
    snprintf(checks[4].name, sizeof(checks[4].name), "Direct Rendering Manager graphics device");
    snprintf(checks[4].help_ref, sizeof(checks[4].help_ref), "systems/power.html");
    if (container != NULL) {
        snprintf(checks[4].status, sizeof(checks[4].status), "pass");
        checks[4].pass = true;
        checks[4].fail = false;
        checks[4].severity = SEV_INFO;
        snprintf(checks[4].summary, sizeof(checks[4].summary),
                 "DRM graphics check does not apply in a container");
        snprintf(checks[4].evidence_text, sizeof(checks[4].evidence_text),
                 "container (%s); graphics device not required", container);
        snprintf(checks[4].evidence_json, sizeof(checks[4].evidence_json),
                 "\"device\": \"%s\", \"container\": \"%s\", \"applicable\": false",
                 gpu_dev, container_json);
    } else if (strstr(gpu_dev, "available") != NULL) {
        snprintf(checks[4].status, sizeof(checks[4].status), "pass");
        checks[4].pass = true;
        checks[4].fail = false;
        checks[4].severity = SEV_INFO;
        snprintf(checks[4].summary, sizeof(checks[4].summary),
                 "DRM graphics device available for display output");
        snprintf(checks[4].evidence_text, sizeof(checks[4].evidence_text), "%s", gpu_dev);
        snprintf(checks[4].evidence_json, sizeof(checks[4].evidence_json),
                 "\"device\": \"%s\", \"available\": true", gpu_dev);
    } else {
        snprintf(checks[4].status, sizeof(checks[4].status), "fail");
        checks[4].pass = false;
        checks[4].fail = true;
        checks[4].severity = SEV_WARN;
        snprintf(checks[4].summary, sizeof(checks[4].summary),
                 "no DRM graphics device detected");
        snprintf(checks[4].evidence_text, sizeof(checks[4].evidence_text), "none detected");
        snprintf(checks[4].evidence_json, sizeof(checks[4].evidence_json),
                 "\"device\": \"none\", \"available\": false");
    }

    /* Check 5: package_manager */
    snprintf(checks[5].task_id, sizeof(checks[5].task_id), "package_manager");
    snprintf(checks[5].name, sizeof(checks[5].name), "Package management tools availability");
    snprintf(checks[5].help_ref, sizeof(checks[5].help_ref), "systems/maintenance/updates.html");
    if (strcmp(pkg_tools, "none detected") != 0 && pkg_tools[0] != '\0') {
        snprintf(checks[5].status, sizeof(checks[5].status), "pass");
        checks[5].pass = true;
        checks[5].fail = false;
        checks[5].severity = SEV_INFO;
        snprintf(checks[5].summary, sizeof(checks[5].summary),
                 "recognized package managers and toolchain installed");
        snprintf(checks[5].evidence_text, sizeof(checks[5].evidence_text), "%s", pkg_tools);
        snprintf(checks[5].evidence_json, sizeof(checks[5].evidence_json),
                 "\"tools\": \"%s\", \"detected\": true", pkg_tools);
    } else {
        snprintf(checks[5].status, sizeof(checks[5].status), "fail");
        checks[5].pass = false;
        checks[5].fail = true;
        checks[5].severity = SEV_WARN;
        snprintf(checks[5].summary, sizeof(checks[5].summary),
                 "no recognized package management tools found");
        snprintf(checks[5].evidence_text, sizeof(checks[5].evidence_text), "none detected");
        snprintf(checks[5].evidence_json, sizeof(checks[5].evidence_json),
                 "\"tools\": \"none\", \"detected\": false");
    }

    /* Check 6: kernel_release */
    snprintf(checks[6].task_id, sizeof(checks[6].task_id), "kernel_release");
    snprintf(checks[6].name, sizeof(checks[6].name), "Host kernel release and architecture");
    snprintf(checks[6].help_ref, sizeof(checks[6].help_ref), "systems/recovery/recovery.html");
    snprintf(checks[6].status, sizeof(checks[6].status), "pass");
    checks[6].pass = true;
    checks[6].fail = false;
    checks[6].severity = SEV_INFO;
    snprintf(checks[6].summary, sizeof(checks[6].summary),
             "kernel release and architecture verified");
    snprintf(checks[6].evidence_text, sizeof(checks[6].evidence_text), "%s", uts->release);
    snprintf(checks[6].evidence_json, sizeof(checks[6].evidence_json),
             "\"release\": \"%s\", \"machine\": \"%s\"", uts->release, uts->machine);

    /* Check 7: os_identity. An os-release in /etc that names another
     * distribution than the vendor file is a leftover override, such as the
     * one Omarchy's installer copied in (D181). */
    snprintf(checks[7].task_id, sizeof(checks[7].task_id), "os_identity");
    snprintf(checks[7].name, sizeof(checks[7].name), "Operating system identity");
    snprintf(checks[7].help_ref, sizeof(checks[7].help_ref), "systems/maintenance/index.html");
    os_release_t etc_os;
    os_release_t vendor_os;
    bool have_etc = parse_os_release_file("/etc/os-release", &etc_os);
    bool have_vendor = parse_os_release_file("/usr/lib/os-release", &vendor_os);
    if (have_etc && have_vendor && strcmp(etc_os.id, vendor_os.id) != 0) {
        snprintf(checks[7].status, sizeof(checks[7].status), "fail");
        checks[7].pass = false;
        checks[7].fail = true;
        checks[7].severity = SEV_WARN;
        snprintf(checks[7].summary, sizeof(checks[7].summary),
                 "/etc/os-release overrides the base distribution's identity");
        snprintf(checks[7].evidence_text, sizeof(checks[7].evidence_text),
                 "/etc/os-release ID=%s over /usr/lib/os-release ID=%s", etc_os.id, vendor_os.id);
        snprintf(checks[7].evidence_json, sizeof(checks[7].evidence_json),
                 "\"etc_id\": \"%s\", \"vendor_id\": \"%s\", \"override\": true",
                 etc_os.id, vendor_os.id);
    } else {
        const char *id = have_etc ? etc_os.id : (have_vendor ? vendor_os.id : "unknown");
        snprintf(checks[7].status, sizeof(checks[7].status), "pass");
        checks[7].pass = true;
        checks[7].fail = false;
        checks[7].severity = SEV_INFO;
        snprintf(checks[7].summary, sizeof(checks[7].summary),
                 "os-release names the installed distribution");
        snprintf(checks[7].evidence_text, sizeof(checks[7].evidence_text), "ID=%s", id);
        snprintf(checks[7].evidence_json, sizeof(checks[7].evidence_json),
                 "\"id\": \"%s\", \"override\": false", id);
    }

    /* Check 8: tamlinux_version. Tamlinux is deployed per user; root itself
     * has no deployment to report. */
    snprintf(checks[8].task_id, sizeof(checks[8].task_id), "tamlinux_version");
    snprintf(checks[8].name, sizeof(checks[8].name), "Tamlinux deployment for this user");
    snprintf(checks[8].help_ref, sizeof(checks[8].help_ref), "tamlinux/development/tam.html");
    char *version = cultivar_version();
    char *user = cultivar_user();
    char *vpath = cultivar_path("version");
    const char *who = user != NULL ? user : "this user";
    const char *where = vpath != NULL ? vpath : "unknown";
    char who_json[64];
    char where_json[256];
    char version_json[96];
    json_escape_into(who_json, sizeof(who_json), who);
    json_escape_into(where_json, sizeof(where_json), where);
    json_escape_into(version_json, sizeof(version_json), version != NULL ? version : "");
    if (version != NULL) {
        snprintf(checks[8].status, sizeof(checks[8].status), "pass");
        checks[8].pass = true;
        checks[8].fail = false;
        checks[8].severity = SEV_INFO;
        snprintf(checks[8].summary, sizeof(checks[8].summary),
                 "Tamlinux %.40s is deployed for %.40s", version, who);
        snprintf(checks[8].evidence_text, sizeof(checks[8].evidence_text), "%.200s", where);
        snprintf(checks[8].evidence_json, sizeof(checks[8].evidence_json),
                 "\"user\": \"%s\", \"version\": \"%s\", \"path\": \"%s\"", who_json, version_json, where_json);
    } else if (cultivar_for_root()) {
        snprintf(checks[8].status, sizeof(checks[8].status), "pass");
        checks[8].pass = true;
        checks[8].fail = false;
        checks[8].severity = SEV_INFO;
        snprintf(checks[8].summary, sizeof(checks[8].summary),
                 "running as root; Tamlinux is deployed per user");
        snprintf(checks[8].evidence_text, sizeof(checks[8].evidence_text), "no version file at %.200s", where);
        snprintf(checks[8].evidence_json, sizeof(checks[8].evidence_json),
                 "\"user\": \"root\", \"version\": null, \"path\": \"%s\"", where_json);
    } else {
        snprintf(checks[8].status, sizeof(checks[8].status), "fail");
        checks[8].pass = false;
        checks[8].fail = true;
        checks[8].severity = SEV_INFO;
        snprintf(checks[8].summary, sizeof(checks[8].summary),
                 "Tamlinux is not deployed for %.40s", who);
        snprintf(checks[8].evidence_text, sizeof(checks[8].evidence_text), "no version file at %.200s", where);
        snprintf(checks[8].evidence_json, sizeof(checks[8].evidence_json),
                 "\"user\": \"%s\", \"version\": null, \"path\": \"%s\"", who_json, where_json);
    }
    free(version);
    free(user);
    free(vpath);

    /* Check 9: storage_devices */
    snprintf(checks[9].task_id, sizeof(checks[9].task_id), "storage_devices");
    snprintf(checks[9].name, sizeof(checks[9].name), "Storage device availability");
    snprintf(checks[9].help_ref, sizeof(checks[9].help_ref), "tamlinux/storage-stall.html");
    if (container != NULL) {
        snprintf(checks[9].status, sizeof(checks[9].status), "pass");
        checks[9].pass = true;
        checks[9].fail = false;
        checks[9].severity = SEV_INFO;
        snprintf(checks[9].summary, sizeof(checks[9].summary),
                 "host hardware check does not apply in a container");
        snprintf(checks[9].evidence_text, sizeof(checks[9].evidence_text),
                 "container (%s); host storage probes do not apply", container);
        snprintf(checks[9].evidence_json, sizeof(checks[9].evidence_json),
                 "\"container\": \"%s\", \"applicable\": false", container_json);
    } else if (hw != NULL && hw->storage_count == 0) {
        snprintf(checks[9].status, sizeof(checks[9].status), "fail");
        checks[9].pass = false;
        checks[9].fail = true;
        checks[9].severity = SEV_WARN;
        snprintf(checks[9].summary, sizeof(checks[9].summary),
                 "no non-virtual storage devices detected (check SATA/NVMe cable or USB drive)");
        snprintf(checks[9].evidence_text, sizeof(checks[9].evidence_text),
                 "0 disks in /sys/block");
        snprintf(checks[9].evidence_json, sizeof(checks[9].evidence_json),
                 "\"count\": 0, \"internal\": 0, \"removable\": 0");
    } else if (hw != NULL && hw->storage_internal_count == 0 && hw->storage_removable_count > 0) {
        snprintf(checks[9].status, sizeof(checks[9].status), "pass");
        checks[9].pass = true;
        checks[9].fail = false;
        checks[9].severity = SEV_WARN;
        snprintf(checks[9].summary, sizeof(checks[9].summary),
                 "only removable storage detected (%d removable, 0 internal); USB install or missing internal drive",
                 hw->storage_removable_count);
        snprintf(checks[9].evidence_text, sizeof(checks[9].evidence_text),
                 "%d disk(s), 0 internal, %d removable",
                 hw->storage_count, hw->storage_removable_count);
        snprintf(checks[9].evidence_json, sizeof(checks[9].evidence_json),
                 "\"count\": %d, \"internal\": 0, \"removable\": %d",
                 hw->storage_count, hw->storage_removable_count);
    } else {
        int sc = hw != NULL ? hw->storage_count : 0;
        int si = hw != NULL ? hw->storage_internal_count : 0;
        int sr = hw != NULL ? hw->storage_removable_count : 0;
        snprintf(checks[9].status, sizeof(checks[9].status), "pass");
        checks[9].pass = true;
        checks[9].fail = false;
        checks[9].severity = SEV_INFO;
        snprintf(checks[9].summary, sizeof(checks[9].summary),
                 "storage devices detected");
        snprintf(checks[9].evidence_text, sizeof(checks[9].evidence_text),
                 "%d disk(s) (%d internal, %d removable)", sc, si, sr);
        snprintf(checks[9].evidence_json, sizeof(checks[9].evidence_json),
                 "\"count\": %d, \"internal\": %d, \"removable\": %d", sc, si, sr);
    }

    /* Check 10: network_interfaces */
    snprintf(checks[10].task_id, sizeof(checks[10].task_id), "network_interfaces");
    snprintf(checks[10].name, sizeof(checks[10].name), "Network interfaces and Mac/Broadcom drivers");
    snprintf(checks[10].help_ref, sizeof(checks[10].help_ref), "tamlinux/no-network.html");
    if (container != NULL) {
        snprintf(checks[10].status, sizeof(checks[10].status), "pass");
        checks[10].pass = true;
        checks[10].fail = false;
        checks[10].severity = SEV_INFO;
        snprintf(checks[10].summary, sizeof(checks[10].summary),
                 "host hardware check does not apply in a container");
        snprintf(checks[10].evidence_text, sizeof(checks[10].evidence_text),
                 "container (%s); host network driver probes do not apply", container);
        snprintf(checks[10].evidence_json, sizeof(checks[10].evidence_json),
                 "\"container\": \"%s\", \"applicable\": false", container_json);
    } else if (hw != NULL && hw->net_count == 0) {
        snprintf(checks[10].status, sizeof(checks[10].status), "fail");
        checks[10].pass = false;
        checks[10].fail = true;
        checks[10].severity = SEV_WARN;
        if (hw->has_bcm4360) {
            snprintf(checks[10].summary, sizeof(checks[10].summary),
                     "no network interface; Broadcom BCM4360 needs offline broadcom-wl-dkms");
        } else if (hw->has_bcm4322 || hw->has_bcm4331) {
            snprintf(checks[10].summary, sizeof(checks[10].summary),
                     "no network interface; Broadcom Wi-Fi needs b43-fwcutter and b43-firmware");
        } else {
            snprintf(checks[10].summary, sizeof(checks[10].summary),
                     "only loopback (lo) detected; use offline removable media or USB-Ethernet");
        }
        snprintf(checks[10].evidence_text, sizeof(checks[10].evidence_text),
                 "0 non-loopback interfaces (bcm4360=%d, bcm4331=%d, bcm4322=%d)",
                 hw->has_bcm4360, hw->has_bcm4331, hw->has_bcm4322);
        snprintf(checks[10].evidence_json, sizeof(checks[10].evidence_json),
                 "\"count\": 0, \"bcm4360\": %s, \"bcm4331\": %s, \"bcm4322\": %s",
                 hw->has_bcm4360 ? "true" : "false",
                 hw->has_bcm4331 ? "true" : "false",
                 hw->has_bcm4322 ? "true" : "false");
    } else if (hw != NULL && hw->has_forcedeth) {
        snprintf(checks[10].status, sizeof(checks[10].status), "pass");
        checks[10].pass = true;
        checks[10].fail = false;
        checks[10].severity = SEV_WARN;
        snprintf(checks[10].summary, sizeof(checks[10].summary),
                 "NVIDIA forcedeth Ethernet detected; pass forcedeth.msi=0 forcedeth.msix=0 to avoid lockups");
        snprintf(checks[10].evidence_text, sizeof(checks[10].evidence_text),
                 "%d interface(s), forcedeth=true", hw->net_count);
        snprintf(checks[10].evidence_json, sizeof(checks[10].evidence_json),
                 "\"count\": %d, \"forcedeth\": true", hw->net_count);
    } else if (hw != NULL && (hw->has_bcm4360 || hw->has_bcm4322 || hw->has_bcm4331) && hw->net_wifi_count == 0) {
        snprintf(checks[10].status, sizeof(checks[10].status), "pass");
        checks[10].pass = true;
        checks[10].fail = false;
        checks[10].severity = SEV_WARN;
        snprintf(checks[10].summary, sizeof(checks[10].summary),
                 "Broadcom Wi-Fi PCI card present without wireless interface (install %s)",
                 hw->has_bcm4360 ? "broadcom-wl-dkms" : "b43-firmware");
        snprintf(checks[10].evidence_text, sizeof(checks[10].evidence_text),
                 "%d ethernet, 0 wifi", hw->net_eth_count);
        snprintf(checks[10].evidence_json, sizeof(checks[10].evidence_json),
                 "\"ethernet\": %d, \"wifi\": 0, \"broadcom_missing_wifi\": true",
                 hw->net_eth_count);
    } else {
        int nc = hw != NULL ? hw->net_count : 0;
        int ne = hw != NULL ? hw->net_eth_count : 0;
        int nw = hw != NULL ? hw->net_wifi_count : 0;
        snprintf(checks[10].status, sizeof(checks[10].status), "pass");
        checks[10].pass = true;
        checks[10].fail = false;
        checks[10].severity = SEV_INFO;
        snprintf(checks[10].summary, sizeof(checks[10].summary),
                 "network interfaces detected");
        snprintf(checks[10].evidence_text, sizeof(checks[10].evidence_text),
                 "%d interface(s) (%d ethernet, %d wifi)", nc, ne, nw);
        snprintf(checks[10].evidence_json, sizeof(checks[10].evidence_json),
                 "\"count\": %d, \"ethernet\": %d, \"wifi\": %d", nc, ne, nw);
    }

    /* Check 11: memory_headroom */
    snprintf(checks[11].task_id, sizeof(checks[11].task_id), "memory_headroom");
    snprintf(checks[11].name, sizeof(checks[11].name), "Memory and swap headroom for installation");
    snprintf(checks[11].help_ref, sizeof(checks[11].help_ref), "tamlinux/install-blockers.html");
    if (container != NULL) {
        snprintf(checks[11].status, sizeof(checks[11].status), "pass");
        checks[11].pass = true;
        checks[11].fail = false;
        checks[11].severity = SEV_INFO;
        snprintf(checks[11].summary, sizeof(checks[11].summary),
                 "host hardware check does not apply in a container");
        snprintf(checks[11].evidence_text, sizeof(checks[11].evidence_text),
                 "container (%s); host memory probes do not apply", container);
        snprintf(checks[11].evidence_json, sizeof(checks[11].evidence_json),
                 "\"container\": \"%s\", \"applicable\": false", container_json);
    } else if (hw != NULL && hw->mem_total_mib > 0 && hw->mem_total_mib <= 2560 && hw->swap_total_mib < 1024) {
        snprintf(checks[11].status, sizeof(checks[11].status), "fail");
        checks[11].pass = false;
        checks[11].fail = true;
        checks[11].severity = SEV_WARN;
        snprintf(checks[11].summary, sizeof(checks[11].summary),
                 "low memory (%ld MiB RAM, %ld MiB swap); enable a 4 GiB swap partition before pacstrap or builds",
                 hw->mem_total_mib, hw->swap_total_mib >= 0 ? hw->swap_total_mib : 0L);
        snprintf(checks[11].evidence_text, sizeof(checks[11].evidence_text),
                 "RAM=%ld MiB, swap=%ld MiB",
                 hw->mem_total_mib, hw->swap_total_mib >= 0 ? hw->swap_total_mib : 0L);
        snprintf(checks[11].evidence_json, sizeof(checks[11].evidence_json),
                 "\"ram_mib\": %ld, \"swap_mib\": %ld, \"low_memory\": true",
                 hw->mem_total_mib, hw->swap_total_mib >= 0 ? hw->swap_total_mib : 0L);
    } else {
        long ram = (hw != NULL && hw->mem_total_mib >= 0) ? hw->mem_total_mib : 0;
        long swp = (hw != NULL && hw->swap_total_mib >= 0) ? hw->swap_total_mib : 0;
        snprintf(checks[11].status, sizeof(checks[11].status), "pass");
        checks[11].pass = true;
        checks[11].fail = false;
        checks[11].severity = SEV_INFO;
        snprintf(checks[11].summary, sizeof(checks[11].summary),
                 "memory headroom sufficient for installation");
        snprintf(checks[11].evidence_text, sizeof(checks[11].evidence_text),
                 "RAM=%ld MiB, swap=%ld MiB", ram, swp);
        snprintf(checks[11].evidence_json, sizeof(checks[11].evidence_json),
                 "\"ram_mib\": %ld, \"swap_mib\": %ld, \"low_memory\": false", ram, swp);
    }

    /* Check 12: graphics_setup */
    snprintf(checks[12].task_id, sizeof(checks[12].task_id), "graphics_setup");
    snprintf(checks[12].name, sizeof(checks[12].name), "Dual-GPU and NVIDIA KMS readiness");
    snprintf(checks[12].help_ref, sizeof(checks[12].help_ref), "tamlinux/graphics-blockers.html");
    if (container != NULL) {
        snprintf(checks[12].status, sizeof(checks[12].status), "pass");
        checks[12].pass = true;
        checks[12].fail = false;
        checks[12].severity = SEV_INFO;
        snprintf(checks[12].summary, sizeof(checks[12].summary),
                 "host graphics check does not apply in a container");
        snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                 "container (%s); host GPU probes do not apply", container);
        snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                 "\"container\": \"%s\", \"applicable\": false", container_json);
    } else if (hw != NULL && hw->has_nouveau && hw->nouveau_atomic == 0) {
        snprintf(checks[12].status, sizeof(checks[12].status), "fail");
        checks[12].pass = false;
        checks[12].fail = true;
        checks[12].severity = SEV_WARN;
        snprintf(checks[12].summary, sizeof(checks[12].summary),
                 "nouveau atomic modesetting is off; enable nouveau.atomic=1 (and run mkinitcpio -P if loaded early)");
        snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                 "nouveau.atomic=0, gpu_count=%zu", hw->gpu_count);
        snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                 "\"gpu_count\": %zu, \"nouveau_atomic\": 0", hw->gpu_count);
    } else if (hw != NULL && hw->has_nouveau && hw->nouveau_atomic < 0) {
        const char *src = hw->nouveau_atomic_source[0] ? hw->nouveau_atomic_source : "none";
        if (hw->nouveau_atomic_requested == 0) {
            snprintf(checks[12].status, sizeof(checks[12].status), "fail");
            checks[12].pass = false;
            checks[12].fail = true;
            checks[12].severity = SEV_WARN;
            snprintf(checks[12].summary, sizeof(checks[12].summary),
                     "nouveau atomic requested off (%s; sysfs unreadable); set nouveau.atomic=1 (mkinitcpio -P if early)",
                     src);
            snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                     "nouveau.atomic=unreadable, requested=0 (%s), gpu_count=%zu",
                     src, hw->gpu_count);
            snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                     "\"gpu_count\": %zu, \"nouveau_atomic\": null, \"nouveau_atomic_requested\": 0, \"nouveau_atomic_source\": \"%s\"",
                     hw->gpu_count, src);
        } else if (hw->nouveau_atomic_requested == 1 && strcmp(src, "cmdline") == 0) {
            snprintf(checks[12].status, sizeof(checks[12].status), "unknown");
            checks[12].pass = false;
            checks[12].fail = false;
            checks[12].severity = SEV_INFO;
            snprintf(checks[12].summary, sizeof(checks[12].summary),
                     "nouveau.atomic=1 on /proc/cmdline; live sysfs unreadable without root (run as root to verify)");
            snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                     "nouveau.atomic=unreadable, requested=1 (cmdline), gpu_count=%zu",
                     hw->gpu_count);
            snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                     "\"gpu_count\": %zu, \"nouveau_atomic\": null, \"nouveau_atomic_requested\": 1, \"nouveau_atomic_source\": \"cmdline\"",
                     hw->gpu_count);
        } else if (hw->nouveau_atomic_requested == 1 && strcmp(src, "modprobe.d") == 0) {
            snprintf(checks[12].status, sizeof(checks[12].status), "unknown");
            checks[12].pass = false;
            checks[12].fail = false;
            checks[12].severity = SEV_WARN;
            snprintf(checks[12].summary, sizeof(checks[12].summary),
                     "nouveau atomic unreadable without root (modprobe.d has atomic=1; may miss initramfs; run mkinitcpio -P or check as root)");
            snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                     "nouveau.atomic=unreadable, requested=1 (modprobe.d), gpu_count=%zu",
                     hw->gpu_count);
            snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                     "\"gpu_count\": %zu, \"nouveau_atomic\": null, \"nouveau_atomic_requested\": 1, \"nouveau_atomic_source\": \"modprobe.d\"",
                     hw->gpu_count);
        } else {
            snprintf(checks[12].status, sizeof(checks[12].status), "unknown");
            checks[12].pass = false;
            checks[12].fail = false;
            checks[12].severity = SEV_WARN;
            snprintf(checks[12].summary, sizeof(checks[12].summary),
                     "nouveau atomic could not be read without root; enable nouveau.atomic=1 (mkinitcpio -P if early) or verify as root");
            snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                     "nouveau.atomic=unreadable, requested=none, gpu_count=%zu",
                     hw->gpu_count);
            snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                     "\"gpu_count\": %zu, \"nouveau_atomic\": null, \"nouveau_atomic_requested\": null, \"nouveau_atomic_source\": null",
                     hw->gpu_count);
        }
    } else if (hw != NULL && hw->has_nv50_9400m) {
        snprintf(checks[12].status, sizeof(checks[12].status), "pass");
        checks[12].pass = true;
        checks[12].fail = false;
        checks[12].severity = SEV_WARN;
        snprintf(checks[12].summary, sizeof(checks[12].summary),
                 "GeForce 9400M (NVAC) detected; use Mesa software rendering (llvmpipe) if 3D faults blank the screen");
        snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                 "geforce_9400m=true, gpu_count=%zu", hw->gpu_count);
        snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                 "\"gpu_count\": %zu, \"geforce_9400m\": true", hw->gpu_count);
    } else if (hw != NULL && hw->gpu_count > 1) {
        const char *conn_card = "none";
        for (size_t gi = 0; gi < hw->gpu_count; gi++) {
            if (hw->gpus[gi].connected > 0) {
                conn_card = hw->gpus[gi].card;
                break;
            }
        }
        snprintf(checks[12].status, sizeof(checks[12].status), "pass");
        checks[12].pass = true;
        checks[12].fail = false;
        checks[12].severity = SEV_INFO;
        snprintf(checks[12].summary, sizeof(checks[12].summary),
                 "dual-GPU host detected (%zu DRM cards); tam-pane 0.8.41+ selects connected GPU (%s)",
                 hw->gpu_count, conn_card);
        snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                 "%zu cards, primary connected=%s", hw->gpu_count, conn_card);
        snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                 "\"gpu_count\": %zu, \"dual_gpu\": true, \"connected_card\": \"%s\"",
                 hw->gpu_count, conn_card);
    } else {
        size_t gc = hw != NULL ? hw->gpu_count : 0;
        snprintf(checks[12].status, sizeof(checks[12].status), "pass");
        checks[12].pass = true;
        checks[12].fail = false;
        checks[12].severity = SEV_INFO;
        snprintf(checks[12].summary, sizeof(checks[12].summary),
                 "single-GPU graphics configuration");
        snprintf(checks[12].evidence_text, sizeof(checks[12].evidence_text),
                 "%zu DRM card(s)", gc);
        snprintf(checks[12].evidence_json, sizeof(checks[12].evidence_json),
                 "\"gpu_count\": %zu, \"dual_gpu\": false", gc);
    }

    /* Check 13: apple_hardware */
    snprintf(checks[13].task_id, sizeof(checks[13].task_id), "apple_hardware");
    snprintf(checks[13].name, sizeof(checks[13].name), "Apple hardware cooling, keyboard, and firmware");
    snprintf(checks[13].help_ref, sizeof(checks[13].help_ref), "tamlinux/install.html");
    if (container != NULL) {
        snprintf(checks[13].status, sizeof(checks[13].status), "pass");
        checks[13].pass = true;
        checks[13].fail = false;
        checks[13].severity = SEV_INFO;
        snprintf(checks[13].summary, sizeof(checks[13].summary),
                 "host hardware check does not apply in a container");
        snprintf(checks[13].evidence_text, sizeof(checks[13].evidence_text),
                 "container (%s); host Apple hardware probes do not apply", container);
        snprintf(checks[13].evidence_json, sizeof(checks[13].evidence_json),
                 "\"container\": \"%s\", \"applicable\": false", container_json);
    } else if (hw != NULL && hw->is_apple) {
        if (hw->has_applesmc && !hw->has_mbpfan) {
            snprintf(checks[13].status, sizeof(checks[13].status), "fail");
            checks[13].pass = false;
            checks[13].fail = true;
            checks[13].severity = SEV_WARN;
            snprintf(checks[13].summary, sizeof(checks[13].summary),
                     "Apple SMC detected without mbpfan; install and enable mbpfan before source builds");
        } else {
            snprintf(checks[13].status, sizeof(checks[13].status), "pass");
            checks[13].pass = true;
            checks[13].fail = false;
            checks[13].severity = SEV_INFO;
            snprintf(checks[13].summary, sizeof(checks[13].summary),
                     "Apple hardware checks recorded (applesmc=%s, mbpfan=%s, hid_apple=%s)",
                     hw->has_applesmc ? "yes" : "no",
                     hw->has_mbpfan ? "yes" : "no",
                     hw->has_hid_apple ? "yes" : "no");
        }
        snprintf(checks[13].evidence_text, sizeof(checks[13].evidence_text),
                 "applesmc=%d, mbpfan=%d, hid_apple=%d (fnmode=%d), kbd_bl=%d",
                 hw->has_applesmc, hw->has_mbpfan, hw->has_hid_apple,
                 hw->hid_apple_fnmode, hw->has_kbd_backlight);
        snprintf(checks[13].evidence_json, sizeof(checks[13].evidence_json),
                 "\"apple\": true, \"applesmc\": %s, \"mbpfan\": %s, \"hid_apple\": %s, \"fnmode\": %d",
                 hw->has_applesmc ? "true" : "false",
                 hw->has_mbpfan ? "true" : "false",
                 hw->has_hid_apple ? "true" : "false",
                 hw->hid_apple_fnmode);
    } else {
        snprintf(checks[13].status, sizeof(checks[13].status), "pass");
        checks[13].pass = true;
        checks[13].fail = false;
        checks[13].severity = SEV_INFO;
        snprintf(checks[13].summary, sizeof(checks[13].summary),
                 "non-Apple hardware (no Mac-specific workarounds required)");
        snprintf(checks[13].evidence_text, sizeof(checks[13].evidence_text), "apple=false");
        snprintf(checks[13].evidence_json, sizeof(checks[13].evidence_json), "\"apple\": false");
    }
}

/* A JSON string with quotes, backslashes and control characters escaped, or
 * null. Values here come from files a user can edit. */
static void print_json_string_or_null(const char *value)
{
    if (value == NULL) {
        printf("null");
        return;
    }
    tam_str_t s = tam_str_cat_json(tam_str_new(""), value);
    printf("\"%s\"", s != NULL ? s : "");
    tam_str_free(s);
}

/* A JSON string with its quotes, escaped (NULL prints ""). */
static void print_json_str(const char *value)
{
    tam_str_t s = tam_str_cat_json_str(tam_str_new(""), value != NULL ? value : "");
    fputs(s != NULL ? s : "\"\"", stdout);
    tam_str_free(s);
}

static void print_json_string_array(const char *csv)
{
    printf("[");
    if (csv != NULL && csv[0] != '\0' &&
        strcmp(csv, "none detected") != 0 &&
        strcmp(csv, "none") != 0) {
        char *copy = strdup(csv);
        if (copy != NULL) {
            char *token = copy;
            bool first = true;
            while (*token != '\0') {
                while (*token == ' ' || *token == '\t') {
                    token++;
                }
                char *comma = strchr(token, ',');
                if (comma != NULL) {
                    *comma = '\0';
                }
                size_t tlen = strlen(token);
                while (tlen > 0 && (token[tlen - 1] == ' ' || token[tlen - 1] == '\t')) {
                    token[--tlen] = '\0';
                }
                if (token[0] != '\0') {
                    fputs(first ? "" : ", ", stdout);
                    print_json_str(token);
                    first = false;
                }
                if (comma == NULL) {
                    break;
                }
                token = comma + 1;
            }
            free(copy);
        }
    }
    printf("]");
}

static void print_check_contract_json(const check_item_t *c, const char *source)
{
    printf("{\n");
    printf("  \"task_id\": \"%s\",\n", c->task_id);
    printf("  \"name\": \"%s\",\n", c->name);
    printf("  \"status\": \"%s\",\n", c->status);
    printf("  \"pass\": %s,\n", c->pass ? "true" : "false");
    printf("  \"fail\": %s,\n", c->fail ? "true" : "false");
    printf("  \"evidence\": {\n    %s\n  },\n", c->evidence_json);
    printf("  \"severity\": \"%s\",\n", severity_str(c->severity));
    printf("  \"help_ref\": \"%s\",\n", c->help_ref);
    printf("  \"source\": \"%s\",\n", source);
    printf("  \"schema_version\": \"1.0.0\"\n");
    printf("}\n");
}

static int do_run_single_check(const char *task_id, bool terse_mode, const char *source)
{
    os_release_t os;
    parse_os_release(&os);

    struct utsname uts;
    memset(&uts, 0, sizeof(uts));
    uname(&uts);

    char pkg_tools[256];
    get_package_tools(pkg_tools, sizeof(pkg_tools));

    char priv_tools[128];
    get_privilege_tools(priv_tools, sizeof(priv_tools));

    char root_fs[64];
    get_root_filesystem(root_fs, sizeof(root_fs));

    char gpu[128];
    get_graphics_device(gpu, sizeof(gpu));

    struct tam_hardware_report hw;
    bool have_hw = (tam_hardware_probe(&hw) == 0);

    check_item_t checks[NUM_CHECKS];
    collect_checks(checks, NUM_CHECKS, &os, &uts, pkg_tools, priv_tools, root_fs, gpu,
                   have_hw ? &hw : NULL, detect_container());

    for (size_t i = 0; i < NUM_CHECKS; i++) {
        if (strcmp(checks[i].task_id, task_id) == 0) {
            if (terse_mode) {
                printf("%s %s\n", checks[i].task_id, checks[i].status);
            } else {
                print_check_contract_json(&checks[i], source);
            }
            return 0;
        }
    }

    fprintf(stderr, TAM_COMMAND_NAME " check: unknown check '%s'\n"
                    "Run '" TAM_COMMAND_NAME " check' to view available checks.\n", task_id);
    return TAM_EXIT_FAILURE;
}

static int do_check_list(bool json_mode, bool terse_mode, const char *source)
{
    os_release_t os;
    parse_os_release(&os);

    struct utsname uts;
    memset(&uts, 0, sizeof(uts));
    uname(&uts);

    char pkg_tools[256];
    get_package_tools(pkg_tools, sizeof(pkg_tools));

    char priv_tools[128];
    get_privilege_tools(priv_tools, sizeof(priv_tools));

    char root_fs[64];
    get_root_filesystem(root_fs, sizeof(root_fs));

    char gpu[128];
    get_graphics_device(gpu, sizeof(gpu));

    struct tam_hardware_report hw;
    bool have_hw = (tam_hardware_probe(&hw) == 0);

    check_item_t checks[NUM_CHECKS];
    collect_checks(checks, NUM_CHECKS, &os, &uts, pkg_tools, priv_tools, root_fs, gpu,
                   have_hw ? &hw : NULL, detect_container());

    if (terse_mode) {
        for (size_t i = 0; i < NUM_CHECKS; i++) {
            printf("%s %s\n", checks[i].task_id, checks[i].status);
        }
        return 0;
    }

    if (json_mode) {
        printf("[\n");
        for (size_t i = 0; i < NUM_CHECKS; i++) {
            printf("  {\n");
            printf("    \"task_id\": \"%s\",\n", checks[i].task_id);
            printf("    \"name\": \"%s\",\n", checks[i].name);
            printf("    \"status\": \"%s\",\n", checks[i].status);
            printf("    \"pass\": %s,\n", checks[i].pass ? "true" : "false");
            printf("    \"fail\": %s,\n", checks[i].fail ? "true" : "false");
            printf("    \"evidence\": {\n      %s\n    },\n", checks[i].evidence_json);
            printf("    \"severity\": \"%s\",\n", severity_str(checks[i].severity));
            printf("    \"help_ref\": \"%s\",\n", checks[i].help_ref);
            printf("    \"source\": \"%s\",\n", source);
            printf("    \"schema_version\": \"1.0.0\"\n");
            printf("  }%s\n", (i + 1 < NUM_CHECKS) ? "," : "");
        }
        printf("]\n");
    } else {
        printf("tam check - system health and progression checks\n\n");
        printf("Available checks:\n");
        for (size_t i = 0; i < NUM_CHECKS; i++) {
            printf("  %-20s [%s] %s\n", checks[i].task_id, severity_str(checks[i].severity), checks[i].name);
            printf("                       Help: %s\n", checks[i].help_ref);
        }
        printf("\nRun 'tam check <task_id>' or 'tam inspect --check <task_id>' to evaluate.\n");
    }
    return 0;
}

static int do_inspect(bool json_mode, const char *source_name)
{
    os_release_t os;
    parse_os_release(&os);

    struct utsname uts;
    memset(&uts, 0, sizeof(uts));
    uname(&uts);

    struct tam_hardware_report hw;
    bool have_hw = (tam_hardware_probe(&hw) == 0);

    char *cultivar = cultivar_label();
    char *cultivar_ver = cultivar_version();
    char *cultivar_nm = cultivar_name();
    char *cultivar_file_path = cultivar_path("version");
    char *cultivar_who = cultivar_user();

    /* "Arch Linux (rolling)"; "Omarchy (arch-like)" with an OS version row. */
    char os_detail[160] = "";
    if (os.id_like[0] != '\0' && strcasecmp(os.id, os.id_like) != 0) {
        snprintf(os_detail, sizeof(os_detail), "%s-like", os.id_like);
    }
    if (os.version_id[0] == '\0' && os.build_id[0] != '\0') {
        size_t used = strlen(os_detail);
        snprintf(os_detail + used, sizeof(os_detail) - used, "%s%s",
                 used > 0 ? ", " : "", os.build_id);
    }
    char os_display[320];
    if (os_detail[0] != '\0') {
        snprintf(os_display, sizeof(os_display), "%s (%s)", os.name, os_detail);
    } else {
        snprintf(os_display, sizeof(os_display), "%s", os.name);
    }

    const char *os_ver = "rolling";
    if (os.version_id[0] != '\0') {
        os_ver = os.version_id;
    } else if (os.build_id[0] != '\0') {
        os_ver = os.build_id;
    }

    char pkg_tools[256];
    get_package_tools(pkg_tools, sizeof(pkg_tools));

    char priv_tools[128];
    get_privilege_tools(priv_tools, sizeof(priv_tools));

    char root_fs[64];
    get_root_filesystem(root_fs, sizeof(root_fs));

    char gpu[128];
    get_graphics_device(gpu, sizeof(gpu));

    char supported[128];
    char target_base[64];
    get_profiles(&os, supported, sizeof(supported), target_base, sizeof(target_base));

    const char *container = detect_container();
    check_item_t checks[NUM_CHECKS];
    collect_checks(checks, NUM_CHECKS, &os, &uts, pkg_tools, priv_tools, root_fs, gpu,
                   have_hw ? &hw : NULL, container);

    if (json_mode) {
        printf("{\n");
        printf("  \"schema_version\": \"1.0.0\",\n");
        printf("  \"source\": ");
        print_json_str(source_name);
        printf(",\n");
        printf("  \"host\": {\n");
        printf("    \"operating_system\": ");
        print_json_str(os_display);
        printf(",\n");
        printf("    \"os_name\": ");
        print_json_str(os.name);
        printf(",\n");
        printf("    \"os_id\": ");
        print_json_str(os.id);
        printf(",\n");
        printf("    \"os_id_like\": ");
        print_json_str(os.id_like);
        printf(",\n");
        printf("    \"os_version\": ");
        print_json_str(os_ver);
        printf(",\n");
        printf("    \"kernel_release\": ");
        print_json_str(uts.release);
        printf(",\n");
        printf("    \"architecture\": ");
        print_json_str(uts.machine);
        printf(",\n");
        printf("    \"container\": ");
        print_json_string_or_null(container);
        printf(",\n");
        printf("    \"cultivar_version\": ");
        print_json_string_or_null(cultivar_ver != NULL ? cultivar_ver : "unavailable");
        printf(",\n    \"tamlinux_cultivar\": ");
        print_json_string_or_null(cultivar_nm);
        printf(",\n    \"tamlinux_version\": ");
        print_json_string_or_null(cultivar_ver);
        printf(",\n    \"tamlinux_version_path\": ");
        print_json_string_or_null(cultivar_file_path);
        printf("\n  },\n");

        if (have_hw) {
            printf("  \"hardware\": ");
            tam_hardware_format_json_inline(stdout, &hw);
            printf(",\n");
        }

        printf("  \"capabilities\": {\n");
        printf("    \"init_system\": ");
        print_json_str(get_init_system());
        printf(",\n");
        printf("    \"package_tools\": ");
        print_json_string_array(pkg_tools);
        printf(",\n");
        printf("    \"privilege_tools\": ");
        print_json_string_array(priv_tools);
        printf(",\n");
        printf("    \"root_filesystem\": ");
        print_json_str(root_fs);
        printf(",\n");
        printf("    \"graphics_device\": ");
        print_json_str(gpu);
        printf("\n");
        printf("  },\n");

        printf("  \"profiles\": {\n");
        printf("    \"supported\": ");
        print_json_string_array(supported);
        printf(",\n");
        printf("    \"target_base\": ");
        print_json_str(target_base);
        printf("\n");
        printf("  },\n");

        printf("  \"findings\": [\n");
        for (size_t i = 0; i < NUM_CHECKS; i++) {
            printf("    {\n");
            printf("      \"id\": ");
            print_json_str(checks[i].task_id);
            printf(",\n");
            printf("      \"severity\": ");
            print_json_str(severity_str(checks[i].severity));
            printf(",\n");
            printf("      \"summary\": ");
            print_json_str(checks[i].summary);
            printf(",\n");
            printf("      \"evidence\": {\n        %s\n      },\n", checks[i].evidence_json);
            printf("      \"help_link\": ");
            print_json_str(checks[i].help_ref);
            printf("\n");
            printf("    }%s\n", (i + 1 < NUM_CHECKS) ? "," : "");
        }
        printf("  ],\n");

        printf("  \"checks\": [\n");
        for (size_t i = 0; i < NUM_CHECKS; i++) {
            printf("    {\n");
            printf("      \"task_id\": ");
            print_json_str(checks[i].task_id);
            printf(",\n");
            printf("      \"name\": ");
            print_json_str(checks[i].name);
            printf(",\n");
            printf("      \"status\": ");
            print_json_str(checks[i].status);
            printf(",\n");
            printf("      \"pass\": %s,\n", checks[i].pass ? "true" : "false");
            printf("      \"fail\": %s,\n", checks[i].fail ? "true" : "false");
            printf("      \"evidence\": {\n        %s\n      },\n", checks[i].evidence_json);
            printf("      \"severity\": ");
            print_json_str(severity_str(checks[i].severity));
            printf(",\n");
            printf("      \"help_ref\": ");
            print_json_str(checks[i].help_ref);
            printf(",\n");
            printf("      \"source\": ");
            print_json_str(source_name);
            printf(",\n");
            printf("      \"schema_version\": \"1.0.0\"\n");
            printf("    }%s\n", (i + 1 < NUM_CHECKS) ? "," : "");
        }
        printf("  ]\n");
        printf("}\n");
    } else {
        printf("Host Information:\n");
        printf("  Operating system:  %s\n", os_display);
        if (os.version_id[0] != '\0') {
            printf("  OS version:        %s\n", os.version_id);
        }
        printf("  Kernel release:    %s\n", uts.release);
        printf("  Architecture:      %s\n", uts.machine);
        if (container != NULL) {
            printf("  Container:         %s\n", container);
        }
        if (cultivar != NULL) {
            printf("  Tamlinux cultivar: %s\n", cultivar);
        } else {
            printf("  Tamlinux cultivar: not deployed for %s (per-user install)\n",
                   cultivar_who != NULL ? cultivar_who : "this user");
        }
        printf("\n");

        if (have_hw) {
            printf("Hardware Information:\n");
            if (container != NULL) {
                printf("  Note:              running in a container (%s); host hardware probes do not apply\n",
                       container);
            } else {
                tam_hardware_format_human(stdout, &hw);
            }
            printf("\n");
        }

        printf("Installation Capabilities:\n");
        printf("  Init system:       %s\n", get_init_system());
        printf("  Package tools:     %s\n", pkg_tools);
        printf("  Privilege tool:    %s\n", priv_tools);
        printf("  Root filesystem:   %s\n", root_fs);
        printf("  Graphics device:   %s\n", gpu);
        printf("\n");

        printf("Installation Profiles:\n");
        printf("  Supported:         %s\n", supported);
        printf("  Target base:       %s\n", target_base);
        printf("\n");

        printf("Inspection Findings:\n");
        for (size_t i = 0; i < NUM_CHECKS; i++) {
            printf("  [%s] %s: %s\n", severity_str(checks[i].severity), checks[i].task_id, checks[i].summary);
            printf("    Evidence: %s\n", checks[i].evidence_text);
            printf("    Help:     %s\n", checks[i].help_ref);
        }
    }

    free(cultivar);
    free(cultivar_ver);
    free(cultivar_nm);
    free(cultivar_file_path);
    free(cultivar_who);
    return 0;
}

static void print_look_help(const char *cmd_name)
{
    printf(
        "%s - display information about the host machine\n\n"
        "Usage:\n"
        "  %s                       show host, hardware (CPU/ISA/DMI), capabilities, and findings\n"
        "  %s --pipe                print host report as plain text\n"
        "  %s --json                emit full host and hardware report as JSON\n"
        "  %s --check [ID]          run progression check and emit Check Contract JSON\n"
        "  %s --terse               emit compact check status lines (with --check)\n"
        "  %s --help                show this help and exit\n",
        cmd_name, cmd_name, cmd_name, cmd_name, cmd_name, cmd_name, cmd_name);
}

static int run_look_or_inspect(int n, char **args, const char *cmd_name)
{
    bool json_mode = false;
    bool terse_mode = false;
    const char *check_id = NULL;

    for (int i = 0; i < n; i++) {
        if (strcmp(args[i], "-h") == 0 || strcmp(args[i], "--help") == 0 || strcmp(args[i], "help") == 0) {
            print_look_help(cmd_name);
            return 0;
        } else if (strcmp(args[i], "--pipe") == 0 || strcmp(args[i], "-p") == 0) {
            continue;
        } else if (strcmp(args[i], "--json") == 0) {
            json_mode = true;
        } else if (strcmp(args[i], "--terse") == 0) {
            terse_mode = true;
        } else if (strcmp(args[i], "--check") == 0) {
            if (i + 1 < n && args[i + 1][0] != '-') {
                check_id = args[++i];
            } else {
                return do_check_list(json_mode, terse_mode, cmd_name);
            }
        } else if (strncmp(args[i], "--check=", 8) == 0) {
            check_id = args[i] + 8;
        } else if (args[i][0] == '-') {
            fprintf(stderr, "%s: unrecognized argument '%s'\n"
                            "Run '%s --help' for available options.\n", cmd_name, args[i], cmd_name);
            return TAM_EXIT_USAGE;
        } else {
            fprintf(stderr, "%s: too many arguments\n"
                            "Run '%s --help' for available options.\n", cmd_name, cmd_name);
            return TAM_EXIT_USAGE;
        }
    }

    if (check_id != NULL) {
        return do_run_single_check(check_id, terse_mode, cmd_name);
    }
    return do_inspect(json_mode, cmd_name);
}

int cmd_look(int n, char **args)
{
    return run_look_or_inspect(n, args, TAM_COMMAND_NAME " look");
}

int cmd_inspect(int n, char **args)
{
    return run_look_or_inspect(n, args, TAM_COMMAND_NAME " inspect");
}

static void print_check_help(void)
{
    fputs(
        "tam check - run progression and health checks\n\n"
        "Usage:\n"
        "  tam check                         list all available checks\n"
        "  tam check <task_id>               run specific check and emit Check Contract JSON\n"
        "  tam check --json                  emit all checks in Check Contract format as JSON\n"
        "  tam check --terse                 emit compact check status lines\n"
        "  tam check --help                  show this help and exit\n",
        stdout);
}

int cmd_check(int n, char **args)
{
    bool json_mode = false;
    bool terse_mode = false;
    const char *check_id = NULL;

    for (int i = 0; i < n; i++) {
        if (strcmp(args[i], "--help") == 0 || strcmp(args[i], "-h") == 0 || strcmp(args[i], "help") == 0) {
            print_check_help();
            return 0;
        } else if (strcmp(args[i], "--json") == 0) {
            json_mode = true;
        } else if (strcmp(args[i], "--terse") == 0) {
            terse_mode = true;
        } else if (strcmp(args[i], "--pipe") == 0 || strcmp(args[i], "-p") == 0) {
            continue;
        } else if (args[i][0] == '-') {
            fprintf(stderr, TAM_COMMAND_NAME " check: unrecognized argument '%s'\n"
                            "Run '" TAM_COMMAND_NAME " check --help' for available options.\n", args[i]);
            return TAM_EXIT_USAGE;
        } else {
            if (check_id != NULL) {
                fprintf(stderr, TAM_COMMAND_NAME " check: too many arguments\n"
                                "Run '" TAM_COMMAND_NAME " check --help' for available options.\n");
                return TAM_EXIT_USAGE;
            }
            check_id = args[i];
        }
    }

    if (check_id != NULL) {
        return do_run_single_check(check_id, terse_mode, "tam check");
    }
    return do_check_list(json_mode, terse_mode, "tam check");
}

static void print_install_help(void)
{
    fputs(
        "tam install - Tamlinux scion installation framework (alias for tam grow)\n\n"
        "Usage:\n"
        "  tam install check [--repos DIR] [--root DIR]   run preflight checks\n"
        "  tam install deps [--apply] [--root DIR]        list or install missing rootstock packages\n"
        "  tam install build [--repos DIR] [--work DIR]   build and stage cultivar from tamlinux pins\n"
        "  tam install apply [--repos DIR] [--root DIR]   apply verified scion stage\n"
        "  tam install verify [--root DIR]                verify installed scion\n"
        "  tam install status [--root DIR]                show active scion status\n"
        "  tam install --help                             show this help and exit\n",
        stdout);
}

int cmd_install(int n, char **args)
{
    if (n == 0) {
        print_install_help();
        return 0;
    }

    const char *sub = args[0];
    if (strcmp(sub, "-h") == 0 || strcmp(sub, "--help") == 0 || strcmp(sub, "help") == 0) {
        if (n > 1) {
            fprintf(stderr, TAM_COMMAND_NAME " install: too many arguments\n"
                            "Run '" TAM_COMMAND_NAME " install --help' for available options.\n");
            return TAM_EXIT_USAGE;
        }
        print_install_help();
        return 0;
    }

    if (strcmp(sub, "plan") == 0) {
        args[0] = (char *)"check";
        return tam_cmd_grow(n, args);
    }

    if (strcmp(sub, "check") == 0 || strcmp(sub, "preflight") == 0 ||
        strcmp(sub, "deps") == 0 || strcmp(sub, "build") == 0 ||
        strcmp(sub, "delivery") == 0 || strcmp(sub, "apply") == 0 ||
        strcmp(sub, "install") == 0 || strcmp(sub, "verify") == 0 ||
        strcmp(sub, "rollback") == 0 || strcmp(sub, "status") == 0) {
        return tam_cmd_grow(n, args);
    }

    fprintf(stderr, TAM_COMMAND_NAME " install: unrecognized argument '%s'\n"
                    "Run '" TAM_COMMAND_NAME " install --help' for available options.\n", sub);
    return TAM_EXIT_USAGE;
}
