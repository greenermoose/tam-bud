#ifndef TAM_ADDRESS_H
#define TAM_ADDRESS_H

#include <stddef.h>
#include "render.h"

/* Addresses: everything tam can open, the form `=` shows and `tam show`
 * takes.
 *   PATH, page:PATH          a guide page: PATH[?level=L][&fold=N][#id]
 *   man:NAME[(SEC)]          a manual page ("man:" alone: the Man pages view)
 *   info:MANUAL[/NODE]       an Info node
 *   tldr:[PLATFORM/]NAME     a tldr page
 *   archwiki:PAGE[#FRAG]     an Arch Wiki page ("archwiki:" alone: Arch Wiki view)
 *   tam:VIEW...              a generated view: topics, keywords, paths, path,
 *                            explain, search, man, tldr, archwiki
 *   tam:help, tam:prompt:*, tam:fold:*, tam:sandbox:*   pager actions, never loaded
 *   anything with "://", or another scheme   external, never fetched
 */
typedef enum {
    TAM_ADDR_NONE,      /* NULL or empty */
    TAM_ADDR_FRAGMENT,  /* #id within the current page */
    TAM_ADDR_STDIN,     /* "-" or "<stdin>" */
    TAM_ADDR_GUIDE,
    TAM_ADDR_MAN,
    TAM_ADDR_INFO,
    TAM_ADDR_TLDR,
    TAM_ADDR_ARCHWIKI,
    TAM_ADDR_VIEW,
    TAM_ADDR_ACTION,
    TAM_ADDR_EXTERNAL
} tam_addr_kind_t;

tam_addr_kind_t tam_addr_kind(const char *href);

/* Whether the reader's level lens applies: guide pages and the tam:explain,
 * tam:topics, tam:hubs and tam:keywords views. */
int tam_addr_takes_lens(const char *href);

/* The value of `key` in the address's query ("?a=1&b=2"), percent-decoded
 * into buf. Returns 1 when the key is present. */
int tam_addr_param(const char *href, const char *key, char *buf, size_t cap);

/* Remove `key` from the query in `href` in place. Returns 1 when present
 * and copies its raw value into buf (no percent-decoding). */
int tam_addr_take_param(char *href, const char *key, char *buf, size_t cap);

/* Parse tam:fold:<id> and tam:sandbox:<id> actions. Returns 1 on a valid
 * positive unsigned id that consumes the whole payload. */
int tam_addr_fold_id(const char *href, unsigned *id);
int tam_addr_sandbox_id(const char *href, unsigned *id);

/* True for tam:prompt:* action addresses. */
int tam_addr_is_prompt(const char *href);

/* Bare CLI view aliases accepted by `tam show`/entry; returns a canonical
 * tam: address or NULL. */
const char *tam_addr_cli_alias(const char *page);

/* Strip the optional `page:` scheme from a guide address. */
const char *tam_addr_strip_page_prefix(const char *href);

/* True when href has an explicit `page:` scheme. */
int tam_addr_has_page_prefix(const char *href);

/* Copy guide path without `page:` prefix or query/fragment into out. */
void tam_addr_bare_path(const char *href, char *out, size_t cap);

/* The guide root (may be NULL), optional standard input, and output mode. */
typedef struct {
    const char *root;
    const char *stdin_html;
    size_t      stdin_len;
    int         plain_output;
} tam_loader_ctx_t;

/* The one page loader (a tam_page_loader_t taking a tam_loader_ctx_t):
 * routes an address to its source and renders it at `width`. NULL when it
 * cannot be opened, and always for actions and external links. */
tam_document_t *tam_address_load(void *ctx, const char *href, int width);

/* Return newly allocated strings. Query decoding maps + to space. */
char *tam_query_encode(const char *text);
char *tam_query_decode(const char *text);
char *tam_query_parameter(const char *uri, const char *key);

#endif /* TAM_ADDRESS_H */
