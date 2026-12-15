# Cross-Port Implementation Notes

> Cross-cutting quirks, edge cases, and follow-ups that don't fit
> [`README.md`](../README.md) (user-facing), [`REPORT.md`](REPORT.md)
> (per-port parity matrix), [`UNDEF.md`](UNDEF.md) /
> [`UNDEF_SPEC.md`](UNDEF_SPEC.md) (absent-vs-null), or
> [`REGEX.md`](REGEX.md) / [`REGEX_API.md`](REGEX_API.md) (regex
> dialect). Per-port adaptations that are still relevant live in each
> port's own `README.md`; this file collects the leftovers.


## Open follow-ups

- **`getpath` trailing-dot ascending path is undocumented in the
  canonical TypeScript.** A path ending in one or more `.` (e.g.
  `.foo..`) ascends to an ancestor data parent; the implementation is
  in [`typescript/src/StructUtility.ts`](../typescript/src/StructUtility.ts)
  (`for (let pI = 0; …; pI++) { … if (S_MT === part) { let ascends =
  0; while …` block), but there's no docstring or test naming the
  feature. The Perl, Rust, and other ports replicate the behaviour
  faithfully; the gap is purely in the TS docstring.

- **A list-form checker written as a map key.** Under `validate`,
  `` { a: { '`$LIKE`': '^x' } } `` is a map spec with a field named
  `` `$LIKE` ``, so data `{ a: 'xyz' }` fails with `Expected field a to be
  map`. Inside an `$IF` condition the same spec only refuses the value, so
  the other branch is taken and nothing is reported. `$KEYS` and `$MATCH`
  report the reverse mistake, a key-only checker in a list; none of `$NOF`,
  `$ALL`, `$LEN`, `$RANGE`, `$LIKE`, `$CONTAINS`, `$UNIQUE` and `$IF` reports
  this one. A `select` query reads the key form of `$LIKE` as its operator.

- **A closed map keeps its `$OPEN` key in what `validate` returns.**
  `` validate({ b: 2 }, { b: 2, '`$OPEN`': false }) `` gives
  `` { b: 2, '`$OPEN`': false } ``, where the `` '`$OPEN`': true `` of an open
  map is removed. Every port does the same, so the answer is the same
  everywhere, and no corpus entry holds `$OPEN` in an expected value.

- **Edge cases no corpus entry reaches, where ports still differ.** List
  keys, a numeric `getpath` part, a null written back into a list, a `2.0`
  count and one `$CHILD` error per failure are pinned and agree in every
  port. What is left:
  - A decimal number key on a map: the canonical `setprop` and `getprop`
    use `String(n)` (`1.5` is `"1.5"`), but `delprop` floors it through
    `strkey` (`"1"`). The ports split between the two.
  - Number spelling at the edges: a map key or path part built from an
    exponent-form or non-finite number follows each host's float formatter
    (`1.5e-07` against JavaScript's `1.5e-7`; OCaml prints `inf`).
  - `$COPY` of a null in the single-null ports (Elixir and boru at least):
    `transform([null,1], ['$COPY','$COPY'])` loses the null that TypeScript
    keeps.
  - In Go, a checker injected into part of a string over a null gives `x`
    where TypeScript gives `xnull`.
  - Ruby's `getpath(store, ['x', ''])` without injection options returns the
    store; Haskell's `jm('', v)` drops the empty key; Swift's `setpath`
    returns nothing for a numeric path; Zig's `delprop` panics on a NaN map
    key; PHP answers `[]` for some empty-map data where TypeScript answers
    `{}`.
  - A missing top-level value: Python and Ruby read it as null, so a
    top-level `$NOF`, `$ALL`, `$LEN` or `$RANGE` with a spec reports the spec
    where TypeScript reports the type. A field behaves the same everywhere.
  - Bounds and numbers in messages: Python and Ruby print a `2.0` bound as
    `2.0` where TypeScript prints `2`; C types every double as a decimal, so
    data `1e3` is "decimal: 1000" there. NaN and Infinity, which JSON cannot
    hold, read as no value in TypeScript, while Lua, Java and Kotlin report
    NaN as nil and take Infinity as a number.
  - `size` of a string counts UTF-16 units in TypeScript, JavaScript and
    Rust, bytes in C, code points in Python and Ruby, and graphemes in
    Elixir. `$LEN` counts code points in every port and does not go through
    `size`. A string that is not valid UTF-8 falls back to its bytes in Lua
    and PHP.
  - Zig's `select` has its own matcher. It knows the type checkers, `$EXACT`,
    `$NOF`, `$ALL`, `$LEN`, `$RANGE`, `$LIKE`, `$REST`, `$KEYS`, `$MATCH`,
    `$CONTAINS`, `$UNIQUE`, `$IF`, the map form of `$CHILD` and the select
    operators, but not `$REF` or the list form of `$CHILD`, and `$FUNCTION`
    and `$INSTANCE` pass any value there. It drops a child that lacks a key
    the query names, whatever the query gives for the key, where TypeScript
    keeps one that a null, `$NIL`, `$ANY` or a none-of admits. The C# runner
    does not run `select.nullkey`.
  - A whole number a host holds as a float: TypeScript has one number type,
    so `1.0` is `1`. Python, PHP and Ruby type a float `1.0` as a decimal, so
    a `select` query or an `$IF` condition that gives `1.0` refuses data `1`,
    and the other way round. Clojure does the same when a caller hands it a
    Double beside a Long. `$UNIQUE` counts the two as equal in every port.
  - A `$LIKE` or `$MATCH` pattern an engine cannot read is an invalid pattern
    only where the engine refuses it. The in-tree engines refuse few: in
    OCaml, Haskell and Lean an unclosed `(` or `[` runs to the end and a stray
    `)` ends the pattern, so `a)b` matches `abc`, and C, Lua, Rust and Zig
    compile constructs outside the subset, reading some, such as `(?=a)` and
    `\1`, as literal text. There such a pattern is a mismatch or a different
    match.
  - A `$REF` to a null in the spec: TypeScript reads the path as `getpath`
    reads any path, so the null is no value and the field is dropped, as in
    every other port but PHP, which reads the null literally and keeps it.
    No corpus entry pins this, because `transform.ref` runs with the null
    flag on, which turns a null in a spec into text.
  - Zig's open map takes each of the data's members as it is, where
    TypeScript merges the data into the validated spec. So what validation
    adds inside a member of an open map is missing in Zig:
    `` validate({ p: { n: 3 } }, { p: { c: 3, n: 3 }, '`$OPEN`': true }) ``
    gives `{ p: { c: 3, n: 3 } }` in TypeScript and `{ p: { n: 3 } }` in Zig.
    Which data passes is the same.
  - A `select` comparison over a value that is not a number. `$GT`, `$LT`,
    `$GTE` and `$LTE` use JavaScript's own operators in TypeScript, which
    convert: a string that holds a number compares as that number, and other
    text, a list or a missing key is neither above nor below a number.
    JavaScript, Rust and C# agree. Python and Lua raise the host's error for
    any of those values. PHP and Perl admit a child whose value is other
    text, a list or missing, and C one whose value is other text or a list.
    The other ports refuse a string that holds a number.


## Documented JS-fidelity gaps

These behaviours are JS-specific and not exercised by the shared
corpus, so non-JS ports replicate them only approximately.

- **Number → string at extreme magnitudes.** JavaScript's
  `JSON.stringify`/`String(n)` switches to exponent notation around
  `|n| ≥ 1e21` (`String(1e21) === "1e+21"`). Most ports use their
  language's default float formatter, which keeps the full digit
  expansion (e.g. Rust's `{}` formatter emits
  `"1000000000000000000000"`). The corpus doesn't reach these
  magnitudes.

- **Integer-keyed object stringification order.** When `JSON.stringify`
  serialises a JS object, integer-looking keys come first in numeric
  order, then string keys in insertion order. Ports that use a
  language-native ordered map (Perl `Tie::IxHash`, Rust `indexmap`,
  Python 3.7+ dict, Lua `OrderedMap`, …) preserve insertion order
  uniformly. Order-independent equality in the test runners hides the
  difference; the corpus has no test that would distinguish them.

- **`T_symbol` / `T_instance`.** These bit-flags exist in every port
  for parity, but `typify` only ever returns them on JS/TS where
  `Symbol` and class instances are first-class values. Other ports
  have no JSON-shaped analogue and never produce those tags. The
  `minor-edge-typify` corpus assertions that mention them are
  effectively JS-only.


## Function-value signature variants

Several injectors and helpers accept a callable value. The canonical
TypeScript uses dynamic argument lists; ports with static typing
collapse them to a single signature. The corpus is JSON-only so it
can't exercise these paths — every port covers them with
language-specific unit tests instead.

- **`$APPLY` user callback.** TS passes `(value, store, inj)` to the
  apply function. Ports with one signature receive the same positional
  arguments under that signature.

- **`$FORMAT` user formatter.** TS passes `(key, value, parent, path)`
  to formatters registered in `FORMATTER`. Ports with one signature
  see the resolved value as `val`, the injection as `inj`; `key` /
  `parent` / `path` are reachable through `inj`.

- **`getelem(list, key, alt)` with a callable `alt`.** TS invokes the
  callable when the element is absent. `getprop` and `getdef` do
  **not** invoke a callable default — neither does the canonical.

- **`stringify` names a function.** A function value prints as
  `<function>` wherever it sits: the whole value, a map value or a list
  element. `JSON.stringify` alone would drop a function-valued key, so a
  validate refusal quoting the refused map could not name a misspelled
  callback key. boru, on hold, still prints a function the way
  `JSON.stringify` does.

- **What counts as a function on the JVM.** The Java and Kotlin ports'
  `isfunc` and `typify`, and so validate's `$FUNCTION`, admit any JVM
  callback: a lambda or method reference, an instance of a
  `java.util.function` interface, a Kotlin function type and a Scala
  function. Two exclusions keep data out: a Scala collection, which is a
  function in Scala, and a value class that merely implements an
  interface annotated `@FunctionalInterface`, such as `LocalDate` or
  `Thread`. The Scala port's value model holds a function only as
  `VFunc`, which `$FUNCTION` already admits.

If you're adding a new injector that takes a user callback, mirror the
existing patterns and add a unit test in the port-specific test suite
(not in the JSON corpus).

## boru port quirks

The boru port is written in the boru language itself (not Go) and does not
wrap the engine's native `aql:struct-util` module. Its quirks are
engine-driven; the full list lives in `boru/AGENTS.md` ("Engine caveats").
The load-bearing ones:

- **Function carriers.** A bare Function-valued name auto-dispatches when
  stepped, so function values travel in carriers: an fn box
  `` {"`$FN`": f/r} `` where the canonical code `isfunc`-tests the value
  (store commands, `handler`, `modify`, formatters), or a one-element
  list `[f/r]` for pure callback slots. `isfunc` recognises the box.
- **bind-then-return everywhere.** A fn body that ends in a bare call
  loses a `none` result at the return boundary in deep `apply` chains
  (and a paired `drop` then corrupts an ancestor frame), so every body
  ends `def r (...)` `r`.
- **No `and`/`or` short-circuit** and **no variadics** (`jm`/`jt` take
  one list argument; canonical optional parameters are explicit `NOARG`
  sentinel arguments).
- **Interpreter-pinned tests, checker-clean source.** The corpus runs
  `boru run -no-check -no-compile` for deterministic runs, but the module
  now also passes `boru check` with 0 errors and the full corpus passes
  under the default compiled mode. `make lint` runs the checker plus a
  module-load smoke. Reaching this took engine fixes in boru (store-shaped
  flex-carrier checker nil-derefs, guard-fact/narrowing precision,
  forward-reference placeholders, multi-result `pop` poly, dynamic-pattern
  `mini re` compilation); an older `boru` binary crashes or reports phantom
  errors on it.
