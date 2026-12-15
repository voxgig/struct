# boru port — the full guide

This document covers the boru-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`../DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

The whole library is one module file
([`src/struct.boru`](./src/struct.boru)) with no third-party dependencies —
it imports only modules bundled with the `boru` CLI. Import it and use the
`Struct` namespace:

```boru
import "./src/struct.boru" end
```

## Representation of data

| JSON-shape thing        | boru representation                          |
|-------------------------|---------------------------------------------|
| object / map            | `flex {}` (FlexMap — mutable node)           |
| array / list            | `flex []` (FlexList — mutable node)          |
| string                  | `String`                                     |
| integer                 | `Integer`                                    |
| decimal                 | `Float`                                      |
| boolean                 | `Boolean`                                    |
| JSON `null` / undefined | `none`                                       |
| function (commands)     | a Function in a carrier (see below)          |

Nodes are **mutable and reference-stable** on purpose: `merge`, `walk`,
`inject`, `transform` and `validate` mutate nodes in place and depend on
shared references. Plain (immutable) `{}` / `[]` literals are fine as
*inputs* — `clone` produces flex nodes, and every internal node-creating
path does too.

## Calling the API

Every canonical function is a key of the `Struct` export map. boru calls
are forward-form: `Struct.getpath store path injdef`.

### Optional arguments: `NOARG`

boru has no optional parameters. Every canonical optional argument is an
explicit trailing argument; pass `Struct.NOARG` for "not given":

```boru
Struct.getpath store "a.b" Struct.NOARG        ;# getpath(store, 'a.b')
Struct.stringify v Struct.NOARG Struct.NOARG   ;# stringify(v)
Struct.slice lst 1 Struct.NOARG Struct.NOARG   ;# slice(lst, 1)
```

`none` is NOT the same as `NOARG`: `none` is a real value (JSON null /
undefined), `NOARG` means the parameter was omitted (it matters for
e.g. `pathify`, whose fallback text differs).

### Function values: carriers

A bare Function-valued name auto-dispatches when stepped, so function
values ride in carriers:

- pure callbacks (walk apply, filter predicates): a one-element list
  `[myfn/v]`;
- `isfunc`-tested values (store commands, `handler`, `modify`,
  `$FORMAT` formatters): an fn box `` {"`$FN`": myfn/v} ``.

```boru
def upcase fn [[k:Any v:Any p:Any pth:Any] [Any] [
  if (v is String) [StringUtil.upper v] [v]
]]
Struct.walk data Struct.NOARG [upcase/v] Struct.NOARG
```

Command/callback signatures match the canonical ones: transform commands
and handlers take `(inj val ref store)`; the `modify` hook takes
`(val key parent inj store)`; walk callbacks take `(key val parent path)`.

### `jm` / `jt`

boru has no variadics; both take a single list:

```boru
Struct.jm ["a" 1 "b" 2]      ;# {a:1, b:2}
Struct.jt [1 "x" true]       ;# [1, "x", true]
```

## The single-null model

boru's `none` plays both `undefined` and JSON `null`, exactly like the
Python / Dart / Lua / Elixir ports. The Group A/B rules
([`../design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md)) recover the
distinction: readers (`getprop`, `haskey`, `isempty`, …) unify a stored
null with an absent slot; writers and builders (`jm`, `jt`, `setprop`)
preserve stored slots literally — `setprop parent key none` stores a
null (which every Group A reader then treats as "no value"). Remove keys
with `delprop`, or with the `Struct.DELETE` marker inside
`setpath`/`transform` specs.

## Transform / validate / select

All by-example machinery works as canonical:

```boru
Struct.transform (flex {a: 1}) (flex {x: "`a`"}) Struct.NOARG
;# {x: 1}

Struct.validate (flex {a: "A"}) (flex {a: "`$STRING`"}) Struct.NOARG
;# {a: "A"} — or raises with the collected messages

def errs (flex [])
def idf (flex {})
(idf set "errs" errs) drop
(Struct.validate data shape idf) drop      ;# collect instead of raise
```

Errors raise boru errors whose `message` is the ` | `-joined canonical
message list, so `do [...] error [var [[e] (e get "message")]]` recovers
the canonical text.

`$NOF` counts the specs that admit a value, and `$ALL` needs every one:

```boru
Struct.validate (flex {a: 1}) (flex {a: ["`$NOF`" {min: 1} "`$STRING`" "`$NUMBER`"]}) Struct.NOARG
;# {a: 1}

Struct.validate 2 (flex ["`$ALL`" "`$NUMBER`" "`$INTEGER`"]) Struct.NOARG
;# 2
```

The count `$NOF` takes first is an integer, or a map with `min`, `max` or
both, so `{min: 1}` reads "at least one". There is no `$ONE`: write it as
that count. A spec that names a checker `validate` does not define is
rejected before any data is read, so a leftover `$ONE` raises
`Unknown validator $ONE at field a.0.` rather than validating anything.

`$LEN` bounds a length, `$RANGE` a number, and `$LIKE` matches a string.
Each takes a bound or a pattern, then at most one spec, which must also
admit the value:

```boru
Struct.validate "abc" (flex ["`$LEN`" {max: 3} "`$STRING`"]) Struct.NOARG
;# "abc"

Struct.validate 42 (flex ["`$RANGE`" {min: 0 lt: 150} "`$INTEGER`"]) Struct.NOARG
;# 42

Struct.validate "ABC-12" (flex ["`$LIKE`" "^[A-Z]{3}-[0-9]+$" "`$STRING`"]) Struct.NOARG
;# "ABC-12"
```

The bound `$LEN` takes is written as the `$NOF` count is. A string's length
counts code points, a list's its elements, and a map's its keys. The bound
`$RANGE` takes is a map of `min` or `gt` and `max` or `lt`: `min` and `max`
include their bound, while `gt` and `lt` exclude it. The pattern `$LIKE`
takes is matched by `mini re`, the RE2 matcher in `boru:minilang`, anywhere
in the string unless the pattern is anchored, and any other value fails.

`$REST` takes exactly one spec. As a key in a map spec it checks each key the
spec does not name, and as a list spec's last item it checks each item after
the named ones:

```boru
Struct.validate (flex {name: "Ada" age: 36}) (flex {name: "`$STRING`" "`$REST`": "`$INTEGER`"}) Struct.NOARG
;# {name: "Ada", age: 36}

Struct.validate (flex ["a" 1 2]) (flex ["`$STRING`" ["`$REST`" "`$INTEGER`"]]) Struct.NOARG
;# ["a", 1, 2]
```

Anywhere else, or beside `$CHILD`, it fails before any data is read.

`$KEYS` checks every key name of the data map, as a string, against one
spec. `$MATCH` maps a pattern to a spec, and checks the value of each key the
spec does not name against every pattern that finds the key:

```boru
Struct.validate (flex {name: "Ada" last_seen: 3}) (flex {"`$KEYS`": ["`$LIKE`" "^[a-z_]+$"]}) Struct.NOARG
;# {last_seen: 3, name: "Ada"}

Struct.validate (flex {id: 1 "x-trace": "abc"}) (flex {id: "`$INTEGER`" "`$MATCH`": {"^x-": "`$STRING`"}}) Struct.NOARG
;# {id: 1, x-trace: "abc"}
```

The first spec refuses `{name: "Ada" "X-Id": 3}` with
`Expected key X-Id at field <root> to match [like,^[a-z_]+$].` `$KEYS`
neither opens nor closes the map: alone it is open, as `{}` is, and beside
named keys the map stays closed unless `$OPEN` or `$REST` opens it. A key
several `$MATCH` patterns find must satisfy all of them, and a key the spec
names is checked by its own spec alone. A map spec with `$MATCH` is closed,
so `{id: 1 note: "hi"}` fails with `Unexpected keys at field <root>: note`.
Beside `$OPEN` any other key passes, and beside `$REST` the rest spec checks
only the keys neither named nor found. `$MATCH` beside `$CHILD` fails before
any data is read.

`$CONTAINS` counts the list items a spec admits, with the count written as
for `$NOF`, and `$UNIQUE` refuses a list holding two equal items:

```boru
Struct.validate (flex [{role: "user"} {role: "admin" name: "a"}]) (flex ["`$CONTAINS`" {min: 1} {role: ["`$EXACT`" "admin"] "`$OPEN`": true}]) Struct.NOARG
;# [{role: "user"}, {name: "a", role: "admin"}]

Struct.validate (flex ["a" "b"]) (flex ["`$UNIQUE`"]) Struct.NOARG
;# ["a", "b"]
```

`$CONTAINS` refuses `[{role: "user"}]`, and any value but a list fails. Its
spec fills no defaults in the items. It is an ordinary validate spec, where a
literal is a default rather than a value to equal, so equality is written
with `$EXACT`. `$UNIQUE` compares by the JSON equality `$EXACT` uses: `1`
equals `1.0`, and two maps are equal with their keys in any order. So
`["a" "b" "a"]` fails with
`Expected unique items at field <root>, but 0 and 2 are both: a.` With a key,
`` ["`$UNIQUE`" "id"] `` compares the values the map items hold at `id`. An item
without the key is not compared, and an item that is not a map is an error
at its own field.

`$IF` chooses a spec by a condition, and `$DEFS` holds specs for `$REF` to
name:

```boru
Struct.validate (flex {kind: "card" number: "4111"}) (flex ["`$IF`" {kind: "card"} {kind: "`$STRING`" number: "`$STRING`"} {kind: "`$STRING`" iban: "`$STRING`"}]) Struct.NOARG
;# {kind: "card", number: "4111"}

Struct.validate (flex {root: {name: "a" kids: [{name: "b" kids: []}]}}) (flex {"`$DEFS`": {node: {name: "`$STRING`" kids: ["`$CHILD`" ["`$REF`" "`$DEFS`.node"]]}} root: ["`$REF`" "`$DEFS`.node"]}) Struct.NOARG
;# {root: {kids: [{kids: [], name: "b"}], name: "a"}}
```

`` ["`$IF`" cond then else] `` validates the value against `then` when the
condition admits it, and against `else` when it does not. The condition is
read as a `select` query: its maps are open and a literal means equals. The
chosen spec validates the value as if written in place of the directive, so
its defaults apply and its errors carry their own fields: `{kind: "card"}`
fails with `Expected field number to be string, but found no value.` Without
an else, a value the condition refuses stands as it is. A condition that
tests whether a field is present needs a checker that refuses absence, such
as `$STRING`, since `$ANY` admits an absent value.

`$DEFS` is never matched against the data. A reference names a definition by
its path, backticks included: `` "`$DEFS`.node" ``. A definition may refer to
itself, as `node` does, and one that names an unknown checker fails before
any data is read, even when nothing refers to it.

`select` takes `(children query)` and returns the matching children,
each annotated with its `$KEY`:

```boru
Struct.select (flex [{x: 1} {x: 2}]) (flex {x: {"`$GT`": 1}})
;# [{x: 2, $KEY: 1}]
```

## Testing

`make test` runs the shared corpus (1300+ invocations) on
[voxgig/omni](https://github.com/voxgig/omni), the runner every port of
this library shares — the same `__NULL__` fixups, error matching, `match`
walking and set drivers, from one source rather than a per-port copy.
[`test/omni.boru`](./test/omni.boru) is the bridge: it builds struct's
subjects and names the corpus groups. The run must end
`PASS <n>  FAIL 0`.

omni is a test-only local checkout, found via `$OMNI_HOME` or a sibling
directory; `make test` links it as `.omni-runner`. `make test-some
GROUP=minor` runs one section out of a corpus that takes minutes.

`make lint` additionally runs the boru static checker over the library
(the module checks clean — 0 errors) and a load smoke.

The engine-level idioms the source relies on are bind-then-return,
module-level loops, `and` without short-circuiting, and the carrier
rules in [`Function values: carriers`](#function-values-carriers).
