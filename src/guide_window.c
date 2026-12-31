#include "guide_window.h"
#ifdef TAM_GUIDE_GUI
#include "address.h"
#include "depth.h"
#include "external.h"
#include "pager_int.h"
#include "version.h"

#include <atom/atom.h>
#include <tam_proc.h>
#include <tam_ui.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct guide {
    pager_t nav;
    struct tam_render_buf article;
    off_t *rows;
    off_t match;
    int columns;
    bool reflow_pending;
    ssize_t link;
    const char *lookup;
    char *pending_url;
    atom_widget *win, *header, *reader, *rail, *outline, *contents;
    atom_widget *back, *forward, *entry, *exercise, *input, *status, *first_section;
    bool narrow, rail_open, wide_hidden;
};

static size_t read_article(void *data, off_t at, char *buf, size_t cap)
{
    struct guide *g = data;
    if (at < 0 || (size_t)at >= g->article.len) return 0;
    size_t n = g->article.len - (size_t)at;
    if (n > cap) n = cap;
    memcpy(buf, g->article.data + at, n);
    return n;
}

static off_t article_size(void *data)
{
    return (off_t)((struct guide *)data)->article.len;
}

static void moved(atom_widget *widget, void *data)
{
    struct guide *g = data;
    off_t top = atom_reader_top_get(widget);
    int row = 0;
    for (size_t i = 0; i < g->nav.doc->nlines; i++)
        if (g->rows[i] <= top && g->rows[i] >= g->rows[row]) row = (int)i;
    g->nav.top = g->nav.cursor_line = row;
}

static void sidebar(struct guide *g)
{
    atom_expand(g->rail, g->narrow, 1);
    atom_visible_set(g->rail, g->narrow ? g->rail_open : !g->wide_hidden);
    atom_visible_set(g->reader, !g->narrow || !g->rail_open);
}

static void layout(atom_widget *widget, int width, void *data)
{
    (void)widget;
    struct guide *g = data;
    bool narrow = width < 900;
    if (g->narrow != narrow) {
        g->narrow = narrow;
        g->rail_open = false;
        sidebar(g);
    }
}

static void toggle_contents(atom_widget *widget, void *data)
{
    (void)widget;
    struct guide *g = data;
    if (g->narrow) {
        g->rail_open = !g->rail_open;
        sidebar(g);
        atom_focus(g->rail_open ? g->first_section : g->reader);
    } else {
        g->wide_hidden = !g->wide_hidden;
        sidebar(g);
        atom_focus(g->wide_hidden ? g->reader : g->first_section);
    }
}

static void jump_heading(atom_widget *widget, void *data)
{
    struct guide *g = data;
    off_t offset = (off_t)(intptr_t)atom_data_get(widget);
    g->rail_open = false;
    sidebar(g);
    atom_reader_top_set(g->reader, offset);
    atom_focus(g->reader);
}

static bool show_page(struct guide *g)
{
    struct tam_render_buf article = {0};
    off_t *rows = calloc(g->nav.doc->nlines + 1, sizeof(*rows));
    if (!rows || tam_guide_project(g->nav.doc, &article, rows) != 0) {
        free(rows);
        tam_render_buf_free(&article);
        return false;
    }
    struct tam_render_buf old = g->article;
    g->article = article;
    free(g->rows);
    g->rows = rows;
    atom_reader_tables_set(g->reader, &g->article.styles, &g->article.links,
                           &g->article.blocks);
    tam_render_buf_free(&old);
    g->link = g->match = -1;
    g->rail_open = false;
    sidebar(g);
    atom_reader_current_set(g->reader, -1, -1);
    atom_reader_selection_set(g->reader, 0, 0);
    size_t top = (size_t)g->nav.top;
    if (g->nav.active_sandbox) top = (size_t)g->nav.cursor_line;
    atom_reader_top_set(g->reader, top > 0 && top < g->nav.doc->nlines ? g->rows[top] : 0);
    atom_win_header_subject_set(g->header, g->nav.doc->title ?
                                g->nav.doc->title : "User Guide");
    atom_disabled_set(g->back, !g->nav.nhistory);
    atom_disabled_set(g->forward, !g->nav.nforward);
    atom_label_text_set(g->status, g->nav.msg[0] ? g->nav.msg :
                        g->nav.doc->revision ? g->nav.doc->revision : "");
    atom_visible_set(g->exercise, g->nav.active_sandbox != 0);
    atom_del(g->outline);
    g->outline = atom_box_add(g->contents, ATOM_VERTICAL);
    bool heading = false;
    for (size_t i = 0; i < article.blocks.count; i++) {
        struct tam_render_block b = article.blocks.items[i];
        if (b.kind != TAM_RENDER_BLOCK_HEADING || b.level < 2) continue;
        if (!heading) atom_label_add(g->outline, "On this page");
        heading = true;
        char *label = strndup(article.data + b.start,
                              strcspn(article.data + b.start, "\n"));
        if (!label) continue;
        char short_label[120];
        tam_render_label(short_label, sizeof(short_label), 25, label);
        atom_widget *button = atom_button_add(g->outline, short_label);
        atom_data_set(button, (void *)(intptr_t)b.start);
        atom_align(button, ATOM_FILL, ATOM_START);
        atom_on(button, ATOM_CLICKED, jump_heading, g);
        free(label);
    }
    atom_focus(g->nav.active_sandbox ? g->input : g->reader);
    return true;
}

static void refresh(struct guide *g)
{
    if (!show_page(g)) atom_quit(1);
}

static void resize_article(void *data)
{
    struct guide *g = data;
    g->reflow_pending = false;
    if (content_width(&g->nav) == g->columns) return;
    moved(g->reader, g);
    g->nav.width = g->columns + 1;
    pager_reflow(&g->nav, g->columns);
    refresh(g);
}

static void columns_changed(void *data, int columns)
{
    struct guide *g = data;
    g->columns = columns > 22 ? columns : 22;
    if (!g->reflow_pending && content_width(&g->nav) != g->columns)
        g->reflow_pending = atom_loop_defer(atom_main_loop(), resize_article, g) == 0;
}

static void open_lookup(struct guide *g, const char *route, const char *hint)
{
    g->lookup = route;
    atom_entry_text_set(g->entry, "");
    atom_entry_placeholder_set(g->entry, hint);
    atom_focus(g->entry);
}

static void visit(struct guide *g, const char *url)
{
    if (!url || !*url) return;
    /* Navigation can replace the document and invalidate the link table. */
    char *target = strdup(url);
    if (!target) return;
    moved(g->reader, g);
    g->nav.msg[0] = 0;
    if (tam_addr_kind(target) != TAM_ADDR_EXTERNAL) {
        free(g->pending_url);
        g->pending_url = NULL;
    }
    if (g->nav.active_sandbox) pager_exit_sandbox(&g->nav);
    if (tam_addr_kind(target) == TAM_ADDR_EXTERNAL) {
        if (g->pending_url && !strcmp(g->pending_url, target)) {
            free(g->pending_url);
            g->pending_url = NULL;
            if (!tam_external_open_detached(target, g->nav.msg, sizeof(g->nav.msg)))
                snprintf(g->nav.msg, sizeof(g->nav.msg), "Opened in your browser");
        } else if (!tam_external_refusal_reason(target, g->nav.msg, sizeof(g->nav.msg))) {
            free(g->pending_url);
            g->pending_url = strdup(target);
            snprintf(g->nav.msg, sizeof(g->nav.msg), "Activate again to open %.110s", target);
        }
        atom_label_text_set(g->status, g->nav.msg);
    } else if (!strcmp(target, "tam:go") || !strcmp(target, "tam:start")) {
        const char *argv[] = {"tam-menu", "summon", "start", NULL};
        if (tam_spawn_detached(argv) != 0) atom_label_text_set(g->status, "Could not open Go");
    } else if (tam_addr_is_prompt(target)) {
        static const struct { const char *action, *route, *hint; } prompts[] = {
            {"page-search", NULL, "Find on this page"},
            {"guide-search", "tam:search?query=", "Search Guide"},
            {"whatis", "tam:search?query=", "Search glossary terms"},
            {"man-open", "tam:man:open?query=", "Manual page"},
            {"man-keyword", "tam:man:keyword?query=", "Manual keyword"},
            {"man-section", "tam:man:section?section=", "Manual section"},
            {"tldr-open", "tam:tldr:open?query=", "Command"},
            {"tldr-keyword", "tam:tldr:keyword?query=", "Command keyword"},
            {"archwiki-open", "tam:archwiki:open?query=", "Arch Wiki page"},
            {"archwiki-keyword", "tam:archwiki:keyword?query=", "Arch Wiki keyword"},
        };
        for (size_t i = 0; i < sizeof(prompts) / sizeof(*prompts); i++)
            if (!strcmp(target + strlen("tam:prompt:"), prompts[i].action))
                open_lookup(g, prompts[i].route, prompts[i].hint);
    } else {
        follow(&g->nav, target);
        const char *anchor = strchr(target, '#');
        if (anchor && anchor != target && !g->nav.msg[0]) {
            int row = tam_document_anchor_line(g->nav.doc, anchor + 1);
            if (row >= 0) g->nav.top = g->nav.cursor_line = row;
        }
        refresh(g);
    }
    free(target);
}

static void clicked(void *data, off_t row, ssize_t link)
{
    (void)row;
    struct guide *g = data;
    if (link >= 0 && (size_t)link < g->article.links.count)
        visit(g, g->article.links.items[link].url);
}

static bool select_link(struct guide *g, bool reverse)
{
    size_t count = g->article.links.count;
    ssize_t next = reverse ? (g->link < 0 ? (ssize_t)count - 1 : g->link - 1)
                           : g->link + 1;
    if (next < 0 || (size_t)next >= count) {
        g->link = -1;
        atom_reader_current_set(g->reader, -1, -1);
        return false;
    }
    g->link = next;
    off_t row = atom_reader_align(g->reader, g->article.links.items[next].first_byte);
    off_t visible[256];
    size_t n = atom_reader_rows(g->reader, visible, 256, NULL);
    if (!n || row < visible[0] || row > visible[(n < 256 ? n : 256) - 1])
        atom_reader_top_set(g->reader, row);
    atom_reader_current_set(g->reader, row, next);
    return true;
}

static void lookup(atom_widget *widget, void *data)
{
    struct guide *g = data;
    const char *query = atom_entry_text_get(widget);
    if (!query || !*query) return;
    if (g->lookup) {
        char *encoded = tam_query_encode(query);
        char *target = NULL;
        if (encoded && asprintf(&target, "%s%s", g->lookup, encoded) >= 0) {
            visit(g, target);
            free(target);
        }
        free(encoded);
    } else if (g->article.len) {
        const char *text = g->article.data;
        const char *hit = strcasestr(text + (g->match + 1), query);
        if (!hit) hit = strcasestr(text, query);
        if (!hit) {
            atom_label_text_set(g->status, "No match on this page");
            return;
        }
        g->match = hit - text;
        atom_reader_selection_set(g->reader, g->match, g->match + (off_t)strlen(query));
        atom_reader_top_set(g->reader, atom_reader_align(g->reader, g->match));
        atom_label_text_set(g->status, "");
    }
}

static void exercise_input(atom_widget *widget, void *data)
{
    struct guide *g = data;
    int id = g->nav.active_sandbox;
    if (id <= 0) return;
    tam_sandbox_exec(&g->nav.sandboxes[id - 1], atom_entry_text_get(widget));
    atom_entry_text_set(widget, "");
    pager_update_sandbox_input(&g->nav);
    refresh(g);
}

static void end_exercise(atom_widget *widget, void *data)
{
    (void)widget;
    struct guide *g = data;
    pager_exit_sandbox(&g->nav);
    refresh(g);
}

static void history(struct guide *g, bool forward)
{
    moved(g->reader, g);
    if (g->nav.active_sandbox) pager_exit_sandbox(&g->nav);
    if (forward) go_forward(&g->nav);
    else go_back(&g->nav);
    refresh(g);
}

static bool guide_key(atom_widget *win, uint32_t code, unsigned mods,
                      const char *keysym, bool pressed, void *data)
{
    (void)win;
    struct guide *g = data;
    if (!pressed) return false;
    if (code == ATOM_KEY_TAB && !(mods & ~ATOM_MOD_SHIFT) && atom_focused(g->reader))
        return select_link(g, (mods & ATOM_MOD_SHIFT) != 0);
    if (mods) return false;
    if (atom_focused(g->reader) && keysym) {
        bool in_guide = !strcmp(keysym, "backslash");
        if (in_guide || !strcmp(keysym, "slash")) {
            g->match = -1;
            open_lookup(g, in_guide ? "tam:search?query=" : NULL,
                        in_guide ? "Search Guide" : "Find on this page");
            return true;
        }
        if (!strcmp(keysym, "g")) {
            visit(g, "help/index.html");
            return true;
        }
        if (!strcmp(keysym, "q")) {
            atom_quit(0);
            return true;
        }
    }
    if ((code == ATOM_KEY_ENTER || code == ATOM_KEY_KPENTER ||
         code == ATOM_KEY_RIGHT || code == ATOM_KEY_F) &&
        atom_focused(g->reader) && g->link >= 0) {
        clicked(g, 0, g->link);
        return true;
    }
    if (code == ATOM_KEY_ESC && g->nav.active_sandbox) {
        end_exercise(NULL, g);
        return true;
    }
    if (code == ATOM_KEY_ESC && g->narrow && g->rail_open) {
        toggle_contents(NULL, g);
        return true;
    }
    if ((code == ATOM_KEY_LEFT || code == ATOM_KEY_BACKSPACE) &&
        atom_focused(g->reader) && g->nav.nhistory) {
        history(g, false);
        return true;
    }
    return false;
}

static void back(atom_widget *w, void *data) { (void)w; history(data, false); }
static void forward(atom_widget *w, void *data) { (void)w; history(data, true); }
static void home(atom_widget *w, void *data) { (void)w; visit(data, "index.html"); }
static void help(atom_widget *w, void *data) { (void)w; visit(data, "help/index.html"); }
static void find(atom_widget *w, void *data)
{
    (void)w;
    struct guide *g = data;
    g->match = -1;
    open_lookup(g, NULL, "Find on this page");
}

static void search(atom_widget *w, void *data)
{
    (void)w;
    struct guide *g = data;
    if (g->lookup && !strcmp(g->lookup, "tam:search?query=") &&
        *atom_entry_text_get(g->entry))
        lookup(g->entry, g);
    else
        open_lookup(g, "tam:search?query=", "Search Guide");
}

static void level(atom_widget *w, void *data)
{
    struct guide *g = data;
    unsigned char key = (unsigned char)(intptr_t)atom_data_get(w);
    moved(g->reader, g);
    if (g->nav.active_sandbox) pager_exit_sandbox(&g->nav);
    set_lens(&g->nav, key);
    refresh(g);
}

static void zoom(struct guide *g, int delta)
{
    atom_reader_zoom_set(g->reader, delta ? atom_reader_zoom_get(g->reader) + delta : 100);
}
static void larger(atom_widget *w, void *data) { (void)w; zoom(data, 10); }
static void smaller(atom_widget *w, void *data) { (void)w; zoom(data, -10); }
static void reset_zoom(atom_widget *w, void *data) { (void)w; zoom(data, 0); }
static void close_window(atom_widget *w, void *data) { (void)w; (void)data; atom_quit(0); }

static void section(atom_widget *w, void *data)
{
    visit(data, atom_data_get(w));
}

static atom_widget *button(atom_widget *p, const char *label, atom_cb fn, void *data)
{
    atom_widget *b = atom_button_add(p, label);
    atom_on(b, ATOM_CLICKED, fn, data);
    return b;
}

static void guide_setup(struct guide *g, tam_document_t *doc, const char *href,
                        tam_loader_ctx_t *ctx)
{
    g->nav = (pager_t){.doc = doc, .cur_href = strdup(href), .width = 73,
                     .height = 1, .selected = -1, .sweep_dir = 1,
                     .load = tam_address_load, .ctx = ctx};
    unsigned named = 0;
    if (tam_addr_takes_lens(href) && tam_href_take_level(g->nav.cur_href, &named))
        tam_lens_override(named);
    g->nav.lens = tam_lens_get();
    char path[256];
    int cleared = 0;
    if (tam_href_take_path(g->nav.cur_href, path, sizeof(path), &cleared) && !cleared)
        g->nav.active_path = strdup(path);
    const char *fragment = strchr(g->nav.cur_href, '#');
    char *anchor = fragment ? strdup(fragment) : NULL;
    if (fragment) g->nav.cur_href[fragment - g->nav.cur_href] = 0;
    if (g->nav.lens || g->nav.active_path || anchor || strstr(href, "fold=")) {
        tam_document_t *loaded = load_at_lens(&g->nav, g->nav.cur_href);
        if (loaded) {
            g->nav.doc = loaded;
            tam_document_free(doc);
        }
    }
    tam_document_ensure_location(g->nav.doc, g->nav.cur_href);
    pager_build_links(&g->nav);
    if (anchor) {
        int row = tam_document_anchor_line(g->nav.doc, anchor + 1);
        if (row >= 0) g->nav.top = g->nav.cursor_line = row;
        free(anchor);
    }

    atom_style(g->win, "flush");
    atom_widget *box = atom_box_add(g->win, ATOM_VERTICAL);
    atom_expand(box, 1, 1);
    atom_box_padding_set(box, 0);
    atom_box_spacing_set(box, 0);
    g->header = atom_win_header_add(box, "tam", TAM_COMMAND_VERSION);
    atom_widget *bar = atom_box_add(box, ATOM_HORIZONTAL);
    atom_box_padding_set(bar, 8);
    g->back = button(bar, "Back", back, g);
    g->forward = button(bar, "Forward", forward, g);
    button(bar, "Home", home, g);
    button(bar, "Contents", toggle_contents, g);
    atom_widget *searchbar = atom_box_add(box, ATOM_HORIZONTAL);
    atom_box_padding_set(searchbar, 8);
    g->entry = atom_entry_add(searchbar);
    atom_expand(g->entry, 1, 0);
    atom_on(g->entry, ATOM_ACTIVATED, lookup, g);
    button(searchbar, "Search Guide", search, g);
    g->lookup = "tam:search?query=";
    atom_entry_placeholder_set(g->entry, "Search Guide");

    atom_widget *body = atom_box_add(box, ATOM_HORIZONTAL);
    atom_expand(body, 1, 1);
    atom_box_padding_set(body, 0);
    atom_box_spacing_set(body, 0);
    g->rail = atom_scroller_add(body);
    atom_min_size(g->rail, 215, 0);
    atom_scroller_keyboard_set(g->rail, true);
    g->contents = atom_box_add(g->rail, ATOM_VERTICAL);
    atom_box_padding_set(g->contents, 12);
    atom_label_add(g->contents, "Guide contents");
    const char *sections[] = {"Welcome", "Browse subjects", "Learning paths", "Glossary"};
    const char *routes[] = {"welcome.html", "tam:hubs", "tam:paths", "glossary/index.html"};
    for (size_t i = 0; i < sizeof(sections) / sizeof(*sections); i++) {
        atom_widget *item = button(g->contents, sections[i], section, g);
        if (!i) g->first_section = item;
        atom_align(item, ATOM_FILL, ATOM_START);
        atom_data_set(item, (void *)routes[i]);
    }
    atom_separator_add(g->contents);
    atom_label_add(g->contents, "Reading level");
    const char *levels[] = {"0 All", "1 Novice", "2 Learner", "3 Expert"};
    for (size_t i = 0; i < sizeof(levels) / sizeof(*levels); i++) {
        atom_widget *item = button(g->contents, levels[i], level, g);
        atom_align(item, ATOM_FILL, ATOM_START);
        atom_data_set(item, (void *)(intptr_t)levels[i][0]);
    }
    atom_separator_add(g->contents);
    const struct atom_reader_model model = {
        .read = read_article, .size = article_size, .click = clicked,
        .columns = columns_changed, .data = g
    };
    g->reader = atom_reader_add(body, &model);
    atom_expand(g->reader, 1, 1);
    atom_on(g->reader, ATOM_CHANGED, moved, g);
    g->exercise = atom_box_add(box, ATOM_HORIZONTAL);
    g->input = atom_entry_add(g->exercise);
    atom_expand(g->input, 1, 0);
    atom_entry_placeholder_set(g->input, "Practice command");
    atom_on(g->input, ATOM_ACTIVATED, exercise_input, g);
    button(g->exercise, "Close exercise", end_exercise, g);
    g->status = atom_label_add(box, "");
    atom_win_prepare_layout_set(g->win, layout, g);
    atom_win_key_filter_set(g->win, guide_key, g);
    atom_win_key(g->win, ATOM_MOD_CTRL, ATOM_KEY_F, find, g);
    atom_win_key(g->win, ATOM_MOD_CTRL, ATOM_KEY_G, help, g);
    atom_win_key(g->win, ATOM_MOD_CTRL, ATOM_KEY_Q, close_window, g);
    atom_win_key(g->win, ATOM_MOD_CTRL, ATOM_KEY_EQUAL, larger, g);
    atom_win_key(g->win, ATOM_MOD_CTRL, ATOM_KEY_MINUS, smaller, g);
    atom_win_key(g->win, ATOM_MOD_CTRL, ATOM_KEY_0, reset_zoom, g);
    atom_on(g->win, ATOM_CLOSE, close_window, g);

}

static void guide_close(struct guide *g)
{
    tam_loop_defer_cancel(atom_main_loop(), resize_article, g);
    atom_del(g->win);
    tam_render_buf_free(&g->article);
    free(g->rows);
    free(g->pending_url);
    pager_free_sandboxes(&g->nav);
    nav_stack_clear(&g->nav.history, &g->nav.nhistory);
    nav_stack_clear(&g->nav.forward, &g->nav.nforward);
    pager_clear_search(&g->nav);
    free(g->nav.links);
    free(g->nav.fold_open);
    free(g->nav.cur_href);
    free(g->nav.active_path);
    tam_document_free(g->nav.doc);
}

int tam_guide_window(tam_document_t *doc, const char *href, const char *root)
{
    struct guide g = {0};
    if (atom_init() == 0)
        g.win = atom_win_add("Tamlinux User Guide", "org.tamlinux.Guide", 1050, 800);
    if (!g.win) {
        atom_shutdown();
        return -1; /* Caller still owns doc and can open it in the terminal. */
    }
    tam_loader_ctx_t ctx = {.root = root};
    guide_setup(&g, doc, href, &ctx);
    (void)tam_ui_pass_on(TAM_UI_GUI);
    int result = show_page(&g) ? atom_run() : 1;
    guide_close(&g);
    atom_shutdown();
    return result;
}

#endif
