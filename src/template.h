#ifndef TAM_TEMPLATE_H
#define TAM_TEMPLATE_H

#include <tam.h>
#include <stddef.h>

/* Lightweight HTML template engine for generated tam views.
 *
 * Supported syntax:
 *   {{ name }}              Interpolate a variable (HTML-escaped for TEXT,
 *                           verbatim for HTML). Unknown names are kept
 *                           literally so typos stand out in preview.
 *   {{#if name}}...{{/if}}  Conditional block (truthy when bound and non-empty).
 *   {{#if name}}...{{else}}...{{/if}}
 *   {{! comment }}          Template comment (stripped from output).
 */

typedef enum {
    TAM_TMPL_TEXT = 0,
    TAM_TMPL_HTML = 1
} tam_tmpl_kind_t;

typedef struct {
    const char      *name;
    const char      *value;
    tam_tmpl_kind_t  kind;
} tam_tmpl_var_t;

/* Load `<name>.html` from the first existing location:
 *   1. $TAM_TEMPLATES_DIR/<name>.html
 *   2. <root>/templates/<name>.html
 *   3. <root>/../templates/<name>.html
 * Rejects path traversal in `name`. Returns a newly allocated NUL-terminated
 * string, or NULL when no template file is found. */
char *tam_template_load(const char *root, const char *name);

/* Render `tmpl` with `vars[0..nvars)`. Returns a newly allocated tam_str_t,
 * or NULL on allocation failure. */
tam_str_t tam_template_render(const char *tmpl,
                              const tam_tmpl_var_t *vars, size_t nvars);

#endif /* TAM_TEMPLATE_H */
