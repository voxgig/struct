# AGENTS.md — boru port of `voxgig/struct`

Read the repo-root [`../AGENTS.md`](../AGENTS.md) first. This file covers
only what is specific to the boru port. **TypeScript is canonical; the
shared `build/test/*.aon` corpus is the contract.** This port follows
the single-`null` model of the Python / Dart / Lua ports (boru's `none`
plays both `undefined` and JSON `null`), not the distinct-value model of
the OCaml / Scala ports.

The port is written in the boru *language* (not Go), and deliberately does
NOT use the engine's native `boru:struct-util` module — the whole point is
a from-scratch implementation of the canonical algorithms in boru itself.

## How to build / test / lint

```
cd boru
make test                     # the whole corpus, on voxgig/omni
make test-some GROUP=minor    # one section, or one group (minor.iskey)
make lint                     # boru check src/struct.boru + a load smoke
```

Requires only the `boru` CLI (`make test BORU=/path/to/boru` to point at a
specific binary) and, for `make test`, a voxgig/omni checkout — `$OMNI_HOME`
or a sibling directory. **Zero third-party runtime dependencies** — the
library imports only bundled `boru:` modules (`string-util`, `math-util`,
`bin-util`, `minilang` for regex, `emitlang` for JSON output,
`time-util`).

The corpus takes minutes end to end on the interpreter. `test-some` takes a
prefix, so `GROUP=minor` runs a section and `GROUP=minor.iskey` runs one
group; use it while iterating and the whole thing before you push.

### The corpus runner is voxgig/omni

`test/omni.boru` is a bridge and a subject factory, not a runner: the
algorithm — `__NULL__` fixups, error matching, `match` walking, the set
drivers — comes from omni's boru port, the same source every other port of
this library runs. What used to be `test/runner-lib.boru`, a 951-line
reimplementation of that algorithm, is gone.

omni is not published (boru has no registry), so it is a local checkout.
`make test` resolves it (`$OMNI_HOME`, then siblings, first directory
carrying `spec/fib.json`) and points the gitignored `.omni-runner` symlink
at its `boru/` port; `test/omni.boru` imports `../.omni-runner/src/omni.boru`.
The symlink exists because a boru import path is a literal with no variable
to interpolate. `make build` and `make lint` never touch it — the library
depends on omni in no way at all (register 4.13).

Two engine properties decide the shape of that file, and both are in
"Engine caveats" below:

- **A callback runs in the registry of whoever calls it.** omni calls the
  subjects, so inside one neither `Struct.*` nor `test/omni.boru`'s own
  module-level words exist. That is what `ob-build` is for: it captures
  every library function as a *value*, and each subject is a lambda closing
  over those captures. Walker callbacks are the mirror image — struct calls
  them, so they keep using struct's internal `vg-*` words unchanged.
- **A callback receives its arguments as one list.** `apply` does not
  spread, so a subject reads `av get 0`.

omni's ABSENT is its `undefined`, and it is what a subject gets for an
entry with no `in`. `h-arg0`/`h-arg0n` translate it: NOARG where a missing
argument is meaningful to struct, null where it is not.

**The AQL → boru rename is complete upstream, and this port has followed
it.** The bundled-module namespace is `boru:`, the module cache dir is
`.boru/` (`make clean`), and the word-reference modifier is `/v`, not `/r`
— `foo/v` is the binding's value rather than a call. The engine carries
**no alias** for any of the old spellings: `import "aql:io"` is a hard
load failure and `/r` is not in its modifier table at all, so a port left
on the old syntax does not run rather than running with a warning.

That is how this port spent two days broken without anyone noticing: it
was the only one with no CI job, so nothing exercised it against a moving
engine. Its job is `test-boru` in `.github/workflows/build.yml`, which
builds the CLI from a pinned boru commit — the engine has no release
channel, so a commit is the only reproducible version there is. Bump that
one line to take a newer engine, and expect to run `make test` locally
first: the engine moves under this port more than under any other.

**That job is held inactive as of 2026-09-04** — it runs only on a manual
dispatch, and the port is out of the root Makefile's aggregate targets as
well. So the protection this section describes is not in force on a push or
a pull request, and the silent breakage above can recur. Deleting the `if:`
line restores it.

## The value model

- Nodes are **flex** collections: `flex {}` / `flex []` are mutable and
  reference-stable (aliases share; writes are visible through every
  alias). Plain map/list literals are immutable — `vg-clone` and every
  node-creating helper builds flex nodes so in-place algorithms
  (`merge`, `inject`, `setpath`, `validate_CHILD`, …) behave exactly as
  in the canonical TypeScript.
- `none` is both `undefined` and JSON `null`. Group A readers
  (`getprop`, `getelem`, `haskey`, …) unify absent and stored-null;
  Group B writers preserve literal slots
  ([`../design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md)). The corpus
  runner maps JSON `null` to the `"__NULL__"` marker exactly like the
  reference runner, and — exactly like the Python port's `_injectstr` —
  the partial string-injection path renders a found `"__NULL__"` as
  `"null"` (the single-null way of matching canonical
  `JSON.stringify(null)` for injected nulls). Validation's `$NIL`/`$NULL`
  and `$ANY` recover the absent-vs-stored-null distinction via literal
  slot presence (`vgi-haslit`), and so do the list directives `$EXACT`,
  `$NOF`, `$ALL`, `$LEN`, `$RANGE`, `$LIKE`, `$CONTAINS`, `$UNIQUE` and `$IF`
  (`vgi-slotval`/`vgi-slotheld`).
  `vgi-inj-setval` deletes for `none`, so a held null is set directly —
  by `vgi-slotset` for a list directive, and by `vgi-heldnull` for a
  checker, which then returns SKIP so that inject does not delete it
  again; without that, a null slot in list data is deleted and the
  elements after it shift down. A `vgi-admits` trial on an absent slot puts
  NOARG in its store's `$TOP`, and `vg-transform` turns that into no
  `$TOP` slot at all, so the nested checkers read "no value" at the root
  (`'$NULL'` refuses it) rather than a held null.
- Map literals keep **sorted key order** in boru (a plain `{b:1,a:2}` is
  key-sorted at parse, before any port code runs); `set` on a `flex` node
  appends in insertion order. `jsonify` uses the engine JSON emitter, so it
  preserves a flex node's stored (insertion) key order — and every node the
  port builds (parsed input, `clone`, the injectors) is flex, so real output
  keeps order. The one reordering case is `jsonify` on a plain
  non-alphabetical map literal, whose source order is already lost at parse.
  The corpus has been audited to be key-order-insensitive under the runner's
  `deq` comparison, and its `jsonify` fixtures use alphabetical keys.

## Function-value carriers (IMPORTANT)

A bare Function-valued name **auto-dispatches when stepped** in boru, so
function values never travel bare:

- **fn box** — `` {"`$FN`": f/v} ``: the general "function as data" carrier.
  Store commands (`$COPY`, `$EACH`, …), `handler`, `modify` and
  formatter-table entries are boxes; `vg-isfunc` recognises the shape
  (mirroring canonical `isfunc`).
- **one-element list** — `[f/v]`: pure callback slots that canonical
  code never `isfunc`-tests (walk before/after, `filter` predicates).

Unwrap with `vgi-fnarg`; call through `vgi-call1/2/4/5` (`apply` binds
the stack TOP to the FIRST parameter, so arguments are pushed in
reverse; zero-argument `apply` refuses to run, so nullary callables take
one ignored argument). Cross-module callbacks execute in the **callee's**
registry: a callback body may use core words, the library's `vg-*`
words, values captured from its defining frame, and the bundled utility
modules — but NOT the `Struct.*` namespace or runner-private words.

## Engine caveats (read before touching control flow)

Idioms in this codebase that look redundant are load-bearing:

1. **bind-then-return** — every fn body ends `def r (...)` then `r`,
   never a bare tail call. A body that ends in a bare call **loses a
   `none` result** at the return boundary in deep `apply` chains; a
   paired `(call) drop` then eats a foreign stack cell and corrupts an
   ancestor frame (the failure appears far away as
   `undefined word: <local>`).
2. **Module-level loops** — all recursion lives in module-level `vgl-*`
   functions with explicit parameters. Local named `def f fn …` loops
   corrupt recursion (the engine's InstallDef overlap-removal drops the
   outer binding of a same-name/signature nested fn def).
3. **No `and`/`or` short-circuit** — both sides always evaluate. Never
   guard a typed call with a type test in the same condition
   (`(n is Float) and ((MathUtil.floor n) eq n)` crashes for integers);
   nest `if`s instead.
4. **Computed `set` keys need parens** — `m set (k) v`; a bare word in
   key position is taken as a literal name.
5. **Reserved names** — `args`, `depth`, `sub`, `inner`, `node`, `ref`,
   `base` cannot be parameter/local names; `keys`, `pick`, `filter`,
   `join`, `slice`, `size`, `walk`, `select`, `flatten`, `pad` are core
   words that module fns must not redefine.
6. **Interpreter-pinned tests, checker-clean source** — `make test` runs
   `-no-check -no-compile` for deterministic corpus runs, but the module
   now also passes `boru check` with 0 errors (`make lint` runs it) and the
   full corpus passes under the default compiled mode too. Getting there
   took a series of boru-engine fixes (checker nil-derefs on store-shaped
   flex carriers, guard-fact/narrowing precision, forward-reference
   placeholder handling, multi-result poly for `pop`, dynamic-pattern
   `mini re` compilation) — an older `boru` binary will crash or report
   phantom errors on this module; build from a boru checkout that includes
   them.

## Canonical-name mapping

Public functions are `vg-<canonicalname>` (e.g. `vg-getpath`); internal
helpers are `vgi-*`; loop workers are `vgl-*`. The export map at the end
of `src/struct.boru` binds every canonical name (the parity checker reads
those keys). `jm`/`jt` take one list argument (boru has no variadics);
optional canonical parameters are explicit `NOARG` arguments. A
`condenseview` is a handle map `{cond start memo}` rather than an object
with methods (a closure returning a map of closures is the nesting the
engine mishandles); its operations are the `condenseview_<op>` exports,
each taking the handle first.

## Making a change

1. Change canonical TypeScript first (repo rule), regenerate the corpus
   if applicable, then mirror here.
2. Follow the engine-caveat idioms above — especially bind-then-return.
3. `make test` must end `PASS <n>  FAIL 0`, and
   `python3 ../tools/check_parity.py` must stay green.

## CI wiring (proposed — needs `workflow` scope to land)

CI has a `test-<lang>` job per port in `.github/workflows/build.yml`;
the boru job could not be pushed from this session (the token lacks the
`workflow` scope). Add it as:

```yaml
  test-boru:
    runs-on: ubuntu-latest
    env:
      # main has every engine fix the port needs (verified: full corpus
      # passes on a main build). Pin to a branch only if the port ever
      # needs an unmerged engine change again.
      BORU_GIT_REF: main
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with:
          go-version: '1.23'
      - name: Build the boru CLI from source
        run: |
          git clone --depth 1 --branch "$BORU_GIT_REF" https://github.com/boru-lang/boru /tmp/boru-lang
          (cd /tmp/boru-lang/cmd/go && go build -o "$RUNNER_TEMP/boru" ./boru)
      - name: Run tests
        working-directory: ./boru
        shell: bash
        run: make test BORU="$RUNNER_TEMP/boru"
```
