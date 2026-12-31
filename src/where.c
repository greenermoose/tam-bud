#include <tam.h>

#include "where.h"

#include <ctype.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool manifest_has_path(const char *manifest_path, const char *rel)
{
    size_t len = 0;
    char *text = tam_fs_read(manifest_path, 0, &len);
    if (!text) return false;
    size_t rlen = strlen(rel);
    char *needle = malloc(rlen + 4);
    bool found = false;
    if (needle) {
        needle[0] = '"';
        memcpy(needle + 1, rel, rlen);
        needle[rlen + 1] = '"';
        needle[rlen + 2] = '\0';
        const char *p = text;
        while ((p = strstr(p, needle)) != NULL) {
            const char *after = p + rlen + 2;
            while (*after == ' ' || *after == '\t') after++;
            if (*after == ':') {
                found = true;
                break;
            }
            p += rlen + 2;
        }
        free(needle);
    }
    free(text);
    return found;
}

static bool extract_json_current(const char *active_path, char *out, size_t max_len)
{
    size_t len = 0;
    char *text = tam_fs_read(active_path, 0, &len);
    if (!text) return false;
    const char *p = strstr(text, "\"current\"");
    bool ok = false;
    if (p) {
        p += 9;
        while (*p == ' ' || *p == '\t' || *p == ':') p++;
        if (*p == '"') {
            p++;
            size_t i = 0;
            while (*p && *p != '"' && i + 1 < max_len) {
                if (!isxdigit((unsigned char)*p)) break;
                out[i++] = *p++;
            }
            if (*p == '"' && i >= 12) {
                out[i] = '\0';
                ok = true;
            }
        }
    }
    free(text);
    return ok;
}

static bool path_owned_by_cultivar(const char *path)
{
    static const char *const prefixes[] = {
        "/usr/lib/tamlinux/versions/",
        "/usr/lib/tamlinux/current/",
        "/usr/bin/tamlinux/",
        "/usr/share/doc/tamlinux/",
        NULL
    };
    char resolved[PATH_MAX];
    const char *candidates[2] = { path, NULL };
    bool have_resolved = realpath(path, resolved) != NULL;
    if (have_resolved) candidates[1] = resolved;

    const char *state = getenv("TAM_STATE_DIR");
    if (!state || !state[0]) state = "/var/lib/tamlinux";

    char active_path[PATH_MAX], digest[128], manifest_path[PATH_MAX + 256];
    const char *manifest = NULL;

    snprintf(active_path, sizeof active_path, "%s/active.json", state);
    if (extract_json_current(active_path, digest, sizeof digest)) {
        snprintf(manifest_path, sizeof manifest_path, "%s/manifests/%s.json", state, digest);
        manifest = manifest_path;
    }

    for (int i = 0; i < 2; i++) {
        const char *c = candidates[i];
        if (!c || c[0] != '/') continue;
        const char *rel = c;
        while (*rel == '/') rel++;
        if (!*rel) continue;
        if (manifest && manifest_has_path(manifest, rel))
            return true;
    }

    if (have_resolved) {
        for (int j = 0; prefixes[j]; j++) {
            if (strncmp(resolved, prefixes[j], strlen(prefixes[j])) == 0)
                return true;
        }
    }
    return false;
}

int cmd_where(int argc, char **argv)
{
    if (argc == 1 && (strcmp(argv[0], "--help") == 0 || strcmp(argv[0], "-h") == 0)) {
        puts("Usage: tam where PATH\nShow Tamlinux cultivar ownership, otherwise ask the native package manager.");
        return 0;
    }
    if (argc != 1 || !argv[0][0]) {
        fputs("Usage: tam where PATH\n", stderr);
        return 2;
    }
    if (path_owned_by_cultivar(argv[0])) {
        char ver[128];
        if (tam_cultivar_read_version(NULL, ver, sizeof ver) != 0)
            snprintf(ver, sizeof ver, "installed");
        printf("%s is owned by tamlinux %s\n", argv[0], ver);
        return 0;
    }
    const char *arch[] = {"pacman", "-Qo", "--", argv[0], NULL};
    tam_exec_result_t result = tam_exec(arch, 10000);
    if (result.exit_code == 127) {
        tam_exec_result_free(&result);
        const char *native[] = {"xbps-query", "-o", argv[0], NULL};
        result = tam_exec(native, 10000);
    }
    if (result.stdout_buf) fputs(result.stdout_buf, stdout);
    if (result.stderr_buf) fputs(result.stderr_buf, stderr);
    int status = result.exit_code == 0 ? 0 : 1;
    if (result.exit_code == 127) fputs("tam where: no supported native package manager found\n", stderr);
    tam_exec_result_free(&result);
    return status;
}
