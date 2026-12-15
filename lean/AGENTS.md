# AGENTS.md — Lean port of `voxgig/struct`

Read the repo-root [`AGENTS.md`](../AGENTS.md) first. This file covers only
what is specific to the Lean port. **TypeScript is canonical; the shared
`build/test/*.aon` corpus is the contract.** This port mirrors the
canonical TypeScript logic directly (via the OCaml port's structure),
because Lean — like TypeScript, OCaml and Haskell — keeps `undefined` and
JSON `null` as distinct values.

## How to build / test / lint

```
cd lean
make test    # the shared corpus, on voxgig/omni (expect 0 failed)
make build   # lake build VoxgigStruct - the LIBRARY alone (no omni)
make lint    # type-checks library + runner (a warnings-free compile = pass)
```

Requires only the Lean 4 toolchain via elan (`lean-toolchain` pins the
version; `lake` auto-fetches it). **Zero third-party dependencies** — no
lake `require` lines, ever. Regex is the in-tree `src/Vregex.lean` engine
(captures tracked; the corpus `regex` group holds it to the Go-stdlib floor
of `design/REGEX_API.md`).

- **The corpus runner is voxgig/omni, taken from its release tag** — fetched
  by `make omni-fetch` from `lean/v0.1.0`, checked against the sha this repo
  pins (a moved tag is an error, not a silent swap), and COPIED into
  `.omni-build/`. `$OMNI_LOCAL` overrides it, for working against an omni
  that is not released yet — **not** `$OMNI_HOME`, which every other port here
  reads and CI exports repo-wide: honouring that would mean the only automated
  Lean runs silently took the checkout while this Makefile advertised a pinned
  tag. An override has to be asked for.

  **Copied and not `[[require]]`d, deliberately.** Lake has no test-scoped
  dependency: a `[[require]]` is resolved by everyone who requires THIS
  package, so declaring omni that way would put the test runner in every
  consumer's dependency graph — register 4.13. Fetching the tag in the
  Makefile keeps the pin and the isolation at once, which a `[[require]]`
  cannot. It was copied, before the tag, from a checkout into `.omni-build/`
  (lake writes its olean beside the source, and the checkout is not ours to
  litter). `lakefile.toml` declares it as a lean_lib outside `defaultTargets`
  that only the runner imports, so `make build` compiles the library alone
  (register 4.13).
- **`test/Runner.lean` is a bridge plus a list of subjects.** `tostruct` /
  `toomni` convert between omni's `Val` and this port's `Value`; everything
  else — the entry loop, `fixjson`, deep equality, `err` and `match` handling
  — is omni's.
- **omni's runner is pure; this port is `IO`.** The subject callback is the
  one place the two meet, and it runs the action with `unsafeIO` behind an
  `@[implemented_by]` shim (`runsio`). Test code only — nothing in `src/`
  uses it.
- **`match.args` needs the arguments back.** Lean is pure, so nothing this
  port does to a node is visible through omni's argument list.
  `runsetflagsargs` takes a subject returning `(args, result)`.
- **`getprop` omits `alt` only when the KEY is missing** (`undefined ===
  vin.alt`), not when it is null; `getelem`'s rule is the looser
  `null == vin.alt`. `minor/getprop#51` separates them, and it had never
  passed here.

## The value model

`Value` is one small inductive; nodes and functions are *handles*:

```
noval | null | bool | num (Float) | str | list (heap id) | map (heap id)
      | func (registry id) | sentinel (tag)
```

- **`noval` is the TS `undefined`** (property absent); **`null` is JSON
  null.** They are distinct — this is the canonical TS model. `isNullish`
  covers both; `isNoval` is `undefined` only. Group A readers (`getprop`,
  `getelem`, `haskey`) return the default on either; Group B processors use
  the raw `lookupRaw` to preserve `null`. **Getting `getprop` (Group A) vs
  `lookupRaw` (raw) right is the single most common source of port bugs.**
- **Nodes are mutable and reference-stable** through the heap: Lean's strict
  positivity rules forbid `IO.Ref` fields inside `Value`, so lists/maps are
  indices into `Ctx.valueHeap` (the Elixir port uses the same heap design
  with ETS). Never replace this with an immutable structure — the algorithms
  mutate shared nodes in place.
- **Numbers are a single `num (Float)`** (like OCaml/Rust). JS-style string
  conversion is hand-rolled (`numToString`, shortest round-trip via exact
  `Nat` arithmetic) because Lean's `Float.toString` prints `1.100000`.
- **`SKIP` / `DELETE`** are `sentinel` values compared by tag.

## The `SIO` monad (important)

Everything runs in `SIO := ReaderT Ctx IO`; `mkCtx : IO Ctx` builds the
mutable state (node heap, function/modify registries, injection arena,
dummy inj). Do **not** move the heaps into module-`initialize` globals: the
Lean runtime marks values stored in persistent global `IO.Ref`s as shared,
so every array update copies the whole heap (this was measured — a 100×+
slowdown). Runtime-created refs update in place.

Registered injector/modify functions are stored as plain `IO` closures with
the ctx captured at registration (`registerFunc`), which keeps `Ctx`
non-recursive.

Slots are released only by `scope`, which truncates the four arrays back to
their sizes before its block ran. It rebuilds the result above the mark and
rewrites any older slot or injection that names a newer slot or function, so
a new `Value` constructor that carries a handle, or a new `InjData` field
that holds one, must be added to `scopeValue` and `scopeInj` too.

A handle is an index with a generation above bit 32 (`handleOf`,
`handleIdx`, `handleGen`). Only the accessors next to `newList` and the
scope code read an array by index, and every accessor checks the handle
with `checkHandle`, so a handle kept past its scope raises rather than
reading another node. A slot allocated with no scope open keeps generation
0, and its bare index is accepted without a lookup, since no scope can move
it. Anything new that indexes the four arrays must decode a handle the
same way. Not covered: a handle into another `Ctx`, and a node that
survived a scope and later became unreachable, which is never released.

## Injection state

`InjData` is the mutable `Injection` record, held in the `Ctx.injHeap`
arena and addressed by `InjId` (field mutation via `modInj`). The public
API accepts `InjArg` (`.iinj | .idef | .inone`); `InjDef` is the loose
`Partial<Injection>` record. The field for canonical `meta` is named
**`imeta`** (`meta` is a Lean keyword).

## Naming

Public names are the canonical names, lower-smushed or camelCased so they
match the parity check case/underscore-insensitively (`getpath`, `ismap`,
`reFindAll` ≡ `re_find_all`, `checkPlacement`, `injectorArgs`,
`injectChild`). Internal helpers deliberately avoid canonical names
(`makeChildInj` is the internal child-state builder; `injectChild` is the
canonical public helper).

## Gotchas

- **Lean keywords** bit this port before: `meta`, `prefix`, `end`, `open`
  cannot be identifiers — rename (`imeta`, `pfx`, …).
- **`String.take`/`String.drop` return `String.Slice`** on the pinned
  toolchain — use the in-file `strTake`/`strDrop` helpers.
- **Statement-`match` for `mut`:** a parenthesised `(match … )` is a term —
  `let mut` variables cannot be mutated inside it. Use an unparenthesised
  statement-level `match`.
- **Multi-line record updates** need `{ x with` at the end of the first
  line, not `{ x with a := 1,` continued.
- Keep `make test` and `python3 ../tools/check_parity.py` green, and add no
  runtime dependencies. Change canonical (TS + corpus) first, then propagate.
