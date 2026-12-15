# Clojure port — the full guide

This document covers the Clojure-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

Add the Clojure source to your project (Clojars coordinates are published per
release) or depend on this directory directly via a local `deps.edn` `:paths`
entry. Then `(require '[voxgig.struct :as s])`.

Requirements: a JDK and the Clojure CLI. No third-party runtime dependencies.

## Representation of data

| JSON-shape thing        | Clojure representation                       |
|-------------------------|----------------------------------------------|
| object / map            | `java.util.LinkedHashMap` (insertion order)  |
| array / list            | `java.util.ArrayList`                         |
| string                  | `java.lang.String`                            |
| integer                 | `java.lang.Long`                              |
| decimal                 | `java.lang.Double`                            |
| boolean                 | `java.lang.Boolean`                           |
| JSON `null` / undefined | `nil`                                         |
| function (commands)     | a Clojure fn (`fn?`)                          |

Nodes are **mutable and reference-stable** on purpose: the canonical
algorithms (`merge`, `walk`, `inject`, `transform`, `validate`) mutate nodes
in place and depend on shared references. Build nodes with `LinkedHashMap` /
`ArrayList` (or the `jm` / `jt` helpers); do not hand the library a persistent
Clojure map or vector as a node.

### `nil`: undefined vs JSON null

Clojure has a single `nil`, used for both the canonical `undefined` and JSON
`null`. The library follows the Group A / Group B rules
([`design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md)):

- **Group A** readers — `getprop`, `getelem`, `haskey`, `isnode`, `isempty` —
  treat a stored `nil` as "no value" (it yields the default / `false`).
- **Group B** processors — `setprop`, `clone`, `merge`, `walk`, `inject`,
  `transform`, `validate`, `select` — preserve `nil` literally.

Where a function must tell "no argument" from an explicit `nil`, pass the
public `NOARG` sentinel (this mirrors the absent/undefined case):

```clojure
(s/typify)            ;=> T_noval     (no argument = undefined)
(s/typify nil)        ;=> T_scalar|T_null
(s/stringify)         ;=> ""          (undefined)
(s/stringify nil)     ;=> "null"      (JSON null)
(s/pathify s/NOARG)   ;=> "<unknown-path>"
```

## The public API

Names are lower-smushed, identical to the canonical export list:

- **Lookups / paths:** `getpath`, `setpath`, `getprop`, `setprop`, `getelem`,
  `delprop`, `haskey`, `keysof`, `items`.
- **Predicates / kinds:** `isnode`, `ismap`, `islist`, `iskey`, `isfunc`,
  `isempty`, `typify`, `typename`.
- **Values:** `clone`, `merge`, `walk`, `size`, `slice`, `pad`, `flatten`,
  `filter`, `getdef`, `strkey`.
- **Strings / formatting:** `stringify`, `jsonify`, `pathify`, `join`,
  `escre`, `escurl`.
- **Regex (RE2-subset uniform API):** `re_compile`, `re_find`, `re_find_all`,
  `re_replace`, `re_test`, `re_escape`.
- **By-example engine:** `inject`, `transform`, `validate`, `select`, plus the
  injector helpers `checkPlacement`, `injectorArgs`, `injectChild`.
- **Condensed structures:** `condense`, `condenseview`, `expand`,
  `iscondensed`.
- **Builders / markers:** `jm`, `jt`, `SKIP`, `DELETE`, and the `T_*` /
  `M_*` constants.

`struct-utility` returns a map of every public function, mirroring the
`StructUtility` container in the other ports.

## Examples

```clojure
(require '[voxgig.struct :as s])

;; merge (later wins; the first node is modified in place)
(s/merge (s/jt (s/jm "a" 1) (s/jm "b" 2)))         ;=> {a 1, b 2}

;; transform: spec mirrors the desired output, backticks pull from data
(s/transform (s/jm "name" "alice")
             (s/jm "user" (s/jm "id" "`name`")))   ;=> {user {id alice}}

;; validate: plain values are typed defaults; `$STRING` etc. are commands
(s/validate (s/jm "a" "x") (s/jm "a" "`$STRING`")) ;=> {a x}

;; validate: `$NOF` counts the specs that admit a value, `$ALL` needs every one
(s/validate (s/jm "a" 1)
            (s/jm "a" (s/jt "`$NOF`" (s/jm "min" 1) "`$STRING`" "`$NUMBER`"))) ;=> {a 1}
(s/validate 2 (s/jt "`$ALL`" "`$NUMBER`" "`$INTEGER`"))                      ;=> 2

;; validate: `$LEN` bounds a length, `$RANGE` bounds a number, `$LIKE` matches a pattern
(s/validate "abc" (s/jt "`$LEN`" (s/jm "min" 1 "max" 64) "`$STRING`"))       ;=> "abc"
(s/validate 42 (s/jt "`$RANGE`" (s/jm "min" 0 "lt" 150) "`$INTEGER`"))       ;=> 42
(s/validate "ABC-12" (s/jt "`$LIKE`" "^[A-Z]{3}-[0-9]+$" "`$STRING`"))       ;=> "ABC-12"

;; validate: `$REST` checks the keys or items a spec does not name
(s/validate (s/jm "name" "Ada" "age" 36)
            (s/jm "name" "`$STRING`" "`$REST`" "`$INTEGER`"))   ;=> {name Ada, age 36}
(s/validate (s/jt "a" 1 2) (s/jt "`$STRING`" (s/jt "`$REST`" "`$INTEGER`")))  ;=> [a 1 2]

;; validate: `$KEYS` checks every key name, `$MATCH` the keys a pattern finds
(s/validate (s/jm "name" "Ada" "last_seen" 3)
            (s/jm "`$KEYS`" (s/jt "`$LIKE`" "^[a-z_]+$")))   ;=> {last_seen 3, name Ada}
(s/validate (s/jm "id" 1 "x-trace" "abc")
            (s/jm "id" "`$INTEGER`" "`$MATCH`" (s/jm "^x-" "`$STRING`")))  ;=> {id 1, x-trace abc}

;; validate: `$CONTAINS` counts the items a spec admits, `$UNIQUE` refuses repeats
(s/validate (s/jt (s/jm "role" "user") (s/jm "role" "admin"))
            (s/jt "`$CONTAINS`" (s/jm "min" 1) (s/jm "role" (s/jt "`$EXACT`" "admin"))))
;=> [{role user} {role admin}]
(s/validate (s/jt "a" "b") (s/jt "`$UNIQUE`"))                         ;=> [a b]

;; validate: `$IF` chooses a spec by a condition
(s/validate (s/jm "kind" "bank" "iban" "X1")
            (s/jt "`$IF`" (s/jm "kind" "card")
                  (s/jm "kind" "`$STRING`" "number" "`$STRING`")
                  (s/jm "kind" "`$STRING`" "iban" "`$STRING`")))         ;=> {kind bank, iban X1}

;; validate: `$DEFS` holds specs for `$REF` to name
(s/validate (s/jm "root" (s/jm "name" "a" "kids" (s/jt)))
            (s/jm "`$DEFS`" (s/jm "node" (s/jm "name" "`$STRING`"
                                               "kids" (s/jt "`$CHILD`" (s/jt "`$REF`" "`$DEFS`.node"))))
                  "root" (s/jt "`$REF`" "`$DEFS`.node")))   ;=> {root {name a, kids []}}

;; select: MongoDB-style query over children
(s/select (s/jt (s/jm "a" 1) (s/jm "a" 2))
          (s/jm "a" (s/jm "`$GT`" 1)))             ;=> ({a 2, $KEY 1})
```

The count `$NOF` takes first is an integer, or a map with `min`, `max` or
both, so `(s/jm "min" 1)` reads "at least one". There is no `$ONE`: write it
as that count. A spec that names a checker `validate` does not define is
rejected before any data is read, so a leftover `$ONE` throws
`Unknown validator $ONE at field a.0.` rather than validating anything.

`$LEN` takes a bound written as for a `$NOF` count. A string's length counts
code points, a list's its elements, and a map's its keys, and any other value
fails. `$RANGE` takes a map of `min` or `gt` with `max` or `lt`, and fails on
anything but a number. `min` and `max` include their bound, while `gt` and
`lt` exclude it. `$LIKE` takes a pattern, matched with `java.util.regex`
anywhere in the value unless anchored, and fails on anything but a string.
Each takes at most one spec, which must also admit the value.

`$REST` takes exactly one spec. As a key in a map spec it checks each key the
spec does not name, and as a list spec's last item it checks each item after
the named ones. Anywhere else, or beside `$CHILD`, it fails before any data
is read.

`$KEYS` takes one spec, which every key name of the data map must satisfy as
a string, so `(s/jm "name" "Ada" "X-Id" 3)` fails the preceding spec with
`Expected key X-Id at field <root> to match [like,^[a-z_]+$].` It neither
opens nor closes the map. `$MATCH` maps a pattern to a spec, and checks the
value of each key the spec does not name against every pattern that finds the
key. A key the spec names is checked by its own spec alone. A map spec with
`$MATCH` is closed, so `(s/jm "id" 1 "note" "hi")` fails with
`Unexpected keys at field <root>: note` unless `$OPEN` or `$REST` opens it.
`$MATCH` beside `$CHILD` fails before any data is read.

`$CONTAINS` takes a count written as for `$NOF` and one spec, and any value
but a list fails. The spec fills no defaults, and in `validate` a literal in
it is a default, so equality is written with `$EXACT`. `$UNIQUE` refuses a
list holding two equal items, by the equality `$EXACT` uses, so
`(s/jt "a" "b" "a")` fails with
`Expected unique items at field <root>, but 0 and 2 are both: a.` With a key,
as in `(s/jt "`$UNIQUE`" "id")`, it compares the values the map items hold
there, and does not compare an item without the key.

`$IF` takes a condition, a spec, and at most one other spec. The condition is
read as a `select` query, so its maps are open and a literal means equals. The
chosen spec validates the value as if written in place of the directive, so
`(s/jm "kind" "card")` fails the preceding spec with
`Expected field number to be string, but found no value.` Without an else, a
value the condition refuses stands as it is. `$DEFS` holds specs for `$REF` to
name, by a path that keeps the backticks, and is never matched against the
data.

## Testing

`make test` runs the shared corpus (`../build/test/test.json`) through the port
on [voxgig/omni](https://github.com/voxgig/omni), the shared test runner — so
the entry loop, the comparison and the `err` and `match` handling are literally
the same code every other port runs. omni is a local checkout the Makefile
finds via `$OMNI_HOME` or beside this repository and adds as an `:omni` alias;
`deps.edn` never names it, and `make build` compiles the library alone.

`test/voxgig/struct_runner.clj` is now only a bridge and a list of subjects.
It converts omni's persistent Clojure data into this port's mutable
`java.util.LinkedHashMap` / `ArrayList` nodes and back — the copy is
unavoidable, so the arguments go back to omni after the call, which is what
`match.args` asserts on in `minor/setpath` and `merge/integrity`.

Every group the corpus defines runs — 2050 entries in 88 groups —
plus the two `check` entries (`DEF.client`, client-scoped options,
`contextify`) and three single entries that are not part of any set. Keep it
green, keep `python3 ../tools/check_parity.py` green, and add no runtime
dependencies.

## Implementation notes

- The injection state is a distinct `deftype Inj` (over a mutable `HashMap`)
  so it is never confused with a data map.
- `SKIP` / `DELETE` are identity markers — compared with `identical?`.
- Numbers follow JS formatting in `stringify` / `jsonify` (an integral
  `Double` prints without a trailing `.0`).
- The `voxgig.struct` namespace `:refer-clojure :exclude`s `merge`, `filter`,
  `flatten` and `replace` to reuse those canonical names.
