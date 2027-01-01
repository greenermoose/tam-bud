#include <tam.h>

#include "address.h"
#include "depth.h"
#include "html_scan.h"
#include "version.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

static const struct {
    unsigned    bit;
    const char *name;
    const char *num;
    const char *label;
} LEVELS[] = {
    { TAM_LEVEL_NOVICE,  "novice",  "1", "Novice" },
    { TAM_LEVEL_LEARNER, "learner", "2", "Learner" },
    { TAM_LEVEL_EXPERT,  "expert",  "3", "Expert" },
};

#define NLEVELS (sizeof(LEVELS) / sizeof(LEVELS[0]))

unsigned tam_level_parse(const char *name)
{
    if (name == NULL) {
        return 0;
    }
    for (size_t i = 0; i < NLEVELS; i++) {
        if (strcasecmp(name, LEVELS[i].name) == 0 ||
            strcmp(name, LEVELS[i].num) == 0) {
            return LEVELS[i].bit;
        }
    }
    return 0;
}

int tam_level_parse_arg(const char *arg, unsigned *level)
{
    if (arg == NULL || level == NULL || arg[0] == '\0') {
        return 0;
    }
    if (strcasecmp(arg, "all") == 0 || strcmp(arg, "0") == 0) {
        *level = 0;
        return 1;
    }
    unsigned bit = tam_level_parse(arg);
    if (bit != 0) {
        *level = bit;
        return 1;
    }
    return 0;
}

unsigned tam_level_parse_list(const char *list)
{
    unsigned mask = 0;
    if (list == NULL) {
        return 0;
    }
    const char *s = list;
    while (*s != '\0') {
        while (*s == ',' || isspace((unsigned char)*s)) {
            s++;
        }
        const char *start = s;
        while (*s != '\0' && *s != ',' && !isspace((unsigned char)*s)) {
            s++;
        }
        size_t n = (size_t)(s - start);
        if (n > 0 && n < 32) {
            char word[32];
            memcpy(word, start, n);
            word[n] = '\0';
            if (strcasecmp(word, "all") == 0 || strcmp(word, "0") == 0) {
                mask |= TAM_LEVEL_ALL;
            } else {
                mask |= tam_level_parse(word);
            }
        }
    }
    return mask;
}

const char *tam_level_name(unsigned bit)
{
    for (size_t i = 0; i < NLEVELS; i++) {
        if (LEVELS[i].bit == bit) {
            return LEVELS[i].name;
        }
    }
    return NULL;
}

int tam_level_count(unsigned mask)
{
    int n = 0;
    for (size_t i = 0; i < NLEVELS; i++) {
        if (mask & LEVELS[i].bit) {
            n++;
        }
    }
    return n;
}

char *tam_level_format(unsigned mask, const char *sep, char *out, size_t cap)
{
    if (out == NULL || cap == 0) {
        return out;
    }
    out[0] = '\0';
    size_t used = 0;
    for (size_t i = 0; i < NLEVELS; i++) {
        if (!(mask & LEVELS[i].bit)) {
            continue;
        }
        int n = snprintf(out + used, cap - used, "%s%s",
                         used > 0 ? sep : "", LEVELS[i].name);
        if (n < 0 || (size_t)n >= cap - used) {
            break;
        }
        used += (size_t)n;
    }
    return out;
}

const char *tam_level_label(unsigned bit)
{
    for (size_t i = 0; i < NLEVELS; i++) {
        if (LEVELS[i].bit == bit) {
            return LEVELS[i].label;
        }
    }
    return "All";
}

int tam_level_number(unsigned bit)
{
    for (size_t i = 0; i < NLEVELS; i++) {
        if (LEVELS[i].bit == bit) {
            return (int)i + 1;
        }
    }
    return 0;
}

/* ------------------------------------------------------------------------- */
/* The reader's lens                                                          */
/* ------------------------------------------------------------------------- */

static int      g_lens_known;
static unsigned g_lens;

static int env_level(unsigned *level)
{
    const char *env = getenv("TAM_LEVEL");
    return env != NULL && tam_level_parse_arg(env, level);
}

unsigned tam_lens_get(void)
{
    if (g_lens_known) {
        return g_lens;
    }
    g_lens_known = 1;
    g_lens = 0;
    if (env_level(&g_lens)) {
        return g_lens;
    }
    char *path = tam_xdg_path(TAM_XDG_STATE, "tam", "level", false);
    if (path == NULL) {
        return g_lens;
    }
    size_t len = 0;
    char *text = tam_fs_read(path, 0, &len);
    free(path);
    if (text == NULL) {
        return g_lens;
    }
    while (len > 0 && isspace((unsigned char)text[len - 1])) {
        text[--len] = '\0';
    }
    unsigned saved = 0;
    if (tam_level_parse_arg(text, &saved)) {
        g_lens = saved;
    }
    free(text);
    return g_lens;
}

void tam_lens_override(unsigned level)
{
    g_lens_known = 1;
    g_lens = level;
}

void tam_lens_set(unsigned level)
{
    g_lens_known = 1;
    g_lens = level;
    unsigned ignored;
    if (env_level(&ignored)) {
        return;
    }
    char *path = tam_xdg_path(TAM_XDG_STATE, "tam", "level", true);
    if (path == NULL) {
        return;
    }
    char line[32];
    int n = snprintf(line, sizeof(line), "%s\n",
                     level == 0 ? "all" : tam_level_name(level));
    (void)tam_fs_write_atomic(path, line, (size_t)n, 0, 0644);
    free(path);
}

/* Query param read/remove lives in address.c (tam_addr_take_param). */

int tam_href_take_level(char *href, unsigned *level)
{
    char value[32];
    if (!tam_addr_take_param(href, "level", value, sizeof(value))) {
        return 0;
    }
    unsigned bit = 0;
    int ok = tam_level_parse_arg(value, &bit);
    if (ok && level != NULL) {
        *level = bit;
    }
    return ok;
}

int tam_href_put_level(const char *href, unsigned level, char *out,
                       size_t cap)
{
    if (href == NULL) {
        return 0;
    }
    if (level == 0 || tam_level_name(level) == NULL) {
        return snprintf(out, cap, "%s", href) < (int)cap;
    }
    size_t base = strcspn(href, "#");
    const char *sep = memchr(href, '?', base) != NULL ? "&" : "?";
    int n = snprintf(out, cap, "%.*s%slevel=%s%s", (int)base, href, sep,
                     tam_level_name(level), href + base);
    return n > 0 && (size_t)n < cap;
}

int tam_href_take_path(char *href, char *out, size_t cap, int *cleared)
{
    if (out != NULL && cap > 0) {
        out[0] = '\0';
    }
    if (cleared != NULL) {
        *cleared = 0;
    }
    char value[256];
    if (!tam_addr_take_param(href, "path", value, sizeof(value))) {
        return 0;
    }
    if (value[0] == '\0' || strcasecmp(value, "none") == 0 ||
        strcasecmp(value, "off") == 0) {
        if (cleared != NULL) {
            *cleared = 1;
        }
        return 1;
    }
    if (out != NULL && cap > 0) {
        snprintf(out, cap, "%s", value);
    }
    return 1;
}

int tam_href_put_path(const char *href, const char *path_id, char *out,
                      size_t cap)
{
    if (href == NULL) {
        return 0;
    }
    if (path_id == NULL || path_id[0] == '\0') {
        return snprintf(out, cap, "%s", href) < (int)cap;
    }
    size_t base = strcspn(href, "#");
    const char *sep = memchr(href, '?', base) != NULL ? "&" : "?";
    int n = snprintf(out, cap, "%.*s%spath=%s%s", (int)base, href, sep,
                     path_id, href + base);
    return n > 0 && (size_t)n < cap;
}

char *tam_depth_split_href(const char *href, unsigned *level)
{
    *level = 0;
    if (href == NULL) {
        return NULL;
    }
    const char *q = strchr(href, '?');
    if (q == NULL) {
        return strdup(href);
    }
    unsigned bit = 0;
    const char *p = q + 1;
    if (*p == '\0' || *p == '#') {
        return NULL;
    }
    while (*p != '\0' && *p != '#') {
        const char *end = p + strcspn(p, "&#");
        if (strncmp(p, "level=", 6) == 0) {
            char value[32];
            size_t vlen = (size_t)(end - (p + 6));
            if (vlen == 0 || vlen >= sizeof(value)) {
                return NULL;
            }
            memcpy(value, p + 6, vlen);
            value[vlen] = '\0';
            if (!tam_level_parse_arg(value, &bit)) {
                return NULL;
            }
        } else if (strncmp(p, "path=", 5) == 0) {
            /* Path query selection is handled by the corpus path loader. */
        } else if (strncmp(p, "fold=", 5) == 0) {
            /* Fold open state is handled by the fold renderer/CLI. */
        } else {
            return NULL;
        }
        if (*end != '&') {
            break;
        }
        p = end + 1;
    }
    size_t n = (size_t)(q - href);
    char *path = malloc(n + 1);
    if (path == NULL) {
        return NULL;
    }
    memcpy(path, href, n);
    path[n] = '\0';
    *level = bit;
    return path;
}

/* ------------------------------------------------------------------------- */
/* Growable output buffer                                                     */
/* ------------------------------------------------------------------------- */

typedef struct {
    char  *data;
    size_t len;
    size_t cap;
    int    failed;
} buf_t;

static void buf_add(buf_t *b, const char *s, size_t n)
{
    if (b->failed) {
        return;
    }
    if (b->len + n + 1 > b->cap) {
        size_t cap = b->cap ? b->cap : 1024;
        while (b->len + n + 1 > cap) {
            cap *= 2;
        }
        char *next = realloc(b->data, cap);
        if (next == NULL) {
            b->failed = 1;
            return;
        }
        b->data = next;
        b->cap = cap;
    }
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
}

static void buf_str(buf_t *b, const char *s)
{
    buf_add(b, s, strlen(s));
}

/* ------------------------------------------------------------------------- */
/* Minimal tag scanning                                                       */
/* ------------------------------------------------------------------------- */

/* Index of the '>' closing the tag that starts at src[i] ('<'), honouring
 * quoted attribute values; len when unterminated. */
static size_t tag_end(const char *src, size_t len, size_t i)
{
    tam_tag_t t;
    return tam_tag_read(src, len, i, &t) ? t.end - 1 : len;
}

/* Does the tag at src[i] open (or, with closing, close) element `name`? */
static int tag_is(const char *src, size_t len, size_t i, const char *name,
                  int closing)
{
    tam_tag_t t;
    tam_tag_read(src, len, i, &t);
    return tam_tag_is(&t, name, closing);
}

/* Copy attribute `attr` of the tag spanning src[start..end) into out.
 * Returns 1 when present. */
static int tag_attr(const char *src, size_t start, size_t end,
                    const char *attr, char *out, size_t cap)
{
    size_t v, n;
    if (cap == 0 || !tam_html_attr(src, start, end, attr, &v, &n)) {
        return 0;
    }
    if (n >= cap) {
        n = cap - 1;
    }
    memcpy(out, src + v, n);
    out[n] = '\0';
    return 1;
}

/* Scan src for data-level attributes on block elements. Returns bitmask of levels. */
static unsigned tam_depth_scan_levels(const char *src, size_t len)
{
    unsigned mask = 0;
    for (size_t i = 0; i < len; i++) {
        if (src[i] != '<') {
            continue;
        }
        size_t end = tag_end(src, len, i);
        char value[32];
        if (tag_attr(src, i + 1, end, "data-level", value, sizeof(value))) {
            mask |= tam_level_parse(value);
        }
        i = end;
    }
    return mask;
}

/* Levels offered by a page: derived from legacy <meta name="level"> and data-level attributes; 0 when absent. */
unsigned tam_depth_declared(const char *src, size_t len)
{
    unsigned mask = 0;
    for (size_t i = 0; i < len; i++) {
        if (src[i] != '<') {
            continue;
        }
        if (tag_is(src, len, i, "body", 0)) {
            break;
        }
        if (!tag_is(src, len, i, "meta", 0)) {
            continue;
        }
        size_t end = tag_end(src, len, i);
        char name[32];
        char content[128];
        if (tag_attr(src, i + 1, end, "name", name, sizeof(name)) &&
            strcasecmp(name, "level") == 0 &&
            tag_attr(src, i + 1, end, "content", content, sizeof(content))) {
            mask |= tam_level_parse_list(content);
        }
        i = end;
    }
    mask |= tam_depth_scan_levels(src, len);
    return mask;
}

/* Position just past the </section> matching the <section> whose tag ends
 * at `open_end`, counting nested sections. */
static size_t skip_block(const char *src, size_t len, size_t open_end, const char *name)
{
    int depth = 1;
    size_t j = open_end + 1;
    while (j < len) {
        if (src[j] == '<') {
            if (j + 4 <= len && !memcmp(src + j, "<!--", 4)) {
                const char *end = strstr(src + j + 4, "-->");
                j = end ? (size_t)(end - src) + 3 : len;
                continue;
            }
            size_t e = tag_end(src, len, j);
            if (tag_is(src, len, j, name, 0)) {
                depth++;
            } else if (tag_is(src, len, j, name, 1)) {
                depth--;
                if (depth == 0) {
                    return e < len ? e + 1 : len;
                }
            }
            j = e < len ? e + 1 : len;
            continue;
        }
        j++;
    }
    return len;
}

/* The level line and, when the lens level is missing, the relatives line:
 *   Showing <all|novice|learner|expert> text
 *   See also -> <related>
 * Both are class="level-line" paragraphs, which the renderer dims and
 * right-aligns; the "<level> text" span carries the level color. */
static void level_lines(buf_t *b, unsigned shown, unsigned level,
                        int missing, const char *related)
{
    (void)shown;
    unsigned n = (unsigned)tam_level_number(level);
    const char *name = n == 0 ? "all" : LEVELS[n - 1].name;
    char line[128];
    snprintf(line, sizeof(line),
             "<p class=\"level-line\" data-level-marker=\"page\">Showing "
             "<span class=\"lvl-%u\">%s text</span></p>\n",
             n, name);
    buf_str(b, line);
    if (level != 0 && missing && related != NULL && related[0] != '\0') {
        buf_str(b, "<p class=\"level-line\">See also -&gt; ");
        buf_str(b, related);
        buf_str(b, "</p>\n");
    }
}

char *tam_level_lines(unsigned shown, unsigned level, int missing,
                      const char *related)
{
    buf_t b = {0};
    level_lines(&b, shown, level, missing, related);
    if (b.failed) {
        free(b.data);
        return NULL;
    }
    return b.data;
}

char *tam_depth_prepare(const char *src, size_t len, const char *path,
                        unsigned level, const char *related, size_t *out_len,
                        tam_depth_info_t *info)
{
    unsigned levels = tam_depth_declared(src, len);
    /* A page without the lens level is shown whole under its banner, so the
     * reader is never left with an empty page. */
    unsigned filter = (levels & level) ? level : 0;
    /* Line Lb shows the reader's lens on every page. Pages no longer carry a
     * title <h1> to anchor it, so emit it after the breadcrumb instead. */
    int line_done = 0;
    int in_breadcrumb = 0;
    int hidden = 0;
    int filtered = 0;
    buf_t b = {0};
    (void)path;

    size_t i = 0;
    while (i < len) {
        if (src[i] == '<') {
            if (i + 4 <= len && !memcmp(src + i, "<!--", 4)) {
                const char *end = strstr(src + i + 4, "-->");
                size_t stop = end ? (size_t)(end - src) + 3 : len;
                buf_add(&b, src + i, stop - i); i = stop; continue;
            }
            static const char *const blocks[] = {
                "section", "aside", "p", "li", "pre", "details", "div", "table"
            };
            const char *block = NULL;
            for (size_t k = 0; k < sizeof(blocks)/sizeof(blocks[0]); k++)
                if (tag_is(src, len, i, blocks[k], 0)) block = blocks[k];
            if (block != NULL) {
                size_t e = tag_end(src, len, i);
                char value[32];
                if (tag_attr(src, i + 1, e, "data-level", value,
                             sizeof(value))) {
                    unsigned bit = tam_level_parse(value);
                    if (filter != 0 && bit != 0 && bit != filter) {
                        filtered = 1;
                        size_t next = skip_block(src, len, e, block);
                        if (strcmp(block, "section") == 0) {
                            int n = tam_level_number(bit);
                            char mark[128];
                            snprintf(mark, sizeof(mark),
                                     "\n<p class=\"level-line\" data-level-marker=\"hidden\">Hiding <span class=\"lvl-%d\">%s text</span></p>\n",
                                     n, tam_level_name(bit));
                            buf_str(&b, mark);
                            hidden++;
                        }
                        i = next;
                        continue;
                    }
                    if (bit != 0 && strcmp(block, "section") == 0) {
                        int n = tam_level_number(bit);
                        char mark[128];
                        snprintf(mark, sizeof(mark),
                                 "\n<p class=\"level-line\" data-level-marker=\"section\">Showing <span class=\"lvl-%d\">%s text</span></p>\n",
                                 n, tam_level_name(bit));
                        buf_str(&b, mark);
                    }
                }
            }
            if (!line_done && tag_is(src, len, i, "nav", 0)) {
                size_t e = tag_end(src, len, i);
                char label[32];
                if (tag_attr(src, i + 1, e, "aria-label", label, sizeof(label)) &&
                    strcasecmp(label, "Breadcrumb") == 0) {
                    in_breadcrumb = 1;
                }
            }
            if (!line_done && tag_is(src, len, i, "h1", 0)) {
                level_lines(&b, filter != 0 ? filter : levels, level,
                            !(levels & level), related);
                line_done = 1;
            }
        }
        if (src[i] == '<') {
            size_t e = tag_end(src, len, i);
            size_t stop = e < len ? e + 1 : len;
            int close_breadcrumb = in_breadcrumb && tag_is(src, len, i, "nav", 1);
            buf_add(&b, src + i, stop - i);
            i = stop;
            if (close_breadcrumb) {
                in_breadcrumb = 0;
                if (!line_done) {
                    level_lines(&b, filter != 0 ? filter : levels, level,
                                !(levels & level), related);
                    line_done = 1;
                }
            }
        } else { buf_add(&b, src + i, 1); i++; }
    }

    if (b.data == NULL && !b.failed) {
        buf_add(&b, "", 0);
    }
    if (b.failed) {
        free(b.data);
        return NULL;
    }
    if (info != NULL) {
        info->levels = levels;
        info->hidden = hidden;
        info->filtered = filtered;
    }
    if (out_len != NULL) {
        *out_len = b.len;
    }
    return b.data;
}
