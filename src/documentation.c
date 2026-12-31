#include "documentation.h"
#include "html_scan.h"
#include "archwiki.h"
#include <tam.h>
#include <stdlib.h>
#include <string.h>

bool tam_documentation_available(const char *source)
{
    if (!strcmp(source, "info") || !strcmp(source, "tldr"))
        return tam_doc_avail(source);
    if (!strcmp(source, "archwiki")) {
        char *root = tam_find_archwiki_root();
        bool found = tam_doc_readable_entry(root, ".html");
        free(root);
        return found;
    }
    return false;
}

char *tam_documentation_markup(const char *html, size_t length)
{
    /* One snapshot per page; no filesystem operations for ordinary markup. */
    if (!strstr(html, "data-doc-")) return strndup(html, length);
    const char *ids[] = {"info", "tldr", "archwiki"};
    bool available[3];
    for (size_t i = 0; i < 3; i++) available[i] = tam_documentation_available(ids[i]);
    tam_str_t out = tam_str_new("");
    bool unlinked = false;
    unsigned hidden_span = 0;
    for (size_t i = 0; i < length;) {
        tam_tag_t tag;
        if (html[i] != '<' || !tam_tag_read(html, length, i, &tag)) {
            if (!hidden_span) out = tam_str_cat_len(out, html + i, 1);
            i++;
            continue;
        }
        bool emit = !hidden_span;
        if (hidden_span) {
            if (tam_tag_is(&tag, "span", 0)) hidden_span++;
            if (tam_tag_is(&tag, "span", 1)) hidden_span--;
        } else {
            char source[32];
            const char *attribute = tam_tag_is(&tag, "a", 0) ? "data-doc-source" :
                                    tam_tag_is(&tag, "span", 0) ? "data-doc-missing" : NULL;
            if (attribute && tam_tag_attr(html, &tag, attribute, source, sizeof source)) {
                bool present = false;
                for (size_t j = 0; j < 3; j++) if (!strcmp(source, ids[j])) present = available[j];
                if (tam_tag_is(&tag, "a", 0) && !present) { unlinked = true; emit = false; }
                if (tam_tag_is(&tag, "span", 0) && present) { hidden_span = 1; emit = false; }
            } else if (tam_tag_is(&tag, "a", 1) && unlinked) { unlinked = false; emit = false; }
        }
        if (emit) out = tam_str_cat_len(out, html + i, tag.end - i);
        i = tag.end;
    }
    char *result = out ? strdup(out) : NULL;
    tam_str_free(out);
    return result;
}
