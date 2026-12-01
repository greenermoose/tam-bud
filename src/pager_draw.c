#include <tam.h>
#include <tam_uni.h>

#include "address.h"
#include "depth.h"
#include "display.h"
#include "external.h"
#include "pager.h"
#include "pager_screen.h"
#include "render.h"
#include "terminal.h"
#include "version.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "pager_int.h"
#include "num.h"

static void outn(const char *s, size_t n);
static void emit_location_line(pager_t *st, int width, const linkref_t *sel);
static void emit_attention(int enabled);
static void emit_reset(int is_attention);
static void emit_search_style(int type);
static int column_band(const pager_t *st, int *start, int *end);
static void emit_band_padding(const pager_t *st, int col, int width);
static int emit_style(const tam_span_t *sp, int is_sel);
static int link_space_is_interior(const char *text, size_t len, size_t offset);
static void emit_line(const tam_line_t *line, int width,
               const linkref_t *sel, size_t line_idx,
               const pager_t *st);
static size_t status_byte_limit(const char *s, int max_cols);
static const char *hyperlink_target(const tam_span_t *sp);
static void emit_hyperlink(const tam_span_t *sp, int open);
static void pager_address(const pager_t *st, char *out, size_t cap);
static int status_row(const pager_t *st);
static void format_revision_tail(const char *text, int max_cols,
                                 const char **prefix_out,
                                 const char **shown_out);
static void build_status_line(const pager_t *st, const linkref_t *sel,
                              int width, char *out, size_t cap,
                              int *link_destination);
static void emit_footer2(const char *left, const char *rev_prefix,
                         const char *rev_shown, int width);

int tam_terminal_width(void)
{
    struct winsize ws;
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0) {
        g_last_width = ws.ws_col;
        return g_last_width;
    }
    const char *c = getenv("COLUMNS");
    if (c != NULL) {
        int v = (int)num_field(c, 0);
        if (v > 0) {
            g_last_width = v;
            return g_last_width;
        }
    }
    return g_last_width;
}

int terminal_height(void)
{
    struct winsize ws;
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_row > 0) {
        g_last_height = ws.ws_row;
        return g_last_height;
    }
    return g_last_height;
}

void out(const char *s)
{
    if (s == NULL) return;
    size_t n = strlen(s);
    if (g_capture != NULL) (void)tam_tbuf_append(g_capture, s, n);
    else if (g_term != NULL) {
        tam_tbuf_t b = {0};
        (void)tam_tbuf_append(&b, s, n);
        (void)tam_terminal_write(g_term, &b);
        tam_tbuf_free(&b);
    }
}

static void outn(const char *s, size_t n)
{
    if (n == 0) return;
    if (g_capture != NULL) (void)tam_tbuf_append(g_capture, s, n);
    else if (g_term != NULL) {
        tam_tbuf_t b = {0};
        (void)tam_tbuf_append(&b, s, n);
        (void)tam_terminal_write(g_term, &b);
        tam_tbuf_free(&b);
    }
}

/* The status line gets the third-from-bottom row, just above the two footer
 * rows. A very short terminal drops it so the page keeps at least one line. */
static int status_row(const pager_t *st)
{
    return st != NULL && st->height >= 5;
}

int content_rows(const pager_t *st)
{
    if (st->height <= 1) return 1;
    if (st->height == 2) return 1;
    if (st->height == 3) return 1;
    int rows = st->height - 3; /* Location row plus two footer rows. */
    /* The status line uses the location row's spare slot when the page has no
     * breadcrumb; otherwise it costs one page row. */
    if (status_row(st) && st->height > 2 && st->doc->location.nspans > 0)
        rows--;
    return rows > 0 ? rows : 1;
}

int content_width(const pager_t *st)
{
    int width = st->width > 1 ? st->width - 1 : 1;
    if (g_term != NULL && g_term->gutter && width > 1) width--;
    return width;
}

static int breadcrumb_attention(const pager_t *st)
{
    return st != NULL && st->doc != NULL && st->height > 2 &&
           st->doc->location.nspans > 0 && breadcrumb_focused(st);
}

static void emit_location_line(pager_t *st, int width, const linkref_t *sel)
{
    int attention = breadcrumb_attention(st);
    int col = 0;
    if (attention) emit_attention(1);
    for (size_t i = 0; i < st->doc->location.nspans && col < width; i++) {
        const tam_span_t *sp = &st->doc->location.spans[i];
        const char *text = sp->text ? sp->text : "";
        size_t bytes = status_byte_limit(text, width - col);
        if (bytes == 0) break;
        int selected = sel != NULL && sel->header && sel->span == sp;
        int styled = emit_style(sp, selected);
        outn(text, bytes);
        if (styled || sp->href != NULL) emit_reset(attention);
        col += (int)tam_cells_width(text, bytes);
    }
    if (attention) {
        emit_attention(1);
        while (col < width) {
            outn(" ", 1);
            col++;
        }
        emit_reset(0);
    }
}

/* Shorten a revision stamp to fit within max_cols, keeping the newest words
 * after a leading ellipsis, or the tail characters when no whole word fits. */
static void format_revision_tail(const char *text, int max_cols,
                                 const char **prefix_out,
                                 const char **shown_out)
{
    const char *shown = text;
    const char *prefix = "";
    if ((int)tam_cells_width(text, strlen(text)) > max_cols) {
        int found = 0;
        for (const char *tail = text; *tail != '\0'; ) {
            const char *space = strchr(tail, ' ');
            if (space == NULL) break;
            tail = space + 1;
            /* One column for the ellipsis, one for its space. */
            if ((int)tam_cells_width(tail, strlen(tail)) + 2 <= max_cols) {
                shown = tail;
                prefix = "\xe2\x80\xa6 ";
                found = 1;
                break;
            }
        }
        if (!found) {
            while (shown[0] != '\0' &&
                   (int)tam_cells_width(shown, strlen(shown)) > max_cols) {
                uint32_t cp;
                size_t n = tam_utf8_decode(shown, strlen(shown), &cp);
                shown += n > 0 ? n : 1;
            }
        }
    }
    *prefix_out = prefix;
    *shown_out = shown;
}

static void build_status_line(const pager_t *st, const linkref_t *sel,
                              int width, char *out, size_t cap,
                              int *link_destination)
{
    out[0] = '\0';
    if (link_destination != NULL) *link_destination = 0;
    if (st->active_sandbox) {
        snprintf(out, cap, "Playing in sandbox -- Esc to close");
    } else if (st->show_address) {
        char addr[256];
        pager_address(st, addr, sizeof(addr));
        snprintf(out, cap, "Path = %s", addr);
    } else if (st->msg[0] != '\0') {
        snprintf(out, cap, "[%s]", st->msg);
    } else if (st->pending_external != NULL) {
        snprintf(out, cap, "-> %s", st->pending_external);
    } else if (sel != NULL && sel->href != NULL) {
        if (link_destination != NULL) *link_destination = 1;
        /* The destination always shows; a long link label gives way,
         * shortened with "..." to the columns the destination leaves. */
        const char *lt = (sel->span != NULL && sel->span->text != NULL)
                             ? sel->span->text : "";
        int room = width - 4 - (int)tam_cells_width(sel->href, strlen(sel->href));
        size_t lt_len = strlen(lt);
        const char *more = "";
        if ((int)tam_cells_width(lt, lt_len) > room) {
            lt_len = room > 3 ? status_byte_limit(lt, room - 3) : 0;
            more = lt_len > 0 ? "..." : "";
        }
        size_t max_lt = cap > strlen(sel->href) + 8
                            ? cap - strlen(sel->href) - 8 : 0;
        if (lt_len > max_lt) {
            lt_len = max_lt;
            while (lt_len > 0 && ((unsigned char)lt[lt_len] & 0xC0) == 0x80)
                lt_len--;
            more = lt_len > 0 ? "..." : "";
        }
        snprintf(out, cap, "%.*s%s%s-> %s", (int)lt_len, lt,
                 more, lt_len > 0 ? " " : "", sel->href);
    }
}

static void emit_footer2(const char *left, const char *rev_prefix,
                         const char *rev_shown, int width)
{
    emit_attention(1);
    size_t slen = status_byte_limit(left, width);
    outn(left, slen);
    if (rev_shown != NULL && rev_shown[0] != '\0') {
        int left_w = (int)tam_cells_width(left, slen);
        int rev_w = (int)tam_cells_width(rev_prefix, strlen(rev_prefix)) +
                    (int)tam_cells_width(rev_shown, strlen(rev_shown));
        int pad = width - left_w - rev_w;
        for (int i = 0; i < pad; i++) outn(" ", 1);
        if (g_term != NULL && g_term->dim != NULL &&
            (g_term->ncv < 0 || !(g_term->ncv & 16))) {
            (void)tam_terminal_cap(g_term, g_capture, g_term->dim, 0, 0);
        }
        outn(rev_prefix, strlen(rev_prefix));
        outn(rev_shown, strlen(rev_shown));
    }
    emit_reset(0);
}

static void emit_attention(int enabled)
{
    g_attention = enabled;
    if (g_term == NULL) return;
    if (enabled && g_term->colors >= 256 && g_term->use_color) {
        (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 15, 0);
        (void)tam_terminal_cap(g_term, g_capture, g_term->setab, 236, 0);
    } else if (enabled && g_term->reverse) {
        (void)tam_terminal_cap(g_term, g_capture,
                              g_term->rev != NULL ? g_term->rev : g_term->smso,
                              0, 0);
    }
}

static void emit_reset(int is_attention)
{
    if (g_term != NULL) (void)tam_terminal_cap(g_term, g_capture, g_term->sgr0, 0, 0);
    emit_attention(is_attention);
}

static void emit_search_style(int type)
{
    if (g_term == NULL || type == 0) return;
    if (type == 2 && (g_term->ncv < 0 || !(g_term->ncv & 32)))
        (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
    if (g_term->ncv < 0 || !(g_term->ncv & 2))
        (void)tam_terminal_cap(g_term, g_capture, g_term->underline, 0, 0);
}

/* The attention column is as wide as the caught link and spans every content
 * row. Columns are content-relative, so the gutter is subtracted. */
static int column_band(const pager_t *st, int *start, int *end)
{
    const linkref_t *sel = st != NULL && st->column_active ? selected_link(st) : NULL;
    if (sel == NULL) return 0;
    int gutter = g_term != NULL && g_term->gutter ? 1 : 0;
    *start = sel->col_start - gutter;
    *end = sel->col_end - gutter;
    if (*start < 0) *start = 0;
    if (*end <= *start) *end = *start + 1;
    return 1;
}

static void emit_band_padding(const pager_t *st, int col, int width)
{
    int start, end;
    if (!column_band(st, &start, &end) || col >= end) return;
    while (col < start && col < width) {
        outn(" ", 1);
        col++;
    }
    emit_attention(1);
    while (col < end && col < width) {
        outn(" ", 1);
        col++;
    }
    emit_reset(0);
}

static int emit_style(const tam_span_t *sp, int is_sel)
{
    if (sp->href != NULL) {
        if (is_sel) {
            if (g_term != NULL) {
                if (g_term->ncv < 0 || !(g_term->ncv & 32))
                    (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
                const char *reverse = g_term->rev != NULL ? g_term->rev : g_term->smso;
                if (reverse != NULL)
                    (void)tam_terminal_cap(g_term, g_capture, reverse, 0, 0);
                else if (g_term->ncv < 0 || !(g_term->ncv & 2))
                    (void)tam_terminal_cap(g_term, g_capture, g_term->underline, 0, 0);
            }
        } else {
            if (g_term != NULL) {
                if (g_term->ncv < 0 || !(g_term->ncv & 2))
                    (void)tam_terminal_cap(g_term, g_capture, g_term->underline, 0, 0);
                else if (!g_attention && (g_term->ncv < 0 || !(g_term->ncv & 32)))
                    (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
                if (!g_attention && g_term->colors >= 8 && g_term->use_color)
                    (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 4, 0);
            }
        }
        return g_term != NULL;
    }
    if (sp->style & TAM_STYLE_HEADING) {
        if (g_term != NULL) {
            if (g_term->ncv < 0 || !(g_term->ncv & 32))
                (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
            if (!g_attention && g_term->colors >= 8 && g_term->use_color)
                (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 6, 0);
        }
        return g_term != NULL;
    }
    int styled = 0;
    if (sp->style & TAM_STYLE_BOLD) {
        if (g_term != NULL && (g_term->ncv < 0 || !(g_term->ncv & 32)))
            (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
        styled = 1;
    }
    if (sp->style & TAM_STYLE_DIM) {
        /* Dim text on the attention line's background would be hard to read. */
        if (g_term != NULL && !g_attention && (g_term->ncv < 0 || !(g_term->ncv & 16)))
            (void)tam_terminal_cap(g_term, g_capture, g_term->dim, 0, 0);
        styled = 1;
    }
    if (sp->style & TAM_STYLE_ITALIC) {
        if (g_term != NULL && g_term->italic != NULL) {
            (void)tam_terminal_cap(g_term, g_capture, g_term->italic, 0, 0);
            styled = 1;
        }
    }
    if (sp->style & TAM_STYLE_CODE) {
        if (g_term != NULL && !g_attention && g_term->colors >= 8 && g_term->use_color)
            (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 3, 0);
        styled = 1;
    }
    if (sp->style & TAM_STYLE_SB_BG) {
        if (g_term != NULL && !g_attention && g_term->use_color) {
            if (g_term->colors >= 256) {
                (void)tam_terminal_cap(g_term, g_capture, g_term->setab, 234, 0);
                int fg = 250;
                if (sp->style & TAM_STYLE_SB_FLAG) fg = 81;
                else if (sp->style & TAM_STYLE_SB_CMD) fg = 221;
                else if (sp->style & TAM_STYLE_SB_OP) fg = 214;
                else if (sp->style & TAM_STYLE_SB_VAR) fg = 183;
                else if (sp->style & TAM_STYLE_SB_PATH) fg = 114;
                else if (sp->style & TAM_STYLE_SB_USER) fg = 230;
                else if (sp->style & TAM_STYLE_SB_ERR) fg = 210;
                else if (sp->style & TAM_STYLE_SB_HINT) fg = 150;
                else if (sp->style & TAM_STYLE_SB_BORDER) fg = 110;
                else if (sp->style & TAM_STYLE_LINK) fg = 117;
                else if (sp->style & TAM_STYLE_SB_COMP) fg = 250;
                (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, fg, 0);
            } else if (g_term->colors >= 8) {
                int fg = 7;
                if (sp->style & TAM_STYLE_SB_FLAG) fg = 6;
                else if (sp->style & (TAM_STYLE_SB_CMD | TAM_STYLE_SB_OP)) fg = 3;
                else if (sp->style & (TAM_STYLE_SB_PATH | TAM_STYLE_SB_HINT)) fg = 2;
                else if (sp->style & TAM_STYLE_SB_ERR) fg = 1;
                else if (sp->style & TAM_STYLE_SB_VAR) fg = 5;
                else if (sp->style & TAM_STYLE_SB_BORDER) fg = 4;
                else if (sp->style & TAM_STYLE_LINK) fg = 6;
                (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, fg, 0);
            }
        }
        if (g_term != NULL && (sp->style & (TAM_STYLE_SB_FLAG | TAM_STYLE_SB_CMD |
                                            TAM_STYLE_SB_OP)) &&
            (g_term->ncv < 0 || !(g_term->ncv & 32))) {
            (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
        }
        styled = 1;
    }
    if (sp->style & TAM_STYLE_LVL_0) {
        if (g_term != NULL && !g_attention && g_term->colors >= 8 && g_term->use_color)
            (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 6, 0);
        else if (g_term != NULL && (g_term->ncv < 0 || !(g_term->ncv & 32)))
            (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
        styled = 1;
    }
    if (sp->style & TAM_STYLE_LVL_1) {
        if (g_term != NULL && !g_attention && g_term->colors >= 8 && g_term->use_color)
            (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 2, 0);
        else if (g_term != NULL && (g_term->ncv < 0 || !(g_term->ncv & 32)))
            (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
        styled = 1;
    }
    if (sp->style & TAM_STYLE_LVL_2) {
        if (g_term != NULL && !g_attention && g_term->colors >= 8 && g_term->use_color)
            (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 3, 0);
        else if (g_term != NULL && (g_term->ncv < 0 || !(g_term->ncv & 32)))
            (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
        styled = 1;
    }
    if (sp->style & TAM_STYLE_LVL_3) {
        if (g_term != NULL && !g_attention && g_term->colors >= 8 && g_term->use_color)
            (void)tam_terminal_cap(g_term, g_capture, g_term->setaf, 5, 0);
        else if (g_term != NULL && (g_term->ncv < 0 || !(g_term->ncv & 32)))
            (void)tam_terminal_cap(g_term, g_capture, g_term->bold, 0, 0);
        styled = 1;
    }
    return styled;
}

static int link_space_is_interior(const char *text, size_t len, size_t offset)
{
    int has_text_before = 0;
    int has_text_after = 0;
    for (size_t i = offset; i > 0; i--) {
        if (!isspace((unsigned char)text[i - 1])) {
            has_text_before = 1;
            break;
        }
    }
    for (size_t i = offset + 1; i < len; i++) {
        if (!isspace((unsigned char)text[i])) {
            has_text_after = 1;
            break;
        }
    }
    return has_text_before && has_text_after;
}

/* An external link the terminal can open itself, as an OSC 8 hyperlink;
 * NULL for every other span. */
static const char *hyperlink_target(const tam_span_t *sp)
{
    if (g_term == NULL || !g_term->hyperlinks || sp->href == NULL ||
        tam_addr_kind(sp->href) != TAM_ADDR_EXTERNAL ||
        !tam_external_url_ok(sp->href)) return NULL;
    return sp->href;
}

/* Each span opens and closes its own hyperlink, so none runs past a row; the
 * link id joins the rows of a wrapped link into one. */
static void emit_hyperlink(const tam_span_t *sp, int open)
{
    char seq[64];
    if (!open) {
        outn("\033]8;;\033\\", 7);
        return;
    }
    if (sp->link_id > 0) snprintf(seq, sizeof(seq), "\033]8;id=tam%d;", sp->link_id);
    else snprintf(seq, sizeof(seq), "\033]8;;");
    outn(seq, strlen(seq));
    outn(sp->href, strlen(sp->href));
    outn("\033\\", 2);
}

static void emit_line(const tam_line_t *line, int width,
                      const linkref_t *sel, size_t line_idx,
                      const pager_t *st)
{
    int attention = st != NULL && !breadcrumb_attention(st) &&
                    (int)line_idx == st->cursor_line;
    int col = 0;
    size_t byte_pos = 0;
    size_t hit_first = 0;
    size_t hit_end = 0;
    if (st != NULL && st->nhits > 0) {
        while (hit_first < st->nhits && st->hits[hit_first].line_idx < line_idx)
            hit_first++;
        hit_end = hit_first;
        while (hit_end < st->nhits && st->hits[hit_end].line_idx == line_idx)
            hit_end++;
    }

    int band_start = 0, band_end = 0;
    int band = !attention && column_band(st, &band_start, &band_end);

    if (attention) emit_attention(1);
    int active_style = 0;
    int active_tint = attention;
    const tam_span_t *active_span = NULL;
    for (size_t j = 0; j < line->nspans && col < width; j++) {
        const tam_span_t *sp = &line->spans[j];
        const char *t = sp->text != NULL ? sp->text : "";
        size_t len = strlen(t);
        size_t off = 0;
        int is_link = sp->href != NULL;
        int hyperlink = hyperlink_target(sp) != NULL;
        int hyperlink_open = 0;
        int is_sel = 0;
        if (is_link && sel != NULL && !sel->header) {
            if (sp->link_id > 0 && sel->link_id > 0)
                is_sel = sp->link_id == sel->link_id;
            else if (sel->href != NULL)
                is_sel = strcmp(sp->href, sel->href) == 0;
        }
        while (off < len) {
            size_t char_start = off;
            size_t bytes = 0;
            wchar_t wc;
            int cells = 0;
            (void)tam_cells_next(t, len, &off, &bytes, &wc, &cells);
            if (cells > 0 && col + cells > width) break;
            size_t absolute = byte_pos + char_start;
            int hit = 0;
            for (size_t m = hit_first; m < hit_end; m++) {
                const search_hit_t *h = &st->hits[m];
                if (absolute >= h->byte_start && absolute < h->byte_end) {
                    hit = (int)m == st->cur_hit ? 2 : 1;
                    break;
                }
            }
            int link_space = is_link && isspace((unsigned char)t[char_start]);
            int interior_space = link_space &&
                link_space_is_interior(t, len, char_start);
            int span_style = !hit &&
                (sp->href != NULL ? (!link_space || interior_space)
                                  : sp->style != 0);
            int style_key = hit ? 2 + hit : span_style ? 1 : 0;
            int tint = attention || (band && col >= band_start && col < band_end);
            if (style_key != active_style || (style_key == 1 && active_span != sp) ||
                tint != active_tint) {
                if (active_style != 0 || tint != active_tint) emit_reset(tint);
                if (hit) emit_search_style(hit);
                else if (span_style) (void)emit_style(sp, is_sel);
                active_style = style_key;
                active_span = sp;
                active_tint = tint;
            }
            if (hyperlink && !hyperlink_open && !link_space) {
                emit_hyperlink(sp, 1);
                hyperlink_open = 1;
            }
            if (wc == 0xfffd) outn("?", 1);
            else outn(t + char_start, bytes);
            col += cells;
        }
        if (hyperlink_open) emit_hyperlink(sp, 0);
        byte_pos += len;
    }
    if (active_style != 0 || active_tint != attention) emit_reset(attention);
    if (attention) {
        emit_attention(1);
        while (col < width) {
            outn(" ", 1);
            col++;
        }
        emit_reset(0);
    } else if (band) {
        emit_band_padding(st, col, width);
    }
}

static size_t status_byte_limit(const char *s, int max_cols)
{
    if (max_cols <= 0) return 0;
    return tam_cells_prefix(s, strlen(s), (size_t)max_cols, NULL);
}

static void pager_address(const pager_t *st, char *out, size_t cap)
{
    char with_lens[600];
    if (st->cur_href != NULL && tam_addr_takes_lens(st->cur_href) &&
        tam_href_put_level(st->cur_href, st->lens, with_lens,
                           sizeof(with_lens))) {
        snprintf(out, cap, "%s%.240s",
                 tam_addr_kind(with_lens) == TAM_ADDR_GUIDE &&
                 !tam_addr_has_page_prefix(with_lens) ? "page:" : "", with_lens);
        return;
    }
    tam_addr_kind_t kind = tam_addr_kind(st->cur_href);
    if (kind == TAM_ADDR_NONE || kind == TAM_ADDR_STDIN) {
        snprintf(out, cap, "(standard input has no address)");
        return;
    }
    snprintf(out, cap, "%s%s", kind == TAM_ADDR_GUIDE &&
             !tam_addr_has_page_prefix(st->cur_href) ? "page:" : "", st->cur_href);
}

static void fit_sandbox_viewport(pager_t *st, int usable)
{
    int prompt = st->cursor_line;
    if (st->active_sandbox == 0 || prompt < 0 ||
        (size_t)prompt >= st->doc->nlines)
        return;

    const tam_line_t *lines = st->doc->lines;
    int id = st->active_sandbox;
    if (lines[prompt].sandbox_id != id || lines[prompt].sandbox_role != 3) return;

    int first = prompt, last = prompt;
    while (first > 0 && lines[first - 1].sandbox_id == id) first--;
    /* Leave the prompt visible even if the terminal only has room for one row. */
    while (last - prompt + 1 < usable && (size_t)(last + 1) < st->doc->nlines &&
           lines[last + 1].sandbox_id == id)
        last++;

    if (last - first + 1 <= usable && st->top > first) st->top = first;
    int min_top = last - usable + 1;
    if (st->top < min_top) st->top = min_top;
}

int draw(pager_t *st)
{
    st->width = tam_terminal_width();
    int h = terminal_height();
    st->height = h > 0 ? h : 24;
    pager_reflow(st, content_width(st));
    pager_ensure_sandboxes(st);
    if (g_term != NULL) {
        g_term->rows = st->height;
        g_term->cols = st->width;
    }

    int usable = content_rows(st);
    fit_sandbox_viewport(st, usable);
    int max_top = (int)st->doc->nlines - usable;
    if (max_top < 0) {
        max_top = 0;
    }
    if (st->top > max_top) {
        st->top = max_top;
    }
    if (st->top < 0) {
        st->top = 0;
    }

    const linkref_t *sel = selected_link(st);
    int paint_width = st->width > 1 ? st->width - 1 : 1;
    if (g_term != NULL && g_term->gutter && paint_width > 1) paint_width--;
    int nframe = st->height;
    tam_tbuf_t *frame = calloc((size_t)nframe, sizeof(*frame));
    if (frame == NULL) return -1;
    g_capture = NULL;
    int content_row = 0;
    int has_header = st->height > 2 && st->doc->location.nspans > 0;
    int bread_attention = breadcrumb_attention(st);
    if (has_header) {
        g_capture = &frame[0];
        if (g_term != NULL && g_term->gutter) {
            char marker = bread_attention ? '>' : ' ';
            outn(&marker, 1);
        }
        emit_location_line(st, paint_width, sel);
        content_row = 1;
    }
    for (int row = 0; row < usable; row++) {
        g_capture = &frame[content_row + row];
        int li = st->top + row;
        if (g_term != NULL && g_term->gutter) {
            char marker = (!bread_attention && li == st->cursor_line) ? '>' : ' ';
            outn(&marker, 1);
        }
        if (li < (int)st->doc->nlines) {
            emit_line(&st->doc->lines[li], paint_width, sel, (size_t)li, st);
        }
        if (li >= (int)st->doc->nlines && !bread_attention &&
            (int)li == st->cursor_line) {
            emit_attention(1);
            for (int c = 0; c < paint_width; c++) out(" ");
            emit_reset(0);
        } else if (li >= (int)st->doc->nlines) {
            emit_band_padding(st, 0, paint_width);
        }
    }

    if (status_row(st)) {
        char status_line[512];
        int link_destination = 0;
        build_status_line(st, sel, paint_width, status_line, sizeof(status_line),
                          &link_destination);
        g_capture = &frame[st->height - 3];
        emit_attention(1);
        if (link_destination) {
            /* A destination gets the selected link's own styling, so its
             * background matches the highlighted link on the page. */
            char href_marker = 0; /* emit_style only tests href for non-NULL. */
            tam_span_t link = {0};
            link.href = &href_marker;
            (void)emit_style(&link, 1);
        }
        size_t slen = status_byte_limit(status_line, paint_width);
        outn(status_line, slen);
        emit_reset(0);
    }

    char footer2[512] = {0};
    char footer1[512] = {0};
    size_t lens_digit = (size_t)-1; /* byte of the lens digit to underline */
    int max_cols = paint_width;

    /* Compute the attention line label, range and totals (shared by both
     * footers' first field). */
    const char *title = st->doc->title ? st->doc->title : "tam";
    int lead = (int)st->doc->nlead;
    int total = (int)st->doc->nlines - lead;
    if (st->doc->nlines == 1 && st->doc->lines[0].nspans == 0) {
        total = 0;
    }
    int first = st->top < lead ? 1 : st->top - lead + 1;
    int last = st->top + usable - lead;
    if (last > total) last = total;
    if (total <= 0 || last < first) first = last = 0;

    char line_label[16];
    if (breadcrumb_focused(st))
        snprintf(line_label, sizeof(line_label), "La");
    else if (st->cursor_line < lead)
        snprintf(line_label, sizeof(line_label), "L%c",
                 st->cursor_line < 25 ? 'b' + st->cursor_line : 'z');
    else
        snprintf(line_label, sizeof(line_label), "L%d",
                 st->cursor_line - lead + 1);

    /* F2: title | attention line + range, with Rev N Last updated ... right-aligned. */
    char range_part[96];
    snprintf(range_part, sizeof(range_part), "%s %d-%d/%d",
             line_label, first, last, total < 0 ? 0 : total);
    const char *rev = (st->doc->revision != NULL && st->doc->revision[0] != '\0')
                          ? st->doc->revision : NULL;
    int rev_full_w = rev != NULL ? (int)tam_cells_width(rev, strlen(rev)) : 0;
    int title_w = (int)tam_cells_width(title, strlen(title));
    int range_w = (int)tam_cells_width(range_part, strlen(range_part));
    int rev_reserve = rev != NULL ? rev_full_w + 2 : 0;
    /* The line and range always show; a narrow row drops the title. */
    if (title_w + 3 + range_w + rev_reserve <= max_cols)
        snprintf(footer2, sizeof(footer2), "%s | %s", title, range_part);
    else
        snprintf(footer2, sizeof(footer2), "%s", range_part);
    const char *rev_prefix = "";
    const char *rev_shown = "";
    if (rev != NULL) {
        int used = (int)tam_cells_width(footer2, strlen(footer2));
        int avail = max_cols - used - 2;
        if (avail >= 4)
            format_revision_tail(rev, avail, &rev_prefix, &rev_shown);
    }

    /* F1: keys + lens digits + version. */
    int lens_number = tam_level_number(st->lens);
    int underline = g_term != NULL && g_term->underline != NULL &&
                    (g_term->ncv < 0 || !(g_term->ncv & 2));
    char lens_part[96] = {0};
    size_t digit_at = 0;
    for (int i = 0; i <= 3; i++) {
        char digit[4];
        snprintf(digit, sizeof(digit), i == lens_number && !underline ? "[%d]" : "%d", i);
        if (i == lens_number)
            digit_at = strlen(lens_part) + (underline ? 0 : 1);
        strncat(lens_part, digit, sizeof(lens_part) - strlen(lens_part) - 1);
    }
    strncat(lens_part, " showing ", sizeof(lens_part) - strlen(lens_part) - 1);
    strncat(lens_part, tam_level_label(st->lens),
            sizeof(lens_part) - strlen(lens_part) - 1);
    strncat(lens_part, " text", sizeof(lens_part) - strlen(lens_part) - 1);
    if (st->doc->levels != 0 && st->lens != 0 && !(st->doc->levels & st->lens))
        strncat(lens_part, " (not on page)", sizeof(lens_part) - strlen(lens_part) - 1);

    static const char *const keys[] = {
        "asdf jkl; Navigate  [] Select links  g Guidance  q Quit", "g Guidance  q Quit"
    };
    int ver_w = (int)tam_cells_width(st->version, strlen(st->version));
    int lens_w = (int)tam_cells_width(lens_part, strlen(lens_part));
    int room = max_cols - lens_w - (ver_w > 0 ? ver_w + 2 : 0);
    const char *key_text = NULL;
    for (size_t k = 0; k < sizeof(keys) / sizeof(keys[0]) && key_text == NULL; k++)
        if ((int)tam_cells_width(keys[k], strlen(keys[k])) + 3 <= room)
            key_text = keys[k];

    if (key_text != NULL) {
        snprintf(footer1, sizeof(footer1), "%s | ", key_text);
        lens_digit = strlen(footer1) + digit_at;
        strncat(footer1, lens_part, sizeof(footer1) - strlen(footer1) - 1);
    } else {
        snprintf(footer1, sizeof(footer1), "%s", lens_part);
        lens_digit = digit_at;
    }
    if (ver_w > 0) {
        int used = (int)tam_cells_width(footer1, strlen(footer1));
        int pad = max_cols - used - ver_w;
        if (pad < 2) pad = 2;
        for (int i = 0; i < pad && strlen(footer1) + 1 < sizeof(footer1); i++)
            strncat(footer1, " ", sizeof(footer1) - strlen(footer1) - 1);
        strncat(footer1, st->version, sizeof(footer1) - strlen(footer1) - 1);
    }

    if (st->height >= 3) {
        g_capture = &frame[st->height - 2];
        emit_footer2(footer2, rev_prefix, rev_shown, paint_width);

        g_capture = &frame[st->height - 1];
        emit_attention(1);
        size_t slen = status_byte_limit(footer1, paint_width);
        if (lens_digit < slen && g_term != NULL && g_term->underline != NULL &&
            (g_term->ncv < 0 || !(g_term->ncv & 2))) {
            outn(footer1, lens_digit);
            (void)tam_terminal_cap(g_term, g_capture, g_term->underline, 0, 0);
            outn(footer1 + lens_digit, 1);
            emit_reset(0);
            emit_attention(1);
            outn(footer1 + lens_digit + 1, slen - lens_digit - 1);
            emit_reset(0);
        } else {
            outn(footer1, slen);
            emit_reset(0);
        }
    } else if (st->height == 2) {
        g_capture = &frame[1];
        emit_footer2(footer2, rev_prefix, rev_shown, paint_width);
    }
    g_capture = NULL;
    int cursor_row = -1, cursor_col = 0;
    if (st->active_sandbox && st->cursor_line >= st->top &&
        st->cursor_line - st->top < usable &&
        (size_t)st->cursor_line < st->doc->nlines) {
        const tam_line_t *line = &st->doc->lines[st->cursor_line];
        if (line->sandbox_id == st->active_sandbox && line->sandbox_role == 3) {
            cursor_row = content_row + st->cursor_line - st->top;
            cursor_col = line->sandbox_cursor_col;
            if (cursor_col >= paint_width) cursor_col = paint_width - 1;
            if (g_term->gutter) cursor_col++;
        }
    }
    int rc = tam_reader_screen_update(&g_screen, frame, nframe, paint_width,
                                     cursor_row, cursor_col);
    for (int i = 0; i < nframe; i++) tam_tbuf_free(&frame[i]);
    free(frame);
    if (rc < 0) {
        g_stop = 1;
        return -1;
    }
    return 0;
}
