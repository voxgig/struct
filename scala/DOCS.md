# Scala port — the full guide

This document covers the Scala-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

The library is a single source file (`src/voxgig_struct.scala`) and needs
nothing but the Scala 3 toolchain. Compile it into your project and
`import voxgig.struct.*`.

## Representation of data

| JSON-shape thing        | Scala representation                                  |
|-------------------------|-------------------------------------------------------|
| object / map            | `VMap(LinkedHashMap[String, Value])` (insertion order)|
| array / list            | `VList(ArrayBuffer[Value])`                            |
| string                  | `VStr(String)`                                         |
| number (int or decimal) | `VNum(Double)`                                         |
| boolean                 | `VBool(Boolean)`                                       |
| JSON `null`             | `VNull`                                                |
| undefined / absent      | `Noval`                                                |
| function (commands)     | `VFunc(Injector)`                                      |

Nodes are **mutable and reference-stable** on purpose: `merge`, `walk`,
`inject`, `transform`, `validate` mutate nodes in place and depend on shared
references. Build nodes with `mkMap` / `mkList` (or `jm` / `jt`); the mutable
`LinkedHashMap` preserves insertion order and keeps a key's position when it is
re-assigned.

### `Noval` vs `VNull`

Unlike the single-`nil` ports (Python, Clojure, Lua), Scala keeps the two
canonical concepts apart, exactly like TypeScript, Rust and OCaml:

- `Noval` — the TS `undefined`: a property is absent. **Not** a scalar.
- `VNull` — JSON `null`: a real value.

The Group A / Group B rules ([`design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md))
decide which one a slot collapses to:

- **Group A** readers — `getprop`, `getelem`, `haskey` — treat a stored `VNull`
  as "no value" (they return the default).
- **Group B** processors — `setprop`, `clone`, `merge`, `walk`, `inject`,
  `transform`, `validate`, `select` — preserve `VNull` literally. The internal
  `lookup_` is the raw reader they use when null must survive.

```scala
typify(Noval)            // T_noval
typify(VNull)            // T_scalar | T_null
stringify(Noval)         // ""
stringify(VNull)         // "null"
```

## The public API

Names are the canonical names, lower-smushed or camelCased:

- **Lookups / paths:** `getpath`, `setpath`, `getprop`, `setprop`, `getelem`,
  `delprop`, `haskey`, `keysof`, `items`.
- **Predicates / kinds:** `isnode`, `ismap`, `islist`, `iskey`, `isfunc`,
  `isempty`, `typify`, `typename`.
- **Values:** `clone`, `merge`, `walk`, `size`, `slice`, `pad`, `flatten`,
  `filter`, `getdef`, `strkey`.
- **Condensed form:** `condense`, `expand`, `iscondensed`, `condenseview`.
- **Strings / formatting:** `stringify`, `jsonify`, `pathify`, `join`,
  `escre`, `escurl`.
- **Regex (RE2-subset uniform API):** `re_compile`, `re_find`, `re_find_all`,
  `re_replace`, `re_test`, `re_escape`. Backed by `java.util.regex`.
- **By-example engine:** `inject`, `transform`, `validate`, `select`, and the
  injector helpers `checkPlacement`, `injectorArgs`, `injectChild`.
- **Builders / markers:** `jm`, `jt`, `SKIP`, `DELETE`, the `T_*` type
  constants and `M_KEYPRE` / `M_KEYPOST` / `M_VAL`.

Many functions take Scala default arguments where the canonical has optional
parameters, e.g. `getprop(v, key, alt = Noval)`, `slice(v, start, stop,
mutate)`, `stringify(v, maxlen, pretty)`, `merge(objs, maxdepth)`.

## Examples

```scala
import voxgig.struct.*

// merge: later wins; the first node is modified in place
merge(jt(jm(VStr("a"), VNum(1.0)), jm(VStr("b"), VNum(2.0))))      // {a:1,b:2}

// transform: spec mirrors the output; backticks pull from the data
transform(jm(VStr("name"), VStr("alice")),
          jm(VStr("user"), jm(VStr("id"), VStr("`name`"))))        // {user:{id:alice}}

// validate: plain values are typed defaults; `$STRING` etc. are commands
validate(jm(VStr("a"), VStr("x")), jm(VStr("a"), VStr("`$STRING`"))) // {a:x}

// validate: `$LEN` bounds a length, `$RANGE` bounds a number, `$LIKE` matches a pattern
validate(VStr("abc"), jt(VStr("`$LEN`"),
  jm(VStr("min"), VNum(1.0), VStr("max"), VNum(64.0)), VStr("`$STRING`")))  // abc
validate(VNum(42.0), jt(VStr("`$RANGE`"),
  jm(VStr("min"), VNum(0.0), VStr("lt"), VNum(150.0)), VStr("`$INTEGER`"))) // 42
validate(VStr("ABC-12"), jt(VStr("`$LIKE`"),
  VStr("^[A-Z]{3}-[0-9]+$"), VStr("`$STRING`")))                            // ABC-12

// validate: `$UNIQUE` refuses a repeated item, `$MATCH` types the keys a pattern finds
validate(jt(VStr("a"), VStr("b"), VStr("a")), jt(VStr("`$UNIQUE`")))
  // throws: Expected unique items at field <root>, but 0 and 2 are both: a.
validate(jm(VStr("id"), VNum(1.0), VStr("x-trace"), VStr("abc")),
  jm(VStr("id"), VStr("`$INTEGER`"),
     VStr("`$MATCH`"), jm(VStr("^x-"), VStr("`$STRING`"))))                 // {id:1,x-trace:abc}

// select: MongoDB-style query over children
select(jt(jm(VStr("a"), VNum(1.0)), jm(VStr("a"), VNum(2.0))),
       jm(VStr("a"), jm(VStr("`$GT`"), VNum(1.0))))                // [{$KEY:1,a:2}]
```

`$LEN` takes a bound written as for a `$NOF` count: an integer for an exact
length, or a map with `min`, `max` or both. A string's length counts code
points, a list's its elements, and a map's its keys, and any other value
fails. `$RANGE` takes a map of `min` or `gt` with `max` or `lt`, and fails on
anything but a number. `min` and `max` include their bound, while `gt` and
`lt` exclude it. `$LIKE` takes a pattern, matched with `java.util.regex`
anywhere in the value unless anchored, and fails on anything but a string.
Each takes at most one spec, which must also admit the value.

Six more checkers read a map's keys or a list's items. `` `$KEYS` `` as a key
holds when every key name of the data map is a string its spec admits, so
`` jm(VStr("`$KEYS`"), jt(VStr("`$LIKE`"), VStr("^[a-z_]+$"))) `` refuses
`{name:Ada,X-Id:3}` with
`Expected key X-Id at field <root> to match [like,^[a-z_]+$].` It neither
opens nor closes the map. `` `$MATCH` `` as a key holds a map of patterns to
specs, and checks each key the spec does not name against the spec of every
pattern that finds it. A key the spec names is checked by its own spec alone,
and a map spec with `$MATCH` stays closed to other keys unless `$OPEN` or
`$REST` opens it.

`` jt(VStr("`$CONTAINS`"), n, spec) `` holds when the value is a list and the
number of its items the spec admits is within `n`, a count written as for
`$NOF`. The spec fills no defaults, and a literal in it is a default rather
than a value to equal, so equality is written with `$EXACT`.
`` jt(VStr("`$UNIQUE`")) `` holds when no two items of the list are equal, by
the JSON equality `$EXACT` uses; `` jt(VStr("`$UNIQUE`"), VStr("id")) ``
compares the values the map items hold at `id`, and an item without the key is
not compared.

`` jt(VStr("`$IF`"), cond, then, else) `` validates the value against `then`
when `cond`, whose maps are open and whose literals mean equals, admits it,
and otherwise against `else`, if given. The chosen spec takes the directive's place, so its defaults
apply and its errors carry their own fields. `` `$DEFS` `` as a key holds a map
of specs for `$REF` to name, as `` `$DEFS`.name ``, and is never matched
against the data. Inside `select`, the `$KEY` tag on each child is not one of
its own keys, so `$CHILD`, `$REST`, `$KEYS`, `$MATCH`, `$LEN` and a map closed
with `` `$OPEN`: false `` pass over it. A map inside a child keeps a `$KEY` of
its own as a key.

## Testing

`make test` runs the shared corpus (`../build/test/test.json`) through the port
on [voxgig/omni](https://github.com/voxgig/omni), the shared test runner — so
the entry loop, the comparison and the `err` and `match` handling are literally
the same code every other port runs. omni is a local checkout the Makefile
finds via `$OMNI_HOME` or beside this repository and hands to `scala-cli`
alongside the tests; `make build` compiles `src/` alone.

`test/runner.scala` is now only a bridge and a list of subjects. It converts
omni's immutable `Json` into this port's mutable `ArrayBuffer` /
`LinkedHashMap` nodes and back — so what a subject receives is a real mutable
node, and the arguments go back to omni after the call, which is what
`match.args` asserts on in `minor/setpath` and `merge/integrity`.

Every group the corpus defines runs — 2085 entries in 88 groups —
plus the two `check` entries (`DEF.client`, client-scoped options,
`contextify`) and three single entries that are not part of any set. Keep it
green, keep `python3 ../tools/check_parity.py` green, and add no runtime
dependencies.

## Implementation notes

- The injection state (`Inj`) is a mutable class; callers pass a loose `InjDef`
  via the `InjArg` ADT, so it is never confused with data.
- `SKIP` / `DELETE` are `VSentinel` markers.
- Numbers follow JS formatting in `stringify` / `jsonify` (an integral
  `VNum` prints without a trailing `.0`); `numToString` relies on Java's
  shortest round-tripping `Double.toString` for non-integers.
- The only regex is the JVM standard `java.util.regex`, which covers the RE2
  subset the corpus uses for `$LIKE` and the `re_*` API.
