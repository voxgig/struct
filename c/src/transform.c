/* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
 *
 * Transform, validate, select — and the 11 transform commands, 16 validate
 * checkers, and 4 select operators.
 *
 * Mirrors ts/src/StructUtility.ts lines 1306–2499.
 */

#include "voxgig_struct.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* Forward decls of items shared from inject.c */
voxgig_value* voxgig_inject_str_v(const char* val, size_t vlen, voxgig_value* store,
                                  voxgig_injection* inj);
/* From value_io.c: strtod as it reads in the "C" locale. */
double voxgig_strtod(const char* s, char** end);

/* Local helpers */

/* Case changes touch ASCII letters only, so no locale can change a byte above 0x7F. */
static char ascii_upper(char c) {
  return 'a' <= c && c <= 'z' ? (char)(c - 'a' + 'A') : c;
}
static char ascii_lower(char c) {
  return 'A' <= c && c <= 'Z' ? (char)(c - 'A' + 'a') : c;
}

static char* xstrdup_t(const char* s) {
  if (!s)
    s = "";
  size_t n = strlen(s);
  char* o = (char*)malloc(n + 1);
  if (!o)
    abort();
  memcpy(o, s, n + 1);
  return o;
}

static voxgig_value* _invalid_type_msg(voxgig_strvec* path, const char* needtype, int vt,
                                       voxgig_value* v) {
  char* vs = NULL;
  if (!v || voxgig_is_undef(v) || voxgig_is_null(v))
    vs = xstrdup_t("no value");
  else
    vs = voxgig_stringify(v, -1);

  char* pathstr = NULL;
  if (path && path->len > 1) {
    /* pathify(path, 1, 0) — equivalent to slice(path,1).join('.') */
    voxgig_value* lst = voxgig_new_list();
    for (size_t i = 1; i < path->len; i++) {
      voxgig_list_push(voxgig_as_list(lst), voxgig_new_string(path->data[i]));
    }
    pathstr = voxgig_pathify(lst, 0, 0);
    voxgig_release(lst);
  }

  char* buf = (char*)malloc((pathstr ? strlen(pathstr) : 0) + strlen(needtype) + strlen(vs) + 128);
  if (!buf)
    abort();
  buf[0] = '\0';
  strcat(buf, "Expected ");
  if (pathstr && *pathstr) {
    strcat(buf, "field ");
    strcat(buf, pathstr);
    strcat(buf, " to be ");
  }
  strcat(buf, needtype);
  strcat(buf, ", but found ");
  if (v && !voxgig_is_undef(v) && !voxgig_is_null(v)) {
    strcat(buf, voxgig_typename(vt));
    strcat(buf, ": ");
  }
  strcat(buf, vs);
  strcat(buf, ".");
  voxgig_value* res = voxgig_new_string(buf);
  free(buf);
  free(vs);
  free(pathstr);
  return res;
}

/* ===========================================================================
 * Transform commands
 * ===========================================================================*/

static voxgig_value* tx_DELETE(voxgig_injection* inj, voxgig_value* val, const char* ref,
                               voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  voxgig_inj_setval(inj, NULL, 0);
  return voxgig_new_undef();
}

static voxgig_value* tx_COPY(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (!voxgig_check_placement(VOXGIG_M_VAL, "COPY", VOXGIG_T_ANY, inj))
    return voxgig_new_undef();
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* tmp = voxgig_lookup(inj->dparent, keyv);
  voxgig_value* out = tmp ? voxgig_retain(tmp) : voxgig_new_undef();
  voxgig_release(keyv);
  voxgig_inj_setval(inj, out, 0);
  return out;
}

static voxgig_value* tx_KEY(voxgig_injection* inj, voxgig_value* val, const char* ref,
                            voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (inj->mode != VOXGIG_M_VAL)
    return voxgig_new_undef();

  voxgig_value* parent = inj->parent;
  voxgig_value* bkey = voxgig_new_string("`$KEY`");
  voxgig_value* keyspec = voxgig_getprop(parent, bkey, NULL);
  if (!voxgig_is_undef(keyspec)) {
    voxgig_delprop(parent, bkey);
    voxgig_release(bkey);
    voxgig_value* out = voxgig_getprop(inj->dparent, keyspec, NULL);
    voxgig_release(keyspec);
    return out;
  }
  voxgig_release(keyspec);
  voxgig_release(bkey);

  voxgig_value* banno = voxgig_new_string("`$ANNO`");
  voxgig_value* anno = voxgig_getprop(parent, banno, NULL);
  voxgig_release(banno);
  voxgig_value* key_str = voxgig_new_string("KEY");
  voxgig_value* defv = NULL;
  /* path[-2] */
  if (inj->path.len >= 2) {
    defv = voxgig_new_string(inj->path.data[inj->path.len - 2]);
  } else {
    defv = voxgig_new_undef();
  }
  voxgig_value* result = voxgig_getprop(anno, key_str, defv);
  voxgig_release(anno);
  voxgig_release(key_str);
  voxgig_release(defv);
  return result;
}

static voxgig_value* tx_ANNO(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  voxgig_value* banno = voxgig_new_string("`$ANNO`");
  voxgig_delprop(inj->parent, banno);
  voxgig_release(banno);
  return voxgig_new_undef();
}

static voxgig_value* tx_MERGE(voxgig_injection* inj, voxgig_value* val, const char* ref,
                              voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (inj->mode == VOXGIG_M_KEYPRE) {
    return voxgig_new_string(inj->key);
  }
  if (inj->mode == VOXGIG_M_KEYPOST) {
    voxgig_value* keyv = voxgig_new_string(inj->key);
    voxgig_value* args = voxgig_getprop(inj->parent, keyv, NULL);
    voxgig_release(keyv);
    voxgig_value* args_list = NULL;
    if (voxgig_is_list(args)) {
      args_list = voxgig_retain(args);
    } else {
      args_list = voxgig_new_list();
      voxgig_list_push(voxgig_as_list(args_list), args ? voxgig_retain(args) : voxgig_new_undef());
    }
    voxgig_release(args);
    voxgig_inj_setval(inj, NULL, 0);
    /* mergelist = [parent, ...args, clone(parent)] */
    voxgig_value* mergelist = voxgig_new_list();
    voxgig_list_push(voxgig_as_list(mergelist), voxgig_retain(inj->parent));
    voxgig_list* al = voxgig_as_list(args_list);
    for (size_t i = 0; i < al->len; i++)
      voxgig_list_push(voxgig_as_list(mergelist), voxgig_retain(al->items[i]));
    voxgig_list_push(voxgig_as_list(mergelist), voxgig_clone(inj->parent));
    voxgig_release(args_list);
    voxgig_value* merged = voxgig_merge(mergelist, VOXGIG_MAXDEPTH);
    voxgig_release(merged);
    voxgig_release(mergelist);
    return voxgig_new_string(inj->key);
  }
  return voxgig_new_undef();
}

static voxgig_value* tx_EACH(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (!voxgig_check_placement(VOXGIG_M_VAL, "EACH", VOXGIG_T_LIST, inj))
    return voxgig_new_undef();

  /* Truncate keys to length 1. */
  if (inj->keys.len > 1) {
    for (size_t i = 1; i < inj->keys.len; i++)
      free(inj->keys.data[i]);
    inj->keys.len = 1;
  }

  /* args = inj.parent[1..] */
  voxgig_list* pl = voxgig_as_list(inj->parent);
  voxgig_value* args = voxgig_new_list();
  for (size_t i = 1; i < pl->len; i++)
    voxgig_list_push(voxgig_as_list(args), voxgig_retain(pl->items[i]));
  int argT[2] = {VOXGIG_T_STRING, VOXGIG_T_ANY};
  voxgig_value* check = voxgig_injector_args(argT, 2, args);
  voxgig_release(args);
  voxgig_value* err = voxgig_list_get(voxgig_as_list(check), 0);
  if (err && !voxgig_is_undef(err)) {
    char buf[512];
    snprintf(buf, sizeof(buf), "$EACH: %s", voxgig_as_string(err));
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(buf));
    voxgig_release(check);
    return voxgig_new_undef();
  }
  voxgig_value* srcpath = voxgig_retain(voxgig_list_get(voxgig_as_list(check), 1));
  voxgig_value* child = voxgig_retain(voxgig_list_get(voxgig_as_list(check), 2));
  voxgig_release(check);

  /* srcstore = store[inj.base] || store */
  voxgig_value* srcstore = store;
  if (inj->base) {
    voxgig_value* bs = voxgig_map_get(voxgig_as_map(store), inj->base);
    if (bs)
      srcstore = bs;
  }
  voxgig_value* src = voxgig_getpath(srcstore, srcpath, inj);
  int srctype = voxgig_typify(src);

  /* Build tval = list of cloned children. */
  voxgig_value* tval = voxgig_new_list();
  if (srctype & VOXGIG_T_LIST) {
    voxgig_list* sl = voxgig_as_list(src);
    for (size_t i = 0; i < sl->len; i++) {
      voxgig_list_push(voxgig_as_list(tval), voxgig_clone(child));
    }
  } else if (srctype & VOXGIG_T_MAP) {
    voxgig_map* sm = voxgig_as_map(src);
    for (size_t i = 0; i < sm->len; i++) {
      voxgig_value* cc = voxgig_clone(child);
      voxgig_value* anno = voxgig_new_map();
      voxgig_value* keymap = voxgig_new_map();
      voxgig_map_set(voxgig_as_map(keymap), "KEY", voxgig_new_string(sm->entries[i].key));
      voxgig_map_set(voxgig_as_map(anno), "`$ANNO`", keymap);
      voxgig_value* mlist = voxgig_new_list();
      voxgig_list_push(voxgig_as_list(mlist), cc);
      voxgig_list_push(voxgig_as_list(mlist), anno);
      voxgig_value* merged = voxgig_merge(mlist, 1);
      voxgig_release(mlist);
      voxgig_list_push(voxgig_as_list(tval), merged);
    }
  }

  voxgig_value* rval = voxgig_new_list();

  if (voxgig_list_len(voxgig_as_list(tval)) > 0) {
    /* tcur initialised below */
    /* ckey = inj.path[-2] */
    const char* ckey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
    /* tpath = slice(inj.path, -1) */
    voxgig_strvec tpath;
    voxgig_strvec_init(&tpath);
    if (inj->path.len > 0) {
      for (size_t i = 0; i + 1 < inj->path.len; i++)
        voxgig_strvec_push(&tpath, inj->path.data[i]);
    }
    /* dpath = [$TOP, ...srcpath.split('.'), '$:'+ckey] */
    voxgig_strvec dpath;
    voxgig_strvec_init(&dpath);
    voxgig_strvec_push(&dpath, "$TOP");
    if (voxgig_is_string(srcpath)) {
      const char* s = voxgig_as_string(srcpath);
      size_t n = voxgig_string_len(srcpath);
      size_t i = 0;
      while (i <= n) {
        size_t j = i;
        while (j < n && s[j] != '.')
          j++;
        voxgig_strvec_push_n(&dpath, s + i, j - i);
        i = j + 1;
        if (j == n)
          break;
      }
    }
    char marker[256];
    snprintf(marker, sizeof(marker), "$:%s", ckey);
    voxgig_strvec_push(&dpath, marker);

    /* tcur = {ckey: src items} */
    voxgig_value* tcur = voxgig_new_map();
    /* tcur[ckey] = items(src).map(n=>n[1]) — basically a list of src values */
    voxgig_value* tcsrc = voxgig_new_list();
    if (voxgig_is_list(src)) {
      voxgig_list* sl = voxgig_as_list(src);
      for (size_t i = 0; i < sl->len; i++)
        voxgig_list_push(voxgig_as_list(tcsrc), voxgig_retain(sl->items[i]));
    } else if (voxgig_is_map(src)) {
      voxgig_map* sm = voxgig_as_map(src);
      for (size_t i = 0; i < sm->len; i++)
        voxgig_list_push(voxgig_as_list(tcsrc), voxgig_retain(sm->entries[i].value));
    }
    voxgig_map_set(voxgig_as_map(tcur), ckey, tcsrc);

    if (tpath.len > 1) {
      const char* pkey = inj->path.len >= 3 ? inj->path.data[inj->path.len - 3] : "$TOP";
      voxgig_value* outer = voxgig_new_map();
      voxgig_map_set(voxgig_as_map(outer), pkey, tcur);
      tcur = outer;
      char m2[256];
      snprintf(m2, sizeof(m2), "$:%s", pkey);
      voxgig_strvec_push(&dpath, m2);
    }

    /* tinj = inj.child(0, [ckey]) */
    voxgig_strvec ckeys_one;
    voxgig_strvec_init(&ckeys_one);
    voxgig_strvec_push(&ckeys_one, ckey);
    voxgig_injection* tinj = voxgig_inj_child(inj, 0, &ckeys_one);
    voxgig_strvec_free(&ckeys_one);
    /* Override tinj fields. */
    voxgig_strvec_clear(&tinj->path);
    for (size_t i = 0; i < tpath.len; i++)
      voxgig_strvec_push(&tinj->path, tpath.data[i]);
    voxgig_strvec_free(&tpath);
    /* tinj.nodes = slice(inj.nodes, -1) */
    if (inj->nodes_len > 0) {
      tinj->nodes_len = inj->nodes_len - 1;
      if (tinj->nodes_cap < tinj->nodes_len) {
        tinj->nodes = (voxgig_value**)realloc(tinj->nodes, tinj->nodes_len * sizeof(voxgig_value*));
        tinj->nodes_cap = tinj->nodes_len;
      }
      for (size_t i = 0; i < tinj->nodes_len; i++)
        tinj->nodes[i] = inj->nodes[i];
    } else {
      tinj->nodes_len = 0;
    }
    /* tinj.parent = nodes[-1] */
    voxgig_release(tinj->parent);
    tinj->parent =
        tinj->nodes_len > 0 ? voxgig_retain(tinj->nodes[tinj->nodes_len - 1]) : voxgig_new_undef();
    voxgig_value* ckeyv = voxgig_new_string(ckey);
    voxgig_setprop(tinj->parent, ckeyv, tval);
    voxgig_release(ckeyv);
    voxgig_release(tinj->val);
    tinj->val = voxgig_retain(tval);
    voxgig_strvec_clear(&tinj->dpath);
    for (size_t i = 0; i < dpath.len; i++)
      voxgig_strvec_push(&tinj->dpath, dpath.data[i]);
    voxgig_strvec_free(&dpath);
    voxgig_release(tinj->dparent);
    tinj->dparent = tcur;

    voxgig_value* out = voxgig_inject(tval, store, tinj);
    voxgig_release(out);
    voxgig_release(rval);
    rval = voxgig_retain(tinj->val);
    voxgig_inj_free(tinj);
  } else {
    voxgig_release(rval);
    rval = voxgig_new_list();
  }

  /* target = inj.nodes[-2] (fallback nodes[-1]) */
  voxgig_value* target = NULL;
  if (inj->nodes_len >= 2)
    target = inj->nodes[inj->nodes_len - 2];
  else if (inj->nodes_len >= 1)
    target = inj->nodes[inj->nodes_len - 1];
  const char* tkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  voxgig_value* tkeyv = voxgig_new_string(tkey);
  voxgig_setprop(target, tkeyv, rval);
  voxgig_release(tkeyv);

  voxgig_release(srcpath);
  voxgig_release(child);
  voxgig_release(src);
  voxgig_release(tval);

  /* Return rval[0] to prevent caller from damaging first slot. */
  voxgig_list* rl = voxgig_as_list(rval);
  voxgig_value* ret = (rl && rl->len > 0) ? voxgig_retain(rl->items[0]) : voxgig_new_undef();
  voxgig_release(rval);
  return ret;
}

static voxgig_value* tx_PACK(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (!voxgig_check_placement(VOXGIG_M_KEYPRE, "EACH", VOXGIG_T_MAP, inj))
    return voxgig_new_undef();

  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* args = voxgig_getprop(inj->parent, keyv, NULL);
  voxgig_release(keyv);

  int argT[2] = {VOXGIG_T_STRING, VOXGIG_T_ANY};
  voxgig_value* check = voxgig_injector_args(argT, 2, args);
  voxgig_value* err = voxgig_list_get(voxgig_as_list(check), 0);
  if (err && !voxgig_is_undef(err)) {
    char buf[512];
    snprintf(buf, sizeof(buf), "$EACH: %s", voxgig_as_string(err));
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(buf));
    voxgig_release(check);
    voxgig_release(args);
    return voxgig_new_undef();
  }
  voxgig_value* srcpath = voxgig_retain(voxgig_list_get(voxgig_as_list(check), 1));
  voxgig_value* origchildspec = voxgig_retain(voxgig_list_get(voxgig_as_list(check), 2));
  voxgig_release(check);
  voxgig_release(args);

  /* target / tkey */
  const char* tkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  size_t pathsize = inj->path.len;
  voxgig_value* target = NULL;
  if (inj->nodes_len >= pathsize - 1 && pathsize >= 2)
    target = inj->nodes[pathsize - 2];
  else if (inj->nodes_len >= 1)
    target = inj->nodes[inj->nodes_len - 1];

  voxgig_value* srcstore = store;
  if (inj->base) {
    voxgig_value* bs = voxgig_map_get(voxgig_as_map(store), inj->base);
    if (bs)
      srcstore = bs;
  }
  voxgig_value* src = voxgig_getpath(srcstore, srcpath, inj);
  /* Normalise src to list. */
  if (!voxgig_is_list(src)) {
    if (voxgig_is_map(src)) {
      voxgig_value* lst = voxgig_new_list();
      voxgig_map* sm = voxgig_as_map(src);
      for (size_t i = 0; i < sm->len; i++) {
        voxgig_value* it = sm->entries[i].value;
        voxgig_value* anno = voxgig_new_map();
        voxgig_map_set(voxgig_as_map(anno), "KEY", voxgig_new_string(sm->entries[i].key));
        voxgig_value* bk = voxgig_new_string("`$ANNO`");
        voxgig_setprop(it, bk, anno);
        voxgig_release(bk);
        voxgig_release(anno);
        voxgig_list_push(voxgig_as_list(lst), voxgig_retain(it));
      }
      voxgig_release(src);
      src = lst;
    } else {
      voxgig_release(src);
      src = voxgig_new_undef();
    }
  }
  if (voxgig_is_undef(src) || voxgig_is_null(src)) {
    voxgig_release(srcpath);
    voxgig_release(origchildspec);
    voxgig_release(src);
    return voxgig_new_undef();
  }

  voxgig_value* bkey = voxgig_new_string("`$KEY`");
  voxgig_value* keypath = voxgig_getprop(origchildspec, bkey, NULL);
  voxgig_delprop(origchildspec, bkey);
  voxgig_release(bkey);

  voxgig_value* bval = voxgig_new_string("`$VAL`");
  voxgig_value* child = voxgig_getprop(origchildspec, bval, origchildspec);
  voxgig_release(bval);

  /* Build tval map. */
  voxgig_value* tval = voxgig_new_map();
  voxgig_list* sl = voxgig_as_list(src);
  for (size_t i = 0; i < sl->len; i++) {
    voxgig_value* srcnode = sl->items[i];
    char* keystr = NULL;
    if (!voxgig_is_undef(keypath)) {
      if (voxgig_is_string(keypath) && voxgig_string_len(keypath) > 0 &&
          voxgig_as_string(keypath)[0] == '`') {
        /* inject(keypath, merge([{},store,{$TOP:srcnode}], 1)) */
        voxgig_value* mlist = voxgig_new_list();
        voxgig_list_push(voxgig_as_list(mlist), voxgig_new_map());
        voxgig_list_push(voxgig_as_list(mlist), voxgig_retain(store));
        voxgig_value* topwrap = voxgig_new_map();
        voxgig_map_set(voxgig_as_map(topwrap), "$TOP", voxgig_retain(srcnode));
        voxgig_list_push(voxgig_as_list(mlist), topwrap);
        voxgig_value* mstore = voxgig_merge(mlist, 1);
        voxgig_release(mlist);
        voxgig_value* iv = voxgig_inject(keypath, mstore, NULL);
        keystr = voxgig_stringify(iv, -1);
        voxgig_release(iv);
        voxgig_release(mstore);
      } else {
        voxgig_value* kv = voxgig_getpath(srcnode, keypath, inj);
        keystr = voxgig_stringify(kv, -1);
        voxgig_release(kv);
      }
    } else {
      /* Use index. */
      char tmp[32];
      snprintf(tmp, sizeof(tmp), "%zu", i);
      keystr = xstrdup_t(tmp);
    }
    voxgig_value* tchild = voxgig_clone(child);
    voxgig_map_set(voxgig_as_map(tval), keystr, tchild);
    /* Preserve $ANNO from src. */
    voxgig_value* annob = voxgig_new_string("`$ANNO`");
    voxgig_value* anno = voxgig_getprop(srcnode, annob, NULL);
    if (voxgig_is_undef(anno)) {
      voxgig_delprop(tchild, annob);
    } else {
      voxgig_setprop(tchild, annob, anno);
    }
    voxgig_release(anno);
    voxgig_release(annob);
    free(keystr);
  }
  voxgig_release(child);

  voxgig_value* rval = voxgig_new_map();
  if (!voxgig_isempty(tval)) {
    /* tsrc = parallel src map */
    voxgig_value* tsrc = voxgig_new_map();
    for (size_t i = 0; i < sl->len; i++) {
      voxgig_value* n = sl->items[i];
      char* keystr = NULL;
      if (!voxgig_is_undef(keypath)) {
        if (voxgig_is_string(keypath) && voxgig_string_len(keypath) > 0 &&
            voxgig_as_string(keypath)[0] == '`') {
          voxgig_value* mlist = voxgig_new_list();
          voxgig_list_push(voxgig_as_list(mlist), voxgig_new_map());
          voxgig_list_push(voxgig_as_list(mlist), voxgig_retain(store));
          voxgig_value* tw = voxgig_new_map();
          voxgig_map_set(voxgig_as_map(tw), "$TOP", voxgig_retain(n));
          voxgig_list_push(voxgig_as_list(mlist), tw);
          voxgig_value* ms = voxgig_merge(mlist, 1);
          voxgig_release(mlist);
          voxgig_value* iv = voxgig_inject(keypath, ms, NULL);
          keystr = voxgig_stringify(iv, -1);
          voxgig_release(iv);
          voxgig_release(ms);
        } else {
          voxgig_value* kv = voxgig_getpath(n, keypath, inj);
          keystr = voxgig_stringify(kv, -1);
          voxgig_release(kv);
        }
      } else {
        char tmp[32];
        snprintf(tmp, sizeof(tmp), "%zu", i);
        keystr = xstrdup_t(tmp);
      }
      voxgig_map_set(voxgig_as_map(tsrc), keystr, voxgig_retain(n));
      free(keystr);
    }

    /* tpath = slice(inj.path, -1) */
    voxgig_strvec tpath;
    voxgig_strvec_init(&tpath);
    for (size_t i = 0; i + 1 < inj->path.len; i++)
      voxgig_strvec_push(&tpath, inj->path.data[i]);
    const char* ckey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";

    /* dpath build */
    voxgig_strvec dpath;
    voxgig_strvec_init(&dpath);
    voxgig_strvec_push(&dpath, "$TOP");
    if (voxgig_is_string(srcpath)) {
      const char* s = voxgig_as_string(srcpath);
      size_t n = voxgig_string_len(srcpath);
      size_t pos = 0;
      while (pos <= n) {
        size_t j = pos;
        while (j < n && s[j] != '.')
          j++;
        voxgig_strvec_push_n(&dpath, s + pos, j - pos);
        pos = j + 1;
        if (j == n)
          break;
      }
    }
    char marker[256];
    snprintf(marker, sizeof(marker), "$:%s", ckey);
    voxgig_strvec_push(&dpath, marker);

    voxgig_value* tcur = voxgig_new_map();
    voxgig_map_set(voxgig_as_map(tcur), ckey, tsrc);
    if (tpath.len > 1) {
      const char* pkey = inj->path.len >= 3 ? inj->path.data[inj->path.len - 3] : "$TOP";
      voxgig_value* outer = voxgig_new_map();
      voxgig_map_set(voxgig_as_map(outer), pkey, tcur);
      tcur = outer;
      char m2[256];
      snprintf(m2, sizeof(m2), "$:%s", pkey);
      voxgig_strvec_push(&dpath, m2);
    }

    voxgig_strvec ckeys_one;
    voxgig_strvec_init(&ckeys_one);
    voxgig_strvec_push(&ckeys_one, ckey);
    voxgig_injection* tinj = voxgig_inj_child(inj, 0, &ckeys_one);
    voxgig_strvec_free(&ckeys_one);
    voxgig_strvec_clear(&tinj->path);
    for (size_t i = 0; i < tpath.len; i++)
      voxgig_strvec_push(&tinj->path, tpath.data[i]);
    voxgig_strvec_free(&tpath);
    if (inj->nodes_len > 0) {
      tinj->nodes_len = inj->nodes_len - 1;
      if (tinj->nodes_cap < tinj->nodes_len) {
        tinj->nodes = (voxgig_value**)realloc(tinj->nodes, tinj->nodes_len * sizeof(voxgig_value*));
        tinj->nodes_cap = tinj->nodes_len;
      }
      for (size_t i = 0; i < tinj->nodes_len; i++)
        tinj->nodes[i] = inj->nodes[i];
    } else {
      tinj->nodes_len = 0;
    }
    voxgig_release(tinj->parent);
    tinj->parent =
        tinj->nodes_len > 0 ? voxgig_retain(tinj->nodes[tinj->nodes_len - 1]) : voxgig_new_undef();
    voxgig_release(tinj->val);
    tinj->val = voxgig_retain(tval);
    voxgig_strvec_clear(&tinj->dpath);
    for (size_t i = 0; i < dpath.len; i++)
      voxgig_strvec_push(&tinj->dpath, dpath.data[i]);
    voxgig_strvec_free(&dpath);
    voxgig_release(tinj->dparent);
    tinj->dparent = tcur;

    voxgig_value* out = voxgig_inject(tval, store, tinj);
    voxgig_release(out);
    voxgig_release(rval);
    rval = voxgig_retain(tinj->val);
    voxgig_inj_free(tinj);
  }

  voxgig_value* tkeyv = voxgig_new_string(tkey);
  voxgig_setprop(target, tkeyv, rval);
  voxgig_release(tkeyv);

  voxgig_release(srcpath);
  voxgig_release(origchildspec);
  voxgig_release(src);
  voxgig_release(keypath);
  voxgig_release(tval);
  voxgig_release(rval);

  return voxgig_new_undef();
}

static bool _isrefcmd(voxgig_value* v) {
  if (!voxgig_is_list(v) || 0 == voxgig_list_len(voxgig_as_list(v)))
    return false;
  voxgig_value* head = voxgig_list_get(voxgig_as_list(v), 0);
  return voxgig_is_string(head) && 0 == strcmp(voxgig_as_string(head), "`$REF`");
}

static voxgig_value* tx_REF(voxgig_injection* inj, voxgig_value* val, const char* ref,
                            voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (inj->mode != VOXGIG_M_VAL)
    return voxgig_new_undef();

  /* refpath = parent[1] */
  voxgig_value* one = voxgig_new_int(1);
  voxgig_value* refpath = voxgig_getprop(inj->parent, one, NULL);
  voxgig_release(one);
  /* End loop. */
  inj->keyI = inj->keys.len;

  /* spec = store.$SPEC() — invoke the function. */
  voxgig_value* spec_fn = voxgig_map_get(voxgig_as_map(store), "$SPEC");
  voxgig_value* spec = NULL;
  if (spec_fn && voxgig_is_injector(spec_fn)) {
    spec = spec_fn->as.fn.fn.inj(inj, spec_fn, "$SPEC", store, spec_fn->as.fn.ud);
  } else {
    spec = voxgig_new_undef();
  }

  /* dpath = slice(inj.path, 1, -2): the node holding this slot, so .x is a sibling. */
  voxgig_value* dpath_v = voxgig_new_list();
  for (size_t i = 1; i + 2 < inj->path.len; i++)
    voxgig_list_push(voxgig_as_list(dpath_v), voxgig_new_string(inj->path.data[i]));

  /* Build child injection state for the inner getpath. */
  voxgig_injection* tmp_inj = voxgig_inj_new(NULL, NULL);
  /* tmp_inj.dpath = dpath_v elements */
  voxgig_strvec_clear(&tmp_inj->dpath);
  voxgig_list* dl = voxgig_as_list(dpath_v);
  for (size_t i = 0; i < dl->len; i++)
    voxgig_strvec_push(&tmp_inj->dpath, voxgig_as_string(dl->items[i]));
  voxgig_value* dparent = voxgig_getpath(spec, dpath_v, NULL);
  tmp_inj->dparent = dparent;
  voxgig_value* refv = voxgig_getpath(spec, refpath, tmp_inj);

  /* A chain of references that comes back to a path it has named names nothing. */
  voxgig_value* seen = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(seen), voxgig_retain(refpath));
  voxgig_value* next = voxgig_retain(refv);
  while (_isrefcmd(next)) {
    voxgig_list* nl = voxgig_as_list(next);
    voxgig_value* nextpath = 1 < nl->len ? voxgig_retain(nl->items[1]) : voxgig_new_undef();
    bool cycle = false;
    voxgig_list* sl = voxgig_as_list(seen);
    for (size_t i = 0; !cycle && i < sl->len; i++)
      cycle = voxgig_equals(sl->items[i], nextpath);
    if (cycle) {
      voxgig_release(nextpath);
      voxgig_release(refv);
      refv = voxgig_new_undef();
      break;
    }
    voxgig_list_push(sl, nextpath);
    voxgig_value* found = voxgig_getpath(spec, nextpath, tmp_inj);
    voxgig_release(next);
    next = found;
  }
  voxgig_release(next);
  voxgig_release(seen);

  voxgig_inj_free(tmp_inj);
  voxgig_release(spec);

  /* Walk refv for sub-refs. */
  bool hasSubRef = false;
  if (voxgig_is_node(refv)) {
    /* Iterative walk. */
    /* Simplified: walk all values; if any string equals "`$REF`", set flag. */
    /* Use a stack. */
    voxgig_value* stk = voxgig_new_list();
    voxgig_list_push(voxgig_as_list(stk), voxgig_retain(refv));
    while (voxgig_list_len(voxgig_as_list(stk)) > 0) {
      voxgig_value* node =
          voxgig_list_get(voxgig_as_list(stk), voxgig_list_len(voxgig_as_list(stk)) - 1);
      voxgig_retain(node);
      voxgig_list_erase(voxgig_as_list(stk), voxgig_list_len(voxgig_as_list(stk)) - 1);
      if (voxgig_is_map(node)) {
        voxgig_map* m = voxgig_as_map(node);
        for (size_t i = 0; i < m->len; i++) {
          voxgig_value* v = m->entries[i].value;
          if (voxgig_is_string(v) && strcmp(voxgig_as_string(v), "`$REF`") == 0)
            hasSubRef = true;
          if (voxgig_is_node(v))
            voxgig_list_push(voxgig_as_list(stk), voxgig_retain(v));
        }
      } else if (voxgig_is_list(node)) {
        voxgig_list* l = voxgig_as_list(node);
        for (size_t i = 0; i < l->len; i++) {
          voxgig_value* v = l->items[i];
          if (voxgig_is_string(v) && strcmp(voxgig_as_string(v), "`$REF`") == 0)
            hasSubRef = true;
          if (voxgig_is_node(v))
            voxgig_list_push(voxgig_as_list(stk), voxgig_retain(v));
        }
      }
      voxgig_release(node);
    }
    voxgig_release(stk);
  }

  /* A recursive reference stops where the data does. */
  voxgig_value* tpath = voxgig_new_list();
  for (size_t i = 0; i + 1 < inj->path.len; i++)
    voxgig_list_push(voxgig_as_list(tpath), voxgig_new_string(inj->path.data[i]));
  voxgig_value* tval = voxgig_getpath(store, tpath, NULL);
  voxgig_value* rval =
      (!hasSubRef || !voxgig_is_undef(tval)) ? voxgig_clone(refv) : voxgig_new_undef();

  /* The enclosing loop injects the referenced spec in this list's place, so
     neither this pass nor this element leaves a value for modify to check. */
  voxgig_value* grandparent = voxgig_inj_setval(inj, rval, 2);

  voxgig_injection* prior = inj->prior;
  if (prior) {
    voxgig_release(prior->modify_val);
    prior->modify_val = NULL;
    if (voxgig_is_list(grandparent) || !voxgig_is_undef(rval)) {
      /* keyI is a size_t, so keyI_neg stands for -1. */
      if (prior->keyI > 0) {
        prior->keyI--;
      } else if (prior->keyI == 0 && !prior->keyI_neg) {
        prior->keyI_neg = true;
      }
    }
  }

  voxgig_release(refpath);
  voxgig_release(dpath_v);
  voxgig_release(refv);
  voxgig_release(tpath);
  voxgig_release(tval);
  voxgig_release(rval);
  return voxgig_new_skip();
}

/* FORMATTER table */
static voxgig_value* formatter_identity(voxgig_value* k, voxgig_value* v, voxgig_value* parent,
                                        voxgig_value* path, void* ud) {
  (void)k;
  (void)parent;
  (void)path;
  (void)ud;
  return v ? voxgig_retain(v) : voxgig_new_undef();
}
static voxgig_value* formatter_upper(voxgig_value* k, voxgig_value* v, voxgig_value* parent,
                                     voxgig_value* path, void* ud) {
  (void)k;
  (void)parent;
  (void)path;
  (void)ud;
  if (voxgig_is_node(v))
    return v ? voxgig_retain(v) : voxgig_new_undef();
  char* s = voxgig_stringify(v, -1);
  for (char* p = s; *p; p++)
    *p = ascii_upper(*p);
  voxgig_value* out = voxgig_new_string(s);
  free(s);
  return out;
}
static voxgig_value* formatter_lower(voxgig_value* k, voxgig_value* v, voxgig_value* parent,
                                     voxgig_value* path, void* ud) {
  (void)k;
  (void)parent;
  (void)path;
  (void)ud;
  if (voxgig_is_node(v))
    return v ? voxgig_retain(v) : voxgig_new_undef();
  char* s = voxgig_stringify(v, -1);
  for (char* p = s; *p; p++)
    *p = ascii_lower(*p);
  voxgig_value* out = voxgig_new_string(s);
  free(s);
  return out;
}
static voxgig_value* formatter_string(voxgig_value* k, voxgig_value* v, voxgig_value* parent,
                                      voxgig_value* path, void* ud) {
  (void)k;
  (void)parent;
  (void)path;
  (void)ud;
  if (voxgig_is_node(v))
    return v ? voxgig_retain(v) : voxgig_new_undef();
  char* s = voxgig_stringify(v, -1);
  voxgig_value* out = voxgig_new_string(s);
  free(s);
  return out;
}
static bool num_space(char c) {
  return ' ' == c || ('\t' <= c && c <= '\r');
}

static int num_digit_value(char c) {
  if ('0' <= c && c <= '9')
    return c - '0';
  c = (char)(c | 0x20);
  return 'a' <= c && c <= 'f' ? c - 'a' + 10 : 16;
}

/* An unsigned integer in base 2 or 8, as the hexadecimal text strtod rounds correctly. */
static double num_radix(const char* p, const char* e, size_t bits) {
  size_t nd = (size_t)(e - p);
  size_t nbits = nd * bits;
  size_t nhex = (nbits + 3) / 4;
  char* hex = (char*)malloc(nhex + 3);
  if (!hex) {
    fprintf(stderr, "voxgig-struct: out of memory\n");
    abort();
  }
  hex[0] = '0';
  hex[1] = 'x';
  for (size_t h = 0; h < nhex; h++) {
    int v = 0;
    for (size_t k = 0; k < 4; k++) {
      size_t bit = h * 4 + k;
      if (bit < nbits && 1 & ((p[nd - 1 - bit / bits] - '0') >> (bit % bits)))
        v |= 1 << k;
    }
    hex[1 + nhex - h] = "0123456789abcdef"[v];
  }
  hex[2 + nhex] = '\0';
  double d = voxgig_strtod(hex, NULL);
  free(hex);
  return d;
}

/* Number(s) as JavaScript reads text: the whole of it, less ASCII whitespace, as a decimal,
   Infinity, or an unsigned 0x, 0o or 0b integer, and 0 when nothing is left. NaN otherwise,
   for inf and nan too. */
static double js_number(const char* s) {
  const char* p = s;
  while (num_space(*p))
    p++;
  const char* e = p + strlen(p);
  while (p < e && num_space(e[-1]))
    e--;
  if (p == e)
    return 0.0;
  char r = (char)(p[1] | 0x20);
  size_t bits = '0' != p[0] || e - p < 3 ? 0 : 'x' == r ? 4 : 'o' == r ? 3 : 'b' == r ? 1 : 0;
  if (0 < bits) {
    for (const char* q = p + 2; q < e; q++) {
      if ((1 << bits) <= num_digit_value(*q))
        return NAN;
    }
    return 4 == bits ? voxgig_strtod(p, NULL) : num_radix(p + 2, e, bits);
  }
  const char* q = p;
  bool neg = '-' == *q;
  if ('+' == *q || '-' == *q)
    q++;
  if (8 == e - q && 0 == memcmp(q, "Infinity", 8))
    return neg ? -INFINITY : INFINITY;
  size_t nd = 0;
  for (; q < e && '0' <= *q && *q <= '9'; q++)
    nd++;
  if (q < e && '.' == *q) {
    for (q++; q < e && '0' <= *q && *q <= '9'; q++)
      nd++;
  }
  if (0 == nd)
    return NAN;
  if (q < e && 'e' == (*q | 0x20)) {
    q++;
    if (q < e && ('+' == *q || '-' == *q))
      q++;
    const char* x = q;
    while (q < e && '0' <= *q && *q <= '9')
      q++;
    if (x == q)
      return NAN;
  }
  return q == e ? voxgig_strtod(p, NULL) : NAN;
}

/* Number(v) over a scalar: NaN where it holds no number. */
static double js_to_number(const voxgig_value* v) {
  if (voxgig_is_string(v))
    return js_number(voxgig_as_string(v));
  if (voxgig_is_bool(v))
    return voxgig_as_bool(v) ? 1.0 : 0.0;
  return voxgig_is_number(v) ? voxgig_as_double(v) : NAN;
}

/* strcmp in the order of UTF-16 code units, as JavaScript compares text: U+E000 to U+FFFF, which
   0xEE or 0xEF leads in UTF-8, come after every other character. */
static int js_strcmp(const char* a, const char* b) {
  while (*a && *a == *b) {
    a++;
    b++;
  }
  int x = (unsigned char)*a;
  int y = (unsigned char)*b;
  return (0xEE == (x & 0xFE) ? x + 0x10 : x) - (0xEE == (y & 0xFE) ? y + 0x10 : y);
}

/* n | 0: NaN and the infinities are 0, and the rest is truncated and wrapped to 32 bits. */
static int32_t js_int32(double d) {
  if (!isfinite(d))
    return 0;
  double m = fmod(trunc(d), 4294967296.0);
  if (m < 0)
    m += 4294967296.0;
  uint32_t u = (uint32_t)m;
  return u < 0x80000000u ? (int32_t)u : (int32_t)(u - 0x80000000u) - 0x7FFFFFFF - 1;
}

static voxgig_value* formatter_number(voxgig_value* k, voxgig_value* v, voxgig_value* parent,
                                      voxgig_value* path, void* ud) {
  (void)k;
  (void)parent;
  (void)path;
  (void)ud;
  if (voxgig_is_node(v))
    return v ? voxgig_retain(v) : voxgig_new_undef();
  if (voxgig_is_number(v))
    return isnan(voxgig_as_double(v)) ? voxgig_new_int(0) : voxgig_retain(v);
  double d = js_to_number(v);
  if (isnan(d))
    return voxgig_new_int(0);
  if (d == floor(d) && -9223372036854775808.0 <= d && d < 9223372036854775808.0)
    return voxgig_new_int((int64_t)d);
  return voxgig_new_double(d);
}
static voxgig_value* formatter_integer(voxgig_value* k, voxgig_value* v, voxgig_value* parent,
                                       voxgig_value* path, void* ud) {
  (void)k;
  (void)parent;
  (void)path;
  (void)ud;
  if (voxgig_is_node(v))
    return v ? voxgig_retain(v) : voxgig_new_undef();
  return voxgig_new_int((int64_t)js_int32(js_to_number(v)));
}
static voxgig_value* formatter_concat(voxgig_value* k, voxgig_value* v, voxgig_value* parent,
                                      voxgig_value* path, void* ud) {
  (void)parent;
  (void)path;
  (void)ud;
  if ((!k || voxgig_is_undef(k)) && voxgig_is_list(v)) {
    char* buf = NULL;
    size_t len = 0, cap = 0;
    voxgig_list* l = voxgig_as_list(v);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_value* el = l->items[i];
      if (voxgig_is_node(el))
        continue;
      char* s = voxgig_stringify(el, -1);
      size_t sl = strlen(s);
      if (len + sl + 1 > cap) {
        size_t nc = cap == 0 ? 64 : cap;
        while (nc < len + sl + 1)
          nc *= 2;
        buf = (char*)realloc(buf, nc);
        if (!buf)
          abort();
        cap = nc;
      }
      memcpy(buf + len, s, sl);
      len += sl;
      buf[len] = '\0';
      free(s);
    }
    if (!buf)
      buf = xstrdup_t("");
    voxgig_value* out = voxgig_new_string(buf);
    free(buf);
    return out;
  }
  return v ? voxgig_retain(v) : voxgig_new_undef();
}

static voxgig_walkapply_fn formatter_lookup(const char* name) {
  if (strcmp(name, "identity") == 0)
    return formatter_identity;
  if (strcmp(name, "upper") == 0)
    return formatter_upper;
  if (strcmp(name, "lower") == 0)
    return formatter_lower;
  if (strcmp(name, "string") == 0)
    return formatter_string;
  if (strcmp(name, "number") == 0)
    return formatter_number;
  if (strcmp(name, "integer") == 0)
    return formatter_integer;
  if (strcmp(name, "concat") == 0)
    return formatter_concat;
  return NULL;
}

static voxgig_value* tx_FORMAT(voxgig_injection* inj, voxgig_value* val, const char* ref,
                               voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  /* Truncate keys. */
  if (inj->keys.len > 1) {
    for (size_t i = 1; i < inj->keys.len; i++)
      free(inj->keys.data[i]);
    inj->keys.len = 1;
  }
  if (inj->mode != VOXGIG_M_VAL)
    return voxgig_new_undef();

  /* Canonical reads these with `_lookup`, the LITERAL (Group B) read, not
     `getprop`: a stored null is the value, not "no value". Reading them with
     getprop turned `['`$FORMAT`', 'upper', null]` into a format of undefined,
     which stringifies to "" where canonical answers "NULL". */
  voxgig_value* one = voxgig_new_int(1);
  voxgig_value* two = voxgig_new_int(2);
  voxgig_value* namev = voxgig_lookup(inj->parent, one);
  voxgig_value* childv = voxgig_lookup(inj->parent, two);
  voxgig_value* name = namev ? voxgig_retain(namev) : voxgig_new_undef();
  voxgig_value* child = childv ? voxgig_retain(childv) : voxgig_new_undef();
  voxgig_release(one);
  voxgig_release(two);

  const char* tkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  voxgig_value* target = NULL;
  if (inj->nodes_len >= 2)
    target = inj->nodes[inj->nodes_len - 2];
  else if (inj->nodes_len >= 1)
    target = inj->nodes[inj->nodes_len - 1];

  voxgig_injection* cinj = voxgig_inject_child(child, store, inj);
  voxgig_value* resolved = voxgig_retain(cinj->val);

  voxgig_walkapply_fn fmt = NULL;
  if (voxgig_is_func(name)) {
    /* Function name: use injector to walk. */
    /* Wrap injector as walk_apply via lambda-like helper not feasible; treat as injector call. */
  } else if (voxgig_is_string(name)) {
    fmt = formatter_lookup(voxgig_as_string(name));
  }
  if (!fmt) {
    char msg[256];
    snprintf(msg, sizeof(msg), "$FORMAT: unknown format: %s.",
             voxgig_is_string(name) ? voxgig_as_string(name) : "(unknown)");
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(msg));
    voxgig_release(name);
    voxgig_release(child);
    voxgig_release(resolved);
    if (cinj != inj)
      voxgig_inj_free(cinj);
    return voxgig_new_undef();
  }

  voxgig_value* out = voxgig_walk(resolved, fmt, NULL, VOXGIG_MAXDEPTH, NULL);

  voxgig_value* tkeyv = voxgig_new_string(tkey);
  voxgig_setprop(target, tkeyv, out);
  voxgig_release(tkeyv);

  voxgig_release(name);
  voxgig_release(child);
  voxgig_release(resolved);
  if (cinj != inj)
    voxgig_inj_free(cinj);

  return out;
}

static voxgig_value* tx_APPLY(voxgig_injection* inj, voxgig_value* val, const char* ref,
                              voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (!voxgig_check_placement(VOXGIG_M_VAL, "APPLY", VOXGIG_T_LIST, inj))
    return voxgig_new_undef();

  /* args = parent[1..] */
  voxgig_list* pl = voxgig_as_list(inj->parent);
  voxgig_value* args = voxgig_new_list();
  for (size_t i = 1; i < pl->len; i++)
    voxgig_list_push(voxgig_as_list(args), voxgig_retain(pl->items[i]));
  int argT[2] = {VOXGIG_T_FUNCTION, VOXGIG_T_ANY};
  voxgig_value* check = voxgig_injector_args(argT, 2, args);
  voxgig_release(args);
  voxgig_value* err = voxgig_list_get(voxgig_as_list(check), 0);
  if (err && !voxgig_is_undef(err)) {
    char buf[512];
    snprintf(buf, sizeof(buf), "$APPLY: %s", voxgig_as_string(err));
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(buf));
    voxgig_release(check);
    return voxgig_new_undef();
  }
  voxgig_value* apply = voxgig_retain(voxgig_list_get(voxgig_as_list(check), 1));
  voxgig_value* child = voxgig_retain(voxgig_list_get(voxgig_as_list(check), 2));
  voxgig_release(check);

  const char* tkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  voxgig_value* target = NULL;
  if (inj->nodes_len >= 2)
    target = inj->nodes[inj->nodes_len - 2];
  else if (inj->nodes_len >= 1)
    target = inj->nodes[inj->nodes_len - 1];

  voxgig_injection* cinj = voxgig_inject_child(child, store, inj);
  voxgig_value* resolved = voxgig_retain(cinj->val);

  voxgig_value* out = apply->as.fn.fn.inj(cinj, resolved, "", store, apply->as.fn.ud);

  voxgig_value* tkeyv = voxgig_new_string(tkey);
  voxgig_setprop(target, tkeyv, out);
  voxgig_release(tkeyv);

  voxgig_release(apply);
  voxgig_release(child);
  voxgig_release(resolved);
  if (cinj != inj)
    voxgig_inj_free(cinj);

  return out;
}

/* ===========================================================================
 * Validate checkers
 * ===========================================================================*/

static int typename_to_bit(const char* tname) {
  static const struct {
    const char* name;
    int bit;
  } TABLE[] = {
      {"any", VOXGIG_T_ANY},           {"nil", VOXGIG_T_NOVAL},
      {"boolean", VOXGIG_T_BOOLEAN},   {"decimal", VOXGIG_T_DECIMAL},
      {"integer", VOXGIG_T_INTEGER},   {"number", VOXGIG_T_NUMBER},
      {"string", VOXGIG_T_STRING},     {"function", VOXGIG_T_FUNCTION},
      {"symbol", VOXGIG_T_SYMBOL},     {"null", VOXGIG_T_NULL},
      {"list", VOXGIG_T_LIST},         {"map", VOXGIG_T_MAP},
      {"instance", VOXGIG_T_INSTANCE}, {"scalar", VOXGIG_T_SCALAR},
      {"node", VOXGIG_T_NODE},
  };
  for (size_t i = 0; i < sizeof(TABLE) / sizeof(TABLE[0]); i++) {
    if (strcmp(TABLE[i].name, tname) == 0)
      return TABLE[i].bit;
  }
  return 0;
}

static voxgig_value* va_STRING(voxgig_injection* inj, voxgig_value* val, const char* ref,
                               voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* tmp = voxgig_lookup(inj->dparent, keyv);
  voxgig_value* out = tmp ? voxgig_retain(tmp) : voxgig_new_undef();
  voxgig_release(keyv);
  int t = voxgig_typify(out);
  if ((t & VOXGIG_T_STRING) == 0) {
    voxgig_value* msg = _invalid_type_msg(&inj->path, "string", t, out);
    voxgig_list_push(voxgig_as_list(inj->errs), msg);
    return out;
  }
  if (voxgig_string_len(out) == 0) {
    /* Build "Empty string at <path>" message. */
    voxgig_value* lst = voxgig_new_list();
    for (size_t i = 1; i < inj->path.len; i++)
      voxgig_list_push(voxgig_as_list(lst), voxgig_new_string(inj->path.data[i]));
    char* p = voxgig_pathify(lst, 0, 0);
    voxgig_release(lst);
    char buf[512];
    snprintf(buf, sizeof(buf), "Empty string at %s", p);
    free(p);
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(buf));
    return out;
  }
  return out;
}

static voxgig_value* va_TYPE(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)store;
  (void)ud;
  /* tname = ref[1..].toLowerCase() */
  if (!ref || ref[0] != '$')
    return voxgig_new_undef();
  char tname[32];
  size_t rl = strlen(ref);
  size_t cp = rl - 1;
  if (cp >= sizeof(tname))
    cp = sizeof(tname) - 1;
  for (size_t i = 0; i < cp; i++)
    tname[i] = ascii_lower(ref[1 + i]);
  tname[cp] = '\0';
  int typev = typename_to_bit(tname);
  /* $NIL is absent or null. */
  if (0 == strcmp(tname, "nil"))
    typev |= VOXGIG_T_NULL;
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* tmp = voxgig_lookup(inj->dparent, keyv);
  voxgig_value* out = tmp ? voxgig_retain(tmp) : voxgig_new_undef();
  voxgig_release(keyv);
  int t = voxgig_typify(out);
  if ((t & typev) == 0) {
    voxgig_value* msg = _invalid_type_msg(&inj->path, tname, t, out);
    voxgig_list_push(voxgig_as_list(inj->errs), msg);
    return out;
  }
  return out;
}

static voxgig_value* va_ANY(voxgig_injection* inj, voxgig_value* val, const char* ref,
                            voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* tmp = voxgig_lookup(inj->dparent, keyv);
  voxgig_value* out = tmp ? voxgig_retain(tmp) : voxgig_new_undef();
  voxgig_release(keyv);
  return out;
}

static bool _deepequal(voxgig_value* a, voxgig_value* b);

/* A value is the record select tagged when it equals the one meta holds.
   No part of a record equals the whole, so a map inside it never is. */
static bool _tagged(voxgig_value* meta, voxgig_value* val) {
  voxgig_value* record = voxgig_is_map(meta) ? voxgig_map_get(voxgig_as_map(meta), "`$KEY`") : NULL;
  if (!record || voxgig_is_undef(record))
    return false;
  voxgig_value* dkey = voxgig_new_string("$KEY");
  bool haskey = voxgig_haskey(val, dkey);
  voxgig_release(dkey);
  return haskey && (val == record || _deepequal(val, record));
}

/* The keys of a data map that are its own. The $KEY that select tags a
   record with is not one of the record's, though a query can still name it. */
static voxgig_strvec _ownkeys(voxgig_injection* inj, voxgig_value* val) {
  voxgig_strvec keys = voxgig_keysof(val);
  if (!_tagged(inj->meta, val))
    return keys;

  voxgig_strvec own;
  voxgig_strvec_init(&own);
  for (size_t i = 0; i < keys.len; i++) {
    if (0 != strcmp(keys.data[i], "$KEY"))
      voxgig_strvec_push(&own, keys.data[i]);
  }
  voxgig_strvec_free(&keys);
  return own;
}

static voxgig_value* va_CHILD(voxgig_injection* inj, voxgig_value* val, const char* ref,
                              voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (inj->mode == VOXGIG_M_KEYPRE) {
    voxgig_value* keyv = voxgig_new_string(inj->key);
    voxgig_value* childtm = voxgig_getprop(inj->parent, keyv, NULL);
    voxgig_release(keyv);
    const char* pkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
    voxgig_value* pkv = voxgig_new_string(pkey);
    voxgig_value* tval = voxgig_getprop(inj->dparent, pkv, NULL);
    voxgig_release(pkv);
    bool tval_undef = voxgig_is_undef(tval) || voxgig_is_null(tval);
    if (tval_undef) {
      voxgig_release(tval);
      tval = voxgig_new_map();
    } else if (!voxgig_is_map(tval)) {
      /* _validation reports the mismatch, once. */
      voxgig_release(tval);
      voxgig_release(childtm);
      return voxgig_new_undef();
    }
    voxgig_strvec ckeys = _ownkeys(inj, tval);
    for (size_t i = 0; i < ckeys.len; i++) {
      voxgig_value* ckv = voxgig_new_string(ckeys.data[i]);
      voxgig_value* ctm = voxgig_clone(childtm);
      voxgig_setprop(inj->parent, ckv, ctm);
      voxgig_release(ctm);
      voxgig_release(ckv);
      voxgig_strvec_push(&inj->keys, ckeys.data[i]);
    }
    voxgig_strvec_free(&ckeys);
    voxgig_inj_setval(inj, NULL, 0);
    voxgig_release(tval);
    voxgig_release(childtm);
    return voxgig_new_undef();
  }
  if (inj->mode == VOXGIG_M_VAL) {
    if (!voxgig_is_list(inj->parent)) {
      voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string("Invalid $CHILD as value"));
      return voxgig_new_undef();
    }
    voxgig_value* one = voxgig_new_int(1);
    voxgig_value* childtm = voxgig_getprop(inj->parent, one, NULL);
    voxgig_release(one);
    if (!inj->dparent || voxgig_is_undef(inj->dparent)) {
      /* Empty list as default. */
      voxgig_value* nul = NULL;
      voxgig_value* empty = voxgig_new_list();
      (void)nul;
      /* slice(parent, 0, 0, true) — clear parent list. */
      if (voxgig_is_list(inj->parent))
        voxgig_list_clear(voxgig_as_list(inj->parent));
      voxgig_release(empty);
      voxgig_release(childtm);
      return voxgig_new_undef();
    }
    if (!voxgig_is_list(inj->dparent)) {
      inj->keyI = voxgig_list_len(voxgig_as_list(inj->parent));
      voxgig_release(childtm);
      return inj->dparent ? voxgig_retain(inj->dparent) : voxgig_new_undef();
    }
    /* Clone childtm into parent for each item. */
    voxgig_list* dl = voxgig_as_list(inj->dparent);
    voxgig_list_clear(voxgig_as_list(inj->parent));
    for (size_t i = 0; i < dl->len; i++) {
      voxgig_list_push(voxgig_as_list(inj->parent), voxgig_clone(childtm));
    }
    voxgig_release(childtm);

    /* NOTE: modifying inj! This extends the child value loop in inject
       to cover every cloned child. */
    size_t plen = voxgig_list_len(voxgig_as_list(inj->parent));
    for (size_t ckeyI = inj->keys.len; ckeyI < plen; ckeyI++) {
      char kbuf[32];
      snprintf(kbuf, sizeof(kbuf), "%zu", ckeyI);
      voxgig_strvec_push(&inj->keys, kbuf);
    }

    /* Restart the child value loop at the first element (the loop
       increments keyI on resume) so that the first element is also
       validated against the child template. */
    inj->keyI = 0;
    inj->keyI_neg = true;

    /* SKIP leaves the cloned child template in place at the first
       element so the resumed loop can validate it. */
    return voxgig_new_skip();
  }
  return voxgig_new_undef();
}

/* Forward decl for use in the counting directives and select. */
voxgig_value* voxgig_validate(voxgig_value* data, voxgig_value* spec, voxgig_injection* injdef);

/* The n parts joined into a new buffer. The caller frees the result. */
static char* _concat(size_t n, const char* const* parts) {
  size_t len = 0;
  for (size_t i = 0; i < n; i++)
    len += strlen(parts[i]);
  char* out = (char*)malloc(len + 1);
  if (!out)
    abort();
  char* at = out;
  for (size_t i = 0; i < n; i++) {
    size_t plen = strlen(parts[i]);
    memcpy(at, parts[i], plen);
    at += plen;
  }
  *at = '\0';
  return out;
}

/* pathify(inj.path, 1, endin). The caller frees the result. */
static char* _fieldpath(voxgig_injection* inj, size_t endin) {
  voxgig_value* lst = voxgig_new_list();
  for (size_t i = 1; i + endin < inj->path.len; i++)
    voxgig_list_push(voxgig_as_list(lst), voxgig_new_string(inj->path.data[i]));
  char* ps = voxgig_pathify(lst, 0, 0);
  voxgig_release(lst);
  return ps;
}

/* A spec as an error message shows it: each `$NAME` marker in it lowered to
   name (R_TRANSFORM_NAME). The caller frees the result. */
static char* _specdesc(voxgig_value* tval) {
  char* s = voxgig_stringify(tval, -1);
  size_t sl = strlen(s);
  char* ls = (char*)malloc(sl + 1);
  size_t lw = 0;
  for (size_t k = 0; k < sl; k++) {
    if (k + 2 < sl && s[k] == '`' && s[k + 1] == '$' && s[k + 2] >= 'A' && s[k + 2] <= 'Z') {
      size_t e = k + 2;
      while (e < sl && s[e] >= 'A' && s[e] <= 'Z')
        e++;
      if (e < sl && s[e] == '`') {
        for (size_t q = k + 2; q < e; q++)
          ls[lw++] = (char)(s[q] - 'A' + 'a');
        k = e;
        continue;
      }
    }
    ls[lw++] = s[k];
  }
  ls[lw] = '\0';
  free(s);
  return ls;
}

/* The alternatives of a list directive from index first, described and joined
   with ", ". The caller frees the result. */
static char* _describe(voxgig_list* pl, size_t first) {
  char* out = xstrdup_t("");
  size_t len = 0;
  for (size_t i = first; i < pl->len; i++) {
    char* s = _specdesc(pl->items[i]);
    size_t sl = strlen(s);
    char* grown = (char*)realloc(out, len + sl + 3);
    if (!grown)
      abort();
    out = grown;
    if (i > first) {
      memcpy(out + len, ", ", 2);
      len += 2;
    }
    memcpy(out + len, s, sl + 1);
    len += sl;
    free(s);
  }
  return out;
}

static void _pushmsg(voxgig_injection* inj, char* msg) {
  voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(msg));
  free(msg);
}

static void _notfirst(voxgig_injection* inj, const char* name) {
  char* field = _fieldpath(inj, 1);
  _pushmsg(inj, _concat(5, (const char*[]){"The ", name, " validator at field ", field,
                                           " must be the first element of an array."}));
  free(field);
}

/* Drop the last element of a path: slice(path, 0, -1). */
static void _droplast(voxgig_strvec* path) {
  if (path->len > 0) {
    free(path->data[path->len - 1]);
    path->len--;
  }
}

/* The data value at a list directive's slot, read literally from the parent
   injection so that a null stays a value. Owned. */
static voxgig_value* _slotval(voxgig_injection* inj) {
  voxgig_value* found = inj->dparent;
  if (inj->prior) {
    voxgig_value* key = voxgig_new_string(inj->prior->key);
    found = voxgig_lookup(inj->prior->dparent, key);
    voxgig_release(key);
  }
  return found ? voxgig_retain(found) : voxgig_new_undef();
}

/* JSON equality: numbers by value, other scalars by type and value, lists in
   order, maps by key in any order. voxgig_equals compares exactly so. */
static bool _deepequal(voxgig_value* a, voxgig_value* b) {
  return voxgig_equals(a, b);
}

/* Every member val has is in out, unchanged. A member only out has is a
   default the spec supplied, and is ignored. So is the tag of a tagged
   record, which a closed spec passes over and does not give back. */
static bool _keeps(voxgig_value* val, voxgig_value* out, bool tagged) {
  if (!val || voxgig_is_undef(val))
    return true;

  if (0 == ((VOXGIG_T_LIST | VOXGIG_T_MAP) & voxgig_typify(val)) ||
      voxgig_is_list(val) != voxgig_is_list(out) || !voxgig_is_node(out))
    return _deepequal(val, out);

  voxgig_strvec keys = voxgig_keysof(val);
  bool kept = true;
  for (size_t i = 0; kept && i < keys.len; i++) {
    if (tagged && 0 == strcmp(keys.data[i], "$KEY"))
      continue;
    voxgig_value* key = voxgig_new_string(keys.data[i]);
    kept = _keeps(voxgig_lookup(val, key), voxgig_lookup(out, key), false);
    voxgig_release(key);
  }
  voxgig_strvec_free(&keys);
  return kept;
}

/* The types each name takes that a trial can check by itself. */
static const struct {
  const char* key;
  int type;
} NAMEDTYPES[] = {
    {"$STRING", VOXGIG_T_STRING},     {"$NUMBER", VOXGIG_T_NUMBER},
    {"$INTEGER", VOXGIG_T_INTEGER},   {"$DECIMAL", VOXGIG_T_DECIMAL},
    {"$BOOLEAN", VOXGIG_T_BOOLEAN},   {"$NIL", VOXGIG_T_NOVAL | VOXGIG_T_NULL},
    {"$MAP", VOXGIG_T_MAP},           {"$LIST", VOXGIG_T_LIST},
    {"$FUNCTION", VOXGIG_T_FUNCTION}, {"$INSTANCE", VOXGIG_T_INSTANCE},
};

/* The types a spec takes when it is one type name, else 0, which is also the
   answer for a name the caller gave a checker. */
static int _nametype(const voxgig_value* spec, const voxgig_value* store) {
  if (!voxgig_is_string(spec))
    return 0;

  const char* name = voxgig_as_string(spec);
  size_t len = voxgig_string_len(spec);
  if (len < 3 || '`' != name[0] || '`' != name[len - 1])
    return 0;

  for (size_t i = 0; i < sizeof(NAMEDTYPES) / sizeof(NAMEDTYPES[0]); i++) {
    const char* key = NAMEDTYPES[i].key;
    if (strlen(key) != len - 2 || 0 != memcmp(key, name + 1, len - 2))
      continue;

    const voxgig_value* held = voxgig_map_get(voxgig_as_map(store), key);
    if (!held || !voxgig_is_func(held) || VOXGIG_FUNC_INJECTOR != held->as.fn.kind)
      return 0;
    return (0 == i ? va_STRING : va_TYPE) == held->as.fn.fn.inj ? NAMEDTYPES[i].type : 0;
  }
  return 0;
}

/* A spec admits a value when validating the value against it finds no error
   and gives back the value as it is. */
static bool _admits(voxgig_value* val, voxgig_value* spec, voxgig_injection* inj,
                    voxgig_value* store, voxgig_value* meta) {
  /* A type name needs no validation, but for a node, a function and NaN. */
  int namet = _nametype(spec, store);
  if (0 < namet) {
    int valt = voxgig_typify(val);
    if (0 == (namet & valt))
      return false;
    if (voxgig_is_string(val))
      return 0 < voxgig_string_len(val);
    if (0 < ((VOXGIG_T_NUMBER | VOXGIG_T_BOOLEAN | VOXGIG_T_NULL) & valt) || !val ||
        voxgig_is_undef(val))
      return true;
  }

  voxgig_value* mlist = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(mlist), voxgig_new_map());
  voxgig_list_push(voxgig_as_list(mlist), voxgig_retain(store));
  voxgig_value* vstore = voxgig_merge(mlist, 1);
  voxgig_release(mlist);
  voxgig_map_set(voxgig_as_map(vstore), "$TOP", voxgig_retain(val));

  voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
  sub->extra = vstore;
  voxgig_release(sub->meta);
  voxgig_value* vmeta = meta ? meta : inj->meta;
  sub->meta = voxgig_retain(vmeta);

  voxgig_value* out = voxgig_validate(val, spec, sub);
  bool admits =
      0 == voxgig_list_len(voxgig_as_list(sub->errs)) && _keeps(val, out, _tagged(vmeta, val));

  voxgig_release(out);
  voxgig_inj_free(sub);
  voxgig_release(vstore);
  return admits;
}

static void _openquery(voxgig_value* q);

/* A condition admits a value as a select query would: its maps are open and
   its literals are what the value has to equal. */
static bool _admitsquery(voxgig_value* val, voxgig_value* cond, voxgig_injection* inj,
                         voxgig_value* store) {
  voxgig_value* query = voxgig_clone(cond);
  _openquery(query);

  voxgig_value* mlist = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(mlist), voxgig_new_map());
  voxgig_list_push(voxgig_as_list(mlist), voxgig_retain(inj->meta));
  voxgig_value* meta = voxgig_merge(mlist, 1);
  voxgig_release(mlist);
  voxgig_map_set(voxgig_as_map(meta), "`$EXACT`", voxgig_new_bool(true));

  bool admits = _admits(val, query, inj, store, meta);

  voxgig_release(meta);
  voxgig_release(query);
  return admits;
}

/* A natural number, into *nat. A decimal with an integral value counts, as JavaScript does
   not tell 2.0 from 2. */
static bool _isnat(voxgig_value* n, int64_t* nat) {
  if (voxgig_is_int(n)) {
    *nat = voxgig_as_int(n);
    return 0 <= *nat;
  }
  if (!voxgig_is_double(n))
    return false;
  double d = voxgig_as_double(n);
  if (d < 0 || (double)INT64_MAX <= d || floor(d) != d)
    return false;
  *nat = (int64_t)d;
  return true;
}

/* The bounds of a $NOF count, and the words for it. False when the count is
   invalid. Without a max, the bound is the number of specs. */
static bool _nofcount(voxgig_value* count, int64_t numtvals, int64_t* lo, int64_t* hi, char* desc,
                      size_t desclen) {
  if (_isnat(count, lo)) {
    *hi = *lo;
    if (0 == *lo)
      snprintf(desc, desclen, "none");
    else
      snprintf(desc, desclen, "exactly %lld", (long long)*lo);
    return true;
  }

  voxgig_value* mink = voxgig_new_string("min");
  voxgig_value* maxk = voxgig_new_string("max");
  voxgig_value* min = voxgig_lookup(count, mink);
  voxgig_value* max = voxgig_lookup(count, maxk);
  voxgig_release(mink);
  voxgig_release(maxk);
  bool hasmin = min && !voxgig_is_undef(min);
  bool hasmax = max && !voxgig_is_undef(max);

  *lo = 0;
  *hi = numtvals;
  bool valid =
      voxgig_is_map(count) && 0 < voxgig_map_len(voxgig_as_map(count)) &&
      voxgig_map_len(voxgig_as_map(count)) == (size_t)(hasmin ? 1 : 0) + (hasmax ? 1 : 0) &&
      (!hasmin || _isnat(min, lo)) && (!hasmax || _isnat(max, hi)) &&
      (!hasmin || !hasmax || *lo <= *hi);
  if (!valid)
    return false;

  if (!hasmax)
    snprintf(desc, desclen, "at least %lld", (long long)*lo);
  else if (0 == *hi)
    snprintf(desc, desclen, "none");
  else if (!hasmin)
    snprintf(desc, desclen, "at most %lld", (long long)*hi);
  else if (*lo == *hi)
    snprintf(desc, desclen, "exactly %lld", (long long)*lo);
  else
    snprintf(desc, desclen, "%lld to %lld", (long long)*lo, (long long)*hi);
  return true;
}

/* The caller frees the result. */
static char* _restmsg(const char* field, const char* problem) {
  return _concat(3, (const char*[]){"The $REST validator at field ", field, problem});
}

static bool _haskey(const voxgig_strvec* keys, const char* key) {
  for (size_t i = 0; i < keys->len; i++) {
    if (0 == strcmp(keys->data[i], key))
      return true;
  }
  return false;
}

/* The members a spec does not name: the map form is a key, the list form a
   tuple's last item. Each places clones of its spec for the loop to check. */
static voxgig_value* va_REST(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (inj->mode == VOXGIG_M_KEYPRE) {
    voxgig_value* keyv = voxgig_new_string(inj->key);
    voxgig_value* stored = voxgig_lookup(inj->parent, keyv);
    voxgig_value* resttm = stored ? voxgig_retain(stored) : voxgig_new_undef();
    voxgig_release(keyv);
    const char* pkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
    voxgig_value* pkv = voxgig_new_string(pkey);
    voxgig_value* tval = voxgig_getprop(inj->dparent, pkv, NULL);
    voxgig_release(pkv);

    if (voxgig_is_map(tval)) {
      voxgig_strvec ckeys = _ownkeys(inj, tval);
      for (size_t i = 0; i < ckeys.len; i++) {
        if (_haskey(&inj->keys, ckeys.data[i]))
          continue;
        voxgig_value* ckv = voxgig_new_string(ckeys.data[i]);
        voxgig_value* ctm = voxgig_clone(resttm);
        voxgig_setprop(inj->parent, ckv, ctm);
        voxgig_release(ctm);
        voxgig_release(ckv);
        voxgig_strvec_push(&inj->keys, ckeys.data[i]);
      }
      voxgig_strvec_free(&ckeys);
    }

    voxgig_inj_setval(inj, NULL, 0);
    voxgig_release(tval);
    voxgig_release(resttm);
    return voxgig_new_undef();
  }

  voxgig_injection* prior = inj->prior;
  if (inj->mode != VOXGIG_M_VAL || !prior || !voxgig_is_list(prior->parent) || 0 != inj->keyI ||
      inj->keyI_neg) {
    char* field = _fieldpath(inj, 0);
    _pushmsg(inj, _restmsg(field, " must be the last element of an array."));
    free(field);
    return voxgig_new_undef();
  }

  inj->keyI = inj->keys.len;
  voxgig_release(prior->modify_val);
  prior->modify_val = NULL;

  voxgig_value* tuple = prior->parent;
  int64_t slot = strtoll(prior->key, NULL, 10);
  voxgig_value* dlist = prior->dparent;
  int64_t numitems = voxgig_is_list(dlist) ? (int64_t)voxgig_list_len(voxgig_as_list(dlist)) : 0;

  if (numitems <= slot) {
    voxgig_inj_setval(inj, NULL, 2);
    return voxgig_new_skip();
  }

  /* Held: the first clone replaces the $REST list that holds the template. */
  voxgig_value* one = voxgig_new_int(1);
  voxgig_value* found = voxgig_lookup(inj->parent, one);
  voxgig_release(one);
  voxgig_value* resttm = found ? voxgig_retain(found) : voxgig_new_undef();
  for (int64_t i = slot; i < numitems; i++) {
    voxgig_value* iv = voxgig_new_int(i);
    voxgig_value* ctm = voxgig_clone(resttm);
    voxgig_setprop(tuple, iv, ctm);
    voxgig_release(ctm);
    voxgig_release(iv);
  }
  voxgig_release(resttm);
  for (size_t i = prior->keys.len; i < (size_t)numitems; i++) {
    char kbuf[32];
    snprintf(kbuf, sizeof(kbuf), "%zu", i);
    voxgig_strvec_push(&prior->keys, kbuf);
  }

  /* keyI is a size_t, so keyI_neg stands for -1. */
  if (prior->keyI > 0) {
    prior->keyI--;
  } else if (!prior->keyI_neg) {
    prior->keyI_neg = true;
  }
  return voxgig_new_skip();
}

static voxgig_value* va_EXACT(voxgig_injection* inj, voxgig_value* val, const char* ref,
                              voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (inj->mode != VOXGIG_M_VAL) {
    voxgig_value* keyv = voxgig_new_string(inj->key);
    voxgig_delprop(inj->parent, keyv);
    voxgig_release(keyv);
    return voxgig_new_undef();
  }
  if (!voxgig_is_list(inj->parent) || inj->keyI != 0) {
    _notfirst(inj, "$EXACT");
    return voxgig_new_undef();
  }

  voxgig_value* cval = _slotval(inj);

  inj->keyI = inj->keys.len;

  /* Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list. */
  voxgig_inj_setval(inj, cval, 2);

  _droplast(&inj->path);

  voxgig_list* pl = voxgig_as_list(inj->parent);
  if (pl->len <= 1) {
    char* field = _fieldpath(inj, 1);
    _pushmsg(inj, _concat(3, (const char*[]){"The $EXACT validator at field ", field,
                                             " must have at least one argument."}));
    free(field);
    voxgig_release(cval);
    return voxgig_new_skip();
  }

  for (size_t i = 1; i < pl->len; i++) {
    if (_deepequal(pl->items[i], cval)) {
      voxgig_release(cval);
      return voxgig_new_skip();
    }
  }

  char* valdesc = _describe(pl, 1);
  char* needtype =
      _concat(4, (const char*[]){inj->path.len <= 1 ? "value " : "", "exactly equal to ",
                                 2 == pl->len ? "" : "one of ", valdesc});
  voxgig_list_push(voxgig_as_list(inj->errs),
                   _invalid_type_msg(&inj->path, needtype, voxgig_typify(cval), cval));
  free(needtype);
  free(valdesc);
  voxgig_release(cval);
  return voxgig_new_skip();
}

/* The counting list directives. Without a count, every spec has to admit. */
static voxgig_value* _validatecount(voxgig_injection* inj, voxgig_value* store, const char* name,
                                    bool counted) {
  if (inj->mode != VOXGIG_M_VAL)
    return voxgig_new_undef();

  if (!voxgig_is_list(inj->parent) || inj->keyI != 0) {
    _notfirst(inj, name);
    return voxgig_new_undef();
  }

  voxgig_value* cval = _slotval(inj);

  inj->keyI = inj->keys.len;

  /* Replace the directive's list with the data value. Each return is SKIP, so
     that inject leaves the detached list alone and validates nothing in it. */
  voxgig_inj_setval(inj, cval, 2);

  _droplast(&inj->path);

  voxgig_list* pl = voxgig_as_list(inj->parent);
  size_t first = counted ? 2 : 1;
  voxgig_value* count = counted && 1 < pl->len ? pl->items[1] : NULL;
  size_t numtvals = first < pl->len ? pl->len - first : 0;
  char* field = _fieldpath(inj, 0);

  if (0 == numtvals) {
    _pushmsg(inj,
             _concat(5, (const char*[]){"The ", name, " validator at field ", field,
                                        counted ? " must have a count and at least one argument."
                                                : " must have at least one argument."}));
    free(field);
    voxgig_release(cval);
    return voxgig_new_skip();
  }

  int64_t lo = (int64_t)numtvals;
  int64_t hi = (int64_t)numtvals;
  char countdesc[64] = "all";
  if (counted && !_nofcount(count, (int64_t)numtvals, &lo, &hi, countdesc, sizeof(countdesc))) {
    char* countstr = voxgig_stringify(count, -1);
    _pushmsg(inj, _concat(7, (const char*[]){"The ", name, " validator at field ", field,
                                             " has an invalid count: ", countstr, "."}));
    free(countstr);
    free(field);
    voxgig_release(cval);
    return voxgig_new_skip();
  }
  free(field);

  int64_t admitted = 0;
  for (size_t tI = 0; tI < numtvals; tI++) {
    int64_t left = (int64_t)(numtvals - tI);

    /* Stop once the specs left cannot change the verdict. */
    if (hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi))
      break;

    if (_admits(cval, pl->items[first + tI], inj, store, NULL))
      admitted++;
  }

  if (admitted < lo || hi < admitted) {
    char* valdesc = _describe(pl, first);
    char* needtype = _concat(3, (const char*[]){countdesc, " of ", valdesc});
    voxgig_list_push(voxgig_as_list(inj->errs),
                     _invalid_type_msg(&inj->path, needtype, voxgig_typify(cval), cval));
    free(needtype);
    free(valdesc);
  }

  voxgig_release(cval);
  return voxgig_new_skip();
}

/* Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
   count is an integer, or a map holding min, max or both. */
static voxgig_value* va_NOF(voxgig_injection* inj, voxgig_value* val, const char* ref,
                            voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  return _validatecount(inj, store, "$NOF", true);
}

/* Every spec admits the value: ['`$ALL`', spec, ...]. */
static voxgig_value* va_ALL(voxgig_injection* inj, voxgig_value* val, const char* ref,
                            voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  return _validatecount(inj, store, "$ALL", false);
}

/* A map member that holds a value, or NULL. */
static voxgig_value* _given(voxgig_value* v) {
  return v && !voxgig_is_undef(v) ? v : NULL;
}

/* The bounds of a $LEN bound, with -1 for no maximum, and the words for it.
   NULL when the bound is invalid. The caller frees the result. */
static char* _lenbound(voxgig_value* bound, int64_t* lo, int64_t* hi) {
  char countdesc[64];
  if (!_nofcount(bound, -1, lo, hi, countdesc, sizeof(countdesc)))
    return NULL;

  char desc[96];
  if (*lo == *hi)
    snprintf(desc, sizeof(desc), "of length %lld", (long long)*lo);
  else if (-1 == *hi)
    snprintf(desc, sizeof(desc), "of length at least %lld", (long long)*lo);
  else if (0 == *lo)
    snprintf(desc, sizeof(desc), "of length at most %lld", (long long)*hi);
  else
    snprintf(desc, sizeof(desc), "of length %lld to %lld", (long long)*lo, (long long)*hi);
  return xstrdup_t(desc);
}

/* The words for a $RANGE bound. NULL when the bound is invalid. The caller
   frees the result. */
static char* _rangedesc(voxgig_value* bound) {
  if (!voxgig_is_map(bound))
    return NULL;

  voxgig_map* bm = voxgig_as_map(bound);
  voxgig_value* min = _given(voxgig_map_get(bm, "min"));
  voxgig_value* max = _given(voxgig_map_get(bm, "max"));
  voxgig_value* gt = _given(voxgig_map_get(bm, "gt"));
  voxgig_value* lt = _given(voxgig_map_get(bm, "lt"));
  voxgig_value* lower = min ? min : gt;
  voxgig_value* upper = max ? max : lt;

  voxgig_value* given[] = {min, max, gt, lt};
  size_t numgiven = 0;
  for (size_t i = 0; i < sizeof(given) / sizeof(given[0]); i++) {
    if (given[i] && 0 == (VOXGIG_T_NUMBER & voxgig_typify(given[i])))
      return NULL;
    numgiven += given[i] ? 1 : 0;
  }

  bool valid = 0 < voxgig_map_len(bm) && voxgig_map_len(bm) == numgiven && (!min || !gt) &&
               (!max || !lt) &&
               (!lower || !upper || voxgig_as_double(lower) <= voxgig_as_double(upper));
  if (!valid)
    return NULL;

  char* lowerstr = lower ? voxgig_stringify(lower, -1) : NULL;
  char* upperstr = upper ? voxgig_stringify(upper, -1) : NULL;
  const char* parts[5];
  size_t numparts = 0;
  if (lower) {
    parts[numparts++] = min ? "at least " : "greater than ";
    parts[numparts++] = lowerstr;
  }
  if (lower && upper)
    parts[numparts++] = " and ";
  if (upper) {
    parts[numparts++] = max ? "at most " : "less than ";
    parts[numparts++] = upperstr;
  }
  char* desc = _concat(numparts, parts);
  free(lowerstr);
  free(upperstr);
  return desc;
}

/* A string, list or map whose length is within lo and hi, where hi is -1 for
   no maximum. A string counts the UTF-8 bytes that start a code point. */
static bool _inlength(voxgig_injection* inj, voxgig_value* val, int64_t lo, int64_t hi) {
  int64_t len = voxgig_size(val);
  if (voxgig_is_map(val)) {
    voxgig_strvec own = _ownkeys(inj, val);
    len = (int64_t)own.len;
    voxgig_strvec_free(&own);
  } else if (voxgig_is_string(val)) {
    const char* s = voxgig_as_string(val);
    size_t slen = voxgig_string_len(val);
    len = 0;
    for (size_t i = 0; i < slen; i++)
      len += 0x80 != ((unsigned char)s[i] & 0xC0) ? 1 : 0;
  }
  return lo <= len && (-1 == hi || len <= hi);
}

/* -1, 0 or 1 as a is below, at or above b. A double may hold two integers as one, so
   they compare as integers. */
static int _numcmp(const voxgig_value* a, const voxgig_value* b) {
  if (voxgig_is_int(a) && voxgig_is_int(b)) {
    int64_t x = voxgig_as_int(a), y = voxgig_as_int(b);
    return (x > y) - (x < y);
  }
  double x = voxgig_as_double(a), y = voxgig_as_double(b);
  return (x > y) - (x < y);
}

/* A number within a valid $RANGE bound. */
static bool _inrange(voxgig_value* bound, voxgig_value* val) {
  voxgig_map* bm = voxgig_as_map(bound);
  voxgig_value* min = _given(voxgig_map_get(bm, "min"));
  voxgig_value* max = _given(voxgig_map_get(bm, "max"));
  voxgig_value* gt = _given(voxgig_map_get(bm, "gt"));
  voxgig_value* lt = _given(voxgig_map_get(bm, "lt"));

  return (!min || _numcmp(min, val) <= 0) && (!max || _numcmp(val, max) <= 0) &&
         (!gt || _numcmp(gt, val) < 0) && (!lt || _numcmp(val, lt) < 0);
}

/* A $LIKE pattern compiled by the in-tree engine in regex.c. NULL unless it
   compiles. The caller frees the result with voxgig_regex_free. */
static voxgig_regex* _likere(voxgig_value* pattern) {
  return voxgig_is_string(pattern) ? voxgig_re_compile(voxgig_as_string(pattern)) : NULL;
}

/* The bounding list directives: a bound or pattern, then at most one spec that also admits. */
static voxgig_value* _validatebound(voxgig_injection* inj, voxgig_value* store, const char* name) {
  if (inj->mode != VOXGIG_M_VAL)
    return voxgig_new_undef();

  if (!voxgig_is_list(inj->parent) || inj->keyI != 0) {
    _notfirst(inj, name);
    return voxgig_new_undef();
  }

  voxgig_value* cval = _slotval(inj);

  inj->keyI = inj->keys.len;

  /* As for the counting directives: SKIP keeps inject off the detached list. */
  voxgig_inj_setval(inj, cval, 2);

  _droplast(&inj->path);

  voxgig_list* pl = voxgig_as_list(inj->parent);
  size_t nargs = 0 < pl->len ? pl->len - 1 : 0;
  char* field = _fieldpath(inj, 0);
  bool islen = 0 == strcmp("$LEN", name);
  bool islike = 0 == strcmp("$LIKE", name);
  const char* argname = islike ? "pattern" : "bound";

  if (nargs < 1 || 2 < nargs) {
    _pushmsg(inj, _concat(7, (const char*[]){"The ", name, " validator at field ", field,
                                             " must have a ", argname, " and at most one spec."}));
    free(field);
    voxgig_release(cval);
    return voxgig_new_skip();
  }

  voxgig_value* bound = pl->items[1];
  voxgig_regex* like = islike ? _likere(bound) : NULL;
  int64_t lo = 0;
  int64_t hi = 0;
  char* desc = NULL;
  if (islen)
    desc = _lenbound(bound, &lo, &hi);
  else if (islike)
    desc = like ? _concat(3, (const char*[]){"like /", voxgig_as_string(bound), "/"}) : NULL;
  else
    desc = _rangedesc(bound);

  if (!desc) {
    char* boundstr = voxgig_stringify(bound, -1);
    _pushmsg(inj, _concat(9, (const char*[]){"The ", name, " validator at field ", field,
                                             " has an invalid ", argname, ": ", boundstr, "."}));
    free(boundstr);
    free(field);
    voxgig_regex_free(like);
    voxgig_release(cval);
    return voxgig_new_skip();
  }
  free(field);

  int ctype = voxgig_typify(cval);
  int needbits = islen    ? VOXGIG_T_STRING | VOXGIG_T_LIST | VOXGIG_T_MAP
                 : islike ? VOXGIG_T_STRING
                          : VOXGIG_T_NUMBER;
  char* needtype = NULL;

  /* One error at most: the spec's, then the type's, then the bound's. */
  if (2 == nargs && !_admits(cval, pl->items[2], inj, store, NULL))
    needtype = _specdesc(pl->items[2]);
  else if (0 == (needbits & ctype))
    needtype = xstrdup_t(islen ? "string, list or map" : islike ? "string" : "number");
  else if (!(islen    ? _inlength(inj, cval, lo, hi)
             : islike ? voxgig_re_test_re(like, voxgig_as_string(cval))
                      : _inrange(bound, cval)))
    needtype = _concat(2, (const char*[]){inj->path.len <= 1 ? "value " : "", desc});

  if (needtype) {
    voxgig_list_push(voxgig_as_list(inj->errs),
                     _invalid_type_msg(&inj->path, needtype, ctype, cval));
    free(needtype);
  }

  free(desc);
  voxgig_regex_free(like);
  voxgig_release(cval);
  return voxgig_new_skip();
}

/* The value's length is within a bound: ['`$LEN`', bound, spec?], where the
   bound is as for a $NOF count. A string's length is in code points. */
static voxgig_value* va_LEN(voxgig_injection* inj, voxgig_value* val, const char* ref,
                            voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  return _validatebound(inj, store, "$LEN");
}

/* The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
   bound holds min or gt, max or lt, or one of each. */
static voxgig_value* va_RANGE(voxgig_injection* inj, voxgig_value* val, const char* ref,
                              voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  return _validatebound(inj, store, "$RANGE");
}

static voxgig_value* va_LIKE(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  return _validatebound(inj, store, "$LIKE");
}

/* The caller frees the result. */
static char* _keyonlymsg(const char* name, voxgig_injection* inj) {
  char* field = _fieldpath(inj, 0);
  char* msg = _concat(
      5, (const char*[]){"The ", name, " validator at field ", field, " must be a key of a map."});
  free(field);
  return msg;
}

/* The data map a key directive's map spec stands for. Owned. */
static voxgig_value* _keydata(voxgig_injection* inj) {
  const char* pkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  voxgig_value* pkv = voxgig_new_string(pkey);
  voxgig_value* tval = voxgig_getprop(inj->dparent, pkv, NULL);
  voxgig_release(pkv);
  return tval;
}

/* The directive's own value in its map spec, read literally. Owned. */
static voxgig_value* _keyspec(voxgig_injection* inj) {
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* found = voxgig_lookup(inj->parent, keyv);
  voxgig_release(keyv);
  return found ? voxgig_retain(found) : voxgig_new_undef();
}

/* Every key of the data map is admitted by a spec: { '`$KEYS`': spec }. */
static voxgig_value* va_KEYS(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (inj->mode != VOXGIG_M_KEYPRE) {
    _pushmsg(inj, _keyonlymsg("$KEYS", inj));
    return voxgig_new_undef();
  }

  voxgig_value* keyspec = _keyspec(inj);
  voxgig_value* tval = _keydata(inj);

  if (voxgig_is_map(tval)) {
    voxgig_strvec ckeys = _ownkeys(inj, tval);
    for (size_t i = 0; i < ckeys.len; i++) {
      voxgig_value* ckv = voxgig_new_string(ckeys.data[i]);
      if (!_admits(ckv, keyspec, inj, store, NULL)) {
        char* field = _fieldpath(inj, 1);
        char* desc = _specdesc(keyspec);
        _pushmsg(inj, _concat(7, (const char*[]){"Expected key ", ckeys.data[i], " at field ",
                                                 field, " to match ", desc, "."}));
        free(desc);
        free(field);
      }
      voxgig_release(ckv);
    }
    voxgig_strvec_free(&ckeys);
  }

  voxgig_inj_setval(inj, NULL, 0);
  voxgig_release(tval);
  voxgig_release(keyspec);
  return voxgig_new_undef();
}

/* The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
   Each gets a clone of its pattern's spec, or of every one that finds it under $ALL. */
static voxgig_value* va_MATCH(voxgig_injection* inj, voxgig_value* val, const char* ref,
                              voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (inj->mode != VOXGIG_M_KEYPRE) {
    _pushmsg(inj, _keyonlymsg("$MATCH", inj));
    return voxgig_new_undef();
  }

  voxgig_value* matchtm = _keyspec(inj);
  voxgig_value* tval = _keydata(inj);
  char* path = _fieldpath(inj, 1);
  char* field = _concat(2, (const char*[]){"The $MATCH validator at field ", path});
  free(path);

  voxgig_inj_setval(inj, NULL, 0);

  /* Patterns name keys, so the map is closed even when they find none. */
  if (inj->prior)
    inj->prior->named = true;

  voxgig_strvec pats;
  voxgig_strvec_init(&pats);
  voxgig_regex** likes = NULL;
  bool valid = voxgig_is_map(matchtm);

  if (!valid) {
    _pushmsg(inj, _concat(2, (const char*[]){field, " must be a map of patterns."}));
  } else {
    pats = voxgig_keysof(matchtm);
    likes = (voxgig_regex**)calloc(pats.len + 1, sizeof(voxgig_regex*));
    if (!likes)
      abort();
    for (size_t pI = 0; valid && pI < pats.len; pI++) {
      voxgig_value* pat = voxgig_new_string(pats.data[pI]);
      likes[pI] = _likere(pat);
      voxgig_release(pat);
      if (!likes[pI]) {
        _pushmsg(inj, _concat(4, (const char*[]){field, " has an invalid pattern: ", pats.data[pI],
                                                 "."}));
        valid = false;
      }
    }
  }

  if (valid && voxgig_is_map(tval)) {
    voxgig_strvec ckeys = _ownkeys(inj, tval);
    for (size_t i = 0; i < ckeys.len; i++) {
      if (_haskey(&inj->keys, ckeys.data[i]))
        continue;

      voxgig_value* found = voxgig_new_list();
      for (size_t pI = 0; pI < pats.len; pI++) {
        if (voxgig_re_test_re(likes[pI], ckeys.data[i])) {
          voxgig_value* pv = voxgig_new_string(pats.data[pI]);
          voxgig_list_push(voxgig_as_list(found), voxgig_clone(voxgig_lookup(matchtm, pv)));
          voxgig_release(pv);
        }
      }

      voxgig_list* fl = voxgig_as_list(found);
      if (0 < fl->len) {
        voxgig_value* ctm = NULL;
        if (1 == fl->len) {
          ctm = voxgig_retain(fl->items[0]);
        } else {
          ctm = voxgig_new_list();
          voxgig_list_push(voxgig_as_list(ctm), voxgig_new_string("`$ALL`"));
          for (size_t iI = 0; iI < fl->len; iI++)
            voxgig_list_push(voxgig_as_list(ctm), voxgig_retain(fl->items[iI]));
        }
        voxgig_value* ckv = voxgig_new_string(ckeys.data[i]);
        voxgig_setprop(inj->parent, ckv, ctm);
        voxgig_release(ckv);
        voxgig_release(ctm);
        voxgig_strvec_push(&inj->keys, ckeys.data[i]);
      }
      voxgig_release(found);
    }
    voxgig_strvec_free(&ckeys);
  }

  if (likes) {
    for (size_t pI = 0; pI < pats.len; pI++)
      voxgig_regex_free(likes[pI]);
    free((void*)likes);
  }
  voxgig_strvec_free(&pats);
  free(field);
  voxgig_release(tval);
  voxgig_release(matchtm);
  return voxgig_new_undef();
}

/* Definitions a $REF can name, which the data is never matched against:
   { '`$DEFS`': { name: spec, ... } }. */
static voxgig_value* va_DEFS(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  if (inj->mode != VOXGIG_M_KEYPRE) {
    _pushmsg(inj, _keyonlymsg("$DEFS", inj));
    return voxgig_new_undef();
  }

  voxgig_inj_setval(inj, NULL, 0);
  return voxgig_new_undef();
}

/* The list directives that read a list's items. */
static voxgig_value* _validateitems(voxgig_injection* inj, voxgig_value* store, const char* name) {
  if (inj->mode != VOXGIG_M_VAL)
    return voxgig_new_undef();

  if (!voxgig_is_list(inj->parent) || inj->keyI != 0) {
    _notfirst(inj, name);
    return voxgig_new_undef();
  }

  voxgig_value* cval = _slotval(inj);

  inj->keyI = inj->keys.len;

  /* As for the counting directives: SKIP keeps inject off the detached list. */
  voxgig_inj_setval(inj, cval, 2);

  _droplast(&inj->path);

  voxgig_list* pl = voxgig_as_list(inj->parent);
  char* path = _fieldpath(inj, 0);
  char* field = _concat(4, (const char*[]){"The ", name, " validator at field ", path});
  size_t nargs = 0 < pl->len ? pl->len - 1 : 0;
  bool contains = 0 == strcmp("$CONTAINS", name);

  if (contains ? 2 != nargs : 1 < nargs) {
    _pushmsg(inj, _concat(2, (const char*[]){field, contains ? " must have a count and one spec."
                                                             : " must have at most one key."}));
    goto done;
  }

  voxgig_value* arg = 1 < pl->len ? pl->items[1] : NULL;
  int64_t numitems = voxgig_is_list(cval) ? (int64_t)voxgig_list_len(voxgig_as_list(cval)) : 0;
  int64_t lo = 0;
  int64_t hi = 0;
  char countdesc[64] = "";
  bool validarg = contains ? _nofcount(arg, numitems, &lo, &hi, countdesc, sizeof(countdesc))
                           : 0 == nargs || (voxgig_is_string(arg) && 0 < voxgig_string_len(arg));

  if (!validarg) {
    char* argstr = voxgig_stringify(arg, -1);
    _pushmsg(inj, _concat(6, (const char*[]){field, " has an invalid ", contains ? "count" : "key",
                                             ": ", argstr, "."}));
    free(argstr);
    goto done;
  }

  if (!voxgig_is_list(cval)) {
    voxgig_list_push(voxgig_as_list(inj->errs),
                     _invalid_type_msg(&inj->path, "list", voxgig_typify(cval), cval));
    goto done;
  }

  voxgig_list* items = voxgig_as_list(cval);

  if (contains) {
    voxgig_value* tval = pl->items[2];

    int64_t admitted = 0;
    for (int64_t iI = 0; iI < numitems; iI++) {
      int64_t left = numitems - iI;

      /* Stop once the items left cannot change the verdict. */
      if (hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi))
        break;

      if (_admits(items->items[iI], tval, inj, store, NULL))
        admitted++;
    }

    if (admitted < lo || hi < admitted) {
      char* desc = _specdesc(tval);
      char* needtype = _concat(4, (const char*[]){"a list containing ", countdesc, " of ", desc});
      voxgig_list_push(voxgig_as_list(inj->errs),
                       _invalid_type_msg(&inj->path, needtype, voxgig_typify(cval), cval));
      free(needtype);
      free(desc);
    }

    goto done;
  }

  /* The values to compare, and the item each came from. With a key, an item
     that lacks it is not compared. */
  voxgig_value* ukey = 0 == nargs ? NULL : arg;
  voxgig_value** uvals = (voxgig_value**)calloc((size_t)numitems + 1, sizeof(voxgig_value*));
  size_t* uitems = (size_t*)calloc((size_t)numitems + 1, sizeof(size_t));
  if (!uvals || !uitems)
    abort();
  size_t numuvals = 0;
  for (int64_t iI = 0; iI < numitems; iI++) {
    voxgig_value* item = items->items[iI];
    voxgig_value* uval = item;
    if (ukey && !voxgig_is_map(item)) {
      voxgig_strvec ipath;
      voxgig_strvec_init(&ipath);
      voxgig_strvec_copy(&ipath, &inj->path);
      char kbuf[32];
      snprintf(kbuf, sizeof(kbuf), "%lld", (long long)iI);
      voxgig_strvec_push(&ipath, kbuf);
      voxgig_list_push(voxgig_as_list(inj->errs),
                       _invalid_type_msg(&ipath, "map", voxgig_typify(item), item));
      voxgig_strvec_free(&ipath);
      continue;
    }
    if (ukey) {
      uval = voxgig_lookup(item, ukey);
      if (!uval || voxgig_is_undef(uval))
        continue;
    }
    uvals[numuvals] = uval;
    uitems[numuvals] = (size_t)iI;
    numuvals++;
  }

  bool dup = false;
  for (size_t bI = 1; !dup && bI < numuvals; bI++) {
    for (size_t aI = 0; !dup && aI < bI; aI++) {
      if (_deepequal(uvals[aI], uvals[bI])) {
        char* fpath = _fieldpath(inj, 0);
        char* valstr = voxgig_stringify(uvals[bI], -1);
        char abuf[32];
        char bbuf[32];
        snprintf(abuf, sizeof(abuf), "%zu", uitems[aI]);
        snprintf(bbuf, sizeof(bbuf), "%zu", uitems[bI]);
        _pushmsg(inj, _concat(11, (const char*[]){"Expected unique ",
                                                  ukey ? voxgig_as_string(ukey) : "items",
                                                  " at field ", fpath, ", but ", abuf, " and ",
                                                  bbuf, " are both: ", valstr, "."}));
        free(valstr);
        free(fpath);
        dup = true;
      }
    }
  }
  free((void*)uvals);
  free(uitems);

done:
  free(field);
  free(path);
  voxgig_release(cval);
  return voxgig_new_skip();
}

/* The number of a list's items that a spec admits is within a count:
   ['`$CONTAINS`', count, spec], where the count is as for $NOF. */
static voxgig_value* va_CONTAINS(voxgig_injection* inj, voxgig_value* val, const char* ref,
                                 voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  return _validateitems(inj, store, "$CONTAINS");
}

/* No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
   its map items hold equal values there: ['`$UNIQUE`', key]. */
static voxgig_value* va_UNIQUE(voxgig_injection* inj, voxgig_value* val, const char* ref,
                               voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  return _validateitems(inj, store, "$UNIQUE");
}

/* The spec a condition picks: ['`$IF`', cond, then, else?], then when the
   condition admits the value. The condition is read as a select query is. */
static voxgig_value* va_IF(voxgig_injection* inj, voxgig_value* val, const char* ref,
                           voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (inj->mode != VOXGIG_M_VAL)
    return voxgig_new_undef();

  if (!voxgig_is_list(inj->parent) || inj->keyI != 0) {
    _notfirst(inj, "$IF");
    return voxgig_new_undef();
  }

  voxgig_value* cval = _slotval(inj);
  voxgig_injection* prior = inj->prior;
  voxgig_list* pl = voxgig_as_list(inj->parent);
  size_t nargs = 0 < pl->len ? pl->len - 1 : 0;

  inj->keyI = inj->keys.len;

  if (nargs < 2 || 3 < nargs) {
    voxgig_inj_setval(inj, cval, 2);
    char* field = _fieldpath(inj, 1);
    _pushmsg(inj, _concat(3, (const char*[]){"The $IF validator at field ", field,
                                             " must have a condition, a spec, and at most one "
                                             "other spec."}));
    free(field);
    voxgig_release(cval);
    return voxgig_new_skip();
  }

  bool admitted = _admitsquery(cval, pl->items[1], inj, store);

  /* Without an else, a value the condition refuses stands as it is. */
  if (!admitted && 2 == nargs) {
    voxgig_inj_setval(inj, cval, 2);
    voxgig_release(cval);
    return voxgig_new_skip();
  }

  voxgig_value* branch = voxgig_clone(pl->items[admitted ? 2 : 3]);

  /* The branch takes this list's place and is validated there. Neither this
     pass nor this element leaves a value for modify to check. */
  voxgig_release(prior->modify_val);
  prior->modify_val = NULL;

  if (!prior->prior) {
    /* A root has no enclosing loop to inject the branch, so validate it here. */
    voxgig_value* mlist = voxgig_new_list();
    voxgig_list_push(voxgig_as_list(mlist), voxgig_new_map());
    voxgig_list_push(voxgig_as_list(mlist), voxgig_retain(store));
    voxgig_value* vstore = voxgig_merge(mlist, 1);
    voxgig_release(mlist);
    voxgig_map_set(voxgig_as_map(vstore), "$TOP", voxgig_retain(cval));

    voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
    sub->extra = vstore;
    voxgig_release(sub->errs);
    sub->errs = voxgig_retain(inj->errs);
    voxgig_release(sub->meta);
    sub->meta = voxgig_retain(inj->meta);

    voxgig_value* out = voxgig_validate(cval, branch, sub);
    voxgig_inj_setval(inj, out, 2);

    voxgig_release(out);
    voxgig_inj_free(sub);
    voxgig_release(vstore);
  } else {
    voxgig_inj_setval(inj, branch, 2);
    /* keyI is a size_t, so keyI_neg stands for -1. */
    if (prior->keyI > 0)
      prior->keyI--;
    else
      prior->keyI_neg = true;
  }

  voxgig_release(branch);
  voxgig_release(cval);
  return voxgig_new_skip();
}

/* ===========================================================================
 * Validation modifier
 * ===========================================================================*/

/* One whole command, such as `$STRING` or `$MERGE1`. */
static bool _iscommand(const char* s) {
  if ('`' != s[0] || '$' != s[1] || s[2] < 'A' || 'Z' < s[2])
    return false;
  s += 2;
  while ('A' <= *s && *s <= 'Z')
    s++;
  while ('0' <= *s && *s <= '9')
    s++;
  return '`' == s[0] && '\0' == s[1];
}

static void _validation(voxgig_value* pval, voxgig_value* key, voxgig_value* parent,
                        voxgig_injection* inj, voxgig_value* store, void* ud) {
  (void)store;
  (void)ud;
  if (!inj)
    return;
  if (pval && voxgig_is_skip(pval))
    return;

  /* exact = inj.meta[`$EXACT`] */
  voxgig_value* bex = voxgig_new_string("`$EXACT`");
  voxgig_value* exv = voxgig_getprop(inj->meta, bex, NULL);
  voxgig_release(bex);
  bool exact = voxgig_is_bool(exv) && voxgig_as_bool(exv);
  voxgig_release(exv);

  /* As canonical getprop: a null on either side is no value. */
  voxgig_value* cp = voxgig_lookup(inj->dparent, key);
  voxgig_value* cval = cp && !voxgig_is_null(cp) ? voxgig_retain(cp) : voxgig_new_undef();
  bool cval_undef = voxgig_is_undef(cval);
  if (!exact && cval_undef) {
    voxgig_release(cval);
    return;
  }

  bool pnone = !pval || voxgig_is_undef(pval) || voxgig_is_null(pval);
  int ptype = pnone ? VOXGIG_T_NOVAL : voxgig_typify(pval);
  /* Skip only a whole command: any other text that holds a $ is compared. */
  if ((ptype & VOXGIG_T_STRING) && pval && _iscommand(voxgig_as_string(pval))) {
    voxgig_release(cval);
    return;
  }
  int ctype = voxgig_typify(cval);
  if (ptype != ctype && !pnone) {
    voxgig_value* msg = _invalid_type_msg(&inj->path, voxgig_typename(ptype), ctype, cval);
    voxgig_list_push(voxgig_as_list(inj->errs), msg);
    voxgig_release(cval);
    return;
  }

  if (voxgig_is_map(cval)) {
    if (!voxgig_is_map(pval)) {
      voxgig_value* msg = _invalid_type_msg(&inj->path, voxgig_typename(ptype), ctype, cval);
      voxgig_list_push(voxgig_as_list(inj->errs), msg);
      voxgig_release(cval);
      return;
    }
    voxgig_strvec ckeys = _ownkeys(inj, cval);
    voxgig_strvec pkeys = voxgig_keysof(pval);
    voxgig_value* bopen = voxgig_new_string("`$OPEN`");
    voxgig_value* openv = voxgig_getprop(pval, bopen, NULL);
    bool is_open = voxgig_is_bool(openv) && voxgig_as_bool(openv);
    voxgig_release(openv);
    /* Only a spec written as {} is open, even if named keys resolved away. */
    if ((pkeys.len > 0 || inj->named) && !is_open) {
      /* Closed object: gather badkeys. */
      voxgig_value* badkeys = voxgig_new_list();
      for (size_t i = 0; i < ckeys.len; i++) {
        voxgig_value* kv = voxgig_new_string(ckeys.data[i]);
        /* Literal presence: _validation needs to know if the SHAPE declares
           this key, regardless of whether validator stored null in the slot.
           Group A's haskey would miss null-valued slots. */
        bool has = voxgig_lookup(pval, kv) != NULL;
        voxgig_release(kv);
        if (!has)
          voxgig_list_push(voxgig_as_list(badkeys), voxgig_new_string(ckeys.data[i]));
      }
      if (0 < voxgig_size(badkeys)) {
        voxgig_value* sep = voxgig_new_string(", ");
        char* keys = voxgig_join_v(badkeys, sep, NULL);
        voxgig_release(sep);
        char* field = _fieldpath(inj, 0);
        _pushmsg(inj, _concat(4, (const char*[]){"Unexpected keys at field ", field, ": ", keys}));
        free(field);
        free(keys);
      }
      voxgig_release(badkeys);
    } else {
      /* Open: merge cval into pval. */
      voxgig_value* ml = voxgig_new_list();
      voxgig_list_push(voxgig_as_list(ml), voxgig_retain(pval));
      voxgig_list_push(voxgig_as_list(ml), voxgig_retain(cval));
      voxgig_value* m = voxgig_merge(ml, VOXGIG_MAXDEPTH);
      voxgig_release(ml);
      voxgig_release(m);
      if (voxgig_is_node(pval))
        voxgig_delprop(pval, bopen);
    }
    voxgig_release(bopen);
    voxgig_strvec_free(&ckeys);
    voxgig_strvec_free(&pkeys);
  } else if (voxgig_is_list(cval)) {
    if (!voxgig_is_list(pval)) {
      voxgig_value* msg = _invalid_type_msg(&inj->path, voxgig_typename(ptype), ctype, cval);
      voxgig_list_push(voxgig_as_list(inj->errs), msg);
    } else if (0 < voxgig_size(pval)) {
      /* Closed list, so reject items past the end of the shape. */
      voxgig_value* badkeys = voxgig_new_list();
      for (int64_t i = voxgig_size(pval); i < voxgig_size(cval); i++) {
        char kbuf[32];
        snprintf(kbuf, sizeof(kbuf), "%lld", (long long)i);
        voxgig_list_push(voxgig_as_list(badkeys), voxgig_new_string(kbuf));
      }
      if (0 < voxgig_size(badkeys)) {
        voxgig_value* sep = voxgig_new_string(", ");
        char* keys = voxgig_join_v(badkeys, sep, NULL);
        voxgig_release(sep);
        char* field = _fieldpath(inj, 0);
        _pushmsg(inj, _concat(4, (const char*[]){"Unexpected keys at field ", field, ": ", keys}));
        free(field);
        free(keys);
      }
      voxgig_release(badkeys);
    } else {
      /* Empty spec list [] means list can be open (any items). */
      voxgig_value* ml = voxgig_new_list();
      voxgig_list_push(voxgig_as_list(ml), voxgig_retain(pval));
      voxgig_list_push(voxgig_as_list(ml), voxgig_retain(cval));
      voxgig_value* m = voxgig_merge(ml, VOXGIG_MAXDEPTH);
      voxgig_release(ml);
      voxgig_release(m);
    }
  } else if (exact) {
    if (pnone ? !cval_undef : !voxgig_equals(cval, pval)) {
      voxgig_value* lst = voxgig_new_list();
      for (size_t i = 1; i < inj->path.len; i++)
        voxgig_list_push(voxgig_as_list(lst), voxgig_new_string(inj->path.data[i]));
      char* ps = voxgig_pathify(lst, 0, 0);
      voxgig_release(lst);
      char* cs = voxgig_stringify(cval, -1);
      char* psv = voxgig_stringify(pval, -1);
      size_t bufsz = strlen(ps) + strlen(cs) + strlen(psv) + 64;
      char* buf = (char*)malloc(bufsz);
      if (inj->path.len > 1)
        snprintf(buf, bufsz, "Value at field %s: %s should equal %s.", ps, cs, psv);
      else
        snprintf(buf, bufsz, "Value %s should equal %s.", cs, psv);
      voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(buf));
      free(buf);
      free(ps);
      free(cs);
      free(psv);
    }
  } else {
    /* Spec value is a default; copy data over. */
    voxgig_setprop(parent, key, cval);
  }
  voxgig_release(cval);
}

/* ===========================================================================
 * Validate handler (R_META_PATH detection)
 * ===========================================================================*/

static voxgig_value* voxgig_validatehandler(voxgig_injection* inj, voxgig_value* val,
                                            const char* ref, voxgig_value* store, void* ud) {
  (void)store;
  (void)ud;
  /* Only a value's reference in backticks leads to metadata: a plain text is its own ref. */
  bool plain = voxgig_is_string(inj->val) && ref && strcmp(ref, voxgig_as_string(inj->val)) == 0;
  if (ref && inj->mode == VOXGIG_M_VAL && !plain) {
    const char* dol = strchr(ref, '$');
    if (dol && dol != ref && (dol[1] == '=' || dol[1] == '~') && dol[2] != '\0') {
      char sep = dol[1];
      if (sep == '=') {
        voxgig_value* pair = voxgig_new_list();
        voxgig_list_push(voxgig_as_list(pair), voxgig_new_string("`$EXACT`"));
        voxgig_list_push(voxgig_as_list(pair), val ? voxgig_retain(val) : voxgig_new_undef());
        voxgig_inj_setval(inj, pair, 0);
        voxgig_release(pair);
      } else {
        voxgig_inj_setval(inj, val, 0);
      }
      inj->keyI = 0;
      inj->keyI_neg = true;
      return voxgig_new_skip();
    }
  }
  /* Delegate to inject-handler. */
  voxgig_value* out = val ? voxgig_retain(val) : voxgig_new_undef();
  bool iscmd = voxgig_is_injector(val) && (ref == NULL || ref[0] == '$');
  if (iscmd) {
    voxgig_release(out);
    out = val->as.fn.fn.inj(inj, val, ref, store, val->as.fn.ud);
  } else if (inj->mode == VOXGIG_M_VAL && inj->full) {
    voxgig_inj_setval(inj, val, 0);
  }
  return out;
}

/* Spec wrapper (returns origspec). */
static voxgig_value* spec_fn_impl(voxgig_injection* inj, voxgig_value* val, const char* ref,
                                  voxgig_value* store, void* ud) {
  (void)inj;
  (void)val;
  (void)ref;
  (void)store;
  return voxgig_retain((voxgig_value*)ud);
}

/* $BT / $DS / $WHEN runtime helpers (returned via store as injector calls). */
static voxgig_value* tx_BT(voxgig_injection* inj, voxgig_value* val, const char* ref,
                           voxgig_value* store, void* ud) {
  (void)inj;
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  return voxgig_new_string("`");
}
static voxgig_value* tx_DS(voxgig_injection* inj, voxgig_value* val, const char* ref,
                           voxgig_value* store, void* ud) {
  (void)inj;
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  return voxgig_new_string("$");
}
static voxgig_value* tx_WHEN(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)inj;
  (void)val;
  (void)ref;
  (void)store;
  (void)ud;
  /* ISO-8601 UTC timestamp (best effort). */
  time_t t = time(NULL);
  struct tm* tm = gmtime(&t);
  char buf[64];
  strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%S.000Z", tm);
  return voxgig_new_string(buf);
}

/* ===========================================================================
 * transform
 * ===========================================================================*/

voxgig_value* voxgig_transform(voxgig_value* data, voxgig_value* spec, voxgig_injection* injdef) {
  voxgig_value* origspec = spec;
  voxgig_value* spec_clone = voxgig_clone(spec);

  voxgig_value* errs = NULL;
  bool collect = false;
  voxgig_value* injdef_modify = NULL;
  voxgig_value* injdef_handler = NULL;
  voxgig_value* injdef_meta = NULL;
  voxgig_value* injdef_extra = NULL;

  if (injdef) {
    if (injdef->errs) {
      errs = voxgig_retain(injdef->errs);
      collect = true;
    }
    if (injdef->modify_val)
      injdef_modify = voxgig_retain(injdef->modify_val);
    if (injdef->handler_val)
      injdef_handler = voxgig_retain(injdef->handler_val);
    if (injdef->meta)
      injdef_meta = voxgig_retain(injdef->meta);
    if (injdef->extra)
      injdef_extra = injdef->extra; /* borrowed */
  }
  if (!errs)
    errs = voxgig_new_list();

  /* extra split into extraTransforms (keys starting with $) and extraData. */
  voxgig_value* extraTransforms = voxgig_new_map();
  voxgig_value* extraData = voxgig_new_map();
  if (injdef_extra && voxgig_is_map(injdef_extra)) {
    voxgig_map* em = voxgig_as_map(injdef_extra);
    for (size_t i = 0; i < em->len; i++) {
      const char* k = em->entries[i].key;
      voxgig_value* v = em->entries[i].value;
      if (k[0] == '$')
        voxgig_map_set(voxgig_as_map(extraTransforms), k, voxgig_retain(v));
      else
        voxgig_map_set(voxgig_as_map(extraData), k, voxgig_retain(v));
    }
  }

  /* dataClone = merge([extraData (or undef if empty), clone(data)]) */
  voxgig_value* ml = voxgig_new_list();
  if (!voxgig_isempty(extraData))
    voxgig_list_push(voxgig_as_list(ml), voxgig_clone(extraData));
  voxgig_list_push(voxgig_as_list(ml), voxgig_clone(data));
  voxgig_value* dataClone = voxgig_merge(ml, VOXGIG_MAXDEPTH);
  voxgig_release(ml);

  /* Build store. */
  voxgig_value* builtins = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(builtins), "$TOP", dataClone);
  /* $SPEC closure */
  voxgig_value* spec_fn = voxgig_new_injector(spec_fn_impl, origspec);
  voxgig_map_set(voxgig_as_map(builtins), "$SPEC", spec_fn);
  voxgig_map_set(voxgig_as_map(builtins), "$BT", voxgig_new_injector(tx_BT, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$DS", voxgig_new_injector(tx_DS, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$WHEN", voxgig_new_injector(tx_WHEN, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$DELETE", voxgig_new_injector(tx_DELETE, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$COPY", voxgig_new_injector(tx_COPY, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$KEY", voxgig_new_injector(tx_KEY, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$ANNO", voxgig_new_injector(tx_ANNO, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$MERGE", voxgig_new_injector(tx_MERGE, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$EACH", voxgig_new_injector(tx_EACH, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$PACK", voxgig_new_injector(tx_PACK, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$REF", voxgig_new_injector(tx_REF, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$FORMAT", voxgig_new_injector(tx_FORMAT, NULL));
  voxgig_map_set(voxgig_as_map(builtins), "$APPLY", voxgig_new_injector(tx_APPLY, NULL));

  voxgig_value* errwrap = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(errwrap), "$ERRS", voxgig_retain(errs));

  voxgig_value* sml = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(sml), builtins);
  voxgig_list_push(voxgig_as_list(sml), extraTransforms);
  voxgig_list_push(voxgig_as_list(sml), errwrap);
  voxgig_value* store = voxgig_merge(sml, 1);
  voxgig_release(sml);

  /* Pass the (mode=0) config-bag injdef so inject() carries over caller settings
     while initialising as root. */
  voxgig_value* out = voxgig_inject(spec_clone, store, injdef);

  bool generr = voxgig_list_len(voxgig_as_list(errs)) > 0 && !collect;
  if (generr) {
    /* "throw" — emit error to stderr and return undef? In TS, throws.
       For C, write the joined message into errs and abort via a longer-term
       approach. For now, return out and the caller can inspect errs. */
  }

  voxgig_release(spec_clone);
  voxgig_release(store);
  voxgig_release(errs);
  voxgig_release(extraData);
  if (injdef_modify)
    voxgig_release(injdef_modify);
  if (injdef_handler)
    voxgig_release(injdef_handler);
  if (injdef_meta)
    voxgig_release(injdef_meta);

  return out;
}

/* ===========================================================================
 * validate
 * ===========================================================================*/

/* Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN. */
static const char* const VALIDATE_NAMES[] = {"$TOP",  "$SPEC", "$BT",     "$DS",    "$WHEN",
                                             "$ANNO", "$REF",  "$FORMAT", "$APPLY", "$OPEN"};

static voxgig_regex* R_INJECTION_FULL_re(void) {
  static _Atomic(voxgig_regex*) re = NULL;
  return voxgig_regex_once(&re, "^`(\\$[A-Z]+|[^`]*)[0-9]*`$");
}

static voxgig_regex* R_CHECKER_NAME_re(void) {
  static _Atomic(voxgig_regex*) re = NULL;
  return voxgig_regex_once(&re, "^\\$[A-Z]+$");
}

static char* _upper(const char* s) {
  char* out = xstrdup_t(s);
  for (char* c = out; *c; c++)
    *c = ascii_upper(*c);
  return out;
}

/* The name a whole-string reference gives, when it is a checker name in any
   case. NULL when there is none; the caller frees the result. */
static char* _refname(voxgig_value* val) {
  if (!voxgig_is_string(val))
    return NULL;
  char* name = NULL;
  voxgig_strvec m = voxgig_re_find_re(R_INJECTION_FULL_re(), voxgig_as_string(val));
  if (2 <= m.len) {
    char* upper = _upper(m.data[1]);
    if (voxgig_re_test_re(R_CHECKER_NAME_re(), upper))
      name = xstrdup_t(m.data[1]);
    free(upper);
  }
  voxgig_strvec_free(&m);
  return name;
}

static bool _knownname(const char* name, voxgig_value* store) {
  for (size_t i = 0; i < sizeof(VALIDATE_NAMES) / sizeof(VALIDATE_NAMES[0]); i++) {
    if (0 == strcmp(VALIDATE_NAMES[i], name))
      return true;
  }
  voxgig_value* found = voxgig_map_get(voxgig_as_map(store), name);
  return found && !voxgig_is_undef(found) && !voxgig_is_null(found);
}

/* Unknown: undefined and upper case, or a defined name in another case. Null disables a name. */
static bool _unknownname(const char* name, voxgig_value* store) {
  char* upper = _upper(name);
  bool unknown = !_knownname(name, store) && (0 == strcmp(upper, name) || _knownname(upper, store));
  free(upper);
  return unknown;
}

/* pathify(path). The caller frees the result. */
static char* _pathof(const voxgig_strvec* path) {
  voxgig_value* lst = voxgig_new_list();
  for (size_t i = 0; i < path->len; i++)
    voxgig_list_push(voxgig_as_list(lst), voxgig_new_string(path->data[i]));
  char* field = voxgig_pathify(lst, 0, 0);
  voxgig_release(lst);
  return field;
}

static void _pushrest(voxgig_value* errs, const voxgig_strvec* path, const char* problem) {
  char* field = _pathof(path);
  char* msg = _restmsg(field, problem);
  voxgig_list_push(voxgig_as_list(errs), voxgig_new_string(msg));
  free(msg);
  free(field);
}

/* Report each checker the spec names that validate lacks, and each misplaced
   $REST; $EXACT's arguments are literals. Last: spec is a list's last item. */
static void _checknames(voxgig_value* spec, voxgig_value* store, voxgig_strvec* path,
                        voxgig_value* errs, bool last) {
  char* name = _refname(spec);
  if (name) {
    if (_unknownname(name, store)) {
      char* field = _pathof(path);
      char* msg = _concat(5, (const char*[]){"Unknown validator ", name, " at field ", field, "."});
      voxgig_list_push(voxgig_as_list(errs), voxgig_new_string(msg));
      free(msg);
      free(field);
    } else if (0 == strcmp(name, "$REST")) {
      _pushrest(errs, path, " must be the last element of an array.");
    }
    free(name);
    return;
  }

  char* head = NULL;
  if (voxgig_is_list(spec) && 0 < voxgig_list_len(voxgig_as_list(spec)))
    head = _refname(voxgig_list_get(voxgig_as_list(spec), 0));
  bool exact = head && 0 == strcmp(head, "$EXACT");
  bool rest = head && 0 == strcmp(head, "$REST");
  free(head);
  if (exact)
    return;

  if (rest) {
    if (!last)
      _pushrest(errs, path, " must be the last element of an array.");
    else if (2 != voxgig_list_len(voxgig_as_list(spec)))
      _pushrest(errs, path, " must have exactly one spec.");
    voxgig_value* one = voxgig_new_int(1);
    voxgig_strvec_push(path, "1");
    _checknames(voxgig_lookup(spec, one), store, path, errs, false);
    _droplast(path);
    voxgig_release(one);
    return;
  }

  if (voxgig_is_map(spec) && voxgig_map_get(voxgig_as_map(spec), "`$CHILD`")) {
    if (voxgig_map_get(voxgig_as_map(spec), "`$REST`"))
      _pushrest(errs, path, " cannot be used with $CHILD.");
    if (voxgig_map_get(voxgig_as_map(spec), "`$MATCH`")) {
      char* field = _pathof(path);
      char* msg = _concat(3, (const char*[]){"The $MATCH validator at field ", field,
                                             " cannot be used with $CHILD."});
      voxgig_list_push(voxgig_as_list(errs), voxgig_new_string(msg));
      free(msg);
      free(field);
    }
  }

  voxgig_strvec keys = voxgig_keysof(spec);
  for (size_t i = 0; i < keys.len; i++) {
    voxgig_value* key = voxgig_new_string(keys.data[i]);
    if (voxgig_is_map(spec) && 0 != strcmp(keys.data[i], "`$REST`"))
      _checknames(key, store, path, errs, false);
    voxgig_strvec_push(path, keys.data[i]);
    _checknames(voxgig_lookup(spec, key), store, path, errs,
                voxgig_is_list(spec) && i + 1 == keys.len);
    _droplast(path);
    voxgig_release(key);
  }
  voxgig_strvec_free(&keys);
}

voxgig_value* voxgig_validate(voxgig_value* data, voxgig_value* spec, voxgig_injection* injdef) {
  voxgig_value* errs = NULL;
  bool collect = false;
  voxgig_value* meta_in = NULL;
  voxgig_value* extra_in = NULL;

  if (injdef) {
    if (injdef->errs) {
      errs = voxgig_retain(injdef->errs);
      collect = true;
    }
    if (injdef->meta)
      meta_in = voxgig_retain(injdef->meta);
    if (injdef->extra)
      extra_in = injdef->extra;
  }
  if (!errs)
    errs = voxgig_new_list();
  if (!meta_in)
    meta_in = voxgig_new_map();

  voxgig_value* bex = voxgig_new_string("`$EXACT`");
  if (!voxgig_haskey(meta_in, bex)) {
    voxgig_map_set(voxgig_as_map(meta_in), "`$EXACT`", voxgig_new_bool(false));
  }
  voxgig_release(bex);

  /* Build validator store. */
  voxgig_value* m1 = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(m1), "$DELETE", voxgig_new_null());
  voxgig_map_set(voxgig_as_map(m1), "$COPY", voxgig_new_null());
  voxgig_map_set(voxgig_as_map(m1), "$KEY", voxgig_new_null());
  voxgig_map_set(voxgig_as_map(m1), "$META", voxgig_new_null());
  voxgig_map_set(voxgig_as_map(m1), "$MERGE", voxgig_new_null());
  voxgig_map_set(voxgig_as_map(m1), "$EACH", voxgig_new_null());
  voxgig_map_set(voxgig_as_map(m1), "$PACK", voxgig_new_null());
  voxgig_map_set(voxgig_as_map(m1), "$STRING", voxgig_new_injector(va_STRING, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$NUMBER", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$INTEGER", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$DECIMAL", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$BOOLEAN", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$NULL", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$NIL", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$MAP", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$LIST", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$FUNCTION", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$INSTANCE", voxgig_new_injector(va_TYPE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$ANY", voxgig_new_injector(va_ANY, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$CHILD", voxgig_new_injector(va_CHILD, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$EXACT", voxgig_new_injector(va_EXACT, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$NOF", voxgig_new_injector(va_NOF, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$ALL", voxgig_new_injector(va_ALL, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$LEN", voxgig_new_injector(va_LEN, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$RANGE", voxgig_new_injector(va_RANGE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$LIKE", voxgig_new_injector(va_LIKE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$REST", voxgig_new_injector(va_REST, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$KEYS", voxgig_new_injector(va_KEYS, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$MATCH", voxgig_new_injector(va_MATCH, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$CONTAINS", voxgig_new_injector(va_CONTAINS, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$UNIQUE", voxgig_new_injector(va_UNIQUE, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$IF", voxgig_new_injector(va_IF, NULL));
  voxgig_map_set(voxgig_as_map(m1), "$DEFS", voxgig_new_injector(va_DEFS, NULL));

  voxgig_value* ext = extra_in ? voxgig_retain(extra_in) : voxgig_new_map();
  voxgig_value* errwrap = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(errwrap), "$ERRS", voxgig_retain(errs));

  voxgig_value* ml = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(ml), m1);
  voxgig_list_push(voxgig_as_list(ml), ext);
  voxgig_list_push(voxgig_as_list(ml), errwrap);
  voxgig_value* store = voxgig_merge(ml, 1);
  voxgig_release(ml);

  /* Wire up transform with our store / handler / modify. */
  voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
  sub->mode = 0; /* config bag, not mid-recursion */
  voxgig_release(sub->errs);
  sub->errs = voxgig_retain(errs);
  voxgig_release(sub->meta);
  sub->meta = voxgig_retain(meta_in);
  sub->extra = store;
  voxgig_release(sub->modify_val);
  sub->modify_val = voxgig_new_modify(_validation, NULL);
  voxgig_release(sub->handler_val);
  sub->handler_val = voxgig_new_injector(voxgig_validatehandler, NULL);

  /* A spec that names an unknown checker validates nothing. */
  size_t numerrs = voxgig_list_len(voxgig_as_list(errs));
  voxgig_strvec path;
  voxgig_strvec_init(&path);
  _checknames(spec, store, &path, errs, false);
  voxgig_strvec_free(&path);

  voxgig_value* out = numerrs < voxgig_list_len(voxgig_as_list(errs))
                          ? voxgig_clone(data)
                          : voxgig_transform(data, spec, sub);

  bool generr = voxgig_list_len(voxgig_as_list(errs)) > 0 && !collect;
  (void)generr; /* Same as transform: keep errs accessible. */

  voxgig_inj_free(sub);
  voxgig_release(store);
  voxgig_release(errs);
  voxgig_release(meta_in);
  return out;
}

/* ===========================================================================
 * Select operators
 * ===========================================================================*/

static voxgig_value* sel_AND(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (inj->mode != VOXGIG_M_KEYPRE)
    return voxgig_new_undef();
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* terms = voxgig_getprop(inj->parent, keyv, NULL);
  voxgig_release(keyv);
  /* ppath = slice(inj.path, -1); point = getpath(store, ppath) */
  voxgig_value* ppath = voxgig_new_list();
  for (size_t i = 0; i + 1 < inj->path.len; i++)
    voxgig_list_push(voxgig_as_list(ppath), voxgig_new_string(inj->path.data[i]));
  voxgig_value* point = voxgig_getpath(store, ppath, NULL);

  voxgig_value* ml = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(ml), voxgig_new_map());
  voxgig_list_push(voxgig_as_list(ml), voxgig_retain(store));
  voxgig_value* vstore = voxgig_merge(ml, 1);
  voxgig_release(ml);
  voxgig_map_set(voxgig_as_map(vstore), "$TOP", voxgig_retain(point));

  if (voxgig_is_list(terms)) {
    voxgig_list* tl = voxgig_as_list(terms);
    for (size_t i = 0; i < tl->len; i++) {
      voxgig_value* term = tl->items[i];
      voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
      sub->extra = vstore;
      voxgig_release(sub->errs);
      sub->errs = voxgig_new_list();
      voxgig_release(sub->meta);
      sub->meta = voxgig_retain(inj->meta);
      voxgig_value* out = voxgig_validate(point, term, sub);
      voxgig_release(out);
      if (voxgig_list_len(voxgig_as_list(sub->errs)) > 0) {
        voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string("AND failed"));
      }
      voxgig_inj_free(sub);
    }
  }
  /* setprop(grandparent, gkey, point) */
  const char* gkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  voxgig_value* gp = inj->nodes_len >= 2 ? inj->nodes[inj->nodes_len - 2] : NULL;
  voxgig_value* gkv = voxgig_new_string(gkey);
  if (gp)
    voxgig_setprop(gp, gkv, point);
  voxgig_release(gkv);

  voxgig_release(terms);
  voxgig_release(ppath);
  voxgig_release(point);
  voxgig_release(vstore);
  return voxgig_new_undef();
}

static voxgig_value* sel_OR(voxgig_injection* inj, voxgig_value* val, const char* ref,
                            voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (inj->mode != VOXGIG_M_KEYPRE)
    return voxgig_new_undef();
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* terms = voxgig_getprop(inj->parent, keyv, NULL);
  voxgig_release(keyv);
  voxgig_value* ppath = voxgig_new_list();
  for (size_t i = 0; i + 1 < inj->path.len; i++)
    voxgig_list_push(voxgig_as_list(ppath), voxgig_new_string(inj->path.data[i]));
  voxgig_value* point = voxgig_getpath(store, ppath, NULL);

  voxgig_value* ml = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(ml), voxgig_new_map());
  voxgig_list_push(voxgig_as_list(ml), voxgig_retain(store));
  voxgig_value* vstore = voxgig_merge(ml, 1);
  voxgig_release(ml);
  voxgig_map_set(voxgig_as_map(vstore), "$TOP", voxgig_retain(point));

  bool any_ok = false;
  if (voxgig_is_list(terms)) {
    voxgig_list* tl = voxgig_as_list(terms);
    for (size_t i = 0; i < tl->len; i++) {
      voxgig_value* term = tl->items[i];
      voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
      sub->extra = vstore;
      voxgig_release(sub->errs);
      sub->errs = voxgig_new_list();
      voxgig_release(sub->meta);
      sub->meta = voxgig_retain(inj->meta);
      voxgig_value* out = voxgig_validate(point, term, sub);
      voxgig_release(out);
      if (voxgig_list_len(voxgig_as_list(sub->errs)) == 0) {
        any_ok = true;
        voxgig_inj_free(sub);
        break;
      }
      voxgig_inj_free(sub);
    }
  }
  if (any_ok) {
    const char* gkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
    voxgig_value* gp = inj->nodes_len >= 2 ? inj->nodes[inj->nodes_len - 2] : NULL;
    voxgig_value* gkv = voxgig_new_string(gkey);
    if (gp)
      voxgig_setprop(gp, gkv, point);
    voxgig_release(gkv);
  } else {
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string("OR failed"));
  }
  voxgig_release(terms);
  voxgig_release(ppath);
  voxgig_release(point);
  voxgig_release(vstore);
  return voxgig_new_undef();
}

static voxgig_value* sel_NOT(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  (void)val;
  (void)ref;
  (void)ud;
  if (inj->mode != VOXGIG_M_KEYPRE)
    return voxgig_new_undef();
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* term = voxgig_getprop(inj->parent, keyv, NULL);
  voxgig_release(keyv);
  voxgig_value* ppath = voxgig_new_list();
  for (size_t i = 0; i + 1 < inj->path.len; i++)
    voxgig_list_push(voxgig_as_list(ppath), voxgig_new_string(inj->path.data[i]));
  voxgig_value* point = voxgig_getpath(store, ppath, NULL);

  voxgig_value* ml = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(ml), voxgig_new_map());
  voxgig_list_push(voxgig_as_list(ml), voxgig_retain(store));
  voxgig_value* vstore = voxgig_merge(ml, 1);
  voxgig_release(ml);
  voxgig_map_set(voxgig_as_map(vstore), "$TOP", voxgig_retain(point));

  voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
  sub->extra = vstore;
  voxgig_release(sub->errs);
  sub->errs = voxgig_new_list();
  voxgig_release(sub->meta);
  sub->meta = voxgig_retain(inj->meta);
  voxgig_value* out = voxgig_validate(point, term, sub);
  voxgig_release(out);
  if (voxgig_list_len(voxgig_as_list(sub->errs)) == 0) {
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string("NOT failed"));
  }
  voxgig_inj_free(sub);

  const char* gkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  voxgig_value* gp = inj->nodes_len >= 2 ? inj->nodes[inj->nodes_len - 2] : NULL;
  voxgig_value* gkv = voxgig_new_string(gkey);
  if (gp)
    voxgig_setprop(gp, gkv, point);
  voxgig_release(gkv);

  voxgig_release(term);
  voxgig_release(ppath);
  voxgig_release(point);
  voxgig_release(vstore);
  return voxgig_new_undef();
}

static voxgig_value* sel_CMP(voxgig_injection* inj, voxgig_value* val, const char* ref,
                             voxgig_value* store, void* ud) {
  /* The list form of $LIKE is validate's checker; the key form is this operator. */
  if (inj->mode == VOXGIG_M_VAL && ref && 0 == strcmp(ref, "$LIKE"))
    return va_LIKE(inj, val, ref, store, ud);

  if (inj->mode != VOXGIG_M_KEYPRE)
    return voxgig_new_undef();
  voxgig_value* keyv = voxgig_new_string(inj->key);
  voxgig_value* term = voxgig_getprop(inj->parent, keyv, NULL);
  voxgig_release(keyv);
  voxgig_value* ppath = voxgig_new_list();
  for (size_t i = 0; i + 1 < inj->path.len; i++)
    voxgig_list_push(voxgig_as_list(ppath), voxgig_new_string(inj->path.data[i]));
  voxgig_value* point = voxgig_getpath(store, ppath, NULL);

  /* Text beside text compares as text, anything else as numbers. A null bound is 0. */
  double left, right = 0;
  if (voxgig_is_string(point) && voxgig_is_string(term)) {
    left = js_strcmp(voxgig_as_string(point), voxgig_as_string(term));
  } else if (voxgig_is_int(point) && voxgig_is_int(term)) {
    left = _numcmp(point, term);
  } else {
    left = js_to_number(point);
    if (!voxgig_is_undef(term) && !voxgig_is_null(term))
      right = js_to_number(term);
  }

  bool pass = false;
  if (strcmp(ref, "$GT") == 0)
    pass = left > right;
  else if (strcmp(ref, "$LT") == 0)
    pass = left < right;
  else if (strcmp(ref, "$GTE") == 0)
    pass = left >= right;
  else if (strcmp(ref, "$LTE") == 0)
    pass = left <= right;
  else if (strcmp(ref, "$LIKE") == 0) {
    char* ps = voxgig_stringify(point, -1);
    const char* termstr = voxgig_is_string(term) ? voxgig_as_string(term) : "";
    pass = voxgig_re_test(termstr, ps);
    free(ps);
  }
  const char* gkey = inj->path.len >= 2 ? inj->path.data[inj->path.len - 2] : "";
  voxgig_value* gp = inj->nodes_len >= 2 ? inj->nodes[inj->nodes_len - 2] : NULL;
  voxgig_value* gkv = voxgig_new_string(gkey);
  if (pass) {
    if (gp)
      voxgig_setprop(gp, gkv, point);
  } else {
    char buf[256];
    snprintf(buf, sizeof(buf), "CMP: %s failed", ref);
    voxgig_list_push(voxgig_as_list(inj->errs), voxgig_new_string(buf));
  }
  voxgig_release(gkv);
  voxgig_release(term);
  voxgig_release(ppath);
  voxgig_release(point);
  return voxgig_new_undef();
}

/* ===========================================================================
 * select
 * ===========================================================================*/

static bool _isstr(voxgig_value* v, const char* s) {
  return voxgig_is_string(v) && 0 == strcmp(voxgig_as_string(v), s);
}

/* Open every map in a select query, so a child may hold keys the query does
   not name, but leave a directive's literals as written: what $EXACT
   compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
   maps $MATCH and $DEFS hold are not specs, though their members are. */
static void _openquery(voxgig_value* q) {
  if (voxgig_is_map(q)) {
    voxgig_value* bk = voxgig_new_string("`$OPEN`");
    if (!voxgig_haskey(q, bk)) {
      voxgig_map_set(voxgig_as_map(q), "`$OPEN`", voxgig_new_bool(true));
    }
    voxgig_release(bk);
    voxgig_map* m = voxgig_as_map(q);
    for (size_t i = 0; i < m->len; i++) {
      const char* key = m->entries[i].key;
      voxgig_value* member = m->entries[i].value;
      bool holder =
          (0 == strcmp(key, "`$MATCH`") || 0 == strcmp(key, "`$DEFS`")) && voxgig_is_map(member);
      if (holder) {
        voxgig_map* hm = voxgig_as_map(member);
        for (size_t hI = 0; hI < hm->len; hI++)
          _openquery(hm->entries[hI].value);
      } else {
        _openquery(member);
      }
    }
  } else if (voxgig_is_list(q)) {
    voxgig_list* l = voxgig_as_list(q);
    voxgig_value* head = 0 < l->len ? l->items[0] : NULL;
    bool exact = _isstr(head, "`$EXACT`");
    bool bounded = _isstr(head, "`$NOF`") || _isstr(head, "`$LEN`") || _isstr(head, "`$RANGE`") ||
                   _isstr(head, "`$CONTAINS`");
    for (size_t i = 0; i < l->len; i++) {
      if (0 == i || !(exact || (bounded && 1 == i))) {
        _openquery(l->items[i]);
      }
    }
  }
}

voxgig_value* voxgig_select(voxgig_value* children, voxgig_value* query) {
  if (!voxgig_is_node(children))
    return voxgig_new_list();

  /* Convert children to list, adding $KEY to each. */
  voxgig_value* child_list = voxgig_new_list();
  if (voxgig_is_map(children)) {
    voxgig_map* m = voxgig_as_map(children);
    for (size_t i = 0; i < m->len; i++) {
      voxgig_value* it = m->entries[i].value;
      if (voxgig_is_map(it)) {
        voxgig_map_set(voxgig_as_map(it), "$KEY", voxgig_new_string(m->entries[i].key));
      }
      voxgig_list_push(voxgig_as_list(child_list), voxgig_retain(it));
    }
  } else {
    voxgig_list* l = voxgig_as_list(children);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_value* it = l->items[i];
      if (voxgig_is_map(it)) {
        voxgig_map_set(voxgig_as_map(it), "$KEY", voxgig_new_int((int64_t)i));
      }
      voxgig_list_push(voxgig_as_list(child_list), voxgig_retain(it));
    }
  }

  /* extra = {$AND:..., $OR:..., $NOT:..., $GT/$LT/$GTE/$LTE/$LIKE:...} */
  voxgig_value* extra = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(extra), "$AND", voxgig_new_injector(sel_AND, NULL));
  voxgig_map_set(voxgig_as_map(extra), "$OR", voxgig_new_injector(sel_OR, NULL));
  voxgig_map_set(voxgig_as_map(extra), "$NOT", voxgig_new_injector(sel_NOT, NULL));
  voxgig_map_set(voxgig_as_map(extra), "$GT", voxgig_new_injector(sel_CMP, NULL));
  voxgig_map_set(voxgig_as_map(extra), "$LT", voxgig_new_injector(sel_CMP, NULL));
  voxgig_map_set(voxgig_as_map(extra), "$GTE", voxgig_new_injector(sel_CMP, NULL));
  voxgig_map_set(voxgig_as_map(extra), "$LTE", voxgig_new_injector(sel_CMP, NULL));
  voxgig_map_set(voxgig_as_map(extra), "$LIKE", voxgig_new_injector(sel_CMP, NULL));

  voxgig_value* meta = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(meta), "`$EXACT`", voxgig_new_bool(true));

  voxgig_value* q = voxgig_clone(query);
  _openquery(q);

  voxgig_value* results = voxgig_new_list();
  voxgig_list* cl = voxgig_as_list(child_list);
  for (size_t i = 0; i < cl->len; i++) {
    voxgig_value* child = cl->items[i];

    /* The record whose $KEY is the tag, and no key of its own. */
    voxgig_map_set(voxgig_as_map(meta), "`$KEY`", voxgig_retain(child));

    voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
    voxgig_release(sub->errs);
    sub->errs = voxgig_new_list();
    voxgig_release(sub->meta);
    sub->meta = voxgig_retain(meta);
    sub->extra = extra;
    voxgig_value* qc = voxgig_clone(q);
    voxgig_value* out = voxgig_validate(child, qc, sub);
    voxgig_release(out);
    voxgig_release(qc);
    if (voxgig_list_len(voxgig_as_list(sub->errs)) == 0) {
      voxgig_list_push(voxgig_as_list(results), voxgig_retain(child));
    }
    voxgig_inj_free(sub);
  }

  voxgig_release(child_list);
  voxgig_release(extra);
  voxgig_release(meta);
  voxgig_release(q);
  return results;
}
