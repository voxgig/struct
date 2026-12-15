# Haskell port — the full guide

This document covers the Haskell-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`../DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

The library is two files (`src/VoxgigStruct.hs` and the in-tree regex engine
`src/Vregex.hs`) with no third-party dependencies — only the GHC boot
libraries `base`, `array` and `text`. Add `src/` to your include path (`ghc -isrc`) and
`import VoxgigStruct`.

## Representation of data

| JSON-shape thing | Haskell representation                         |
|------------------|------------------------------------------------|
| object / map     | `VMap (IORef [(Text, Value)])` (insertion order) |
| array / list     | `VList (IORef [Value])`                         |
| string           | `VStr Text`, or the `Str String` pattern       |
| number           | `VNum Double` (integers are whole `Double`s)   |
| boolean          | `VBool Bool`                                    |
| JSON `null`      | `VNull`                                         |
| undefined        | `VNoval`                                        |
| function         | `VFunc Injector`                               |
| SKIP / DELETE    | `VSentinel "skip"` / `VSentinel "delete"`      |

Nodes are **mutable and reference-stable** on purpose: `merge`, `walk`,
`inject`, `transform`, `validate` mutate nodes in place and depend on shared
references. Haskell has no mutable native collection, so a node holds an
`IORef` to its contents (the analog of OCaml's `ref` or Rust's `Rc<RefCell>`).
A consequence is that **the entire public API runs in `IO`** — every reader and
mutator returns `IO`. Build nodes with `jm` / `jt`, or by running the
`transform` / `inject` engines.

### `VNoval` vs `VNull`: undefined vs JSON null

Like the OCaml and Scala ports (and the canonical TypeScript), this port keeps
the canonical `undefined` and JSON `null` as **distinct constructors**
(`VNoval` / `VNull`). So it mirrors the canonical logic directly and does not
need the Group-A/B `null`-collapsing rules of the single-`null` ports
(Python / Clojure / Dart / Elixir). `getprop` / `getelem` / `haskey` collapse
*both* to the alt (their "no value" rule); the Group-B processors preserve
`VNull` literally; `lookup_` is the internal raw reader.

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
  `re_replace`, `re_test`, `re_escape`. Backed by the in-tree `Vregex`.
- **By-example engine:** `inject`, `transform`, `validate`, `select`, and the
  injector helpers `check_placement`, `injector_args`, `inject_child`.
- **Condensed structures:** `condense`, `condenseview`, `expand`,
  `iscondensed`.
- **Builders / markers:** `jm`, `jt`, `skip`, `delete`, the `t_*` type
  constants and `m_keypre` / `m_keypost` / `m_val`.

Optional arguments are explicit. `walk` takes `Maybe WalkFn` before/after and a
`Value` maxdepth: `walk before after maxdepth v` (a `WalkFn` is
`Value -> Value -> Value -> Value -> IO Value` = key/val/parent/path). The
many-arity helpers come in pairs, e.g. `getprop` / `getpropAlt`,
`getelem` / `getelemAlt`, `stringify` / `stringifyMax`, `merge` / `mergeD`,
`slice` / `sliceM`, `pathify` / `pathifyFull`. The injection-aware API takes an
`InjArg` (`INone` / `IDef InjDef` / `IInj Inj`).

### Strings

A string holds `Data.Text`, not `String`: a `String` is a linked list that
takes about 24 bytes a character, and a `Text` takes about one byte a
character of ASCII. Map keys are `Text` too. Build a string either way:

```haskell
{-# LANGUAGE OverloadedStrings #-}
import VoxgigStruct
import qualified Data.Text as T

strings :: IO ()
strings = do
  a <- jm [VStr "name", VStr (T.pack "alice")]
  b <- jm [Str "name", Str "alice"]
  putStrLn =<< stringify a          -- {name:alice}
  putStrLn =<< stringify b          -- {name:alice}
```

`Str` is a pattern over `VStr` that takes and gives a `String`, so code that
works in `String` can match `Str s` and build `Str s` without packing by hand.
Matching unpacks the `Text` each time, so a hot loop is better off matching
`VStr t`. The readers and builders that name keys, such as `mkMap`,
`mapEntries`, `keysof` and `getpropRaw`, still take and give `String`s.

## Examples

```haskell
import VoxgigStruct

demo :: IO ()
demo = do
  -- merge (later wins; the first node is modified in place)
  a <- jm [Str "a", VNum 1]; b <- jm [Str "b", VNum 2]; xs <- jt [a, b]
  putStrLn =<< stringify =<< merge xs            -- {a:1,b:2}

  -- transform: spec mirrors the desired output, backticks pull from data
  dat <- jm [Str "name", Str "alice"]
  idsp <- jm [Str "id", Str "`name`"]; spec <- jm [Str "user", idsp]
  putStrLn =<< stringify =<< transform INone dat spec

  -- validate: a list led by `$NOF` counts the specs that admit the value
  cnt <- jm [Str "min", VNum 1]
  nof <- jt [Str "`$NOF`", cnt, Str "`$STRING`", Str "`$NUMBER`"]
  putStrLn =<< stringify =<< validate INone (VNum 1) nof   -- 1

  -- validate: `$LEN` bounds a length, `$RANGE` a number
  lb <- jm [Str "min", VNum 1, Str "max", VNum 64]
  len <- jt [Str "`$LEN`", lb, Str "`$STRING`"]
  putStrLn =<< stringify =<< validate INone (Str "abc") len   -- abc
  rb <- jm [Str "min", VNum 0, Str "lt", VNum 150]
  rng <- jt [Str "`$RANGE`", rb, Str "`$INTEGER`"]
  putStrLn =<< stringify =<< validate INone (VNum 42) rng   -- 42

  -- validate: `$LIKE` finds a pattern in a string
  like <- jt [Str "`$LIKE`", Str "^[A-Z]{3}-[0-9]+$", Str "`$STRING`"]
  putStrLn =<< stringify =<< validate INone (Str "ABC-12") like   -- ABC-12

  -- validate: `$KEYS` checks every key name, `$MATCH` the keys a pattern finds
  kl <- jt [Str "`$LIKE`", Str "^[a-z_]+$"]
  keySpec <- jm [Str "`$KEYS`", kl]
  hd <- jm [Str "name", Str "Ada", Str "last_seen", VNum 3]
  putStrLn =<< stringify =<< validate INone hd keySpec   -- {last_seen:3,name:Ada}
  pats <- jm [Str "^x-", Str "`$STRING`"]
  msp <- jm [Str "id", Str "`$INTEGER`", Str "`$MATCH`", pats]
  msg <- jm [Str "id", VNum 1, Str "x-trace", Str "abc"]
  putStrLn =<< stringify =<< validate INone msg msp   -- {id:1,x-trace:abc}

  -- validate: `$CONTAINS` counts the items a spec admits, `$UNIQUE` refuses repeats
  ex <- jt [Str "`$EXACT`", Str "admin"]
  role <- jm [Str "role", ex, Str "`$OPEN`", VBool True]
  one <- jm [Str "min", VNum 1]
  csp <- jt [Str "`$CONTAINS`", one, role]
  u <- jm [Str "role", Str "user"]
  adm <- jm [Str "role", Str "admin", Str "name", Str "a"]
  members <- jt [u, adm]
  putStrLn =<< stringify =<< validate INone members csp
    -- [{role:user},{name:a,role:admin}]
  tags <- jt [Str "a", Str "b"]
  putStrLn =<< stringify =<< validate INone tags =<< jt [Str "`$UNIQUE`"]   -- [a,b]

  -- validate: `$IF` picks a spec by a condition
  card <- jm [Str "kind", Str "card"]
  th <- jm [Str "kind", Str "`$STRING`", Str "number", Str "`$STRING`"]
  el <- jm [Str "kind", Str "`$STRING`", Str "iban", Str "`$STRING`"]
  isp <- jt [Str "`$IF`", card, th, el]
  pay <- jm [Str "kind", Str "bank", Str "iban", Str "DE89"]
  putStrLn =<< stringify =<< validate INone pay isp   -- {iban:DE89,kind:bank}

  -- validate: `$DEFS` holds specs for `$REF` to name
  kidRef <- jt [Str "`$REF`", Str "`$DEFS`.node"]
  ch <- jt [Str "`$CHILD`", kidRef]
  node <- jm [Str "name", Str "`$STRING`", Str "kids", ch]
  defs <- jm [Str "node", node]
  root <- jt [Str "`$REF`", Str "`$DEFS`.node"]
  dsp <- jm [Str "`$DEFS`", defs, Str "root", root]
  nokids <- jt []
  leaf <- jm [Str "name", Str "b", Str "kids", nokids]
  tree <- jm [Str "root", leaf]
  putStrLn =<< stringify =<< validate INone tree dsp   -- {root:{kids:[],name:b}}
```

The count is a `VNum` or a map of `min` and `max`. `` Str "`$ALL`" `` leads
a list the same way, without a count, and holds when every spec admits the
value. There is no `$ONE`; the full checker list is in the
[language-neutral reference](../DOCS.md#validate-checkers-inside-backticks-in-a-validate-spec).
A spec that names a checker `validate` does not define is rejected before any
data is read, with `Unknown validator $FOO at field a.`

`` Str "`$LEN`" `` takes a bound written as for a `$NOF` count, and holds
when the value's length is within it: a `VStr` counts code points (the `Char`s
of its `Text`), a `VList` its elements, and a `VMap` its keys, and any other
value fails. `` Str "`$RANGE`" `` takes a map of `min` or `gt` with `max` or
`lt`, and fails on anything but a `VNum`. `min` and `max` include their bound,
while `gt` and `lt` exclude it. `` Str "`$LIKE`" `` takes a pattern, and holds
when the in-tree engine in `src/Vregex.hs` finds it in a `VStr`, anywhere
unless the pattern is anchored; any other value fails. Each takes at most one
spec, which must also admit the value.

That engine reads every string as a pattern, a malformed one included: an
unclosed `(` or `[` runs to the end of the pattern, and a stray `)` ends it.
So a `$LIKE` pattern is invalid only when it is not a `VStr`.

Six more checkers type what a spec cannot name one by one. In a map spec, the
key `` "`$KEYS`" `` takes a spec that every key name of the data map must
satisfy, as a `VStr`, so the preceding spec refuses a map holding `X-Id` with
`Expected key X-Id at field <root> to match [like,^[a-z_]+$].` It neither
opens nor closes the map. The key `` "`$MATCH`" `` maps a pattern to a spec,
and checks the value of each key the spec does not name against every pattern
that finds it, compiled as for `$LIKE`. A key the spec names is checked by its
own spec alone, and a map spec with `$MATCH` is closed, so
`{id:1,note:hi}` fails with `Unexpected keys at field <root>: note` unless
`$OPEN` or `$REST` opens it. `$MATCH` beside `$CHILD` fails before any data
is read.

A list led by `` "`$CONTAINS`" `` takes a count written as for `$NOF` and one
spec, and holds when the number of items the spec admits is within the count;
any value but a `VList` fails. The spec fills no defaults, and in it a literal
is a default rather than a value to equal, which is why the example writes
`$EXACT`. A list led by `` "`$UNIQUE`" `` refuses two equal items, by the
equality `$EXACT` uses, so `[a,b,a]` fails with
`Expected unique items at field <root>, but 0 and 2 are both: a.` With a key,
`` [Str "`$UNIQUE`", Str "id"] `` compares the values the map items hold at
`id`: an item without the key is not compared, a stored `VNull` is, and an
item that is not a map is an error at its own field.

A list led by `` "`$IF`" `` takes a condition, a spec, and at most one other
spec. The condition's maps are open and a literal in it means equals, and
the value is validated against the first spec when the
condition admits it, otherwise against the second. The chosen spec validates
the value as if written in the directive's place, so a card without a number
fails with `Expected field number to be string, but found no value.` Without
a second spec, a value the condition refuses stands as it is.

The key `` "`$DEFS`" `` holds specs for `$REF` to name, by their path with the
backticks, and is never matched against the data. A definition may refer to
itself, as `node` does, and one that names an unknown checker fails before any
data is read, even when nothing refers to it.

In a `select` query, the `$KEY` tag `select` adds to each child is not one of
the child's own keys: `$CHILD`, `$REST`, `$KEYS`, `$MATCH`, `$LEN` and a map
closed with `` "`$OPEN`" `` false pass over it, while a query can still name
it. A map inside a child keeps a `$KEY` of its own as a key.

## Testing

`make test` runs the shared corpus (`../build/test/test.json`) through the port
on [voxgig/omni](https://github.com/voxgig/omni), the shared test runner — so
the entry loop, the comparison and the `err` and `match` handling are literally
the same code every other port runs. omni is consumed as a local checkout the
Makefile finds via `$OMNI_HOME` or beside this repository, and it goes on the
**test** search path only: `make build` compiles `src/` alone and nothing
shipped names omni.

`test/Runner.hs` is now only a bridge and a list of subjects. It converts
omni's `Json` into the library's `IORef`-backed nodes (`tostruct`) and back
(`toomni`) — so what a subject receives is a real mutable node, and the
arguments go back to omni after the call, which is what `match.args` asserts on
in `minor/setpath` and `merge/integrity`.

Every group the corpus defines runs — 2085 entries in 88 groups —
plus the two `check` entries (`DEF.client`, client-scoped options,
`contextify`) and three single entries that are not part of any set. Keep it
green, keep `python3 ../tools/check_parity.py` green, and add no runtime
dependencies.

## Implementation notes

- The injection state (`Inj`) is a record of `IORef`s (one per mutable field);
  a caller-supplied `injdef` is the plain `InjDef` record.
- `skip` / `delete` are `VSentinel` values compared by tag (`is_skip` /
  `is_delete`).
- Numbers follow JS formatting in `stringify` / `jsonify` (an integral `Double`
  prints without `.0`; otherwise the shortest round-tripping `%g` form, matching
  the canonical implementation).
- The only regex engine is the in-tree `Vregex` (a small backtracking matcher
  covering the RE2 subset the corpus uses for `$LIKE` and the `re_*` API).
- A single `dummyInj` placeholder (built with `unsafePerformIO`) backs the two
  corpus-unreached paths that need an `Inj` without one in hand
  (`getelem`'s function-alt, `$FORMAT`'s function-formatter).
