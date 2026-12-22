/* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
 *
 * JSON I/O — pure C, no third-party dependency. Replaces an earlier
 * cJSON-backed implementation so the C port has no link-time deps.
 */

#include "value_io.h"
#include "voxgig_struct.h"

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ===========================================================================
 * Parser — recursive descent over a UTF-8 byte buffer.
 *
 * Accepts:
 *   - null / true / false
 *   - numbers (integer or decimal/exponent — split between voxgig_int and voxgig_double)
 *   - strings, with the standard JSON escapes including \uXXXX (UTF-16
 *     surrogate pairs are decoded to UTF-8 bytes)
 *   - arrays and objects, with arbitrary whitespace between tokens
 *
 * Anything malformed, including anything but whitespace after the value,
 * returns voxgig_new_undef(). Never throws.
 * ===========================================================================*/

typedef struct {
  const char* src;
  size_t len;
  size_t pos;
  bool bad;
} jp;

static void jp_skip_ws(jp* p) {
  while (p->pos < p->len) {
    char c = p->src[p->pos];
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
      p->pos++;
    } else {
      break;
    }
  }
}

static int jp_peek(jp* p) {
  return p->pos < p->len ? (unsigned char)p->src[p->pos] : -1;
}

static bool jp_match(jp* p, const char* lit) {
  size_t n = strlen(lit);
  if (p->pos + n > p->len)
    return false;
  if (memcmp(p->src + p->pos, lit, n) != 0)
    return false;
  p->pos += n;
  return true;
}

static int jp_hex(int c) {
  if (c >= '0' && c <= '9')
    return c - '0';
  if (c >= 'a' && c <= 'f')
    return 10 + c - 'a';
  if (c >= 'A' && c <= 'F')
    return 10 + c - 'A';
  return -1;
}

static void sb_putc(char** buf, size_t* len, size_t* cap, char c) {
  if (*len + 2 > *cap) {
    size_t nc = *cap == 0 ? 32 : *cap * 2;
    char* nb = (char*)realloc(*buf, nc);
    if (!nb)
      abort();
    *buf = nb;
    *cap = nc;
  }
  (*buf)[(*len)++] = c;
  (*buf)[*len] = '\0';
}

static void sb_put_codepoint(char** buf, size_t* len, size_t* cap, uint32_t cp) {
  if (cp < 0x80) {
    sb_putc(buf, len, cap, (char)cp);
  } else if (cp < 0x800) {
    sb_putc(buf, len, cap, (char)(0xC0 | (cp >> 6)));
    sb_putc(buf, len, cap, (char)(0x80 | (cp & 0x3F)));
  } else if (cp < 0x10000) {
    sb_putc(buf, len, cap, (char)(0xE0 | (cp >> 12)));
    sb_putc(buf, len, cap, (char)(0x80 | ((cp >> 6) & 0x3F)));
    sb_putc(buf, len, cap, (char)(0x80 | (cp & 0x3F)));
  } else {
    sb_putc(buf, len, cap, (char)(0xF0 | (cp >> 18)));
    sb_putc(buf, len, cap, (char)(0x80 | ((cp >> 12) & 0x3F)));
    sb_putc(buf, len, cap, (char)(0x80 | ((cp >> 6) & 0x3F)));
    sb_putc(buf, len, cap, (char)(0x80 | (cp & 0x3F)));
  }
}

static char* jp_string(jp* p) {
  if (jp_peek(p) != '"') {
    p->bad = true;
    return NULL;
  }
  p->pos++; /* eat opening " */
  char* buf = NULL;
  size_t len = 0, cap = 0;
  while (p->pos < p->len) {
    char c = p->src[p->pos++];
    if (c == '"') {
      if (!buf)
        sb_putc(&buf, &len, &cap, '\0'), len = 0;
      return buf ? buf : strdup("");
    }
    if (c == '\\') {
      if (p->pos >= p->len)
        break;
      char e = p->src[p->pos++];
      switch (e) {
      case '"':
        sb_putc(&buf, &len, &cap, '"');
        break;
      case '\\':
        sb_putc(&buf, &len, &cap, '\\');
        break;
      case '/':
        sb_putc(&buf, &len, &cap, '/');
        break;
      case 'b':
        sb_putc(&buf, &len, &cap, '\b');
        break;
      case 'f':
        sb_putc(&buf, &len, &cap, '\f');
        break;
      case 'n':
        sb_putc(&buf, &len, &cap, '\n');
        break;
      case 'r':
        sb_putc(&buf, &len, &cap, '\r');
        break;
      case 't':
        sb_putc(&buf, &len, &cap, '\t');
        break;
      case 'u': {
        if (p->pos + 4 > p->len)
          goto bad;
        int h1 = jp_hex((unsigned char)p->src[p->pos]);
        int h2 = jp_hex((unsigned char)p->src[p->pos + 1]);
        int h3 = jp_hex((unsigned char)p->src[p->pos + 2]);
        int h4 = jp_hex((unsigned char)p->src[p->pos + 3]);
        if (h1 < 0 || h2 < 0 || h3 < 0 || h4 < 0)
          goto bad;
        uint32_t cp = (uint32_t)((h1 << 12) | (h2 << 8) | (h3 << 4) | h4);
        p->pos += 4;
        if (cp >= 0xD800 && cp <= 0xDBFF) {
          /* High surrogate — expect low surrogate. */
          if (p->pos + 6 <= p->len && p->src[p->pos] == '\\' && p->src[p->pos + 1] == 'u') {
            int g1 = jp_hex((unsigned char)p->src[p->pos + 2]);
            int g2 = jp_hex((unsigned char)p->src[p->pos + 3]);
            int g3 = jp_hex((unsigned char)p->src[p->pos + 4]);
            int g4 = jp_hex((unsigned char)p->src[p->pos + 5]);
            if (g1 >= 0 && g2 >= 0 && g3 >= 0 && g4 >= 0) {
              uint32_t lo = (uint32_t)((g1 << 12) | (g2 << 8) | (g3 << 4) | g4);
              if (lo >= 0xDC00 && lo <= 0xDFFF) {
                p->pos += 6;
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
              }
            }
          }
        }
        sb_put_codepoint(&buf, &len, &cap, cp);
        break;
      }
      default:
        goto bad;
      }
    } else if ((unsigned char)c < 0x20) {
      goto bad;
    } else {
      sb_putc(&buf, &len, &cap, c);
    }
  }
bad:
  p->bad = true;
  free(buf);
  return NULL;
}

/* ===========================================================================
 * Text to number, whatever the locale.
 * ===========================================================================*/

static bool num_digit(char c, bool hex) {
  return ('0' <= c && c <= '9') || (hex && (('a' <= c && c <= 'f') || ('A' <= c && c <= 'F')));
}

/* The length of word w at s, ignoring ASCII case, or 0 when s does not start with it. */
static size_t num_word(const char* s, const char* w) {
  size_t i = 0;
  while (w[i] && (s[i] | 0x20) == w[i])
    i++;
  return w[i] ? 0 : i;
}

/* strtod as it reads in the "C" locale, whatever locale the program has set: a decimal or a
   hexadecimal goes to strtod with its radix point taken out and its exponent moved to match. */
double voxgig_strtod(const char* s, char** end) {
  const char* p = s;
  while (' ' == *p || ('\t' <= *p && *p <= '\r'))
    p++;
  bool neg = '-' == *p;
  if ('+' == *p || '-' == *p)
    p++;
  bool hex = '0' == p[0] && 'x' == (p[1] | 0x20) &&
             (num_digit(p[2], true) || ('.' == p[2] && num_digit(p[3], true)));
  const char* m = hex ? p + 2 : p;
  const char* q = m;
  while (num_digit(*q, hex))
    q++;
  size_t ni = (size_t)(q - m);
  size_t nf = 0;
  if ('.' == *q) {
    const char* f = q + 1;
    while (num_digit(*f, hex))
      f++;
    nf = (size_t)(f - q - 1);
    if (0 < ni + nf)
      q = f;
  }
  if (0 == ni + nf) {
    double d = INFINITY;
    size_t w = num_word(p, "infinity");
    if (0 == w)
      w = num_word(p, "inf");
    if (0 == w) {
      w = num_word(p, "nan");
      d = NAN;
    }
    if (end)
      *end = (char*)(0 == w ? s : p + w);
    return 0 == w ? 0.0 : neg ? -d : d;
  }
  long ex = 0;
  if ((hex ? 'p' : 'e') == (*q | 0x20)) {
    const char* e = q + 1;
    bool eneg = '-' == *e;
    if ('+' == *e || '-' == *e)
      e++;
    if ('0' <= *e && *e <= '9') {
      for (; '0' <= *e && *e <= '9'; e++) {
        if (ex < 100000000)
          ex = ex * 10 + (*e - '0');
      }
      ex = eneg ? -ex : ex;
      q = e;
    }
  }
  ex -= (long)nf * (hex ? 4 : 1);
  char stack[96];
  size_t cap = ni + nf + 32;
  char* buf = cap <= sizeof(stack) ? stack : (char*)malloc(cap);
  if (!buf) {
    fprintf(stderr, "voxgig-struct: out of memory\n");
    abort();
  }
  size_t n = 0;
  if (neg)
    buf[n++] = '-';
  if (hex) {
    buf[n++] = '0';
    buf[n++] = 'x';
  }
  memcpy(buf + n, m, ni);
  n += ni;
  if (0 < nf) {
    memcpy(buf + n, m + ni + 1, nf);
    n += nf;
  }
  snprintf(buf + n, cap - n, "%c%ld", hex ? 'p' : 'e', ex);
  double d = strtod(buf, NULL);
  if (buf != stack)
    free(buf);
  if (end)
    *end = (char*)q;
  return d;
}

static voxgig_value* jp_value(jp* p); /* fwd */

static size_t jp_digits(jp* p) {
  size_t start = p->pos;
  while (p->pos < p->len && p->src[p->pos] >= '0' && p->src[p->pos] <= '9')
    p->pos++;
  return p->pos - start;
}

static voxgig_value* jp_number(jp* p) {
  size_t start = p->pos;
  bool has_dot = false, has_exp = false;
  if (jp_peek(p) == '-')
    p->pos++;
  bool ok = true;
  if (jp_peek(p) == '0')
    p->pos++;
  else
    ok = 0 < jp_digits(p);
  if (ok && jp_peek(p) == '.') {
    has_dot = true;
    p->pos++;
    ok = 0 < jp_digits(p);
  }
  if (ok && (jp_peek(p) == 'e' || jp_peek(p) == 'E')) {
    has_exp = true;
    p->pos++;
    if (jp_peek(p) == '+' || jp_peek(p) == '-')
      p->pos++;
    ok = 0 < jp_digits(p);
  }
  if (!ok) {
    p->bad = true;
    return voxgig_new_undef();
  }
  size_t n = p->pos - start;
  char stack[64];
  char* tmp = n < sizeof(stack) ? stack : (char*)malloc(n + 1);
  if (!tmp) {
    fprintf(stderr, "voxgig-struct: out of memory\n");
    abort();
  }
  memcpy(tmp, p->src + start, n);
  tmp[n] = '\0';
  voxgig_value* num = NULL;
  if (!has_dot && !has_exp) {
    errno = 0;
    long long ll = strtoll(tmp, NULL, 10);
    /* strtoll clamps an integer outside int64, which reads as a double instead. */
    if (ERANGE != errno)
      num = voxgig_new_int((int64_t)ll);
  }
  if (!num)
    num = voxgig_new_double(voxgig_strtod(tmp, NULL));
  if (tmp != stack)
    free(tmp);
  return num;
}

static voxgig_value* jp_array(jp* p) {
  if (jp_peek(p) != '[')
    return voxgig_new_undef();
  p->pos++;
  voxgig_value* lv = voxgig_new_list();
  jp_skip_ws(p);
  if (jp_peek(p) == ']') {
    p->pos++;
    return lv;
  }
  while (!p->bad) {
    jp_skip_ws(p);
    voxgig_value* item = jp_value(p);
    voxgig_list_push(voxgig_as_list(lv), item);
    jp_skip_ws(p);
    int c = jp_peek(p);
    if (c == ',') {
      p->pos++;
      continue;
    }
    if (c == ']') {
      p->pos++;
      break;
    }
    p->bad = true;
  }
  return lv;
}

static voxgig_value* jp_object(jp* p) {
  if (jp_peek(p) != '{')
    return voxgig_new_undef();
  p->pos++;
  voxgig_value* mv = voxgig_new_map();
  jp_skip_ws(p);
  if (jp_peek(p) == '}') {
    p->pos++;
    return mv;
  }
  while (!p->bad) {
    jp_skip_ws(p);
    char* key = jp_string(p);
    if (!key) {
      break;
    }
    jp_skip_ws(p);
    if (jp_peek(p) != ':') {
      p->bad = true;
      free(key);
      break;
    }
    p->pos++;
    jp_skip_ws(p);
    voxgig_value* val = jp_value(p);
    voxgig_map_set(voxgig_as_map(mv), key, val);
    free(key);
    jp_skip_ws(p);
    int c = jp_peek(p);
    if (c == ',') {
      p->pos++;
      continue;
    }
    if (c == '}') {
      p->pos++;
      break;
    }
    p->bad = true;
  }
  return mv;
}

static voxgig_value* jp_value(jp* p) {
  jp_skip_ws(p);
  int c = jp_peek(p);
  if (c < 0) {
    p->bad = true;
    return voxgig_new_undef();
  }
  if (c == 'n' && jp_match(p, "null"))
    return voxgig_new_null();
  if (c == 't' && jp_match(p, "true"))
    return voxgig_new_bool(true);
  if (c == 'f' && jp_match(p, "false"))
    return voxgig_new_bool(false);
  if (c == '"') {
    char* s = jp_string(p);
    if (!s)
      return voxgig_new_undef();
    voxgig_value* v = voxgig_new_string(s);
    free(s);
    return v;
  }
  if (c == '-' || (c >= '0' && c <= '9'))
    return jp_number(p);
  if (c == '[')
    return jp_array(p);
  if (c == '{')
    return jp_object(p);
  p->bad = true;
  return voxgig_new_undef();
}

voxgig_value* voxgig_parse_json(const char* text, size_t len) {
  if (!text)
    return voxgig_new_undef();
  if (len == 0)
    len = strlen(text);
  jp p = {.src = text, .len = len, .pos = 0, .bad = false};
  voxgig_value* v = jp_value(&p);
  jp_skip_ws(&p);
  if (p.bad || p.pos < p.len) {
    voxgig_release(v);
    return voxgig_new_undef();
  }
  return v;
}

voxgig_value* voxgig_parse_json_file(const char* path) {
  FILE* f = fopen(path, "rb");
  if (!f)
    return voxgig_new_undef();
  fseek(f, 0, SEEK_END);
  long sz = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (sz < 0) {
    fclose(f);
    return voxgig_new_undef();
  }
  char* buf = (char*)malloc((size_t)sz + 1);
  if (!buf) {
    fclose(f);
    return voxgig_new_undef();
  }
  size_t rd = fread(buf, 1, (size_t)sz, f);
  buf[rd] = '\0';
  fclose(f);
  voxgig_value* v = voxgig_parse_json(buf, rd);
  free(buf);
  return v;
}

/* Serializer: defer to the library's voxgig_jsonify (compact form). */
char* voxgig_to_json(const voxgig_value* v) {
  voxgig_value* flags = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(flags), "indent", voxgig_new_int(0));
  char* s = voxgig_jsonify((voxgig_value*)v, flags);
  voxgig_release(flags);
  return s;
}
