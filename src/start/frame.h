#ifndef START_FRAME_H
#define START_FRAME_H
#include "menu.h"

typedef struct {
    const start_activity_t *item;
    const char *label, *detail;
    bool missing;
} go_choice;

typedef struct {
    go_choice choices[START_MAX_ACTIVITIES + 1];
    int count, focus, top;
    const char *group;
    char query[96];
    bool guidance;
    char status[160];
} go_view;

void go_filter(go_view *view, const start_menu_t *menu, const bool available[]);
void go_draw(go_view *view, char **lines, int width, int height);
#endif
