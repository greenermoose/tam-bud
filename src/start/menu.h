#ifndef START_MENU_H
#define START_MENU_H

#include "util.h"

#include <stddef.h>
#include <stdbool.h>

typedef struct {
	char *id;
	char *category;
	char *label;
	char *check;
	char *description;
	char *keywords;
	char *argv[START_MAX_ARGV];
	int argc;
	char letter;
} start_activity_t;

typedef struct {
	start_activity_t *items;
	size_t count;
} start_menu_t;

int start_menu_load_file(start_menu_t *menu, const char *path);
int start_menu_load_string(start_menu_t *menu, const char *json);
void start_activity_clear(start_activity_t *a);
void start_menu_free(start_menu_t *menu);
#endif /* START_MENU_H */
