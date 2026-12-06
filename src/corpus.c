#include "documentation.h"
/* The offline guide: finding the corpus, resolving page names, and reading
 * a page at a level with its folds and the related pages for its level line. */

#include <tam.h>

#include "ask.h"
#include "depth.h"
#include "fold.h"
#include "address.h"
#include "html.h"
#include "discovery.h"
#include "index.h"
#include "info.h"
#include "upgrade.h"
#include "install.h"
#include "man.h"
#include "pager.h"
#include "render.h"
#include "tldr.h"
#include "views.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>
#include <ctype.h>
#include <locale.h>
#include <pwd.h>

#include "version.h"

#ifndef TAM_DATADIR
#define TAM_DATADIR "/usr/share/doc/tamlinux/knowledge"
#endif

/* Set by the Makefile from `git describe` when building from a checkout;
 * empty for packaged builds, which have no Git metadata. */
#ifndef TAM_BUILD
#define TAM_BUILD ""
#endif

#define TAM_EXIT_USAGE 2
#define TAM_EXIT_FAILURE 1

#include "corpus.h"

static int knowledge_ok(const char *dir);
static int knowledge_file_exists(const char *root, const char *rel);
static bool resolve_page_path(const char *root, const char *page, char *out,
                              size_t cap, bool *exact_hit);
static int shared_prereqs(const tam_index_entry_t *a, const tam_index_entry_t *b);
static int parent_relation(const tam_index_entry_t *page,
                    const tam_index_entry_t *e);
static char *related_at_level(const tam_index_t *idx,
                       const tam_index_entry_t *page, unsigned level);

/* A corpus-relative page path under root; never a URL or a path that
 * leaves the corpus. */
char *corpus_join(const char *root, const char *href)
{
    if (href == NULL || strstr(href, "://") != NULL) {
        return NULL;
    }
    return tam_path_join_under(root, href);
}

static int knowledge_ok(const char *dir)
{
    if (dir == NULL || dir[0] == '\0') {
        return 0;
    }
    char *p = tam_path_join(dir, "/index.html");
    int ok = p != NULL && tam_fs_file_exists(p);
    free(p);
    return ok;
}

char *tam_find_knowledge_root(void)
{
    const char *env = getenv("TAM_KNOWLEDGE_DIR");
    if (env != NULL && knowledge_ok(env)) {
        return strdup(env);
    }

    const char *env_datadir = getenv("TAM_DATADIR");
    if (env_datadir != NULL && env_datadir[0] != '\0') {
        if (knowledge_ok(env_datadir)) {
            return strdup(env_datadir);
        }
    } else {
        /* User-local development corpus parallels /usr/share/doc/tamlinux/knowledge
         * and takes precedence over packaged system corpora when present. */
        const char *xdg = getenv("XDG_DATA_HOME");
        if (xdg != NULL && xdg[0] != '\0') {
            char *p = tam_path_join(xdg, "/doc/tamlinux/knowledge");
            if (knowledge_ok(p)) {
                return p;
            }
            free(p);
        }

        const char *home = getenv("HOME");
        if (home != NULL && home[0] != '\0') {
            char *p = tam_path_join(home, "/.local/share/doc/tamlinux/knowledge");
            if (knowledge_ok(p)) {
                return p;
            }
            free(p);
        }

        if (knowledge_ok(TAM_DATADIR)) {
            return strdup(TAM_DATADIR);
        }

        static const char *const bud_dirs[] = {
            "/usr/share/doc/tamlinux/knowledge",
            "/usr/share/doc/tamlinux",
            NULL
        };
        for (int i = 0; bud_dirs[i] != NULL; i++) {
            if (knowledge_ok(bud_dirs[i])) {
                return strdup(bud_dirs[i]);
            }
        }
    }

    const char *xdg = getenv("XDG_DATA_HOME");
    if (xdg != NULL && xdg[0] != '\0') {
        char *p = tam_path_join(xdg, "/doc/tamlinux/knowledge");
        if (knowledge_ok(p)) {
            return p;
        }
        free(p);
        p = tam_path_join(xdg, "/tamlinux/knowledge");
        if (knowledge_ok(p)) {
            return p;
        }
        free(p);
    }

    const char *home = getenv("HOME");
    if (home != NULL && home[0] != '\0') {
        char *p = tam_path_join(home, "/.local/share/doc/tamlinux/knowledge");
        if (knowledge_ok(p)) {
            return p;
        }
        free(p);
        p = tam_path_join(home, "/.local/share/tamlinux/knowledge");
        if (knowledge_ok(p)) {
            return p;
        }
        free(p);
    }

    const char *dirs = getenv("XDG_DATA_DIRS");
    if (dirs != NULL && dirs[0] != '\0') {
        const char *s = dirs;
        while (*s != '\0') {
            const char *colon = strchr(s, ':');
            size_t len = colon ? (size_t)(colon - s) : strlen(s);
            if (len > 0) {
                char *base = malloc(len + 1);
                memcpy(base, s, len);
                base[len] = '\0';
                char *p = tam_path_join(base, "/doc/tamlinux/knowledge");
                if (knowledge_ok(p)) {
                    free(base);
                    return p;
                }
                free(p);
                p = tam_path_join(base, "/tamlinux/knowledge");
                free(base);
                if (knowledge_ok(p)) {
                    return p;
                }
                free(p);
            }
            if (colon == NULL) {
                break;
            }
            s = colon + 1;
        }
    }

    return NULL;
}

char *find_knowledge_root(void)
{
    return tam_find_knowledge_root();
}

static int knowledge_file_exists(const char *root, const char *rel)
{
    char *p = corpus_join(root, rel);
    int ok = p != NULL && tam_fs_file_exists(p);
    free(p);
    return ok;
}

bool tam_topic_slug(const char *page)
{
    if (page == NULL || page[0] == '\0') return false;
    if (!((page[0] >= 'a' && page[0] <= 'z') ||
          (page[0] >= '0' && page[0] <= '9'))) return false;
    for (const char *p = page + 1; *p != '\0'; p++) {
        if (!((*p >= 'a' && *p <= 'z') ||
              (*p >= '0' && *p <= '9') || *p == '-')) return false;
    }
    return true;
}

typedef const tam_index_entry_t *(*exact_lookup_fn)(const tam_index_t *,
                                                     const char *, bool *);

/* Look up a name through the chosen index rule. True means `out` holds either
 * a page path or a choices view; `choices` reports which. Only an authored
 * stable ID sets `exact_hit`; titles and keywords stay search aliases. */
static bool exact_page(const char *root, const char *page, char *out,
                       size_t cap, bool *exact_hit, bool *choices,
                       exact_lookup_fn lookup, bool mark_exact)
{
    tam_index_t *idx = tam_index_load(root);
    if (idx == NULL) return false;
    bool ambiguous = false;
    const tam_index_entry_t *entry = lookup(idx, page, &ambiguous);
    if (entry != NULL && entry->path != NULL) {
        snprintf(out, cap, "%s", entry->path);
        tam_index_free(idx);
        if (mark_exact && exact_hit != NULL) *exact_hit = true;
        if (choices != NULL) *choices = false;
        return true;
    }
    tam_index_free(idx);
    if (!ambiguous) return false;
    char *encoded = url_encode(page);
    if (encoded == NULL) return false;
    int written = snprintf(out, cap, "tam:explain?topic=%s", encoded);
    free(encoded);
    if (written <= 0 || (size_t)written >= cap) return false;
    if (mark_exact && exact_hit != NULL) *exact_hit = true;
    if (choices != NULL) *choices = true;
    return true;
}

static bool resolve_page_path(const char *root, const char *page, char *out,
                              size_t cap, bool *exact_hit)
{
    static const char suffix[] = ".html";
    if (exact_hit != NULL) *exact_hit = false;

    /* An authored stable ID wins over a same-named file. Ambiguous topics
     * still open the choices view; a miss continues to the path fallback. */
    if (tam_topic_slug(page)) {
        bool choices = false;
        if (exact_page(root, page, out, cap, exact_hit, &choices,
                       tam_index_lookup_topic_exact, true))
            return choices;
    }
    if (strstr(page, ".html") != NULL) {
        snprintf(out, cap, "%s", page);
        return false;
    }
    char cand[600];
    int n = snprintf(cand, sizeof(cand), "%s%s", page, suffix);
    if (n > 0 && (size_t)n < sizeof(cand) && knowledge_file_exists(root, cand)) {
        snprintf(out, cap, "%s", cand);
        return false;
    }
    n = snprintf(cand, sizeof(cand), "%s/index.html", page);
    if (n > 0 && (size_t)n < sizeof(cand) && knowledge_file_exists(root, cand)) {
        snprintf(out, cap, "%s", cand);
        return false;
    }
    /* Titles and keywords remain aliases after real paths, but they are not
     * stable IDs and must not change the miss exit code. */
    bool choices = false;
    if (exact_page(root, page, out, cap, exact_hit, &choices,
                   tam_index_lookup_exact, false))
        return choices;
    snprintf(out, cap, "%s%s", page, suffix);
    return false;
}

/* Resolve a page name and preserve its lens. True means a choices view. */
bool resolve_page(const char *root, const char *page, char *out,
                  size_t cap, bool *exact_hit)
{
    const char *q = strchr(page, '?');
    if (q == NULL) {
        return resolve_page_path(root, page, out, cap, exact_hit);
    }
    char base[600];
    size_t n = (size_t)(q - page);
    if (n >= sizeof(base)) {
        n = sizeof(base) - 1;
    }
    memcpy(base, page, n);
    base[n] = '\0';
    char path[1800];
    bool choices = resolve_page_path(root, base, path, sizeof(path), exact_hit);
    snprintf(out, cap, "%s%c%s", path, choices ? '&' : '?', q + 1);
    return choices;
}

static int shared_prereqs(const tam_index_entry_t *a, const tam_index_entry_t *b)
{
    int n = 0;
    for (size_t i = 0; i < a->num_prereqs; i++) {
        for (size_t j = 0; j < b->num_prereqs; j++) {
            if (strcmp(a->prereqs[i], b->prereqs[j]) == 0) {
                n++;
            }
        }
    }
    return n;
}

/* How `e` relates to `page` through the index's parent links: 0 for a
 * child, 1 for a sibling, 2 for the parent, -1 for any other page. */
static int parent_relation(const tam_index_entry_t *page,
                           const tam_index_entry_t *e)
{
    if (e->parent != NULL && strcmp(e->parent, page->path) == 0) {
        return 0;
    }
    if (page->parent != NULL && e->parent != NULL &&
        strcmp(e->parent, page->parent) == 0) {
        return 1;
    }
    if (page->parent != NULL && strcmp(page->parent, e->path) == 0) {
        return 2;
    }
    return -1;
}

/* Links to at most three relatives of `page` that offer `level`: its
 * children, then its siblings, then its parent (by the index's parent
 * links), each ranked by shared prerequisites, then by title. The level path
 * page is left out, since the level line already links it. NULL when there
 * are none, so the level line links only the level path. */
static char *related_at_level(const tam_index_t *idx,
                              const tam_index_entry_t *page, unsigned level)
{
    enum { MAX_RELATED = 3 };
    char level_path[32];
    snprintf(level_path, sizeof(level_path), "%s.html", tam_level_name(level));
    const tam_index_entry_t *best[MAX_RELATED];
    int best_rel[MAX_RELATED];
    int best_score[MAX_RELATED];
    size_t nbest = 0;
    for (size_t i = 0; i < idx->count; i++) {
        const tam_index_entry_t *e = &idx->entries[i];
        if (e == page || !(e->levels & level) ||
            strcmp(e->path, level_path) == 0) {
            continue;
        }
        int rel = parent_relation(page, e);
        if (rel < 0) {
            continue;
        }
        int score = shared_prereqs(page, e);
        size_t at = nbest;
        while (at > 0 && (rel < best_rel[at - 1] ||
                          (rel == best_rel[at - 1] &&
                           (score > best_score[at - 1] ||
                            (score == best_score[at - 1] &&
                             strcasecmp(e->title, best[at - 1]->title) < 0))))) {
            at--;
        }
        if (at >= MAX_RELATED) {
            continue;
        }
        size_t last = nbest < MAX_RELATED ? nbest : MAX_RELATED - 1;
        for (size_t k = last; k > at; k--) {
            best[k] = best[k - 1];
            best_rel[k] = best_rel[k - 1];
            best_score[k] = best_score[k - 1];
        }
        best[at] = e;
        best_rel[at] = rel;
        best_score[at] = score;
        if (nbest < MAX_RELATED) {
            nbest++;
        }
    }
    if (nbest == 0) {
        return NULL;
    }
    tam_str_t html = tam_str_new("");
    for (size_t k = 0; k < nbest; k++) {
        char *title = tam_html_escape(best[k]->title);
        /* Titles may hold commas, so links are separated by bars. */
        html = tam_str_cat_printf(html, "%s<a href=\"%s\">%s</a>",
                                  k > 0 ? " | " : "", best[k]->path, title);
        free(title);
    }
    char *out = strdup(html);
    tam_str_free(html);
    return out;
}

static const char *find_tag_ci(const char *haystack, const char *needle)
{
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p != '\0'; p++) {
        if (*p == '<' && strncasecmp(p, needle, nlen) == 0) {
            return p;
        }
    }
    return NULL;
}

static tam_str_t append_path_link(tam_str_t html, const char *page,
                                  const char *path_id, const char *label)
{
    char *enc = path_id != NULL ? url_encode(path_id) : NULL;
    if (enc != NULL) {
        html = tam_str_cat_printf(html, "<a href=\"%s?path=%s\">", page, enc);
        free(enc);
    } else {
        html = tam_str_cat_printf(html, "<a href=\"%s\">", page);
    }
    html = tam_html_cat(html, label);
    html = tam_str_cat(html, "</a>");
    return html;
}

static char *splice_path_markup(const char *src, size_t len, const tam_index_t *idx,
                                const char *rel, const char *path_id)
{
    if (idx == NULL || idx->num_paths == 0) {
        return NULL;
    }

    const tam_index_entry_t *entry = tam_index_lookup_path(idx, rel);
    const tam_path_def_t *self_path =
        (entry != NULL && entry->topic != NULL) ? tam_index_find_path(idx, entry->topic) : NULL;

    const tam_path_def_t *active =
        (path_id != NULL && path_id[0] != '\0') ? tam_index_find_path(idx, path_id) : NULL;
    const tam_path_def_t *member_paths[32];
    size_t member_steps[32];
    size_t nmember = tam_index_paths_for_page(idx, rel, member_paths, member_steps, 32);

    size_t active_idx = (size_t)-1;
    if (active != NULL) {
        for (size_t i = 0; i < nmember; i++) {
            if (member_paths[i] == active) {
                active_idx = i;
                break;
            }
        }
    }

    int want_steps = (self_path != NULL && self_path->num_steps > 0);
    int want_nav = (active != NULL || nmember > 0);
    if (!want_steps && !want_nav) {
        return NULL;
    }

    tam_str_t head_extra = tam_str_new("");
    if (active != NULL && active_idx != (size_t)-1) {
        size_t pos = member_steps[active_idx];
        char *enc_active = url_encode(active->id);
        const char *pid = enc_active ? enc_active : active->id;
        if (pos > 0) {
            head_extra = tam_str_cat_printf(
                head_extra, "<meta name=\"prev\" content=\"%s?path=%s\">\n",
                active->steps[pos - 1].path, pid);
        } else if (active->intro_path[0] != '\0' && strcasecmp(active->intro_path, rel) != 0) {
            head_extra = tam_str_cat_printf(
                head_extra, "<meta name=\"prev\" content=\"%s\">\n", active->intro_path);
        }
        if (pos + 1 < active->num_steps) {
            head_extra = tam_str_cat_printf(
                head_extra, "<meta name=\"next\" content=\"%s?path=%s\">\n",
                active->steps[pos + 1].path, pid);
        }
        free(enc_active);
    }

    tam_str_t body_extra = tam_str_new("");
    if (want_steps) {
        body_extra = tam_str_cat(body_extra,
            "\n<section class=\"path-steps\">\n<h2>Steps on this path</h2>\n<ol>\n");
        for (size_t i = 0; i < self_path->num_steps; i++) {
            const tam_path_step_t *st = &self_path->steps[i];
            const tam_index_entry_t *step_e = tam_index_lookup_path(idx, st->path);
            body_extra = tam_str_cat(body_extra, "<li>");
            body_extra = append_path_link(body_extra, st->path, self_path->id, st->title);
            if (step_e != NULL && step_e->summary != NULL && step_e->summary[0] != '\0') {
                body_extra = tam_str_cat(body_extra, " &mdash; ");
                body_extra = tam_html_cat(body_extra, step_e->summary);
            }
            body_extra = tam_str_cat(body_extra, "</li>\n");
        }
        body_extra = tam_str_cat(body_extra, "</ol>\n</section>\n");
    }

    if (want_nav) {
        body_extra = tam_str_cat(body_extra, "\n<nav class=\"learning-path\" aria-label=\"Learning path\">\n");
        if (active != NULL && active_idx != (size_t)-1) {
            size_t pos = member_steps[active_idx];
            char *enc_id = url_encode(active->id);
            body_extra = tam_str_cat_printf(
                body_extra, "<p><strong>Learning path:</strong> <a href=\"tam:path?id=%s\">",
                enc_id ? enc_id : active->id);
            free(enc_id);
            body_extra = tam_html_cat(body_extra, active->title);
            body_extra = tam_str_cat_printf(body_extra, "</a> (Step %zu of %zu)",
                                            pos + 1, active->num_steps);
            if (pos > 0) {
                char label[256];
                snprintf(label, sizeof(label), "Back: %s", active->steps[pos - 1].title);
                body_extra = tam_str_cat(body_extra, " &mdash; ");
                body_extra = append_path_link(body_extra, active->steps[pos - 1].path,
                                              active->id, label);
            }
            if (pos + 1 < active->num_steps) {
                char label[256];
                snprintf(label, sizeof(label), "Next: %s", active->steps[pos + 1].title);
                body_extra = tam_str_cat(body_extra, " | ");
                body_extra = append_path_link(body_extra, active->steps[pos + 1].path,
                                              active->id, label);
            } else {
                body_extra = tam_str_cat(body_extra, " | Path complete (<a href=\"tam:paths\">All paths</a>)");
            }
            body_extra = tam_str_cat_printf(body_extra, " | <a href=\"%s?path=none\">Leave path</a></p>\n", rel);

            if (nmember > 1) {
                body_extra = tam_str_cat(body_extra, "<p><strong>Switch course:</strong> ");
                int first = 1;
                for (size_t i = 0; i < nmember; i++) {
                    if (member_paths[i] == active) continue;
                    if (!first) body_extra = tam_str_cat(body_extra, " | ");
                    char label[256];
                    snprintf(label, sizeof(label), "%s (Step %zu of %zu)",
                             member_paths[i]->title, member_steps[i] + 1,
                             member_paths[i]->num_steps);
                    body_extra = append_path_link(body_extra, rel, member_paths[i]->id, label);
                    first = 0;
                }
                body_extra = tam_str_cat(body_extra, "</p>\n");
            }
        } else if (active != NULL) {
            char *enc_id = url_encode(active->id);
            body_extra = tam_str_cat_printf(
                body_extra, "<p><strong>Active path:</strong> <a href=\"tam:path?id=%s\">",
                enc_id ? enc_id : active->id);
            free(enc_id);
            body_extra = tam_html_cat(body_extra, active->title);
            body_extra = tam_str_cat(body_extra, "</a> (off-path page)");
            if (active->num_steps > 0) {
                body_extra = tam_str_cat(body_extra, " &mdash; ");
                body_extra = append_path_link(body_extra, active->steps[0].path,
                                              active->id, "Resume path");
            } else if (active->intro_path[0] != '\0') {
                body_extra = tam_str_cat_printf(body_extra, " &mdash; <a href=\"%s\">Resume path</a>",
                                                active->intro_path);
            }
            body_extra = tam_str_cat_printf(body_extra, " | <a href=\"%s?path=none\">Leave path</a></p>\n", rel);

            if (nmember > 0) {
                body_extra = tam_str_cat(body_extra, "<p><strong>Follow a path from here:</strong> ");
                for (size_t i = 0; i < nmember; i++) {
                    if (i > 0) body_extra = tam_str_cat(body_extra, " | ");
                    char label[256];
                    snprintf(label, sizeof(label), "%s (Step %zu of %zu)",
                             member_paths[i]->title, member_steps[i] + 1,
                             member_paths[i]->num_steps);
                    body_extra = append_path_link(body_extra, rel, member_paths[i]->id, label);
                }
                body_extra = tam_str_cat(body_extra, "</p>\n");
            }
        } else {
            body_extra = tam_str_cat(body_extra, "<p><strong>Follow a path from here:</strong> ");
            for (size_t i = 0; i < nmember; i++) {
                if (i > 0) body_extra = tam_str_cat(body_extra, " | ");
                char label[256];
                snprintf(label, sizeof(label), "%s (Step %zu of %zu)",
                         member_paths[i]->title, member_steps[i] + 1,
                         member_paths[i]->num_steps);
                body_extra = append_path_link(body_extra, rel, member_paths[i]->id, label);
            }
            body_extra = tam_str_cat(body_extra, " | <a href=\"tam:paths\">All paths</a></p>\n");
        }
        body_extra = tam_str_cat(body_extra, "</nav>\n");
    }

    const char *head_end = head_extra[0] != '\0' ? find_tag_ci(src, "</head>") : NULL;
    const char *body_end = body_extra[0] != '\0' ? find_tag_ci(src, "</body>") : NULL;
    if (head_end != NULL && body_end != NULL && head_end > body_end) {
        head_end = NULL;
    }

    tam_str_t combined = tam_str_new("");
    const char *cursor = src;
    if (head_end != NULL) {
        combined = tam_str_cat_len(combined, cursor, (size_t)(head_end - cursor));
        combined = tam_str_cat(combined, head_extra);
        cursor = head_end;
    } else if (head_extra[0] != '\0') {
        combined = tam_str_cat(combined, head_extra);
    }
    if (body_end != NULL) {
        combined = tam_str_cat_len(combined, cursor, (size_t)(body_end - cursor));
        combined = tam_str_cat(combined, body_extra);
        cursor = body_end;
        combined = tam_str_cat_len(combined, cursor, (size_t)((src + len) - cursor));
    } else {
        combined = tam_str_cat_len(combined, cursor, (size_t)((src + len) - cursor));
        combined = tam_str_cat(combined, body_extra);
    }

    tam_str_free(head_extra);
    tam_str_free(body_extra);
    char *out = strdup(combined);
    tam_str_free(combined);
    return out;
}

/* Read a corpus page and prepare it at its selected level. `href` may carry
 * "?level=NAME" and/or "?path=ID". A page without that level is shown whole
 * under a banner. Returns NULL when the page is missing or unreadable. */
char *read_corpus_page(const char *root, const char *href,
                       size_t *out_len, tam_depth_info_t *info)
{
    char path_id[256] = {0};
    if (tam_addr_param(href, "path", path_id, sizeof(path_id))) {
        if (strcasecmp(path_id, "none") == 0 || strcasecmp(path_id, "off") == 0) {
            path_id[0] = '\0';
        }
    }
    unsigned level = 0;
    char *rel = tam_depth_split_href(href, &level);
    if (rel == NULL) {
        return NULL;
    }
    char *path = corpus_join(root, rel);
    if (path == NULL) {
        free(rel);
        return NULL;
    }
    size_t len = 0;
    char *src = tam_fs_read(path, 0, &len);
    free(path);
    if (src == NULL) {
        free(rel);
        return NULL;
    }
    char *available = tam_documentation_markup(src, len);
    if (!available) { free(src); free(rel); return NULL; }
    free(src);
    src = available;
    len = strlen(src);
    int rev = 0;
    char updated[64] = {0};
    char *related = NULL;
    tam_index_t *idx = tam_index_load(root);
    char *spliced = NULL;
    if (idx != NULL) {
        const tam_index_entry_t *e = tam_index_lookup_path(idx, rel);
        if (e != NULL && e->rev > 0 && e->updated != NULL && e->updated[0] != '\0') {
            rev = e->rev;
            snprintf(updated, sizeof(updated), "%s", e->updated);
        }
        if (e != NULL && level != 0 && !(tam_depth_declared(src, len) & level)) {
            related = related_at_level(idx, e, level);
        }
        spliced = splice_path_markup(src, len, idx, rel, path_id);
        tam_index_free(idx);
    }
    if (info != NULL) {
        info->revision[0] = '\0';
        if (rev > 0 && updated[0] != '\0') {
            snprintf(info->revision, sizeof(info->revision),
                     "Rev %d Last updated %s", rev, updated);
        }
    }
    const char *work_src = spliced != NULL ? spliced : src;
    size_t work_len = spliced != NULL ? strlen(spliced) : len;
    char *numbered = tam_fold_number(work_src, work_len);
    free(spliced);
    if (numbered == NULL) { free(related); free(src); free(rel); return NULL; }
    char *html = tam_depth_prepare(numbered, strlen(numbered), rel, level,
                                   related, out_len, info);
    free(numbered);
    free(related);
    free(src);
    free(rel);
    return html;
}

tam_document_t *tam_corpus_page_document(const tam_loader_ctx_t *ctx,
                                         const char *href, int content_width)
{
    if (ctx == NULL || href == NULL || href[0] == '\0') {
        return NULL;
    }
    if (ctx->root == NULL && ctx->stdin_html == NULL) {
        return NULL;
    }
    char *open = NULL;
    char *bare = tam_fold_split_href(href, &open);
    if (bare == NULL) { free(open); return NULL; }
    if (ctx->root == NULL && strcmp(bare, "<stdin>") != 0) {
        free(bare); free(open); return NULL;
    }
    size_t len = 0;
    tam_depth_info_t info = {0};
    char *src = strcmp(bare, "<stdin>") == 0 && ctx->stdin_html != NULL
        ? tam_fold_number(ctx->stdin_html, ctx->stdin_len)
        : read_corpus_page(ctx->root, bare, &len, &info);
    free(bare);
    if (src == NULL) {
        free(open);
        return NULL;
    }
    tam_document_t *doc = tam_fold_render(src, strlen(src), content_width, open, 0);
    free(open);
    free(src);
    if (doc != NULL) {
        doc->levels = info.levels;
        doc->hidden = info.hidden;
        if (info.revision[0] != '\0') {
            doc->revision = strdup(info.revision);
        }
    }
    return doc;
}
