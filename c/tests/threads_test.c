/* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE. */

/* Threads that each use values of their own. Built with ThreadSanitizer, which
 * fails the run where the library itself keeps something they share. */

#include "voxgig_struct.h"

#include <pthread.h>
#include <stdio.h>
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

static void* work(void* arg) {
  job* mine = (job*)arg;
  for (int i = 0; i < ROUNDS; i++) {
    mine->wrong += injects(mine->id) ? 0 : 1;
    mine->wrong += validates(mine->id) ? 0 : 1;
  }
  return NULL;
}

int main(void) {
  pthread_t threads[THREADS];
  job jobs[THREADS];
  int wrong = 0;
  for (int i = 0; i < THREADS; i++) {
    jobs[i] = (job){.id = i, .wrong = 0};
    if (0 != pthread_create(&threads[i], NULL, work, &jobs[i]))
      return 1;
  }
  for (int i = 0; i < THREADS; i++) {
    pthread_join(threads[i], NULL);
    wrong += jobs[i].wrong;
  }
  printf("threads: %d threads, %d calls each, %d wrong\n", THREADS, 2 * ROUNDS, wrong);
  return 0 == wrong ? 0 : 1;
}
