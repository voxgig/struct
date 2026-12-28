# Elixir port — the full guide

This document covers the Elixir-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`../DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

The whole library is one file (`lib/voxgig_struct.ex`) with no third-party
dependencies. Drop it into your project (or depend on the published Hex
package) and `alias Voxgig.Struct, as: S`.

## Representation of data

| JSON-shape thing        | Elixir representation                       |
|-------------------------|---------------------------------------------|
| object / map            | `{:vmap, id}` heap node (insertion order)   |
| array / list            | `{:vlist, id}` heap node                     |
| string                  | `binary` (`String`)                          |
| integer                 | `integer`                                    |
| decimal                 | `float`                                      |
| boolean                 | `boolean`                                     |
| JSON `null` / undefined | `nil`                                        |
| function (commands)     | a 4-arity (or 0-arity) anonymous function    |

Nodes are **mutable and reference-stable** on purpose: `merge`, `walk`,
`inject`, `transform`, `validate` mutate nodes in place and depend on shared
references. The BEAM has no mutable native collection, so the port keeps node
contents in a small **ETS-backed heap** (ETS is OTP stdlib, like the JVM heap
the Clojure port uses or Rust's `Rc<RefCell>`). A node is a tagged reference;
the contents in the heap table are replaced on mutation while the reference
stays stable, so every holder observes the update.

Build nodes with the public `jm` (object) and `jt` (array) constructors, or by
running the `transform` / `inject` engines — never assemble the `{:vmap, _}` /
`{:vlist, _}` tuples by hand.

### Reading a long list

Each read of a node copies all that the node holds out of the heap. A loop that
calls `getelem` for each index therefore takes time that grows with the square
of the list's length. `elements/1` gives the elements of a list as an Elixir
list, in one read:

```elixir
Enum.map(Voxgig.Struct.elements(list), fn record -> Voxgig.Struct.getprop(record, "id") end)
```

Anything but a list gives `[]`. `items`, `filter`, `flatten` and `walk` read
each node once as well, and `walk` writes a child back only where a callback
returned another value for it.

### Freeing heap rows with `scope`

The heap frees no row on its own, because a handle to a node may be held
anywhere, so every node a call creates stays in the table for the life of
the VM. A long-running process that calls `transform` or `validate` in a
loop therefore grows the heap without bound. `scope/1` frees what a block
allocates:

```elixir
out = Voxgig.Struct.scope(fn -> Voxgig.Struct.transform(data, spec) end)
```

A scope owns the rows allocated while it is the innermost one, and every row
records its owner, so any process can read it. When the function returns,
the scope deletes the rows its result does not reach and passes the rest,
under the same handles, to the scope around it; with none around it they
stay for the life of the VM. The walk from the result follows nodes, lists,
tuples, maps, structs, and the values a function captured. A row refers only
to rows of its own scope, of a scope around it, or kept for good: a write
that would break that, from any process, first moves what it reaches to the
written row's owner, or keeps it for good where the two owners are unrelated.
So a node stored into an older node survives the scope under its own handle.
Two processes may write to, or keep, the same rows at once: a row changes
owner only while it holds what the move walked, under the owner decided, and
a write moves what it added again if its row's owner changed while it wrote.
Scopes nest. A program that opens no scope pays nothing for them, and while
any scope is open a process outside every scope still pays the check on
each write.

If the function raises, throws, or exits, the scope frees exactly as it does
on a return, walking the reason and the stack trace in place of the result:
a node the exception holds survives, and the rest is freed.

Two calls let a helper process share a scope, and one keeps a handle:

- `scope_token()` names the scopes open in this process.
- `scope_join(token, fun)` runs `fun` in another process as part of those
  scopes: what it allocates belongs to the innermost one, which frees it
  even if the helper is killed half way, but for the cases the limits below
  list.
- `keep(value)` keeps every row `value` reaches for the life of the VM.

```elixir
S.scope(fn ->
  token = S.scope_token()
  Task.await(Task.async(fn -> S.scope_join(token, fn -> S.transform(data, spec) end) end))
end)
```

Nine limits remain:

- A joined helper must have finished, or been killed, before the scope it
  joined ends; one still running after that reads freed rows.
- A scope keeps only what reaches it through the heap or its result, so a
  node put anywhere else, in the process dictionary, an Agent, another
  table, or a message that outlives the scope, needs `keep/1` before the
  scope ends.
- A process killed while inside `scope` leaves that scope's rows in place,
  and the count of open scopes stays raised, so from then on every process
  outside a scope pays the ownership check on each write: a `setprop`
  measured on OTP 25 took about 1,400 nanoseconds rather than 1,040. Nothing
  is freed early.
- A helper that joins with a token whose scopes have ended allocates rows
  that are never freed.
- A helper killed while it writes a value into an older node leaves the
  rows it had already moved under that node's owner, and a write that finds
  its row moved moves what it added even when another write has since
  removed it. Nothing reaches those rows: they are freed with that owner's
  scope, or never when the node is kept for good.
- Rows that form a cycle move one at a time, so part of a cycle can be
  freed under a kept row: when a helper is killed while it writes the cycle
  into an older node, and when another process keeps the cycle as its scope
  ends.
- A helper killed while it writes into a row that another process moves
  out of the scope at the same moment, by keeping it or by storing it into
  an older node, can leave that row over rows its scope frees: the write
  lands before what it added has moved to the row's new owner.
- Two processes that write one row from what each read before the other
  wrote lose one write, as any update made without a lock does, and a node
  the surviving write carries over from its stale read keeps its old owner:
  if another process moved the row out of that owner's scope in between,
  that scope frees the node.
- A move walks a row again whenever another process writes the row before
  the move completes, so keeping or storing a row that another process
  writes without pause waits until the writes pause: on OTP 25, keeping a
  list of 10,000 nodes took from 0.8 to 13 seconds while another process
  rewrote one of its elements in a loop.

### `nil`: undefined vs JSON null

Elixir has a single `nil`, used for both the canonical `undefined` and JSON
`null`. The library follows the Group A / Group B rules
([`../design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md)):

- **Group A** readers — `getprop`, `getelem`, `haskey`, `isnode`, `isempty` —
  treat a stored `nil` as "no value".
- **Group B** processors — `setprop`, `clone`, `merge`, `walk`, `inject`,
  `transform`, `validate`, `select` — preserve `nil` literally.

Where a function must tell "no argument" from an explicit `nil`, pass the
public `noarg/0` sentinel:

```elixir
S.typify()              # T_noval     (no argument = undefined)
S.typify(nil)           # T_scalar | T_null
S.stringify()           # ""          (undefined)
S.stringify(nil)        # "null"      (JSON null)
S.pathify(S.noarg())    # "<unknown-path>"
```

## The public API

Names are lower-smushed / snake_cased, identical (case/underscore-insensitively)
to the canonical export list:

- **Lookups / paths:** `getpath`, `setpath`, `getprop`, `setprop`, `getelem`,
  `delprop`, `haskey`, `keysof`, `items`.
- **Predicates / kinds:** `isnode`, `ismap`, `islist`, `iskey`, `isfunc`,
  `isempty`, `typify`, `typename`.
- **Values:** `clone`, `merge`, `walk`, `size`, `slice`, `pad`, `flatten`,
  `filter`, `getdef`, `strkey`.
- **Strings / formatting:** `stringify`, `jsonify`, `pathify`, `join`,
  `escre`, `escurl`.
- **Regex (RE2-subset uniform API):** `re_compile`, `re_find`, `re_find_all`,
  `re_replace`, `re_test`, `re_escape`. Backed by the core `Regex`/`:re`.
- **By-example engine:** `inject`, `transform`, `validate`, `select`, and the
  injector helpers `check_placement`, `injector_args`, `inject_child`.
- **Condensed structures:** `condense`, `condenseview`, `expand`,
  `iscondensed`.
- **Heap:** `scope`, which frees the heap rows a block allocates, with
  `scope_token` and `scope_join` for a helper process, and `keep` for a
  handle held outside the heap.
- **Builders / markers:** `jm`, `jt`, `skip/0`, `delete/0`, `noarg/0`, the
  `t_*` type constants and `m_keypre` / `m_keypost` / `m_val`.

`walk` takes a keyword list of options (`before:` / `after:` / `maxdepth:`);
most other optional arguments are positional, e.g. `getprop(val, key, alt \\ nil)`,
`slice(val, start \\ nil, stop \\ nil, mutate \\ false)`,
`stringify(val \\ noarg, maxlen \\ nil, pretty \\ nil)`,
`merge(objs, maxdepth \\ nil)`. Walk callbacks are `fn key, val, parent, path -> val end`.

## Examples

```elixir
alias Voxgig.Struct, as: S

# merge (later wins; the first node is modified in place)
S.merge(S.jt([S.jm(["a", 1]), S.jm(["b", 2])]))           # {a:1, b:2}

# transform: spec mirrors the desired output, backticks pull from data
S.transform(S.jm(["name", "alice"]), S.jm(["user", S.jm(["id", "`name`"])]))

# validate: plain values are typed defaults; `$STRING` etc. are commands
S.validate(S.jm(["a", "x"]), S.jm(["a", "`$STRING`"]))    # {a:x}

# validate: `$NOF` counts the specs that admit a value, `$ALL` needs every one
S.validate(S.jm(["a", 1]), S.jm(["a", S.jt(["`$NOF`", S.jm(["min", 1]), "`$STRING`", "`$NUMBER`"])]))  # {a:1}
S.validate(2, S.jt(["`$ALL`", "`$NUMBER`", "`$INTEGER`"]))  # 2

# validate: `$LEN` bounds a length, `$RANGE` bounds a number
S.validate("abc", S.jt(["`$LEN`", S.jm(["min", 1, "max", 64]), "`$STRING`"]))  # "abc"
S.validate(42, S.jt(["`$RANGE`", S.jm(["min", 0, "lt", 150]), "`$INTEGER`"]))  # 42

# validate: `$LIKE` finds a pattern in a string, with the core `Regex`
S.validate("a-1", S.jt(["`$LIKE`", "^[a-z]+-[0-9]+$"]))  # "a-1"

# validate: `$REST` checks the keys or items a spec does not name
S.validate(S.jm(["name", "Ada", "age", 36]), S.jm(["name", "`$STRING`", "`$REST`", "`$INTEGER`"]))  # {age:36,name:Ada}
S.validate(S.jt(["a", 1, 2]), S.jt(["`$STRING`", S.jt(["`$REST`", "`$INTEGER`"])]))  # [a,1,2]

# validate: `$KEYS` checks every key name, `$MATCH` the keys a pattern finds
S.validate(S.jm(["a", 1, "b_c", 2]), S.jm(["`$KEYS`", S.jt(["`$LIKE`", "^[a-z_]+$"])]))  # {a:1,b_c:2}
S.validate(S.jm(["id", 1, "x-a", "s"]), S.jm(["id", "`$INTEGER`", "`$MATCH`", S.jm(["^x-", "`$STRING`"])]))  # {id:1,x-a:s}

# validate: `$CONTAINS` counts the items a spec admits, `$UNIQUE` refuses equal items
S.validate(S.jt([1, "a", 2]), S.jt(["`$CONTAINS`", S.jm(["min", 1]), "`$STRING`"]))  # [1,a,2]
S.validate(S.jt([S.jm(["id", 1]), S.jm(["id", 2])]), S.jt(["`$UNIQUE`", "id"]))  # [{id:1},{id:2}]

# validate: `$IF` chooses a spec by a condition, `$DEFS` holds specs for `$REF`
S.validate(S.jm(["kind", "card", "number", "4"]), S.jt(["`$IF`", S.jm(["kind", "card"]),
  S.jm(["kind", "`$STRING`", "number", "`$STRING`"]), S.jm(["kind", "`$STRING`", "iban", "`$STRING`"])]))  # {kind:card,number:4}
S.validate(S.jm(["a", 1]), S.jm(["`$DEFS`", S.jm(["num", "`$NUMBER`"]), "a", S.jt(["`$REF`", "`$DEFS`.num"])]))  # {a:1}

# select: MongoDB-style query over children
S.select(S.jt([S.jm(["a", 1]), S.jm(["a", 2])]), S.jm(["a", S.jm(["`$GT`", 1])]))
```

The count `$NOF` takes first is an integer, or a map with `min`, `max` or
both, so `S.jm(["min", 1])` reads "at least one". There is no `$ONE`: write
it as that count. A spec that names a checker `validate` does not define is
rejected before any data is read, so a leftover `$ONE` raises
`Unknown validator $ONE at field a.0.` rather than validating anything.

`$LEN` takes a bound written as for a `$NOF` count. A string's length counts
code points, a list's its elements, and a map's its keys, and any other value
fails. `$RANGE` takes a map of `min` or `gt` with `max` or `lt`, and fails on
anything but a number. `min` and `max` include their bound, while `gt` and
`lt` exclude it. `$LIKE` takes a pattern, which the core `Regex` compiles with
no options, and fails on anything but a string the pattern finds. Each takes
at most one spec, which must also admit the value.

`$REST` takes exactly one spec. As a key in a map spec it checks each key the
spec does not name, and as a list spec's last item it checks each item after
the named ones. Anywhere else, or beside `$CHILD`, it fails before any data
is read.

`` "`$KEYS`" `` in a map spec checks every key name of the data map as a
string, so `S.jm(["B", 1])` fails that first spec with
`Expected key B at field <root> to match [like,^[a-z_]+$].` It neither opens
nor closes the map. `` "`$MATCH`" `` maps a pattern to a spec, and checks the
value of each key the spec does not name against every pattern that finds the
key; the core `Regex` compiles each pattern, as for `$LIKE`. A key the spec
names is checked by its own spec alone, and a map spec with `$MATCH` stays
closed to other keys unless `$OPEN` or `$REST` opens it. `$MATCH` beside
`$CHILD` fails before any data is read.

`$CONTAINS` takes a count written as for `$NOF` and one spec, and fails on
anything but a list whose number of items the spec admits is within the
count. The spec fills no defaults in the items, and a literal in it is a
default rather than a value to equal, so equality is written with `$EXACT`.
`$UNIQUE` refuses a list holding two equal items, by the equality `$EXACT`
uses, so `S.jt(["a", "b", "a"])` fails with
`Expected unique items at field <root>, but 0 and 2 are both: a.` With a key it
compares the values the map items hold there: an item without the key is not
compared, a null it holds is, and an item that is not a map is an error at its
own field.

`$IF` validates the value against its second spec when the condition admits
it, and otherwise against the third, if given. The condition's maps are open
and a literal in it means equals. The chosen spec
validates the value as if written in place of the directive, so its defaults
apply and its errors carry their own fields; without a third spec, a value the
condition refuses stands as it is. `` "`$DEFS`" `` in a map spec holds specs
for `$REF` to name, as `` "`$DEFS`.num" ``, and is never matched against the
data.

## Testing

`make test` runs the shared corpus (`../build/test/test.json`) through the port
on [voxgig/omni](https://github.com/voxgig/omni), the shared test runner — so
the entry loop, the comparison and the `err` and `match` handling are literally
the same code every other port runs. omni is consumed as a local checkout
`test/runner.exs` finds via `$OMNI_HOME` or beside this repository, and is
loaded only there: `make lint` compiles `lib/` alone (register 4.13).

Every group the corpus defines runs — 2085 entries in 88 groups —
plus the two `check` entries (`DEF.client`, client-scoped options,
`contextify`) and three single entries that are not part of any set.

Nine entries are dropped, each named with its reason, and guarded so the corpus
cannot move under it: this port has one `nil` for both undefined and null, so a
bare nil coming back from a subject has to be read one way. Measured entry by
entry, reading it as null costs 42 and reading it as absent costs those 9. Keep
it green, keep `python3 ../tools/check_parity.py` green, and add no runtime
dependencies.

## Implementation notes

- The injection state (`Inj`) is a heap cell (`{:vinj, id}`) with atom-keyed
  fields; a caller-supplied `injdef` is just a `{:vmap, _}` node (functions can
  live in a map node).
- `skip/0` / `delete/0` are atom sentinels compared with `==` (`is_skip` /
  `is_delete`).
- Numbers follow JS formatting in `stringify` / `jsonify` (an integral `float`
  prints without a trailing `.0`; `:erlang.float_to_binary(n, [:short])` gives
  the shortest round-tripping form otherwise).
- The only regex engine is the core `Regex` (`:re`), which covers the RE2
  subset the corpus uses for `$LIKE` and the `re_*` API.
- The heap is a single named public ETS table created lazily; node ids come
  from `:erlang.unique_integer([:positive, :monotonic])`.
