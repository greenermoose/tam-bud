/* Unit tests for src/template.c */

#include <tam.h>
#include "../src/template.h"
#include "../src/render.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* Stub for html.o's tam_page_render (not exercised by template unit tests). */
tam_document_t *tam_doc_render_html(const char *html, size_t len, int width)
{
    (void)html; (void)len; (void)width;
    return NULL;
}

static void assert_render(const char *tmpl,
                          const tam_tmpl_var_t *vars, size_t nvars,
                          const char *expected)
{
    tam_str_t got = tam_template_render(tmpl, vars, nvars);
    assert(got != NULL);
    if (strcmp(got, expected) != 0) {
        fprintf(stderr, "FAIL render:\n  got:      [%s]\n  expected: [%s]\n",
                got, expected);
        tam_str_free(got);
        exit(1);
    }
    tam_str_free(got);
}

static void test_interpolation_and_escaping(void)
{
    const tam_tmpl_var_t vars[] = {
        { "title", "A <B> & \"C\" 'D'", TAM_TMPL_TEXT },
        { "body",  "<p>Raw <strong>HTML</strong></p>", TAM_TMPL_HTML },
        { "empty", "", TAM_TMPL_TEXT },
    };
    assert_render("<h1>{{ title }}</h1>{{body}}{{  empty  }}",
                  vars, 3,
                  "<h1>A &lt;B&gt; &amp; &quot;C&quot; &#39;D&#39;</h1><p>Raw <strong>HTML</strong></p>");
}

static void test_unknown_and_unclosed(void)
{
    const tam_tmpl_var_t vars[] = {
        { "known", "ok", TAM_TMPL_TEXT },
    };
    assert_render("a {{ known }} b {{ typo }} c {{ unclosed",
                  vars, 1,
                  "a ok b {{ typo }} c {{ unclosed");
}

static void test_comments(void)
{
    const tam_tmpl_var_t vars[] = {
        { "x", "1", TAM_TMPL_TEXT },
    };
    assert_render("{{! header comment }}before{{! mid }}{{ x }}after",
                  vars, 1,
                  "before1after");
}

static void test_conditionals_and_nesting(void)
{
    const tam_tmpl_var_t vars[] = {
        { "a", "yes", TAM_TMPL_TEXT },
        { "b", "",    TAM_TMPL_TEXT },
        { "c", "ok",  TAM_TMPL_TEXT },
    };
    assert_render("{{#if a}}A{{else}}noA{{/if}}", vars, 3, "A");
    assert_render("{{#if b}}B{{else}}noB{{/if}}", vars, 3, "noB");
    assert_render("{{#if missing}}M{{else}}noM{{/if}}", vars, 3, "noM");
    assert_render(
        "{{#if a}}[{{#if b}}B{{else}}!B:{{#if c}}{{ c }}{{/if}}{{/if}}]{{/if}}",
        vars, 3, "[!B:ok]");
    assert_render(
        "{{#if b}}outer{{#if a}}inner{{ typo }}{{/if}}end{{/if}}done",
        vars, 3, "done");
}

static void assert_render_ctx(const char *tmpl,
                              const tam_tmpl_item_t *root,
                              const char *expected)
{
    tam_str_t got = tam_template_render_context(tmpl, root);
    assert(got != NULL);
    if (strcmp(got, expected) != 0) {
        fprintf(stderr, "FAIL render_ctx:\n  tmpl:     [%s]\n  got:      [%s]\n  expected: [%s]\n",
                tmpl, got, expected);
        tam_str_free(got);
        exit(1);
    }
    tam_str_free(got);
}

static void test_each_flat_and_pseudo(void)
{
    const tam_tmpl_var_t path_vars_a[] = {
        { "title", "First steps", TAM_TMPL_TEXT },
        { "count_note", "", TAM_TMPL_TEXT },
    };
    const tam_tmpl_var_t path_vars_b[] = {
        { "title", "Rescue", TAM_TMPL_TEXT },
    };
    const tam_tmpl_item_t items[] = {
        { path_vars_a, 2, NULL, 0 },
        { path_vars_b, 1, NULL, 0 },
    };
    const tam_tmpl_list_t lists[] = {
        { "paths", items, 2 },
    };
    const tam_tmpl_var_t root_vars[] = {
        { "marker", "!", TAM_TMPL_TEXT },
    };
    const tam_tmpl_item_t root = { root_vars, 1, lists, 1 };

    /* Flat loop; scope fallback to a root field inside the loop. */
    assert_render_ctx("{{#each paths}}[{{ title }}{{ marker }}]{{/each}}",
                      &root, "[First steps!][Rescue!]");
    /* Separator idiom via @first. */
    assert_render_ctx("{{#each paths}}{{#if @first}}{{else}} + {{/if}}{{ title }}{{/each}}",
                      &root, "First steps + Rescue");
    /* @index is 1-based; @count is the list length; @last in #if. */
    assert_render_ctx("{{#each paths}}{{ @index }}/{{ @count }}:{{ title }}{{#if @last}}.{{else}};{{/if}}{{/each}}",
                      &root, "1/2:First steps;2/2:Rescue.");
    /* Unknown variable inside a loop stays literal. */
    assert_render_ctx("{{#each paths}}{{ typo }}{{/each}}",
                      &root, "{{ typo }}{{ typo }}");
    /* #if inside #each on present vs absent field. */
    assert_render_ctx("{{#each paths}}{{ title }}{{#if count_note}}*{{else}}-{{/if}}{{/each}}",
                      &root, "First steps-Rescue-");
}

static void test_each_nested_shadowing_and_else(void)
{
    const tam_tmpl_var_t p1[] = {
        { "title", "Cat A path", TAM_TMPL_TEXT },
        { "outcome", "", TAM_TMPL_TEXT },
    };
    const tam_tmpl_var_t p2[] = {
        { "title", "Cat B path", TAM_TMPL_TEXT },
        { "outcome", "Can rescue.", TAM_TMPL_TEXT },
    };
    const tam_tmpl_item_t cat_a_items[] = { { p1, 2, NULL, 0 } };
    const tam_tmpl_item_t cat_b_items[] = { { p2, 2, NULL, 0 } };
    const tam_tmpl_list_t cat_a_lists[] = { { "paths", cat_a_items, 1 } };
    const tam_tmpl_list_t cat_b_lists[] = { { "paths", cat_b_items, 1 } };
    const tam_tmpl_var_t cat_a_vars[] = {
        { "category_title", "Start here", TAM_TMPL_TEXT },
        { "title", "Outer title", TAM_TMPL_TEXT },
    };
    const tam_tmpl_var_t cat_b_vars[] = {
        { "category_title", "Stay safe", TAM_TMPL_TEXT },
        { "title", "Outer title", TAM_TMPL_TEXT },
    };
    const tam_tmpl_item_t cats[] = {
        { cat_a_vars, 2, cat_a_lists, 1 },
        { cat_b_vars, 2, cat_b_lists, 1 },
    };
    const tam_tmpl_list_t root_lists[] = { { "categories", cats, 2 } };
    const tam_tmpl_item_t root = { NULL, 0, root_lists, 1 };

    /* Nested loops: prefixed parent field stays visible in the inner
       loop, while the inner item field shadows the outer one. */
    assert_render_ctx("{{#each categories}}<{{ category_title }}:{{#each paths}} {{ title }}{{/each}}>{{/each}}",
                      &root, "<Start here: Cat A path><Stay safe: Cat B path>");
    /* #if tests the inner item's field, not the outer field. */
    assert_render_ctx("{{#each categories}}{{#each paths}}{{#if outcome}}({{ outcome }}){{else}}(no outcome){{/if}}{{/each}}{{/each}}",
                      &root, "(no outcome)(Can rescue.)");
}

static void test_each_empty_missing_escaping(void)
{
    const tam_tmpl_item_t no_items[] = { { NULL, 0, NULL, 0 } };
    const tam_tmpl_list_t lists[] = { { "empty_list", no_items, 0 } };
    const tam_tmpl_var_t root_vars[] = {
        { "raw_html", "<b>bold</b>", TAM_TMPL_HTML },
    };
    const tam_tmpl_var_t item_vars[] = {
        { "title", "A <B>", TAM_TMPL_TEXT },
        { "body", "<p>Raw</p>", TAM_TMPL_HTML },
    };
    const tam_tmpl_item_t items[] = { { item_vars, 2, NULL, 0 } };
    const tam_tmpl_list_t lists2[] = {
        { "empty_list", no_items, 0 },
        { "things", items, 1 },
    };
    const tam_tmpl_item_t root_empty = { root_vars, 1, lists, 1 };
    const tam_tmpl_item_t root_things = { root_vars, 1, lists2, 2 };

    /* Empty list: else branch renders; without else, nothing. */
    assert_render_ctx("{{#each empty_list}}X{{else}}none{{/each}}", &root_empty, "none");
    assert_render_ctx("a{{#each empty_list}}X{{/each}}b", &root_empty, "ab");
    /* Missing list: same rule, never a crash. */
    assert_render_ctx("{{#each nope}}X{{else}}missing{{/each}}", &root_empty, "missing");
    assert_render_ctx("a{{#each nope}}X{{/each}}b", &root_empty, "ab");
    /* Escaping is per-field inside loops, as outside. */
    assert_render_ctx("{{#each things}}{{ title }}|{{ body }}{{/each}}",
                      &root_things, "A &lt;B&gt;|<p>Raw</p>");
    /* Root HTML field still verbatim inside a loop. */
    assert_render_ctx("{{#each things}}{{ raw_html }}{{/each}}", &root_things, "<b>bold</b>");
}

static void test_each_malformed_no_crash(void)
{
    const tam_tmpl_var_t item_vars[] = {
        { "title", "One", TAM_TMPL_TEXT },
    };
    const tam_tmpl_item_t items[] = { { item_vars, 1, NULL, 0 } };
    const tam_tmpl_list_t lists[] = { { "things", items, 1 } };
    const tam_tmpl_item_t root = { NULL, 0, lists, 1 };

    /* Unclosed #each: body renders to end of template. */
    assert_render_ctx("{{#each things}}<{{ title }}", &root, "<One");
    /* Stray close and stray else are consumed, not emitted. */
    assert_render_ctx("a{{/each}}b{{else}}c{{/if}}d", &root, "abcd");
    /* Nesting past the depth limit terminates with bounded output. */
    char deep[4096];
    size_t off = 0;
    for (int i = 0; i < 64; i++)
        off += (size_t)snprintf(deep + off, sizeof(deep) - off, "{{#if x}}");
    off += (size_t)snprintf(deep + off, sizeof(deep) - off, "deep");
    for (int i = 0; i < 64; i++)
        off += (size_t)snprintf(deep + off, sizeof(deep) - off, "{{/if}}");
    const tam_tmpl_var_t x_vars[] = { { "x", "1", TAM_TMPL_TEXT } };
    const tam_tmpl_item_t x_root = { x_vars, 1, NULL, 0 };
    tam_str_t got = tam_template_render_context(deep, &x_root);
    assert(got != NULL);
    assert(strlen(got) < 64);
    tam_str_free(got);
}

static void write_text(const char *path, const char *text)
{
    FILE *f = fopen(path, "wb");
    assert(f != NULL);
    assert(fwrite(text, 1, strlen(text), f) == strlen(text));
    assert(fclose(f) == 0);
}

static void test_template_load_precedence_and_safety(void)
{
    char tmpl_dir[] = "/tmp/tam-test-tmpl-XXXXXX";
    assert(mkdtemp(tmpl_dir) != NULL);

    char root_dir[128], root_tmpls[160], env_dir[128], sib_tmpls[128];
    char p_env[192], p_root[192], p_sib[192];

    snprintf(root_dir, sizeof(root_dir), "%s/knowledge", tmpl_dir);
    snprintf(root_tmpls, sizeof(root_tmpls), "%s/knowledge/templates", tmpl_dir);
    snprintf(sib_tmpls, sizeof(sib_tmpls), "%s/templates", tmpl_dir);
    snprintf(env_dir, sizeof(env_dir), "%s/env-tmpls", tmpl_dir);

    assert(mkdir(root_dir, 0700) == 0);
    assert(mkdir(sib_tmpls, 0700) == 0);
    assert(mkdir(env_dir, 0700) == 0);

    snprintf(p_sib, sizeof(p_sib), "%s/templates/sample.html", tmpl_dir);
    write_text(p_sib, "FROM_SIBLING");

    unsetenv("TAM_TEMPLATES_DIR");

    /* 1. Sibling ../templates fallback */
    char *s = tam_template_load(root_dir, "sample");
    assert(s != NULL && strcmp(s, "FROM_SIBLING") == 0);
    free(s);

    /* 2. <root>/templates takes precedence over sibling */
    assert(mkdir(root_tmpls, 0700) == 0);
    snprintf(p_root, sizeof(p_root), "%s/knowledge/templates/sample.html", tmpl_dir);
    write_text(p_root, "FROM_ROOT");
    s = tam_template_load(root_dir, "sample");
    assert(s != NULL && strcmp(s, "FROM_ROOT") == 0);
    free(s);

    /* 3. TAM_TEMPLATES_DIR takes precedence over both */
    snprintf(p_env, sizeof(p_env), "%s/env-tmpls/sample.html", tmpl_dir);
    write_text(p_env, "FROM_ENV");
    setenv("TAM_TEMPLATES_DIR", env_dir, 1);
    s = tam_template_load(root_dir, "sample");
    assert(s != NULL && strcmp(s, "FROM_ENV") == 0);
    free(s);

    /* 4. Missing template returns NULL */
    assert(tam_template_load(root_dir, "does-not-exist") == NULL);

    /* 5. Path traversal rejected */
    assert(tam_template_load(root_dir, "../sample") == NULL);
    assert(tam_template_load(root_dir, "a/b") == NULL);
    assert(tam_template_load(root_dir, "") == NULL);
    assert(tam_template_load(root_dir, NULL) == NULL);

    unsetenv("TAM_TEMPLATES_DIR");

    unlink(p_env);
    unlink(p_root);
    unlink(p_sib);
    rmdir(env_dir);
    rmdir(root_tmpls);
    rmdir(sib_tmpls);
    rmdir(root_dir);
    rmdir(tmpl_dir);
}

int main(void)
{
    test_interpolation_and_escaping();
    test_unknown_and_unclosed();
    test_comments();
    test_conditionals_and_nesting();
    test_each_flat_and_pseudo();
    test_each_nested_shadowing_and_else();
    test_each_empty_missing_escaping();
    test_each_malformed_no_crash();
    test_template_load_precedence_and_safety();
    printf("test_template: all tests passed.\n");
    return 0;
}
