#include "run.h"

#include "util.h"

#include <tam.h>

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static int run_argv(char *const argv[])
{
    /* start ignores Ctrl+C and Ctrl+\ while the activity runs, so they
     * reach only the activity. */
    int code = 1;
    if (tam_run_foreground((const char *const *)argv, &code) < 0) {
        if (errno == ENOENT)
            return 127;
        perror("start: run");
        return 1;
    }
    return code;
}

int start_run_activity(const start_activity_t *item)
{
    char *argv[START_MAX_ARGV + 1] = {0};
    for (int i = 0; i < item->argc; i++)
        argv[i] = item->argv[i];
    if (!strcmp(argv[0], "tam")) {
        argv[0] = "/proc/self/exe";
        setenv("TAM_GO_ACTIVE", "1", 1);
    }
    int rc = run_argv(argv);
    if (!strcmp(item->argv[0], "tam")) unsetenv("TAM_GO_ACTIVE");
    if (rc || !strcmp(item->id, "look") || !strcmp(item->id, "tam-boot") || !strcmp(item->id, "health")) {
        fputs("\nPress Enter to return to Go.", stdout);
        fflush(stdout);
        int ch;
        do
            ch = getchar();
        while (ch != EOF && ch != '\n');
    }
    return rc;
}
