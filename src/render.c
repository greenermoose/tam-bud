#include <tam.h>
#include <tam_render.h>
#include <tam_uni.h>

#include "address.h"
#include "display.h"
#include "external.h"
#include "html_scan.h"
#include "num.h"
#include "render.h"
#include "guide_window.h"

#include <ctype.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

enum {
    ALIGN_LEFT = 0,
    ALIGN_CENTER,
    ALIGN_RIGHT
};

typedef struct {
    tam_span_t *runs;
    size_t      nruns;
    int         is_header;
    size_t      colspan;
} tam_table_cell_t;

typedef struct {
    tam_table_cell_t *cells;
    size_t            ncells;
    size_t            cap_cells;
    int               is_header_row;
} tam_table_row_t;

typedef struct {
    tam_table_row_t *rows;
    size_t           nrows;
    size_t           cap_rows;
    size_t           ncols;
} tam_table_t;

typedef struct {
    tam_span_t *v;
    size_t      n;
    size_t      cap;
} spanlist_t;

typedef struct {
    tam_line_t *v;
    size_t      n;
    size_t      cap;
    size_t      logical_block;
    size_t      logical_offset;
    bool        failed;
} linelist_t;

enum level_marker { LEVEL_NOTE, LEVEL_PAGE, LEVEL_SECTION, LEVEL_HIDDEN };

enum reader_part_kind { READER_HTML, READER_LEVEL, READER_RULE,
                        READER_TABLE, READER_SANDBOX };

typedef struct {
    enum reader_part_kind kind;
    struct tam_html_document *html;
    tam_table_t *table;
    char *id;
    tam_vec_t table_anchors;
    int link_base;
    unsigned style;
    unsigned level_style;
    enum level_marker level_marker;
    off_t level_start, level_end;
    unsigned box;
    int align;
    bool tight;
    bool box_header;
    int sandbox;
#ifdef TAM_GUIDE_GUI
    char *text;
    size_t text_len;
    struct tam_render_blocks blocks;
    /* A table the window shows as a list keeps its styles and links here. */
    struct tam_render_styles styles;
    struct tam_render_links links;
#endif
} reader_part_t;

typedef struct {
    tam_vec_t parts;
    int next_link_id;
} reader_layout_t;

static int spanlist_append(spanlist_t *l, const char *text, size_t len,
                           unsigned style, const char *href, int link_id)
{
    if (len == 0) {
        return 0;
    }
    if (l->n > 0) {
        tam_span_t *last = &l->v[l->n - 1];
        int same_href = (last->href == NULL && href == NULL) ||
                        (last->href != NULL && href != NULL &&
                         strcmp(last->href, href) == 0);
        int same_link = (last->link_id == link_id);
        if (last->style == style && same_href && same_link) {
            size_t old = strlen(last->text);
            char *nt = realloc(last->text, old + len + 1);
            if (nt == NULL) {
                return -1;
            }
            memcpy(nt + old, text, len);
            nt[old + len] = '\0';
            last->text = nt;
            return 0;
        }
    }
    if (l->n == l->cap) {
        size_t cap = l->cap ? l->cap * 2 : 8;
        tam_span_t *nv = realloc(l->v, cap * sizeof(*nv));
        if (nv == NULL) {
            return -1;
        }
        l->v = nv;
        l->cap = cap;
    }
    char *target = href != NULL ? strdup(href) : NULL;
    if (href != NULL && target == NULL) return -1;
    tam_span_t *s = &l->v[l->n++];
    s->text = malloc(len + 1);
    if (s->text == NULL) {
        free(target);
        l->n--;
        return -1;
    }
    memcpy(s->text, text, len);
    s->text[len] = '\0';
    s->style = style;
    s->href = target;
    s->link_id = link_id;
    return 0;
}

static void spanlist_free(spanlist_t *l)
{
    for (size_t i = 0; i < l->n; i++) {
        free(l->v[i].text);
        free(l->v[i].href);
    }
    free(l->v);
    l->v = NULL;
    l->n = 0;
    l->cap = 0;
}

static int url_delimiter(const char *s, size_t len)
{
    unsigned char c = (unsigned char)*s;
    if (c < 0x80) return isspace(c) || strchr("<>\"", c) != NULL;
    uint32_t cp;
    if (tam_utf8_decode(s, len, &cp) == 0) return 0;
    return cp == 0xa0 || (cp >= 0x2000 && cp <= 0x200a) ||
           (cp >= 0x2013 && cp <= 0x201f) || cp == 0x202f || cp == 0x3000;
}

static char *manual_url(const char *text, size_t len, size_t start, size_t scheme,
                        size_t *end, size_t *resume)
{
    const char *closer = NULL;
    if (start > 0) {
        switch (text[start - 1]) {
        case '<': closer = ">"; break;
        case '"': closer = "\""; break;
        case '\'': closer = "'"; break;
        }
    }
    if (start >= 3) {
        if (memcmp(text + start - 3, "“", 3) == 0) closer = "”";
        if (memcmp(text + start - 3, "‘", 3) == 0) closer = "’";
    }
    size_t closer_len = closer != NULL ? strlen(closer) : 0;
    size_t stop = start + scheme;
    int parens = 0, brackets = 0;
    while (stop < len && !url_delimiter(text + stop, len - stop) &&
           !(closer != NULL && strncmp(text + stop, closer, closer_len) == 0)) {
        switch (text[stop]) {
        case '(': parens++; break;
        case ')': parens--; break;
        case '[': brackets++; break;
        case ']': brackets--; break;
        }
        stop++;
    }
    *resume = stop;
    if (closer == NULL || strncmp(text + stop, closer, closer_len) != 0) {
        while (stop > start + scheme) {
            char last = text[stop - 1];
            if (last == ')' && parens < 0) parens++;
            else if (last == ']' && brackets < 0) brackets++;
            else if (strchr(".,;:!?'", last) == NULL) break;
            stop--;
        }
    }
    *end = stop;
    int in_authority = 1;
    if (brackets != 0) return NULL;
    for (size_t i = start + scheme; i < stop; i++) {
        unsigned char c = (unsigned char)text[i];
        if (strchr("/?#", c) != NULL) in_authority = 0;
        /* Square brackets delimit IP literals in the authority. In a path
         * they can be part of a manual's glob example, as in curl(1). */
        if (!in_authority && (c == '[' || c == ']')) return NULL;
        if (c == '%' && (i + 2 >= stop ||
            !isxdigit((unsigned char)text[i + 1]) ||
            !isxdigit((unsigned char)text[i + 2]))) return NULL;
    }
    char *url = strndup(text + start, stop - start);
    if (tam_external_url_ok(url)) return url;
    free(url);
    return NULL;
}

static void spanlist_init(spanlist_t *l)
{
    l->v = NULL;
    l->n = 0;
    l->cap = 0;
}

static bool linelist_grow(linelist_t *l)
{
    if (l->failed) return false;
    if (l->n == l->cap) {
        size_t cap = l->cap ? l->cap * 2 : 16;
        void *next = tam_reallocarray(l->v, cap, sizeof(*l->v));
        if (!next) {
            l->failed = true;
            return false;
        }
        l->v = next;
        l->cap = cap;
    }
    return true;
}

static void linelist_push(linelist_t *ll, spanlist_t *sl)
{
    if (!linelist_grow(ll)) { spanlist_free(sl); return; }
    ll->v[ll->n].spans = sl->v;
    ll->v[ll->n].nspans = sl->n;
    ll->v[ll->n].logical_block = ll->logical_block;
    ll->v[ll->n].logical_offset = ll->logical_offset;
    ll->v[ll->n].sandbox_id = 0;
    ll->v[ll->n].sandbox_role = 0;
    ll->v[ll->n].sandbox_cursor_col = -1;
    ll->n++;
    spanlist_init(sl);
}

static void linelist_push_blank(linelist_t *ll)
{
    if (!linelist_grow(ll)) return;
    ll->v[ll->n].spans = NULL;
    ll->v[ll->n].nspans = 0;
    ll->v[ll->n].logical_block = ll->logical_block;
    ll->v[ll->n].logical_offset = ll->logical_offset;
    ll->v[ll->n].sandbox_id = 0;
    ll->v[ll->n].sandbox_role = 0;
    ll->v[ll->n].sandbox_cursor_col = -1;
    ll->n++;
}

static void linelist_blank(linelist_t *ll)
{
    if (ll->n == 0) {
        return;
    }
    if (ll->v[ll->n - 1].nspans == 0) {
        return;
    }
    linelist_push_blank(ll);
}

static void table_free(tam_table_t *t)
{
    if (t == NULL) {
        return;
    }
    for (size_t r = 0; r < t->nrows; r++) {
        tam_table_row_t *row = &t->rows[r];
        for (size_t c = 0; c < row->ncells; c++) {
            tam_table_cell_t *cell = &row->cells[c];
            for (size_t k = 0; k < cell->nruns; k++) {
                free(cell->runs[k].text);
                free(cell->runs[k].href);
            }
            free(cell->runs);
        }
        free(row->cells);
    }
    free(t->rows);
    free(t);
}

static char *decode_entities(const char *s, size_t n, size_t *outlen)
{
    char *decoded = tam_html_decode_entities(s, n);
    if (outlen) *outlen = decoded ? strlen(decoded) : 0;
    return decoded;
}

static char *extract_attr(const char *s, const char *end, const char *attr)
{
    size_t v, len;
    if (s >= end || !tam_html_attr(s, 0, (size_t)(end - s), attr, &v, &len)) {
        return NULL;
    }
    return tam_html_decode_entities(s + v, len);
}

static size_t parse_tam_sandbox(tam_document_t *doc, const char *src, size_t n,
                                const tam_tag_t *open_tag)
{

    tam_sandbox_spec_t spec;
    memset(&spec, 0, sizeof(spec));
    const char *as = src + open_tag->attrs;
    const char *ae = src + open_tag->end;
    spec.title = extract_attr(as, ae, "title");
    spec.prompt = extract_attr(as, ae, "prompt");
    spec.cwd = extract_attr(as, ae, "cwd");
    spec.goal = extract_attr(as, ae, "goal");
    char *lesson_str = extract_attr(as, ae, "lesson");
    spec.lesson = tam_sandbox_parse_lesson(lesson_str);
    free(lesson_str);
    char *rows_str = extract_attr(as, ae, "rows");
    spec.rows = rows_str ? (int)num_field(rows_str, 0) : 4;
    free(rows_str);
    if (spec.rows < 2) spec.rows = 2;
    if (spec.rows > 16) spec.rows = 16;

    spec.init_vfs = tam_sb_vfs_new_dir("/", NULL, "root");
    const char *init_cwd = (spec.cwd && spec.cwd[0]) ? spec.cwd : "/home/alex";
    tam_sb_vfs_node_t *default_dir = tam_sb_vfs_ensure_path(spec.init_vfs, init_cwd);
    if (default_dir == NULL) default_dir = spec.init_vfs;

    tam_sb_vfs_node_t *dir_stack[16];
    int dir_depth = 0;
    dir_stack[0] = default_dir;

    int in_fs = 0;
    int in_cmd = 0;
    tam_sb_cmd_rule_t cur_rule;
    memset(&cur_rule, 0, sizeof(cur_rule));

    const char *cap_tag = NULL;
    tam_str_t cap_buf = tam_str_new("");
    char *file_name = NULL, *file_mode = NULL, *file_owner = NULL;
    size_t file_size = 0;
    int hint_after = 1;

    size_t i = open_tag->end;
    while (i < n) {
        if (src[i] == '<') {
            tam_tag_t t;
            int complete = tam_tag_read(src, n, i, &t);
            if (t.comment) {
                i = t.end;
                continue;
            }
            if (!complete) {
                if (cap_tag != NULL) cap_buf = tam_str_cat_len(cap_buf, src + i, 1);
                i++;
                continue;
            }
            if (t.closing && strcmp(t.name, "tam-sandbox") == 0) {
                i = t.end;
                break;
            }
            if (strcmp(t.name, "tam-fs") == 0) {
                in_fs = !t.closing;
            } else if (in_fs && strcmp(t.name, "dir") == 0) {
                if (!t.closing) {
                    char *dname = extract_attr(src + t.attrs, src + t.end, "name");
                    char *dmode = extract_attr(src + t.attrs, src + t.end, "mode");
                    char *downer = extract_attr(src + t.attrs, src + t.end, "owner");
                    tam_sb_vfs_node_t *cur = dir_stack[dir_depth];
                    tam_sb_vfs_node_t *nd = NULL;
                    if (dname != NULL && dname[0] == '/') {
                        nd = tam_sb_vfs_ensure_path(spec.init_vfs, dname);
                    } else if (dname != NULL && dname[0] != '\0') {
                        nd = tam_sb_vfs_add_dir(cur, dname, dmode, downer);
                    }
                    int self_closing = (t.end >= 2 && src[t.end - 2] == '/');
                    if (!self_closing && dir_depth < 15) {
                        dir_depth++;
                        dir_stack[dir_depth] = nd ? nd : cur;
                    }
                    free(dname);
                    free(dmode);
                    free(downer);
                } else if (dir_depth > 0) {
                    dir_depth--;
                }
            } else if (in_fs && strcmp(t.name, "file") == 0) {
                if (!t.closing) {
                    free(file_name); free(file_mode); free(file_owner);
                    file_name = extract_attr(src + t.attrs, src + t.end, "name");
                    file_mode = extract_attr(src + t.attrs, src + t.end, "mode");
                    file_owner = extract_attr(src + t.attrs, src + t.end, "owner");
                    char *sz = extract_attr(src + t.attrs, src + t.end, "size");
                    file_size = (size_t)num_ufield(sz, 0);
                    free(sz);
                    int self_closing = (t.end >= 2 && src[t.end - 2] == '/');
                    if (self_closing) {
                        if (file_name != NULL && file_name[0] != '\0') {
                            tam_sb_vfs_add_file(dir_stack[dir_depth], file_name,
                                                file_mode, file_owner, file_size, "");
                        }
                        free(file_name); free(file_mode); free(file_owner);
                        file_name = file_mode = file_owner = NULL;
                    } else {
                        cap_tag = "file";
                        tam_str_free(cap_buf);
                        cap_buf = tam_str_new("");
                    }
                } else {
                    if (file_name != NULL && file_name[0] != '\0') {
                        char *dec = decode_entities(cap_buf, strlen(cap_buf), NULL);
                        tam_sb_vfs_add_file(dir_stack[dir_depth], file_name,
                                            file_mode, file_owner, file_size,
                                            dec ? dec : "");
                        free(dec);
                    }
                    free(file_name); free(file_mode); free(file_owner);
                    file_name = file_mode = file_owner = NULL;
                    cap_tag = NULL;
                }
            } else if (strcmp(t.name, "tam-cmd") == 0) {
                if (!t.closing) {
                    memset(&cur_rule, 0, sizeof(cur_rule));
                    cur_rule.match = extract_attr(src + t.attrs, src + t.end, "match");
                    cur_rule.cwd = extract_attr(src + t.attrs, src + t.end, "cwd");
                    cur_rule.note = extract_attr(src + t.attrs, src + t.end, "hint");
                    char *ex = extract_attr(src + t.attrs, src + t.end, "exit");
                    cur_rule.exit_code = (int)num_field(ex, 0);
                    free(ex);
                    char *gl = extract_attr(src + t.attrs, src + t.end, "goal");
                    cur_rule.is_goal = (gl && (strcmp(gl, "true") == 0 ||
                                               strcmp(gl, "1") == 0));
                    free(gl);
                    int self_closing = (t.end >= 2 && src[t.end - 2] == '/');
                    if (self_closing) {
                        if (cur_rule.match != NULL) {
                            spec.rules = realloc(spec.rules,
                                (spec.nrules + 1) * sizeof(*spec.rules));
                            spec.rules[spec.nrules++] = cur_rule;
                        } else {
                            free(cur_rule.cwd); free(cur_rule.note);
                        }
                        memset(&cur_rule, 0, sizeof(cur_rule));
                    } else {
                        in_cmd = 1;
                        cap_tag = "tam-cmd";
                        tam_str_free(cap_buf);
                        cap_buf = tam_str_new("");
                    }
                } else {
                    if (in_cmd) {
                        if (cur_rule.out == NULL && strlen(cap_buf) > 0) {
                            char *dec = decode_entities(cap_buf, strlen(cap_buf), NULL);
                            if (dec != NULL) {
                                char *trimmed = dec;
                                while (*trimmed == '\n' || *trimmed == '\r') trimmed++;
                                cur_rule.out = strdup(trimmed);
                                free(dec);
                            }
                        }
                        if (cur_rule.match != NULL) {
                            spec.rules = realloc(spec.rules,
                                (spec.nrules + 1) * sizeof(*spec.rules));
                            spec.rules[spec.nrules++] = cur_rule;
                        } else {
                            free(cur_rule.out); free(cur_rule.err);
                            free(cur_rule.note); free(cur_rule.cwd);
                        }
                        memset(&cur_rule, 0, sizeof(cur_rule));
                        in_cmd = 0;
                        cap_tag = NULL;
                    }
                }
            } else if (in_cmd && (strcmp(t.name, "out") == 0 ||
                                  strcmp(t.name, "err") == 0 ||
                                  strcmp(t.name, "note") == 0)) {
                if (!t.closing) {
                    cap_tag = strcmp(t.name, "out") == 0 ? "out"
                            : strcmp(t.name, "err") == 0 ? "err" : "note";
                    tam_str_free(cap_buf);
                    cap_buf = tam_str_new("");
                } else {
                    char *dec = decode_entities(cap_buf, strlen(cap_buf), NULL);
                    if (strcmp(t.name, "out") == 0) {
                        free(cur_rule.out);
                        cur_rule.out = dec;
                    } else if (strcmp(t.name, "err") == 0) {
                        free(cur_rule.err);
                        cur_rule.err = dec;
                    } else {
                        free(cur_rule.note);
                        cur_rule.note = dec;
                    }
                    cap_tag = "tam-cmd";
                    tam_str_free(cap_buf);
                    cap_buf = tam_str_new("");
                }
            } else if (strcmp(t.name, "tam-hint") == 0) {
                if (!t.closing) {
                    char *af = extract_attr(src + t.attrs, src + t.end, "after");
                    hint_after = af ? (int)num_field(af, 0) : 1;
                    free(af);
                    if (hint_after < 1) hint_after = 1;
                    cap_tag = "tam-hint";
                    tam_str_free(cap_buf);
                    cap_buf = tam_str_new("");
                } else {
                    char *dec = decode_entities(cap_buf, strlen(cap_buf), NULL);
                    if (dec != NULL && dec[0] != '\0') {
                        spec.hints = realloc(spec.hints,
                            (spec.nhints + 1) * sizeof(*spec.hints));
                        spec.hints[spec.nhints].after = hint_after;
                        spec.hints[spec.nhints].text = dec;
                        spec.nhints++;
                    } else {
                        free(dec);
                    }
                    cap_tag = NULL;
                }
            } else if (strcmp(t.name, "tam-fallback") == 0) {
                if (!t.closing) {
                    cap_tag = "tam-fallback";
                    tam_str_free(cap_buf);
                    cap_buf = tam_str_new("");
                } else {
                    free(spec.fallback);
                    spec.fallback = decode_entities(cap_buf, strlen(cap_buf), NULL);
                    cap_tag = NULL;
                }
            } else if (strcmp(t.name, "tam-init") == 0) {
                if (!t.closing) {
                    cap_tag = "tam-init";
                    tam_str_free(cap_buf);
                    cap_buf = tam_str_new("");
                } else {
                    free(spec.init_text);
                    spec.init_text = decode_entities(cap_buf, strlen(cap_buf), NULL);
                    cap_tag = NULL;
                }
            }
            i = t.end;
            continue;
        }
        const char *lt = memchr(src + i, '<', n - i);
        size_t j = lt ? (size_t)(lt - src) : n;
        if (cap_tag != NULL) {
            cap_buf = tam_str_cat_len(cap_buf, src + i, j - i);
        }
        i = j;
    }

    free(file_name);
    free(file_mode);
    free(file_owner);
    free(cur_rule.match);
    free(cur_rule.out);
    free(cur_rule.err);
    free(cur_rule.note);
    free(cur_rule.cwd);
    tam_str_free(cap_buf);

    tam_sandbox_spec_t *ns = realloc(doc->sandboxes,
        (doc->nsandboxes + 1) * sizeof(*ns));
    if (ns != NULL) {
        doc->sandboxes = ns;
        doc->sandboxes[doc->nsandboxes++] = spec;
    } else {
        tam_sandbox_spec_free(&spec);
    }
    return i;
}

static char *plain_fragment(const char *start, size_t len)
{
    char *raw = malloc(len + 1);
    if (raw == NULL) return NULL;
    size_t out = 0;
    int in_tag = 0;
    for (size_t i = 0; i < len; i++) {
        if (start[i] == '<') in_tag = 1;
        else if (start[i] == '>') in_tag = 0;
        else if (!in_tag) raw[out++] = start[i];
    }
    size_t decoded_len = 0;
    char *decoded = decode_entities(raw, out, &decoded_len);
    free(raw);
    if (decoded == NULL) return NULL;
    char *begin = decoded;
    while (*begin && (isspace((unsigned char)*begin) || *begin == '/')) begin++;
    size_t n = strlen(begin);
    while (n > 0 && (isspace((unsigned char)begin[n - 1]) || begin[n - 1] == '/'))
        begin[--n] = '\0';
    if (begin != decoded) memmove(decoded, begin, n + 1);
    return decoded;
}

/* The next complete element tag at or after src[*i] (comments skipped); *i
 * moves past it. Returns 0 when there is none before len. */
static int next_tag(const char *src, size_t len, size_t *i, tam_tag_t *t)
{
    while (*i < len) {
        const char *lt = memchr(src + *i, '<', len - *i);
        if (lt == NULL) return 0;
        size_t at = (size_t)(lt - src);
        size_t name = at + 1;
        if (name < len && src[name] == '/') name++;
        if (name >= len || (!isalpha((unsigned char)src[name]) && src[name] != '!')) {
            *i = at + 1;
            continue;
        }
        if (tam_tag_read(src, len, at, t) && !t->comment) {
            *i = t->end;
            return 1;
        }
        *i = t->end;
    }
    return 0;
}

static tam_line_t extract_location(const char *src, size_t len,
                                   size_t *breadcrumb_start, size_t *breadcrumb_end)
{
    spanlist_t spans = {0};
    tam_tag_t t;
    size_t i = 0, body = 0, nav_end = 0;
    int found = 0;
    while (!found && next_tag(src, len, &i, &t)) {
        char label[32];
        found = tam_tag_is(&t, "nav", 0) &&
                tam_tag_attr(src, &t, "aria-label", label, sizeof(label)) &&
                strcasecmp(label, "Breadcrumb") == 0;
        body = t.end;
    }
    size_t nav_start = found ? t.start : 0;
    found = 0;
    while (!found && next_tag(src, len, &i, &t)) {
        found = tam_tag_is(&t, "nav", 1);
        nav_end = t.start;
    }
    if (!found) return (tam_line_t){0};
    *breadcrumb_start = nav_start;
    *breadcrumb_end = t.end;

    size_t cursor = body;
    size_t link_id = 0;
    int have_part = 0;
    i = body;
    while (next_tag(src, nav_end, &i, &t)) {
        if (!tam_tag_is(&t, "a", 0)) continue;
        tam_tag_t close;
        size_t j = t.end;
        int closed = 0;
        while (!closed && next_tag(src, nav_end, &j, &close)) {
            closed = tam_tag_is(&close, "a", 1);
        }
        if (!closed) break;
        char *href = extract_attr(src + t.attrs, src + t.end - 1, "href");
        char *text = plain_fragment(src + t.end, close.start - t.end);
        if (href != NULL && text != NULL && text[0] != '\0') {
            if (have_part) spanlist_append(&spans, " > ", 3, 0, NULL, 0);
            spanlist_append(&spans, text, strlen(text), TAM_STYLE_LINK, href, (int)++link_id);
            have_part = 1;
        }
        free(href);
        free(text);
        cursor = close.end;
        i = close.end;
    }
    char *tail = plain_fragment(src + cursor, nav_end - cursor);
    if (tail != NULL && tail[0] != '\0') {
        if (have_part) spanlist_append(&spans, " > ", 3, 0, NULL, 0);
        spanlist_append(&spans, tail, strlen(tail), 0, NULL, 0);
    }
    free(tail);
    return (tam_line_t){.spans = spans.v, .nspans = spans.n};
}

static void location_append(tam_document_t *doc, const char *label,
                           const char *href)
{
    if (doc == NULL || label == NULL || label[0] == '\0') return;
    tam_line_t *line = &doc->location;
    size_t extra = line->nspans > 0 ? 2 : 1;
    tam_span_t *spans = realloc(line->spans,
                                (line->nspans + extra) * sizeof(*spans));
    if (spans == NULL) return;
    line->spans = spans;
    if (line->nspans > 0) {
        line->spans[line->nspans++] = (tam_span_t){.text = strdup(" > ")};
    }
    int link_id = href != NULL ? (int)line->nspans + 1 : 0;
    line->spans[line->nspans++] = (tam_span_t){
        .text = strdup(label), .style = href != NULL ? TAM_STYLE_LINK : 0,
        .href = href != NULL ? strdup(href) : NULL, .link_id = link_id
    };
}

void tam_document_ensure_location(tam_document_t *doc, const char *href)
{
    if (doc == NULL || doc->location.nspans > 0) return;
    if (href == NULL || strcmp(href, "index.html") == 0) {
        location_append(doc, "Guide", NULL);
        return;
    }

    tam_addr_kind_t kind = tam_addr_kind(href);
    if (kind == TAM_ADDR_MAN && strncmp(href, "man:", 4) == 0) {
        location_append(doc, "Guide", "index.html");
        location_append(doc, "Man pages", "man:");
        location_append(doc, doc->title ? doc->title : href + 4, NULL);
        return;
    }
    if ((kind == TAM_ADDR_TLDR && strncmp(href, "tldr:", 5) == 0) ||
        (kind == TAM_ADDR_VIEW && strncmp(href, "tam:tldr:", 9) == 0)) {
        const char *tail = href[0] == 't' && href[1] == 'l' ? href + 5 : href + 9;
        location_append(doc, "Guide", "index.html");
        location_append(doc, "tldr pages", "tam:tldr");
        location_append(doc, doc->title ? doc->title : tail, NULL);
        return;
    }
    if ((kind == TAM_ADDR_ARCHWIKI && strncmp(href, "archwiki:", 9) == 0) ||
        (kind == TAM_ADDR_VIEW && strncmp(href, "tam:archwiki:", 13) == 0)) {
        const char *tail = href[0] == 'a' ? href + 9 : href + 13;
        location_append(doc, "Guide", "index.html");
        location_append(doc, "Arch Wiki", "tam:archwiki");
        location_append(doc, doc->title ? doc->title : tail, NULL);
        return;
    }
    if (kind == TAM_ADDR_INFO && strncmp(href, "info:", 5) == 0) {
        const char *spec = href + 5;
        location_append(doc, "Guide", "index.html");
        location_append(doc, "Info manuals", "info:dir");
        if (strcmp(spec, "dir") != 0) {
            const char *slash = strchr(spec, '/');
            size_t n = slash ? (size_t)(slash - spec) : strlen(spec);
            char manual[128];
            if (n >= sizeof(manual)) n = sizeof(manual) - 1;
            memcpy(manual, spec, n);
            manual[n] = '\0';
            location_append(doc, manual, NULL);
            if (slash != NULL)
                location_append(doc, doc->title ? doc->title : slash + 1, NULL);
        }
        return;
    }
    location_append(doc, "Guide", "index.html");
    location_append(doc, doc->title ? doc->title : href, NULL);
}

static size_t dwidth(const char *s, size_t n)
{
    return tam_cells_width(s, n);
}

/* A token made only of sentence punctuation stays with what precedes it, so
 * it is never left alone at the start of a line. */
static int all_punct(const char *s, size_t n)
{
    if (n == 0) {
        return 0;
    }
    for (size_t i = 0; i < n; i++) {
        if (strchr(",.;:!?%)]}", s[i]) == NULL) {
            return 0;
        }
    }
    return 1;
}

/* Width of the punctuation token that follows the word ending at (r, i),
 * including a separating space if whitespace precedes it, so a break reserves
 * room for it instead of stranding it past the margin or at line start. */
static size_t peek_following_punct(const tam_span_t *runs, size_t nruns,
                                   size_t r, size_t i)
{
    size_t rr = r;
    size_t k = i;
    size_t sp = 0;

    while (rr < nruns) {
        const char *t = runs[rr].text;
        size_t tl = (t != NULL) ? strlen(t) : 0;
        while (k < tl && isspace((unsigned char)t[k])) {
            if (t[k] == '\n') {
                return 0;
            }
            sp = 1;
            k++;
        }
        if (k >= tl) {
            rr++;
            k = 0;
            continue;
        }
        size_t s = k;
        while (k < tl && !isspace((unsigned char)t[k]) && t[k] != '\n') {
            k++;
        }
        if (all_punct(t + s, k - s)) {
            return sp + dwidth(t + s, k - s);
        }
        return 0;
    }
    return 0;
}

/* Display width of any non-whitespace tokens immediately following (r, i)
 * with no intervening whitespace, plus any trailing punctuation token that
 * peek_following_punct reserves after that unspaced cluster. */
static size_t peek_unspaced_and_punct(const tam_span_t *runs, size_t nruns,
                                      size_t r, size_t i)
{
    size_t rr = r;
    size_t k = i;
    size_t w = 0;

    while (rr < nruns) {
        const char *t = runs[rr].text;
        size_t tl = (t != NULL) ? strlen(t) : 0;
        if (k >= tl) {
            rr++;
            k = 0;
            continue;
        }
        if (isspace((unsigned char)t[k])) {
            break;
        }
        size_t s = k;
        while (k < tl && !isspace((unsigned char)t[k]) && t[k] != '\n') {
            k++;
        }
        w += dwidth(t + s, k - s);
    }
    return w + peek_following_punct(runs, nruns, rr, k);
}

static size_t cell_text_len(const tam_table_cell_t *cell)
{
    size_t len = 0;
    for (size_t i = 0; i < cell->nruns; i++) {
        if (cell->runs[i].text != NULL) {
            len += dwidth(cell->runs[i].text, strlen(cell->runs[i].text));
        }
    }
    return len;
}

/* Width of the longest unbreakable word in a cell; words may span runs. */
static size_t cell_longest_word(const tam_table_cell_t *cell)
{
    size_t best = 0;
    size_t cur = 0;
    for (size_t r = 0; r < cell->nruns; r++) {
        const char *t = cell->runs[r].text;
        if (t == NULL) {
            continue;
        }
        size_t tl = strlen(t);
        size_t i = 0;
        while (i < tl) {
            if (isspace((unsigned char)t[i])) {
                cur = 0;
                i++;
                continue;
            }
            size_t ws = i;
            while (i < tl && !isspace((unsigned char)t[i])) {
                i++;
            }
            cur += dwidth(t + ws, i - ws);
            if (cur > best) {
                best = cur;
            }
        }
    }
    return best;
}

static void cell_wrap(const tam_table_cell_t *cell, int max_w,
                      spanlist_t **out_lines, size_t *out_nlines)
{
    spanlist_t *lines = NULL;
    size_t nlines = 0;
    size_t cap = 0;

    spanlist_t cur;
    spanlist_init(&cur);
    int col = 0;
    int had_space = 0;

    for (size_t r = 0; r < cell->nruns; r++) {
        const char *t = cell->runs[r].text;
        if (t == NULL) {
            continue;
        }
        size_t tl = strlen(t);
        size_t i = 0;
        while (i < tl) {
            if (t[i] == '\n') {
                if (nlines == cap) {
                    cap = cap ? cap * 2 : 4;
                    lines = realloc(lines, cap * sizeof(*lines));
                }
                lines[nlines++] = cur;
                spanlist_init(&cur);
                col = 0;
                had_space = 0;
                i++;
                continue;
            }
            if (isspace((unsigned char)t[i])) {
                had_space = 1;
                i++;
                continue;
            }
            size_t ws = i;
            while (i < tl && !isspace((unsigned char)t[i]) && t[i] != '\n') {
                i++;
            }
            size_t wb = i - ws;
            size_t wl = dwidth(t + ws, wb);
            int sep = (col > 0 && had_space) ? 1 : 0;
            size_t extra = had_space
                ? peek_unspaced_and_punct(cell->runs, cell->nruns, r, i)
                : 0;
            int should_break = had_space
                ? (col > 0 && !all_punct(t + ws, wb) &&
                   col + sep + (int)(wl + extra) > max_w)
                : (col > 0 && col + (int)wl > max_w);
            if (should_break) {
                if (nlines == cap) {
                    cap = cap ? cap * 2 : 4;
                    lines = realloc(lines, cap * sizeof(*lines));
                }
                lines[nlines++] = cur;
                spanlist_init(&cur);
                col = 0;
                sep = 0;
            }
            if (sep) {
                spanlist_append(&cur, " ", 1, cell->runs[r].style, cell->runs[r].href,
                                cell->runs[r].link_id);
                col++;
            }
            if (wl > (size_t)max_w) {
                size_t off = ws;
                while (off < i) {
                    size_t char_start = off;
                    size_t bytes = 0;
                    wchar_t wc;
                    int cells = 0;
                    (void)tam_cells_next(t, i, &off, &bytes, &wc, &cells);
                    if (cells > 0 && col > 0 && col + cells > max_w) {
                        if (nlines == cap) {
                            cap = cap ? cap * 2 : 4;
                            spanlist_t *grown = realloc(lines, cap * sizeof(*lines));
                            if (grown == NULL) { spanlist_free(&cur); goto done; }
                            lines = grown;
                        }
                        lines[nlines++] = cur;
                        spanlist_init(&cur);
                        col = 0;
                    }
                    if (cells > max_w - col) {
                        spanlist_append(&cur, "?", 1, cell->runs[r].style,
                                        cell->runs[r].href, cell->runs[r].link_id);
                        col++;
                    } else {
                        spanlist_append(&cur, wc == 0xfffd ? "?" : t + char_start,
                                        wc == 0xfffd ? 1 : bytes,
                                        cell->runs[r].style, cell->runs[r].href,
                                        cell->runs[r].link_id);
                        col += cells;
                    }
                }
                had_space = 0;
                continue;
            }
            spanlist_append(&cur, t + ws, wb, cell->runs[r].style, cell->runs[r].href,
                            cell->runs[r].link_id);
            col += (int)wl;
            had_space = 0;
        }
    }
    if (nlines == cap) {
        cap = cap ? cap * 2 : 4;
        lines = realloc(lines, cap * sizeof(*lines));
    }
    lines[nlines++] = cur;

done:
    *out_lines = lines;
    *out_nlines = nlines;
}

static const tam_table_cell_t *row_cell_at_col(const tam_table_row_t *row,
                                               size_t target_col)
{
    size_t col = 0;
    for (size_t i = 0; i < row->ncells; i++) {
        size_t span = row->cells[i].colspan ? row->cells[i].colspan : 1;
        if (target_col >= col && target_col < col + span) {
            return &row->cells[i];
        }
        col += span;
    }
    return NULL;
}

static void layout_table_stacked(linelist_t *out, const tam_table_t *t, int width)
{
    size_t header = t->nrows > 0 && t->rows[0].is_header_row ? 0 : (size_t)-1;
    int first_item = 1;
    for (size_t r = 0; r < t->nrows; r++) {
        if (r == header) continue;
        const tam_table_row_t *row = &t->rows[r];
        if (!first_item) linelist_blank(out);
        first_item = 0;
        size_t col = 0;
        for (size_t i = 0; i < row->ncells; i++) {
            const tam_table_cell_t *cell = &row->cells[i];
            size_t span = cell->colspan ? cell->colspan : 1;
            char label[160];
            size_t used = 0;
            if (header != (size_t)-1) {
                const tam_table_cell_t *prev_h = NULL;
                for (size_t s = 0; s < span; s++) {
                    const tam_table_cell_t *h =
                        row_cell_at_col(&t->rows[header], col + s);
                    if (h == NULL || h == prev_h) continue;
                    prev_h = h;
                    if (used > 0 && used + 3 < sizeof(label)) {
                        memcpy(label + used, " / ", 3);
                        used += 3;
                    }
                    for (size_t k = 0; k < h->nruns && used + 1 < sizeof(label); k++) {
                        const char *text = h->runs[k].text != NULL ? h->runs[k].text : "";
                        size_t n = strlen(text);
                        if (n > sizeof(label) - used - 1) n = sizeof(label) - used - 1;
                        memcpy(label + used, text, n);
                        used += n;
                    }
                }
            }
            if (used == 0) {
                int n = span > 1
                    ? snprintf(label, sizeof(label), "Columns %zu-%zu",
                               col + 1, col + span)
                    : snprintf(label, sizeof(label), "Column %zu", col + 1);
                used = n > 0 ? (size_t)n : 0;
                if (used >= sizeof(label)) used = sizeof(label) - 1;
            }
            label[used] = '\0';
            spanlist_t runs;
            spanlist_init(&runs);
            if (used > 0) spanlist_append(&runs, label, used, TAM_STYLE_BOLD, NULL, 0);
            spanlist_append(&runs, ": ", 2, 0, NULL, 0);
            for (size_t k = 0; k < cell->nruns; k++) {
                const tam_span_t *sp = &cell->runs[k];
                if (sp->text != NULL)
                    spanlist_append(&runs, sp->text, strlen(sp->text), sp->style,
                                    sp->href, sp->link_id);
            }
            tam_table_cell_t entry = {.runs = runs.v, .nruns = runs.n};
            spanlist_t *lines;
            size_t count;
            cell_wrap(&entry, width, &lines, &count);
            for (size_t line = 0; line < count; line++)
                linelist_push(out, &lines[line]);
            free(lines);
            spanlist_free(&runs);
            col += span;
        }
    }
}

static void layout_table(linelist_t *out, const tam_table_t *t, int width)
{
    if (t == NULL || t->nrows == 0 || t->ncols == 0) {
        return;
    }
    size_t ncols = t->ncols;
    int *col_w = calloc(ncols, sizeof(int));
    if (col_w == NULL) {
        return;
    }
    int *floor_w = calloc(ncols, sizeof(int));
    if (floor_w == NULL) {
        free(col_w);
        return;
    }
    for (size_t c = 0; c < ncols; c++) {
        col_w[c] = 3;
        floor_w[c] = 3;
    }
    for (size_t r = 0; r < t->nrows; r++) {
        const tam_table_row_t *row = &t->rows[r];
        size_t col = 0;
        for (size_t i = 0; i < row->ncells && col < ncols; i++) {
            size_t span = row->cells[i].colspan ? row->cells[i].colspan : 1;
            if (col + span > ncols) {
                span = ncols - col;
            }
            if (span == 1) {
                size_t l = cell_text_len(&row->cells[i]);
                if ((int)l > col_w[col]) {
                    col_w[col] = (int)l;
                }
                size_t w = cell_longest_word(&row->cells[i]);
                if ((int)w > floor_w[col]) {
                    floor_w[col] = (int)w;
                }
            }
            col += span;
        }
    }
    for (size_t r = 0; r < t->nrows; r++) {
        const tam_table_row_t *row = &t->rows[r];
        size_t col = 0;
        for (size_t i = 0; i < row->ncells && col < ncols; i++) {
            size_t span = row->cells[i].colspan ? row->cells[i].colspan : 1;
            if (col + span > ncols) {
                span = ncols - col;
            }
            if (span > 1) {
                int span_w = 0;
                for (size_t s = 0; s < span; s++) {
                    span_w += col_w[col + s];
                    if (s + 1 < span) {
                        span_w += 2;
                    }
                }
                int l = (int)cell_text_len(&row->cells[i]);
                if (l > span_w) {
                    col_w[col + span - 1] += l - span_w;
                }
            }
            col += span;
        }
    }

    /* A column too wide for the terminal wraps its cells. It may shrink to
     * its longest word, but not below TABLE_MIN_COL unless its widest cell
     * is narrower; a column of one-word cells never wraps. */
    enum { TABLE_MIN_COL = 12 };
    for (size_t c = 0; c < ncols; c++) {
        if (floor_w[c] < TABLE_MIN_COL) {
            floor_w[c] = col_w[c] < TABLE_MIN_COL ? col_w[c] : TABLE_MIN_COL;
        }
    }
    for (size_t r = 0; r < t->nrows; r++) {
        const tam_table_row_t *row = &t->rows[r];
        size_t col = 0;
        for (size_t i = 0; i < row->ncells && col < ncols; i++) {
            size_t span = row->cells[i].colspan ? row->cells[i].colspan : 1;
            if (col + span > ncols) {
                span = ncols - col;
            }
            if (span > 1) {
                int span_floor = 0;
                for (size_t s = 0; s < span; s++) {
                    span_floor += floor_w[col + s];
                    if (s + 1 < span) {
                        span_floor += 2;
                    }
                }
                int w = (int)cell_longest_word(&row->cells[i]);
                while (span_floor < w) {
                    size_t target = span;
                    for (size_t s = span; s > 0; s--) {
                        if (floor_w[col + s - 1] < col_w[col + s - 1]) {
                            target = s - 1;
                            break;
                        }
                    }
                    if (target == span) {
                        break;
                    }
                    floor_w[col + target]++;
                    span_floor++;
                }
            }
            col += span;
        }
    }
    int total_w = 0;
    int floor_total = 0;
    for (size_t c = 0; c < ncols; c++) {
        total_w += col_w[c];
        floor_total += floor_w[c];
        if (c + 1 < ncols) {
            total_w += 2;
            floor_total += 2;
        }
    }
    if (floor_total > width) {
        free(floor_w);
        free(col_w);
        layout_table_stacked(out, t, width);
        return;
    }
    /* Narrow the widest shrinkable column one cell at a time until the
     * table fits, so short columns keep their natural width. */
    while (total_w > width) {
        size_t widest = ncols;
        for (size_t c = 0; c < ncols; c++) {
            if (col_w[c] > floor_w[c] &&
                (widest == ncols || col_w[c] > col_w[widest])) {
                widest = c;
            }
        }
        if (widest == ncols) {
            break;
        }
        col_w[widest]--;
        total_w--;
    }
    free(floor_w);
    for (size_t r = 0; r < t->nrows; r++) {
        const tam_table_row_t *row = &t->rows[r];
        size_t ncells = row->ncells;
        spanlist_t **cell_sub = ncells ? calloc(ncells, sizeof(spanlist_t *)) : NULL;
        size_t *n_sub = ncells ? calloc(ncells, sizeof(size_t)) : NULL;
        size_t max_h = 1;

        size_t col = 0;
        for (size_t i = 0; i < ncells && col < ncols; i++) {
            size_t span = row->cells[i].colspan ? row->cells[i].colspan : 1;
            if (col + span > ncols) {
                span = ncols - col;
            }
            int cell_w = 0;
            for (size_t s = 0; s < span; s++) {
                cell_w += col_w[col + s];
                if (s + 1 < span) {
                    cell_w += 2;
                }
            }
            if (cell_sub != NULL && n_sub != NULL) {
                cell_wrap(&row->cells[i], cell_w, &cell_sub[i], &n_sub[i]);
                if (n_sub[i] > max_h) {
                    max_h = n_sub[i];
                }
            }
            col += span;
        }

        for (size_t h = 0; h < max_h; h++) {
            spanlist_t line;
            spanlist_init(&line);
            col = 0;
            for (size_t i = 0; i < ncells && col < ncols; i++) {
                size_t span = row->cells[i].colspan ? row->cells[i].colspan : 1;
                if (col + span > ncols) {
                    span = ncols - col;
                }
                int cell_w = 0;
                for (size_t s = 0; s < span; s++) {
                    cell_w += col_w[col + s];
                    if (s + 1 < span) {
                        cell_w += 2;
                    }
                }
                int printed_w = 0;
                if (cell_sub != NULL && cell_sub[i] != NULL && h < n_sub[i]) {
                    spanlist_t *sub = &cell_sub[i][h];
                    for (size_t k = 0; k < sub->n; k++) {
                        spanlist_append(&line, sub->v[k].text,
                                        strlen(sub->v[k].text), sub->v[k].style,
                                        sub->v[k].href, sub->v[k].link_id);
                        printed_w += (int)dwidth(sub->v[k].text,
                                                 strlen(sub->v[k].text));
                    }
                }
                int pad = cell_w - printed_w;
                if (pad > 0 && i + 1 < ncells && col + span < ncols) {
                    while (pad > 0) {
                        char sp[160];
                        size_t m = (size_t)pad < sizeof(sp) - 1 ? (size_t)pad : sizeof(sp) - 1;
                        memset(sp, ' ', m);
                        sp[m] = '\0';
                        spanlist_append(&line, sp, m, 0, NULL, 0);
                        pad -= (int)m;
                    }
                }
                if (i + 1 < ncells && col + span < ncols) {
                    spanlist_append(&line, "  ", 2, 0, NULL, 0);
                }
                col += span;
            }
            linelist_push(out, &line);
        }

        for (size_t i = 0; i < ncells; i++) {
            if (cell_sub != NULL && cell_sub[i] != NULL) {
                for (size_t h = 0; h < n_sub[i]; h++) {
                    spanlist_free(&cell_sub[i][h]);
                }
                free(cell_sub[i]);
            }
        }
        free(cell_sub);
        free(n_sub);

        if (row->is_header_row) {
            spanlist_t sepline;
            spanlist_init(&sepline);
            col = 0;
            for (size_t i = 0; i < ncells && col < ncols; i++) {
                size_t span = row->cells[i].colspan ? row->cells[i].colspan : 1;
                if (col + span > ncols) {
                    span = ncols - col;
                }
                int dashes = 0;
                for (size_t s = 0; s < span; s++) {
                    dashes += col_w[col + s];
                    if (s + 1 < span) {
                        dashes += 2;
                    }
                }
                char *dash_buf = malloc((size_t)dashes + 1);
                if (dash_buf != NULL) {
                    memset(dash_buf, '-', (size_t)dashes);
                    dash_buf[dashes] = '\0';
                    spanlist_append(&sepline, dash_buf, (size_t)dashes, 0, NULL, 0);
                    free(dash_buf);
                }
                if (col + span < ncols) {
                    spanlist_append(&sepline, "  ", 2, 0, NULL, 0);
                }
                col += span;
            }
            for (; col < ncols; col++) {
                int dashes = col_w[col];
                char *dash_buf = malloc((size_t)dashes + 1);
                if (dash_buf != NULL) {
                    memset(dash_buf, '-', (size_t)dashes);
                    dash_buf[dashes] = '\0';
                    spanlist_append(&sepline, dash_buf, (size_t)dashes, 0, NULL, 0);
                    free(dash_buf);
                }
                if (col + 1 < ncols) {
                    spanlist_append(&sepline, "  ", 2, 0, NULL, 0);
                }
            }
            linelist_push(out, &sepline);
        }
    }

    free(col_w);
}

static size_t line_display_width(const tam_line_t *line)
{
    size_t used = 0;
    for (size_t i = 0; i < line->nspans; i++) {
        used += dwidth(line->spans[i].text, strlen(line->spans[i].text));
    }
    return used;
}

static bool pad_line_left(tam_line_t *line, size_t pad)
{
    if (pad == 0) return true;
    char *text = malloc(pad + 1);
    if (!text) return false;
    tam_span_t *spans = tam_reallocarray(line->spans, line->nspans + 1, sizeof(*spans));
    if (!spans) { free(text); return false; }
    memset(text, ' ', pad);
    text[pad] = '\0';
    memmove(spans + 1, spans, line->nspans * sizeof(*spans));
    spans[0] = (tam_span_t){ .text = text };
    line->spans = spans;
    line->nspans++;
    return true;
}

/* Pad a line on the left so it ends at the right margin. A level-line that
 * wrapped stays left-aligned, so it never breaks awkwardly at the right. */
static void align_right(tam_line_t *line, int width)
{
    size_t used = line_display_width(line);
    if (used == 0 || (int)used >= width) {
        return;
    }
    pad_line_left(line, (size_t)width - used);
}

/* Pad a line on the left so it is centered within width. */
static void align_center(tam_line_t *line, int width)
{
    size_t used = line_display_width(line);
    if (used == 0 || (int)used >= width) {
        return;
    }
    pad_line_left(line, ((size_t)width - used) / 2);
}

static void layout_box_push_border(linelist_t *out, size_t logical_block,
                                   const char *left, char fill, size_t count,
                                   const char *right)
{
    out->logical_block = logical_block;
    out->logical_offset = 0;
    spanlist_t l;
    spanlist_init(&l);
    size_t ll = strlen(left);
    size_t rl = strlen(right);
    char *buf = malloc(ll + count + rl + 1);
    if (buf != NULL) {
        memcpy(buf, left, ll);
        memset(buf + ll, fill, count);
        memcpy(buf + ll + count, right, rl);
        buf[ll + count + rl] = '\0';
        spanlist_append(&l, buf, ll + count + rl, 0, NULL, 0);
        free(buf);
    }
    linelist_push(out, &l);
}

enum { SANDBOX_MAX_INNER_WIDTH = 96 };

static void sb_begin_body_line(spanlist_t *line)
{
    spanlist_init(line);
    spanlist_append(line, " | ", 3, TAM_STYLE_SB_BORDER | TAM_STYLE_SB_BG, NULL, 0);
}

static void sb_end_body_line(linelist_t *out, spanlist_t *line, size_t logical_block,
                             int sb_id, int role, size_t remaining)
{
    char right[SANDBOX_MAX_INNER_WIDTH + 2];
    memset(right, ' ', remaining + 1);
    right[remaining + 1] = '|';
    spanlist_append(line, right, remaining + 2,
                    TAM_STYLE_SB_BORDER | TAM_STYLE_SB_BG, NULL, 0);
    out->logical_block = logical_block;
    out->logical_offset = 0;
    linelist_push(out, line);
    if (out->failed) return;
    out->v[out->n - 1].sandbox_id = sb_id;
    out->v[out->n - 1].sandbox_role = role;
}

static void sb_push_bordered_spans(linelist_t *out, size_t logical_block,
                                    int sb_id, int role, size_t box_inner_w,
                                    const tam_span_t *inner, size_t ninner)
{
    spanlist_t line;
    sb_begin_body_line(&line);
    size_t remaining = box_inner_w;
    for (size_t i = 0; i < ninner; i++) {
        size_t cells;
        size_t len = tam_cells_prefix(inner[i].text, strlen(inner[i].text),
                                        remaining, &cells);
        spanlist_append(&line, inner[i].text, len, inner[i].style | TAM_STYLE_SB_BG, NULL, 0);
        remaining -= cells;
        if (inner[i].text[len] != '\0') break;
    }
    sb_end_body_line(out, &line, logical_block, sb_id, role, remaining);
}

static void sb_push_border_line(linelist_t *out, size_t logical_block,
                                int sb_id, size_t box_inner_w, int header,
                                const char *title)
{
    unsigned style = TAM_STYLE_SB_BORDER | TAM_STYLE_SB_BG;
    spanlist_t sl;
    spanlist_init(&sl);
    const char *start = header ? "[-] " : " +-";
    size_t used = strlen(start);
    spanlist_append(&sl, start, used, style, NULL, 0);
    size_t width = box_inner_w + 5;
    if (title != NULL) {
        size_t cells;
        size_t len = tam_cells_prefix(title, strlen(title), width - used - 2, &cells);
        spanlist_append(&sl, title, len, style | TAM_STYLE_BOLD, NULL, 0);
        spanlist_append(&sl, " ", 1, style, NULL, 0);
        used += cells + 1;
    }
    char tail[SANDBOX_MAX_INNER_WIDTH + 5];
    size_t dashes = width - used - 1;
    memset(tail, '-', dashes);
    tail[dashes] = '+';
    spanlist_append(&sl, tail, dashes + 1, style, NULL, 0);
    out->logical_block = logical_block;
    out->logical_offset = 0;
    linelist_push(out, &sl);
    if (out->failed) return;
    out->v[out->n - 1].sandbox_id = sb_id;
    out->v[out->n - 1].sandbox_role = 1;
}

static const char *sandbox_title(const tam_sandbox_spec_t *spec)
{
    return spec->title && spec->title[0] ? spec->title : "Shell Sandbox";
}

static void layout_sandbox_toggle(const tam_sandbox_spec_t *spec, int sb_id,
                                  size_t logical_block, int width, linelist_t *out)
{
    static const char prefix[] = "[+] Sandbox: ";
    static const char hint[] = " (-> to try)";
    char href[40];
    snprintf(href, sizeof(href), "tam:sandbox:%d", sb_id);
    const char *title = sandbox_title(spec);
    spanlist_t sl;
    spanlist_init(&sl);
    spanlist_append(&sl, prefix, sizeof(prefix) - 1, TAM_STYLE_LINK, href, 0);
    size_t prefix_width = sizeof(prefix) - 1;
    size_t available = (size_t)width > prefix_width ? (size_t)width - prefix_width : 0;
    size_t cells;
    size_t len = tam_cells_prefix(title, strlen(title), available, &cells);
    spanlist_append(&sl, title, len, TAM_STYLE_LINK, href, 0);
    if (available - cells >= sizeof(hint) - 1) {
        spanlist_append(&sl, hint, sizeof(hint) - 1, TAM_STYLE_LINK, href, 0);
    }
    out->logical_block = logical_block;
    out->logical_offset = 0;
    linelist_push(out, &sl);
    if (out->failed) return;
    out->v[out->n - 1].sandbox_id = sb_id;
    out->v[out->n - 1].sandbox_role = 1;
}

static void sb_push_wrapped_text(linelist_t *out, size_t logical_block,
                                 int sb_id, int role, size_t box_inner_w,
                                 const char *text, unsigned style)
{
    if (text == NULL || text[0] == '\0') return;
    const char *p = text;
    while (*p != '\0') {
        const char *nl = strchr(p, '\n');
        size_t seg_len = nl ? (size_t)(nl - p) : strlen(p);
        if (seg_len == 0) {
            tam_span_t empty = { .text = "", .style = style };
            sb_push_bordered_spans(out, logical_block, sb_id, role,
                                     box_inner_w, &empty, 0);
        } else {
            size_t off = 0;
            while (off < seg_len) {
                size_t take = tam_cells_prefix(p + off, seg_len - off,
                                                 box_inner_w, NULL);
                if (take == 0) break;
                char *chunk = malloc(take + 1);
                if (chunk != NULL) {
                    memcpy(chunk, p + off, take);
                    chunk[take] = '\0';
                    tam_span_t sp = { .text = chunk, .style = style };
                    sb_push_bordered_spans(out, logical_block, sb_id, role,
                                             box_inner_w, &sp, 1);
                    free(chunk);
                }
                off += take;
            }
        }
        if (nl == NULL) break;
        p = nl + 1;
        if (*p == '\0') break;
    }
}

static void sb_push_notice(linelist_t *out, size_t logical_block, int sb_id,
                           size_t box_inner_w, const char *text)
{
    size_t len = strlen(text);
    size_t cells = tam_cells_width(text, len);
    size_t padding = box_inner_w > cells ? box_inner_w - cells : 0;
    char spaces[SANDBOX_MAX_INNER_WIDTH + 1];
    memset(spaces, ' ', padding);
    spaces[padding] = '\0';
    if (padding > 0) {
        tam_span_t spans[] = {
            { .text = spaces },
            { .text = (char *)text, .style = TAM_STYLE_SB_COMP | TAM_STYLE_DIM },
        };
        sb_push_bordered_spans(out, logical_block, sb_id, 2, box_inner_w, spans, 2);
    } else {
        sb_push_wrapped_text(out, logical_block, sb_id, 2, box_inner_w, text,
                             TAM_STYLE_SB_COMP | TAM_STYLE_DIM);
    }
}

static void layout_sandbox_input(const tam_sandbox_state_t *state, const char *prompt,
                                  int sb_id, size_t logical_block, size_t width,
                                  linelist_t *out)
{
    size_t prompt_cells;
    size_t prompt_len = tam_cells_prefix(prompt, strlen(prompt), width - 1, &prompt_cells);
    if (prompt[prompt_len] != '\0') {
        prompt_len = tam_cells_prefix(prompt, strlen(prompt), width / 2, &prompt_cells);
    }
    size_t available = width - prompt_cells;
    const char *input = state->input;
    size_t cursor = state->cursor;
    size_t cursor_cells = tam_cells_width(input, cursor);
    size_t next = cursor;
    int char_cells = 1;
    tam_cells_next(input, state->input_len, &next, NULL, NULL, &char_cells);
    size_t cursor_width = char_cells > 1 && (size_t)char_cells <= available
        ? (size_t)char_cells : 1;
    size_t start = 0;
    /* Scroll input horizontally to keep the cursor and its character visible. */
    while (cursor_cells + cursor_width > available && start < cursor) {
        int cells;
        tam_cells_next(input, cursor, &start, NULL, NULL, &cells);
        cursor_cells -= (size_t)cells;
    }
    size_t input_cells;
    size_t end = start + tam_cells_prefix(input + start, state->input_len - start,
                                             available, &input_cells);

    spanlist_t line;
    sb_begin_body_line(&line);
    spanlist_append(&line, prompt, prompt_len, TAM_STYLE_SB_COMP | TAM_STYLE_SB_BG, NULL, 0);
    tam_sb_tok_t tokens[64];
    size_t ntokens = tam_sandbox_tokenize(input, state->spec->lesson, tokens, 64);
    size_t unstyled = start;
    for (size_t i = 0; i < ntokens; i++) {
        size_t from = tokens[i].start > start ? tokens[i].start : start;
        size_t to = tokens[i].start + tokens[i].len;
        if (to > end) to = end;
        if (to <= from) continue;
        spanlist_append(&line, input + from, to - from,
                        tokens[i].style | TAM_STYLE_SB_BG, NULL, 0);
        unstyled = to;
    }
    spanlist_append(&line, input + unstyled, end - unstyled,
                    TAM_STYLE_SB_USER | TAM_STYLE_SB_BG, NULL, 0);
    sb_end_body_line(out, &line, logical_block, sb_id, 3, available - input_cells);
    if (out->failed) return;
    out->v[out->n - 1].sandbox_cursor_col = (int)(3 + prompt_cells + cursor_cells);
}

static void layout_sandbox_state(const tam_sandbox_spec_t *spec,
                                 const tam_sandbox_state_t *state, int sb_id,
                                 size_t logical_block, int width, linelist_t *out)
{
    size_t box_inner_w = width > 5 ? (size_t)(width - 5) : 1;
    if (box_inner_w > SANDBOX_MAX_INNER_WIDTH) box_inner_w = SANDBOX_MAX_INNER_WIDTH;

    const char *prompt = tam_sandbox_prompt(spec);
    sb_push_border_line(out, logical_block, sb_id, box_inner_w, 1, sandbox_title(spec));

    if (state != NULL) {
        sb_push_notice(out, logical_block, sb_id, box_inner_w,
                       "Practice commands in this sandbox -- Esc to close");
        sb_push_notice(out, logical_block, sb_id, box_inner_w,
                       "Type a command, then press Return or Enter");
    } else {
        sb_push_notice(out, logical_block, sb_id, box_inner_w,
                       "Practice commands in this sandbox -- real terminals may differ slightly.");
    }

    if (spec->goal != NULL && spec->goal[0] != '\0') {
        sb_push_wrapped_text(out, logical_block, sb_id, 2, box_inner_w,
                             "Goals", TAM_STYLE_SB_HINT | TAM_STYLE_BOLD);
        char goal[320];
        snprintf(goal, sizeof(goal), "[%c] %s",
                 state != NULL && state->goal_done ? 'x' : ' ', spec->goal);
        sb_push_wrapped_text(out, logical_block, sb_id, 2, box_inner_w,
                             goal, TAM_STYLE_SB_HINT);
    }

    sb_push_bordered_spans(out, logical_block, sb_id, 2, box_inner_w, NULL, 0);

    if (state != NULL && state->nlog > 0) {
        size_t max_entries = 8;
        size_t start_e = state->nlog > max_entries ? state->nlog - max_entries : 0;
        for (size_t e = start_e; e < state->nlog; e++) {
            const tam_sb_log_entry_t *le = &state->log[e];
            if (le->kind == TAM_SB_LOG_CMD) {
                const char *pr = le->prompt ? le->prompt : "$ ";
                tam_sb_tok_t toks[64];
                size_t ntoks = tam_sandbox_tokenize(le->text, spec->lesson, toks, 64);
                tam_span_t spans[65];
                size_t ns = 0;
                spans[ns++] = (tam_span_t){ .text = (char *)pr, .style = TAM_STYLE_SB_COMP };
                char *bufs[64];
                for (size_t k = 0; k < ntoks && ns < 65; k++) {
                    bufs[k] = malloc(toks[k].len + 1);
                    if (bufs[k] != NULL) {
                        memcpy(bufs[k], le->text + toks[k].start, toks[k].len);
                        bufs[k][toks[k].len] = '\0';
                        spans[ns++] = (tam_span_t){ .text = bufs[k], .style = toks[k].style };
                    }
                }
                sb_push_bordered_spans(out, logical_block, sb_id, 2,
                                         box_inner_w, spans, ns);
                for (size_t k = 0; k < ntoks; k++) free(bufs[k]);
            } else {
                unsigned st = le->kind == TAM_SB_LOG_ERR ? TAM_STYLE_SB_ERR
                            : le->kind == TAM_SB_LOG_NOTE ? TAM_STYLE_SB_HINT
                            : TAM_STYLE_SB_COMP;
                sb_push_wrapped_text(out, logical_block, sb_id, 2, box_inner_w,
                                     le->text, st);
            }
        }
    } else if (spec->init_text != NULL && spec->init_text[0] != '\0') {
        sb_push_wrapped_text(out, logical_block, sb_id, 2, box_inner_w,
                             spec->init_text, TAM_STYLE_SB_COMP);
    }

    if (state != NULL)
        layout_sandbox_input(state, prompt, sb_id, logical_block, box_inner_w, out);
    sb_push_border_line(out, logical_block, sb_id, box_inner_w, 0, NULL);
}

static void document_lines_free(tam_line_t *lines, size_t nlines)
{
    for (size_t i = 0; i < nlines; i++) {
        for (size_t j = 0; j < lines[i].nspans; j++) {
            free(lines[i].spans[j].text);
            free(lines[i].spans[j].href);
        }
        free(lines[i].spans);
    }
    free(lines);
}

static unsigned html_span_style(unsigned char style)
{
    switch (style) {
    case TAM_RENDER_STYLE_H1:
    case TAM_RENDER_STYLE_H2:
    case TAM_RENDER_STYLE_H3: return TAM_STYLE_HEADING;
    case TAM_RENDER_STYLE_BOLD:
    case TAM_RENDER_STYLE_HANGING_PREFIX:
    case TAM_RENDER_STYLE_TABLE_HDR: return TAM_STYLE_BOLD;
    case TAM_RENDER_STYLE_ITALIC: return TAM_STYLE_ITALIC;
    case TAM_RENDER_STYLE_CODE:
    case TAM_RENDER_STYLE_PREFORMATTED: return TAM_STYLE_CODE;
    case TAM_RENDER_STYLE_STRIKE:
    case TAM_RENDER_STYLE_QUOTE:
    case TAM_RENDER_STYLE_RULE: return TAM_STYLE_DIM;
    default: return 0;
    }
}

static int project_spans(spanlist_t *out, const char *text, size_t len,
                         const off_t *bytes, const struct tam_render_styles *styles,
                         const struct tam_render_links *links, size_t *si, size_t *li,
                         int link_base, const reader_part_t *part)
{
    for (size_t i = 0; i < len;) {
        off_t byte = bytes ? bytes[i] : (off_t)i;
        while (*si < styles->count && styles->spans[*si].end <= byte) ++*si;
        while (*li < links->span_count && links->spans[*li].end <= byte) ++*li;
        unsigned style = part ? part->style : 0;
        off_t until = INT64_MAX;
        if (*si < styles->count) {
            const struct tam_render_span *span = &styles->spans[*si];
            until = span->start;
            if (span->start <= byte) {
                style |= html_span_style(span->style);
                until = span->end;
            }
        }
        if (part && part->level_style) {
            off_t edge = part->level_start;
            if (part->level_start <= byte && byte < part->level_end) {
                style = (style & ~TAM_STYLE_DIM) | part->level_style;
                edge = part->level_end;
            }
            if (edge > byte && edge < until) until = edge;
        }
        const char *href = NULL;
        int id = 0;
        if (*li < links->span_count) {
            const struct tam_render_link_span *span = &links->spans[*li];
            off_t edge = span->start;
            if (edge <= byte) {
                href = links->items[span->link_index].url;
                id = link_base + (int)span->link_index + 1;
                style |= TAM_STYLE_LINK;
                edge = span->end;
            }
            if (edge < until) until = edge;
        }
        size_t end = i + 1;
        while (end < len && (bytes ? bytes[end] : (off_t)end) < until) end++;
        if (spanlist_append(out, text + i, end - i, style, href, id) < 0)
            return -1;
        i = end;
    }
    return 0;
}

/* Discover bare URLs on decoded text, before a width can split them.
 * Existing link occurrences keep their IDs and delimit scan ranges. */
static int reader_manual_links(struct tam_render_buf *b)
{
    struct tam_render_links *links = &b->links;
    struct tam_render_link_span *old = links->spans;
    size_t count = links->span_count;
    links->spans = NULL;
    links->span_count = links->span_cap = 0;
    size_t i = 0;
    for (size_t k = 0; k <= count; k++) {
        size_t stop = k < count ? (size_t)old[k].start : b->len;
        while (i < stop) {
            size_t scheme = i + 8 <= stop && !strncasecmp(b->data + i, "https://", 8) ? 8 :
                            i + 7 <= stop && !strncasecmp(b->data + i, "http://", 7) ? 7 : 0;
            if (!scheme || (i && (isalnum((unsigned char)b->data[i - 1]) ||
                                  strchr("+.-/", b->data[i - 1])))) {
                i++;
                continue;
            }
            size_t end, resume;
            char *url = manual_url(b->data, stop, i, scheme, &end, &resume);
            if (url) {
                ssize_t id = tam_render_links_add_item(links, url, strlen(url), (off_t)i);
                free(url);
                if (id < 0 || !tam_render_links_push_span(links, (off_t)i, (off_t)end, (size_t)id))
                    goto fail;
            }
            i = resume;
        }
        if (k < count) {
            if (!tam_render_links_push_span(links, old[k].start, old[k].end, old[k].link_index))
                goto fail;
            i = (size_t)old[k].end;
        }
    }
    free(old);
    return 0;
fail:
    free(old);
    return -1;
}

static void reader_part_free(reader_part_t *part)
{
    tam_html_document_free(part->html);
#ifdef TAM_GUIDE_GUI
    free(part->text);
    tam_render_blocks_free(&part->blocks);
    tam_render_styles_free(&part->styles);
    tam_render_links_free(&part->links);
#endif
    table_free(part->table);
    free(part->id);
    char **anchors = part->table_anchors.data;
    for (size_t i = 0; i < part->table_anchors.len; i++) free(anchors[i]);
    tam_vec_free(&part->table_anchors);
}

static int reader_part_add(reader_layout_t *layout, reader_part_t part)
{
    if (tam_vec_push(&layout->parts, &part) < 0) {
        reader_part_free(&part);
        return -1;
    }
    return 0;
}

static void reader_level_style(reader_part_t *part, const struct tam_render_buf *buf,
                               const char *src, size_t len)
{
    if (part->kind != READER_LEVEL || !buf->len) return;
    part->style |= TAM_STYLE_DIM;
    size_t cursor = 0;
    tam_tag_t tag, close;
    while (next_tag(src, len, &cursor, &tag)) {
        char cls[16];
        if (!tam_tag_is(&tag, "span", 0) ||
            !tam_tag_attr(src, &tag, "class", cls, sizeof(cls)) ||
            strlen(cls) != 5 || strncmp(cls, "lvl-", 4) ||
            cls[4] < '0' || cls[4] > '3')
            continue;
        size_t at = tag.end;
        if (!next_tag(src, len, &at, &close) || !tam_tag_is(&close, "span", 1))
            continue;
        char *label = plain_fragment(src + tag.end, close.start - tag.end);
        if (label) {
            const char *match = *label ? strstr(buf->data, label) : NULL;
            if (match) {
                part->level_style = TAM_STYLE_LVL_0 << (cls[4] - '0');
                part->level_start = (off_t)(match - buf->data);
                part->level_end = part->level_start + (off_t)strlen(label);
                if (part->level_start > 0 && match[-1] == ' ')
                    part->level_start--;
            }
            free(label);
        }
        break;
    }
}

static int reader_add_html(reader_layout_t *layout, reader_part_t part,
                           const char *src, size_t len, int width, bool manual)
{
    struct tam_render_buf buf = {0};
    tam_render_html_reader(&buf, src, len, width);
    if (buf.oom || buf.len > (SIZE_MAX - 8) / 16 ||
        (manual && reader_manual_links(&buf) < 0) ||
        buf.links.count > (size_t)(INT_MAX - layout->next_link_id))
        goto fail;
    if (!buf.len) {
        reader_part_free(&part);
        tam_render_buf_free(&buf);
        return 0;
    }
    part.link_base = layout->next_link_id;
    reader_level_style(&part, &buf, src, len);
    layout->next_link_id += (int)buf.links.count;
    part.html = tam_html_document_from_text(&buf, width);
    if (!part.html) goto fail;
#ifdef TAM_GUIDE_GUI
    part.text = buf.data;
    part.text_len = buf.len;
    part.blocks = buf.blocks;
    buf.data = NULL;
    buf.blocks = (struct tam_render_blocks){0};
#endif
    tam_render_buf_free(&buf);
    return reader_part_add(layout, part);
fail:
    reader_part_free(&part);
    tam_render_buf_free(&buf);
    return -1;
}

static int reader_add_cell(reader_layout_t *layout, tam_table_row_t *row,
                           const char *src, size_t len, size_t colspan, bool header,
                           bool manual)
{
    struct tam_render_buf buf = {0};
    spanlist_t spans = {0};
    size_t si = 0, li = 0;
    tam_render_html_reader(&buf, src, len, 72);
    if (buf.oom || (manual && reader_manual_links(&buf) < 0) ||
        buf.links.count > (size_t)(INT_MAX - layout->next_link_id))
        goto fail;
    while (buf.len && isspace((unsigned char)buf.data[buf.len - 1]))
        buf.len--;
    if (project_spans(&spans, buf.data, buf.len, NULL, &buf.styles, &buf.links,
                      &si, &li, layout->next_link_id, NULL) < 0)
        goto fail;
    if (row->ncells == row->cap_cells) {
        size_t cap = row->cap_cells ? row->cap_cells * 2 : 4;
        void *next = tam_reallocarray(row->cells, cap, sizeof(*row->cells));
        if (!next) goto fail;
        row->cells = next;
        row->cap_cells = cap;
    }
    row->cells[row->ncells++] = (tam_table_cell_t){
        .runs = spans.v, .nruns = spans.n, .is_header = header, .colspan = colspan,
    };
    row->is_header_row |= header;
    layout->next_link_id += (int)buf.links.count;
    tam_render_buf_free(&buf);
    return 0;
fail:
    spanlist_free(&spans);
    tam_render_buf_free(&buf);
    return -1;
}

#ifdef TAM_GUIDE_GUI
/* The window shows a two-column table as a list of terms. The console
 * keeps its columns. Other tables are left as they are. */
static bool guide_pairs(reader_part_t *part, const char *src, size_t len,
                        bool manual)
{
    static const char open[] = "<table>", shut[] = "</table>";
    size_t n = sizeof(open) - 1 + len + sizeof(shut) - 1;
    char *html = malloc(n);
    if (!html) return false;
    memcpy(html, open, sizeof(open) - 1);
    memcpy(html + sizeof(open) - 1, src, len);
    memcpy(html + sizeof(open) - 1 + len, shut, sizeof(shut) - 1);
    struct tam_render_buf buf = {0};
    tam_render_html_reader_lists(&buf, html, n, 72);
    free(html);
    bool ok = !buf.oom && (!manual || reader_manual_links(&buf) == 0);
    bool list = ok && buf.len > 0;
    for (size_t i = 0; i < buf.blocks.count; i++)
        if (buf.blocks.items[i].kind == TAM_RENDER_BLOCK_TABLE) list = false;
    if (list) {
        part->text = buf.data;
        part->text_len = buf.len;
        part->blocks = buf.blocks;
        part->styles = buf.styles;
        part->links = buf.links;
        buf.data = NULL;
        buf.blocks = (struct tam_render_blocks){0};
        buf.styles = (struct tam_render_styles){0};
        buf.links = (struct tam_render_links){0};
    }
    tam_render_buf_free(&buf);
    return ok;
}
#endif

static int reader_add_table(reader_layout_t *layout, reader_part_t part,
                            const char *src, size_t len, bool manual)
{
    tam_table_t *table = calloc(1, sizeof(*table));
    if (!table) { reader_part_free(&part); return -1; }
    part.table = table;
    part.table_anchors = TAM_VEC_INIT(char *);
    size_t cursor = 0, cell_start = 0, columns = 0, colspan = 1;
    bool active_cell = false, header = false;
    tam_tag_t tag;
    for (;;) {
        bool next = next_tag(src, len, &cursor, &tag);
        bool row = next && tam_tag_is(&tag, "tr", 0);
        bool cell = next && (tam_tag_is(&tag, "td", 0) || tam_tag_is(&tag, "th", 0));
        bool ends_cell = !next || row || cell || tam_tag_is(&tag, "td", 1) ||
                         tam_tag_is(&tag, "th", 1) || tam_tag_is(&tag, "tr", 1);
        if (active_cell && ends_cell) {
            size_t stop = next ? tag.start : len;
            if (reader_add_cell(layout, &table->rows[table->nrows - 1],
                                src + cell_start, stop - cell_start,
                                colspan, header, manual) < 0)
                goto fail;
            active_cell = false;
            columns += colspan;
            if (columns > table->ncols) table->ncols = columns;
        }
        if (!next) break;
        if (!tag.closing) {
            const char *attrs = src + tag.attrs;
            const char *end = src + tag.end - 1;
            char *id = extract_attr(attrs, end, "id");
            if (id && tam_vec_push(&part.table_anchors, &id) < 0) { free(id); goto fail; }
            if (tam_tag_is(&tag, "a", 0)) {
                char *name = extract_attr(attrs, end, "name");
                if (name && tam_vec_push(&part.table_anchors, &name) < 0) { free(name); goto fail; }
            }
        }
        if (row || (cell && !table->nrows)) {
            if (table->nrows == table->cap_rows) {
                size_t cap = table->cap_rows ? table->cap_rows * 2 : 4;
                void *grown = tam_reallocarray(table->rows, cap, sizeof(*table->rows));
                if (!grown) goto fail;
                table->rows = grown;
                table->cap_rows = cap;
            }
            table->rows[table->nrows++] = (tam_table_row_t){0};
            columns = 0;
        }
        if (cell) {
            char value[8];
            colspan = tam_tag_attr(src, &tag, "colspan", value, sizeof(value))
                ? num_ufield(value, 1) : 1;
            if (!colspan || colspan > 64) colspan = 1;
            cell_start = tag.end;
            header = tam_tag_is(&tag, "th", 0);
            active_cell = true;
        }
    }
    if (!table->ncols) { reader_part_free(&part); return 0; }
#ifdef TAM_GUIDE_GUI
    if (!guide_pairs(&part, src, len, manual)) goto fail;
#endif
    return reader_part_add(layout, part);
fail:
    reader_part_free(&part);
    return -1;
}

static tam_tag_t reader_close_tag(const char *src, size_t len, tam_tag_t open)
{
    size_t cursor = open.end;
    tam_tag_t tag;
    size_t depth = 1;
    while (next_tag(src, len, &cursor, &tag)) {
        if (tam_tag_is(&open, "head", 0) && tam_tag_is(&tag, "body", 0))
            return (tam_tag_t){ .start = tag.start, .end = tag.start };
        if (tam_tag_is(&tag, open.name, 0)) depth++;
        if (tam_tag_is(&tag, open.name, 1) && --depth == 0) return tag;
    }
    return (tam_tag_t){ .start = len, .end = len };
}

static void reader_head_tag(tam_document_t *doc, const char *src,
                            size_t len, const tam_tag_t *tag)
{
    if (tam_tag_is(tag, "title", 0)) {
        tam_tag_t close = reader_close_tag(src, len, *tag);
        char *title = tam_html_decode_entities(src + tag->end, close.start - tag->end);
        if (!title) return;
        char *begin = title;
        while (isspace((unsigned char)*begin)) begin++;
        size_t size = strlen(begin);
        while (size && isspace((unsigned char)begin[size - 1])) size--;
        if (!size) { free(title); return; }
        memmove(title, begin, size);
        title[size] = '\0';
        free(doc->title);
        doc->title = title;
        return;
    }
    if (!tam_tag_is(tag, "meta", 0) && !tam_tag_is(tag, "link", 0)) return;
    bool meta = tam_tag_is(tag, "meta", 0);
    const char *attrs = src + tag->attrs;
    const char *end = src + tag->end - 1;
    char *name = extract_attr(attrs, end, meta ? "name" : "rel");
    if (!name) return;
    char **target = !strcasecmp(name, "next") ? &doc->nav_next :
                    !strcasecmp(name, "prev") ? &doc->nav_prev :
                    !strcasecmp(name, "up") ? &doc->nav_up :
                    !strcasecmp(name, "top") ? &doc->nav_top : NULL;
    if (target) {
        char *value = extract_attr(attrs, end, meta ? "content" : "href");
        if (value) { free(*target); *target = value; }
    }
    free(name);
}

static const char *reader_label(const char *src, const tam_tag_t *tag)
{
    char value[128];
    if (tam_tag_is(tag, "aside", 0) &&
        tam_tag_attr(src, tag, "class", value, sizeof(value))) {
        static const struct { const char *key, *label; } labels[] = {
            { "note", "Note:" }, { "tip", "Tip:" }, { "caution", "Caution:" },
            { "tamlinux", "On Tamlinux:" }, { "why", "Why:" },
            { "peek", "Peek under the hood:" },
        };
        char *save = NULL;
        for (char *word = strtok_r(value, " \t\r\n", &save); word;
             word = strtok_r(NULL, " \t\r\n", &save)) {
            for (size_t i = 0; i < TAM_ARRAY_LEN(labels); i++)
                if (!strcmp(word, labels[i].key)) return labels[i].label;
        }
    }
    if (tam_tag_is(tag, "pre", 0) &&
        tam_tag_attr(src, tag, "data-risk", value, sizeof(value))) {
        static const struct { const char *key, *label; } labels[] = {
            { "read-only", "[read-only]" }, { "scratch", "[scratch directory]" },
            { "user", "[changes your files]" }, { "system", "[changes the system]" },
            { "boot", "[affects boot]" },
        };
        for (size_t i = 0; i < TAM_ARRAY_LEN(labels); i++)
            if (!strcmp(value, labels[i].key)) return labels[i].label;
    }
    return NULL;
}

static int reader_scan(tam_document_t *doc, reader_layout_t *layout,
                       const char *src, size_t len, int width, bool manual)
{
    size_t breadcrumb_start = 0, breadcrumb_end = 0;
    doc->location = extract_location(src, len, &breadcrumb_start, &breadcrumb_end);
    size_t start = 0, cursor = 0;
    unsigned box = 0, box_serial = 0, box_depth = 0;
    bool box_header = false, tight = false;
    tam_tag_t tag;
    while (next_tag(src, len, &cursor, &tag)) {
        reader_part_t part = { .box = box };
        tam_tag_t close = tag;
        bool head = tam_tag_is(&tag, "head", 0);
        bool breadcrumb = breadcrumb_end && tag.start == breadcrumb_start;
        bool box_tag = tam_tag_is(&tag, "tam-box", tag.closing);
        bool paragraph = tam_tag_is(&tag, "p", 0);
        bool pre = tam_tag_is(&tag, "pre", 0);
        bool skip_body = tam_tag_is(&tag, "script", 0) || tam_tag_is(&tag, "style", 0);
        if (skip_body) {
            cursor = reader_close_tag(src, len, tag).end;
            continue;
        }
        if (head || tam_tag_is(&tag, "title", 0)) {
            close = reader_close_tag(src, len, tag);
        } else if (breadcrumb) {
            close.end = breadcrumb_end;
        } else if (tam_tag_is(&tag, "table", 0)) {
            part.kind = READER_TABLE;
            close = reader_close_tag(src, len, tag);
        } else if (tam_tag_is(&tag, "tam-sandbox", 0)) {
            part.kind = READER_SANDBOX;
        } else if (tam_tag_is(&tag, "hr", 0)) {
            part.kind = READER_RULE;
        } else if (paragraph) {
            char attr[40];
            if (tam_tag_attr(src, &tag, "class", attr, sizeof(attr)) && !strcmp(attr, "level-line")) {
                part.kind = READER_LEVEL;
                if (tam_tag_attr(src, &tag, "data-level-marker", attr, sizeof(attr))) {
                    if (!strcmp(attr, "page")) part.level_marker = LEVEL_PAGE;
                    if (!strcmp(attr, "section")) part.level_marker = LEVEL_SECTION;
                    if (!strcmp(attr, "hidden")) part.level_marker = LEVEL_HIDDEN;
                }
            }
            if (tam_tag_attr(src, &tag, "align", attr, sizeof(attr)))
                part.align = !strcasecmp(attr, "right") ? ALIGN_RIGHT :
                             !strcasecmp(attr, "center") ? ALIGN_CENTER : ALIGN_LEFT;
            if (part.kind == READER_LEVEL || part.align || box_header)
                close = reader_close_tag(src, len, tag);
        }

        const char *label = reader_label(src, &tag);
        bool special = head || breadcrumb || tam_tag_is(&tag, "title", 0) || box_tag ||
                       part.kind != READER_HTML || part.align || (paragraph && box_header);
        if ((special || label) &&
            reader_add_html(layout, (reader_part_t){ .box = box },
                            src + start, tag.start - start, width, manual) < 0)
            return -1;
        if (label && reader_add_html(layout, (reader_part_t){ .box = box, .style = TAM_STYLE_BOLD },
                                    label, strlen(label), width, false) < 0)
            return -1;
        if (!special) {
            reader_head_tag(doc, src, len, &tag);
            if (label) start = tag.start;
            if (pre) cursor = reader_close_tag(src, len, tag).end;
            continue;
        }

        if (head) {
            size_t at = tag.end;
            tam_tag_t child;
            while (next_tag(src, close.start, &at, &child)) {
                reader_head_tag(doc, src, close.start, &child);
                if (tam_tag_is(&child, "script", 0) || tam_tag_is(&child, "style", 0) ||
                    tam_tag_is(&child, "title", 0))
                    at = reader_close_tag(src, close.start, child).end;
            }
        } else if (tam_tag_is(&tag, "title", 0)) {
            reader_head_tag(doc, src, len, &tag);
        } else if (box_tag) {
            if (!tag.closing && box_depth++ == 0) {
                char attr[32];
                box = ++box_serial;
                box_header = true;
                tight = tam_tag_attr(src, &tag, "class", attr, sizeof(attr)) && !strcmp(attr, "tight");
            } else if (tag.closing && box_depth && --box_depth == 0) {
                box = 0;
                box_header = false;
            }
        } else if (part.kind == READER_SANDBOX) {
            size_t before = doc->nsandboxes;
            close.end = parse_tam_sandbox(doc, src, len, &tag);
            if (doc->nsandboxes != before) {
                part.sandbox = (int)doc->nsandboxes;
                part.id = extract_attr(src + tag.attrs, src + tag.end - 1, "id");
                if (reader_part_add(layout, part) < 0) return -1;
            }
        } else if (part.kind == READER_TABLE) {
            part.id = extract_attr(src + tag.attrs, src + tag.end - 1, "id");
            if (reader_add_table(layout, part, src + tag.end, close.start - tag.end, manual) < 0)
                return -1;
        } else if (part.kind == READER_RULE) {
            part.id = extract_attr(src + tag.attrs, src + tag.end - 1, "id");
            if (reader_part_add(layout, part) < 0) return -1;
        } else if (!breadcrumb) {
            if (box_header) {
                part.box_header = true;
                part.tight = tight;
                box_header = false;
            }
            if (part.kind == READER_LEVEL)
                part.align = ALIGN_RIGHT;
            if (reader_add_html(layout, part, src + tag.start, close.end - tag.start,
                                width, manual) < 0)
                return -1;
        }
        start = cursor = close.end;
    }
    return reader_add_html(layout, (reader_part_t){ .box = box },
                           src + start, len - start, width, manual);
}

static size_t reader_position(struct tam_position position)
{
    return (size_t)position.byte * 16 + 8 - position.tab_left;
}

static int project_html_part(const reader_part_t *part, int width, linelist_t *out)
{
    if (tam_html_document_reflow(part->html, width) < 0) return -1;
    size_t count = tam_html_document_row_count(part->html);
    size_t capacity = tam_render_row_capacity(width);
    char *text = malloc(capacity);
    off_t *bytes = tam_reallocarray(NULL, capacity, sizeof(*bytes));
    if (!text || !bytes) { free(text); free(bytes); return -1; }

    const struct tam_render_styles *styles = tam_html_document_styles(part->html);
    const struct tam_render_links *links = tam_html_document_links(part->html);
    size_t si = 0, li = 0;
    for (size_t row = 0; row < count; row++) {
        struct tam_position position;
        if (!tam_html_document_row_position(part->html, row, &position) ||
            tam_html_document_row_bytes(part->html, row, text, bytes) != TAM_RENDER_ROW)
            goto fail;
        out->logical_offset = reader_position(position);
        spanlist_t spans = {0};
        if (project_spans(&spans, text, strlen(text), bytes, styles, links,
                          &si, &li, part->link_base, part) < 0) {
            spanlist_free(&spans);
            goto fail;
        }
        linelist_push(out, &spans);
        if (out->failed) goto fail;
        tam_line_t *line = &out->v[out->n - 1];
        if (part->align == ALIGN_CENTER) align_center(line, width);
        if (part->align == ALIGN_RIGHT && (part->kind != READER_LEVEL || count == 1))
            align_right(line, width);
    }
    free(bytes);
    free(text);
    return 0;
fail:
    free(bytes);
    free(text);
    return -1;
}

static int project_reader_part(const tam_document_t *doc, const reader_part_t *part,
                               size_t index, int width, linelist_t *out)
{
    out->logical_block = index;
    out->logical_offset = 0;
    switch (part->kind) {
    case READER_SANDBOX:
        layout_sandbox_toggle(&doc->sandboxes[part->sandbox - 1], part->sandbox,
                              index, width, out);
        return 0;
    case READER_TABLE:
        layout_table(out, part->table, width);
        return 0;
    case READER_RULE: {
        char rule[73];
        size_t len = width > 72 ? 72 : (size_t)width;
        memset(rule, '-', len);
        spanlist_t spans = {0};
        if (spanlist_append(&spans, rule, len, 0, NULL, 0) < 0) return -1;
        linelist_push(out, &spans);
        return 0;
    }
    case READER_HTML:
    case READER_LEVEL:
        return project_html_part(part, width, out);
    }
    return -1;
}

static void reader_take_line(linelist_t *out, tam_line_t *line)
{
    if (!linelist_grow(out)) return;
    out->v[out->n++] = *line;
    *line = (tam_line_t){0};
}

static int project_reader_box(const tam_document_t *doc, const reader_part_t *parts,
                              size_t first, size_t last, int width, linelist_t *out)
{
    if (project_reader_part(doc, &parts[first], first, width, out) < 0 || out->failed)
        return -1;
    if (!out->n) return 0;
    size_t header = out->n - 1, header_width = line_display_width(&out->v[header]);
    size_t inner = header_width > 2 ? header_width - 2 : 0;
    linelist_t body = {0};
    int body_width = width > 5 ? width - 5 : 1;
    for (size_t i = first + 1; i < last; i++) {
        body.logical_block = i;
        body.logical_offset = 0;
        if (i > first + 1 && parts[i - 1].kind != READER_LEVEL)
            linelist_blank(&body);
        reader_part_t part = parts[i];
        if (part.kind == READER_LEVEL) part.align = ALIGN_LEFT;
        if (project_reader_part(doc, &part, i, body_width, &body) < 0 || body.failed)
            goto fail;
    }
    for (size_t i = 0; i < body.n; i++) {
        size_t cells = line_display_width(&body.v[i]);
        if (cells > inner) inner = cells;
    }
    size_t dash = inner + 5 > header_width + 2 ? inner + 5 - header_width - 2 : 1;
    char *tail = malloc(dash + 2);
    if (!tail) goto fail;
    tail[0] = ' ';
    memset(tail + 1, '-', dash);
    tail[dash + 1] = '+';
    tam_line_t *top = &out->v[header];
    spanlist_t spans = { .v = top->spans, .n = top->nspans, .cap = top->nspans };
    int ok = spanlist_append(&spans, tail, dash + 2, 0, NULL, 0);
    free(tail);
    top->spans = spans.v;
    top->nspans = spans.n;
    if (ok < 0) goto fail;

    for (size_t i = 0; i < body.n; i++) {
        tam_line_t *line = &body.v[i];
        size_t block = line->logical_block;
        if (parts[block].kind == READER_LEVEL && line->nspans &&
            (i == 0 || !body.v[i - 1].nspans || body.v[i - 1].logical_block != block) &&
            (i + 1 == body.n || !body.v[i + 1].nspans || body.v[i + 1].logical_block != block))
            align_right(line, (int)inner);
    }
    layout_box_push_border(out, first, " |", ' ', inner + 2, "|");
    for (size_t i = 0; i < body.n; i++) {
        tam_line_t *line = &body.v[i];
        size_t cells = line_display_width(line);
        if (!pad_line_left(line, 3)) goto fail;
        memcpy(line->spans[0].text, " | ", 3);
        size_t pad = inner - cells + 1;
        char *right = malloc(pad + 1);
        if (!right) goto fail;
        memset(right, ' ', pad);
        right[pad] = '|';
        spans = (spanlist_t){ .v = line->spans, .n = line->nspans, .cap = line->nspans };
        ok = spanlist_append(&spans, right, pad + 1, 0, NULL, 0);
        free(right);
        line->spans = spans.v;
        line->nspans = spans.n;
        if (ok < 0) goto fail;
        reader_take_line(out, line);
        if (out->failed) goto fail;
    }
    free(body.v);
    layout_box_push_border(out, last - 1, " |", ' ', inner + 2, "|");
    layout_box_push_border(out, last - 1, " +", '-', inner + 2, "+");
    return 0;

fail:
    document_lines_free(body.v, body.n);
    return -1;
}

int tam_document_reflow(tam_document_t *doc, int width)
{
    if (!doc || !doc->layout || width < 1) return -1;
    reader_layout_t *layout = doc->layout;
    const reader_part_t *parts = layout->parts.data;
    linelist_t out = {0};
    size_t lead = 0;
    for (size_t i = 0; i < layout->parts.len;) {
        size_t next = i + 1;
        out.logical_block = i;
        out.logical_offset = 0;
        if (i && parts[i - 1].kind != READER_LEVEL && !parts[i].tight)
            linelist_blank(&out);
        int ok;
        if (parts[i].box_header && parts[i].box) {
            while (next < layout->parts.len && parts[next].box == parts[i].box)
                next++;
            ok = project_reader_box(doc, parts, i, next, width, &out);
        } else {
            ok = project_reader_part(doc, &parts[i], i, width, &out);
        }
        if (ok < 0 || out.failed) {
            document_lines_free(out.v, out.n);
            return -1;
        }
        if (parts[i].kind == READER_LEVEL && lead == i)
            lead = next;
        i = next;
    }
    size_t nlead = 0;
    while (nlead < out.n && out.v[nlead].logical_block < lead) nlead++;
    if (!out.n) linelist_push_blank(&out);
    if (out.failed) {
        document_lines_free(out.v, out.n);
        return -1;
    }
    document_lines_free(doc->lines, doc->nlines);
    doc->lines = out.v;
    doc->nlines = out.n;
    doc->nlead = nlead;
    return 0;
}

static tam_document_t *render_document(const char *src, size_t len, int width, bool manual)
{
    if (!src || width < 1) return NULL;
    tam_document_t *doc = calloc(1, sizeof(*doc));
    reader_layout_t *layout = calloc(1, sizeof(*layout));
    if (!doc || !layout) { free(doc); free(layout); return NULL; }
    layout->parts = TAM_VEC_INIT(reader_part_t);
    doc->layout = layout;
    doc->title = strdup("tam");
    if (!doc->title || reader_scan(doc, layout, src, len, width, manual) < 0 ||
        tam_document_reflow(doc, width) < 0) {
        tam_document_free(doc);
        return NULL;
    }
    return doc;
}

tam_document_t *tam_doc_render_html(const char *src, size_t len, int width)
{
    return render_document(src, len, width, false);
}

tam_document_t *tam_doc_render_man_html(const char *src, size_t len, int width)
{
    return render_document(src, len, width, true);
}

int tam_document_html_line(const tam_document_t *doc, size_t block, size_t position)
{
    /* A sandbox can temporarily replace a range of rows from a single part.
     * Select the closest visible row in the part; an exact position wins. */
    int best = -1;
    size_t best_position = 0;
    for (size_t row = 0; row < doc->nlines; row++) {
        const tam_line_t *line = &doc->lines[row];
        if (line->logical_block < block) continue;
        if (line->logical_block > block) break;
        if (best < 0 || (line->logical_offset <= position &&
            (line->logical_offset > best_position ||
             (line->logical_offset == best_position &&
              doc->lines[best].nspans == 0 && line->nspans > 0)))) {
            best = (int)row;
            best_position = line->logical_offset;
        }
    }
    return best;
}

int tam_document_anchor_line(const tam_document_t *doc, const char *id)
{
    if (!doc || !doc->layout || !id || !*id) return -1;
    const reader_layout_t *layout = doc->layout;
    const reader_part_t *parts = layout->parts.data;
    for (int folded = 0; folded < 2; folded++) {
        int (*compare)(const char *, const char *) = folded ? strcasecmp : strcmp;
        for (size_t i = 0; i < layout->parts.len; i++) {
            const reader_part_t *part = &parts[i];
            if (part->id && !compare(part->id, id))
                return tam_document_html_line(doc, i, 0);
            if (part->kind == READER_TABLE) {
                char *const *anchors = part->table_anchors.data;
                for (size_t j = 0; j < part->table_anchors.len; j++)
                    if (!compare(anchors[j], id))
                        return tam_document_html_line(doc, i, 0);
            }
            if (!part->html) continue;
            const struct tam_render_links *links = tam_html_document_links(part->html);
            for (size_t j = 0; j < links->anchor_count; j++) {
                const struct tam_render_anchor *anchor = &links->anchors[j];
                if (!compare(anchor->id, id))
                    return tam_document_html_line(doc, i,
                        reader_position((struct tam_position){.byte = anchor->byte}));
            }
        }
    }
    return -1;
}

void tam_document_free(tam_document_t *doc)
{
    if (!doc) return;
    document_lines_free(doc->lines, doc->nlines);
    spanlist_free(&(spanlist_t){ .v = doc->location.spans, .n = doc->location.nspans });
    for (size_t i = 0; i < doc->nsandboxes; i++)
        tam_sandbox_spec_free(&doc->sandboxes[i]);
    free(doc->sandboxes);
    free(doc->folds);
    free(doc->title);
    free(doc->revision);
    free(doc->nav_next);
    free(doc->nav_prev);
    free(doc->nav_up);
    free(doc->nav_top);
    reader_layout_t *layout = doc->layout;
    if (layout) {
        reader_part_t *parts = layout->parts.data;
        for (size_t i = 0; i < layout->parts.len; i++) reader_part_free(&parts[i]);
        tam_vec_free(&layout->parts);
        free(layout);
    }
    free(doc);
}

int tam_document_sync_sandbox(tam_document_t *doc, int content_width,
                              int sandbox_id, const tam_sandbox_state_t *state,
                              int expanded)
{
    if (doc == NULL || doc->sandboxes == NULL || sandbox_id < 1 ||
        (size_t)sandbox_id > doc->nsandboxes || content_width < 1)
        return -1;

    size_t first = doc->nlines, last = 0;
    size_t logical_block = 0;
    for (size_t i = 0; i < doc->nlines; i++) {
        if (doc->lines[i].sandbox_id == sandbox_id) {
            if (first == doc->nlines) {
                first = i;
                logical_block = doc->lines[i].logical_block;
            }
            last = i + 1;
        }
    }
    if (first >= last) return -1;

    linelist_t nl;
    memset(&nl, 0, sizeof(nl));
    const tam_sandbox_spec_t *spec = &doc->sandboxes[sandbox_id - 1];
    if (expanded) {
        layout_sandbox_state(spec, state, sandbox_id, logical_block, content_width, &nl);
    } else {
        layout_sandbox_toggle(spec, sandbox_id, logical_block, content_width, &nl);
    }
    if (nl.n == 0 || nl.failed) {
        document_lines_free(nl.v, nl.n);
        return -1;
    }

    size_t old_count = last - first;
    size_t new_nlines = doc->nlines - old_count + nl.n;
    tam_line_t *merged = malloc(new_nlines * sizeof(*merged));
    if (merged == NULL) {
        document_lines_free(nl.v, nl.n);
        return -1;
    }
    if (first > 0) memcpy(merged, doc->lines, first * sizeof(*merged));
    memcpy(merged + first, nl.v, nl.n * sizeof(*merged));
    if (last < doc->nlines) {
        memcpy(merged + first + nl.n, doc->lines + last,
               (doc->nlines - last) * sizeof(*merged));
    }
    for (size_t i = first; i < last; i++) {
        for (size_t j = 0; j < doc->lines[i].nspans; j++) {
            free(doc->lines[i].spans[j].text);
            free(doc->lines[i].spans[j].href);
        }
        free(doc->lines[i].spans);
    }
    free(doc->lines);
    free(nl.v);
    doc->lines = merged;
    doc->nlines = new_nlines;
    return 0;
}

char *tam_document_text(const tam_document_t *doc)
{
    tam_str_t s = tam_str_new("");

    if (doc->location.nspans > 0) {
        for (size_t j = 0; j < doc->location.nspans; j++)
            s = tam_str_cat(s, doc->location.spans[j].text);
        s = tam_str_cat(s, "\n\n");
    }

    for (size_t i = 0; i < doc->nlines; i++) {
        for (size_t j = 0; j < doc->lines[i].nspans; j++) {
            s = tam_str_cat(s, doc->lines[i].spans[j].text);
        }
        s = tam_str_cat(s, "\n");
    }

    /* The revision stamp is pager chrome, not a page line, but plain text has
     * no chrome: keep it here so the corpus build and guides can check it. */
    if (doc->revision != NULL && doc->revision[0] != '\0') {
        s = tam_str_cat(s, "\n");
        s = tam_str_cat(s, doc->revision);
        s = tam_str_cat(s, "\n");
    }

    const char **links = NULL;
    size_t nlinks = 0;
    for (size_t j = 0; j < doc->location.nspans; j++) {
        const char *h = doc->location.spans[j].href;
        if (h == NULL) continue;
        int seen = 0;
        for (size_t k = 0; k < nlinks; k++)
            if (strcmp(links[k], h) == 0) { seen = 1; break; }
        if (!seen) {
            links = realloc(links, (nlinks + 1) * sizeof(*links));
            links[nlinks++] = h;
        }
    }
    for (size_t i = 0; i < doc->nlines; i++) {
        for (size_t j = 0; j < doc->lines[i].nspans; j++) {
            const char *h = doc->lines[i].spans[j].href;
            if (h == NULL) {
                continue;
            }
            int seen = 0;
            for (size_t k = 0; k < nlinks; k++) {
                if (strcmp(links[k], h) == 0) {
                    seen = 1;
                    break;
                }
            }
            if (!seen) {
                links = realloc(links, (nlinks + 1) * sizeof(*links));
                links[nlinks++] = h;
            }
        }
    }

    if (nlinks > 0) {
        s = tam_str_cat(s, "\nLinks:\n");
        for (size_t k = 0; k < nlinks; k++) {
            s = tam_str_cat_printf(s, "  [%zu] %s\n", k + 1, links[k]);
        }
    }

    char *res = strdup(s);
    tam_str_free(s);
    free(links);
    return res;
}

#ifdef TAM_GUIDE_GUI
static bool guide_append(struct tam_render_buf *b, const char *s, size_t n)
{
    if (n >= SIZE_MAX - b->len) return false;
    size_t need = b->len + n + 1;
    if (need > b->cap) {
        size_t cap = need <= SIZE_MAX / 2 ? need * 2 : need;
        char *text = realloc(b->data, cap);
        if (!text) return false;
        b->data = text;
        b->cap = cap;
    }
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
    return true;
}

static bool guide_block(struct tam_render_buf *b, off_t start, int kind, int level)
{
    if (b->blocks.count == b->blocks.cap) {
        size_t cap = b->blocks.cap ? b->blocks.cap * 2 : 32;
        void *items = tam_reallocarray(b->blocks.items, cap, sizeof(*b->blocks.items));
        if (!items) return false;
        b->blocks.items = items;
        b->blocks.cap = cap;
    }
    b->blocks.items[b->blocks.count++] = (struct tam_render_block){
        .start = start, .end = (off_t)b->len, .kind = kind, .level = level
    };
    return true;
}

static bool guide_link(struct tam_render_buf *b, const char *url, off_t start,
                       off_t end)
{
    ssize_t index = tam_render_links_add_item(&b->links, url, strlen(url), start);
    return index >= 0 && tam_render_links_push_span(&b->links, start, end, index);
}

static bool guide_html(struct tam_render_buf *b, const reader_part_t *part)
{
    off_t base = (off_t)b->len;
    if (!guide_append(b, part->text, part->text_len)) return false;
    for (size_t i = 0; i < part->blocks.count; i++) {
        struct tam_render_block block = part->blocks.items[i];
        size_t len = b->len;
        b->len = (size_t)(base + block.end);
        bool ok = guide_block(b, base + block.start, block.kind, block.level);
        b->len = len;
        if (!ok) return false;
    }
    const struct tam_render_styles *styles = part->html ?
        tam_html_document_styles(part->html) : &part->styles;
    for (size_t i = 0; i < styles->count; i++) {
        struct tam_render_span span = styles->spans[i];
        if (!tam_render_styles_push(&b->styles, base + span.start, base + span.end,
                                    span.style)) return false;
    }
    const struct tam_render_links *links = part->html ?
        tam_html_document_links(part->html) : &part->links;
    size_t first = b->links.count;
    for (size_t i = 0; i < links->count; i++) {
        struct tam_render_link link = links->items[i];
        if (tam_render_links_add_item(&b->links, link.url, strlen(link.url),
                                      base + link.first_byte) < 0) return false;
    }
    for (size_t i = 0; i < links->span_count; i++) {
        struct tam_render_link_span span = links->spans[i];
        if (!tam_render_links_push_span(&b->links, base + span.start, base + span.end,
                                        first + span.link_index)) return false;
    }
    return b->len && (b->data[b->len - 1] == '\n' || guide_append(b, "\n", 1));
}

static bool guide_line(struct tam_render_buf *b, const tam_line_t *line)
{
    for (size_t i = 0; i < line->nspans; i++) {
        const tam_span_t *span = &line->spans[i];
        off_t start = (off_t)b->len;
        if (!guide_append(b, span->text, strlen(span->text))) return false;
        if (span->href && !guide_link(b, span->href, start, (off_t)b->len)) return false;
    }
    return guide_append(b, "\n", 1);
}

int tam_guide_project(const tam_document_t *doc, struct tam_render_buf *out,
                      off_t *rows, unsigned lens)
{
    if (!doc->layout) return -1;
    const reader_layout_t *layout = doc->layout;
    const reader_part_t *parts = layout->parts.data;
    size_t row = 0;
    bool title = false;
    for (size_t i = 0; i < layout->parts.len && !title; i++)
        for (size_t j = 0; j < parts[i].blocks.count; j++)
            if (parts[i].blocks.items[j].kind == TAM_RENDER_BLOCK_HEADING &&
                parts[i].blocks.items[j].level == 1) title = true;
    if (!title && doc->title && *doc->title) {
        off_t start = (off_t)out->len;
        if (!guide_append(out, doc->title, strlen(doc->title)) ||
            !guide_append(out, "\n", 1) ||
            !guide_block(out, start, TAM_RENDER_BLOCK_HEADING, 1)) return -1;
    }
    for (size_t i = 0; i < layout->parts.len; i++) {
        const reader_part_t *part = &parts[i];
        off_t start = (off_t)out->len;
        if (part->kind == READER_LEVEL && part->level_marker != LEVEL_NOTE) {
            bool multiple = !lens || (doc->levels && !(doc->levels & lens));
            if (multiple && part->level_marker == LEVEL_SECTION) {
                const char *label = part->level_style == TAM_STYLE_LVL_1 ? "Novice" :
                    part->level_style == TAM_STYLE_LVL_2 ? "Learner" : "Expert";
                if (!guide_append(out, label, strlen(label)) || !guide_append(out, "\n", 1) ||
                    !guide_block(out, start, TAM_RENDER_BLOCK_HEADING, 0)) return -1;
            }
            while (row < doc->nlines && doc->lines[row].logical_block <= i)
                rows[row++] = start;
            continue;
        }
        if (part->text && !guide_html(out, part)) return -1;
        /* A list has its own rows: spread the console's rows over it. */
        size_t first = row, count = 0;
        if (part->text && !part->html)
            while (first + count < doc->nlines &&
                   doc->lines[first + count].logical_block <= i) count++;
        while (row < doc->nlines && doc->lines[row].logical_block <= i) {
            const tam_line_t *line = &doc->lines[row];
            if (part->html) {
                size_t offset = line->logical_offset / 16;
                rows[row++] = start + (off_t)(offset < part->text_len ? offset : 0);
            } else if (part->text) {
                rows[row] = start + (off_t)((row - first) * part->text_len / count);
                row++;
            } else {
                rows[row++] = (off_t)out->len;
                if (!guide_line(out, line)) return -1;
            }
        }
        if (!part->text && (off_t)out->len > start &&
            !guide_block(out, start, part->kind == READER_RULE ?
                         TAM_RENDER_BLOCK_RULE : TAM_RENDER_BLOCK_TABLE, 0)) return -1;
    }
    return 0;
}
#endif
