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

static const tam_tmpl_var_t *find_var(const tam_tmpl_var_t *vars, size_t nvars,
                                      const char *name, size_t len)
{
    if (vars == NULL) return NULL;
    for (size_t i = 0; i < nvars; i++) {
        if (vars[i].name != NULL &&
            strlen(vars[i].name) == len &&
            memcmp(vars[i].name, name, len) == 0) {
            return &vars[i];
        }
    }
    return NULL;
}

static void trim_span(const char **start, const char **end)
{
    while (*start < *end && isspace((unsigned char)**start)) (*start)++;
    while (*end > *start && isspace((unsigned char)(*end)[-1])) (*end)--;
}

typedef struct {
    int parent_active;
    int cond_truthy;
    int in_else;
    int branch_active;
} tmpl_cond_t;

tam_str_t tam_template_render(const char *tmpl,
                              const tam_tmpl_var_t *vars, size_t nvars)
{
    if (tmpl == NULL) return NULL;
    tam_str_t out = tam_str_new("");
    if (out == NULL) return NULL;

    tmpl_cond_t stack[TAM_TMPL_MAX_DEPTH];
    size_t depth = 0;
    const char *p = tmpl;

    while (*p != '\0' && out != NULL) {
        int active = depth == 0 ? 1 : stack[depth - 1].branch_active;
        const char *open = strstr(p, "{{");
        if (open == NULL) {
            if (active) out = tam_str_cat(out, p);
            break;
        }
        if (open > p && active) {
            out = tam_str_cat_len(out, p, (size_t)(open - p));
            if (out == NULL) break;
        }
        const char *close = strstr(open + 2, "}}");
        if (close == NULL) {
            if (active) out = tam_str_cat(out, open);
            break;
        }

        const char *ts = open + 2;
        const char *te = close;
        trim_span(&ts, &te);
        size_t tlen = (size_t)(te - ts);

        if (tlen > 0 && ts[0] == '!') {
            /* Comment: stripped from output. */
        } else if (tlen >= 4 && memcmp(ts, "#if", 3) == 0 &&
                   isspace((unsigned char)ts[3])) {
            const char *ns = ts + 4;
            const char *ne = te;
            trim_span(&ns, &ne);
            const tam_tmpl_var_t *v = find_var(vars, nvars, ns, (size_t)(ne - ns));
            int truthy = (v != NULL && v->value != NULL && v->value[0] != '\0');
            if (depth < TAM_TMPL_MAX_DEPTH) {
                stack[depth].parent_active = active;
                stack[depth].cond_truthy = truthy;
                stack[depth].in_else = 0;
                stack[depth].branch_active = active && truthy;
                depth++;
            }
        } else if (tlen == 4 && memcmp(ts, "else", 4) == 0) {
            if (depth > 0 && !stack[depth - 1].in_else) {
                stack[depth - 1].in_else = 1;
                stack[depth - 1].branch_active =
                    stack[depth - 1].parent_active && !stack[depth - 1].cond_truthy;
            }
        } else if (tlen == 3 && memcmp(ts, "/if", 3) == 0) {
            if (depth > 0) depth--;
        } else if (active) {
            const tam_tmpl_var_t *v = find_var(vars, nvars, ts, tlen);
            if (v != NULL) {
                if (v->value != NULL && v->value[0] != '\0') {
                    if (v->kind == TAM_TMPL_HTML) {
                        out = tam_str_cat(out, v->value);
                    } else {
                        out = tam_html_cat(out, v->value);
                    }
                }
            } else {
                /* Unknown placeholder: keep verbatim so typos show in preview. */
                out = tam_str_cat_len(out, open, (size_t)((close + 2) - open));
            }
        }

        p = close + 2;
    }

    return out;
}
