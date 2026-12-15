# voxgig-struct (Lean)

Lean 4 port of [`voxgig/struct`](https://github.com/voxgig/struct) — one
small, fixed API for manipulating JSON-shaped data: lookups, deep merge,
by-example transform, by-example validate, tree walk, path get/set,
selection. The behaviour is defined by the canonical TypeScript
implementation and the shared `build/test/*.aon` corpus; this port runs
the full corpus (2085 entries in 88 groups).

## Requirements

- The Lean 4 toolchain, installed via [elan](https://github.com/leanprover/elan)
  (the exact version is pinned by [`lean-toolchain`](./lean-toolchain);
  `lake` fetches it automatically on first build).
- **Zero third-party dependencies** — the library uses only the Lean core
  library. The test runner has an in-tree JSON reader, and regex is the
  in-tree `src/Vregex.lean` engine (RE2 subset).

## Build & test

```
cd lean
make test    # run the shared corpus on voxgig/omni (fetched from its tag)
make build   # type-check the LIBRARY alone (no omni)
make lint    # type-check library + runner (a warnings-free compile = pass)
```

## Usage sketch

The whole API runs in `SIO` (`ReaderT Ctx IO`): nodes are mutable,
reference-stable handles into a per-context heap, exactly like the mutable
nodes of the canonical TypeScript. Create a context once, then run library
operations against it:

```lean
import VoxgigStruct
open VoxgigStruct

def demo : IO Unit := do
  let ctx ← mkCtx
  let go : SIO Unit := do
    let store ← jm [.str "a", ← jm [.str "b", .num 1.0]]
    let v ← getpath store (.str "a.b")
    IO.println (← stringify v)     -- "1"
  go.run ctx
```

- `Value.noval` is the TS `undefined` (property absent); `Value.null` is
  JSON null. They are distinct, as in the canonical implementation.
- `Value.list`/`Value.map` are heap handles; use `jm`/`jt`/`newMap`/`newList`
  to build them and `getprop`/`setprop`/`getpath`/… to work with them.
- The context never frees a slot on its own, so a program that calls
  `transform` or `validate` in a loop grows it without bound. Wrap each call
  in `scope`, as in `let out ← scope (transform data spec)`: the slots the
  call made are released when it returns, and a node result is copied out
  first. A handle kept anywhere else, such as in an `IO.Ref` or a closure,
  raises when it is used after the scope ends.

## Layout

```
lean/
├── lakefile.toml        # lake package: VoxgigStruct + Vregex libs, runner exe
├── lean-toolchain       # pinned Lean version (managed by elan)
├── src/
│   ├── VoxgigStruct.lean  # the library (canonical API)
│   └── Vregex.lean        # in-tree RE2-subset regex engine
└── test/
    └── Runner.lean        # shared-corpus test runner (in-tree JSON reader)
```

Documentation: [`DOCS.md`](./DOCS.md) (the full guide) and the
language-neutral [`../README.md`](../README.md) / [`../DOCS.md`](../DOCS.md).
