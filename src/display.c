#include "display.h"

#include <stdint.h>
#include <tam_uni.h>

static int is_control(uint32_t cp)
{
    return cp < 0x20 || (cp >= 0x7f && cp < 0xa0);
}

/* One step is one extended grapheme cluster (UAX #29) sized by libtam's
 * Unicode table, so a flag, ZWJ emoji or base with combining marks moves and
 * measures as one unit, independent of the locale. Control characters and
 * invalid bytes stay single steps shown as a one-cell U+FFFD, as before; CR
 * and LF are therefore two steps. */
int tam_cells_next(const char *s, size_t len, size_t *offset,
                     size_t *byte_len, wchar_t *wc, int *cells)
{
    if (s == NULL || offset == NULL || *offset >= len) return 0;
    const char *p = s + *offset;
    size_t rest = len - *offset;
    uint32_t cp = 0;
    size_t n = tam_utf8_decode(p, rest, &cp);
    int width;
    if (cp == 0xfffd || is_control(cp)) {
        cp = 0xfffd;
        width = 1;
    } else {
        n = tam_uni_grapheme_next(p, rest);
        width = tam_uni_cluster_width(p, n);
    }
    if (byte_len != NULL) *byte_len = n;
    if (wc != NULL) *wc = (wchar_t)cp;
    if (cells != NULL) *cells = width;
    *offset += n;
    return 1;
}

size_t tam_cells_width(const char *s, size_t len)
{
    size_t offset = 0;
    size_t cells = 0;
    while (offset < len) {
        int width = 0;
        (void)tam_cells_next(s, len, &offset, NULL, NULL, &width);
        if (width > 0) cells += (size_t)width;
    }
    return cells;
}

size_t tam_cells_prefix(const char *s, size_t len, size_t max_cells,
                          size_t *used_cells)
{
    size_t offset = 0;
    size_t cells = 0;
    while (offset < len) {
        size_t old = offset;
        size_t bytes = 0;
        int width = 0;
        (void)tam_cells_next(s, len, &offset, &bytes, NULL, &width);
        if (width > 0 && cells + (size_t)width > max_cells) {
            offset = old;
            break;
        }
        if (width > 0) cells += (size_t)width;
    }
    if (used_cells != NULL) *used_cells = cells;
    return offset;
}
