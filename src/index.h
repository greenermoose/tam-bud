#ifndef TAM_INDEX_H
#define TAM_INDEX_H

#include <stddef.h>
#include <stdbool.h>
#include <stdio.h>

/* A derived search term from index.search.tsv. `stem` is the CLI-aware token
 * used for matching; `term` keeps the authored spelling for diagnostics. */
typedef struct {
    char *term;
    char *stem;
    int weight;
    char *source;
} tam_search_term_t;

typedef struct {
    char *topic;       /* primary topic name, e.g. "pipelines" */
    char *path;        /* relative path in corpus, e.g. "terminal/shell/pipelines.html" */
    char *title;       /* title, e.g. "Shell pipelines and redirection" */
    char *summary;     /* summary, e.g. "Shell pipelines, redirection, and core filters" */
    char *level;       /* declared levels, e.g. "novice,learner,expert" */
    unsigned levels;   /* TAM_LEVEL_* mask parsed from level (see depth.h) */
    char *track;       /* track, e.g. "use", "maintain", "improve" */
    char *kind;        /* optional page kind from index.kinds.tsv */
    char *parent;      /* canonical parent page path; NULL in older indexes */
    char **keywords;   /* array of keyword/alias strings */
    size_t num_keywords;
    char **prereqs;    /* topics to read first, e.g. "shell" */
    size_t num_prereqs;
    tam_search_term_t *search_terms; /* terms derived from the page body */
    size_t num_search_terms;
    char **search_excludes;          /* stems the page opts out of */
    size_t num_search_excludes;
    int rev;           /* page revision count from git history (>= 1, or 0 if unknown) */
    char *updated;     /* last updated timestamp "YYYY-MM-DD HH:MM" */
} tam_index_entry_t;

typedef struct {
    int   step;
    char *path;
    char *title;
} tam_path_step_t;

typedef struct {
    char            *id;
    char            *title;
    char            *intro_path;
    char            *summary;
    char            *category;      /* authored presentation category */
    int              order;         /* authored order within the category */
    char            *outcome;       /* plain opening field */
    char            *prerequisites; /* escaped HTML fragment with path links */
    char            *time;          /* plain opening field */
    char           **skills;
    size_t           num_skills;
    tam_path_step_t *steps;
    size_t           num_steps;
} tam_path_def_t;

typedef struct {
    tam_index_entry_t *entries;
    size_t count;
    tam_index_entry_t **by_path;
    size_t by_path_count;
    tam_path_def_t *paths;
    size_t num_paths;
    char *search_path; /* index.search.tsv, until the first search reads it */
} tam_index_t;

typedef struct {
    const tam_index_entry_t *entry;
    int score;
} tam_search_result_t;

/* Load index from knowledge root (index.tsv). Returns NULL on error. */
tam_index_t *tam_index_load(const char *root);

/* Reader-facing purpose; older corpora use path/topic fallback. */
const char *tam_index_purpose(const tam_index_entry_t *entry);

/* Free index */
void tam_index_free(tam_index_t *idx);

/* Lookup entry by relative corpus path (e.g. "terminal/shell/pipelines.html"). Returns entry or NULL. */
const tam_index_entry_t *tam_index_lookup_path(const tam_index_t *idx, const char *path);

/* Return the strongest exact match, or set ambiguous if that strength ties. */
const tam_index_entry_t *tam_index_lookup_exact(const tam_index_t *idx, const char *query,
                                                bool *ambiguous);

/* Return the page with an exact authored topic, or report duplicate topics. */
const tam_index_entry_t *tam_index_lookup_topic_exact(const tam_index_t *idx,
                                                      const char *query,
                                                      bool *ambiguous);

/* Search the index. Populates results (up to max_results) sorted by score descending.
 * Returns the number of results written. */
size_t tam_index_search(const tam_index_t *idx, const char *query,
                        tam_search_result_t *results, size_t max_results);

/* Compute closest fuzzy match across all aliases/topics with Levenshtein distance <= max_dist.
 * Returns distance (0..max_dist), or -1 if no candidate within max_dist. */
int tam_index_suggest_fuzzy(const tam_index_t *idx, const char *query,
                            const tam_index_entry_t **out_entry, const char **out_keyword,
                            int max_dist);

/* Return the unique closest glossary entry, with ties reported separately. */
const tam_index_entry_t *tam_index_closest_glossary_match(const tam_index_t *idx, const char *query,
                                                           bool *ambiguous);

/* Print clear miss banner to stderr and return 1 (failure code). */
int tam_index_print_miss(FILE *out, const tam_index_t *idx, const char *query);

/* Print topic catalog. A non-zero level mask lists only topics offering that depth. */
void tam_index_print_catalog(FILE *out, const tam_index_t *idx, unsigned level);

/* Print topic catalog with output modifiers.
 * If terse is true: emits one topic slug per line.
 * If verbose is true: emits exhaustive diagnostics, titles, paths, levels, and keyword arrays.
 * Otherwise: emits concise topic names and summaries (Goldilocks bounded format).
 * A non-zero level mask filters to topics offering that depth. */
void tam_index_print_catalog_ex(FILE *out, const tam_index_t *idx, unsigned level, bool terse, bool verbose);

/* Populate up to max_entries with ranked pages. Levels apply at display time.
 * Returns the number of entries written. */
size_t tam_index_find_topic_pages(const tam_index_t *idx, const char *topic,
                                  unsigned level, const tam_index_entry_t **out_entries,
                                  size_t max_entries);

/* Dynamic list of unique topic keywords extracted from metadata across all pages. */
typedef struct {
    char *keyword;
    size_t count;
    char *primary_summary;
} tam_keyword_info_t;

typedef struct {
    tam_keyword_info_t *items;
    size_t count;
} tam_keyword_list_t;

/* Collect all unique topic keywords from index metadata (sorted alphabetically).
 * If level is non-zero, only keywords for pages matching that level are included. */
tam_keyword_list_t *tam_index_get_keywords(const tam_index_t *idx, unsigned level);

/* Free keyword list */
void tam_keyword_list_free(tam_keyword_list_t *list);

/* Look up a learning path definition by ID, or NULL. */
const tam_path_def_t *tam_index_find_path(const tam_index_t *idx, const char *id);

/* Collect all learning paths passing through `page_path`, up to `max_entries`.
 * When `out_step_idx` is non-NULL, stores each path's 0-based step index. */
size_t tam_index_paths_for_page(const tam_index_t *idx, const char *page_path,
                                const tam_path_def_t **out_paths,
                                size_t *out_step_idx, size_t max_entries);

#endif /* TAM_INDEX_H */
