#include "frame.h"
#include <stdio.h>
#include <string.h>

#define MISSING "Unavailable"

static bool matches(const start_activity_t *a, const char *q)
{
    char command[512] = "";
    for (int i = 0; i < a->argc; i++) {
        size_t n = strlen(command);
        snprintf(command + n, sizeof command - n, "%s%s", i ? " " : "", a->argv[i]);
    }
    return strcasestr(command, q) || strcasestr(a->label, q) || strcasestr(a->description, q) || strcasestr(a->category, q) ||
           strcasestr(a->check, q) || (a->keywords && strcasestr(a->keywords, q));
}

/* The root shows quick actions and one row per other visible category.
 * A query always searches the whole catalog, including missing programs. */
void go_filter(go_view *v, const start_menu_t *menu, const bool available[])
{
    v->count = 0;
    bool missing = false;
    for (size_t i = 0; i < menu->count; i++) {
        const start_activity_t *a = &menu->items[i];
        missing |= !available[i];
        if (*v->query) {
            if (!matches(a, v->query))
                continue;
        } else if (v->group && !strcmp(v->group, MISSING)) {
            if (available[i])
                continue;
        } else if (!available[i])
            continue;
        else if (v->group) {
            if (strcmp(v->group, a->category))
                continue;
        } else if (strcmp(a->category, "Quick Launch")) {
            int j = 0;
            while (j < v->count && strcmp(v->choices[j].label, a->category))
                j++;
            if (j == v->count)
                v->choices[v->count++] = (go_choice){NULL, a->category, "Open group >", false};
            continue;
        }
        v->choices[v->count++] = (go_choice){a, a->label, a->description, !available[i]};
    }
    if (!v->group && !*v->query && missing)
        v->choices[v->count++] = (go_choice){NULL, MISSING, "See what is missing", false};
    if (v->focus >= v->count)
        v->focus = v->count - 1;
    if (v->focus < 0)
        v->focus = 0;
}

static void row(char **p, const char *s, int width, bool selected)
{
    char plain[1024], styled[1100];
    start_clip_pad(plain, sizeof plain, s, width);
    snprintf(styled, sizeof styled, "%s%s%s", selected ? start_attention_on() : "", plain,
             selected ? start_attention_off() : "");
    *p = strdup(styled);
}

void go_draw(go_view *v, char **lines, int w, int h)
{
    char buf[1024];
    int cap = h - 4;
    snprintf(buf, sizeof buf, "Tamlinux Go / %s",
             v->guidance ? "Guidance"
             : *v->query ? "Results"
             : v->group  ? v->group
                         : "Quick Launch");
    row(lines, buf, w, false);
    snprintf(buf, sizeof buf, "Find: %s_", strlen(v->query) > (size_t)(w - 7) ? v->query + strlen(v->query) - (w - 7) : v->query);
    row(lines + 1, buf, w, false);
    if (v->guidance) {
        const char *tips[] = {
            "Type a task, e.g. write or files.",     "Up/Down move. Enter or Right opens.",
            "Left goes back. Backspace edits.",      "Esc clears, goes back, then exits.",
            "Home/End or Page Up/Down move faster.", "Ctrl+Q quits from anywhere."};
        for (int i = 0; i < cap && i < 6; i++)
            row(lines + 2 + i, tips[i], w, false);
        row(lines + h - 1, "Esc close help   Ctrl+Q quit", w, false);
        return;
    }
    if (v->focus < v->top)
        v->top = v->focus;
    if (v->focus >= v->top + cap)
        v->top = v->focus - cap + 1;
    if (v->top > v->count - cap)
        v->top = v->count > cap ? v->count - cap : 0;
    for (int i = v->top; i < v->count && i < v->top + cap; i++) {
        go_choice c = v->choices[i];
        snprintf(buf, sizeof buf, "%c %-19s %s", i == v->focus ? '>' : ' ', c.label,
                 c.missing ? "Unavailable"
                 : !c.item ? c.detail
                 : w >= 54 ? c.detail
                           : "");
        row(lines + 2 + i - v->top, buf, w, i == v->focus);
    }
    go_choice c = v->count ? v->choices[v->focus] : (go_choice){0};
    if (!v->count)
        snprintf(buf, sizeof buf, "No matches. Esc to go back.");
    else if (*v->status)
        snprintf(buf, sizeof buf, "%s", v->status);
    else if (!c.item)
        snprintf(buf, sizeof buf, "%s", c.detail);
    else {
        snprintf(buf, sizeof buf, "%s", c.missing ? "Unavailable. Try Guide | " : "Run: ");
        for (int i = 0; i < c.item->argc; i++) {
            size_t n = strlen(buf);
            snprintf(buf + n, sizeof buf - n, "%s%s", i ? " " : "", c.item->argv[i]);
        }
    }
    row(lines + h - 2, buf, w, false);
    row(lines + h - 1,
        w >= 58   ? "Up/Down move   Enter open   Ctrl+G help   Esc back/quit"
        : w >= 36 ? "Enter open  Ctrl+G help  Esc back/quit"
                  : "Enter open  Esc quit",
        w, false);
}
