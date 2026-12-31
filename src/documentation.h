#ifndef TAM_DOCUMENTATION_H
#define TAM_DOCUMENTATION_H

#include <stdbool.h>
#include <stddef.h>
#include "doc_avail.h"

/* Host documentation paths, independent of the guide installation. */
bool tam_documentation_available(const char *source);
/* Evaluate corpus data-doc-source/data-doc-missing attributes in memory. */
char *tam_documentation_markup(const char *html, size_t length);

#endif
