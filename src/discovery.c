#include <tam.h>

#include "address.h"
#include "discovery.h"
#include "html.h"
#include "index.h"
#include "template.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

tam_document_t *tam_guide_search_document(const char *root,
                                          const char *query,
                                          int width)
{
    static const tam_crumb_t crumbs[] = { { "index.html", "Guide" }, { NULL, "Search" } };
    tam_index_t *idx = root ? tam_index_load(root) : NULL;
    int has_query = (query != NULL && query[0] != '\0');
    int has_corpus = (root != NULL);
    int has_index = (idx != NULL);

    size_t result_count = 0;
    int has_results = 0;
    tam_str_t results_html = tam_str_new("");
    if (has_query && has_corpus && has_index) {
        tam_search_result_t *results = calloc(idx->count ? idx->count : 1, sizeof(*results));
        size_t found = results ? tam_index_search(idx, query, results, idx->count) : 0;
        if (found > 0 && results[0].score > 0) {
            has_results = 1;
            result_count = found;
            const char *purposes[6];
            size_t num_purposes = 0;
            for (size_t first = 0; first < found; first++) {
                const char *purpose = tam_index_purpose(results[first].entry);
                size_t g = 0;
                while (g < num_purposes && strcmp(purposes[g], purpose) != 0) g++;
                if (g < num_purposes) continue;
                if (num_purposes == sizeof(purposes) / sizeof(purposes[0])) break;
                purposes[num_purposes++] = purpose;

                size_t shown = 0;
                for (size_t i = first; i < found; i++) {
                    const tam_index_entry_t *e = results[i].entry;
                    if (strcmp(tam_index_purpose(e), purpose) != 0) continue;
                    if (shown == 0) {
                        results_html = tam_str_cat_printf(results_html, "<h2>%s</h2><dl>", purpose);
                    }
                    if (shown == 5) {
                        results_html = tam_str_cat(results_html, "</dl><details><summary>More matches</summary><dl>");
                    }
                    results_html = tam_str_cat_printf(results_html, "<dt><a href=\"%s\">", e->path);
                    results_html = tam_html_cat(results_html, e->title);
                    results_html = tam_str_cat(results_html, "</a></dt><dd>");
                    results_html = tam_html_cat(results_html, e->summary);
                    results_html = tam_str_cat(results_html, "</dd>");
                    shown++;
                }
                if (shown) results_html = tam_str_cat(results_html, "</dl>");
                if (shown > 5) results_html = tam_str_cat(results_html, "</details>");
            }
        }
        free(results);
    }

    char *glossary_href = NULL;
    if (idx != NULL) {
        bool ambiguous;
        const tam_index_entry_t *glossary = tam_index_lookup_exact(idx, "glossary", &ambiguous);
        if (glossary != NULL && glossary->path != NULL) {
            glossary_href = strdup(glossary->path);
        }
        tam_index_free(idx);
    }

    char *tmpl = tam_template_load(root, "search");
    if (tmpl != NULL) {
        tam_str_t nav = tam_breadcrumbs_html(crumbs, 2);
        char count_buf[32];
        snprintf(count_buf, sizeof(count_buf), "%zu", result_count);

        const tam_tmpl_var_t vars[] = {
            { "page_title",    "Guide Search",                          TAM_TMPL_TEXT },
            { "breadcrumbs",   nav ? nav : "",                          TAM_TMPL_HTML },
            { "level_line",    "",                                      TAM_TMPL_HTML },
            { "level_name",    "",                                      TAM_TMPL_TEXT },
            { "level_label",   "All",                                   TAM_TMPL_TEXT },
            { "level_query",   "",                                      TAM_TMPL_TEXT },
            { "has_level",     "",                                      TAM_TMPL_TEXT },
            { "query",         has_query ? query : "",                  TAM_TMPL_TEXT },
            { "has_query",     has_query ? "1" : "",                    TAM_TMPL_TEXT },
            { "has_corpus",    has_corpus ? "1" : "",                   TAM_TMPL_TEXT },
            { "has_index",     has_index ? "1" : "",                    TAM_TMPL_TEXT },
            { "result_count",  count_buf,                               TAM_TMPL_TEXT },
            { "has_results",   has_results ? "1" : "",                  TAM_TMPL_TEXT },
            { "results",       results_html ? results_html : "",        TAM_TMPL_HTML },
            { "glossary_href", glossary_href ? glossary_href : "",      TAM_TMPL_TEXT },
        };
        tam_str_t html = tam_template_render(tmpl, vars, sizeof(vars) / sizeof(vars[0]));
        free(tmpl);
        tam_str_free(nav);
        tam_str_free(results_html);
        free(glossary_href);
        if (html == NULL) return NULL;
        tam_document_t *doc = tam_doc_render_html(html, tam_str_len(html), width);
        tam_str_free(html);
        return doc;
    }

    tam_str_t html = tam_page_begin("Guide Search", NULL, crumbs, 2);
    html = tam_str_cat(html, "<h1>Guide Search</h1>\n");
    if (!has_query) {
        html = tam_str_cat(html,
            "<p>Search the installed Tamlinux Guide. This searches guide topics and pages; "
            "manual lookup is available from <a href=\"tam:man\">Man pages</a>.</p>\n"
            "<p><a href=\"tam:prompt:guide-search\">Search for a word, subject, or task</a></p>\n");
    } else if (!has_corpus) {
        html = tam_str_cat(html, "<p>The offline Guide is not installed, so Guide Search is unavailable.</p>\n");
    } else if (!has_index) {
        html = tam_str_cat(html, "<p>The Guide index could not be loaded.</p>\n");
    } else {
        html = tam_str_cat(html, "<p>Results for <strong>");
        html = tam_html_cat(html, query);
        html = tam_str_cat(html, "</strong>:</p>\n");
        if (!has_results) {
            html = tam_str_cat(html, "<p>No Guide pages matched this search.</p>\n");
        } else {
            html = tam_str_cat(html, results_html ? results_html : "");
        }
        html = tam_str_cat(html,
            "<p><a href=\"tam:prompt:guide-search\">Search again</a> · "
            "<a href=\"tam:man\">Find a manual page</a></p>\n");
    }
    tam_str_free(results_html);
    if (glossary_href != NULL) {
        html = tam_str_cat_printf(html, "<p><a href=\"%s\">Glossary A–Z</a></p>", glossary_href);
        free(glossary_href);
    }
    html = tam_str_cat(html, "<p><a href=\"tam:hubs\">Browse hubs</a> · <a href=\"tam:catalog\">All pages A–Z</a></p>");
    return tam_page_render(html, width);
}

tam_document_t *tam_guide_search_uri_document(const char *root,
                                              const char *uri,
                                              int width)
{
    char query[4096];
    if (tam_addr_param(uri, "query", query, sizeof(query)))
        return tam_guide_search_document(root, query, width);
    return tam_guide_search_document(root, NULL, width);
}
