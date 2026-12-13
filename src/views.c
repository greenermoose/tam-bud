/* Generated guide views built from the corpus index: the topic guide, the
 * keyword index, topics, catalog, hubs and learning paths. */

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
#include "template.h"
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

char *url_encode(const char *s)
{
    if (s == NULL) return NULL;
    size_t len = strlen(s);
    char *out = malloc(len * 3 + 1);
    if (out == NULL) return NULL;
    char *o = out;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') {
            *o++ = (char)c;
        } else {
            sprintf(o, "%%%02X", c);
            o += 3;
        }
    }
    *o = '\0';
    return out;
}

static void fill_level_strings(unsigned level,
                               const char **out_name,
                               const char **out_label,
                               char *query_buf, size_t query_cap,
                               const char **out_has)
{
    const char *lname = (level != 0 && tam_level_name(level) != NULL)
        ? tam_level_name(level) : "";
    *out_name = lname;
    *out_label = tam_level_label(level);
    if (lname[0] != '\0') {
        snprintf(query_buf, query_cap, "?level=%s", lname);
        *out_has = "1";
    } else {
        query_buf[0] = '\0';
        *out_has = "";
    }
}

static tam_document_t *render_full_html(tam_str_t html, int width)
{
    if (html == NULL) return NULL;
    tam_document_t *doc = tam_doc_render_html(html, tam_str_len(html), width);
    tam_str_free(html);
    return doc;
}

tam_document_t *tam_topic_guide_document(const char *root, const char *topic, unsigned level, int width)
{
    tam_index_t *idx = tam_index_load(root);
    if (idx == NULL) {
        return NULL;
    }
    const tam_index_entry_t *matches[64];
    size_t num_matches = tam_index_find_topic_pages(idx, topic, level, matches, 64);
    /* No page at the reader's level: list every level under a banner rather
     * than fail. */
    unsigned missing = 0;
    if (num_matches == 0 && level != 0) {
        num_matches = tam_index_find_topic_pages(idx, topic, 0, matches, 64);
        missing = level;
        level = 0;
    }
    if (num_matches == 0) {
        tam_index_free(idx);
        return NULL;
    }

    static const tam_crumb_t crumbs[] = {
        { "index.html", "Guide" }, { "tam:topics", "Topics" }, { NULL, "Topic Guide" }
    };
    tam_str_t title = tam_str_cat(tam_str_new("Topic Guide: "), topic);
    unsigned lens = missing != 0 ? missing : level;
    char *level_line = NULL;
    if (lens != 0) {
        level_line = tam_level_lines(missing != 0 ? TAM_LEVEL_ALL : lens, lens,
                                     missing != 0, NULL);
    }

    tam_str_t list = tam_str_new("<dl>\n");
    for (size_t i = 0; i < num_matches; i++) {
        const tam_index_entry_t *e = matches[i];
        char *esc_title = tam_html_escape(e->title);
        char *esc_summary = tam_html_escape(e->summary);
        char track_cap[32] = {0};
        if (e->track != NULL && e->track[0] != '\0') {
            snprintf(track_cap, sizeof(track_cap), "%s", e->track);
            track_cap[0] = (char)toupper((unsigned char)track_cap[0]);
        } else {
            snprintf(track_cap, sizeof(track_cap), "Use");
        }
        char levels_buf[128] = {0};
        if (e->levels != 0) {
            char lvl_names[64];
            tam_level_format(e->levels, ", ", lvl_names, sizeof(lvl_names));
            snprintf(levels_buf, sizeof(levels_buf), " | Levels: %s", lvl_names);
        }

        if (level != 0) {
            list = tam_str_cat_printf(list,
                "<dt><a href=\"%s?level=%s\">%s</a> [%s%s]</dt>\n<dd>%s</dd>\n",
                e->path, tam_level_name(level), esc_title, track_cap, levels_buf, esc_summary);
        } else {
            list = tam_str_cat_printf(list,
                "<dt><a href=\"%s\">%s</a> [%s%s]</dt>\n<dd>%s</dd>\n",
                e->path, esc_title, track_cap, levels_buf, esc_summary);
        }
        free(esc_title);
        free(esc_summary);
    }
    list = tam_str_cat(list, "</dl>\n");
    tam_index_free(idx);

    char *tmpl = tam_template_load(root, "topic-guide");
    if (tmpl != NULL) {
        tam_str_t nav = tam_breadcrumbs_html(crumbs, 3);
        const char *lname, *llabel, *has_lvl;
        char lquery[32];
        fill_level_strings(level, &lname, &llabel, lquery, sizeof(lquery), &has_lvl);
        char count_buf[32];
        snprintf(count_buf, sizeof(count_buf), "%zu", num_matches);

        const tam_tmpl_var_t vars[] = {
            { "page_title",  title ? title : "",         TAM_TMPL_TEXT },
            { "breadcrumbs", nav ? nav : "",             TAM_TMPL_HTML },
            { "level_line",  level_line ? level_line : "", TAM_TMPL_HTML },
            { "level_name",  lname,                      TAM_TMPL_TEXT },
            { "level_label", llabel,                     TAM_TMPL_TEXT },
            { "level_query", lquery,                     TAM_TMPL_TEXT },
            { "has_level",   has_lvl,                    TAM_TMPL_TEXT },
            { "topic",       topic,                      TAM_TMPL_TEXT },
            { "match_count", count_buf,                  TAM_TMPL_TEXT },
            { "matches",     list ? list : "",           TAM_TMPL_HTML },
        };
        tam_str_t html = tam_template_render(tmpl, vars, sizeof(vars) / sizeof(vars[0]));
        free(tmpl);
        tam_str_free(nav);
        tam_str_free(title);
        free(level_line);
        tam_str_free(list);
        return render_full_html(html, width);
    }

    char *esc_topic = tam_html_escape(topic);
    tam_str_t html = tam_page_begin(title, NULL, crumbs, 3);
    tam_str_free(title);
    if (level_line != NULL) {
        html = tam_str_cat(html, level_line);
        free(level_line);
    }
    if (level != 0) {
        html = tam_str_cat_printf(html, "<h1>Topic Guide: %s (%s Level)</h1>\n", esc_topic, tam_level_name(level));
    } else {
        html = tam_str_cat_printf(html, "<h1>Topic Guide: %s</h1>\n", esc_topic);
    }
    html = tam_str_cat_printf(html,
        "<p>Topic guide to pages in the Tamlinux guide covering <strong>%s</strong>.<br>\n"
        "Select a page with <kbd>Tab</kbd> and press <kbd>Enter</kbd> to view it.<br>\n"
        "Press <kbd>u</kbd> to go back, <kbd>`</kbd> to return to the guide index, or <kbd>q</kbd> to exit.</p>\n",
        esc_topic);
    free(esc_topic);
    html = tam_str_cat(html, list ? list : "");
    tam_str_free(list);
    return tam_page_render(html, width);
}

tam_document_t *tam_topic_keywords_document(const char *root, unsigned level, int width)
{
    (void)level;
    return tam_guide_search_document(root, NULL, width);
}

static int entry_title_order(const void *a, const void *b)
{
    const tam_index_entry_t *ea = *(const tam_index_entry_t * const *)a;
    const tam_index_entry_t *eb = *(const tam_index_entry_t * const *)b;
    int cmp = strcasecmp(ea->title, eb->title);
    return cmp ? cmp : strcmp(ea->path, eb->path);
}

tam_document_t *tam_catalog_document(const char *root, unsigned level, int width)
{
    tam_index_t *idx = tam_index_load(root);
    if (idx == NULL) {
        return NULL;
    }

    const tam_index_entry_t **ordered = calloc(idx->count ? idx->count : 1, sizeof(*ordered));
    if (ordered == NULL) { tam_index_free(idx); return NULL; }
    for (size_t i = 0; i < idx->count; i++) ordered[i] = &idx->entries[i];
    qsort(ordered, idx->count, sizeof(*ordered), entry_title_order);

    tam_str_t rows = tam_str_new("");
    for (size_t i = 0; i < idx->count; i++) {
        const tam_index_entry_t *e = ordered[i];
        if (level != 0) {
            rows = tam_str_cat_printf(rows, "<tr><td><a href=\"%s?level=%s\">",
                                      e->path, tam_level_name(level));
        } else {
            rows = tam_str_cat_printf(rows, "<tr><td><a href=\"%s\">", e->path);
        }
        rows = tam_html_cat(rows, e->title);
        rows = tam_str_cat(rows, "</a></td><td>");
        rows = tam_html_cat(rows, e->summary);
        rows = tam_str_cat(rows, "</td></tr>\n");
    }
    free(ordered);
    size_t count = idx->count;
    tam_index_free(idx);

    tam_str_t table = tam_str_new("<table>\n<tr><th>Page</th><th>Subject Matter</th></tr>\n");
    table = tam_str_cat(table, rows ? rows : "");
    table = tam_str_cat(table, "</table>\n");

    static const tam_crumb_t crumbs[] = { { "index.html", "Guide" }, { NULL, "Catalog" } };

    char *tmpl = tam_template_load(root, "catalog");
    if (tmpl != NULL) {
        tam_str_t nav = tam_breadcrumbs_html(crumbs, 2);
        const char *lname, *llabel, *has_lvl;
        char lquery[32];
        fill_level_strings(level, &lname, &llabel, lquery, sizeof(lquery), &has_lvl);
        char count_buf[32];
        snprintf(count_buf, sizeof(count_buf), "%zu", count);

        const tam_tmpl_var_t vars[] = {
            { "page_title",    "All Pages A to Z",       TAM_TMPL_TEXT },
            { "breadcrumbs",   nav ? nav : "",           TAM_TMPL_HTML },
            { "level_line",    "",                       TAM_TMPL_HTML },
            { "level_name",    lname,                    TAM_TMPL_TEXT },
            { "level_label",   llabel,                   TAM_TMPL_TEXT },
            { "level_query",   lquery,                   TAM_TMPL_TEXT },
            { "has_level",     has_lvl,                  TAM_TMPL_TEXT },
            { "page_count",    count_buf,                TAM_TMPL_TEXT },
            { "catalog_rows",  rows ? rows : "",         TAM_TMPL_HTML },
            { "catalog_table", table ? table : "",       TAM_TMPL_HTML },
        };
        tam_str_t html = tam_template_render(tmpl, vars, sizeof(vars) / sizeof(vars[0]));
        free(tmpl);
        tam_str_free(nav);
        tam_str_free(rows);
        tam_str_free(table);
        return render_full_html(html, width);
    }

    tam_str_free(rows);
    tam_str_t html = tam_page_begin("All Pages A to Z", NULL, crumbs, 2);
    if (level != 0) {
        html = tam_str_cat_printf(html, "<h1>All Pages A to Z (%s)</h1>\n",
                                  tam_level_name(level));
    } else {
        html = tam_str_cat(html, "<h1>All Pages A to Z</h1>\n");
    }
    html = tam_str_cat(html, table ? table : "");
    tam_str_free(table);
    return tam_page_render(html, width);
}

tam_document_t *tam_topics_document(const char *root, unsigned level, int width)
{
    tam_index_t *idx = tam_index_load(root);
    if (idx == NULL) return NULL;
    static const tam_crumb_t crumbs[] = { { "index.html", "Guide" }, { NULL, "Topics" } };
    /* Line Lb follows the breadcrumb on every Guide view; the table starts
     * straight after it, so nothing sits above the topic list. */
    char *lb = tam_level_lines(0, level, 0, NULL);

    tam_str_t rows = tam_str_new("");
    for (size_t i = 0; i < idx->count; i++) {
        const tam_index_entry_t *e = &idx->entries[i];
        if (level != 0) {
            rows = tam_str_cat_printf(rows, "<tr><td><a href=\"%s?level=%s\">",
                                      e->path, tam_level_name(level));
        } else {
            rows = tam_str_cat_printf(rows, "<tr><td><a href=\"%s\">", e->path);
        }
        rows = tam_html_cat(rows, e->topic);
        rows = tam_str_cat(rows, "</a></td><td>");
        rows = tam_html_cat(rows, e->summary);
        rows = tam_str_cat(rows, "</td></tr>\n");
    }
    size_t count = idx->count;
    tam_index_free(idx);

    tam_str_t table = tam_str_new("<table>\n<tr><th>Topic</th><th>Covers</th></tr>\n");
    table = tam_str_cat(table, rows ? rows : "");
    table = tam_str_cat(table, "</table>\n");

    char *tmpl = tam_template_load(root, "topics");
    if (tmpl != NULL) {
        tam_str_t nav = tam_breadcrumbs_html(crumbs, 2);
        const char *lname, *llabel, *has_lvl;
        char lquery[32];
        fill_level_strings(level, &lname, &llabel, lquery, sizeof(lquery), &has_lvl);
        char count_buf[32];
        snprintf(count_buf, sizeof(count_buf), "%zu", count);

        const tam_tmpl_var_t vars[] = {
            { "page_title",   "Topics A to Z",      TAM_TMPL_TEXT },
            { "breadcrumbs",  nav ? nav : "",       TAM_TMPL_HTML },
            { "level_line",   lb ? lb : "",         TAM_TMPL_HTML },
            { "level_name",   lname,                TAM_TMPL_TEXT },
            { "level_label",  llabel,               TAM_TMPL_TEXT },
            { "level_query",  lquery,               TAM_TMPL_TEXT },
            { "has_level",    has_lvl,              TAM_TMPL_TEXT },
            { "topic_count",  count_buf,            TAM_TMPL_TEXT },
            { "topics_rows",  rows ? rows : "",     TAM_TMPL_HTML },
            { "topics_table", table ? table : "",   TAM_TMPL_HTML },
        };
        tam_str_t html = tam_template_render(tmpl, vars, sizeof(vars) / sizeof(vars[0]));
        free(tmpl);
        tam_str_free(nav);
        free(lb);
        tam_str_free(rows);
        tam_str_free(table);
        return render_full_html(html, width);
    }

    tam_str_free(rows);
    tam_str_t html = tam_page_begin("Topics A to Z", NULL, crumbs, 2);
    if (lb != NULL) { html = tam_str_cat(html, lb); free(lb); }
    html = tam_str_cat(html, table ? table : "");
    tam_str_free(table);
    return tam_page_render(html, width);
}

static tam_str_t build_hub_group_dl(const tam_index_entry_t *const *entries,
                                    size_t count,
                                    const char *const *tracks, size_t ntracks)
{
    size_t hits = 0;
    for (size_t t = 0; t < ntracks; t++)
        for (size_t i = 0; i < count; i++)
            if (entries[i]->track && strcmp(entries[i]->track, tracks[t]) == 0) hits++;
    if (!hits) return tam_str_new("");
    tam_str_t dl = tam_str_new("<dl>");
    for (size_t t = 0; t < ntracks; t++) {
        for (size_t i = 0; i < count; i++) {
            const tam_index_entry_t *e = entries[i];
            if (!e->track || strcmp(e->track, tracks[t]) != 0) continue;
            dl = tam_str_cat_printf(dl, "<dt><a href=\"%s\">", e->path);
            dl = tam_html_cat(dl, e->title);
            dl = tam_str_cat(dl, "</a></dt><dd>");
            dl = tam_html_cat(dl, e->summary);
            dl = tam_str_cat(dl, "</dd>");
        }
    }
    return tam_str_cat(dl, "</dl>");
}

tam_document_t *tam_hubs_document(const char *root, unsigned level, int width,
                                  const char *open, int plain_output)
{
    tam_index_t *idx = tam_index_load(root);
    if (idx == NULL) return NULL;
    static const tam_crumb_t crumbs[] = { { "index.html", "Guide" }, { NULL, "Browse hubs" } };
    static const struct {
        const char *title;
        const char *const tracks[4];
    } groups[] = {
        { "Using your system", { "tamlinux", "desktop", "terminal", "systems" } },
        { "Understanding computing", { "hardware", "networking", "security", "programming" } }
    };
    const tam_index_entry_t **ordered = calloc(idx->count ? idx->count : 1, sizeof(*ordered));
    if (ordered == NULL) { tam_index_free(idx); return NULL; }
    size_t shown = 0;
    for (size_t i = 0; i < idx->count; i++) {
        const tam_index_entry_t *e = &idx->entries[i];
        if (!e->parent || strcmp(e->parent, "index.html") != 0) continue;
        if (e->kind && strcmp(e->kind, "hub") != 0) continue;
        int subject = 0;
        for (size_t g = 0; g < sizeof(groups)/sizeof(groups[0]) && !subject; g++)
            for (size_t j = 0; j < 4; j++)
                if (e->track && strcmp(e->track, groups[g].tracks[j]) == 0) subject = 1;
        if (!subject) continue;
        ordered[shown++] = e;
    }
    if (!shown) {
        free(ordered);
        tam_index_free(idx);
        return tam_catalog_document(root, level, width);
    }

    tam_str_t hubs_using = build_hub_group_dl(ordered, shown, groups[0].tracks, 4);
    tam_str_t hubs_understanding = build_hub_group_dl(ordered, shown, groups[1].tracks, 4);
    tam_str_t hubs_all = tam_str_new("");
    if (hubs_using && hubs_using[0] != '\0') {
        hubs_all = tam_str_cat_printf(hubs_all, "<h2>%s</h2>%s", groups[0].title, hubs_using);
    }
    if (hubs_understanding && hubs_understanding[0] != '\0') {
        hubs_all = tam_str_cat_printf(hubs_all, "<h2>%s</h2>%s", groups[1].title, hubs_understanding);
    }
    free(ordered);
    tam_index_free(idx);

    tam_str_t html = NULL;
    char *tmpl = tam_template_load(root, "hubs");
    if (tmpl != NULL) {
        tam_str_t nav = tam_breadcrumbs_html(crumbs, 2);
        const char *lname, *llabel, *has_lvl;
        char lquery[32];
        fill_level_strings(level, &lname, &llabel, lquery, sizeof(lquery), &has_lvl);
        char count_buf[32];
        snprintf(count_buf, sizeof(count_buf), "%zu", shown);

        const tam_tmpl_var_t vars[] = {
            { "page_title",         "Browse hubs",                                     TAM_TMPL_TEXT },
            { "breadcrumbs",        nav ? nav : "",                                    TAM_TMPL_HTML },
            { "level_line",         "",                                                TAM_TMPL_HTML },
            { "level_name",         lname,                                             TAM_TMPL_TEXT },
            { "level_label",        llabel,                                            TAM_TMPL_TEXT },
            { "level_query",        lquery,                                            TAM_TMPL_TEXT },
            { "has_level",          has_lvl,                                           TAM_TMPL_TEXT },
            { "hub_count",          count_buf,                                         TAM_TMPL_TEXT },
            { "hubs",               hubs_all ? hubs_all : "",                          TAM_TMPL_HTML },
            { "hubs_using",         hubs_using ? hubs_using : "",                      TAM_TMPL_HTML },
            { "hubs_understanding", hubs_understanding ? hubs_understanding : "",      TAM_TMPL_HTML },
        };
        html = tam_template_render(tmpl, vars, sizeof(vars) / sizeof(vars[0]));
        free(tmpl);
        tam_str_free(nav);
    } else {
        html = tam_page_begin("Browse hubs", NULL, crumbs, 2);
        html = tam_str_cat(html,
            "<aside class=\"first-time\"><p>Hubs are the subject homes of the Guide. Each hub gathers the pages that belong to one subject and leads into smaller hubs for its parts. A <strong>path</strong> is a guided reading order with steps and checkpoints, for learning a subject in sequence. A <strong>topic</strong> is one page about one thing, listed in the A&ndash;Z catalog for when you already know what you want. Start with a hub to explore a subject, choose a path to learn step by step, or use topics and search to look something up.</p></aside>");
        html = tam_str_cat(html, hubs_all ? hubs_all : "");
        html = tam_str_cat(html, "<p><a href=\"tam:catalog\">All pages A&ndash;Z</a> · <a href=\"tam:paths\">Learn step by step</a> · <a href=\"tam:search\">Search</a></p>");
        html = tam_page_end(html);
    }
    tam_str_free(hubs_using);
    tam_str_free(hubs_understanding);
    tam_str_free(hubs_all);

    if (html == NULL) return NULL;
    if (plain_output) return render_full_html(html, width);
    char *numbered = tam_fold_number(html, tam_str_len(html));
    tam_str_free(html);
    if (numbered == NULL) return NULL;
    tam_document_t *doc = tam_fold_render(numbered, strlen(numbered), width, open, 0);
    free(numbered);
    return doc;
}

static tam_str_t append_step_href(tam_str_t html, const char *path,
                                  const char *path_id, unsigned level)
{
    char *enc_id = url_encode(path_id);
    html = tam_str_cat_printf(html, "%s?path=%s", path, enc_id ? enc_id : path_id);
    if (level != 0 && tam_level_name(level) != NULL) {
        html = tam_str_cat_printf(html, "&amp;level=%s", tam_level_name(level));
    }
    free(enc_id);
    return html;
}

static tam_str_t append_step_href_raw(tam_str_t s, const char *path,
                                      const char *path_id, unsigned level)
{
    char *enc_id = url_encode(path_id);
    s = tam_str_cat_printf(s, "%s?path=%s", path, enc_id ? enc_id : path_id);
    if (level != 0 && tam_level_name(level) != NULL) {
        s = tam_str_cat_printf(s, "&level=%s", tam_level_name(level));
    }
    free(enc_id);
    return s;
}

static const char *PATHS_INTRO =
    "Learning paths are short courses you can follow at your own pace. "
    "Each one tells you what you will be able to do, what you need first, "
    "and about how long it takes, then walks you through a few pages with "
    "checkpoints and a final task. Choose the outcome you want; the Guide "
    "keeps your place when a page belongs to more than one path.";

static tam_str_t append_path_card(tam_str_t html, const tam_path_def_t *p)
{
    char *enc_id = url_encode(p->id);
    html = tam_str_cat_printf(html, "<h3 id=\"path-%s\">", p->id);
    html = tam_html_cat(html, p->title);
    html = tam_str_cat(html, "</h3>\n<p>");
    html = tam_html_cat(html, p->summary);
    html = tam_str_cat(html, "</p>\n");
    if (p->outcome != NULL && p->outcome[0] != '\0') {
        html = tam_str_cat(html, "<p><strong>Outcome:</strong> ");
        html = tam_html_cat(html, p->outcome);
        html = tam_str_cat(html, "</p>\n");
    }
    if (p->prerequisites != NULL && p->prerequisites[0] != '\0') {
        html = tam_str_cat(html, "<p><strong>Prerequisites:</strong> ");
        html = tam_str_cat(html, p->prerequisites);
        html = tam_str_cat(html, "</p>\n");
    }
    if (p->time != NULL && p->time[0] != '\0') {
        html = tam_str_cat(html, "<p><strong>Time:</strong> ");
        html = tam_html_cat(html, p->time);
        html = tam_str_cat(html, "</p>\n");
    }
    html = tam_str_cat_printf(
        html, "<p><a href=\"tam:path?id=%s\">Open this path</a> "
              "(%zu step%s)</p>\n",
        enc_id ? enc_id : p->id, p->num_steps,
        p->num_steps == 1 ? "" : "s");
    free(enc_id);
    return html;
}

tam_document_t *tam_paths_document(const char *root, const char *path_id,
                                   unsigned level, int width)
{
    tam_index_t *idx = tam_index_load(root);
    if (idx == NULL) {
        return NULL;
    }

    if (path_id != NULL && path_id[0] != '\0') {
        const tam_path_def_t *p = tam_index_find_path(idx, path_id);
        if (p == NULL) {
            tam_index_free(idx);
            return NULL;
        }
        static const tam_crumb_t crumbs[] = {
            { "index.html", "Guide" }, { "tam:paths", "Learning Paths" }, { NULL, "Path" }
        };
        tam_str_t doc_title = tam_str_cat(tam_str_new("Learning Path: "), p->title);
        tam_str_t steps_html = tam_str_new("");
        tam_str_t start_href = tam_str_new("");
        if (p->num_steps > 0) {
            start_href = append_step_href_raw(start_href, p->steps[0].path, p->id, level);
            steps_html = tam_str_cat(steps_html, "<ol>\n");
            for (size_t i = 0; i < p->num_steps; i++) {
                const tam_path_step_t *st = &p->steps[i];
                const tam_index_entry_t *e = tam_index_lookup_path(idx, st->path);
                steps_html = tam_str_cat(steps_html, "<li><a href=\"");
                steps_html = append_step_href(steps_html, st->path, p->id, level);
                steps_html = tam_str_cat(steps_html, "\">");
                steps_html = tam_html_cat(steps_html, st->title);
                steps_html = tam_str_cat(steps_html, "</a>");
                if (e != NULL && e->summary != NULL && e->summary[0] != '\0') {
                    steps_html = tam_str_cat(steps_html, " &mdash; ");
                    steps_html = tam_html_cat(steps_html, e->summary);
                }
                steps_html = tam_str_cat(steps_html, "</li>\n");
            }
            steps_html = tam_str_cat(steps_html, "</ol>\n");
        }

        char *tmpl = tam_template_load(root, "path");
        if (tmpl != NULL) {
            tam_str_t nav = tam_breadcrumbs_html(crumbs, 3);
            const char *lname, *llabel, *has_lvl;
            char lquery[32];
            fill_level_strings(level, &lname, &llabel, lquery, sizeof(lquery), &has_lvl);
            char *enc_id = url_encode(p->id);
            char count_buf[32];
            snprintf(count_buf, sizeof(count_buf), "%zu", p->num_steps);

            const tam_tmpl_var_t vars[] = {
                { "page_title",      doc_title ? doc_title : "",         TAM_TMPL_TEXT },
                { "breadcrumbs",     nav ? nav : "",                     TAM_TMPL_HTML },
                { "level_line",      "",                                 TAM_TMPL_HTML },
                { "level_name",      lname,                              TAM_TMPL_TEXT },
                { "level_label",     llabel,                             TAM_TMPL_TEXT },
                { "level_query",     lquery,                             TAM_TMPL_TEXT },
                { "has_level",       has_lvl,                            TAM_TMPL_TEXT },
                { "path_id",         p->id ? p->id : "",                 TAM_TMPL_TEXT },
                { "path_id_encoded", enc_id ? enc_id : (p->id ? p->id : ""), TAM_TMPL_TEXT },
                { "title",           p->title ? p->title : "",           TAM_TMPL_TEXT },
                { "summary",         p->summary ? p->summary : "",       TAM_TMPL_TEXT },
                { "category",        p->category ? p->category : "",     TAM_TMPL_TEXT },
                { "outcome",         p->outcome ? p->outcome : "",       TAM_TMPL_TEXT },
                { "prerequisites",   p->prerequisites ? p->prerequisites : "", TAM_TMPL_HTML },
                { "time",            p->time ? p->time : "",             TAM_TMPL_TEXT },
                { "step_count",      count_buf,                          TAM_TMPL_TEXT },
                { "step_word",       p->num_steps == 1 ? "step" : "steps", TAM_TMPL_TEXT },
                { "has_steps",       p->num_steps > 0 ? "1" : "",        TAM_TMPL_TEXT },
                { "start_href",      start_href ? start_href : "",       TAM_TMPL_TEXT },
                { "intro_path",      p->intro_path ? p->intro_path : "", TAM_TMPL_TEXT },
                { "steps",           steps_html ? steps_html : "",       TAM_TMPL_HTML },
            };
            tam_str_t html = tam_template_render(tmpl, vars, sizeof(vars) / sizeof(vars[0]));
            free(tmpl);
            free(enc_id);
            tam_str_free(nav);
            tam_str_free(doc_title);
            tam_str_free(start_href);
            tam_str_free(steps_html);
            tam_index_free(idx);
            return render_full_html(html, width);
        }

        tam_str_free(start_href);
        tam_str_t html = tam_page_begin(doc_title, NULL, crumbs, 3);
        tam_str_free(doc_title);

        html = tam_str_cat(html, "<h1>");
        html = tam_html_cat(html, p->title);
        html = tam_str_cat(html, "</h1>\n<p>");
        html = tam_html_cat(html, p->summary);
        html = tam_str_cat(html, "</p>\n");
        if (p->outcome != NULL && p->outcome[0] != '\0') {
            html = tam_str_cat(html, "<p><strong>Outcome:</strong> ");
            html = tam_html_cat(html, p->outcome);
            html = tam_str_cat(html, "</p>\n");
        }
        if (p->prerequisites != NULL && p->prerequisites[0] != '\0') {
            html = tam_str_cat(html, "<p><strong>Prerequisites:</strong> ");
            html = tam_str_cat(html, p->prerequisites);
            html = tam_str_cat(html, "</p>\n");
        }
        if (p->time != NULL && p->time[0] != '\0') {
            html = tam_str_cat(html, "<p><strong>Time:</strong> ");
            html = tam_html_cat(html, p->time);
            html = tam_str_cat(html, "</p>\n");
        }

        if (p->num_steps == 0) {
            html = tam_str_cat(html, "<p>No steps are assigned to this path yet.</p>\n");
        } else {
            html = tam_str_cat(html, "<p><a href=\"");
            html = append_step_href(html, p->steps[0].path, p->id, level);
            html = tam_str_cat(html, "\">Start this path</a>");
            if (p->intro_path[0] != '\0') {
                html = tam_str_cat_printf(html, " | <a href=\"%s\">Path overview and practice</a>",
                                          p->intro_path);
            }
            html = tam_str_cat(html, "</p>\n<h2>Steps</h2>\n");
            html = tam_str_cat(html, steps_html ? steps_html : "");
        }
        tam_str_free(steps_html);
        html = tam_str_cat(html, "<p><a href=\"tam:paths\">Browse all learning paths</a></p>\n");
        tam_index_free(idx);
        return tam_page_render(html, width);
    }

    static const tam_crumb_t crumbs[] = { { "index.html", "Guide" }, { NULL, "Learning Paths" } };
    /* Line Lb follows the breadcrumb on every Guide view, giving the intro
     * a separator even though this generated page has no lens sections. */
    char *lb = tam_level_lines(0, level, 0, NULL);

    static const char *categories[] = {
        "start-here", "understand-computer", "keep-running", "connect",
        "stay-safe", "write-software", "improve-work"
    };
    static const char *titles[] = {
        "Start here", "Understand your computer", "Keep it running",
        "Connect", "Stay safe", "Write software", "Improve work",
        "Other paths"
    };
    enum { KNOWN_CATS = 7, TOTAL_CATS = 8 };

    tam_str_t jump_links = tam_str_new("");
    tam_str_t cat_html[TOTAL_CATS];
    for (size_t g = 0; g < TOTAL_CATS; g++) cat_html[g] = tam_str_new("");
    tam_str_t all_paths = tam_str_new("");

    if (idx->num_paths > 0) {
        for (size_t i = 0; i < idx->num_paths; i++) {
            const tam_path_def_t *p = &idx->paths[i];
            char *enc_id = url_encode(p->id);
            if (i > 0) jump_links = tam_str_cat(jump_links, " &middot; ");
            jump_links = tam_str_cat_printf(jump_links, "<a href=\"#path-%s\">",
                                            enc_id ? enc_id : p->id);
            jump_links = tam_html_cat(jump_links, p->title);
            jump_links = tam_str_cat(jump_links, "</a>");
            free(enc_id);
        }

        for (size_t g = 0; g < TOTAL_CATS; g++) {
            for (size_t i = 0; i < idx->num_paths; i++) {
                const tam_path_def_t *p = &idx->paths[i];
                int is_known = 0;
                if (p->category != NULL && p->category[0] != '\0') {
                    for (size_t k = 0; k < KNOWN_CATS; k++) {
                        if (strcmp(p->category, categories[k]) == 0) {
                            is_known = 1;
                            break;
                        }
                    }
                }
                int match = g < KNOWN_CATS
                    ? (p->category != NULL && strcmp(p->category, categories[g]) == 0)
                    : !is_known;
                if (!match) continue;
                cat_html[g] = append_path_card(cat_html[g], p);
            }
            if (cat_html[g] != NULL && cat_html[g][0] != '\0') {
                all_paths = tam_str_cat_printf(all_paths, "<h2 id=\"category-%s\">",
                                               g < KNOWN_CATS ? categories[g] : "other");
                all_paths = tam_html_cat(all_paths, titles[g]);
                all_paths = tam_str_cat(all_paths, "</h2>\n");
                all_paths = tam_str_cat(all_paths, cat_html[g]);
            }
        }
    }

    size_t num_paths = idx->num_paths;
    tam_index_free(idx);

    char *tmpl = tam_template_load(root, "paths");
    if (tmpl != NULL) {
        tam_str_t nav = tam_breadcrumbs_html(crumbs, 2);
        const char *lname, *llabel, *has_lvl;
        char lquery[32];
        fill_level_strings(level, &lname, &llabel, lquery, sizeof(lquery), &has_lvl);
        char count_buf[32];
        snprintf(count_buf, sizeof(count_buf), "%zu", num_paths);

        const tam_tmpl_var_t vars[] = {
            { "page_title",                "Learning Paths",                     TAM_TMPL_TEXT },
            { "breadcrumbs",               nav ? nav : "",                       TAM_TMPL_HTML },
            { "level_line",                lb ? lb : "",                         TAM_TMPL_HTML },
            { "level_name",                lname,                                TAM_TMPL_TEXT },
            { "level_label",               llabel,                               TAM_TMPL_TEXT },
            { "level_query",               lquery,                               TAM_TMPL_TEXT },
            { "has_level",                 has_lvl,                              TAM_TMPL_TEXT },
            { "path_count",                count_buf,                            TAM_TMPL_TEXT },
            { "has_paths",                 num_paths > 0 ? "1" : "",             TAM_TMPL_TEXT },
            { "path_jump_links",           jump_links ? jump_links : "",         TAM_TMPL_HTML },
            { "learning_paths",            all_paths ? all_paths : "",           TAM_TMPL_HTML },
            { "paths_start_here",          cat_html[0] ? cat_html[0] : "",       TAM_TMPL_HTML },
            { "paths_understand_computer", cat_html[1] ? cat_html[1] : "",       TAM_TMPL_HTML },
            { "paths_keep_running",        cat_html[2] ? cat_html[2] : "",       TAM_TMPL_HTML },
            { "paths_connect",             cat_html[3] ? cat_html[3] : "",       TAM_TMPL_HTML },
            { "paths_stay_safe",           cat_html[4] ? cat_html[4] : "",       TAM_TMPL_HTML },
            { "paths_write_software",      cat_html[5] ? cat_html[5] : "",       TAM_TMPL_HTML },
            { "paths_improve_work",        cat_html[6] ? cat_html[6] : "",       TAM_TMPL_HTML },
            { "paths_other",               cat_html[7] ? cat_html[7] : "",       TAM_TMPL_HTML },
        };
        tam_str_t html = tam_template_render(tmpl, vars, sizeof(vars) / sizeof(vars[0]));
        free(tmpl);
        tam_str_free(nav);
        free(lb);
        tam_str_free(jump_links);
        for (size_t g = 0; g < TOTAL_CATS; g++) tam_str_free(cat_html[g]);
        tam_str_free(all_paths);
        return render_full_html(html, width);
    }

    for (size_t g = 0; g < TOTAL_CATS; g++) tam_str_free(cat_html[g]);
    tam_str_t html = tam_page_begin("Learning Paths", NULL, crumbs, 2);
    if (lb != NULL) { html = tam_str_cat(html, lb); free(lb); }
    html = tam_str_cat_printf(html, "<p>%s</p>\n", PATHS_INTRO);
    if (num_paths == 0) {
        html = tam_str_cat(html, "<p>No learning paths are indexed.</p>\n");
    } else {
        html = tam_str_cat(html, "<p><strong>Jump to a path:</strong> ");
        html = tam_str_cat(html, jump_links ? jump_links : "");
        html = tam_str_cat(html, "</p>\n");
        html = tam_str_cat(html, all_paths ? all_paths : "");
    }
    tam_str_free(jump_links);
    tam_str_free(all_paths);
    return tam_page_render(html, width);
}
