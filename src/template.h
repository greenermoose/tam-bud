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
 *   {{#each name}}...{{/each}}
 *                           Render the body once per item of the named
 *                           list. {{else}} renders when the list is
 *                           missing or empty.
 *   {{#each name}}...{{else}}...{{/each}}
 *   {{! comment }}          Template comment (stripped from output).
 *
 * Inside an #each body, name lookup walks the scope stack innermost
 * item first, then enclosing items, then the root, so enclosing and
 * root fields stay visible in nested loops and an item field shadows
 * an outer field of the same name. Parent fields therefore use
 * prefixed names (category_title, not title). Loop pseudo-variables:
 *   {{ @index }}  1-based position   {{ @count }}  list length
 *   {{#if @first}} / {{#if @last}}   first / last item
 * There are no expressions, comparisons, filters, sorting, or
 * partials; selection and grouping stay in the C caller, which
 * exposes named lists. Malformed or unclosed blocks never crash;
 * block nesting (#if and #each together) is bounded.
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

/* Structured context for loops. All strings are borrowed: they must
 * outlive the render call. A list item carries its own fields and any
 * lists nested in it; the root item is the outermost scope. */
typedef struct tam_tmpl_list tam_tmpl_list_t;

typedef struct {
    const tam_tmpl_var_t  *vars;   /* fields of this item   */
    size_t                 nvars;
    const tam_tmpl_list_t *lists;  /* lists nested in it    */
    size_t                 nlists;
} tam_tmpl_item_t;

struct tam_tmpl_list {
    const char            *name;
    const tam_tmpl_item_t *items;
    size_t                 nitems;
};

/* Render `tmpl` against the root item. Same return contract as
 * tam_template_render; a NULL root renders an empty context. */
tam_str_t tam_template_render_context(const char *tmpl,
                                      const tam_tmpl_item_t *root);

#endif /* TAM_TEMPLATE_H */
