#include <tam.h>

#include "html.h"
#include "template.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TAM_TMPL_MAX_DEPTH 32

static int valid_template_name(const char *name)
{
    if (name == NULL || name[0] == '\0') return 0;
    for (const char *p = name; *p != '\0'; p++) {
        unsigned char c = (unsigned char)*p;
        if (!(isalnum(c) || c == '-' || c == '_')) return 0;
    }
    return 1;
}

static char *try_read_template(const char *dir, const char *name)
{
    if (dir == NULL || dir[0] == '\0') return NULL;
    tam_str_t path = tam_str_new(dir);
    if (path == NULL) return NULL;
    size_t dlen = tam_str_len(path);
    if (dlen > 0 && path[dlen - 1] != '/') path = tam_str_cat(path, "/");
    path = tam_str_cat_printf(path, "%s.html", name);
    if (path == NULL) return NULL;

    char *out = NULL;
    if (tam_fs_file_exists(path)) {
        size_t len = 0;
        out = tam_fs_read(path, 0, &len);
    }
    tam_str_free(path);
    return out;
}

char *tam_template_load(const char *root, const char *name)
{
    if (!valid_template_name(name)) return NULL;

    const char *env_dir = getenv("TAM_TEMPLATES_DIR");
    if (env_dir != NULL && env_dir[0] != '\0') {
        char *text = try_read_template(env_dir, name);
        if (text != NULL) return text;
    }

    if (root != NULL && root[0] != '\0') {
        char *sub = tam_path_join(root, "/templates");
        if (sub != NULL) {
            char *text = try_read_template(sub, name);
            free(sub);
            if (text != NULL) return text;
        }
        char *sib = tam_path_join(root, "/../templates");
        if (sib != NULL) {
            char *text = try_read_template(sib, name);
            free(sib);
            if (text != NULL) return text;
        }
    }

    return NULL;
}

static int span_eq(const char *name, const char *span, size_t len)
{
    return name != NULL && strlen(name) == len &&
           memcmp(name, span, len) == 0;
}

static const tam_tmpl_var_t *find_var(const tam_tmpl_var_t *vars, size_t nvars,
                                      const char *name, size_t len)
{
    if (vars == NULL) return NULL;
    for (size_t i = 0; i < nvars; i++) {
        if (span_eq(vars[i].name, name, len)) return &vars[i];
    }
    return NULL;
}

static void trim_span(const char **start, const char **end)
{
    while (*start < *end && isspace((unsigned char)**start)) (*start)++;
    while (*end > *start && isspace((unsigned char)(*end)[-1])) (*end)--;
}

/* One frame per scope on the walk from the root (frame 0) to the
 * innermost loop item. The root frame has in_loop 0. */
typedef struct {
    const tam_tmpl_item_t *item;
    size_t                 index;   /* 0-based position in its list */
    size_t                 count;   /* length of its list */
    int                    in_loop;
} tmpl_frame_t;

static int is_opener(const char *ts, size_t tlen, const char *kw)
{
    size_t klen = strlen(kw);
    return tlen > klen + 1 && memcmp(ts, kw, klen) == 0 &&
           isspace((unsigned char)ts[klen]);
}

/* Resolve a variable by walking scopes innermost-first. Loop
 * pseudo-variables (@index/@count/@first/@last) resolve against the
 * innermost loop frame; numeric values are formatted into numbuf.
 * Returns 1 when bound, with *value and *kind set. */
static int lookup_var(const tmpl_frame_t *frames, size_t nframes,
                      const char *name, size_t len,
                      const char **value, tam_tmpl_kind_t *kind,
                      char *numbuf, size_t numcap)
{
    for (size_t f = nframes; f > 0; f--) {
        const tmpl_frame_t *fr = &frames[f - 1];
        if (fr->in_loop) {
            if (span_eq("@index", name, len)) {
                snprintf(numbuf, numcap, "%zu", fr->index + 1);
                *value = numbuf; *kind = TAM_TMPL_TEXT; return 1;
            }
            if (span_eq("@count", name, len)) {
                snprintf(numbuf, numcap, "%zu", fr->count);
                *value = numbuf; *kind = TAM_TMPL_TEXT; return 1;
            }
            if (span_eq("@first", name, len)) {
                *value = fr->index == 0 ? "1" : ""; *kind = TAM_TMPL_TEXT; return 1;
            }
            if (span_eq("@last", name, len)) {
                *value = fr->index + 1 >= fr->count ? "1" : ""; *kind = TAM_TMPL_TEXT; return 1;
            }
        }
        if (fr->item != NULL) {
            const tam_tmpl_var_t *v =
                find_var(fr->item->vars, fr->item->nvars, name, len);
            if (v != NULL) {
                *value = v->value; *kind = v->kind; return 1;
            }
        }
    }
    return 0;
}

static const tam_tmpl_list_t *lookup_list(const tmpl_frame_t *frames,
                                          size_t nframes,
                                          const char *name, size_t len)
{
    for (size_t f = nframes; f > 0; f--) {
        const tam_tmpl_item_t *item = frames[f - 1].item;
        if (item == NULL || item->lists == NULL) continue;
        for (size_t i = 0; i < item->nlists; i++) {
            if (span_eq(item->lists[i].name, name, len)) return &item->lists[i];
        }
    }
    return NULL;
}

typedef struct {
    const char *else_begin;  /* start of {{else}} tag, or NULL */
    const char *else_end;    /* just past the else tag */
    const char *close_begin; /* start of the matching close tag */
    const char *after;       /* just past the close tag (or range end) */
} block_span_t;

/* Find the {{else}} at this block's own level and its matching close
 * tag, counting nested #if/#each openers against /if//each closers.
 * An unclosed block runs to `end` with no close tag. */
static void find_block_span(const char *p, const char *end, block_span_t *span)
{
    span->else_begin = NULL;
    span->else_end = NULL;
    span->close_begin = end;
    span->after = end;
    size_t level = 0;
    while (p < end) {
        const char *open = strstr(p, "{{");
        if (open == NULL || open >= end) return;
        const char *close = strstr(open + 2, "}}");
        if (close == NULL || close + 2 > end) return;
        const char *ts = open + 2;
        const char *te = close;
        trim_span(&ts, &te);
        size_t tlen = (size_t)(te - ts);
        int is_closer = (tlen == 3 && memcmp(ts, "/if", 3) == 0) ||
                        (tlen == 5 && memcmp(ts, "/each", 5) == 0);
        if (is_opener(ts, tlen, "#if") || is_opener(ts, tlen, "#each")) {
            level++;
        } else if (is_closer) {
            if (level == 0) {
                span->close_begin = open;
                span->after = close + 2;
                return;
            }
            level--;
        } else if (tlen == 4 && memcmp(ts, "else", 4) == 0 && level == 0 &&
                   span->else_begin == NULL) {
            span->else_begin = open;
            span->else_end = close + 2;
        }
        p = close + 2;
    }
}

static tam_str_t render_range(const char *begin, const char *end,
                              tmpl_frame_t *frames, size_t nframes, int depth);

static tam_str_t append_range(tam_str_t out, const char *begin,
                              const char *end, tmpl_frame_t *frames,
                              size_t nframes, int depth)
{
    tam_str_t part = render_range(begin, end, frames, nframes, depth);
    if (part == NULL) { tam_str_free(out); return NULL; }
    out = tam_str_cat(out, part);
    tam_str_free(part);
    return out;
}

static tam_str_t render_range(const char *begin, const char *end,
                              tmpl_frame_t *frames, size_t nframes, int depth)
{
    tam_str_t out = tam_str_new("");
    if (out == NULL) return NULL;
    const char *p = begin;

    while (p < end && out != NULL) {
        const char *open = strstr(p, "{{");
        if (open == NULL || open >= end) {
            out = tam_str_cat_len(out, p, (size_t)(end - p));
            break;
        }
        if (open > p) {
            out = tam_str_cat_len(out, p, (size_t)(open - p));
            if (out == NULL) break;
        }
        const char *close = strstr(open + 2, "}}");
        if (close == NULL || close + 2 > end) {
            /* Unclosed tag: keep the rest literal, as before. */
            out = tam_str_cat_len(out, open, (size_t)(end - open));
            break;
        }
        const char *ts = open + 2;
        const char *te = close;
        trim_span(&ts, &te);
        size_t tlen = (size_t)(te - ts);
        const char *after_tag = close + 2;

        if (tlen > 0 && ts[0] == '!') {
            /* Comment: stripped from output. */
            p = after_tag;
        } else if (is_opener(ts, tlen, "#if") || is_opener(ts, tlen, "#each")) {
            int is_each = is_opener(ts, tlen, "#each");
            const char *ns = ts + (is_each ? 6 : 4);
            const char *ne = te;
            trim_span(&ns, &ne);
            size_t nlen = (size_t)(ne - ns);
            block_span_t span;
            find_block_span(after_tag, end, &span);
            const char *cleared_end = span.else_begin ? span.else_begin
                                                      : span.close_begin;
            if (depth < TAM_TMPL_MAX_DEPTH) {
                if (is_each) {
                    const tam_tmpl_list_t *list =
                        lookup_list(frames, nframes, ns, nlen);
                    if (list != NULL && list->nitems > 0) {
                        for (size_t i = 0; i < list->nitems && out != NULL; i++) {
                            frames[nframes].item = &list->items[i];
                            frames[nframes].index = i;
                            frames[nframes].count = list->nitems;
                            frames[nframes].in_loop = 1;
                            out = append_range(out, after_tag, cleared_end,
                                               frames, nframes + 1, depth + 1);
                        }
                    } else if (span.else_begin != NULL) {
                        out = append_range(out, span.else_end, span.close_begin,
                                           frames, nframes, depth + 1);
                    }
                } else {
                    char numbuf[32];
                    const char *value = NULL;
                    tam_tmpl_kind_t kind = TAM_TMPL_TEXT;
                    int bound = lookup_var(frames, nframes, ns, nlen,
                                           &value, &kind,
                                           numbuf, sizeof(numbuf));
                    int truthy = bound && value != NULL && value[0] != '\0';
                    if (truthy) {
                        out = append_range(out, after_tag, cleared_end,
                                           frames, nframes, depth + 1);
                    } else if (span.else_begin != NULL) {
                        out = append_range(out, span.else_end, span.close_begin,
                                           frames, nframes, depth + 1);
                    }
                }
            }
            /* Past the depth limit the block renders nothing. */
            p = span.after;
        } else if ((tlen == 4 && memcmp(ts, "else", 4) == 0) ||
                   (tlen == 3 && memcmp(ts, "/if", 3) == 0) ||
                   (tlen == 5 && memcmp(ts, "/each", 5) == 0)) {
            /* Stray else/close at this level: consumed, not emitted. */
            p = after_tag;
        } else {
            char numbuf[32];
            const char *value = NULL;
            tam_tmpl_kind_t kind = TAM_TMPL_TEXT;
            if (lookup_var(frames, nframes, ts, tlen, &value, &kind,
                           numbuf, sizeof(numbuf))) {
                if (value != NULL && value[0] != '\0') {
                    out = kind == TAM_TMPL_HTML ? tam_str_cat(out, value)
                                                : tam_html_cat(out, value);
                }
            } else {
                /* Unknown placeholder: keep verbatim so typos show. */
                out = tam_str_cat_len(out, open, (size_t)(after_tag - open));
            }
            p = after_tag;
        }
    }
    return out;
}

tam_str_t tam_template_render_context(const char *tmpl,
                                      const tam_tmpl_item_t *root)
{
    if (tmpl == NULL) return NULL;
    tam_tmpl_item_t empty = { NULL, 0, NULL, 0 };
    tmpl_frame_t frames[TAM_TMPL_MAX_DEPTH + 1];
    frames[0].item = root != NULL ? root : &empty;
    frames[0].index = 0;
    frames[0].count = 0;
    frames[0].in_loop = 0;
    return render_range(tmpl, tmpl + strlen(tmpl), frames, 1, 0);
}

tam_str_t tam_template_render(const char *tmpl,
                              const tam_tmpl_var_t *vars, size_t nvars)
{
    tam_tmpl_item_t root = { vars, nvars, NULL, 0 };
    return tam_template_render_context(tmpl, &root);
}
