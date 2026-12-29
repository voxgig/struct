/* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE. */

/* Threads that each use values of their own, and one that is pinned. Built with
 * ThreadSanitizer, which fails the run where the library itself keeps something
 * they share, or writes what is pinned. */

#include "voxgig_struct.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define THREADS 4
#define ROUNDS 200

typedef struct job {
  int id;
  int wrong;
} job;

static voxgig_value* one(const char* key, voxgig_value* val) {
  voxgig_value* map = voxgig_new_map();
  voxgig_map_set(voxgig_as_map(map), key, val);
  return map;
}

static bool injects(int id) {
  voxgig_value* store = one("a", voxgig_new_int(id));
  voxgig_value* spec = one("x", voxgig_new_string("`a`"));
  voxgig_value* out = voxgig_inject(spec, store, NULL);
  voxgig_value* got = voxgig_map_get(voxgig_as_map(out), "x");
  bool right = got && voxgig_is_int(got) && id == voxgig_as_int(got);
  voxgig_release(out);
  voxgig_release(spec);
  voxgig_release(store);
  return right;
}

static bool validates(int id) {
  voxgig_value* data = one("a", voxgig_new_int(id));
  voxgig_value* spec = one("a", voxgig_new_string("`$INTEGER`"));
  voxgig_value* out = voxgig_validate(data, spec, NULL);
  voxgig_value* got = out ? voxgig_map_get(voxgig_as_map(out), "a") : NULL;
  bool right = got && voxgig_is_int(got) && id == voxgig_as_int(got);
  voxgig_release(out);
  voxgig_release(spec);
  voxgig_release(data);
  return right;
}

/* A map with a list in it, long enough for each lookup to use its index, and
 * its own text. */
static voxgig_value* pinned;
static char* pinned_text;

static void pin_one(void) {
  pinned = voxgig_new_map();
  for (int i = 0; i < 40; i++) {
    char key[8];
    snprintf(key, sizeof(key), "k%d", i);
    voxgig_value* items = voxgig_new_list();
    voxgig_list_push(voxgig_as_list(items), one("n", voxgig_new_int(i)));
    voxgig_map_set(voxgig_as_map(pinned), key, items);
  }
  pinned_text = voxgig_jsonify(pinned, NULL);
  voxgig_pin(pinned);
}

/* Reads the pinned map by each call that takes a reference to what it reads. */
static bool reads(int id) {
  voxgig_value* path = voxgig_new_string("k39.0.n");
  voxgig_value* got = voxgig_getpath(pinned, path, NULL);
  bool right = voxgig_is_int(got) && 39 == voxgig_as_int(got);

  voxgig_value* pair = voxgig_new_list();
  voxgig_list_push(voxgig_as_list(pair), voxgig_clone(pinned));
  voxgig_list_push(voxgig_as_list(pair), one("k0", voxgig_new_int(id)));
  voxgig_value* merged = voxgig_merge(pair, 32);
  voxgig_value* own = voxgig_map_get(voxgig_as_map(merged), "k0");
  right = right && own && voxgig_is_int(own) && id == voxgig_as_int(own);

  /* A map of the thread's own that holds the pinned one. */
  voxgig_value* holder = one("at", voxgig_retain(pinned));
  char* text = voxgig_jsonify(voxgig_map_get(voxgig_as_map(holder), "at"), NULL);
  right = right && 0 == strcmp(pinned_text, text);

  free(text);
  voxgig_release(holder);
  voxgig_release(merged);
  voxgig_release(pair);
  voxgig_release(got);
  voxgig_release(path);
  return right;
}

static void* work(void* arg) {
  job* mine = (job*)arg;
  for (int i = 0; i < ROUNDS; i++) {
    mine->wrong += injects(mine->id) ? 0 : 1;
    mine->wrong += validates(mine->id) ? 0 : 1;
    mine->wrong += reads(mine->id) ? 0 : 1;
  }
  return NULL;
}

int main(void) {
  pthread_t threads[THREADS];
  job jobs[THREADS];
  int wrong = 0;
  pin_one();
  for (int i = 0; i < THREADS; i++) {
    jobs[i] = (job){.id = i, .wrong = 0};
    if (0 != pthread_create(&threads[i], NULL, work, &jobs[i]))
      return 1;
  }
  for (int i = 0; i < THREADS; i++) {
    pthread_join(threads[i], NULL);
    wrong += jobs[i].wrong;
  }
  char* text = voxgig_jsonify(pinned, NULL);
  wrong += 0 == strcmp(pinned_text, text) ? 0 : 1;
  free(text);
  free(pinned_text);
  printf("threads: %d threads, %d calls each, %d wrong\n", THREADS, 3 * ROUNDS, wrong);
  return 0 == wrong ? 0 : 1;
}
