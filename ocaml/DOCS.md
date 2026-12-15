# OCaml port — the full guide

This document covers the OCaml-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

The whole library is two source files under `src/` and needs nothing but the
OCaml compiler. Compile it into your project (`ocamlc -I src src/vregex.ml
src/voxgig_struct.ml ...`) and `open Voxgig_struct`.

## Representation of data

| JSON-shape thing        | OCaml representation               |
|-------------------------|------------------------------------|
| object / map            | `Map of omap` (insertion-ordered)  |
| array / list            | `List of value list ref`           |
| string                  | `Str of string`                     |
| number (int or decimal) | `Num of float`                      |
| boolean                 | `Bool of bool`                      |
| JSON `null`             | `Null`                              |
| undefined / absent      | `Noval`                             |
| function (commands)     | `Func of injector`                  |

Nodes are **mutable and reference-stable** on purpose: `merge`, `walk`,
`inject`, `transform`, `validate` mutate nodes in place and depend on shared
references. Build nodes directly (or with `jm` / `jt`); the in-tree `omap`
preserves insertion order.

### `Noval` vs `Null`

Unlike the single-`nil` ports (Python, Clojure, Lua), OCaml keeps the two
canonical concepts apart, exactly like TypeScript and Rust:

- `Noval` — the TS `undefined`: a property is absent. **Not** a scalar.
- `Null` — JSON `null`: a real value.

The Group A / Group B rules ([`design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md))
decide which one a slot collapses to:

- **Group A** readers — `getprop`, `getelem`, `haskey` — treat a stored `Null`
  as "no value" (they return the default).
- **Group B** processors — `setprop`, `clone`, `merge`, `walk`, `inject`,
  `transform`, `validate`, `select` — preserve `Null` literally. The internal
  `lookup_` is the raw reader they use when null must survive.

```ocaml
typify Noval            (* T_noval *)
typify Null             (* T_scalar lor T_null *)
stringify Noval         (* "" *)
stringify Null          (* "null" *)
```

## The public API

Names are the canonical names, lower-smushed or snake_cased:

- **Lookups / paths:** `getpath`, `setpath`, `getprop`, `setprop`, `getelem`,
  `delprop`, `haskey`, `keysof`, `items`.
- **Predicates / kinds:** `isnode`, `ismap`, `islist`, `iskey`, `isfunc`,
  `isempty`, `typify`, `typename`.
- **Values:** `clone`, `merge`, `walk`, `size`, `slice`, `pad`, `flatten`,
  `filter`, `getdef`, `strkey`.
- **Strings / formatting:** `stringify`, `jsonify`, `pathify`, `join`,
  `escre`, `escurl`.
- **Regex (RE2-subset uniform API):** `re_compile`, `re_find`, `re_find_all`,
  `re_replace`, `re_test`, `re_escape`. Backed by the in-tree `Vregex` engine.
- **By-example engine:** `inject`, `transform`, `validate`, `select`, and the
  injector helpers `check_placement`, `injector_args`, `inject_child`.
- **Condensed structures:** `condense`, `condenseview`, `expand`,
  `iscondensed`.
- **Builders / markers:** `jm`, `jt`, `skip`, `delete`, the `t_*` type
  constants and `m_keypre` / `m_keypost` / `m_val`.

Many functions take OCaml optional arguments where the canonical has optional
parameters, e.g. `getprop ?alt v key`, `slice ?start ?stop ?mutate v`,
`stringify ?maxlen ?pretty v`, `merge ?maxdepth objs`.

## Examples

```ocaml
open Voxgig_struct

(* merge: later wins; the first node is modified in place *)
merge (jt [jm [Str "a"; Num 1.0]; jm [Str "b"; Num 2.0]])   (* {a:1,b:2} *)

(* transform: spec mirrors the output; backticks pull from the data *)
transform (jm [Str "name"; Str "alice"])
          (jm [Str "user"; jm [Str "id"; Str "`name`"]])     (* {user:{id:alice}} *)

(* validate: plain values are typed defaults; `$STRING` etc. are commands *)
validate (jm [Str "a"; Str "x"]) (jm [Str "a"; Str "`$STRING`"])  (* {a:x} *)

(* validate: a list led by `$NOF` counts the specs that admit the value *)
validate (Num 1.0)
  (jt [Str "`$NOF`"; jm [Str "min"; Num 1.0]; Str "`$STRING`"; Str "`$NUMBER`"])  (* 1 *)

(* validate: `$LEN` bounds a length, `$RANGE` a number *)
validate (Str "abc")
  (jt [Str "`$LEN`"; jm [Str "min"; Num 1.0; Str "max"; Num 64.0]; Str "`$STRING`"])  (* abc *)
validate (Num 42.0)
  (jt [Str "`$RANGE`"; jm [Str "min"; Num 0.0; Str "lt"; Num 150.0]; Str "`$INTEGER`"])  (* 42 *)

(* validate: `$LIKE` finds a pattern in a string *)
validate (Str "ABC-12")
  (jt [Str "`$LIKE`"; Str "^[A-Z]{3}-[0-9]+$"; Str "`$STRING`"])  (* ABC-12 *)

(* validate: `$KEYS` checks every key name, `$MATCH` the keys a pattern finds *)
validate (jm [Str "name"; Str "Ada"; Str "last_seen"; Num 3.0])
  (jm [Str "`$KEYS`"; jt [Str "`$LIKE`"; Str "^[a-z_]+$"]])  (* {last_seen:3,name:Ada} *)
validate (jm [Str "id"; Num 1.0; Str "x-trace"; Str "abc"])
  (jm [Str "id"; Str "`$INTEGER`"; Str "`$MATCH`"; jm [Str "^x-"; Str "`$STRING`"]])
  (* {id:1,x-trace:abc} *)

(* validate: `$CONTAINS` counts the items a spec admits, `$UNIQUE` refuses repeats *)
validate (jt [Num 1.0; Str "a"])
  (jt [Str "`$CONTAINS`"; jm [Str "min"; Num 1.0]; Str "`$STRING`"])  (* [1,a] *)
validate (jt [jm [Str "id"; Num 1.0]; jm [Str "id"; Num 2.0]])
  (jt [Str "`$UNIQUE`"; Str "id"])  (* [{id:1},{id:2}] *)

(* validate: `$IF` picks a spec by a condition read as a select query *)
validate (jm [Str "kind"; Str "card"; Str "number"; Str "4242"])
  (jt [Str "`$IF`"; jm [Str "kind"; Str "card"];
       jm [Str "kind"; Str "`$STRING`"; Str "number"; Str "`$STRING`"];
       jm [Str "kind"; Str "`$STRING`"; Str "iban"; Str "`$STRING`"]])
  (* {kind:card,number:4242} *)

(* select: MongoDB-style query over children *)
select (jt [jm [Str "a"; Num 1.0]; jm [Str "a"; Num 2.0]])
       (jm [Str "a"; jm [Str "`$GT`"; Num 1.0]])             (* [{$KEY:1,a:2}] *)
```

The count is a `Num` or a map of `min` and `max`. `` Str "`$ALL`" `` leads a
list the same way, without a count, and holds when every spec admits the
value. There is no `$ONE`; the full checker list is in the
[language-neutral reference](../DOCS.md#validate-checkers-inside-backticks-in-a-validate-spec).
A spec that names a checker `validate` does not define is rejected before any
data is read, with `Unknown validator $FOO at field a.`

`` Str "`$LEN`" `` takes a bound written as for a `$NOF` count, and holds
when the value's length is within it: a `Str` counts code points rather than
bytes, a `List` its elements, and a `Map` its keys, and any other value fails.
`` Str "`$RANGE`" `` takes a map of `min` or `gt` with `max` or `lt`, and
fails on anything but a `Num`. `min` and `max` include their bound, while `gt`
and `lt` exclude it. `` Str "`$LIKE`" `` takes a pattern, and holds when the
in-tree engine in `src/vregex.ml` finds it in a `Str`, anywhere unless the
pattern is anchored; any other value fails. Each takes at most one spec,
which must also admit the value.

That engine reads a malformed pattern leniently rather than rejecting it: an
unclosed `(` or `[` runs to the end of the pattern, and a stray `)` ends it.
So a `$LIKE` pattern is invalid only when it is not a `Str`, or when a
repetition count is too large for an `int`.

`` Str "`$KEYS`" `` is a key of a map spec, and every key name of the data map
must be a `Str` its spec admits: with the preceding spec, a key `X-Id` fails
with `Expected key X-Id at field <root> to match [like,^[a-z_]+$].` It
neither opens nor closes the map. `` Str "`$MATCH`" `` maps a pattern to a
spec, and the value of each key the spec does not name must satisfy the spec
of every pattern that finds the key. Its patterns compile in the same engine
as `$LIKE`, which reads a malformed pattern the same lenient way. A map spec with
`$MATCH` stays closed to any other key unless `$OPEN` or `$REST` opens it, so
`{id:1,note:hi}` fails with `Unexpected keys at field <root>: note`.

`` Str "`$CONTAINS`" `` leads a list with a count written as for `$NOF` and one
spec, and holds when the value is a `List` and the number of its items that
spec admits is within the count; it fills no defaults in the items.
`` Str "`$UNIQUE`" `` holds when no two items are equal by the JSON equality
`$EXACT` uses, or, with a key, when no two `Map` items hold equal values at
that key: `["a","b","a"]` fails with
`Expected unique items at field <root>, but 0 and 2 are both: a.` An item that
lacks the key is not compared, while a stored `Null` is.

`` Str "`$IF`" `` takes a condition, a spec, and an optional third spec. The
condition is read as a `select` query (its maps are open and a literal means
equals), and the value is validated against the second item when the
condition admits it, else against the third. The chosen spec stands in place
of the directive, so the preceding example fails for `{kind:card}` with
`Expected field number to be string, but found no value.` Without a third
spec, a value the condition refuses stands as it is.

`` Str "`$DEFS`" `` is a key of a map spec holding specs for `$REF` to name,
and the data is never matched against it. A reference names a definition by
its path, backticks included, as in `` jt [Str "`$REF`"; Str "`$DEFS`.node"] ``,
and a definition may refer to itself.

## Testing

`make test` compiles `src/`, omni's `omni.ml` and `test/runner.ml` with
`ocamlc` and runs the entire shared corpus (`../build/test/test.json`) through
the port on [voxgig/omni](https://github.com/voxgig/omni) — the shared test
runner, so the entry loop, the comparison and the `err` and `match` handling
are literally the same code every other port runs.

omni is consumed as a local checkout the Makefile finds via `$OMNI_HOME` or
beside this repository, and is compiled into the TEST binary only: `make lint`
type-checks `src/` alone and nothing shipped names omni (register 4.13).

`test/runner.ml` runs every group the corpus defines — 1808 entries in 82
groups — plus the two `check` entries (`DEF.client`,
client-scoped options, `contextify`) and four single entries that are not part
of any set. Keep it green, keep `python3 ../tools/check_parity.py` green, and
add no runtime dependencies.

## Implementation notes

- The injection state (`inj`) is a mutable record; callers pass a loose
  `injdef` record via the `injarg` variant, so it is never confused with data.
- `skip` / `delete` are `Sentinel` markers.
- Numbers follow JS formatting in `stringify` / `jsonify` (an integral float
  prints without a trailing `.0`); `num_to_string` finds the shortest
  round-tripping representation.
- `src/vregex.ml` is a small backtracking regex engine covering the RE2 subset
  the corpus uses (classes, `\d \w \s \b`, `{n,m}`, groups, alternation, lazy
  quantifiers) — enough for `$LIKE` and the `re_*` API, with no dependency.
