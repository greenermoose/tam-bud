/* Exercise the native Guide's event path without needing a desktop session. */
#include "../src/guide_window.c"

#include <assert.h>
#include <unistd.h>

void atom__test_key(atom_widget *root, uint32_t code, bool pressed);

bool atom__test_dropdown_open(atom_widget *widget);
void atom__test_pointer(atom_widget *root, double x, double y);
void atom__test_button(atom_widget *root, bool pressed);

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
    assert(!strcmp(atom_win_header_subject_get(g.header),
                   "Tamlinux User Guide - Fixture Welcome"));
    assert(!strcmp(g.heading, "Tamlinux User Guide - Fixture Welcome"));
    assert(!g.narrow && atom_visible_get(g.rail));

    key(&g, ATOM_KEY_TAB);
    assert(g.link == 0);
    assert(!strcmp(g.article.links.items[g.link].url, "install/index.html"));
    struct atom_rect crumb = atom_geometry(g.breadcrumb);
    assert(crumb.y < atom_geometry(g.reader).y);
    assert(atom_geometry(g.toggle).x < crumb.x);
    atom__test_pointer(g.win, crumb.x + 20, crumb.y + crumb.h / 2);
    atom__test_button(g.win, true);
    atom__test_button(g.win, false);
    atom_win_render(g.win);
    assert(!strcmp(g.nav.cur_href, "index.html"));
    assert(!strcmp(atom_win_header_subject_get(g.header),
                   "Tamlinux User Guide - Fixture Guide"));
    key(&g, ATOM_KEY_LEFT);
    assert(!strcmp(g.nav.cur_href, "welcome.html"));
    forward(NULL, &g);
    assert(!strcmp(g.nav.cur_href, "index.html"));

    find(NULL, &g);
    assert(atom_find_bar_is_open(g.findbar));
    match_page(&g, "e", false);
    off_t first_hit = g.match;
    assert(first_hit >= 0);
    match_page(&g, "e", true);
    assert(g.match > first_hit);
    open_lookup(&g, "tam:search?query=", "Search Guide");
    assert(!atom_find_bar_is_open(g.findbar));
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
    assert(!strstr(g.article.data, "Showing novice text"));
    assert(atom_visible_get(g.banner) && atom_visible_get(g.all));
    level_help(NULL, &g);
    key(&g, ATOM_KEY_ESC);
    assert(g.nav.lens == TAM_LEVEL_NOVICE);
    assert(atom_dropdown_selected_get(g.lens[0]) == 1);
    atom_focus(g.lens[0]);
    assert(atom__test_dropdown_open(g.lens[0]));
    key(&g, ATOM_KEY_DOWN);
    key(&g, ATOM_KEY_DOWN);
    key(&g, ATOM_KEY_ENTER);
    assert(g.nav.lens == TAM_LEVEL_EXPERT);
    assert(atom_dropdown_selected_get(g.lens[1]) == 3);
    assert(strstr(g.article.data, "EXPERT_PARAGRAPH"));
    visit(&g, "layered.html?level=all");
    assert(strstr(g.article.data, "\nExpert\n"));
    assert(!strstr(g.article.data, "Showing expert text"));
    assert(!atom_visible_get(g.banner));

    guide_close(&g);
    g = (struct guide){.win = atom_win_offscreen(690, 760, 120)};
    assert(g.win);
    doc = tam_address_load(&ctx, "welcome.html", 72);
    assert(doc);
    guide_setup(&g, doc, "welcome.html", &ctx);
    assert(show_page(&g));
    atom_win_render(g.win);
    assert(!atom_visible_get(g.rail));
    assert(atom_visible_get(g.settings[1]));
    atom_emit(g.toggle, ATOM_CLICKED);
    assert(atom_visible_get(g.rail) && !atom_visible_get(g.panel));
    atom_emit(g.toggle, ATOM_CLICKED);
    assert(!atom_visible_get(g.rail) && atom_visible_get(g.panel));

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
    tam_lens_override(0);
    const char article[] = "<h1>Fixture</h1><pre>\n  /\\\n /\\/\\\n  ||</pre>"
        "<h2>A section heading much longer than twenty five columns with UTF-8 é</h2>"
        "<h3>Next</h3><p>Example</p>";
    const int widths[] = {690, 900, 1050, 1280, 1600, 2048};
    for (size_t i = 0; i < sizeof(widths)/sizeof(widths[0]); i++) {
        int width = widths[i];
        g = (struct guide){.win = atom_win_offscreen(width, 760, i%2 ? 150 : 120)};
        doc = tam_doc_render_html(article, sizeof(article)-1, 72);
        doc->revision = strdup("Rev 65 Last updated 2026-11-26 06:44");
        guide_setup(&g, doc, "welcome.html", &ctx);
        assert(show_page(&g));
        atom_win_render(g.win);
        assert(g.count == 2 && g.tree >= 0 && g.trunk > g.tree);
        atom_color ink;
        assert(tree(&g, g.tree, &ink) && ink == atom_theme_palette(atom_theme_get(), "primary"));
        assert(tree(&g, g.trunk, &ink) && ink == atom_theme_palette(atom_theme_get(), "accent"));
        assert(!tree(&g, g.trunk + 1, &ink));
        bool wide = width * 120 / (i%2 ? 150 : 120) >= 1280;
        assert(atom_visible_get(g.flow) == wide);
        assert(atom_parent(g.outline) == g.contents);
        assert(atom_visible_get(g.rail) == (width >= 900));
        assert(strstr(atom_status_right_get(g.status), "Nov 26, 2026"));
        if (!g.narrow) {
            struct atom_rect a = atom_geometry(g.items[0].widget);
            struct atom_rect b = atom_geometry(g.items[1].widget);
            assert(a.h > b.h && a.y + a.h <= b.y);
        }
        atom_emit(g.items[0].widget, ATOM_CLICKED);
        assert(g.active == 0 && atom_focused(g.reader));
        if (wide) {
            assert(!g.spread);
            atom_emit(g.column_choice[1], ATOM_CLICKED);
            assert(g.spread);
            atom_emit(g.column_choice[0], ATOM_CLICKED);
            assert(!g.spread);
            atom_emit(g.column_choice[1], ATOM_CLICKED);
            assert(g.spread);
        }
        zoom(&g, 50);
        assert(!g.spread);
        atom_win_render(g.win);
        guide_close(&g);
    }
    const char plain[] = "<p>Plain</p>";
    g = (struct guide){.win = atom_win_offscreen(690, 760, 120)};
    assert(g.win);
    doc = tam_doc_render_html(plain, sizeof(plain) - 1, 72);
    assert(doc);
    free(doc->title);
    doc->title = NULL;
    guide_setup(&g, doc, "plain.html", &ctx);
    assert(show_page(&g));
    assert(!strcmp(atom_win_header_subject_get(g.header), "Tamlinux User Guide"));
    assert(!strcmp(g.heading, "Tamlinux User Guide"));
    guide_close(&g);

    g = (struct guide){.win = atom_win_offscreen(690, 760, 120)};
    assert(g.win);
    doc = tam_doc_render_html(plain, sizeof(plain) - 1, 72);
    assert(doc);
    free(doc->title);
    doc->title = strdup("Your Tamlinux User Guide");
    assert(doc->title);
    guide_setup(&g, doc, "plain.html", &ctx);
    assert(show_page(&g));
    assert(!strcmp(atom_win_header_subject_get(g.header), "Tamlinux User Guide"));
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
