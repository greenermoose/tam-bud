#include "documentation.h"
#include "start.h"
#include "start/frame.h"
#include "start/input.h"
#include "start/menu.h"
#include "start/run.h"
#include "start/screen.h"
#include "start/util.h"
#include "version.h"

#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

static void start_usage(FILE *out)
{
    fputs("Usage: tam go [--list|--check]\n"
          "Usage: tam start [--list] [--check] [--version|-V] [--help|-h]\n"
          "tam go opens the same searchable menu.\n"
          "Type to find a task. Enter opens it. Esc goes back or quits.\n"
          "Opening the menu never starts graphics.\n",
          out);
}

static bool available(const start_activity_t *a);
static int start_cmd_list(const start_menu_t *menu)
{
    size_t i;

    printf("%-8s %-16s %-25s %-10s %s\n", "Letter", "ID", "Command", "Installed", "Description");
    fputs("────────────────────────────────────────────────────────────────────────────────────────"
          "──\n",
          stdout);
    for (i = 0; i < menu->count; i++) {
        const start_activity_t *a = &menu->items[i];
        char cmd[256];
        size_t o = 0;
        int j;

        cmd[0] = '\0';
        for (j = 0; j < a->argc; j++) {
            size_t n = strlen(a->argv[j]);
            if (o && o + 1 < sizeof(cmd))
                cmd[o++] = ' ';
            if (o + n < sizeof(cmd)) {
                memcpy(cmd + o, a->argv[j], n);
                o += n;
                cmd[o] = '\0';
            }
        }
        printf("%-8c %-16s %-25s %-10s %s\n", a->letter, a->id, cmd, available(a) ? "yes" : "no",
               a->description);
    }
    return 0;
}

static int start_cmd_check(const start_menu_t *menu)
{
    size_t i;
    size_t installed = 0;

    for (i = 0; i < menu->count; i++) {
        const start_activity_t *a = &menu->items[i];
        int ok = available(a);

        if (ok)
            installed++;
        printf(" %s [%c] %s (%s)\n",
               ok ? (start_use_color() ? "\033[32m✓\033[0m" : "✓")
                  : (start_use_color() ? "\033[2m✗\033[0m" : "✗"),
               a->letter, a->label, a->check);
    }
    printf("\n%zu/%zu activities installed on this system.\n", installed, menu->count);
    printf("v%s\n", start_version());
    return 0;
}

static void free_frame(char **lines, size_t height)
{
    size_t i;

    for (i = 0; i < height; i++)
        free(lines[i]);
}

static volatile sig_atomic_t stop_go, resized;
static void go_signal(int sig)
{
    if (sig == SIGWINCH)
        resized = 1;
    else
        stop_go = sig;
}

static bool available(const start_activity_t *a)
{
    if (!strcmp(a->id, "tam-info") && !tam_documentation_available("info"))
        return false;
    if (!strcmp(a->id, "tam-tldr") && !tam_documentation_available("tldr"))
        return false;
    return !strcmp(a->check, "tam") || start_command_on_path(a->check);
}

static void refresh(start_menu_t *menu, bool ready[])
{
    for (size_t i = 0; i < menu->count; i++)
        ready[i] = available(&menu->items[i]);
}

static int start_interactive_loop(start_menu_t *menu)
{
    if (!isatty(0) || !isatty(1) || (getenv("TERM") && !strcmp(getenv("TERM"), "dumb")))
        return start_cmd_list(menu);
    struct termios old;
    if (tcgetattr(0, &old))
        return 1;
    struct termios raw = old;
    raw.c_lflag &= ~(ICANON | ECHO | IEXTEN | ISIG);
    raw.c_iflag &= ~IXON;
    raw.c_cc[VMIN] = 1;
    raw.c_cc[VTIME] = 0;
    const int signals[] = {SIGWINCH, SIGINT, SIGTERM, SIGHUP, SIGQUIT};
    struct sigaction action = {.sa_handler = go_signal}, saved[5];
    sigemptyset(&action.sa_mask);
    for (int i = 0; i < 5; i++)
        sigaction(signals[i], &action, &saved[i]);
    start_screen_t screen;
    start_screen_init(&screen, NULL, NULL, NULL);
    go_view v = {0};
    bool ready[START_MAX_ACTIVITIES];
    refresh(menu, ready);
    int parent = 0, result = 0;
    while (!stop_go) {
        if (!screen.entered) {
            if (tcsetattr(0, TCSADRAIN, &raw)) {
                result = 1;
                break;
            }
            start_screen_enter(&screen);
        }
        resized = 0;
        int w, h;
        start_terminal_size(&w, &h);
        if (w < 20 || h < 6) {
            result = 1;
            break;
        }
        go_filter(&v, menu, ready);
        char **lines = calloc((size_t)h, sizeof *lines);
        if (!lines) {
            result = 1;
            break;
        }
        go_draw(&v, lines, w, h);
        int rc = start_screen_update(&screen, lines, (size_t)h, w);
        free_frame(lines, (size_t)h);
        free(lines);
        if (rc < 0) {
            result = 1;
            break;
        }
        char key[32];
        if (stop_go || resized)
            continue;
        if (start_read_key(0, key, sizeof key)) {
            if (resized)
                continue;
            break;
        }
        v.status[0] = 0;
        size_t len = strlen(v.query);
        if (key[0] == 17 || key[0] == 3 || key[0] == 28)
            break;
        if (key[0] == 7) {
            v.guidance = !v.guidance;
            continue;
        }
        if (v.guidance) {
            v.guidance = false;
            continue;
        }
        if (!strcmp(key, START_KEY_ESC) || !strcmp(key, START_KEY_LEFT)) {
            if (len) {
                v.query[0] = 0;
                v.focus = 0;
            } else if (v.group) {
                v.group = NULL;
                v.focus = parent;
            } else
                break;
        } else if (!strcmp(key, START_KEY_UP))
            v.focus--;
        else if (!strcmp(key, START_KEY_DOWN))
            v.focus++;
        else if (!strcmp(key, START_KEY_HOME))
            v.focus = 0;
        else if (!strcmp(key, START_KEY_END))
            v.focus = v.count - 1;
        else if (!strcmp(key, START_KEY_PGUP))
            v.focus -= h - 4;
        else if (!strcmp(key, START_KEY_PGDN))
            v.focus += h - 4;
        else if (!strcmp(key, START_KEY_BACKSPACE)) {
            if (len)
                v.query[len - 1] = 0;
            v.focus = 0;
        } else if (!strcmp(key, START_KEY_ENTER) || !strcmp(key, START_KEY_RIGHT)) {
            if (!v.count)
                continue;
            go_choice c = v.choices[v.focus];
            if (!c.item) {
                parent = v.focus;
                v.focus = 0;
                v.group = c.label;
                continue;
            }
            if (c.missing)
                continue;
            start_screen_leave(&screen);
            if (tcsetattr(0, TCSADRAIN, &old)) {
                result = 1;
                break;
            }
            rc = start_run_activity(c.item);
            if (rc)
                snprintf(v.status, sizeof v.status, "%s exited (%d). Try Guide.", c.label, rc);
            refresh(menu, ready);
        } else if (key[0] >= 32 && key[0] <= 126 && !key[1] && len + 1 < sizeof v.query) {
            v.query[len] = key[0];
            v.query[len + 1] = 0;
            v.focus = 0;
        }
    }
    start_screen_leave(&screen);
    tcsetattr(0, TCSADRAIN, &old);
    for (int i = 0; i < 5; i++)
        sigaction(signals[i], &saved[i], NULL);
    if (result)
        fputs("Cannot display Go. Try tam go --list.\n", stderr);
    return stop_go ? 128 + stop_go : result;
}

static int start_load_menu(start_menu_t *menu)
{
    static const unsigned char catalog[] = {
#include "go_catalog.h"
        0};
    char *path = start_find_data_file("menu.json");
    int rc = path ? start_menu_load_file(menu, path)
                  : start_menu_load_string(menu, (const char *)catalog);
    free(path);
    if (rc) {
        fputs("tam go: invalid menu catalog\n", stderr);
        return -1;
    }
    for (size_t i = 0; i < menu->count; i++) {
        start_activity_t *a = &menu->items[i];
        if (strcmp(a->id, "desktop"))
            continue;
        if (getenv("SSH_CONNECTION") || getenv("SSH_TTY")) {
            start_activity_clear(a);
            memmove(a, a + 1, (menu->count - i - 1) * sizeof *a);
            menu->count--;
        } else if (getenv("WAYLAND_DISPLAY") || getenv("DISPLAY")) {
            free(a->check);
            free(a->description);
            for (int j = 0; j < a->argc; j++)
                free(a->argv[j]);
            a->check = strdup("tam-menu");
            a->description = strdup("Open graphical Go");
            a->argv[0] = strdup("tam-menu");
            a->argv[1] = strdup("toggle");
            a->argc = 2;
        }
        break;
    }
    return 0;
}

int tam_cmd_start(int argc, char **argv)
{
    start_menu_t menu;
    int i;
    int do_list = 0;
    int do_check = 0;

    for (i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            start_usage(stdout);
            return 0;
        }
        if (strcmp(argv[i], "--version") == 0 || strcmp(argv[i], "-V") == 0) {
            printf("tam start %s\n", start_version());
            return 0;
        }
        if (strcmp(argv[i], "--list") == 0) {
            do_list = 1;
            continue;
        }
        if (strcmp(argv[i], "--check") == 0) {
            do_check = 1;
            continue;
        }
        fprintf(stderr, "tam start: unknown option %s\n", argv[i]);
        start_usage(stderr);
        return 1;
    }

    memset(&menu, 0, sizeof(menu));
    if (start_load_menu(&menu) != 0)
        return 1;

    if (do_list) {
        int rc = start_cmd_list(&menu);
        start_menu_free(&menu);
        return rc;
    }
    if (do_check) {
        int rc = start_cmd_check(&menu);
        start_menu_free(&menu);
        return rc;
    }

    {
        int rc = start_interactive_loop(&menu);
        start_menu_free(&menu);
        return rc;
    }
}
