#include "../src/start/frame.h"
#include "../src/start/menu.h"
#include "../src/start/screen.h"
#include "../src/start/util.h"

#include <tam.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int failures;

static void expect_true(const char *name, int cond)
{
	if (!cond) {
		fprintf(stderr, "FAIL: %s\n", name);
		failures++;
	} else {
		printf("  ok %s\n", name);
	}
}

static void expect_streq(const char *name, const char *got, const char *want)
{
	if (!got || !want || strcmp(got, want) != 0) {
		fprintf(stderr, "FAIL: %s (got '%s' want '%s')\n", name,
			got ? got : "(null)", want ? want : "(null)");
		failures++;
	} else {
		printf("  ok %s\n", name);
	}
}

static void expect_eq(const char *name, int got, int want)
{
	if (got != want) {
		fprintf(stderr, "FAIL: %s (got %d want %d)\n", name, got, want);
		failures++;
	} else {
		printf("  ok %s\n", name);
	}
}

typedef struct {
	char *blob;
	size_t len;
	size_t cap;
	int flushes;
} capture_t;

static void cap_write(const char *s, void *user)
{
	capture_t *c = user;
	size_t n = strlen(s);

	if (!c->blob || c->len + n + 1 > c->cap) {
		size_t nc = c->cap ? c->cap * 2 : 256;
		char *nb;

		while (nc < c->len + n + 1)
			nc *= 2;
		nb = realloc(c->blob, nc);
		if (!nb)
			return;
		c->blob = nb;
		c->cap = nc;
	}
	memcpy(c->blob + c->len, s, n);
	c->len += n;
	c->blob[c->len] = '\0';
}

static void cap_flush(void *user)
{
	capture_t *c = user;
	c->flushes++;
}

static const char *sample_menu =
	"["
	"{\"id\":\"desktop\",\"category\":\"Graphical Desktop\","
	"\"label\":\"Start graphical desktop shell\",\"check\":\"tam-desktop\","
	"\"argv\":[\"tam-desktop\"],"
	"\"description\":\"Leave the text shell and start the Tamlinux tam-pane desktop\"},"
	"{\"id\":\"hi\",\"category\":\"Orientation & Learning\","
	"\"label\":\"Welcome to Tamlinux\",\"check\":\"tam\","
	"\"argv\":[\"tam\",\"hi\"],"
	"\"description\":\"First-boot orientation and system introduction (invokes tam hi)\"},"
	"{\"id\":\"tam\",\"category\":\"Orientation & Learning\","
	"\"label\":\"Offline Knowledge Guide\",\"check\":\"tam\","
	"\"argv\":[\"tam\"],"
	"\"description\":\"Interactive terminal documentation and learning journeys\"}"
	"]";

static void test_menu_parse(void)
{
	start_menu_t menu;

	expect_eq("load sample", start_menu_load_string(&menu, sample_menu), 0);
	expect_eq("count", (int)menu.count, 3);
	expect_streq("a id", menu.items[0].id, "desktop");
	expect_eq("a letter", menu.items[0].letter, 'a');
	expect_streq("b id", menu.items[1].id, "hi");
	expect_eq("b letter", menu.items[1].letter, 'b');
	expect_eq("desktop argc", menu.items[0].argc, 1);
	expect_eq("hi argc", menu.items[1].argc, 2);
	expect_streq("hi argv1", menu.items[1].argv[1], "hi");
	start_menu_free(&menu);
}

static void test_screen_diff(void)
{
	capture_t cap = {0};
	start_screen_t sc;
	char *f1[] = {"alpha", "bravo", "charlie"};
	char *f2[] = {"alpha", "BRAVO", "charlie"};
	int changed;

	start_screen_init(&sc, cap_write, cap_flush, &cap);
	start_screen_update(&sc, f1, 3, 10);
	expect_true("first paint cup", strstr(cap.blob, "\033[1;1H") != NULL);
	expect_true("no clear on update", strstr(cap.blob, "\033[2J") == NULL);
	expect_true("flushed", cap.flushes > 0);
	expect_true("short row still gets EL", strstr(cap.blob, "\033[K") != NULL);

	free(cap.blob);
	memset(&cap, 0, sizeof(cap));
	changed = start_screen_update(&sc, f2, 3, 10);
	expect_eq("one row changed", changed, 1);
	expect_true("middle cup", strstr(cap.blob, "\033[2;1H") != NULL);
	expect_true("no first cup", strstr(cap.blob, "\033[1;1H") == NULL);
	expect_true("no third cup", strstr(cap.blob, "\033[3;1H") == NULL);

	/* Full-width row must not be followed by EL (would erase last digit). */
	{
		char full10[] = "0123456789";
		char *f_full[] = {full10};
		char *at;

		free(cap.blob);
		memset(&cap, 0, sizeof(cap));
		start_screen_clear(&sc);
		start_screen_init(&sc, cap_write, cap_flush, &cap);
		start_screen_update(&sc, f_full, 1, 10);
		at = strstr(cap.blob, full10);
		expect_true("full row painted", at != NULL);
		expect_true("no EL after full-width row",
			    at && strncmp(at + 10, "\033[K", 3) != 0);
	}

	free(cap.blob);
	memset(&cap, 0, sizeof(cap));
	start_screen_enter(&sc);
	expect_true("alt screen", strstr(cap.blob, "\033[?1049h") != NULL);
	expect_true("disable wrap", strstr(cap.blob, "\033[?7l") != NULL);
	expect_true("clear on enter", strstr(cap.blob, "\033[2J") != NULL);
	free(cap.blob);
	cap.blob = NULL;
	cap.len = 0;
	{
		char *only[] = {"only"};
		start_screen_update(&sc, only, 1, 4);
		expect_true("no clear on later update", strstr(cap.blob ? cap.blob : "", "\033[2J") == NULL);
	}
	free(cap.blob);
	cap.blob = NULL;
	cap.len = 0;
	start_screen_leave(&sc);
	expect_true("restore wrap", strstr(cap.blob, "\033[?7h") != NULL);
	expect_true("leave alt", strstr(cap.blob, "\033[?1049l") != NULL);
	free(cap.blob);
	start_screen_clear(&sc);
}

static void test_packaged_menu_file(void)
{
	start_menu_t menu;
	const char *path = "data/start/menu.json";

	if (start_menu_load_file(&menu, path) != 0) {
		fprintf(stderr, "FAIL: load data/start/menu.json (run from tam-bud)\n");
		failures++;
		return;
	}
	bool ready[START_MAX_ACTIVITIES] = {true,true,true,true,true};
	go_view v = {0};
	go_filter(&v,&menu,ready);
	expect_streq("first activity",v.choices[0].item->id,"files");
	strcpy(v.query,"WRITE");
	go_filter(&v,&menu,ready);
	expect_streq("write keyword",v.choices[0].item->check,"tam-edit");
	ready[1]=false;
	go_filter(&v,&menu,ready);
	expect_true("missing editor",v.choices[0].missing);
	char *lines[12]={0};
	go_draw(&v,lines,40,12);
	expect_true("compact exit",strstr(lines[11],"Esc")!=NULL);
	for(int i=0;i<12;i++) free(lines[i]);
	strcpy(v.query,"no results here");
	go_filter(&v,&menu,ready);
	expect_eq("no matches",v.count,0);
	start_menu_free(&menu);
}

int main(void)
{
	printf("test_start\n");
	test_menu_parse();
	test_screen_diff();
	test_packaged_menu_file();
	if (failures) {
		fprintf(stderr, "%d failure(s)\n", failures);
		return 1;
	}
	printf("all passed\n");
	return 0;
}
