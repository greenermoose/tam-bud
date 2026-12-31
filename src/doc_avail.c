#define _POSIX_C_SOURCE 200809L
#include "doc_avail.h"
#include "version.h"

#include <tam.h>

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef TAM_DOCDIR
#define TAM_DOCDIR "/usr/share/doc"
#endif
#ifndef TAM_INFODIR
#define TAM_INFODIR "/usr/share/info"
#endif
#ifndef TAM_DATADIR
#define TAM_DATADIR "/usr/share/doc/tamlinux/knowledge"
#endif

static char *user_archwiki_tam_dir(void)
{
    const char *xdg = getenv("XDG_DATA_HOME");
    const char *home = getenv("HOME");
    if (xdg && xdg[0]) {
        return tam_path_join(xdg, "doc/arch-wiki/tam");
    }
    if (home && home[0]) {
        return tam_path_join(home, ".local/share/doc/arch-wiki/tam");
    }
    return NULL;
}

char *tam_documentation_root(const char *source)
{
    const char *base = getenv("TAM_DOC_DIR");
    const char *dir = base && base[0] ? base : TAM_DOCDIR;
    if (!strcmp(source, "info") && (!base || !base[0]))
        return strdup(TAM_INFODIR);
    if (!strcmp(source, "archwiki")) {
        struct stat st;
        if (!base || !base[0]) {
            char *user_tam = user_archwiki_tam_dir();
            if (user_tam && stat(user_tam, &st) == 0 && S_ISDIR(st.st_mode)) {
                return user_tam;
            }
            free(user_tam);
        }
        char *tam_dir = tam_path_join(dir, "arch-wiki/tam");
        if (tam_dir && stat(tam_dir, &st) == 0 && S_ISDIR(st.st_mode)) {
            return tam_dir;
        }
        char *html_dir = tam_path_join(dir, "arch-wiki/html/en");
        if (html_dir && stat(html_dir, &st) == 0 && S_ISDIR(st.st_mode)) {
            free(tam_dir);
            return html_dir;
        }
        free(html_dir);
        return tam_dir;
    }
    const char *leaf = !strcmp(source, "info") ? "info" :
                       !strcmp(source, "tldr") ? "tldr" : NULL;
    if (!leaf) return NULL;
    return tam_path_join(dir, leaf);
}

bool tam_doc_readable_entry(const char *directory, const char *suffix)
{
    DIR *dir = directory ? opendir(directory) : NULL;
    if (!dir) return false;
    struct dirent *entry;
    bool found = false;
    while ((entry = readdir(dir))) {
        size_t n = strlen(entry->d_name), s = strlen(suffix);
        if (n <= s || strcmp(entry->d_name + n - s, suffix)) continue;
        struct stat st;
        if (!fstatat(dirfd(dir), entry->d_name, &st, 0) && S_ISREG(st.st_mode) && st.st_size > 0 &&
            !faccessat(dirfd(dir), entry->d_name, R_OK, 0)) { found = true; break; }
    }
    closedir(dir);
    return found;
}

static bool info_here(const char *path)
{
    const char *extensions[] = {".info", ".info.gz", ".info.bz2", ".info.xz", ".info.zst"};
    for (size_t i = 0; i < sizeof extensions / sizeof *extensions; i++)
        if (tam_doc_readable_entry(path, extensions[i])) return true;
    return false;
}

static int tldr_dir_ok(const char *dir)
{
    if (dir == NULL || dir[0] == '\0') return 0;
    char path[1024];
    snprintf(path, sizeof(path), "%s/index.tsv", dir);
    if (tam_fs_file_exists(path)) return 1;
    snprintf(path, sizeof(path), "%s/pages/common/tar.md", dir);
    if (tam_fs_file_exists(path)) return 1;
    return 0;
}

char *tam_find_tldr_root(const char *knowledge_root)
{
    const char *env = getenv("TAM_TLDR_DIR");
    if (env != NULL && env[0] != '\0') {
        return tldr_dir_ok(env) ? strdup(env) : NULL;
    }

    char *host = tam_documentation_root("tldr");
    if (tldr_dir_ok(host)) return host;
    free(host);

    if (knowledge_root != NULL && knowledge_root[0] != '\0') {
        char cand[1024];
        snprintf(cand, sizeof(cand), "%s/tldr", knowledge_root);
        if (tldr_dir_ok(cand)) return strdup(cand);
    }

    const char *kenv = getenv("TAM_KNOWLEDGE_DIR");
    if (kenv != NULL && kenv[0] != '\0') {
        char cand[1024];
        snprintf(cand, sizeof(cand), "%s/tldr", kenv);
        if (tldr_dir_ok(cand)) return strdup(cand);
    }

    const char *compiled = getenv("TAM_DATADIR");
    if (compiled == NULL || compiled[0] == '\0') {
        compiled = TAM_DATADIR;
    }
    if (compiled != NULL && compiled[0] != '\0') {
        char cand[1024];
        snprintf(cand, sizeof(cand), "%s/tldr", compiled);
        if (tldr_dir_ok(cand)) return strdup(cand);
    }

    char *owned_kroot = tam_find_knowledge_root();
    if (owned_kroot != NULL) {
        char cand[1024];
        snprintf(cand, sizeof(cand), "%s/tldr", owned_kroot);
        free(owned_kroot);
        if (tldr_dir_ok(cand)) return strdup(cand);
    }

    const char *doc_env = getenv("TAM_DOC_DIR");
    if ((doc_env == NULL || doc_env[0] == '\0') &&
        tldr_dir_ok("/usr/share/doc/tamlinux/tldr")) {
        return strdup("/usr/share/doc/tamlinux/tldr");
    }

    if (tldr_dir_ok("knowledge/tldr")) {
        return strdup("knowledge/tldr");
    }
    return NULL;
}

bool tam_doc_avail(const char *source)
{
    char *root = NULL;
    bool found = false;
    if (!strcmp(source, "info")) {
        const char *paths = getenv("INFOPATH");
        char *copy = paths ? strdup(paths) : NULL;
        for (char *save = NULL, *p = copy ? strtok_r(copy, ":", &save) : NULL; p; p = strtok_r(NULL, ":", &save))
            if (info_here(p)) { found = true; break; }
        free(copy);
        root = tam_documentation_root(source);
        found = found || info_here(root);
        if (!found) {
            const char *xdg = getenv("XDG_DATA_HOME"), *home = getenv("HOME");
            char *local = xdg && *xdg ? tam_path_join(xdg, "info") :
                          home && *home ? tam_path_join(home, ".local/share/info") : NULL;
            found = info_here(local);
            free(local);
        }
    } else if (!strcmp(source, "tldr")) {
        root = tam_find_tldr_root(NULL);
        char *common = root ? tam_path_join(root, "pages/common") : NULL;
        char *linux = root ? tam_path_join(root, "pages/linux") : NULL;
        found = tam_doc_readable_entry(common, ".md") || tam_doc_readable_entry(linux, ".md");
        free(common);
        free(linux);
    }
    free(root);
    return found;
}
