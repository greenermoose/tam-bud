#ifndef TAM_DOC_AVAIL_H
#define TAM_DOC_AVAIL_H

#include <stdbool.h>

/* Lightweight host documentation roots and availability checks without
 * linking render, tldr, archwiki, or HTML scanner code. */
char *tam_documentation_root(const char *source);
bool tam_doc_readable_entry(const char *directory, const char *suffix);
char *tam_find_tldr_root(const char *knowledge_root);
bool tam_doc_avail(const char *source);

#endif
