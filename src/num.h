#ifndef TAM_CMD_NUM_H
#define TAM_CMD_NUM_H

/* Numbers in corpus indexes, page attributes, links and arguments, read with
 * libtam's strict, locale-independent tam_parse. A field is the whole
 * string; a lead is the decimal digits at the start of text that goes on
 * after the number (an offset before a newline, a port before a slash). */

#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <tam_parse.h>

/* The whole string as a decimal number, or fallback. */
static inline long num_field(const char *s, long fallback)
{
    int64_t v = 0;
    if (s == NULL || tam_parse_i64(s, strlen(s), 10, 0, &v) != 0 ||
        v < LONG_MIN || v > LONG_MAX)
        return fallback;
    return (long)v;
}

/* The whole string as an unsigned decimal number, or fallback. */
static inline unsigned long num_ufield(const char *s, unsigned long fallback)
{
    uint64_t v = 0;
    if (s == NULL || tam_parse_u64(s, strlen(s), 10, 0, &v) != 0 ||
        v > ULONG_MAX)
        return fallback;
    return (unsigned long)v;
}

/* The decimal digits at the start of s (after an optional sign), or
 * fallback when there are none. */
static inline long num_lead(const char *s, long fallback)
{
    if (s == NULL) return fallback;
    size_t n = (s[0] == '-' || s[0] == '+') ? 1 : 0;
    n += strspn(s + n, "0123456789");
    int64_t v = 0;
    if (tam_parse_i64(s, n, 10, 0, &v) != 0 || v < LONG_MIN || v > LONG_MAX)
        return fallback;
    return (long)v;
}

/* Two hexadecimal digits (a percent escape) as a byte value, or -1. */
static inline int num_hex2(const char *h)
{
    uint64_t v = 0;
    if (h == NULL || tam_parse_u64(h, 2, 16, 0, &v) != 0) return -1;
    return (int)v;
}

#endif
