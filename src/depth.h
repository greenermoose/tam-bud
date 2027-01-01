#ifndef TAM_DEPTH_H
#define TAM_DEPTH_H

#include <stddef.h>

/* Level ladder (milestone 7; the reader's lens since TCK21).
 *
 * A guide page declares the levels it offers with
 *   <meta name="level" content="novice, learner, expert">
 * and, when it offers more than one, wraps each level's material in
 *   <section data-level="novice"> ... </section>
 * Material outside level sections (title, summary, "where to next") is shared
 * by every level. Selecting a level removes the other levels' sections; the
 * page is never rewritten on disk.
 *
 * A level can be selected through an href suffix, "page.html?level=NAME".
 * Following such a link sets the reader's lens. */

enum {
    TAM_LEVEL_NOVICE  = 1u << 0,
    TAM_LEVEL_LEARNER = 1u << 1,
    TAM_LEVEL_EXPERT  = 1u << 2
};

#define TAM_LEVEL_ALL \
    (TAM_LEVEL_NOVICE | TAM_LEVEL_LEARNER | TAM_LEVEL_EXPERT)

/* One level name ("novice"|"1", "learner"|"2", "expert"|"3";
 * case-insensitive) to its bit, or 0 when the name is not a single level. */
unsigned tam_level_parse(const char *name);

/* Parse a CLI or query level argument ("0"|"all" -> *level = 0, returns 1;
 * "1"|"novice", "2"|"learner", "3"|"expert" -> *level = bit, returns 1;
 * anything else -> returns 0). */
int tam_level_parse_arg(const char *arg, unsigned *level);

/* A comma- or space-separated list of level names to a mask. Unknown names
 * are ignored. */
unsigned tam_level_parse_list(const char *list);

/* Name of a single level bit, or NULL. */
const char *tam_level_name(unsigned bit);

/* Number of levels in a mask. */
int tam_level_count(unsigned mask);

/* Write the levels of a mask, ladder order, joined by `sep`. Returns `out`. */
char *tam_level_format(unsigned mask, const char *sep, char *out, size_t cap);

/* Display label ("All", "Novice", "Learner", "Expert") and key
 * number (0-3) of a lens; 0 is All. */
const char *tam_level_label(unsigned bit);
int tam_level_number(unsigned bit);

/* The reader's level lens (TCK21): 0 (All) or one level bit, the same in
 * every page of a session and remembered between sessions in the state file
 * tamlinux/tam/level. Resolved on first use from tam_lens_override(), then
 * TAM_LEVEL, then the state file, else 0. A missing or invalid value means
 * 0, silently. */
unsigned tam_lens_get(void);

/* A lens for this process only (--level or an address with level=); never
 * written to the state file. */
void tam_lens_override(unsigned level);

/* The reader changed the lens. Remember it, and save it unless TAM_LEVEL is
 * set, so the environment never overwrites the saved choice. */
void tam_lens_set(unsigned level);

/* Remove a "level=" query parameter from `href` in place. Returns 1 and
 * stores its level (0 for all) when a valid one was present, else 0. */
int tam_href_take_level(char *href, unsigned *level);

/* Write `href` with "level=NAME" added as a query parameter (before any
 * "#fragment"); a lens of 0 copies `href` unchanged. Returns 0 when it does
 * not fit. */
int tam_href_put_level(const char *href, unsigned level, char *out,
                       size_t cap);

/* Remove a "path=" query parameter from `href` in place. Returns 1 when
 * present; sets *cleared to 1 if its value is empty, "none", or "off"
 * (case-insensitive), otherwise writes the path ID into `out`. */
int tam_href_take_path(char *href, char *out, size_t cap, int *cleared);

/* Write `href` with "path=ID" added as a query parameter (before any
 * "#fragment") when not already present; NULL/empty ID copies unchanged. */
int tam_href_put_path(const char *href, const char *path_id, char *out,
                      size_t cap);

/* Split an href of the form "path[?level=NAME]". Returns a newly allocated
 * path without the query and stores the selected level bit (0 when there is
 * no query or when ?level=all or ?level=0) in *level. Returns NULL when the
 * query is present but is not a valid level selection. */
char *tam_depth_split_href(const char *href, unsigned *level);

/* What tam_depth_prepare() found: the levels the page declares (0 for a page
 * without a level declaration, such as a hub) and how many level sections the
 * lens hid. `revision` carries the page's build-time stamp
 * (`Rev <N> Last updated <YYYY-MM-DD HH:MM>`) when its index entry has one,
 * otherwise it is empty. The stamp is shown as pager chrome, never as page
 * text. */
typedef struct {
    unsigned levels;
    int      hidden;
    int      filtered; /* Any level-specific content was hidden. */
    char     revision[80];
} tam_depth_info_t;

/* The level line shown above a page heading, as HTML paragraphs of class
 * "level-line" (dimmed and right-aligned by the renderer):
 * `Showing <all|novice|learner|expert> text`
 * `shown` is the level of the text displayed (a mask of several reads
 * "All"), `level` the lens (0 = All, which names no path) and `missing`
 * whether the page lacks the lens level. A missing level with a non-empty
 * `related` (an HTML fragment of links) adds a second line,
 * "See also -> <related>". Returns a newly allocated string, or NULL on
 * allocation failure. */
char *tam_level_lines(unsigned shown, unsigned level, int missing,
                      const char *related);

/* Prepare a page's HTML for display at `level` (0 = every level).
 *
 * A page that declares levels (and a non-NULL `path`) gains the level line
 * of tam_level_lines() before its first <h1>. When a level is selected, the
 * other levels' sections are replaced by one-line markers. A page that does
 * not offer the selected level is shown whole, and its level line says so,
 * with links from `related` to pages at the selected level.
 *
 * The page's revision stamp is reported in `info->revision`, not added to the
 * HTML: it is pager chrome, so it never counts as a page line. Returns a
 * newly allocated, NUL-terminated buffer whose length is stored in *out_len,
 * or NULL on allocation failure. */
char *tam_depth_prepare(const char *src, size_t len, const char *path,
                        unsigned level, const char *related, size_t *out_len,
                        tam_depth_info_t *info);

/* Levels a page declares in <meta name="level">, or 0. */
unsigned tam_depth_declared(const char *src, size_t len);

#endif /* TAM_DEPTH_H */
