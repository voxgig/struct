# Struct for C

> C99/C11 port of the canonical TypeScript implementation.
>
> **Status: complete.** Full TS-canonical parity: all 52 functions, 15 type
> bit-flags, 3 mode constants (`VOXGIG_M_KEYPRE` / `VOXGIG_M_KEYPOST` / `VOXGIG_M_VAL`),
> `SKIP` / `DELETE` sentinels (pointer-identity), and the `voxgig_injection`
> state machine. `inject` / `transform` / `validate` / `select` all dispatch
> through the canonical injector machinery: 13 transform commands, 26
> validate checkers, 8 select operators.
>
> Passes the shared corpus (2085/2085), run on
> [voxgig/omni](https://github.com/voxgig/omni) — the shared test runner,
> consumed as a local checkout. Run it with `make test` from `c/`.

For motivation, language-neutral concepts, and the cross-language
parity matrix, see the [top-level README](../README.md) and
[REPORT.md](../design/REPORT.md).


## Install

In the monorepo:

```bash
git clone https://github.com/voxgig/omni ../../omni   # the test runner

cd c
make build       # compile the library (no omni)
make test        # the smoke and regex tests, the shared corpus, the client test
make smoke       # just the smoke test
make regex       # just the regex engine's own checks
make corpus      # just the corpus driver
make sanitize    # build + run with ASan + UBSan; fails on a leak on Linux
make threads     # threads side by side with ThreadSanitizer; part of sanitize
make check_leak  # build + run under valgrind; fails on a leak
```

Set `OMNI_HOME` if the checkout is somewhere else. Only the tests need it —
nothing in `src/` names omni.

The library is organised across `src/`:

- [`value.h`](./src/value.h) / [`value.c`](./src/value.c) — `voxgig_value`
  tagged union, reference-counted `voxgig_list` / `voxgig_map`, sentinels,
  type bit-flags, predicates.
- [`value_io.h`](./src/value_io.h) / [`value_io.c`](./src/value_io.c) — JSON
  parse / serialise via an in-tree, hand-written recursive-descent
  parser/printer (no third-party dependency).
- [`utility.c`](./src/utility.c) — minor utilities plus `walk` / `merge`
  / `getpath` / `setpath`.
- [`inject.c`](./src/inject.c) — `voxgig_injection` state machine, `_injectstr`,
  `_injecthandler`.
- [`transform.c`](./src/transform.c) — `transform` / `validate` / `select`
  and all transform commands / validate checkers / select operators.

Symbol prefix `voxgig_`. Compiler: any C11-capable (gcc / clang). Dependencies:

- **No third-party dependency.** JSON text is parsed/serialised by the
  in-tree recursive-descent code in `value_io.c`; runtime values use the
  custom `voxgig_value` type.
- `libm` (the standard math library) for `floor` / `isfinite`.

```c
#include "voxgig_struct.h"

int main(void) {
  voxgig_value* store = voxgig_parse_json("{\"db\":{\"host\":\"localhost\"}}", 0);
  voxgig_value* path  = voxgig_new_string("db.host");
  voxgig_value* host  = voxgig_getpath(store, path, NULL);
  /* host is "localhost" */
  voxgig_release(host);
  voxgig_release(path);
  voxgig_release(store);
  return 0;
}
```


## Calling convention

All public functions take and return `voxgig_value*`. Pointers are
explicitly reference-counted:

- Constructors (`voxgig_new_*`) return an owned reference with refcount 1.
- Functions that return a `voxgig_value*` transfer one owned reference to
  the caller — call `voxgig_release()` when done.
- Functions that take `voxgig_value*` parameters borrow them (caller still
  owns its reference) unless documented otherwise.
- `voxgig_retain(v)` adds a reference; `voxgig_release(v)` removes one (and
  frees when the count reaches zero).

`voxgig_list` and `voxgig_map` are reference-stable containers — mutation on
one alias is visible through every alias.

Threads may call the library side by side, each with values of its own. The
count of a value isn't atomic, so use a value on one thread at a time. A value
that threads only read may be shared once `voxgig_pin(v)` has pinned it, for the
rest of the program.


## Function reference

Namespace `voxgig_*`. Function names mirror the canonical API in lowercase.

### Minor utilities (29)

```c
const char*  voxgig_typename(int t);
voxgig_value*    voxgig_getdef(voxgig_value* val, voxgig_value* alt);
bool         voxgig_isnode(const voxgig_value* v);
bool         voxgig_ismap(const voxgig_value* v);
bool         voxgig_islist(const voxgig_value* v);
bool         voxgig_iskey(const voxgig_value* v);
bool         voxgig_isempty(const voxgig_value* v);
bool         voxgig_isfunc(const voxgig_value* v);
int64_t      voxgig_size(const voxgig_value* v);
voxgig_value*    voxgig_slice(voxgig_value* v, voxgig_value* start, voxgig_value* end, bool mutate);
char*        voxgig_pad(voxgig_value* str, voxgig_value* padding, voxgig_value* padchar);
int          voxgig_typify(const voxgig_value* v);
voxgig_value*    voxgig_getelem(voxgig_value* val, voxgig_value* key, voxgig_value* alt);
voxgig_value*    voxgig_getprop(voxgig_value* val, voxgig_value* key, voxgig_value* alt);
char*        voxgig_strkey(voxgig_value* key);
voxgig_strvec    voxgig_keysof(voxgig_value* val);
bool         voxgig_haskey(voxgig_value* val, voxgig_value* key);
voxgig_value*    voxgig_items_v(voxgig_value* val);
voxgig_value*    voxgig_flatten(voxgig_value* list, voxgig_value* depth);
voxgig_value*    voxgig_filter(voxgig_value* val, voxgig_itemcheck_fn check, void* ud);
char*        voxgig_escre(voxgig_value* v);
char*        voxgig_escurl(voxgig_value* v);
char*        voxgig_join_v(voxgig_value* arr, voxgig_value* sep, voxgig_value* url);
char*        voxgig_jsonify(voxgig_value* val, voxgig_value* flags);
char*        voxgig_stringify(voxgig_value* val, int maxlen);
char*        voxgig_pathify(voxgig_value* val, int startin, int endin);
voxgig_value*    voxgig_clone(voxgig_value* v);
voxgig_value*    voxgig_delprop(voxgig_value* parent, voxgig_value* key);
voxgig_value*    voxgig_setprop(voxgig_value* parent, voxgig_value* key, voxgig_value* val);
```

Worked examples. Each builds its inputs as `voxgig_value*`, calls the
function, and shows the result in C's native notation; optional TS
arguments are passed as `NULL`.

`voxgig_isnode` is true for maps and lists, false for scalars:

<!-- example: minor/isnode#map -->
```c
voxgig_value* node = voxgig_parse_json("{\"a\":1}", 0);
bool yes = voxgig_isnode(node);                 /* true */
```
<!-- => true -->

`voxgig_ismap` is true only for maps; `voxgig_islist` only for lists:

<!-- example: minor/ismap#map -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":1}", 0);
bool yes = voxgig_ismap(m);                     /* true */
```

<!-- => true -->

<!-- example: minor/islist#list -->
```c
voxgig_value* l = voxgig_parse_json("[1,2]", 0);
bool yes = voxgig_islist(l);                     /* true */
```

<!-- => true -->

`voxgig_iskey` is true for non-empty strings and integers (valid keys):

<!-- example: minor/iskey#str -->
```c
voxgig_value* k = voxgig_new_string("name");
bool yes = voxgig_iskey(k);                      /* true */
```

<!-- => true -->

`voxgig_isempty` is true for null, empty string, empty list, or empty map:

<!-- example: minor/isempty#empty -->
```c
voxgig_value* l = voxgig_new_list();
bool yes = voxgig_isempty(l);                    /* true */
```

<!-- => true -->

`voxgig_typify` returns a bit-field combining a kind flag (`VOXGIG_T_SCALAR` /
`VOXGIG_T_NODE`) with a specific type flag:

<!-- example: minor/typify#int -->
```c
voxgig_value* one = voxgig_new_int(1);
int t = voxgig_typify(one);     /* VOXGIG_T_SCALAR | VOXGIG_T_NUMBER | VOXGIG_T_INTEGER  (201326720) */
```

<!-- => 201326720 -->

`voxgig_typename` looks up the human-friendly name for a type flag:

<!-- example: minor/typename#map -->
```c
const char* name = voxgig_typename(8192);        /* "map"  (8192 == VOXGIG_T_MAP) */
```

<!-- => "map" -->

`voxgig_size` counts list elements, map entries, or string bytes:

<!-- example: minor/size#three -->
```c
voxgig_value* list = voxgig_parse_json("[1,2,3]", 0);
int64_t n = voxgig_size(list);                  /* 3 */
```
<!-- => 3 -->

`voxgig_slice` keeps the first *N*; a list slice takes a `start`/`end`
pair of boxed integers, `end` exclusive:

<!-- example: minor/slice#mid -->
```c
voxgig_value* list = voxgig_parse_json("[1,2,3,4,5]", 0);
voxgig_value* mid  = voxgig_slice(list, voxgig_new_int(1), voxgig_new_int(4), false);
/* [2, 3, 4] */
```
<!-- => [2, 3, 4] -->

A negative `start` with no `end` drops the last *|start|* items, so on a
string it returns the head:

<!-- example: minor/slice#strhead -->
```c
voxgig_value* str  = voxgig_new_string("abcdef");
voxgig_value* head = voxgig_slice(str, voxgig_new_int(-3), NULL, false);
/* "abc"  (drops the last 3) */
```
<!-- => "abc" -->

`voxgig_pad` right-pads to the given width (negative width left-pads):

<!-- example: minor/pad#right -->
```c
voxgig_value* a = voxgig_new_string("a");
char* padded = voxgig_pad(a, voxgig_new_int(3), NULL);   /* "a  " */
```
<!-- => "a  " -->

`voxgig_getprop` reads a key from a map or list, returning an owned
reference:

<!-- example: minor/getprop#hit -->
```c
voxgig_value* m = voxgig_parse_json("{\"x\":1}", 0);
voxgig_value* x = voxgig_getprop(m, voxgig_new_string("x"), NULL);   /* 1 */
```
<!-- => 1 -->

`voxgig_setprop` sets a key, returning the (mutated) parent:

<!-- example: minor/setprop#set -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":1}", 0);
voxgig_value* out = voxgig_setprop(m, voxgig_new_string("b"), voxgig_new_int(2));   /* {a:1,b:2} */
```

<!-- => {"a": 1, "b": 2} -->

`voxgig_delprop` removes a key, returning the (mutated) parent:

<!-- example: minor/delprop#del -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":1,\"b\":2}", 0);
voxgig_value* out = voxgig_delprop(m, voxgig_new_string("a"));   /* {b:2} */
```

<!-- => {"b": 2} -->

`voxgig_getelem` is list-specific and supports `-1`-from-the-end indexing:

<!-- example: minor/getelem#neg -->
```c
voxgig_value* list = voxgig_parse_json("[10,20,30]", 0);
voxgig_value* last = voxgig_getelem(list, voxgig_new_int(-1), NULL);   /* 30 */
```

<!-- => 30 -->

`voxgig_haskey` is true when the key is present (a stored null reads as absent):

<!-- example: minor/haskey#hit -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":1}", 0);
bool yes = voxgig_haskey(m, voxgig_new_string("a"));   /* true */
```

<!-- => true -->

`voxgig_items_v` returns the map entries as a list of `[key, value]` pairs:

<!-- example: minor/items#map -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":1,\"b\":2}", 0);
voxgig_value* pairs = voxgig_items_v(m);         /* [["a",1],["b",2]] */
```

<!-- => [["a", 1], ["b", 2]] -->

`voxgig_strkey` coerces a key to its string form (a double truncates):

<!-- example: minor/strkey#num -->
```c
voxgig_value* k = voxgig_new_double(2.2);
char* s = voxgig_strkey(k);                      /* "2" */
```

<!-- => "2" -->

`voxgig_keysof` returns the keys of a map in sorted order:

<!-- example: minor/keysof#sorted -->
```c
voxgig_value* m = voxgig_parse_json("{\"b\":4,\"a\":5}", 0);
voxgig_strvec keys = voxgig_keysof(m);          /* ["a", "b"]  (sorted) */
```
<!-- => ["a", "b"] -->

`voxgig_filter` passes each `[key, value]` pair to the check and returns
the matching **values** (not the pairs):

<!-- example: minor/filter#gt3 -->
```c
/* check returns true when element 1 (the value) is > 3 */
voxgig_value* list = voxgig_parse_json("[1,2,3,4,5]", 0);
voxgig_value* kept = voxgig_filter(list, gt3, NULL);   /* [4, 5] */
```
<!-- => [4, 5] -->

`voxgig_jsonify` pretty-prints by default (indent 2); pass a `flags` map
with `{"indent":0}` for the compact form:

<!-- example: minor/jsonify#map -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":1}", 0);
char* pretty = voxgig_jsonify(m, NULL);
/* "{\n  \"a\": 1\n}" */
```
<!-- => "{\n  \"a\": 1\n}" -->

<!-- example: minor/jsonify#compact -->
```c
voxgig_value* m     = voxgig_parse_json("{\"a\":1,\"b\":2}", 0);
voxgig_value* flags = voxgig_parse_json("{\"indent\":0}", 0);
char* compact = voxgig_jsonify(m, flags);       /* "{\"a\":1,\"b\":2}" */
```
<!-- => "{\"a\":1,\"b\":2}" -->

`voxgig_stringify` is the compact, quote-light form — keys are sorted and
object braces are kept; the second argument caps the length (the `...`
counts, `-1` means no cap):

<!-- example: minor/stringify#brace -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":1,\"b\":[2,3]}", 0);
char* s = voxgig_stringify(m, -1);              /* "{a:1,b:[2,3]}" */
```
<!-- => "{a:1,b:[2,3]}" -->

<!-- example: minor/stringify#max -->
```c
voxgig_value* str = voxgig_new_string("verylongstring");
char* s = voxgig_stringify(str, 5);             /* "ve..." */
```
<!-- => "ve..." -->

`voxgig_clone` makes a deep copy — nested nodes are independent:

<!-- example: minor/clone#deep -->
```c
voxgig_value* m = voxgig_parse_json("{\"a\":{\"b\":[1,2]}}", 0);
voxgig_value* copy = voxgig_clone(m);            /* {a:{b:[1,2]}}  (a deep copy) */
```

<!-- => {"a": {"b": [1, 2]}} -->

`voxgig_flatten` flattens nested lists one level by default; pass a boxed
integer `depth` for more:

<!-- example: minor/flatten#nested -->
```c
voxgig_value* list = voxgig_parse_json("[1,[2,[3]]]", 0);
voxgig_value* flat = voxgig_flatten(list, NULL);   /* [1, 2, [3]]  (one level by default) */
```

<!-- => [1, 2, [3]] -->

`voxgig_pathify` joins a string-list into a dot-path:

<!-- example: minor/pathify#parts -->
```c
voxgig_value* parts = voxgig_parse_json("[\"a\",\"b\",\"c\"]", 0);
char* path = voxgig_pathify(parts, 0, 0);        /* "a.b.c" */
```

<!-- => "a.b.c" -->

`voxgig_escre` escapes regex metacharacters:

<!-- example: minor/escre#dots -->
```c
voxgig_value* s = voxgig_new_string("a.b+c");
char* esc = voxgig_escre(s);                     /* "a\\.b\\+c" */
```

<!-- => "a\\.b\\+c" -->

`voxgig_escurl` percent-encodes a string for use in a URL:

<!-- example: minor/escurl#space -->
```c
voxgig_value* s = voxgig_new_string("hello world?");
char* esc = voxgig_escurl(s);                    /* "hello%20world%3F" */
```

<!-- => "hello%20world%3F" -->

`voxgig_join_v` joins a list with a separator, and merges repeats of a
one-character one (the optional `url` flag keeps the `//` of the first part):

<!-- example: minor/join#sep -->
```c
voxgig_value* list = voxgig_parse_json("[\"a\",\"b\",\"c\"]", 0);
char* joined = voxgig_join_v(list, voxgig_new_string("/"), NULL);   /* "a/b/c" */
```

<!-- => "a/b/c" -->

### Major utilities (8)

```c
voxgig_value*    voxgig_walk(voxgig_value* val, voxgig_walkapply_fn before,
                     voxgig_walkapply_fn after, int maxdepth, void* ud);
voxgig_value*    voxgig_merge(voxgig_value* val, int maxdepth);
voxgig_value*    voxgig_getpath(voxgig_value* store, voxgig_value* path, voxgig_injection* injdef);
voxgig_value*    voxgig_setpath(voxgig_value* store, voxgig_value* path, voxgig_value* val,
                        voxgig_injection* injdef);
voxgig_value*    voxgig_inject(voxgig_value* val, voxgig_value* store, voxgig_injection* injdef);
voxgig_value*    voxgig_transform(voxgig_value* data, voxgig_value* spec, voxgig_injection* injdef);
voxgig_value*    voxgig_validate(voxgig_value* data, voxgig_value* spec, voxgig_injection* injdef);
voxgig_value*    voxgig_select(voxgig_value* children, voxgig_value* query);
```

`voxgig_getpath` reads a deep value — argument order is `(store, path)`,
the path a dot-string or string-list:

<!-- example: getpath/basic#deep -->
```c
voxgig_value* store = voxgig_parse_json("{\"a\":{\"b\":{\"c\":42}}}", 0);
voxgig_value* v = voxgig_getpath(store, voxgig_new_string("a.b.c"), NULL);   /* 42 */
```
<!-- => 42 -->

`voxgig_setpath` writes a deep value, returning the (mutated) store:

<!-- example: minor/setpath#nested -->
```c
voxgig_value* store = voxgig_parse_json("{\"a\":1,\"b\":2}", 0);
voxgig_value* out = voxgig_setpath(store, voxgig_new_string("b"), voxgig_new_int(22), NULL);   /* {a:1,b:22} */
```

<!-- => {"a": 1, "b": 22} -->

`voxgig_merge` deep-merges a list of nodes — last input wins, maps
deep-merge, lists merge by index:

<!-- example: merge#basic -->
```c
voxgig_value* vals = voxgig_parse_json(
    "[{\"a\":1,\"b\":2,\"k\":[10,20],\"x\":{\"y\":5,\"z\":6}},"
    " {\"b\":3,\"d\":4,\"e\":8,\"k\":[11],\"x\":{\"y\":7}}]", 0);
voxgig_value* out = voxgig_merge(vals, VOXGIG_MAXDEPTH);
/* {a:1,b:3,d:4,e:8,k:[11,20],x:{y:7,z:6}} */
```

<!-- => {"a": 1, "b": 3, "d": 4, "e": 8, "k": [11, 20], "x": {"y": 7, "z": 6}} -->

`voxgig_inject` replaces backtick references in strings with store values:

<!-- example: inject#basic -->
```c
voxgig_value* val   = voxgig_parse_json("{\"x\":\"`a`\",\"y\":2}", 0);
voxgig_value* store = voxgig_parse_json("{\"a\":1}", 0);
voxgig_value* out   = voxgig_inject(val, store, NULL);   /* {x:1,y:2} */
```

<!-- => {"x": 1, "y": 2} -->

`voxgig_transform` builds a result by example. A command like `$EACH`
appears in **value** position — as the first element of a list
`["`$EACH`", path, subspec]` — mapping the sub-spec over every entry at
`path`:

<!-- example: transform/each#basic -->
```c
voxgig_value* data = voxgig_parse_json("{\"v\":1,\"a\":[{\"q\":13},{\"q\":23}]}", 0);
voxgig_value* spec = voxgig_parse_json(
    "{\"x\":{\"y\":[\"`$EACH`\",\"a\",{\"q\":\"`$COPY`\",\"r\":\"`.q`\",\"p\":\"`...v`\"}]}}", 0);
voxgig_value* out = voxgig_transform(data, spec, NULL);
/* { x: { y: [ { q: 13, r: 13, p: 1 }, { q: 23, r: 23, p: 1 } ] } } */
```
<!-- => {"x": {"y": [{"p": 1, "q": 13, "r": 13}, {"p": 1, "q": 23, "r": 23}]}} -->

Putting a command in **key** position (or, for `$APPLY`, directly under a
map) is an error — commands must be list values:

<!-- example: transform/apply#badkey -->
```c
voxgig_value* spec = voxgig_parse_json("{\"x\":\"`$APPLY`\"}", 0);
voxgig_value* out  = voxgig_transform(voxgig_new_map(), spec, NULL);
/* error: $APPLY: invalid placement in parent map, expected: list. */
```
<!-- throws: invalid placement in parent map -->

`voxgig_validate` checks data against a shape spec (leaves are type
checkers); it returns the data on success and errors on mismatch:

<!-- example: validate#shape -->
```c
voxgig_value* data = voxgig_parse_json("{\"name\":\"Ada\",\"age\":36}", 0);
voxgig_value* spec = voxgig_parse_json("{\"name\":\"`$STRING`\",\"age\":\"`$INTEGER`\"}", 0);
voxgig_value* out  = voxgig_validate(data, spec, NULL);   /* {name:"Ada",age:36}  (throws on mismatch) */
```

<!-- => {"age": 36, "name": "Ada"} -->

Besides the type checkers, a spec list led by `` `$NOF` `` counts the specs
that admit the value: `` ["`$NOF`", n, spec, …] `` holds when as many specs
admit it as `n` allows, where `n` is an integer or a map with `min`, `max` or
both. `` ["`$ALL`", spec, …] `` holds when every spec admits the value. A spec
admits a value when validating the value against it finds no error and gives
back every member of the value unchanged. There is no `$ONE`: write
`` ["`$ONE`", a, b] `` as `` ["`$NOF`", {"min": 1}, a, b] ``.

Three more list checkers constrain a value. `` ["`$LEN`", n, spec?] ``
holds when the value's length is within `n`, a bound written as for `$NOF`.
Strings count code points, not the bytes `voxgig_size` counts; lists count
elements and maps keys. `` ["`$RANGE`", bound, spec?] `` holds when the value
is a number within the bound, a map of `min` or `gt` and `max` or `lt`.
`` ["`$LIKE`", pattern, spec?] `` holds when the value is a string the pattern
finds, with the in-tree engine in `src/regex.c`, anywhere in it unless the
pattern is anchored. Each takes at most one spec, which must also admit the
value. `min` and `max` include their bound, while `gt` and `lt` exclude it.

Six more checkers constrain a map's keys or a list's items. In a map spec,
`` "`$KEYS`": spec `` holds when the spec admits every key name of the data
map as a string, and `` "`$MATCH`": {pattern: spec, …} `` checks the value of
each key the spec does not name against the spec of every pattern that finds
the key, with the same in-tree engine `$LIKE` uses. A map spec with `$MATCH`
stays closed to other keys unless `$OPEN` or `$REST` opens it.
`` "`$DEFS`": {name: spec, …} `` holds specs for `$REF` to name, as
`` "`$DEFS`.name" ``, and is never matched against the data.
`` ["`$CONTAINS`", n, spec] `` holds when the value is a list and the number of
its items the spec admits is within `n`, a count written as for `$NOF`.
`` ["`$UNIQUE`", key?] `` holds when the value is a list with no two equal
items, or, with a key, no two map items holding equal values at that key, so
`["a","b","a"]` fails with
`Expected unique items at field <root>, but 0 and 2 are both: a.`
`` ["`$IF`", cond, then, else?] `` validates the value against `then` when
`cond`, whose maps are open and whose literals mean equals, admits it, and
otherwise against `else`, if given.

A spec that names a checker `voxgig_validate` does not define is rejected
before any data is read, and nothing is validated. The whole-string reference
`` "`$FOO`" `` names a checker, and so does a misspelling of a defined one in
another case, such as `` "`$string`" ``. The message is
`Unknown validator $FOO at field a.`

`voxgig_select` finds the children matching a query — each match is tagged
with its `$KEY`:

<!-- example: select#query -->
```c
voxgig_value* children = voxgig_parse_json(
    "{\"a\":{\"name\":\"Alice\",\"age\":30},\"b\":{\"name\":\"Bob\",\"age\":25}}", 0);
voxgig_value* query = voxgig_parse_json("{\"age\":30}", 0);
voxgig_value* hits  = voxgig_select(children, query);   /* [{name:"Alice",age:30,$KEY:"a"}] */
```

<!-- => [{"$KEY": "a", "age": 30, "name": "Alice"}] -->

### Condensed structures (4)

```c
voxgig_value*    voxgig_condense(voxgig_value* val);
voxgig_value*    voxgig_expand(voxgig_value* cond);
bool         voxgig_iscondensed(const voxgig_value* val);
voxgig_cview     voxgig_condenseview(voxgig_value* cond, voxgig_value* idx,
                         voxgig_value* memo);   /* release with voxgig_cview_free */
```

### Builder helpers (2)

```c
voxgig_value*    voxgig_jm_va(int n, voxgig_value** kv);   /* JSON map from k,v,k,v,... */
voxgig_value*    voxgig_jt_va(int n, voxgig_value** v);    /* JSON list from positional args */
```

### Injection helpers (3)

```c
bool          voxgig_check_placement(int modes, const char* ijname,
                                 int parent_types, voxgig_injection* inj);
voxgig_value*     voxgig_injector_args(const int* argTypes, size_t n, voxgig_value* args);
voxgig_injection* voxgig_inject_child(voxgig_value* child, voxgig_value* store, voxgig_injection* inj);
```


## Constants

### Type bit-flags

```c
VOXGIG_T_ANY, VOXGIG_T_NOVAL, VOXGIG_T_BOOLEAN, VOXGIG_T_DECIMAL, VOXGIG_T_INTEGER, VOXGIG_T_NUMBER,
VOXGIG_T_STRING, VOXGIG_T_FUNCTION, VOXGIG_T_SYMBOL, VOXGIG_T_NULL, VOXGIG_T_LIST, VOXGIG_T_MAP,
VOXGIG_T_INSTANCE, VOXGIG_T_SCALAR, VOXGIG_T_NODE
```

### Mode constants

```c
VOXGIG_M_KEYPRE, VOXGIG_M_KEYPOST, VOXGIG_M_VAL
```

### Sentinels (pointer identity)

```c
voxgig_skip_sentinel()    /* singleton; compare voxgig_is_skip(v) */
voxgig_delete_sentinel()  /* singleton; compare voxgig_is_delete(v) */
```


## Object model

```
voxgig_value
├── kind: VOXGIG_VAL_UNDEF | VOXGIG_VAL_NULL | VOXGIG_VAL_BOOL | VOXGIG_VAL_INT |
│         VOXGIG_VAL_DOUBLE | VOXGIG_VAL_STRING | VOXGIG_VAL_LIST | VOXGIG_VAL_MAP |
│         VOXGIG_VAL_FUNC | VOXGIG_VAL_SENTINEL
├── refcount: size_t
└── as: union { bool b; int64_t i; double d; ... }
```

- `voxgig_list` is a dynamic array of `voxgig_value*` slots; reference-stable.
- `voxgig_map` is an insertion-ordered vector of key/value entries plus an
  open-addressing hash index. Insertion order is preserved (required by
  the inject machinery's `$`-suffix key partition).
- `VOXGIG_VAL_UNDEF` and `VOXGIG_VAL_NULL` are distinct (mirrors TS `NONE` vs
  JSON null).
- Function values box an injector (`voxgig_injector_fn`) or a modify
  (`voxgig_modify_fn`) callback plus an opaque `void* ud` closure pointer.


## Test status

`tests/struct_corpus_test.c` runs `../build/test/test.json` on
[voxgig/omni](https://github.com/voxgig/omni), the shared test runner. Every
group the corpus defines runs — **2085 entries in 88 groups**, plus `merge.basic`, `inject.basic` and `transform.basic` (single
entries, not sets) and the two `check` entries in `tests/client_test.c`.

Each group is one assertion: the runner stops at its first failing entry and
names the index, the entry, and both values. `$LIKE` matches via the in-tree
Thompson NFA regex engine (`voxgig_re_test`), so the `select.operators` regex
cases pass in full.


## Regex

Uniform regex API (see `/design/REGEX_API.md`). The C port **ships its own
RE2-subset Thompson NFA engine** in `src/regex.c` (~700 LOC) — no
external dependency. The wrapper layer (`src/re_util.c`) exposes the
shared `re_*` names alongside the lower-level `voxgig_regex_*` engine
API.

### API

| Function | Returns |
|---|---|
| `voxgig_re_compile(pattern)`                       | `voxgig_regex*` (NULL on bad pattern) |
| `voxgig_re_test(pattern, input)`                   | `bool` |
| `voxgig_re_find(pattern, input)`                   | `voxgig_strvec` of `[whole, group1, …]` |
| `voxgig_re_find_all(pattern, input)`               | `voxgig_strvec_vec` (one row per match) |
| `voxgig_re_replace(pattern, input, replacement)`   | malloc'd `char*` |
| `voxgig_re_replace_cb(re, input, cb, ud)`          | malloc'd `char*` (callback variant) |
| `voxgig_re_escape(literal)`                        | malloc'd `char*` |

The `_re` suffixed variants take an already-compiled `voxgig_regex*`.

### Dialect

The in-tree engine implements the RE2 subset documented in `/design/REGEX.md`:
literals + escapes, `.`, `^`/`$` (the start and end of the whole text),
`* + ? {n} {n,} {n,m}` (greedy + lazy), classes incl. `\d \w \s` and
friends, `\b`/`\B`, `(...)` / `(?:...)`, alternation.

**Not supported** (by design — RE2 doesn't either): backreferences,
lookaround, possessive quantifiers, atomic groups. Backref patterns
compile (the parser treats `\1` as a literal `1`) but never match
back-reference semantics, so `voxgig_re_test("^(a+)\\1$", "aaaa")` returns
`false` rather than erroring. Don't rely on this — write portable
patterns.

### Sharp edges (C-specific)

- **No catastrophic backtracking.** Thompson-NFA construction means
  P1/P2 from the discovery panel finish in microseconds regardless of
  input length.
- **Captures cap.** `VOXGIG_REGEX_MAX_GROUPS = 16` in `regex.h`. Patterns
  with more capturing groups silently truncate.
- **Memory management.** `voxgig_regex*`, `voxgig_strvec`, `voxgig_strvec_vec`,
  and the `char*` returned by `re_replace` are all caller-owned. Use
  `voxgig_regex_free`, `voxgig_strvec_free`, `voxgig_strvec_vec_free`, and `free`
  respectively.
- **Zero-width `re_replace`.** `voxgig_re_replace("a*", "abc", "X")`
  returns `"XXbXcX"` — the convention shared with PCRE/ECMA/Java/.NET
  and the other in-tree Thompson ports (Rust / Lua / Zig). Go (RE2)
  returns `"XbXcX"` instead. (Pre-fix the C engine produced
  `"XaXbXcX"` because greedy quantifiers behaved lazily; the
  `OP_MATCH` handler in `regex.c` is now priority-correct.)

See `/design/REGEX_PATHOLOGICAL.md` for the cross-port pathological-input panel.


## Build and test

```bash
cd c
make build      # compile the library alone
make test       # the smoke and regex tests, the shared corpus, the client test
make smoke      # the API smoke test
make regex      # the regex engine's own checks
make sanitize   # make threads, then the corpus driver with ASan + UBSan
make threads    # threads side by side with ThreadSanitizer
make check_leak # corpus driver under valgrind
make lint       # clang-format --dry-run + clang-tidy
make format     # apply clang-format in place
make clean      # remove built binaries and omni's objects
```


## Known issues

- The corpus run is leak-free under AddressSanitizer with leak detection
  on, and valgrind reports nothing lost. Valgrind does list a few blocks as
  still reachable at exit: the compiled regular expressions the library
  caches in static variables and reuses for the life of the process.
