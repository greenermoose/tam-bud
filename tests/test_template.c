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
    test_template_load_precedence_and_safety();
    printf("test_template: all tests passed.\n");
    return 0;
}
