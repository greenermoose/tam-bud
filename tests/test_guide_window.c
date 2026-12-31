/* Exercise the native Guide's event path without needing a desktop session. */
#include "../src/guide_window.c"

#include <assert.h>
#include <unistd.h>

void atom__test_key(atom_widget *root, uint32_t code, bool pressed);

static void key(struct guide *g, uint32_t code)
{
    atom__test_key(g->win, code, true);
    atom__test_key(g->win, code, false);
    atom_win_render(g->win);
}

int main(void)
{
    char dir[] = "/tmp/tam-guide-test.XXXXXX";
    assert(mkdtemp(dir));
    assert(setenv("XDG_STATE_HOME", dir, 1) == 0);
    unsetenv("WAYLAND_DISPLAY");
    unsetenv("WAYLAND_SOCKET");
    unsetenv("DISPLAY");
    assert(atom_init() == 0);
    tam_loader_ctx_t ctx = {.root = "tests/fixtures/guide"};
    struct guide g = {.win = atom_win_offscreen(1100, 760, 120)};
    assert(g.win);
    tam_document_t *doc = tam_address_load(&ctx, "welcome.html", 72);
    assert(doc);
    guide_setup(&g, doc, "welcome.html", &ctx);
    assert(show_page(&g));
    atom_win_render(g.win);
    assert(atom_focused(g.reader));
    assert(strstr(g.article.data, "Fixture Welcome"));
    assert(!g.narrow && atom_visible_get(g.rail));

    key(&g, ATOM_KEY_TAB);
    assert(g.link == 0);
    assert(!strcmp(g.article.links.items[g.link].url, "index.html"));
    key(&g, ATOM_KEY_ENTER);
    assert(!strcmp(g.nav.cur_href, "index.html"));
    key(&g, ATOM_KEY_LEFT);
    assert(!strcmp(g.nav.cur_href, "welcome.html"));
    forward(NULL, &g);
    assert(!strcmp(g.nav.cur_href, "index.html"));

    open_lookup(&g, "tam:search?query=", "Search Guide");
    atom_entry_text_set(g.entry, "welcome");
    key(&g, ATOM_KEY_ENTER);
    assert(strstr(g.article.data, "Fixture Welcome"));
    assert(!strncmp(g.nav.cur_href, "tam:search?", 11));

    visit(&g, "folds.html");
    assert(!strstr(g.article.data, "SECRET_ALPHA"));
    visit(&g, "tam:fold:1");
    assert(strstr(g.article.data, "SECRET_ALPHA"));
    visit(&g, "layered.html?level=novice");
    assert(strstr(g.article.data, "SHARED_CONTENT"));
    assert(!strstr(g.article.data, "EXPERT_PARAGRAPH"));
    atom_widget *expert = button(g.contents, "Expert", level, &g);
    atom_data_set(expert, (void *)(intptr_t)'3');
    level(expert, &g);
    assert(strstr(g.article.data, "EXPERT_PARAGRAPH"));

    guide_close(&g);
    g = (struct guide){.win = atom_win_offscreen(690, 760, 120)};
    assert(g.win);
    doc = tam_address_load(&ctx, "welcome.html", 72);
    assert(doc);
    guide_setup(&g, doc, "welcome.html", &ctx);
    assert(show_page(&g));
    atom_win_render(g.win);
    assert(!atom_visible_get(g.rail));
    toggle_contents(NULL, &g);
    assert(atom_visible_get(g.rail) && !atom_visible_get(g.reader));
    key(&g, ATOM_KEY_ESC);
    assert(!atom_visible_get(g.rail) && atom_visible_get(g.reader));

    guide_close(&g);
    g = (struct guide){.win = atom_win_offscreen(690, 760, 120)};
    assert(g.win);
    const char practice[] =
        "<h1>Practice</h1><tam-sandbox title=\"Try a greeting\" goal=\"Say hello\">"
        "<tam-cmd match=\"echo hello\" goal=\"true\"><out>GREETING_RESULT</out>"
        "</tam-cmd></tam-sandbox>";
    doc = tam_doc_render_html(practice, sizeof(practice) - 1, 72);
    assert(doc && doc->nsandboxes == 1);
    guide_setup(&g, doc, "practice.html", &ctx);
    assert(show_page(&g));
    visit(&g, "tam:sandbox:1");
    assert(g.nav.active_sandbox == 1 && atom_focused(g.input));
    atom_entry_text_set(g.input, "echo hello");
    key(&g, ATOM_KEY_ENTER);
    assert(strstr(g.article.data, "GREETING_RESULT"));
    key(&g, ATOM_KEY_ESC);
    assert(!g.nav.active_sandbox);
    guide_close(&g);
    atom_shutdown();
    char *state = tam_xdg_path(TAM_XDG_STATE, "tam", "level", false);
    if (state) {
        unlink(state);
        char *slash = strrchr(state, '/');
        if (slash) { *slash = 0; rmdir(state); }
        free(state);
    }
    char state_dir[256];
    snprintf(state_dir, sizeof(state_dir), "%s/tamlinux", dir);
    rmdir(state_dir);
    rmdir(dir);
    puts("Native Guide navigation, search, folds, levels, contents and exercises passed");
}
