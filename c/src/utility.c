/* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
 *
 * Minor utilities and helpers, plus walk/merge/getpath/setpath.
 * The inject / transform / validate / select machinery lives in inject.c.
 */

#include "voxgig_struct.h"

#include <ctype.h>
#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ===========================================================================
 * Static helpers
 * ===========================================================================*/

static char* xstrdup_s(const char* s) {
  if (!s)
    s = "";
  size_t n = strlen(s);
  char* o = (char*)malloc(n + 1);
  if (!o)
    abort();
  memcpy(o, s, n + 1);
  return o;
}

static char* xstrndup_s(const char* s, size_t n) {
  char* o = (char*)malloc(n + 1);
  if (!o)
    abort();
  if (n)
    memcpy(o, s, n);
  o[n] = '\0';
  return o;
}

/* "intdup" — format int as string. Caller must free. */
static char* intstr(int64_t v) {
  char buf[32];
  snprintf(buf, sizeof(buf), "%lld", (long long)v);
  return xstrdup_s(buf);
}

#define NUMSTR_CAP 32

/* The p significant digits of ad nearest to it, the decimal exponent of the first, and the
   double they read back as. snprintf and strtod share the locale's radix character. */
static int num_digits(double ad, int p, char* digits, double* back) {
  char tmp[48];
  snprintf(tmp, sizeof(tmp), "%.*e", p - 1, ad);
  *back = strtod(tmp, NULL);
  const char* c = tmp;
  int n = 0;
  for (; *c && 'e' != *c; c++) {
    if ('0' <= *c && *c <= '9')
      digits[n++] = *c;
  }
  digits[n] = '\0';
  return (int)strtol(c + 1, NULL, 10);
}

/* Read with no radix character, so the locale cannot change it. */
static double num_value(const char* digits, int p, int exp) {
  char tmp[48];
  snprintf(tmp, sizeof(tmp), "%se%d", digits, exp - p + 1);
  return strtod(tmp, NULL);
}

/* The next p-digit decimal up. */
static int num_bump(char* digits, int p, int exp) {
  int i = p - 1;
  for (; 0 <= i && '9' == digits[i]; i--)
    digits[i] = '0';
  if (i < 0) {
    digits[0] = '1';
    return exp + 1;
  }
  digits[i]++;
  return exp;
}

/* JSON.stringify's text for a number: the shortest digits that read back as v, laid out as
   JavaScript's Number::toString lays them out. */
static void doublestr(double v, char* buf) {
  if (!isfinite(v)) {
    snprintf(buf, NUMSTR_CAP, "null");
    return;
  }
  if (floor(v) == v && fabs(v) < 1e15) {
    snprintf(buf, NUMSTR_CAP, "%lld", (long long)v);
    return;
  }
  double ad = fabs(v);
  char digits[24] = {0};
  int exp = 0;
  /* Fifteen digits identify one double and read back unchanged, except below DBL_MIN, where
     the nearest decimal is not always the shortest. Where the nearest of p digits misses an
     ad on a power of two, the decimal above it can still read back. */
  for (int p = ad < DBL_MIN ? 1 : 15; p <= 17; p++) {
    double r = 0;
    exp = num_digits(ad, p, digits, &r);
    if (r == ad || 17 == p)
      break;
    if (r < ad) {
      int up = num_bump(digits, p, exp);
      if (num_value(digits, p, up) == ad) {
        exp = up;
        break;
      }
    }
  }

  int k = (int)strlen(digits);
  while (1 < k && '0' == digits[k - 1])
    k--;
  int n = exp + 1;
  char* o = buf;
  if (v < 0)
    *o++ = '-';
  if (k <= n && n <= 21) {
    memcpy(o, digits, (size_t)k);
    o += k;
    for (int i = k; i < n; i++)
      *o++ = '0';
  } else if (0 < n && n <= 21) {
    memcpy(o, digits, (size_t)n);
    o += n;
    *o++ = '.';
    memcpy(o, digits + n, (size_t)(k - n));
    o += k - n;
  } else if (-6 < n && n <= 0) {
    *o++ = '0';
    *o++ = '.';
    for (int i = n; i < 0; i++)
      *o++ = '0';
    memcpy(o, digits, (size_t)k);
    o += k;
  } else {
    *o++ = digits[0];
    if (1 < k) {
      *o++ = '.';
      memcpy(o, digits + 1, (size_t)(k - 1));
      o += k - 1;
    }
    *o++ = 'e';
    *o++ = 0 < n ? '+' : '-';
    char edigits[4];
    int el = 0;
    for (int e = abs(n - 1); 0 < e; e /= 10)
      edigits[el++] = (char)('0' + e % 10);
    while (0 < el)
      *o++ = edigits[--el];
  }
  *o = '\0';
}

/* A list key this far from zero is past any list: a write appends or prepends, a read misses. */
#define LISTKEY_HUGE INT64_C(1000000000000000000)

/* ^(0|-?[1-9][0-9]*)$, the form String(n) gives an integer n, as that integer. So "01",
   "+1", " 1", "1.0" and "-0" are not list keys. */
static bool canon_listindex(const char* key, size_t klen, int64_t* index) {
  size_t j = 0 < klen && '-' == key[0] ? 1 : 0;
  if (j == klen || ('0' == key[j] && 1 < klen))
    return false;
  int64_t i = 0;
  for (; j < klen; j++) {
    if (key[j] < '0' || '9' < key[j])
      return false;
    i = i < LISTKEY_HUGE / 10 ? i * 10 + (key[j] - '0') : LISTKEY_HUGE;
  }
  *index = '-' == key[0] ? -i : i;
  return true;
}

/* The canonical _listkey: an integral number, or a string canon_listindex accepts. */
static bool list_key(const voxgig_value* key, int64_t* index) {
  if (voxgig_is_int(key)) {
    *index = voxgig_as_int(key);
    return true;
  }
  if (voxgig_is_double(key)) {
    double d = voxgig_as_double(key);
    if (!isfinite(d) || floor(d) != d)
      return false;
    if (fabs(d) < (double)LISTKEY_HUGE)
      *index = (int64_t)d;
    else
      *index = 0 < d ? LISTKEY_HUGE : -LISTKEY_HUGE;
    return true;
  }
  return voxgig_is_string(key) &&
         canon_listindex(voxgig_as_string(key), voxgig_string_len(key), index);
}

/* The element a list read selects, else -1. Only getelem counts a negative key from the end. */
static int64_t list_readindex(const voxgig_value* key) {
  int64_t i = -1;
  return list_key(key, &i) && 0 <= i ? i : -1;
}

/* A map reads a string or number key; any other key names no member. */
static bool map_readkey(const voxgig_value* key) {
  return voxgig_is_string(key) || voxgig_is_number(key);
}

/* ===========================================================================
 * String vector
 * ===========================================================================*/

void voxgig_strvec_init(voxgig_strvec* v) {
  v->len = 0;
  v->cap = 0;
  v->data = NULL;
}

void voxgig_strvec_free(voxgig_strvec* v) {
  if (!v)
    return;
  for (size_t i = 0; i < v->len; i++)
    free(v->data[i]);
  free(v->data);
  v->data = NULL;
  v->len = 0;
  v->cap = 0;
}

void voxgig_strvec_clear(voxgig_strvec* v) {
  for (size_t i = 0; i < v->len; i++)
    free(v->data[i]);
  v->len = 0;
}

static void strvec_reserve(voxgig_strvec* v, size_t need) {
  if (v->cap >= need)
    return;
  size_t nc = v->cap == 0 ? 8 : v->cap;
  while (nc < need)
    nc *= 2;
  char** nd = (char**)realloc(v->data, nc * sizeof(char*));
  if (!nd)
    abort();
  v->data = nd;
  v->cap = nc;
}

void voxgig_strvec_push(voxgig_strvec* v, const char* s) {
  voxgig_strvec_push_n(v, s, s ? strlen(s) : 0);
}

void voxgig_strvec_push_n(voxgig_strvec* v, const char* s, size_t n) {
  strvec_reserve(v, v->len + 1);
  v->data[v->len++] = xstrndup_s(s ? s : "", n);
}

void voxgig_strvec_resize(voxgig_strvec* v, size_t n) {
  if (n < v->len) {
    for (size_t i = n; i < v->len; i++)
      free(v->data[i]);
    v->len = n;
    return;
  }
  if (n > v->len) {
    strvec_reserve(v, n);
    for (size_t i = v->len; i < n; i++)
      v->data[i] = xstrdup_s("");
    v->len = n;
  }
}

void voxgig_strvec_set(voxgig_strvec* v, size_t i, const char* s) {
  if (i >= v->len)
    voxgig_strvec_resize(v, i + 1);
  free(v->data[i]);
  v->data[i] = xstrdup_s(s ? s : "");
}

void voxgig_strvec_copy(voxgig_strvec* dst, const voxgig_strvec* src) {
  voxgig_strvec_clear(dst);
  for (size_t i = 0; i < src->len; i++)
    voxgig_strvec_push(dst, src->data[i]);
}

/* ===========================================================================
 * Type-name table (matches TS TYPENAME).
 * ===========================================================================*/

static const char* TYPENAME_TABLE[26] = {
    "any",  "nil",      "boolean", "decimal", "integer", "number", "string", "function", "symbol",
    "null", "",         "",        "",        "",        "",       "",       "",         "list",
    "map",  "instance", "",        "",        "",        "",       "scalar", "node",
};

static int clz32(uint32_t x) {
  if (x == 0)
    return 32;
  int n = 0;
  while ((x & 0x80000000u) == 0) {
    n++;
    x <<= 1;
  }
  return n;
}

const char* voxgig_typename(int t) {
  int idx = clz32((uint32_t)t);
  if (idx < 0 || idx >= 26)
    return "any";
  const char* s = TYPENAME_TABLE[idx];
  return (s && *s) ? s : "any";
}

/* ===========================================================================
 * typify
 * ===========================================================================*/

int voxgig_typify(const voxgig_value* v) {
  if (!v || voxgig_is_undef(v))
    return VOXGIG_T_NOVAL;
  if (voxgig_is_null(v))
    return VOXGIG_T_SCALAR | VOXGIG_T_NULL;
  if (voxgig_is_bool(v))
    return VOXGIG_T_SCALAR | VOXGIG_T_BOOLEAN;
  if (voxgig_is_int(v))
    return VOXGIG_T_SCALAR | VOXGIG_T_NUMBER | VOXGIG_T_INTEGER;
  if (voxgig_is_double(v)) {
    double d = voxgig_as_double(v);
    if (isnan(d))
      return VOXGIG_T_NOVAL;
    return VOXGIG_T_SCALAR | VOXGIG_T_NUMBER |
           (isfinite(d) && floor(d) == d ? VOXGIG_T_INTEGER : VOXGIG_T_DECIMAL);
  }
  if (voxgig_is_string(v))
    return VOXGIG_T_SCALAR | VOXGIG_T_STRING;
  if (voxgig_is_list(v))
    return VOXGIG_T_NODE | VOXGIG_T_LIST;
  if (voxgig_is_map(v))
    return VOXGIG_T_NODE | VOXGIG_T_MAP;
  if (voxgig_is_func(v))
    return VOXGIG_T_SCALAR | VOXGIG_T_FUNCTION;
  if (voxgig_is_sentinel(v))
    return VOXGIG_T_NODE | VOXGIG_T_MAP;
  return VOXGIG_T_ANY;
}

/* ===========================================================================
 * Predicates (voxgig_*)
 * ===========================================================================*/

bool voxgig_isnode(const voxgig_value* v) {
  return voxgig_is_node(v);
}
bool voxgig_ismap(const voxgig_value* v) {
  return voxgig_is_map(v);
}
bool voxgig_islist(const voxgig_value* v) {
  return voxgig_is_list(v);
}

bool voxgig_iskey(const voxgig_value* v) {
  if (voxgig_is_string(v))
    return voxgig_string_len(v) > 0;
  return voxgig_is_int(v) || voxgig_is_double(v);
}

bool voxgig_isempty(const voxgig_value* v) {
  if (!v || voxgig_is_undef(v) || voxgig_is_null(v))
    return true;
  if (voxgig_is_string(v))
    return voxgig_string_len(v) == 0;
  if (voxgig_is_list(v))
    return voxgig_list_len(voxgig_as_list(v)) == 0;
  if (voxgig_is_map(v))
    return voxgig_map_len(voxgig_as_map(v)) == 0;
  return false;
}

bool voxgig_isfunc(const voxgig_value* v) {
  return voxgig_is_func(v);
}

/* ===========================================================================
 * getdef
 * ===========================================================================*/

voxgig_value* voxgig_getdef(voxgig_value* val, voxgig_value* alt) {
  if (!val || voxgig_is_undef(val))
    return alt ? voxgig_retain(alt) : voxgig_new_undef();
  return voxgig_retain(val);
}

/* ===========================================================================
 * size
 * ===========================================================================*/

int64_t voxgig_size(const voxgig_value* v) {
  if (!v)
    return 0;
  if (voxgig_is_list(v))
    return (int64_t)voxgig_list_len(voxgig_as_list(v));
  if (voxgig_is_map(v))
    return (int64_t)voxgig_map_len(voxgig_as_map(v));
  if (voxgig_is_string(v))
    return (int64_t)voxgig_string_len(v);
  if (voxgig_is_int(v))
    return voxgig_as_int(v);
  if (voxgig_is_double(v)) {
    double d = voxgig_as_double(v);
    return isnan(d) ? 0 : d < -0x1p63 ? INT64_MIN : 0x1p63 <= d ? INT64_MAX : (int64_t)floor(d);
  }
  if (voxgig_is_bool(v))
    return voxgig_as_bool(v) ? 1 : 0;
  return 0;
}

/* ===========================================================================
 * slice
 * ===========================================================================*/

voxgig_value* voxgig_slice(voxgig_value* v, voxgig_value* start, voxgig_value* end, bool mutate) {
  if (voxgig_is_number(v)) {
    if (voxgig_is_int(v) && !voxgig_is_double(start) && !voxgig_is_double(end)) {
      int64_t n = voxgig_as_int(v);
      int64_t e = voxgig_as_int(end);
      if (voxgig_is_int(start) && n < voxgig_as_int(start))
        n = voxgig_as_int(start);
      if (voxgig_is_int(end) && n >= e)
        n = INT64_MIN < e ? e - 1 : e;
      return voxgig_new_int(n);
    }
    double d = voxgig_as_double(v);
    double n = d;
    if (voxgig_is_number(start) && n < voxgig_as_double(start))
      n = voxgig_as_double(start);
    if (voxgig_is_number(end) && n > voxgig_as_double(end) - 1)
      n = voxgig_as_double(end) - 1;
    if (n == d && voxgig_is_int(v))
      return voxgig_new_int(voxgig_as_int(v));
    return floor(n) == n && fabs(n) < 0x1p53 ? voxgig_new_int((int64_t)n) : voxgig_new_double(n);
  }

  int64_t vlen = voxgig_size(v);
  bool has_start = (start != NULL && !voxgig_is_undef(start));
  bool has_end = (end != NULL && !voxgig_is_undef(end));

  int64_t s = has_start ? voxgig_as_int(start) : -1;
  int64_t e = has_end ? voxgig_as_int(end) : -1;

  if (has_end && !has_start) {
    s = 0;
    has_start = true;
  }

  if (!has_start) {
    /* No start: return as-is (deep clone for safety since canonical returns input). */
    if (voxgig_is_string(v))
      return voxgig_new_string_n(voxgig_as_string(v), voxgig_string_len(v));
    if (voxgig_is_list(v))
      return voxgig_clone(v);
    return voxgig_retain(v);
  }

  if (s < 0) {
    e = vlen + s;
    if (e < 0)
      e = 0;
    s = 0;
  } else if (has_end) {
    if (e < 0) {
      e = vlen + e;
      if (e < 0)
        e = 0;
    } else if (vlen < e) {
      e = vlen;
    }
  } else {
    e = vlen;
  }

  if (vlen < s)
    s = vlen;

  if (s >= 0 && s <= e && e <= vlen) {
    if (voxgig_is_list(v)) {
      voxgig_list* src = voxgig_as_list(v);
      if (mutate) {
        for (int64_t i = 0, j = s; j < e; i++, j++) {
          voxgig_value* old = src->items[i];
          src->items[i] = voxgig_retain(src->items[j]);
          voxgig_release(old);
        }
        for (int64_t i = (int64_t)src->len - 1; i >= e - s; i--) {
          voxgig_release(src->items[i]);
        }
        src->len = (size_t)(e - s);
        return voxgig_retain(v);
      }
      voxgig_value* out = voxgig_new_list();
      for (int64_t i = s; i < e; i++) {
        voxgig_list_push(voxgig_as_list(out), voxgig_clone(voxgig_list_get(src, (size_t)i)));
      }
      return out;
    }
    if (voxgig_is_string(v)) {
      return voxgig_new_string_n(voxgig_as_string(v) + s, (size_t)(e - s));
    }
  } else {
    if (voxgig_is_list(v)) {
      if (mutate) {
        voxgig_list_clear(voxgig_as_list(v));
        return voxgig_retain(v);
      }
      return voxgig_new_list();
    }
    if (voxgig_is_string(v)) {
      return voxgig_new_string("");
    }
  }
  return voxgig_retain(v);
}

/* ===========================================================================
 * strkey
 * ===========================================================================*/

static void cond_numstr(double d, char* buf, size_t cap);

char* voxgig_strkey(voxgig_value* key) {
  if (!key || voxgig_is_undef(key))
    return xstrdup_s("");
  int t = voxgig_typify(key);
  if (t & VOXGIG_T_STRING)
    return xstrdup_s(voxgig_as_string(key));
  if (t & VOXGIG_T_BOOLEAN)
    return xstrdup_s("");
  if (t & VOXGIG_T_NUMBER) {
    if (voxgig_is_int(key)) {
      return intstr(voxgig_as_int(key));
    }
    char num[NUMSTR_CAP];
    cond_numstr(floor(voxgig_as_double(key)), num, sizeof num);
    return xstrdup_s(num);
  }
  return xstrdup_s("");
}

/* ===========================================================================
 * keysof
 * ===========================================================================*/

static int qsort_str_cmp(const void* a, const void* b) {
  const char* sa = *(const char* const*)a;
  const char* sb = *(const char* const*)b;
  return strcmp(sa, sb);
}

voxgig_strvec voxgig_keysof(voxgig_value* val) {
  voxgig_strvec out;
  voxgig_strvec_init(&out);
  if (!voxgig_is_node(val))
    return out;
  if (voxgig_is_map(val)) {
    voxgig_map* m = voxgig_as_map(val);
    for (size_t i = 0; i < m->len; i++) {
      voxgig_strvec_push_n(&out, m->entries[i].key, m->entries[i].klen);
    }
    if (out.len > 1)
      qsort(out.data, out.len, sizeof(char*), qsort_str_cmp);
  } else {
    voxgig_list* l = voxgig_as_list(val);
    for (size_t i = 0; i < l->len; i++) {
      char* s = intstr((int64_t)i);
      voxgig_strvec_push(&out, s);
      free(s);
    }
  }
  return out;
}

/* ===========================================================================
 * getelem / getprop / haskey
 * ===========================================================================*/

voxgig_value* voxgig_getelem(voxgig_value* val, voxgig_value* key, voxgig_value* alt) {
  if (!val || voxgig_is_undef(val) || !key || voxgig_is_undef(key)) {
    return alt ? voxgig_retain(alt) : voxgig_new_undef();
  }
  if (voxgig_is_list(val)) {
    voxgig_list* l = voxgig_as_list(val);
    int64_t nk = -1;
    if (list_key(key, &nk) && nk < 0)
      nk += (int64_t)l->len;
    if (nk < 0 || nk >= (int64_t)l->len) {
      if (alt && voxgig_is_injector(alt)) {
        return alt->as.fn.fn.inj(NULL, alt, "", NULL, alt->as.fn.ud);
      }
      return alt ? voxgig_retain(alt) : voxgig_new_undef();
    }
    voxgig_value* v = voxgig_list_get(l, (size_t)nk);
    /* Group A: null at a slot counts as "no value" — same rule as getprop.
       Canonical TS getelem returns alt when the slot is null/absent. */
    if (v && !voxgig_is_undef(v) && !voxgig_is_null(v))
      return voxgig_retain(v);
    if (alt && voxgig_is_injector(alt)) {
      return alt->as.fn.fn.inj(NULL, alt, "", NULL, alt->as.fn.ud);
    }
    return alt ? voxgig_retain(alt) : voxgig_new_undef();
  }
  if (alt && voxgig_is_injector(alt)) {
    return alt->as.fn.fn.inj(NULL, alt, "", NULL, alt->as.fn.ud);
  }
  return alt ? voxgig_retain(alt) : voxgig_new_undef();
}

voxgig_value* voxgig_getprop(voxgig_value* val, voxgig_value* key, voxgig_value* alt) {
  if (!val || voxgig_is_undef(val) || !key || voxgig_is_undef(key)) {
    return alt ? voxgig_retain(alt) : voxgig_new_undef();
  }
  if (voxgig_is_map(val) && map_readkey(key)) {
    char* k = voxgig_strkey(key);
    voxgig_value* v = voxgig_map_get(voxgig_as_map(val), k);
    free(k);
    /* Group A: JSON null at the key is treated as "no value" — same rule as
       absent. Returns alt. Mirrors the canonical TS post-spec semantics. */
    if (v && !voxgig_is_undef(v) && !voxgig_is_null(v))
      return voxgig_retain(v);
    return alt ? voxgig_retain(alt) : voxgig_new_undef();
  }
  if (voxgig_is_list(val)) {
    voxgig_list* l = voxgig_as_list(val);
    int64_t nk = list_readindex(key);
    if (nk < 0 || nk >= (int64_t)l->len) {
      return alt ? voxgig_retain(alt) : voxgig_new_undef();
    }
    voxgig_value* v = voxgig_list_get(l, (size_t)nk);
    /* Group A: null at the slot also returns alt. */
    if (v && !voxgig_is_undef(v) && !voxgig_is_null(v))
      return voxgig_retain(v);
    return alt ? voxgig_retain(alt) : voxgig_new_undef();
  }
  return alt ? voxgig_retain(alt) : voxgig_new_undef();
}

bool voxgig_haskey(voxgig_value* val, voxgig_value* key) {
  voxgig_value* v = voxgig_getprop(val, key, NULL);
  /* Group A: null counts as "no value", same rule as getprop. */
  bool out = v && !voxgig_is_undef(v) && !voxgig_is_null(v);
  voxgig_release(v);
  return out;
}

/* Internal literal lookup. See header. */
voxgig_value* voxgig_lookup(voxgig_value* val, voxgig_value* key) {
  if (!val || voxgig_is_undef(val) || !key || voxgig_is_undef(key))
    return NULL;
  if (voxgig_is_map(val) && map_readkey(key)) {
    char* k = voxgig_strkey(key);
    voxgig_value* v = voxgig_map_get(voxgig_as_map(val), k);
    free(k);
    return v;
  }
  if (voxgig_is_list(val)) {
    voxgig_list* l = voxgig_as_list(val);
    int64_t nk = list_readindex(key);
    if (nk < 0 || nk >= (int64_t)l->len)
      return NULL;
    return voxgig_list_get(l, (size_t)nk);
  }
  return NULL;
}

/* ===========================================================================
 * items_v: returns list of [key, value] tuples
 * ===========================================================================*/

voxgig_value* voxgig_items_v(voxgig_value* val) {
  voxgig_value* out = voxgig_new_list();
  if (!voxgig_is_node(val))
    return out;
  voxgig_strvec keys = voxgig_keysof(val);
  for (size_t i = 0; i < keys.len; i++) {
    voxgig_value* pair = voxgig_new_list();
    voxgig_list_push(voxgig_as_list(pair), voxgig_new_string(keys.data[i]));
    voxgig_value* keyv = voxgig_new_string(keys.data[i]);
    voxgig_value* v = voxgig_getprop(val, keyv, NULL);
    voxgig_release(keyv);
    voxgig_list_push(voxgig_as_list(pair), v);
    voxgig_list_push(voxgig_as_list(out), pair);
  }
  voxgig_strvec_free(&keys);
  return out;
}

/* ===========================================================================
 * setprop / delprop
 * ===========================================================================*/

voxgig_value* voxgig_setprop(voxgig_value* parent, voxgig_value* key, voxgig_value* val) {
  if (!parent || !voxgig_iskey(key))
    return parent;
  if (voxgig_iscondensed(parent))
    return NULL;
  if (voxgig_is_map(parent)) {
    char* k = voxgig_strkey(key);
    if (val && voxgig_is_undef(val)) {
      voxgig_map_erase(voxgig_as_map(parent), k);
    } else {
      voxgig_map_set(voxgig_as_map(parent), k, val ? voxgig_retain(val) : voxgig_new_undef());
    }
    free(k);
  } else if (voxgig_is_list(parent)) {
    int64_t ki = 0;
    if (!list_key(key, &ki))
      return parent;
    voxgig_list* l = voxgig_as_list(parent);
    if (ki >= 0) {
      int64_t cap = (int64_t)l->len + 1;
      if (ki > cap - 1)
        ki = cap - 1;
      if (ki < cap) {
        voxgig_list_set(l, (size_t)ki, val ? voxgig_retain(val) : voxgig_new_undef());
      }
    } else {
      voxgig_list_insert(l, 0, val ? voxgig_retain(val) : voxgig_new_undef());
    }
  }
  return parent;
}

voxgig_value* voxgig_delprop(voxgig_value* parent, voxgig_value* key) {
  if (!parent || !voxgig_iskey(key))
    return parent;
  if (voxgig_iscondensed(parent))
    return NULL;
  if (voxgig_is_map(parent)) {
    char* k = voxgig_strkey(key);
    voxgig_map_erase(voxgig_as_map(parent), k);
    free(k);
  } else if (voxgig_is_list(parent)) {
    int64_t ki = -1;
    voxgig_list* l = voxgig_as_list(parent);
    if (list_key(key, &ki) && 0 <= ki && ki < (int64_t)l->len)
      voxgig_list_erase(l, (size_t)ki);
  }
  return parent;
}

/* ===========================================================================
 * flatten / filter
 * ===========================================================================*/

static void flatten_into(voxgig_value* out, voxgig_value* list, int depth) {
  if (!voxgig_is_list(list)) {
    voxgig_list_push(voxgig_as_list(out), voxgig_retain(list));
    return;
  }
  if (depth <= 0) {
    /* Append all items as-is (one level of flattening already exhausted). */
    voxgig_list* src = voxgig_as_list(list);
    for (size_t i = 0; i < src->len; i++) {
      voxgig_list_push(voxgig_as_list(out), voxgig_retain(src->items[i]));
    }
    return;
  }
  voxgig_list* src = voxgig_as_list(list);
  for (size_t i = 0; i < src->len; i++) {
    voxgig_value* it = src->items[i];
    if (voxgig_is_list(it)) {
      flatten_into(out, it, depth - 1);
    } else {
      voxgig_list_push(voxgig_as_list(out), voxgig_retain(it));
    }
  }
}

voxgig_value* voxgig_flatten(voxgig_value* list, voxgig_value* depth) {
  if (!voxgig_is_list(list))
    return voxgig_retain(list);
  int d = 1;
  if (depth && !voxgig_is_undef(depth)) {
    if (voxgig_is_int(depth))
      d = (int)voxgig_as_int(depth);
    else if (voxgig_is_double(depth))
      d = (int)voxgig_as_double(depth);
  }
  voxgig_value* out = voxgig_new_list();
  voxgig_list* src = voxgig_as_list(list);
  for (size_t i = 0; i < src->len; i++) {
    voxgig_value* it = src->items[i];
    if (voxgig_is_list(it) && d > 0) {
      flatten_into(out, it, d - 1);
    } else {
      voxgig_list_push(voxgig_as_list(out), voxgig_retain(it));
    }
  }
  return out;
}

voxgig_value* voxgig_filter(voxgig_value* val, voxgig_itemcheck_fn check, void* ud) {
  voxgig_value* all = voxgig_items_v(val);
  voxgig_value* out = voxgig_new_list();
  voxgig_list* l = voxgig_as_list(all);
  for (size_t i = 0; i < l->len; i++) {
    voxgig_value* pair = l->items[i];
    if (check(pair, ud)) {
      voxgig_value* v = voxgig_list_get(voxgig_as_list(pair), 1);
      voxgig_list_push(voxgig_as_list(out), voxgig_retain(v));
    }
  }
  voxgig_release(all);
  return out;
}

/* ===========================================================================
 * escre / escurl / replace
 * ===========================================================================*/

char* voxgig_escre(voxgig_value* v) {
  const char* s = "";
  if (voxgig_is_string(v))
    s = voxgig_as_string(v);
  /* Equivalent to canonical TS: replace /[.*+?^${}()|[\]\\]/g with "\\$&".
     voxgig_re_escape implements the same character set. */
  return voxgig_re_escape(s);
}

char* voxgig_escurl(voxgig_value* v) {
  const char* s = "";
  if (voxgig_is_string(v))
    s = voxgig_as_string(v);
  size_t n = strlen(s);
  char* o = (char*)malloc(n * 3 + 1);
  if (!o)
    abort();
  size_t j = 0;
  static const char hex[] = "0123456789ABCDEF";
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    /* RFC 3986 encodeURIComponent: unreserved chars: A-Z a-z 0-9 - _ . ~ ! * ' ( ) */
    if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' ||
        c == '_' || c == '.' || c == '~' || c == '!' || c == '*' || c == '\'' || c == '(' ||
        c == ')') {
      o[j++] = (char)c;
    } else {
      o[j++] = '%';
      o[j++] = hex[(c >> 4) & 0xF];
      o[j++] = hex[c & 0xF];
    }
  }
  o[j] = '\0';
  return o;
}

char* voxgig_replace_str(const char* s, const char* from, const char* to) {
  if (!s)
    s = "";
  if (!from || !*from)
    return xstrdup_s(s);
  if (!to)
    to = "";
  size_t sl = strlen(s);
  size_t fl = strlen(from);
  size_t tl = strlen(to);
  size_t cap = sl + 16;
  char* out = (char*)malloc(cap);
  if (!out)
    abort();
  size_t o = 0;
  for (size_t i = 0; i < sl;) {
    if (i + fl <= sl && memcmp(s + i, from, fl) == 0) {
      while (o + tl >= cap) {
        cap *= 2;
        out = (char*)realloc(out, cap);
        if (!out)
          abort();
      }
      memcpy(out + o, to, tl);
      o += tl;
      i += fl;
    } else {
      if (o + 1 >= cap) {
        cap *= 2;
        out = (char*)realloc(out, cap);
        if (!out)
          abort();
      }
      out[o++] = s[i++];
    }
  }
  if (o + 1 > cap) {
    cap = o + 1;
    out = (char*)realloc(out, cap);
    if (!out)
      abort();
  }
  out[o] = '\0';
  return out;
}

/* ===========================================================================
 * stringify / jsonify / pathify / pad
 * ===========================================================================*/

static void sb_append(char** buf, size_t* len, size_t* cap, const char* s, size_t n) {
  if (*len + n + 1 > *cap) {
    size_t nc = *cap == 0 ? 64 : *cap;
    while (nc < *len + n + 1)
      nc *= 2;
    char* nb = (char*)realloc(*buf, nc);
    if (!nb)
      abort();
    *buf = nb;
    *cap = nc;
  }
  memcpy(*buf + *len, s, n);
  *len += n;
  (*buf)[*len] = '\0';
}

static void sb_append_str(char** buf, size_t* len, size_t* cap, const char* s) {
  sb_append(buf, len, cap, s, strlen(s));
}

/* Sort keys for "stringify": canonical orders map keys by insertion (so stable). */
static void stringify_inner(voxgig_value* v, char** buf, size_t* len, size_t* cap, bool top);

static void escape_json_str(const char* s, size_t n, char** buf, size_t* len, size_t* cap) {
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c == '"' || c == '\\') {
      char esc[2] = {'\\', (char)c};
      sb_append(buf, len, cap, esc, 2);
    } else if (c == '\n') {
      sb_append(buf, len, cap, "\\n", 2);
    } else if (c == '\r') {
      sb_append(buf, len, cap, "\\r", 2);
    } else if (c == '\t') {
      sb_append(buf, len, cap, "\\t", 2);
    } else if (c == '\b') {
      sb_append(buf, len, cap, "\\b", 2);
    } else if (c == '\f') {
      sb_append(buf, len, cap, "\\f", 2);
    } else if (c < 0x20) {
      char tmp[8];
      snprintf(tmp, sizeof(tmp), "\\u%04x", c);
      sb_append_str(buf, len, cap, tmp);
    } else {
      sb_append(buf, len, cap, (const char*)&c, 1);
    }
  }
}

static void stringify_inner(voxgig_value* v, char** buf, size_t* len, size_t* cap, bool top) {
  if (!v || voxgig_is_undef(v)) {
    if (top)
      sb_append_str(buf, len, cap, "");
    else
      sb_append_str(buf, len, cap, "null");
    return;
  }
  if (voxgig_is_null(v)) {
    sb_append_str(buf, len, cap, "null");
    return;
  }
  if (voxgig_is_bool(v)) {
    sb_append_str(buf, len, cap, voxgig_as_bool(v) ? "true" : "false");
    return;
  }
  if (voxgig_is_int(v)) {
    char tmp[32];
    snprintf(tmp, sizeof(tmp), "%lld", (long long)voxgig_as_int(v));
    sb_append_str(buf, len, cap, tmp);
    return;
  }
  if (voxgig_is_double(v)) {
    char num[NUMSTR_CAP];
    doublestr(voxgig_as_double(v), num);
    sb_append_str(buf, len, cap, num);
    return;
  }
  if (voxgig_is_string(v)) {
    /* In TS stringify, JSON.stringify then remove all quotes. */
    sb_append(buf, len, cap, "\"", 1);
    escape_json_str(voxgig_as_string(v), voxgig_string_len(v), buf, len, cap);
    sb_append(buf, len, cap, "\"", 1);
    return;
  }
  if (voxgig_is_list(v)) {
    sb_append_str(buf, len, cap, "[");
    voxgig_list* l = voxgig_as_list(v);
    for (size_t i = 0; i < l->len; i++) {
      if (i > 0)
        sb_append_str(buf, len, cap, ",");
      stringify_inner(l->items[i], buf, len, cap, false);
    }
    sb_append_str(buf, len, cap, "]");
    return;
  }
  if (voxgig_is_map(v)) {
    sb_append_str(buf, len, cap, "{");
    voxgig_map* m = voxgig_as_map(v);
    /* In TS stringify, map keys are visited via items() which yields sorted keys. */
    /* Build sorted index. */
    size_t* idx = (size_t*)malloc(m->len * sizeof(size_t) + 1);
    if (!idx)
      abort();
    for (size_t i = 0; i < m->len; i++)
      idx[i] = i;
    /* Sort by key. */
    for (size_t i = 1; i < m->len; i++) {
      size_t j = i;
      while (j > 0 && strcmp(m->entries[idx[j - 1]].key, m->entries[idx[j]].key) > 0) {
        size_t t = idx[j - 1];
        idx[j - 1] = idx[j];
        idx[j] = t;
        j--;
      }
    }
    for (size_t i = 0; i < m->len; i++) {
      if (i > 0)
        sb_append_str(buf, len, cap, ",");
      sb_append(buf, len, cap, "\"", 1);
      escape_json_str(m->entries[idx[i]].key, m->entries[idx[i]].klen, buf, len, cap);
      sb_append_str(buf, len, cap, "\":");
      stringify_inner(m->entries[idx[i]].value, buf, len, cap, false);
    }
    free(idx);
    sb_append_str(buf, len, cap, "}");
    return;
  }
  if (voxgig_is_sentinel(v)) {
    char tmp[48];
    snprintf(tmp, sizeof(tmp), "{\"`$%s`\":true}", voxgig_as_sentinel(v)->name);
    sb_append_str(buf, len, cap, tmp);
    return;
  }
  if (voxgig_is_func(v)) {
    sb_append_str(buf, len, cap, "\"<function>\"");
    return;
  }
  sb_append_str(buf, len, cap, "null");
}

char* voxgig_stringify(voxgig_value* val, int maxlen) {
  if (!val || voxgig_is_undef(val))
    return xstrdup_s("");
  char* buf = NULL;
  size_t len = 0, cap = 0;

  if (voxgig_is_string(val)) {
    sb_append(&buf, &len, &cap, voxgig_as_string(val), voxgig_string_len(val));
  } else {
    stringify_inner(val, &buf, &len, &cap, true);
    /* Remove all double quotes. */
    size_t w = 0;
    for (size_t r = 0; r < len; r++) {
      if (buf[r] != '"')
        buf[w++] = buf[r];
    }
    buf[w] = '\0';
    len = w;
  }

  if (maxlen >= 0 && (int64_t)len > (int64_t)maxlen) {
    if (maxlen >= 3) {
      memcpy(buf + maxlen - 3, "...", 3);
      buf[maxlen] = '\0';
    } else {
      buf[maxlen] = '\0';
    }
  }
  if (!buf)
    buf = xstrdup_s("");
  return buf;
}

/* jsonify: emit standard JSON. */
static void jsonify_inner(voxgig_value* v, char** buf, size_t* len, size_t* cap, int indent,
                          int depth) {
  if (!v || voxgig_is_undef(v) || voxgig_is_null(v)) {
    sb_append_str(buf, len, cap, "null");
    return;
  }
  if (voxgig_is_bool(v)) {
    sb_append_str(buf, len, cap, voxgig_as_bool(v) ? "true" : "false");
    return;
  }
  if (voxgig_is_int(v)) {
    char tmp[32];
    snprintf(tmp, sizeof(tmp), "%lld", (long long)voxgig_as_int(v));
    sb_append_str(buf, len, cap, tmp);
    return;
  }
  if (voxgig_is_double(v)) {
    char num[NUMSTR_CAP];
    doublestr(voxgig_as_double(v), num);
    sb_append_str(buf, len, cap, num);
    return;
  }
  if (voxgig_is_string(v)) {
    sb_append(buf, len, cap, "\"", 1);
    escape_json_str(voxgig_as_string(v), voxgig_string_len(v), buf, len, cap);
    sb_append(buf, len, cap, "\"", 1);
    return;
  }
  if (voxgig_is_list(v)) {
    voxgig_list* l = voxgig_as_list(v);
    if (l->len == 0) {
      sb_append_str(buf, len, cap, "[]");
      return;
    }
    sb_append_str(buf, len, cap, "[");
    for (size_t i = 0; i < l->len; i++) {
      if (i > 0)
        sb_append_str(buf, len, cap, ",");
      if (indent > 0) {
        sb_append_str(buf, len, cap, "\n");
        for (int j = 0; j < (depth + 1) * indent; j++)
          sb_append_str(buf, len, cap, " ");
      }
      jsonify_inner(l->items[i], buf, len, cap, indent, depth + 1);
    }
    if (indent > 0) {
      sb_append_str(buf, len, cap, "\n");
      for (int j = 0; j < depth * indent; j++)
        sb_append_str(buf, len, cap, " ");
    }
    sb_append_str(buf, len, cap, "]");
    return;
  }
  if (voxgig_is_map(v)) {
    voxgig_map* m = voxgig_as_map(v);
    if (m->len == 0) {
      sb_append_str(buf, len, cap, "{}");
      return;
    }
    sb_append_str(buf, len, cap, "{");
    for (size_t i = 0; i < m->len; i++) {
      if (i > 0)
        sb_append_str(buf, len, cap, ",");
      if (indent > 0) {
        sb_append_str(buf, len, cap, "\n");
        for (int j = 0; j < (depth + 1) * indent; j++)
          sb_append_str(buf, len, cap, " ");
      }
      sb_append(buf, len, cap, "\"", 1);
      escape_json_str(m->entries[i].key, m->entries[i].klen, buf, len, cap);
      sb_append_str(buf, len, cap, indent > 0 ? "\": " : "\":");
      jsonify_inner(m->entries[i].value, buf, len, cap, indent, depth + 1);
    }
    if (indent > 0) {
      sb_append_str(buf, len, cap, "\n");
      for (int j = 0; j < depth * indent; j++)
        sb_append_str(buf, len, cap, " ");
    }
    sb_append_str(buf, len, cap, "}");
    return;
  }
  sb_append_str(buf, len, cap, "null");
}

char* voxgig_jsonify(voxgig_value* val, voxgig_value* flags) {
  if (!val || voxgig_is_undef(val) || voxgig_is_null(val))
    return xstrdup_s("null");
  int indent = 2;
  int offset = 0;
  if (flags && voxgig_is_map(flags)) {
    voxgig_value* iv = voxgig_map_get(voxgig_as_map(flags), "indent");
    if (voxgig_is_int(iv))
      indent = (int)voxgig_as_int(iv);
    else if (voxgig_is_double(iv))
      indent = (int)voxgig_as_double(iv);
    voxgig_value* ov = voxgig_map_get(voxgig_as_map(flags), "offset");
    if (voxgig_is_int(ov))
      offset = (int)voxgig_as_int(ov);
    else if (voxgig_is_double(ov))
      offset = (int)voxgig_as_double(ov);
  }
  char* buf = NULL;
  size_t len = 0, cap = 0;
  jsonify_inner(val, &buf, &len, &cap, indent, 0);
  if (offset > 0) {
    /* Re-indent: find first newline, prepend "{" + "\n" and pad subsequent lines by offset. */
    /* The first brace is on the same line as the assignment, so it's not offset. */
    char* nb = NULL;
    size_t nlen = 0, ncap = 0;
    sb_append_str(&nb, &nlen, &ncap, "{\n");
    bool first_line = true;
    size_t i = 0;
    while (i < len) {
      size_t lstart = i;
      while (i < len && buf[i] != '\n')
        i++;
      size_t llen = i - lstart;
      if (first_line) {
        /* Skip the first '{' line. */
        first_line = false;
      } else {
        /* Pad with offset spaces. */
        for (int j = 0; j < offset; j++)
          sb_append_str(&nb, &nlen, &ncap, " ");
        sb_append(&nb, &nlen, &ncap, buf + lstart, llen);
        sb_append_str(&nb, &nlen, &ncap, "\n");
      }
      if (i < len)
        i++;
    }
    free(buf);
    /* Strip trailing newline. */
    if (nlen > 0 && nb[nlen - 1] == '\n')
      nb[--nlen] = '\0';
    buf = nb;
  }
  if (!buf)
    return xstrdup_s("null");
  return buf;
}

char* voxgig_pad(voxgig_value* str, voxgig_value* padding, voxgig_value* padchar) {
  char* s;
  if (voxgig_is_string(str))
    s = xstrdup_s(voxgig_as_string(str));
  else
    s = voxgig_stringify(str, -1);
  int p = 44;
  if (padding && !voxgig_is_undef(padding)) {
    if (voxgig_is_int(padding))
      p = (int)voxgig_as_int(padding);
    else if (voxgig_is_double(padding))
      p = (int)voxgig_as_double(padding);
  }
  char pc = ' ';
  if (voxgig_is_string(padchar) && voxgig_string_len(padchar) > 0)
    pc = voxgig_as_string(padchar)[0];
  size_t slen = strlen(s);
  if (p < 0) {
    /* Left pad. */
    int width = -p;
    if (slen >= (size_t)width)
      return s;
    size_t pad = width - slen;
    char* o = (char*)malloc(width + 1);
    if (!o)
      abort();
    memset(o, pc, pad);
    memcpy(o + pad, s, slen);
    o[width] = '\0';
    free(s);
    return o;
  } else {
    /* Right pad. */
    if (slen >= (size_t)p)
      return s;
    char* o = (char*)realloc(s, p + 1);
    if (!o)
      abort();
    memset(o + slen, pc, p - slen);
    o[p] = '\0';
    return o;
  }
}

char* voxgig_pathify(voxgig_value* val, int startin, int endin) {
  /* Determine path: list, string, or number. */
  voxgig_value* path = NULL;
  bool path_owned = false;
  if (voxgig_is_list(val)) {
    path = val;
  } else if (voxgig_is_string(val)) {
    path = voxgig_new_list();
    path_owned = true;
    voxgig_list_push(voxgig_as_list(path), voxgig_retain(val));
  } else if (voxgig_is_number(val)) {
    path = voxgig_new_list();
    path_owned = true;
    voxgig_list_push(voxgig_as_list(path), voxgig_retain(val));
  }

  int start = startin < 0 ? 0 : startin;
  int end = endin < 0 ? 0 : endin;

  char* out = NULL;
  if (path && voxgig_is_list(path)) {
    voxgig_list* l = voxgig_as_list(path);
    int64_t plen = (int64_t)l->len;
    /* path = slice(path, start, path.length - end) */
    int64_t s = start;
    int64_t e = plen - end;
    if (s < 0)
      s = 0;
    if (e > plen)
      e = plen;
    if (e <= s) {
      out = xstrdup_s("<root>");
    } else {
      /* Build dotted joined string. */
      char* buf = NULL;
      size_t len = 0, cap = 0;
      bool first = true;
      for (int64_t i = s; i < e; i++) {
        voxgig_value* p = voxgig_list_get(l, (size_t)i);
        if (!voxgig_iskey(p))
          continue;
        char* part;
        if (voxgig_is_number(p)) {
          part = voxgig_strkey(p);
        } else {
          /* Remove dots from string. */
          const char* ps = voxgig_as_string(p);
          size_t pn = voxgig_string_len(p);
          char* tmp = (char*)malloc(pn + 1);
          if (!tmp)
            abort();
          size_t w = 0;
          for (size_t k = 0; k < pn; k++) {
            if (ps[k] != '.')
              tmp[w++] = ps[k];
          }
          tmp[w] = '\0';
          part = tmp;
        }
        if (!first)
          sb_append_str(&buf, &len, &cap, ".");
        sb_append_str(&buf, &len, &cap, part);
        first = false;
        free(part);
      }
      if (!buf)
        out = xstrdup_s("");
      else
        out = buf;
    }
  }

  if (!out) {
    char* s;
    if (voxgig_is_undef(val))
      s = xstrdup_s("");
    else {
      char* tmp = voxgig_stringify(val, 47);
      size_t ln = strlen(tmp) + 32;
      s = (char*)malloc(ln);
      snprintf(s, ln, ":%s", tmp);
      free(tmp);
    }
    char* full = (char*)malloc(strlen(s) + 32);
    snprintf(full, strlen(s) + 32, "<unknown-path%s>", s);
    free(s);
    out = full;
  }

  if (path_owned)
    voxgig_release(path);
  return out;
}

/* ===========================================================================
 * join
 * ===========================================================================*/

char* voxgig_join_v(voxgig_value* arr, voxgig_value* sep, voxgig_value* url) {
  const char* sepstr = ",";
  if (voxgig_is_string(sep))
    sepstr = voxgig_as_string(sep);
  bool url_mode = voxgig_is_bool(url) && voxgig_as_bool(url);
  size_t seplen = strlen(sepstr);

  if (!voxgig_is_list(arr))
    return xstrdup_s("");
  voxgig_list* l = voxgig_as_list(arr);
  /* Collect string entries (filter out non-string and empty). */
  size_t* keepi = (size_t*)malloc(sizeof(size_t) * (l->len + 1));
  size_t nkeep = 0;
  for (size_t i = 0; i < l->len; i++) {
    if (voxgig_is_string(l->items[i]) && voxgig_string_len(l->items[i]) > 0) {
      keepi[nkeep++] = i;
    }
  }
  /* Now process each. */
  char* result = NULL;
  size_t rlen = 0, rcap = 0;
  bool first = true;
  for (size_t k = 0; k < nkeep; k++) {
    size_t i = keepi[k];
    const char* sin = voxgig_as_string(l->items[i]);
    size_t inlen = voxgig_string_len(l->items[i]);
    char* s = xstrndup_s(sin, inlen);
    /* Apply sep-trimming rules. */
    if (seplen == 1) {
      char sc = sepstr[0];
      bool early_return = false;
      /* URL mode at index 0: strip trailing sep then EARLY-RETURN. */
      if (url_mode && i == 0) {
        size_t sl = strlen(s);
        while (sl > 0 && s[sl - 1] == sc)
          s[--sl] = '\0';
        early_return = true;
      } else {
        if (i > 0) {
          /* Strip leading sep. */
          size_t st = 0;
          size_t sl = strlen(s);
          while (st < sl && s[st] == sc)
            st++;
          if (st > 0) {
            memmove(s, s + st, sl - st + 1);
          }
        }
        if (i < l->len - 1 || !url_mode) {
          size_t sl = strlen(s);
          while (sl > 0 && s[sl - 1] == sc)
            s[--sl] = '\0';
        }
      }
      if (!early_return) {
        /* Merge each run of the separator between two other characters. */
        size_t sl = strlen(s);
        char* tmp = (char*)malloc(sl + 1);
        size_t w = 0;
        for (size_t p = 0; p < sl; p++) {
          if (p > 0 && p < sl - 1 && s[p] == sc && s[p - 1] != sc) {
            size_t q = p + 1;
            while (q < sl && s[q] == sc)
              q++;
            if (q < sl && q > p + 1 && s[q] != sc) {
              tmp[w++] = sc;
              p = q - 1;
              continue;
            }
          }
          tmp[w++] = s[p];
        }
        tmp[w] = '\0';
        free(s);
        s = tmp;
      }
    }
    if (strlen(s) > 0) {
      if (!first)
        sb_append(&result, &rlen, &rcap, sepstr, seplen);
      sb_append_str(&result, &rlen, &rcap, s);
      first = false;
    }
    free(s);
  }
  free(keepi);
  if (!result)
    return xstrdup_s("");
  return result;
}

/* ===========================================================================
 * jm / jt builders
 * ===========================================================================*/

voxgig_value* voxgig_jm_va(int n, voxgig_value** kv) {
  voxgig_value* o = voxgig_new_map();
  for (int i = 0; i < n; i += 2) {
    voxgig_value* k = (i < n) ? kv[i] : NULL;
    voxgig_value* v = (i + 1 < n) ? kv[i + 1] : NULL;
    char buf[32];
    char* key;
    if (voxgig_is_string(k)) {
      key = xstrdup_s(voxgig_as_string(k));
    } else if (k) {
      key = voxgig_stringify(k, -1);
    } else {
      snprintf(buf, sizeof(buf), "$KEY%d", i);
      key = xstrdup_s(buf);
    }
    voxgig_map_set(voxgig_as_map(o), key, v ? voxgig_retain(v) : voxgig_new_null());
    free(key);
  }
  return o;
}

voxgig_value* voxgig_jt_va(int n, voxgig_value** v) {
  voxgig_value* a = voxgig_new_list();
  for (int i = 0; i < n; i++) {
    voxgig_list_push(voxgig_as_list(a), v[i] ? voxgig_retain(v[i]) : voxgig_new_null());
  }
  return a;
}

/* ===========================================================================
 * walk
 * ===========================================================================*/

typedef struct walk_state {
  voxgig_walkapply_fn before;
  voxgig_walkapply_fn after;
  int maxdepth;
  void* ud;
} walk_state;

/* path_stack: a voxgig_value list of strings; reused/mutated for child calls (per-depth pool). */

static voxgig_value* walk_rec(walk_state* st, voxgig_value* val, voxgig_value* key,
                              voxgig_value* parent, voxgig_value* path) {
  int depth = (int)voxgig_list_len(voxgig_as_list(path));
  voxgig_value* out = val ? voxgig_retain(val) : voxgig_new_undef();
  if (st->before) {
    voxgig_value* nval = st->before(key, out, parent, path, st->ud);
    /* Callback returns a new owned ref; release the prior one unconditionally. */
    voxgig_release(out);
    out = nval;
  }

  int maxd = st->maxdepth;
  if (maxd == 0 || (maxd > 0 && maxd <= depth)) {
    return out;
  }

  if (voxgig_is_node(out)) {
    /* Build child key list (sorted as keysof returns). */
    voxgig_strvec keys = voxgig_keysof(out);
    /* Path push placeholder. */
    voxgig_list_push(voxgig_as_list(path), voxgig_new_string(""));
    for (size_t i = 0; i < keys.len; i++) {
      /* Set path[depth] = key. */
      voxgig_release(voxgig_list_get(voxgig_as_list(path), (size_t)depth));
      voxgig_as_list(path)->items[depth] = voxgig_new_string(keys.data[i]);

      voxgig_value* ckey;
      if (voxgig_is_list(out)) {
        ckey = voxgig_new_int((int64_t)i);
      } else {
        ckey = voxgig_new_string(keys.data[i]);
      }
      voxgig_value* ckeyv = voxgig_new_string(keys.data[i]);
      voxgig_value* cp = voxgig_lookup(out, ckeyv);
      voxgig_value* child = cp ? voxgig_retain(cp) : voxgig_new_undef();
      voxgig_release(ckeyv);

      voxgig_value* nchild = walk_rec(st, child, ckey, out, path);
      voxgig_release(child);
      voxgig_setprop(out, ckey, nchild);
      voxgig_release(nchild);
      voxgig_release(ckey);
    }
    /* Path pop. */
    voxgig_release(voxgig_list_get(voxgig_as_list(path), (size_t)depth));
    voxgig_as_list(path)->len--;
    voxgig_strvec_free(&keys);
  }

  if (st->after) {
    voxgig_value* nval = st->after(key, out, parent, path, st->ud);
    voxgig_release(out);
    out = nval;
  }
  return out;
}

voxgig_value* voxgig_walk(voxgig_value* val, voxgig_walkapply_fn before, voxgig_walkapply_fn after,
                          int maxdepth, void* ud) {
  walk_state st;
  st.before = before;
  st.after = after;
  st.maxdepth = (maxdepth >= 0 || maxdepth == INT_MAX) ? maxdepth : VOXGIG_MAXDEPTH;
  if (maxdepth < 0 && maxdepth != INT_MAX)
    st.maxdepth = VOXGIG_MAXDEPTH;
  st.ud = ud;
  voxgig_value* path = voxgig_new_list();
  voxgig_value* undef = voxgig_new_undef();
  voxgig_value* out = walk_rec(&st, val, undef, NULL, path);
  voxgig_release(undef);
  voxgig_release(path);
  return out;
}

/* ===========================================================================
 * merge
 * ===========================================================================*/

typedef struct merge_state {
  voxgig_value* cur_stack; /* list */
  voxgig_value* dst_stack; /* list */
  int maxdepth;
} merge_state;

static voxgig_value* merge_before(voxgig_value* key, voxgig_value* val, voxgig_value* parent,
                                  voxgig_value* path, void* ud) {
  (void)parent;
  merge_state* st = (merge_state*)ud;
  int pI = (int)voxgig_list_len(voxgig_as_list(path));

  if (st->maxdepth <= pI) {
    /* setprop(cur[pI-1], key, val) */
    voxgig_value* target = voxgig_list_get(voxgig_as_list(st->cur_stack), pI - 1);
    if (target)
      voxgig_setprop(target, key, val);
    return val ? voxgig_retain(val) : voxgig_new_undef();
  }

  if (!voxgig_is_node(val)) {
    /* cur[pI] = val */
    voxgig_list_set(voxgig_as_list(st->cur_stack), (size_t)pI,
                    val ? voxgig_retain(val) : voxgig_new_undef());
    return val ? voxgig_retain(val) : voxgig_new_undef();
  }

  /* dst[pI] = pI>0 ? getprop(dst[pI-1], key) : dst[pI]; */
  voxgig_value* tval = NULL;
  if (pI > 0) {
    voxgig_value* dp = voxgig_list_get(voxgig_as_list(st->dst_stack), (size_t)(pI - 1));
    tval = dp ? voxgig_getprop(dp, key, NULL) : voxgig_new_undef();
  } else {
    tval = voxgig_retain(voxgig_list_get(voxgig_as_list(st->dst_stack), (size_t)pI));
  }
  /* dst[pI] = tval */
  voxgig_list_set(voxgig_as_list(st->dst_stack), (size_t)pI, voxgig_retain(tval));

  int tvt = voxgig_typify(tval);
  int valt = voxgig_typify(val);

  if (tvt == valt) {
    voxgig_list_set(voxgig_as_list(st->cur_stack), (size_t)pI, voxgig_retain(tval));
    voxgig_release(tval);
    return val ? voxgig_retain(val) : voxgig_new_undef();
  }
  voxgig_release(tval);
  if (!(VOXGIG_T_INSTANCE & valt)) {
    /* Otherwise the override wins: a plain node is copied, taking nothing
       from the destination, so no later merge writes into it. */
    voxgig_value* nc = voxgig_is_list(val) ? voxgig_new_list() : voxgig_new_map();
    voxgig_list_set(voxgig_as_list(st->cur_stack), (size_t)pI, nc);
    voxgig_list_set(voxgig_as_list(st->dst_stack), (size_t)pI, voxgig_new_undef());
    return val ? voxgig_retain(val) : voxgig_new_undef();
  }
  /* A class instance is kept as is, so there is nothing to descend. */
  voxgig_list_set(voxgig_as_list(st->cur_stack), (size_t)pI, voxgig_retain(val));
  return voxgig_new_undef();
}

static voxgig_value* merge_after(voxgig_value* key, voxgig_value* val, voxgig_value* parent,
                                 voxgig_value* path, void* ud) {
  merge_state* st = (merge_state*)ud;
  int cI = (int)voxgig_list_len(voxgig_as_list(path));
  voxgig_value* target = voxgig_list_get(voxgig_as_list(st->cur_stack), (size_t)(cI - 1));
  voxgig_value* value = voxgig_list_get(voxgig_as_list(st->cur_stack), (size_t)cI);
  if (target)
    voxgig_setprop(target, key, value);
  /* walk writes this back into the override, so below the root it is the
     override's own child, leaving the override unchanged. */
  voxgig_value* own = 0 < cI ? voxgig_lookup(parent, key) : val;
  return own ? voxgig_retain(own) : voxgig_new_undef();
}

voxgig_value* voxgig_merge(voxgig_value* val, int maxdepth) {
  /* slice(maxdepth ?? MAXDEPTH, 0) — TS numeric slice clamps below 0. */
  int md = maxdepth;
  if (md < 0)
    md = 0;
  if (md > VOXGIG_MAXDEPTH)
    md = VOXGIG_MAXDEPTH;

  if (!voxgig_is_list(val))
    return val ? voxgig_retain(val) : voxgig_new_undef();
  voxgig_list* l = voxgig_as_list(val);
  size_t n = l->len;
  if (n == 0)
    return voxgig_new_undef();
  if (n == 1)
    return voxgig_retain(l->items[0]);

  voxgig_value* out = voxgig_list_get(l, 0);
  out = out ? voxgig_retain(out) : voxgig_new_map();

  for (size_t oI = 1; oI < n; oI++) {
    voxgig_value* obj = l->items[oI];
    if (!voxgig_is_node(obj)) {
      voxgig_release(out);
      out = obj ? voxgig_retain(obj) : voxgig_new_undef();
    } else {
      merge_state st;
      st.cur_stack = voxgig_new_list();
      st.dst_stack = voxgig_new_list();
      voxgig_list_push(voxgig_as_list(st.cur_stack), voxgig_retain(out));
      voxgig_list_push(voxgig_as_list(st.dst_stack), voxgig_retain(out));
      st.maxdepth = md;

      voxgig_value* walked = voxgig_walk(obj, merge_before, merge_after, md, &st);
      /* out = walk(obj, before, after, maxdepth) — TS reassigns. The walk
         callbacks update cur[0]; we use cur[0] as the new out. */
      voxgig_value* newcur = voxgig_list_get(voxgig_as_list(st.cur_stack), 0);
      if (newcur) {
        voxgig_release(out);
        out = voxgig_retain(newcur);
      }
      voxgig_release(walked);
      voxgig_release(st.cur_stack);
      voxgig_release(st.dst_stack);
    }
  }

  if (md == 0) {
    voxgig_value* last = voxgig_list_get(l, n - 1);
    voxgig_release(out);
    if (voxgig_is_list(last))
      out = voxgig_new_list();
    else if (voxgig_is_map(last))
      out = voxgig_new_map();
    else
      out = last ? voxgig_retain(last) : voxgig_new_undef();
  }
  return out;
}

/* ===========================================================================
 * condense / expand / iscondensed / condenseview
 * ===========================================================================*/

#define CONDENSE_VERSION 1

enum {
  CONDENSE_MAP = 0,
  CONDENSE_LIST = 1,
  CONDENSE_STR = 2,
  CONDENSE_NUM = 3,
  CONDENSE_TRUE = 4,
  CONDENSE_FALSE = 5,
  CONDENSE_NULL = 6
};

static const char* const S_condense = "$condense";
static const char* const S_condsym = "sym";
static const char* const S_condnode = "node";
static const char* const S_condroot = "root";
static const char* const S_IMMUTABLE =
    "struct: condensed structures are immutable - expand() first, then modify the copy";

/* The integer a number holds: false for anything else, a fraction included. */
static bool cond_int(const voxgig_value* v, int64_t* out) {
  if (voxgig_is_int(v)) {
    *out = voxgig_as_int(v);
    return true;
  }
  double d = voxgig_as_double(v);
  if (voxgig_is_double(v) && floor(d) == d && -0x1p63 <= d && d < 0x1p63) {
    *out = (int64_t)d;
    return true;
  }
  return false;
}

/* An index read from the format, or -1 when the value cannot be one. */
static int64_t cond_idx(const voxgig_value* v) {
  int64_t i = -1;
  return cond_int(v, &i) ? i : -1;
}

static voxgig_value* cond_field(const voxgig_value* cond, const char* name) {
  return voxgig_is_map(cond) ? voxgig_map_get(voxgig_as_map(cond), name) : NULL;
}

static int64_t cond_root(const voxgig_value* cond) {
  return cond_idx(cond_field(cond, S_condroot));
}

/* Node idx's encoding; NULL when it is absent or null. */
static voxgig_value* cond_enc(const voxgig_value* cond, int64_t idx) {
  voxgig_list* node = voxgig_as_list(cond_field(cond, S_condnode));
  if (!node || idx < 0 || (uint64_t)idx >= node->len)
    return NULL;
  voxgig_value* enc = node->items[idx];
  return voxgig_is_undef(enc) || voxgig_is_null(enc) ? NULL : enc;
}

static int64_t cond_kind(const voxgig_list* el) {
  return el && 0 < el->len ? cond_idx(el->items[0]) : -1;
}

/* sym[id], borrowed; NULL when id does not index sym. */
static voxgig_value* cond_sym(const voxgig_value* cond, const voxgig_value* id) {
  voxgig_list* sym = voxgig_as_list(cond_field(cond, S_condsym));
  int64_t i = cond_idx(id);
  return sym && 0 <= i && (uint64_t)i < sym->len ? sym->items[i] : NULL;
}

/* Code-point order, which in UTF-8 is byte order. */
static int cond_cmp(const char* a, size_t an, const char* b, size_t bn) {
  int c = memcmp(a, b, an < bn ? an : bn);
  return 0 != c ? c : (an > bn) - (an < bn);
}

static void cond_numstr(double d, char* buf, size_t cap) {
  if (isnan(d)) {
    snprintf(buf, cap, "NaN");
  } else if (isinf(d)) {
    snprintf(buf, cap, "%s", d < 0 ? "-Infinity" : "Infinity");
  } else {
    doublestr(d, buf);
  }
}

/* JS `'' + v`, appended. */
static void cond_str(const voxgig_value* v, char** buf, size_t* len, size_t* cap) {
  char num[40];
  if (voxgig_is_string(v)) {
    sb_append(buf, len, cap, voxgig_as_string(v), voxgig_string_len(v));
  } else if (voxgig_is_int(v)) {
    snprintf(num, sizeof num, "%lld", (long long)voxgig_as_int(v));
    sb_append_str(buf, len, cap, num);
  } else if (voxgig_is_double(v)) {
    cond_numstr(voxgig_as_double(v), num, sizeof num);
    sb_append_str(buf, len, cap, num);
  } else if (voxgig_is_bool(v)) {
    sb_append_str(buf, len, cap, voxgig_as_bool(v) ? "true" : "false");
  } else if (voxgig_is_null(v)) {
    sb_append_str(buf, len, cap, "null");
  } else if (voxgig_is_undef(v)) {
    sb_append_str(buf, len, cap, "undefined");
  } else if (voxgig_is_list(v)) {
    voxgig_list* l = voxgig_as_list(v);
    for (size_t i = 0; i < l->len; i++) {
      if (0 < i)
        sb_append(buf, len, cap, ",", 1);
      if (!voxgig_is_undef(l->items[i]) && !voxgig_is_null(l->items[i]))
        cond_str(l->items[i], buf, len, cap);
    }
  } else {
    sb_append_str(buf, len, cap, "[object Object]");
  }
}

/* Caller frees. */
static char* cond_strof(const voxgig_value* v, size_t* n) {
  char* buf = NULL;
  size_t len = 0;
  size_t cap = 0;
  sb_append(&buf, &len, &cap, "", 0);
  cond_str(v, &buf, &len, &cap);
  *n = len;
  return buf;
}

/* sym[id] as a map key: borrowed when it is a string, else its string form in *tmp. */
static const char* cond_keyname(const voxgig_value* cond, const voxgig_value* id, size_t* n,
                                char** tmp) {
  voxgig_value* s = cond_sym(cond, id);
  *tmp = NULL;
  if (voxgig_is_string(s)) {
    *n = voxgig_string_len(s);
    return voxgig_as_string(s);
  }
  *tmp = cond_strof(s, n);
  return *tmp;
}

static int64_t cond_symid(const voxgig_value* cond, const char* key, size_t klen) {
  voxgig_list* sym = voxgig_as_list(cond_field(cond, S_condsym));
  if (!sym)
    return -1;
  int64_t lo = 0;
  int64_t hi = (int64_t)sym->len - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    voxgig_value* s = sym->items[mid];
    int c = cond_cmp(voxgig_as_string(s), voxgig_string_len(s), key, klen);
    if (0 == c)
      return mid;
    if (0 > c)
      lo = mid + 1;
    else
      hi = mid - 1;
  }
  return -1;
}

/* The node index of key inside node idx, or -1. Touches only this node. */
static int64_t cond_child(const voxgig_value* cond, int64_t idx, const char* key, size_t klen) {
  voxgig_list* el = voxgig_as_list(cond_enc(cond, idx));
  int64_t kind = cond_kind(el);

  if (CONDENSE_MAP == kind) {
    int64_t symid = cond_symid(cond, key, klen);
    int64_t lo = 0;
    int64_t hi = ((int64_t)el->len - 1) / 2 - 1;
    while (0 <= symid && lo <= hi) {
      int64_t mid = (lo + hi) / 2;
      int64_t k = cond_idx(el->items[1 + mid * 2]);
      if (k == symid)
        return cond_idx(el->items[2 + mid * 2]);
      if (k < symid)
        lo = mid + 1;
      else
        hi = mid - 1;
    }
    return -1;
  }

  if (CONDENSE_LIST == kind) {
    int64_t i = -1;
    return canon_listindex(key, klen, &i) && 0 <= i && i < (int64_t)el->len - 1
               ? cond_idx(el->items[1 + i])
               : -1;
  }

  return -1;
}

/* Walk a path from node idx: the node index reached, or -1. */
static int64_t cond_resolve(const voxgig_value* cond, int64_t idx, const voxgig_value* path) {
  int64_t at = idx;

  if (voxgig_is_list(path)) {
    voxgig_list* parts = voxgig_as_list(path);
    for (size_t i = 0; i < parts->len; i++) {
      voxgig_value* part = parts->items[i];
      if (0 > at)
        return -1;
      if (voxgig_is_string(part)) {
        if (0 < voxgig_string_len(part))
          at = cond_child(cond, at, voxgig_as_string(part), voxgig_string_len(part));
      } else if (voxgig_is_number(part)) {
        size_t n = 0;
        char* s = cond_strof(part, &n);
        at = cond_child(cond, at, s, n);
        free(s);
      } else {
        return -1;
      }
    }
  } else if (voxgig_is_string(path)) {
    const char* s = voxgig_as_string(path);
    size_t n = voxgig_string_len(path);
    size_t from = 0;
    for (size_t j = 0; 0 < n && j <= n; j++) {
      if (j < n && '.' != s[j])
        continue;
      if (0 > at)
        return -1;
      if (from < j)
        at = cond_child(cond, at, s + from, j - from);
      from = j + 1;
    }
  } else if (!voxgig_is_undef(path) && !voxgig_is_null(path)) {
    if (0 > at)
      return -1;
    size_t n = 0;
    char* s = cond_strof(path, &n);
    at = cond_child(cond, at, s, n);
    free(s);
  }

  return at;
}

/* A fresh, independent tree for node idx; undef when there is no such node. */
static voxgig_value* cond_rebuild(const voxgig_value* cond, int64_t idx) {
  voxgig_value* enc = cond_enc(cond, idx);
  voxgig_list* el = voxgig_as_list(enc);
  int64_t kind = cond_kind(el);

  if (!enc)
    return voxgig_new_undef();

  if (CONDENSE_MAP == kind) {
    voxgig_value* out = voxgig_new_map();
    for (size_t j = 1; j < el->len; j += 2) {
      voxgig_value* child = cond_rebuild(cond, j + 1 < el->len ? cond_idx(el->items[j + 1]) : -1);
      char* tmp = NULL;
      size_t kn = 0;
      const char* key = cond_keyname(cond, el->items[j], &kn, &tmp);
      /* As setprop does, an absent value removes the key. */
      if (voxgig_is_undef(child)) {
        voxgig_map_erase(voxgig_as_map(out), key);
        voxgig_release(child);
      } else {
        voxgig_map_set_n(voxgig_as_map(out), key, kn, child);
      }
      free(tmp);
    }
    return out;
  }

  if (CONDENSE_LIST == kind) {
    voxgig_value* out = voxgig_new_list();
    for (size_t j = 1; j < el->len; j++)
      voxgig_list_push(voxgig_as_list(out), cond_rebuild(cond, cond_idx(el->items[j])));
    return out;
  }

  if (CONDENSE_STR == kind)
    return voxgig_clone(1 < el->len ? cond_sym(cond, el->items[1]) : NULL);

  if (CONDENSE_NUM == kind)
    return voxgig_clone(1 < el->len ? el->items[1] : NULL);

  if (CONDENSE_TRUE == kind || CONDENSE_FALSE == kind)
    return voxgig_new_bool(CONDENSE_TRUE == kind);

  return voxgig_new_null();
}

static voxgig_strvec cond_keys(const voxgig_value* cond, int64_t idx) {
  voxgig_strvec out;
  voxgig_strvec_init(&out);
  voxgig_list* el = voxgig_as_list(cond_enc(cond, idx));
  int64_t kind = cond_kind(el);

  if (CONDENSE_MAP == kind) {
    for (size_t j = 1; j < el->len; j += 2) {
      char* tmp = NULL;
      size_t kn = 0;
      const char* key = cond_keyname(cond, el->items[j], &kn, &tmp);
      voxgig_strvec_push_n(&out, key, kn);
      free(tmp);
    }
  } else if (CONDENSE_LIST == kind) {
    char num[24];
    for (size_t j = 1; j < el->len; j++) {
      snprintf(num, sizeof num, "%zu", j - 1);
      voxgig_strvec_push(&out, num);
    }
  }

  return out;
}

bool voxgig_iscondensed(const voxgig_value* val) {
  int64_t version = -1;
  return cond_int(cond_field(val, S_condense), &version) && CONDENSE_VERSION == version &&
         voxgig_is_list(cond_field(val, S_condsym)) &&
         voxgig_is_list(cond_field(val, S_condnode)) &&
         voxgig_is_number(cond_field(val, S_condroot));
}

typedef struct cond_sref {
  const char* s;
  size_t n;
} cond_sref;

typedef struct cond_pair {
  int64_t symid;
  voxgig_value* val;
} cond_pair;

typedef struct cond_ctx {
  cond_sref* sym;
  size_t nsym;
  size_t capsym;
  voxgig_value* node; /* encodings, in first-creation order */
  voxgig_value* seen; /* encoding joined with ',' -> node index */
  char* key;
  size_t keylen;
  size_t keycap;
} cond_ctx;

static int cond_srefcmp(const void* a, const void* b) {
  const cond_sref* x = (const cond_sref*)a;
  const cond_sref* y = (const cond_sref*)b;
  return cond_cmp(x->s, x->n, y->s, y->n);
}

static int cond_paircmp(const void* a, const void* b) {
  int64_t x = ((const cond_pair*)a)->symid;
  int64_t y = ((const cond_pair*)b)->symid;
  return (x > y) - (x < y);
}

static void cond_addsym(cond_ctx* cx, const char* s, size_t n) {
  if (cx->nsym == cx->capsym) {
    size_t capsym = cx->capsym ? cx->capsym * 2 : 16;
    cond_sref* grown = (cond_sref*)realloc(cx->sym, capsym * sizeof(cond_sref));
    if (!grown)
      abort();
    cx->sym = grown;
    cx->capsym = capsym;
  }
  cx->sym[cx->nsym].s = s;
  cx->sym[cx->nsym].n = n;
  cx->nsym++;
}

/* Every map key and string value, borrowed from n. */
static void cond_collect(cond_ctx* cx, const voxgig_value* n) {
  if (voxgig_is_map(n)) {
    voxgig_map* m = voxgig_as_map(n);
    for (size_t i = 0; i < m->len; i++) {
      cond_addsym(cx, m->entries[i].key, m->entries[i].klen);
      cond_collect(cx, m->entries[i].value);
    }
  } else if (voxgig_is_list(n)) {
    voxgig_list* l = voxgig_as_list(n);
    for (size_t i = 0; i < l->len; i++)
      cond_collect(cx, l->items[i]);
  } else if (voxgig_is_string(n)) {
    cond_addsym(cx, voxgig_as_string(n), voxgig_string_len(n));
  }
}

static int64_t cond_findsym(const cond_ctx* cx, const char* s, size_t n) {
  if (0 == cx->nsym)
    return -1;
  cond_sref want = {s, n};
  const cond_sref* hit =
      (const cond_sref*)bsearch(&want, cx->sym, cx->nsym, sizeof(cond_sref), cond_srefcmp);
  return hit ? hit - cx->sym : -1;
}

/* Equal numbers spell the same, so an integer and a decimal of one value share a node. */
static void cond_numkey(const voxgig_value* v, char* buf, size_t cap) {
  int64_t i = 0;
  if (cond_int(v, &i))
    snprintf(buf, cap, "%lld", (long long)i);
  else
    snprintf(buf, cap, "%.17g", voxgig_as_double(v));
}

/* Takes enc. An encoding equal to one already built reuses that node. */
static int64_t cond_intern(cond_ctx* cx, voxgig_value* enc) {
  voxgig_list* el = voxgig_as_list(enc);
  cx->keylen = 0;
  for (size_t i = 0; i < el->len; i++) {
    char num[40];
    cond_numkey(el->items[i], num, sizeof num);
    if (0 < i)
      sb_append(&cx->key, &cx->keylen, &cx->keycap, ",", 1);
    sb_append_str(&cx->key, &cx->keylen, &cx->keycap, num);
  }

  voxgig_map* seen = voxgig_as_map(cx->seen);
  voxgig_value* hit = voxgig_map_get_n(seen, cx->key, cx->keylen);
  if (hit) {
    voxgig_release(enc);
    return voxgig_as_int(hit);
  }

  voxgig_list* node = voxgig_as_list(cx->node);
  int64_t idx = (int64_t)node->len;
  voxgig_list_push(node, enc);
  voxgig_map_set_n(seen, cx->key, cx->keylen, voxgig_new_int(idx));
  return idx;
}

/* Post-order, so identical subtrees are already interned when a parent names them. */
static int64_t cond_build(cond_ctx* cx, voxgig_value* n) {
  voxgig_value* enc = voxgig_new_list();
  voxgig_list* el = voxgig_as_list(enc);

  if (voxgig_is_map(n)) {
    voxgig_map* m = voxgig_as_map(n);
    cond_pair* pairs = NULL;
    if (0 < m->len) {
      pairs = (cond_pair*)malloc(m->len * sizeof(cond_pair));
      if (!pairs)
        abort();
    }
    for (size_t i = 0; i < m->len; i++) {
      pairs[i].symid = cond_findsym(cx, m->entries[i].key, m->entries[i].klen);
      pairs[i].val = m->entries[i].value;
    }
    if (1 < m->len)
      qsort(pairs, m->len, sizeof(cond_pair), cond_paircmp);
    voxgig_list_push(el, voxgig_new_int(CONDENSE_MAP));
    for (size_t i = 0; i < m->len; i++) {
      voxgig_list_push(el, voxgig_new_int(pairs[i].symid));
      voxgig_list_push(el, voxgig_new_int(cond_build(cx, pairs[i].val)));
    }
    free(pairs);
  } else if (voxgig_is_list(n)) {
    voxgig_list* l = voxgig_as_list(n);
    voxgig_list_push(el, voxgig_new_int(CONDENSE_LIST));
    for (size_t i = 0; i < l->len; i++)
      voxgig_list_push(el, voxgig_new_int(cond_build(cx, l->items[i])));
  } else if (voxgig_is_string(n)) {
    voxgig_list_push(el, voxgig_new_int(CONDENSE_STR));
    voxgig_list_push(el,
                     voxgig_new_int(cond_findsym(cx, voxgig_as_string(n), voxgig_string_len(n))));
  } else if (voxgig_is_number(n)) {
    voxgig_list_push(el, voxgig_new_int(CONDENSE_NUM));
    voxgig_list_push(el, voxgig_clone(n));
  } else if (voxgig_is_bool(n)) {
    voxgig_list_push(el, voxgig_new_int(voxgig_as_bool(n) ? CONDENSE_TRUE : CONDENSE_FALSE));
  } else {
    voxgig_list_push(el, voxgig_new_int(CONDENSE_NULL));
  }

  return cond_intern(cx, enc);
}

voxgig_value* voxgig_condense(voxgig_value* val) {
  cond_ctx cx;
  memset(&cx, 0, sizeof cx);

  cond_collect(&cx, val);
  if (1 < cx.nsym)
    qsort(cx.sym, cx.nsym, sizeof(cond_sref), cond_srefcmp);
  size_t nsym = 0;
  for (size_t i = 0; i < cx.nsym; i++) {
    if (0 == nsym || 0 != cond_srefcmp(&cx.sym[nsym - 1], &cx.sym[i]))
      cx.sym[nsym++] = cx.sym[i];
  }
  cx.nsym = nsym;

  cx.node = voxgig_new_list();
  cx.seen = voxgig_new_map();
  int64_t root = cond_build(&cx, val);

  voxgig_value* sym = voxgig_new_list();
  for (size_t i = 0; i < cx.nsym; i++)
    voxgig_list_push(voxgig_as_list(sym), voxgig_new_string_n(cx.sym[i].s, cx.sym[i].n));

  voxgig_value* out = voxgig_new_map();
  voxgig_map* om = voxgig_as_map(out);
  voxgig_map_set(om, S_condense, voxgig_new_int(CONDENSE_VERSION));
  voxgig_map_set(om, S_condsym, sym);
  voxgig_map_set(om, S_condnode, cx.node);
  voxgig_map_set(om, S_condroot, voxgig_new_int(root));

  voxgig_release(cx.seen);
  free(cx.sym);
  free(cx.key);
  return out;
}

voxgig_value* voxgig_expand(voxgig_value* cond) {
  if (!voxgig_iscondensed(cond))
    return cond ? voxgig_retain(cond) : voxgig_new_undef();
  return cond_rebuild(cond, cond_root(cond));
}

voxgig_cview voxgig_condenseview(voxgig_value* cond, voxgig_value* idx, voxgig_value* memo) {
  voxgig_cview view;
  view.cond = cond ? voxgig_retain(cond) : voxgig_new_undef();
  if (voxgig_is_undef(idx) || voxgig_is_null(idx))
    view.start = voxgig_iscondensed(cond) ? cond_root(cond) : -1;
  else
    view.start = cond_idx(idx);
  view.memo = voxgig_is_map(memo) ? voxgig_retain(memo) : voxgig_new_map();
  return view;
}

voxgig_value* voxgig_cview_get(const voxgig_cview* view, voxgig_value* path) {
  return cond_rebuild(view->cond, cond_resolve(view->cond, view->start, path));
}

voxgig_strvec voxgig_cview_keys(const voxgig_cview* view, voxgig_value* path) {
  return cond_keys(view->cond, cond_resolve(view->cond, view->start, path));
}

bool voxgig_cview_has(const voxgig_cview* view, voxgig_value* path) {
  return 0 <= cond_resolve(view->cond, view->start, path);
}

voxgig_cview voxgig_cview_at(const voxgig_cview* view, voxgig_value* path) {
  voxgig_cview at;
  at.cond = voxgig_retain(view->cond);
  at.start = cond_resolve(view->cond, view->start, path);
  at.memo = voxgig_retain(view->memo);
  return at;
}

voxgig_value* voxgig_cview_value(const voxgig_cview* view) {
  return cond_rebuild(view->cond, view->start);
}

int64_t voxgig_cview_size(const voxgig_cview* view) {
  voxgig_list* el = voxgig_as_list(cond_enc(view->cond, view->start));
  int64_t kind = cond_kind(el);
  if (CONDENSE_MAP == kind)
    return ((int64_t)el->len - 1) / 2;
  if (CONDENSE_LIST == kind)
    return (int64_t)el->len - 1;
  return 0;
}

bool voxgig_cview_exists(const voxgig_cview* view) {
  return 0 <= view->start;
}

/* Shared, unlike get and value: mutating the result changes every reader of the node. */
voxgig_value* voxgig_cview_ref(const voxgig_cview* view) {
  char k[24];
  snprintf(k, sizeof k, "%lld", (long long)view->start);
  voxgig_map* memo = voxgig_as_map(view->memo);
  voxgig_value* hit = voxgig_map_get(memo, k);
  if (hit)
    return voxgig_retain(hit);
  voxgig_value* out = cond_rebuild(view->cond, view->start);
  if (!voxgig_is_undef(out))
    voxgig_map_set(memo, k, voxgig_retain(out));
  return out;
}

void voxgig_cview_free(voxgig_cview* view) {
  if (!view)
    return;
  voxgig_release(view->cond);
  voxgig_release(view->memo);
  view->cond = NULL;
  view->memo = NULL;
  view->start = -1;
}

/* getpath on a condensed store, touching only the nodes on the path. */
static voxgig_value* cond_getpath(voxgig_value* store, voxgig_value* path) {
  voxgig_value* val = cond_rebuild(store, cond_resolve(store, cond_root(store), path));
  /* Group A, as a plain getpath reads it: a stored null is absent. */
  if (voxgig_is_null(val)) {
    voxgig_release(val);
    return voxgig_new_undef();
  }
  return val;
}

/* ===========================================================================
 * setpath / getpath
 * ===========================================================================*/

voxgig_value* voxgig_setpath(voxgig_value* store, voxgig_value* path, voxgig_value* val,
                             voxgig_injection* injdef) {
  /* Canonical throws here; this port records the reason where transform and validate do. */
  if (voxgig_iscondensed(store)) {
    if (injdef && voxgig_is_list(injdef->errs))
      voxgig_list_push(voxgig_as_list(injdef->errs), voxgig_new_string(S_IMMUTABLE));
    return NULL;
  }

  int pt = voxgig_typify(path);
  voxgig_value* parts = NULL;
  bool parts_owned = false;
  if (pt & VOXGIG_T_LIST) {
    parts = path;
  } else if (pt & VOXGIG_T_STRING) {
    parts = voxgig_new_list();
    parts_owned = true;
    const char* s = voxgig_as_string(path);
    size_t n = voxgig_string_len(path);
    size_t i = 0;
    while (i <= n) {
      size_t j = i;
      while (j < n && s[j] != '.')
        j++;
      voxgig_list_push(voxgig_as_list(parts), voxgig_new_string_n(s + i, j - i));
      i = j + 1;
      if (j == n)
        break;
    }
  } else if (pt & VOXGIG_T_NUMBER) {
    parts = voxgig_new_list();
    parts_owned = true;
    voxgig_list_push(voxgig_as_list(parts), voxgig_retain(path));
  } else {
    return NULL;
  }

  /* As canonical getprop(store, base, store): a list store takes an index
     base, and a missing or null base value falls back to the store. */
  voxgig_value* parent = store;
  if (injdef && injdef->base && voxgig_is_node(store)) {
    voxgig_value* bkey = voxgig_new_string(injdef->base);
    parent = voxgig_getprop(store, bkey, store);
    voxgig_release(bkey);
    /* Borrowed: the store holds the reference. */
    voxgig_release(parent);
  }

  /* Each step's node is owned here; the store keeps the ones it holds. */
  voxgig_value* held = voxgig_new_list();
  size_t nparts = voxgig_list_len(voxgig_as_list(parts));
  for (size_t pI = 0; pI + 1 < nparts; pI++) {
    voxgig_value* partKey = voxgig_list_get(voxgig_as_list(parts), pI);
    voxgig_value* nextParent = voxgig_getprop(parent, partKey, NULL);
    if (!voxgig_is_node(nextParent)) {
      voxgig_release(nextParent);
      voxgig_value* nextKey = voxgig_list_get(voxgig_as_list(parts), pI + 1);
      int nkt = voxgig_typify(nextKey);
      nextParent = (nkt & VOXGIG_T_NUMBER) ? voxgig_new_list() : voxgig_new_map();
      /* Continue in this node even when the write lands elsewhere (appended) or nowhere. */
      voxgig_setprop(parent, partKey, nextParent);
    }
    voxgig_list_push(voxgig_as_list(held), nextParent);
    parent = nextParent;
  }

  voxgig_value* lastKey = nparts > 0 ? voxgig_list_get(voxgig_as_list(parts), nparts - 1) : NULL;
  if (val && voxgig_is_delete(val)) {
    voxgig_delprop(parent, lastKey);
  } else {
    voxgig_setprop(parent, lastKey, val);
  }

  if (parts_owned)
    voxgig_release(parts);
  /* The result is borrowed, so a node the store does not hold stays alive. */
  if (1 < nparts && 1 == parent->refcount)
    voxgig_retain(parent);
  voxgig_release(held);
  return parent;
}

/* getpath: see TS reference, lines 1082–1188. */
voxgig_value* voxgig_getpath(voxgig_value* store, voxgig_value* path, voxgig_injection* injdef) {
  /* Parse path into string list. */
  voxgig_strvec parts;
  voxgig_strvec_init(&parts);
  bool path_ok = false;
  if (voxgig_is_list(path)) {
    voxgig_list* l = voxgig_as_list(path);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_value* part = l->items[i];
      if (voxgig_is_string(part)) {
        voxgig_strvec_push(&parts, voxgig_as_string(part));
      } else if (voxgig_is_number(part)) {
        size_t n = 0;
        char* sk = cond_strof(part, &n);
        voxgig_strvec_push_n(&parts, sk, n);
        free(sk);
      } else {
        voxgig_strvec_free(&parts);
        return voxgig_new_undef();
      }
    }
    path_ok = true;
  } else if (voxgig_is_string(path)) {
    const char* s = voxgig_as_string(path);
    size_t n = voxgig_string_len(path);
    size_t i = 0;
    while (i <= n) {
      size_t j = i;
      while (j < n && s[j] != '.')
        j++;
      voxgig_strvec_push_n(&parts, s + i, j - i);
      i = j + 1;
      if (j == n)
        break;
    }
    path_ok = true;
  } else if (voxgig_is_number(path)) {
    size_t n = 0;
    char* sk = cond_strof(path, &n);
    voxgig_strvec_push_n(&parts, sk, n);
    free(sk);
    path_ok = true;
  }
  if (!path_ok)
    return voxgig_new_undef();

  /* A base changes what the path resolves against, so honour it on the expansion. */
  voxgig_value* expanded = NULL;
  if (voxgig_iscondensed(store)) {
    if (!injdef || !injdef->base) {
      voxgig_strvec_free(&parts);
      return cond_getpath(store, path);
    }
    store = expanded = voxgig_expand(store);
  }

  voxgig_value* val = store ? voxgig_retain(store) : voxgig_new_undef();
  voxgig_value* base_v = NULL;
  if (injdef && injdef->base) {
    voxgig_value* keyv = voxgig_new_string(injdef->base);
    base_v = voxgig_getprop(store, keyv, NULL);
    voxgig_release(keyv);
  }
  voxgig_value* src = base_v && !voxgig_is_undef(base_v)
                          ? base_v
                          : (store ? voxgig_retain(store) : voxgig_new_undef());
  if (!base_v || voxgig_is_undef(base_v)) {
    voxgig_release(base_v);
  }
  size_t numparts = parts.len;
  voxgig_value* dparent =
      injdef ? (injdef->dparent ? voxgig_retain(injdef->dparent) : voxgig_new_undef())
             : voxgig_new_undef();
  bool emptypath = false;
  if (!path || voxgig_is_undef(path) || !store || (numparts == 1 && parts.data[0][0] == '\0')) {
    emptypath = true;
  }

  if (emptypath) {
    voxgig_release(val);
    val = voxgig_retain(src);
  } else if (numparts > 0) {
    /* Check for $ACTIONs. */
    if (numparts == 1) {
      voxgig_value* k = voxgig_new_string(parts.data[0]);
      voxgig_value* tv = voxgig_getprop(store, k, NULL);
      voxgig_release(k);
      voxgig_release(val);
      val = tv;
    }
    if (!voxgig_is_func(val)) {
      voxgig_release(val);
      val = voxgig_retain(src);

      /* Meta path regex: ^([^$]+)\$([=~])(.+)$ */
      if (injdef && injdef->meta && numparts > 0) {
        const char* p0 = parts.data[0];
        const char* dol = strchr(p0, '$');
        if (dol && dol != p0) {
          char sep = dol[1];
          if (sep == '=' || sep == '~') {
            char* lhs = xstrndup_s(p0, dol - p0);
            char* rhs = xstrdup_s(dol + 2);
            voxgig_value* k = voxgig_new_string(lhs);
            voxgig_value* tv = voxgig_getprop(injdef->meta, k, NULL);
            voxgig_release(k);
            voxgig_release(val);
            val = tv;
            voxgig_strvec_set(&parts, 0, rhs);
            free(lhs);
            free(rhs);
          }
        }
      }

      for (size_t pI = 0; !voxgig_is_undef(val) && pI < numparts; pI++) {
        char* part = xstrdup_s(parts.data[pI]);

        if (injdef && strcmp(part, "$KEY") == 0) {
          if (injdef->key) {
            free(part);
            part = xstrdup_s(injdef->key);
          }
        } else if (injdef && strncmp(part, "$GET:", 5) == 0) {
          /* $GET:path$ - inner path is part[5..len-1] */
          size_t pl = strlen(part);
          if (pl > 5 && part[pl - 1] == '$') {
            char* inner = xstrndup_s(part + 5, pl - 6);
            voxgig_value* ipath = voxgig_new_string(inner);
            free(inner);
            voxgig_value* iv = voxgig_getpath(src, ipath, NULL);
            voxgig_release(ipath);
            free(part);
            part = voxgig_stringify(iv, -1);
            voxgig_release(iv);
          }
        } else if (injdef && strncmp(part, "$REF:", 5) == 0) {
          size_t pl = strlen(part);
          if (pl > 5 && part[pl - 1] == '$') {
            char* inner = xstrndup_s(part + 5, pl - 6);
            voxgig_value* spec_key = voxgig_new_string("$SPEC");
            voxgig_value* spec = voxgig_getprop(store, spec_key, NULL);
            voxgig_release(spec_key);
            voxgig_value* ipath = voxgig_new_string(inner);
            free(inner);
            voxgig_value* iv = voxgig_getpath(spec, ipath, NULL);
            voxgig_release(spec);
            voxgig_release(ipath);
            free(part);
            part = voxgig_stringify(iv, -1);
            voxgig_release(iv);
          }
        } else if (injdef && strncmp(part, "$META:", 6) == 0) {
          size_t pl = strlen(part);
          if (pl > 6 && part[pl - 1] == '$') {
            char* inner = xstrndup_s(part + 6, pl - 7);
            voxgig_value* ipath = voxgig_new_string(inner);
            free(inner);
            voxgig_value* iv = voxgig_getpath(injdef->meta, ipath, NULL);
            voxgig_release(ipath);
            free(part);
            part = voxgig_stringify(iv, -1);
            voxgig_release(iv);
          }
        }

        /* $$ escapes $ (skip the alloc+free for the common no-`$$` segment) */
        if (strstr(part, "$$")) {
          char* unescaped = voxgig_replace_str(part, "$$", "$");
          free(part);
          part = unescaped;
        }

        if (part[0] == '\0') {
          int ascends = 0;
          while (pI + 1 < numparts && parts.data[pI + 1][0] == '\0') {
            ascends++;
            pI++;
          }
          if (injdef && ascends > 0) {
            if (pI == numparts - 1)
              ascends--;
            if (ascends == 0) {
              voxgig_release(val);
              val = dparent ? voxgig_retain(dparent) : voxgig_new_undef();
            } else {
              /* fullpath = flatten([slice(dpath, -ascends), parts.slice(pI+1)])
               * NOTE: TS slice with negative start clamps via end = vlen+start, so
               * slice(arr, -ascends) keeps the FIRST (vlen-ascends) elements. */
              voxgig_value* fp = voxgig_new_list();
              int dpathlen = (int)(injdef ? injdef->dpath.len : 0);
              int dend = dpathlen - ascends;
              if (dend < 0)
                dend = 0;
              for (int di = 0; di < dend; di++) {
                voxgig_list_push(voxgig_as_list(fp), voxgig_new_string(injdef->dpath.data[di]));
              }
              for (size_t pj = pI + 1; pj < numparts; pj++) {
                voxgig_list_push(voxgig_as_list(fp), voxgig_new_string(parts.data[pj]));
              }
              if (ascends <= dpathlen) {
                voxgig_release(val);
                val = voxgig_getpath(store, fp, NULL);
              } else {
                voxgig_release(val);
                val = voxgig_new_undef();
              }
              voxgig_release(fp);
              free(part);
              break;
            }
          } else {
            voxgig_release(val);
            val = dparent ? voxgig_retain(dparent) : voxgig_new_undef();
          }
        } else {
          voxgig_value* k = voxgig_new_string(part);
          voxgig_value* tv = voxgig_getprop(val, k, NULL);
          voxgig_release(k);
          voxgig_release(val);
          val = tv;
        }
        free(part);
      }
    }
  }

  voxgig_release(dparent);
  voxgig_release(src);
  voxgig_strvec_free(&parts);

  /* Handler from injdef. */
  if (injdef && injdef->handler_val && voxgig_is_func(injdef->handler_val)) {
    char* ref = voxgig_pathify(path, 0, 0);
    voxgig_value* tv =
        injdef->handler_val->as.fn.fn.inj(injdef, val, ref, store, injdef->handler_val->as.fn.ud);
    free(ref);
    voxgig_release(val);
    val = tv;
  }

  voxgig_release(expanded);
  return val ? val : voxgig_new_undef();
}
