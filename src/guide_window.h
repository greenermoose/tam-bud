#ifndef TAM_GUIDE_WINDOW_H
#define TAM_GUIDE_WINDOW_H

#include "render.h"

#ifdef TAM_GUIDE_GUI
#include <tam_render.h>

/* Window projection of the same document used for console navigation. */
int tam_guide_project(const tam_document_t *doc, struct tam_render_buf *out,
                      off_t *rows, unsigned lens);
int tam_guide_window(tam_document_t *doc, const char *href, const char *root);
#endif

#endif
