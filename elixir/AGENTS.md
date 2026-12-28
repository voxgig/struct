# AGENTS.md — Elixir port of `voxgig/struct`

Read the repo-root [`../AGENTS.md`](../AGENTS.md) first. This file covers only
what is specific to the Elixir port. **TypeScript is canonical; the shared
`build/test/*.aon` corpus is the contract.** This port follows the
single-`nil` model of the Python / Clojure / Dart ports (Elixir has one `nil`),
not the distinct-`undefined`/`null` model of the OCaml / Scala ports.

## How to build / test / lint

```
cd elixir
make test    # elixir test/runner.exs  — the shared corpus, on voxgig/omni
make lint    # elixirc lib/voxgig_struct.ex  (a clean compile = pass)
```

Requires only Elixir / Erlang OTP. **Zero third-party runtime dependencies** —
the library uses only the standard library (ETS for the heap, `Regex`/`:re` for
the regex API).

- **The corpus runner is voxgig/omni**, a local checkout `test/runner.exs`
  finds via `$OMNI_HOME` or beside this repository. It is loaded at test time
  only; `make lint` compiles `lib/` alone (register 4.13).
- **A bare `nil` result reads as ABSENT.** This port has one `nil` for both
  undefined and null, so the corpus decides which a top-level nil is: measured
  entry by entry, reading it as null costs 42 entries and reading it as absent
  costs 9. The 9 are named and guarded in `test/runner.exs`. The way out is the
  one struct/lua took - give the port a real no-value sentinel.
- **A `$NOF` / `$ALL` trial hands an absent value down as `noarg/0`.** The
  nested validate's raw reads (`lookup_`) see it, so `typify` gives T_noval;
  `getprop` reads a stored noarg as absent, as canonical's does a stored
  `undefined`; and `slotval_` reads a slot holding it as not held.
- **Validate's list directives keep a held null.** `inj_setval` deletes a key
  for `nil`, so `$EXACT`, `$NOF` and `$ALL` read whether their slot holds a
  value (`slotval_`) and set a held null directly (`slotset_`); without that, a
  null slot in list data is deleted and the elements after it shift down.
- **`match.args` needs the arguments back.** Nothing on the BEAM is mutable
  from omni's side, so the subject returns `{args, result}` through omni's
  `runsetflags_args`.

## The value model

The canonical algorithm mutates nodes in place and relies on reference-stable
nodes. The BEAM has no mutable, reference-stable native collection, so nodes
live in a small **ETS-backed heap**:

- **maps → `{:vmap, id}`** — contents are an ordered list of `{key, value}`
  pairs (Elixir maps are unordered, so they can't be used directly);
  re-assigning an existing key keeps its position.
- **lists → `{:vlist, id}`** — contents are a plain list of items.
- **inject state → `{:vinj, id}`** — an atom-keyed field map.

The contents live in one lazily-created named public ETS table; a node tuple
holds only the id, so mutating the heap entry is observed through every holder
of the reference. `ismap`/`islist`/`isnode` pattern-match the tag; `isfunc`
tests `is_function`. **Always** build nodes with `jm` / `jt` (or the engines) —
never hand-assemble the tuples.

## `nil` is both `undefined` and JSON `null`

Like Python, Elixir has a single `nil`, so the canonical `undefined` (absent)
and JSON `null` both map to `nil`. The Group A/B rules
([`../design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md)) recover the distinction:

- Group A readers (`getprop`, `getelem`, `haskey`, `isnode`, `isempty`) treat a
  stored `nil` as "no value".
- Group B processors (`setprop`, `clone`, `merge`, `walk`, `inject`,
  `transform`, `validate`, `select`) preserve `nil` literally; `lookup_` is
  the internal raw reader.

A `@noarg` atom sentinel (exposed publicly as `noarg/0`) distinguishes
"no argument supplied" from `nil` for `typify` (→ `T_noval` vs `T_null`),
`stringify` (→ `""` vs `"null"`), and `pathify` (→ `<unknown-path>` vs
`<unknown-path:null>`).

## Naming

Public names are the canonical lower-smushed / snake_cased names (`getpath`,
`ismap`, `re_find_all`, `check_placement`, `injector_args`, `inject_child`), so
the case/underscore-insensitive parity check matches them. Type constants and
mode/marker accessors are 0-arity functions (`t_string/0`, `m_val/0`,
`skip/0`, `delete/0`, `noarg/0`).

## Gotchas

- **`skip` / `delete`** are atoms (`:vox_skip` / `:vox_delete`) compared with
  `==` (`is_skip` / `is_delete`).
- The `Inj` injection state is a `{:vinj, _}` heap cell; an `injdef` passed by
  callers is just a `{:vmap, _}` node (functions can live in a map node), so
  there is no separate options type.
- **Numbers.** JSON integers parse to `integer`, decimals to `float`. `typify`
  treats a whole `float` as an integer (`Number.isInteger` semantics);
  `stringify`/`jsonify` follow JS formatting (an integral `float` prints
  without `.0`). Guard `Float.floor/1` against integer arguments.
- The heap is process-independent (a named public ETS table), so nodes are
  shared across the whole VM; this is intentional and matches the canonical
  shared-reference semantics.
- Rows are freed only by `scope/1`. A row is `{id, contents, owner, stamp}`,
  the owner a scope's ref or nil for good, and `:vox_struct_scope_index`
  lists each scope's rows. Each write gives a new stamp, so that `walk` sees a
  callback's write to the node it walks, whichever process made it. A row
  refers only to rows of its own owner, an enclosing scope, or nil: `alloc`
  and `hset` keep that true by moving what a write adds to the written row's
  owner first. At its end, on a return or
  a raise, a scope passes what its value reaches outward by id and deletes
  the rest; it never copies a row. A helper joins a scope with
  `scope_token/0` and `scope_join/2`. Every allocation and write must go
  through `alloc` and `hset`, and a write passes `hset` what it adds, `[]`
  for a write that only removes. Three leaks are accepted: a process killed
  inside `scope` leaves that scope's rows and the VM-wide count of open
  scopes raised, so unscoped writes then pay the check (about 1,400 ns
  rather than 1,040 ns per `setprop`); a helper that joins with a token
  whose scopes have ended allocates rows never freed; and a helper killed
  while it writes into an older node, or a write that finds its row moved,
  can leave rows under that node's owner that nothing reaches.
  A write moves a row after the rows it refers to, so a helper killed in the
  middle of one leaves no moved row over a row its scope frees, except
  inside a cycle, whose rows move one at a time. A row changes owner only
  while it holds what the move walked, under the owner decided, so a write
  or a move that lands during the walk is walked before the row moves; a
  write that finds its row's owner changed moves what it added again. Three
  cases can still leave a kept row over a freed one, which DOCS.md lists: a
  cycle, a helper killed while it writes into a row another process moves,
  and two processes writing one row from stale reads. The guard on the
  contents costs liveness: a move walks a row again after every write that
  lands first, so a row another process writes without pause holds the
  move up until the writes pause.
- Keep `make test` and `python3 ../tools/check_parity.py` green, and add no
  runtime dependencies. Change canonical (TS + corpus) first, then propagate.
