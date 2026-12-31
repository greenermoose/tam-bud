#define _POSIX_C_SOURCE 200809L
#include "run_cmd.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int tam_cmd_run(int argc, char **argv)
{
    if (argc < 1 || strcmp(argv[0], "--help") == 0 || strcmp(argv[0], "-h") == 0) {
        puts("Usage: tam run COMMAND [ARGS...]\n"
             "Launch an installed Tamlinux cultivar command.");
        return argc < 1 ? 2 : 0;
    }
    const char *cmd = argv[0];
    if (!cmd[0] || strchr(cmd, '/') != NULL) {
        fprintf(stderr, "tam run: command name must not contain '/': %s\n", cmd);
        return 2;
    }

    const char *env_bin = getenv("TAM_CULTIVAR_BIN");
    const char *dirs[4];
    int ndirs = 0;
    if (env_bin && env_bin[0]) dirs[ndirs++] = env_bin;
    /* A copy in ~/.local/bin comes before the packaged one, except for root. */
    const char *home = getenv("HOME");
    char personal[PATH_MAX];
    int len = home && home[0] == '/' && geteuid() != 0
        ? snprintf(personal, sizeof(personal), "%s/.local/bin", home) : -1;
    if (len > 0 && (size_t)len < sizeof(personal)) dirs[ndirs++] = personal;
    dirs[ndirs++] = "/usr/bin/tamlinux";
    dirs[ndirs++] = "/usr/lib/tamlinux/current/bin";

    char target[PATH_MAX];
    int found = 0;
    for (int i = 0; i < ndirs; i++) {
        int w = snprintf(target, sizeof(target), "%s/%s", dirs[i], cmd);
        if (w > 0 && (size_t)w < sizeof(target) && access(target, X_OK) == 0) {
            found = 1;
            break;
        }
    }
    if (!found) {
        fprintf(stderr, "tam run: '%s' is not installed in the active Tamlinux cultivar\n", cmd);
        return 127;
    }

    char **exec_argv = calloc((size_t)argc + 1, sizeof(*exec_argv));
    if (!exec_argv) {
        fprintf(stderr, "tam run: out of memory\n");
        return 1;
    }
    exec_argv[0] = target;
    for (int i = 1; i < argc; i++) exec_argv[i] = argv[i];
    exec_argv[argc] = NULL;
    execv(target, exec_argv);
    fprintf(stderr, "tam run: cannot execute %s: %s\n", target, strerror(errno));
    free(exec_argv);
    return 126;
}
