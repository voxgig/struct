# Lean port — the full guide

This document covers the Lean-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

The library is two source files under `src/` and needs nothing but the
Lean 4 toolchain (pinned by `lean-toolchain`, managed by
[elan](https://github.com/leanprover/elan)). Use it as a lake dependency, or
copy `src/VoxgigStruct.lean` and `src/Vregex.lean` into your project and
`import VoxgigStruct`.

## Representation of data

| JSON-shape thing        | Lean representation                     |
|-------------------------|-----------------------------------------|
| object / map            | `Value.map id` (heap handle, ordered)   |
| array / list            | `Value.list id` (heap handle)           |
| string                  | `Value.str s`                           |
| number (int or decimal) | `Value.num n` (`Float`)                 |
| boolean                 | `Value.bool b`                          |
| JSON `null`             | `Value.null`                            |
| undefined / absent      | `Value.noval`                           |
| function (commands)     | `Value.func fid` (registry handle)      |

Nodes are **mutable and reference-stable** on purpose: `merge`, `walk`,
`inject`, `transform`, `validate` mutate nodes in place and depend on shared
references. Lean's strict positivity rules forbid `IO.Ref` fields inside the
`Value` inductive, so lists and maps are handles (indices) into a mutable
node heap — the same design as the Elixir port's ETS heap — and function
values are handles into a registry. Map entries preserve insertion order.

### The `SIO` monad and `Ctx`

All mutable state (the node heap, the function registries, the injection
arena) lives in a `Ctx`, and the whole API runs in `SIO := ReaderT Ctx IO`:

```lean
def demo : IO Unit := do
  let ctx ← mkCtx
  let go : SIO Unit := do
    let store ← jm [.str "a", ← jm [.str "b", .num 1.0]]
    IO.println (← stringify (← getpath store (.str "a.b")))   -- "1"
  go.run ctx
```

The state is *not* kept in module-`initialize` globals deliberately: values
stored in a persistent global `IO.Ref` are marked as shared by the Lean
runtime, which defeats functional-but-in-place array updates and would make
every heap write O(heap). Runtime-created refs stay unshared and update in
place, so heap writes are O(1).

### Releasing heap slots with `scope`

The context only grows: every node, registered function, and injection a
call makes keeps its slot for the life of the `Ctx`, because a handle to it
may be held anywhere. A long-running program that calls `transform` or
`validate` in a loop therefore grows its arrays without bound. `scope`
releases what a block allocates:

```lean
def demoScope : IO Unit := do
  let ctx ← mkCtx
  let go : SIO Unit := do
    let data ← jm [.str "a", .num 1.0]
    let spec ← jm [.str "b", .str "`a`"]
    let out ← scope (transform data spec)
    IO.println (← jsonify out)
  go.run ctx
```

When the block returns, `scope` truncates the node heap, the two function
registries and the injection arena back to their sizes before it ran. The
result is copied to the slots just past that mark first, and so is any
node, function or injection the block wrote into something older, so every
handle that survives the scope still resolves. Scopes nest, and nothing
changes for code that opens none. Finding the older writes means reading
every slot below the mark once per scope.

A handle that does not leave through the result or an older node is
stale once the scope ends: one kept in an `IO.Ref`, captured by a closure,
or held in a field of a Lean structure. Every slot a scope releases moves
to its next generation, and a handle carries the generation it was made
with, so using a stale handle raises an `IO.userError` that names its kind
(node, function, modify function or injection) and says it was used after
the scope that made it ended. It never reads whatever node now holds that
index. A slot allocated while no scope is open keeps generation 0 and its
handle is its bare index, so code that opens no scope gets the same ids
and pays no check.

Four limits apply:

- If the block throws, nothing is released.
- A handle into another `Ctx` is not detected: the check knows only its
  own context.
- A node that survived a scope sits below every later mark, so it is never
  released, even after it becomes unreachable. A program that keeps
  replacing such a node grows by the nodes it replaced.
- A scope reads every slot below its mark once, when it ends, so its cost
  grows with the heap: 14 ms with 141,767 slots below the mark, and 71 ms
  with 411,767, against 0.15 ms for the same call made without a scope.

### `noval` vs `null`

Unlike the single-`nil` ports (Python, Clojure, Lua), Lean keeps the two
canonical concepts apart, exactly like TypeScript, OCaml and Haskell:

- `Value.noval` — the TS `undefined`: a property is absent. **Not** a scalar.
- `Value.null` — JSON `null`: a real value.

The Group A / Group B rules ([`design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md))
decide which one a slot collapses to:

- **Group A** readers — `getprop`, `getelem`, `haskey` — treat a stored
  `null` as "no value" (they return the default).
- **Group B** processors — `setprop`, `clone`, `merge`, `walk`, `inject`,
  `transform`, `validate`, `select` — preserve `null` literally. The
  internal `lookupRaw` is the raw reader they use when null must survive.

```lean
typify .noval            -- T_NOVAL
typify .null             -- T_SCALAR ||| T_NULL
← stringify .noval       -- ""
← stringify .null        -- "null"
```

## The public API

Names are the canonical names, lower-smushed or camelCased:

- **Lookups / paths:** `getpath`, `setpath`, `getprop`, `setprop`, `getelem`,
  `delprop`, `haskey`, `keysof`, `items`, `pathify`
- **Shape:** `isnode`, `ismap`, `islist`, `iskey`, `isempty`, `isfunc`,
  `typify`, `typename`, `size`
- **Processing:** `clone`, `merge`, `walk`, `inject`, `transform`,
  `validate`, `select`, `filter`, `flatten`, `slice`
- **Strings:** `stringify`, `jsonify`, `escre`, `escurl`, `join`, `joinurl`,
  `pad`, `strkey`, `getdef`
- **Regex:** `reCompile`, `reFind`, `reFindAll`, `reReplace`, `reTest`,
  `reEscape` (backed by the in-tree `Vregex` RE2-subset engine with capture
  tracking, at the Go-stdlib minimum of `design/REGEX_API.md`)
- **Builders:** `jm` (map from alternating key/value list), `jt` (list)
- **Injection internals (canonical):** `checkPlacement`, `injectorArgs`,
  `injectChild`
- **Condensed structures:** `condense`, `condenseview`, `expand`,
  `iscondensed`
- **Context:** `mkCtx`, and `scope`, which releases the slots a block
  allocates

Optional arguments use Lean default parameters, e.g.
`getprop v key (alt := .noval)`, `slice v (start := …) (stop := …)
(mutate := false)`, `walk v (before := some f) (after := …)`.

Injection state (`Injection` in the canonical TS) is the `InjData`
structure, held in an arena and addressed by `InjId`; the public API accepts
an `InjArg` (`.iinj id | .idef injdef | .inone`), where `InjDef` is the
loose `Partial<Injection>` options record.

Errors (failed `transform`/`validate`) are thrown as `IO.userError` with the
canonical joined message; catch with `try … catch`.

A list led by `` .str "`$NOF`" `` counts the specs that admit the value:

```lean
    let cnt ← jm [.str "min", .num 1.0]
    let spec ← jt [.str "`$NOF`", cnt, .str "`$STRING`", .str "`$NUMBER`"]
    IO.println (← stringify (← validate (.num 1.0) spec))   -- "1"
```

The count is a `.num` or a map of `min` and `max`. `` .str "`$ALL`" `` leads
a list the same way, without a count, and holds when every spec admits the
value.

`` .str "`$LEN`" ``, `` .str "`$RANGE`" `` and `` .str "`$LIKE`" `` lead a
list with a bound or a pattern and at most one spec, which must also admit
the value:

```lean
    let rng ← jm [.str "min", .num 0.0, .str "lt", .num 150.0]
    let spec ← jt [.str "`$RANGE`", rng, .str "`$INTEGER`"]
    IO.println (← stringify (← validate (.num 42.0) spec))   -- "42"
```

The `$LEN` bound is written as the `$NOF` count is. A string's length counts
code points (`String.length`), a list's its elements, and a map's its keys.
The `$RANGE` bound is a map of `min` or `gt` and `max` or `lt`: `min` and
`max` include their bound, while `gt` and `lt` exclude it. The `$LIKE`
pattern is found by the in-tree engine in `src/Vregex.lean`, anywhere in a
`.str` unless the pattern is anchored, and any other value fails. That engine
reads every string as a pattern, a malformed one included, so a `$LIKE`
pattern is invalid only when it is not a `.str`. There is no `$ONE`; the
full checker list is in the
[language-neutral reference](../DOCS.md#validate-checkers-inside-backticks-in-a-validate-spec).
A spec that names a checker `validate` does not define is rejected before any
data is read, with `Unknown validator $FOO at field a.`

`` .str "`$KEYS`" `` and `` .str "`$MATCH`" `` are keys of a map spec.
`$KEYS` checks every key name of the data map as a string, and neither opens
nor closes the map. `$MATCH` maps a pattern to a spec, and checks the value
of each key the spec does not name against every pattern that finds the key.
A map spec with `$MATCH` is closed unless `$OPEN` or `$REST` opens it:

```lean
    let pats ← jm [.str "^x-", .str "`$STRING`"]
    let spec ← jm [.str "id", .str "`$INTEGER`", .str "`$MATCH`", pats]
    let msg ← jm [.str "id", .num 1.0, .str "x-trace", .str "abc"]
    IO.println (← stringify (← validate msg spec))   -- "{id:1,x-trace:abc}"
```

A list led by `` .str "`$CONTAINS`" `` takes a count, written as the `$NOF`
count is, and one spec, and holds when the number of list items the spec
admits is within the count. `` .str "`$UNIQUE`" `` refuses a list holding two
equal items, by the equality `$EXACT` uses, or, with a key, two map items
holding equal values at that key:

```lean
    let tags ← jt [.str "a", .str "b", .str "a"]
    try
      let _ ← validate tags (← jt [.str "`$UNIQUE`"])
    catch e =>
      IO.println e   -- Expected unique items at field <root>, but 0 and 2 are both: a.
```

A list led by `` .str "`$IF`" `` holds a condition, a spec, and an optional
second spec. The value is validated against the first spec when the
condition, whose maps are open and whose literals mean equals, admits it,
and otherwise against the
second, if given. A map spec key `` .str "`$DEFS`" `` holds specs for `$REF`
to name, as `` .str "`$DEFS`.node" ``, and is never matched against the data.

## Numbers

`Value.num` is a `Float` (like the OCaml and Rust ports). `typify` splits
integer/decimal with `Number.isInteger` semantics (`2.0` is an integer).
String conversion follows JS `Number::toString`: shortest round-trip decimal
digits computed with exact `Nat` arithmetic (see `numToString`), so `1.1`
prints as `"1.1"`, not `"1.100000"`.

## Testing

```
make test    # run the shared corpus on voxgig/omni (108 groups)
make build   # type-check the library alone (no omni)
make lint    # clean, warnings-free compile = pass
```

`make test` runs the shared corpus (`../build/test/test.json`) through the
port on [voxgig/omni](https://github.com/voxgig/omni), the shared test runner
— so the entry loop, the comparison and the `err` and `match` handling are
literally the same code every other port runs. **2085** entries over 88
groups. omni is a local checkout the Makefile finds via `$OMNI_HOME` or
beside this repository and copies into `.omni-build/`; `lakefile.toml`
declares it as a lean_lib only the runner imports, so `make build` compiles
the library alone.

`test/Runner.lean` is now only a bridge and a list of subjects. It converts
omni's `Val` into this port's heap-backed `Value` and back — so what a
subject receives is a real mutable node, and the arguments go back to omni
after the call, which is what `match.args` asserts on in `minor/setpath` and
`merge/integrity`.

One thing to know: omni's Lean port uses `Lean.Data.Json`, which stores
objects in a **sorted** tree. Every map in the corpus is written key-sorted,
so a sorted read and an insertion-ordered one agree today — but an entry
authored out of key order would be silently reordered on the way in. The
port's own reader used to preserve insertion order for exactly that reason.
