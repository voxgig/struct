# voxgig_struct — Haskell

A Haskell port of [`voxgig/struct`](../README.md): one small, fixed API for
manipulating JSON-shaped data — lookups, deep merge, by-example transform,
by-example validate, tree walk, path get/set, selection — that returns the
**same answer** as the canonical TypeScript implementation and every other
port. The behavioural contract is the shared JSON corpus in
[`build/test/`](../build/test); this port passes it in full.

## Status

Complete. Every canonical public function is implemented and the shared corpus
passes in full (`make test`) on [voxgig/omni](https://github.com/voxgig/omni),
the shared test runner — 2085 entries in 88 groups, plus the two `check`
entries and three single entries that are not part of any set. **Zero
third-party dependencies** — only GHC and its boot libraries (`base`, `array`, `text`)
are required, and omni is compiled in at test time, never by the library.

## Requirements

- GHC 9.x (tested with 9.4). No Cabal/Stack packages needed.
- For the tests only: a [voxgig/omni](https://github.com/voxgig/omni)
  checkout, found via `$OMNI_HOME` or beside this repository.

## Use

```haskell
{-# LANGUAGE OverloadedStrings #-}
import VoxgigStruct

main :: IO ()
main = do
  inner <- jm [VStr "b", VNum 1]    -- build nodes with jm / jt (see below)
  store <- jm [VStr "a", inner]
  v <- getpath INone store (VStr "a.b")
  putStrLn =<< stringify v          -- 1
```

`jm` / `jt` are the JSON-object / JSON-array builders (`jm` takes a flat
`[k1, v1, k2, v2, ...]` list of `Value`s; `jt` takes a list of items):

```haskell
do inner <- jt [VNum 2, VNum 3]
   m <- jm [Str "a", VNum 1, Str "b", inner]
   putStrLn =<< jsonify m VNoval
```

A string holds `Data.Text`: `VStr` takes a `Text`, so a literal needs
`OverloadedStrings` or `T.pack`, while the `Str` pattern takes and gives a
`String`.

### Data model

The canonical algorithm mutates nodes in place and relies on **reference-stable**
nodes (a node updated through one reference is seen through every other).
Haskell has no mutable native collection, so a node carries an `IORef` to its
contents — `VList (IORef [Value])` for arrays, `VMap (IORef [(Text, Value)])`
for objects (insertion-ordered) — the analog of OCaml's `ref` or Rust's
`Rc<RefCell>`. Because the heap is mutable, **the whole API runs in `IO`**.

Like the OCaml / Scala ports, `undefined` (`VNoval`) and JSON `null` (`VNull`)
are **distinct** constructors, so the port mirrors the canonical TS logic
directly without the Group-A/B `null`-collapsing the single-`null` ports need.

## API

The public surface matches the canonical export list, in lower-smushed /
snake_cased names:

`clone condense condenseview expand iscondensed delprop escre escurl filter
flatten getdef getelem getpath getprop haskey inject isempty isfunc iskey
islist ismap isnode items join jsonify keysof merge pad pathify select setpath
setprop size slice strkey stringify transform typify typename validate walk
re_compile re_find re_find_all re_replace re_test re_escape jm jt
check_placement injector_args inject_child`

See [`DOCS.md`](./DOCS.md) for the full guide and
[the language-neutral docs](../DOCS.md) for concepts and examples.

## Develop

```
make test     # run the shared corpus on voxgig/omni (needs $OMNI_HOME)
make lint     # ghc -fno-code over library + runner (a clean type-check = pass)
make build    # ghc -fno-code over the library alone (no omni)
```

## License

MIT. See [`../LICENSE`](../LICENSE).
