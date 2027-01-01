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
#include <tam_uni.h>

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
    atom_widget *fields[2], *bars[2], *sections[4];
    atom_widget *panel, *toggle, *home, *dialog, *findbar, *flow, *banner_inset;
    atom_widget *breadcrumb, *breadcrumb_content;
    atom_widget *settings[2], *lens[2], *column_choice[2];
    atom_widget *notice, *banner, *banner_rule, *all;
    char *heading;
    struct { off_t offset; atom_widget *widget; } *items;
    size_t count, active;
    int width, blocked_width;
    bool prefer_spread, spread;
    off_t tree, trunk;
    bool resizing;
    bool small, stacked;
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

static void highlight(struct guide *g, size_t active)
{
    if (g->active == active) return;
    if (g->active < g->count) atom_style(g->items[g->active].widget, "nav");
    if (active < g->count) atom_style(g->items[active].widget, "current");
    g->active = active;
}

static void track_section(struct guide *g)
{
    bool end = false;
    atom_reader_rows(g->reader, NULL, 0, &end);
    off_t top = atom_reader_top_get(g->reader);
    size_t active = SIZE_MAX;
    for (size_t i = 0; i < g->count; i++)
        if (g->items[i].offset <= top || (top && end)) active = i;
    highlight(g, active);
}

static void status(struct guide *g, const char *message)
{
    const char *rev = g->nav.doc->revision;
    char date[128] = "";
    int n, y, m, d;
    static const char *months[] = {"Jan","Feb","Mar","Apr","May","Jun",
                                   "Jul","Aug","Sep","Oct","Nov","Dec"};
    if (rev && sscanf(rev, "Rev %d Last updated %d-%d-%d", &n, &y, &m, &d) == 4 &&
        m >= 1 && m <= 12)
        snprintf(date, sizeof(date), "Rev %d     Updated %s %d, %d", n, months[m-1], d, y);
    else if (rev) snprintf(date, sizeof(date), "%s", rev);
    atom_status_set(g->status, message, date);
    atom_tooltip_set(g->status, rev);
}

static bool tree(void *data, off_t line, atom_color *color)
{
    struct guide *g = data;
    if (g->tree < 0 || line < g->tree || line > g->trunk) return false;
    *color = atom_theme_palette(atom_theme_get(), line == g->trunk ? "accent" : "primary");
    return true;
}

static void outline(struct guide *g);
static void breadcrumb(struct guide *g);

static void moved(atom_widget *widget, void *data)
{
    struct guide *g = data;
    off_t top = atom_reader_top_get(widget);
    int row = 0;
    for (size_t i = 0; i < g->nav.doc->nlines; i++)
        if (g->rows[i] <= top && g->rows[i] >= g->rows[row]) row = (int)i;
    g->nav.top = g->nav.cursor_line = row;
    track_section(g);
}

static void sidebar(struct guide *g)
{
    bool open = g->narrow ? g->rail_open : !g->wide_hidden;
    atom_expand(g->rail, g->narrow, 1);
    atom_visible_set(g->rail, open);
    atom_visible_set(g->panel, !g->narrow || !open);
    atom_button_text_set(g->toggle, g->small ? "☰" : "☰  Contents");
    atom_style(g->toggle, open ? "seg-on" : "seg");
    atom_tooltip_set(g->toggle, open ? "Hide sidebar" : "Show sidebar");
}

static void reading_flow(struct guide *g)
{
    int rail = !g->narrow && !g->wide_hidden ? 248 : 0;
    int zoom = atom_reader_zoom_get(g->reader);
    bool eligible = g->width >= 1280 &&
        g->width - rail - 108 >= 12 * (zoom > 100 ? zoom : 100) &&
        tam_addr_kind(g->nav.cur_href) == TAM_ADDR_GUIDE && !g->nav.active_sandbox &&
        g->blocked_width != g->width;
    atom_visible_set(g->flow, eligible);
    bool spread = eligible && g->prefer_spread;
    if (spread != g->spread) {
        g->spread = spread;
        atom_reader_flow_set(g->reader, spread ? 2 : 1);
    }
    atom_style(g->column_choice[0], spread ? "seg" : "seg-on");
    atom_style(g->column_choice[1], spread ? "seg-on" : "seg");
    int extra = g->width - rail - 54 - 760 * zoom / 100;
    int inset = !spread && extra > 0 ? extra / 2 : 0;
    atom_min_size(g->banner_inset, inset + 12, 0);
}

static void toggle_flow(atom_widget *widget, void *data)
{
    struct guide *g = data;
    g->prefer_spread = widget == g->column_choice[1];
    reading_flow(g);
}

static void layout(atom_widget *widget, int width, void *data)
{
    struct guide *g = data;
    int logical = (int)((double)width * 120 / atom_widget_px(widget, 120));
    int previous = g->width;
    if (previous != logical) g->blocked_width = 0;
    g->width = logical;
    bool compact = logical < 740;
    if (!previous || compact != (previous < 740)) {
        bool focus = atom_focused(g->lens[!compact]);
        atom_visible_set(g->settings[0], !compact);
        atom_visible_set(g->settings[1], compact);
        if (focus) atom_focus(g->lens[compact]);
    }
    if (!previous || (logical < 550) != (previous < 550) ||
        compact != (previous < 740)) breadcrumb(g);
    bool narrow = logical < 900;
    if (narrow != g->narrow) {
        bool navigation = atom_focused(g->rail);
        for (size_t i = 0; i < 4; i++)
            navigation |= atom_focused(g->sections[i]);
        for (size_t i = 0; i < g->count; i++)
            navigation |= atom_focused(g->items[i].widget);
        g->narrow = narrow;
        g->rail_open = false;
        sidebar(g);
        if (navigation && !atom_visible_get(g->rail)) atom_focus(g->reader);
    }
    reading_flow(g);
    bool stacked = logical < 550;
    if (g->stacked != stacked) {
        bool focus = atom_focused(g->entry);
        atom_widget *next = g->fields[stacked];
        atom_entry_text_set(next, atom_entry_text_get(g->entry));
        g->entry = next;
        g->stacked = stacked;
        atom_visible_set(g->bars[0], !stacked);
        atom_visible_set(g->bars[1], stacked);
        if (focus) atom_focus(next);
    }
    bool small = logical < 420;
    if (small != g->small) {
        g->small = small;
        atom_button_text_set(g->home, small ? "⌂" : "⌂  Home");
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
        reading_flow(g);
    }
}

static void jump_heading(atom_widget *widget, void *data)
{
    struct guide *g = data;
    off_t offset = (off_t)(intptr_t)atom_data_get(widget);
    g->rail_open = false;
    sidebar(g);
    atom_reader_top_set(g->reader, offset);
    for (size_t i = 0; i < g->count; i++)
        if (g->items[i].offset == offset) highlight(g, i);
    atom_focus(g->reader);
}

static void outline(struct guide *g)
{
    atom_del(g->outline);
    g->outline = atom_box_add(g->contents, ATOM_VERTICAL);
    atom_box_padding_set(g->outline, 0);
    atom_box_spacing_set(g->outline, 4);
    free(g->items);
    g->items = calloc(g->article.blocks.count, sizeof(*g->items));
    g->count = 0;
    g->active = SIZE_MAX;
    if (!g->items) return;
    for (size_t i = 0; i < g->article.blocks.count; i++) {
        struct tam_render_block b = g->article.blocks.items[i];
        if (b.kind != TAM_RENDER_BLOCK_HEADING || b.level < 2) continue;
        if (!g->count) {
            atom_separator_add(g->outline);
            atom_style(atom_label_add(g->outline, "ON THIS PAGE"), "eyebrow");
        }
        char *label = strndup(g->article.data + b.start, b.end - b.start);
        if (!label) continue;
        label[strcspn(label, "\n")] = 0;
        char *indented = NULL;
        if (b.level > 2 && asprintf(&indented, "%*s%s", (b.level-2)*4, "", label) < 0)
            indented = NULL;
        atom_widget *item = atom_button_add(g->outline, indented ? indented : label);
        free(indented);
        free(label);
        atom_align(item, ATOM_FILL, ATOM_START);
        atom_style(item, "nav");
        atom_data_set(item, (void *)(intptr_t)b.start);
        atom_on(item, ATOM_CLICKED, jump_heading, g);
        g->items[g->count].offset = b.start;
        g->items[g->count++].widget = item;
    }
}

static void page_controls(struct guide *g)
{
    outline(g);
    sidebar(g);
    for (size_t i = 0; i < 4; i++)
        atom_style(g->sections[i], !strcmp(g->nav.cur_href, atom_data_get(g->sections[i]))
                   ? "current" : "nav");
    char text[128];
    for (size_t i = 0; i < 2; i++)
        atom_dropdown_selected_set(g->lens[i], (size_t)tam_level_number(g->nav.lens));
    bool missing = g->nav.lens && g->nav.doc->levels &&
                   !(g->nav.doc->levels & g->nav.lens);
    if (missing)
        snprintf(text, sizeof(text), "No %s version. Showing the full page.",
                 tam_level_label(g->nav.lens));
    else
        snprintf(text, sizeof(text), "Showing shared and %s text.",
                 tam_level_label(g->nav.lens));
    atom_label_text_set(g->notice, text);
    atom_visible_set(g->banner, missing || g->nav.doc->filtered);
    atom_visible_set(g->banner_rule, missing || g->nav.doc->filtered);
    atom_visible_set(g->all, !missing);
    g->tree = -1;
    if (strcmp(g->nav.cur_href, "welcome.html")) return;
    /* Only the Welcome illustration. Ignore indentation supplied by the
     * HTML renderer and leave every other example alone. */
    for (size_t i = 0; i < g->article.blocks.count; i++) {
        struct tam_render_block b = g->article.blocks.items[i];
        if (b.kind != TAM_RENDER_BLOCK_CODE) continue;
        const char *p = g->article.data + b.start;
        int trunk = 0, end = 0;
        if (sscanf(p, " /\\ /\\/\\ %n||%n", &trunk, &end) == 0 && end &&
            b.start + end <= b.end) {
            while (trunk && p[trunk-1] != '\n') trunk--;
            g->tree = b.start;
            g->trunk = b.start + trunk;
            break;
        }
    }
}

/* The window title and the header subject both read
 * "Tamlinux User Guide - <page title>", or just "Tamlinux User Guide"
 * when the page has no title or its title already names the guide. */
static void set_heading(struct guide *g)
{
    const char *title = g->nav.doc->title;
    char *heading = NULL;
    if (title && *title && strcmp(title, "User Guide") &&
        strcmp(title, "Tamlinux User Guide") &&
        strcmp(title, "Your Tamlinux User Guide") &&
        asprintf(&heading, "Tamlinux User Guide - %s", title) < 0)
        heading = NULL;
    if (!heading) heading = strdup("Tamlinux User Guide");
    if (!heading) return;
    if (g->heading && !strcmp(g->heading, heading)) {
        free(heading);
        return;
    }
    free(g->heading);
    g->heading = heading;
    atom_win_header_subject_set(g->header, heading);
    atom_win_title_set(g->win, heading);
}

static bool show_page(struct guide *g)
{
    struct tam_render_buf article = {0};
    off_t *rows = calloc(g->nav.doc->nlines + 1, sizeof(*rows));
    if (!rows || tam_guide_project(g->nav.doc, &article, rows, g->nav.lens) != 0) {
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
    if (!g->resizing) {
        g->rail_open = false;
        atom_find_bar_close(g->findbar);
    }
    if (!g->resizing) {
        g->blocked_width = 0;
        breadcrumb(g);
    }
    page_controls(g);
    reading_flow(g);
    atom_reader_current_set(g->reader, -1, -1);
    atom_reader_selection_set(g->reader, 0, 0);
    size_t top = (size_t)g->nav.top;
    if (g->nav.active_sandbox) top = (size_t)g->nav.cursor_line;
    atom_reader_top_set(g->reader, top > 0 && top < g->nav.doc->nlines ? g->rows[top] : 0);
    set_heading(g);
    atom_disabled_set(g->back, !g->nav.nhistory);
    atom_disabled_set(g->forward, !g->nav.nforward);
    status(g, g->nav.msg);
    atom_visible_set(g->exercise, g->nav.active_sandbox != 0);
    track_section(g);
    if (!g->resizing)
        atom_focus(g->nav.active_sandbox ? g->input : g->reader);
    return true;
}

static void refresh(struct guide *g)
{
    if (!show_page(g)) atom_quit(1);
}

static bool table_overflows(const struct guide *g, int columns)
{
    for (size_t i = 0; i < g->article.blocks.count; i++) {
        struct tam_render_block b = g->article.blocks.items[i];
        if (b.kind != TAM_RENDER_BLOCK_TABLE) continue;
        const char *end = g->article.data + b.end;
        for (const char *p = g->article.data + b.start; p < end;) {
            const char *line_end = memchr(p, '\n', (size_t)(end - p));
            if (!line_end) line_end = end;
            if (tam_uni_str_width(p, (size_t)(line_end - p)) > columns) return true;
            p = line_end == end ? end : line_end + 1;
        }
    }
    return false;
}

static void resize_article(void *data)
{
    struct guide *g = data;
    g->reflow_pending = false;
    if (content_width(&g->nav) != g->columns) {
        moved(g->reader, g);
        g->nav.width = g->columns + 1;
        pager_reflow(&g->nav, g->columns);
        g->resizing = true;
        refresh(g);
        g->resizing = false;
    }
    if (g->spread && table_overflows(g, g->columns)) {
        g->blocked_width = g->width;
        reading_flow(g);
    }
}

static void columns_changed(void *data, int columns)
{
    struct guide *g = data;
    g->columns = columns > 22 ? columns : 22;
    if (!g->reflow_pending)
        g->reflow_pending = atom_loop_defer(atom_main_loop(), resize_article, g) == 0;
}

static void open_lookup(struct guide *g, const char *route, const char *hint)
{
    if (route && !strcmp(route, "tam:search?query=") && !strcmp(hint, "Search Guide")) {
        atom_find_bar_close(g->findbar);
        atom_focus(g->entry);
        return;
    }
    if (g->rail_open) toggle_contents(NULL, g);
    g->match = -1;
    g->lookup = route;
    atom_find_bar_open(g->findbar, hint, "", !route);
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
        status(g, g->nav.msg);
    } else if (!strcmp(target, "tam:go") || !strcmp(target, "tam:start")) {
        const char *argv[] = {"tam-menu", "summon", "start", NULL};
        if (tam_spawn_detached(argv) != 0) status(g, "Could not open Go");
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
    track_section(g);
    return true;
}

static void submit(struct guide *g, const char *route, const char *query)
{
    if (!query || !*query) return;
    char *encoded = tam_query_encode(query), *target = NULL;
    if (encoded && asprintf(&target, "%s%s", route, encoded) >= 0) {
        visit(g, target);
        free(target);
    }
    free(encoded);
}

static void lookup(atom_widget *widget, void *data)
{
    struct guide *g = data;
    atom_find_bar_close(g->findbar);
    submit(g, "tam:search?query=", atom_entry_text_get(widget));
}

static void match_page(struct guide *g, const char *query, bool reverse)
{
    if (!query || !*query || !g->article.len) return;
    const char *text = g->article.data, *hit = NULL;
    if (reverse) {
        const char *last = NULL;
        for (const char *p = text; (p = strcasestr(p, query)); p++) {
            last = p;
            if (p - text < g->match) hit = p;
        }
        if (!hit) hit = last;
    } else {
        hit = strcasestr(text + g->match + 1, query);
        if (!hit) hit = strcasestr(text, query);
    }
    atom_find_bar_note_set(g->findbar, hit ? "" : "No match");
    if (!hit) {
        atom_reader_selection_set(g->reader, 0, 0);
        return;
    }
    g->match = hit - text;
    atom_reader_selection_set(g->reader, g->match, g->match + (off_t)strlen(query));
    atom_reader_top_set(g->reader, atom_reader_align(g->reader, g->match));
    track_section(g);
}

static void find_step(atom_widget *bar, bool reverse, void *data)
{
    match_page(data, atom_find_bar_text_get(bar), reverse);
}

static void find_changed(atom_widget *bar, const char *text, void *data)
{
    (void)text;
    struct guide *g = data;
    g->match = -1;
    atom_find_bar_note_set(bar, "");
    atom_reader_selection_set(g->reader, 0, 0);
}

static void find_done(atom_widget *bar, const char *text, void *data)
{
    struct guide *g = data;
    if (!text) {
        find_changed(bar, "", data);
        atom_focus(g->reader);
    } else if (g->lookup) {
        atom_find_bar_close(bar);
        submit(g, g->lookup, text);
    } else match_page(g, text, false);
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

static void apply_level(struct guide *, unsigned char);

static bool guide_key(atom_widget *win, uint32_t code, unsigned mods,
                      const char *keysym, bool pressed, void *data)
{
    (void)win;
    struct guide *g = data;
    if (!pressed) return false;
    if (code == ATOM_KEY_TAB && !(mods & ~ATOM_MOD_SHIFT) && atom_focused(g->reader))
        return select_link(g, (mods & ATOM_MOD_SHIFT) != 0);
    if (mods) return false;
    if (code == ATOM_KEY_ESC && atom_find_bar_is_open(g->findbar)) return false;
    if (atom_focused(g->reader) && keysym && keysym[0] >= '0' && keysym[0] <= '3' && !keysym[1]) {
        apply_level(g, (unsigned char)keysym[0]);
        return true;
    }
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
    if (*atom_entry_text_get(g->entry)) lookup(g->entry, g);
    else atom_focus(g->entry);
}

static void apply_level(struct guide *g, unsigned char key)
{
    if (key == '0' + tam_level_number(g->nav.lens)) return;
    moved(g->reader, g);
    if (g->nav.active_sandbox) pager_exit_sandbox(&g->nav);
    set_lens(&g->nav, key);
    if (!strncmp(g->nav.msg, "Level ", 6)) g->nav.msg[0] = 0;
    refresh(g);
}

static void level(atom_widget *w, void *data)
{
    apply_level(data, (unsigned char)(intptr_t)atom_data_get(w));
}

static void zoom(struct guide *g, int delta)
{
    atom_reader_zoom_set(g->reader, delta ? atom_reader_zoom_get(g->reader) + delta : 100);
    g->blocked_width = 0;
    reading_flow(g);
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

static void choose_level(atom_widget *widget, void *data)
{
    size_t index = atom_dropdown_selected_get(widget);
    if (index < 4) {
        struct guide *g = data;
        apply_level(g, (unsigned char)('0' + index));
        atom_focus(widget);
    }
}

static void close_level_help(atom_widget *widget, void *data)
{
    (void)widget;
    struct guide *g = data;
    atom_dialog_close(g->dialog, true);
}

static void breadcrumb(struct guide *g)
{
    atom_del(g->breadcrumb_content);
    g->breadcrumb_content = atom_box_add(g->breadcrumb, ATOM_HORIZONTAL);
    atom_box_padding_set(g->breadcrumb_content, 0);
    atom_box_spacing_set(g->breadcrumb_content, 2);
    atom_expand(g->breadcrumb_content, 1, 0);
    const tam_line_t *path = &g->nav.doc->location;
    size_t shown = 0;
    for (size_t i = 0; i < path->nspans; i++) {
        const tam_span_t *span = &path->spans[i];
        if (!strcmp(span->text, " > ")) continue;
        if (g->width < 740 && i > 0 && i + 1 < path->nspans &&
            (g->width < 550 || i + 3 < path->nspans)) continue;
        if (shown++) atom_style(atom_label_add(g->breadcrumb_content, "›"), "muted");
        if (span->href) {
            atom_widget *link = button(g->breadcrumb_content, span->text, section, g);
            atom_style(link, "crumb");
            atom_data_set(link, span->href);
            atom_tooltip_set(link, span->text);
        } else {
            const char *title = span->text + strspn(span->text, " \t");
            if (i && (*title == '>' || *title == '/')) {
                title++;
                title += strspn(title, " \t");
            }
            atom_widget *label = atom_label_add(g->breadcrumb_content, title);
            atom_style(label, "here");
            atom_expand(label, 1, 0);
            atom_tooltip_set(label, title);
        }
    }
}

static void level_help(atom_widget *w, void *data)
{
    (void)w;
    struct guide *g = data;
    g->dialog = atom_dialog_add(g->win, 400, NULL, NULL);
    if (!g->dialog) return;
    atom_style(atom_label_add(g->dialog, "Reading level"), "title");
    atom_label_wrap_set(atom_label_add(g->dialog,
        "Your choice applies across the Guide. Shared text always stays visible."), true);
    const char *choices[] = {
        "All · Show the whole page",
        "Novice · Start with the basics",
        "Learner · Work through examples and practice",
        "Expert · Read technical details and reference material"
    };
    for (size_t i = 0; i < 4; i++)
        atom_label_wrap_set(atom_label_add(g->dialog, choices[i]), true);
    atom_widget *done = button(g->dialog, "Done", close_level_help, g);
    atom_dialog_open(g->dialog, done);
}

static atom_widget *flat(atom_widget *bar, const char *label, const char *hint,
                         atom_cb cb, struct guide *g)
{
    atom_widget *b = button(bar, label, cb, g);
    atom_style(b, "tool");
    atom_tooltip_set(b, hint);
    return b;
}

static atom_widget *row(atom_widget *parent, int padding)
{
    atom_widget *box = atom_box_add(parent, ATOM_HORIZONTAL);
    atom_box_padding_set(box, padding);
    atom_box_spacing_set(box, 4);
    return box;
}

/* Meta+G, and g where nothing is being typed, open the Guide's own help. */
static void show_guide(void *data)
{
    help(NULL, data);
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

    /* Wide windows start with two columns. */
    g->prefer_spread = true;
    atom_style(g->win, "flush");
    atom_widget *box = atom_box_add(g->win, ATOM_VERTICAL);
    atom_expand(box, 1, 1);
    atom_box_padding_set(box, 0);
    atom_box_spacing_set(box, 0);
    g->header = atom_win_header_add(box, "tam", TAM_COMMAND_VERSION);
    atom_widget *bar = row(box, 8);
    g->back = flat(bar, "←", "Back", back, g);
    g->forward = flat(bar, "→", "Forward", forward, g);
    atom_style(g->back, "arrow");
    atom_style(g->forward, "arrow");
    g->home = flat(bar, "⌂  Home", "Guide home", home, g);
    atom_separator_add(bar);
    g->bars[0] = row(bar, 0);
    atom_expand(g->bars[0], 1, 0);
    atom_widget *space = atom_label_add(bar, "");
    atom_expand(space, 3, 0);
    g->bars[1] = row(box, 8);
    atom_visible_set(g->bars[1], false);
    for (int i = 0; i < 2; i++) {
        g->fields[i] = atom_entry_add(g->bars[i]);
        atom_expand(g->fields[i], 1, 0);
        atom_style(g->fields[i], "search");
        atom_entry_placeholder_set(g->fields[i], "Topic, command, or keyword");
        atom_on(g->fields[i], ATOM_ACTIVATED, lookup, g);
        atom_style(button(g->bars[i], "Search Guide", search, g), "accent");
    }
    g->entry = g->fields[0];

    atom_widget *reading = row(box, 8);
    atom_box_spacing_set(reading, 10);
    g->toggle = button(reading, "☰  Contents", toggle_contents, g);
    atom_style(g->toggle, "seg-on");
    g->breadcrumb = row(reading, 0);
    atom_expand(g->breadcrumb, 1, 0);
    const char *levels[] = {"All", "Novice", "Learner", "Expert"};
    for (size_t i = 0; i < 2; i++) {
        g->settings[i] = i ? row(box, 8) : row(reading, 0);
        if (i) atom_expand(atom_label_add(g->settings[i], ""), 1, 0);
        flat(g->settings[i], "Reading level (?)", "About reading levels", level_help, g);
        g->lens[i] = atom_dropdown_add(g->settings[i], levels, 4);
        atom_on(g->lens[i], ATOM_SELECTED, choose_level, g);
    }
    g->flow = row(g->settings[0], 0);
    atom_separator_add(g->flow);
    atom_style(atom_label_add(g->flow, "Columns"), "muted");
    atom_widget *segment = row(g->flow, 3);
    atom_style(segment, "segment");
    atom_box_spacing_set(segment, 2);
    g->column_choice[0] = button(segment, "▌ One", toggle_flow, g);
    g->column_choice[1] = button(segment, "▌▌ Two", toggle_flow, g);
    atom_separator_add(box);
    atom_widget *body = row(box, 0);
    atom_expand(body, 1, 1);
    g->rail = atom_scroller_add(body);
    atom_min_size(g->rail, 248, 0);
    atom_scroller_keyboard_set(g->rail, true);
    atom_style(g->rail, "rail");
    g->contents = atom_box_add(g->rail, ATOM_VERTICAL);
    atom_style(g->contents, "rail");
    atom_expand(g->contents, 1, 1);
    atom_box_padding_set(g->contents, 12);
    atom_box_spacing_set(g->contents, 4);
    atom_style(atom_label_add(g->contents, "GUIDE CONTENTS"), "eyebrow");
    const char *sections[] = {"Welcome", "Browse subjects", "Learning paths", "Glossary"};
    const char *routes[] = {"welcome.html", "tam:hubs", "tam:paths", "glossary/index.html"};
    for (size_t i = 0; i < sizeof(sections) / sizeof(*sections); i++) {
        atom_widget *item = button(g->contents, sections[i], section, g);
        g->sections[i] = item;
        if (!i) g->first_section = item;
        atom_align(item, ATOM_FILL, ATOM_START);
        atom_data_set(item, (void *)routes[i]);
    }
    g->panel = atom_box_add(body, ATOM_VERTICAL);
    atom_expand(g->panel, 1, 1);
    atom_box_padding_set(g->panel, 0);
    atom_box_spacing_set(g->panel, 0);
    g->banner = row(g->panel, 8);
    g->banner_inset = atom_label_add(g->banner, "");
    g->notice = atom_label_add(g->banner, "");
    atom_style(g->notice, "muted");
    atom_label_wrap_set(g->notice, true);
    atom_expand(g->notice, 1, 0);
    g->all = button(g->banner, "Show all", level, g);
    atom_data_set(g->all, (void *)(intptr_t)'0');
    g->banner_rule = atom_separator_add(g->panel);
    struct atom_find_bar_model prompt = {.done = find_done, .step = find_step,
        .changed = find_changed, .data = g};
    g->findbar = atom_find_bar_add(g->panel, &prompt);
    const struct atom_reader_model model = {
        .read = read_article, .size = article_size, .click = clicked,
        .columns = columns_changed, .illustration = tree, .data = g
    };
    g->reader = atom_reader_add(g->panel, &model);
    atom_style(g->reader, "guide");
    atom_expand(g->reader, 1, 1);
    atom_on(g->reader, ATOM_CHANGED, moved, g);
    g->exercise = atom_box_add(box, ATOM_HORIZONTAL);
    g->input = atom_entry_add(g->exercise);
    atom_expand(g->input, 1, 0);
    atom_entry_placeholder_set(g->input, "Practice command");
    atom_on(g->input, ATOM_ACTIVATED, exercise_input, g);
    button(g->exercise, "Close exercise", end_exercise, g);
    atom_separator_add(box);
    g->status = atom_status_add(box);
    atom_win_prepare_layout_set(g->win, layout, g);
    atom_win_key_filter_set(g->win, guide_key, g);
    atom_guide_bind(g->win, show_guide, g);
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
    free(g->items);
    tam_render_buf_free(&g->article);
    free(g->rows);
    free(g->pending_url);
    free(g->heading);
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
