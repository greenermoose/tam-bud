#ifndef TAM_CMD_DISPLAY_H
#define TAM_CMD_DISPLAY_H

#include <stddef.h>
#include <wchar.h>

/* Step over one grapheme cluster and report its first code point and cells.
 * Controls and invalid bytes are one-cell U+FFFD steps of their own. */
int tam_cells_next(const char *s, size_t len, size_t *offset,
                     size_t *byte_len, wchar_t *wc, int *cells);
size_t tam_cells_width(const char *s, size_t len);
size_t tam_cells_prefix(const char *s, size_t len, size_t max_cells,
                          size_t *used_cells);

#endif
