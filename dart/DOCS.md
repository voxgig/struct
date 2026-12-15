# Dart port — the full guide

This document covers the Dart-specific details of `voxgig/struct`. For the
language-neutral concepts, tutorial and full reference, read the top-level
[`../DOCS.md`](../DOCS.md); for the user overview, [`README.md`](./README.md).
TypeScript is canonical and the shared `build/test` corpus is the contract.

## Installation

The whole library is one file (`lib/voxgig_struct.dart`) with no third-party
dependencies. Depend on it as a package and
`import 'package:voxgig_struct/voxgig_struct.dart' as s;` (a prefix is
recommended — several names, e.g. `clone`, would otherwise collide).

## Representation of data

| JSON-shape thing        | Dart representation                       |
|-------------------------|-------------------------------------------|
| object / map            | `Map<String, dynamic>` (insertion order)  |
| array / list            | growable `List<dynamic>`                   |
| string                  | `String`                                   |
| integer                 | `int`                                      |
| decimal                 | `double`                                   |
| boolean                 | `bool`                                     |
| JSON `null` / undefined | `null`                                     |
| function (commands)     | a Dart `Function`                          |

Nodes are **mutable and reference-stable** on purpose: `merge`, `walk`,
`inject`, `transform`, `validate` mutate nodes in place and depend on shared
references. Build nodes with map/list literals (or `jm` / `jt`); Dart's default
`Map` preserves insertion order and keeps a key's position on re-assignment.

### `null`: undefined vs JSON null

Dart has a single `null`, used for both the canonical `undefined` and JSON
`null`. The library follows the Group A / Group B rules
([`../design/UNDEF_SPEC.md`](../design/UNDEF_SPEC.md)):

- **Group A** readers — `getprop`, `getelem`, `haskey`, `isnode`, `isempty` —
  treat a stored `null` as "no value".
- **Group B** processors — `setprop`, `clone`, `merge`, `walk`, `inject`,
  `transform`, `validate`, `select` — preserve `null` literally.

Where a function must tell "no argument" from an explicit `null`, pass the
public `pathifyNoArg` sentinel:

```dart
s.typify();              // T_noval     (no argument = undefined)
s.typify(null);          // T_scalar | T_null
s.stringify();           // ""          (undefined)
s.stringify(null);       // "null"      (JSON null)
s.pathify(s.pathifyNoArg); // "<unknown-path>"
```

## The public API

Names are lower-smushed / camelCased, identical (case/underscore-insensitively)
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
  `re_replace`, `re_test`, `re_escape`. Backed by the core `RegExp`.
- **By-example engine:** `inject`, `transform`, `validate`, `select`, and the
  injector helpers `checkPlacement`, `injectorArgs`, `injectChild`.
- **Condensed structures:** `condense`, `condenseview`, `expand`,
  `iscondensed`.
- **Builders / markers:** `jm`, `jt`, `SKIP`, `DELETE`, the `T_*` type
  constants and `M_KEYPRE` / `M_KEYPOST` / `M_VAL`.

`walk` takes named optional parameters (`before:` / `after:` / `maxdepth:`);
most other optional arguments are positional, e.g. `getprop(val, key, [alt])`,
`slice(val, [start, end, mutate])`, `stringify([val, maxlen, pretty])`,
`merge(objs, [maxdepth])`.

## Examples

```dart
import 'package:voxgig_struct/voxgig_struct.dart' as s;

// merge (later wins; the first node is modified in place)
s.merge([{'a': 1}, {'b': 2}]);                       // {a: 1, b: 2}

// transform: spec mirrors the desired output, backticks pull from data
s.transform({'name': 'alice'}, {'user': {'id': '`name`'}}); // {user: {id: alice}}

// validate: plain values are typed defaults; `$STRING` etc. are commands
s.validate({'a': 'x'}, {'a': '`\$STRING`'});         // {a: x}

// validate: `$NOF` counts the specs that admit the value, `$ALL` needs all
s.validate(2, ['`\$NOF`', {'min': 1}, '`\$STRING`', '`\$NUMBER`']); // 2
s.validate(2, ['`\$ALL`', '`\$NUMBER`', '`\$INTEGER`']);             // 2

// validate: `$LEN` bounds a length in code points, `$RANGE` bounds a number
s.validate('ab', ['`\$LEN`', {'max': 3}, '`\$STRING`']);             // ab
s.validate(5, ['`\$RANGE`', {'min': 0, 'lt': 10}]);                  // 5

// validate: `$LIKE` finds a pattern in a string, with the core `RegExp`
s.validate('a-1', ['`\$LIKE`', '^[a-z]+-[0-9]+\$']);                 // a-1

// validate: `$REST` types the keys a map spec does not name
s.validate({'name': 'Ada', 'age': 36},
    {'name': '`\$STRING`', '`\$REST`': '`\$INTEGER`'}); // {name: Ada, age: 36}

// validate: `$KEYS` checks every key name, `$MATCH` the keys a pattern finds
s.validate({'name': 'Ada', 'last_seen': 3},
    {'`\$KEYS`': ['`\$LIKE`', r'^[a-z_]+$']}); // {last_seen: 3, name: Ada}
s.validate({'id': 1, 'x-trace': 'abc'},
    {'id': '`\$INTEGER`', '`\$MATCH`': {'^x-': '`\$STRING`'}}); // {id: 1, x-trace: abc}

// validate: `$CONTAINS` counts the items a spec admits, `$UNIQUE` refuses
// two equal items, or two equal values at a key
s.validate([1, 'a'], ['`\$CONTAINS`', {'min': 1}, '`\$STRING`']); // [1, a]
s.validate([{'id': 1}, {'id': 2}], ['`\$UNIQUE`', 'id']);       // [{id: 1}, {id: 2}]

// validate: `$IF` picks a spec by a condition read as a select query
s.validate({'kind': 'card', 'number': '42'}, [
  '`\$IF`',
  {'kind': 'card'},
  {'kind': '`\$STRING`', 'number': '`\$STRING`'},
  {'kind': '`\$STRING`', 'iban': '`\$STRING`'}
]); // {kind: card, number: 42}

// validate: `$DEFS` holds specs for `$REF` and is never matched itself
s.validate({'a': 1},
    {'`\$DEFS`': {'num': '`\$NUMBER`'}, 'a': ['`\$REF`', '`\$DEFS`.num']}); // {a: 1}

// select: MongoDB-style query over children
s.select([{'a': 1}, {'a': 2}], {'a': {'`\$GT`': 1}}); // [{a: 2, $KEY: 1}]
```

## Testing

`make test` runs the shared corpus (`../build/test/test.json`) through the port
on [voxgig/omni](https://github.com/voxgig/omni), the shared test runner — so
the entry loop, the comparison and the `err` and `match` handling are literally
the same code every other port runs. omni is a local checkout the Makefile
finds via `$OMNI_HOME` or beside this repository and wires in through a
generated `pubspec_overrides.yaml`; the published `pubspec.yaml` never names
it, and `make build` compiles `lib/` alone.

`test/runner.dart` is now only a list of subjects. The bridge is one line —
omni's value model and this port's are the same plain Dart types, so the only
conversion there is to make is omni's `ABSENT`, which this port spells `null`.

Every group the corpus defines runs — 2050 entries in 88 groups —
plus the two `check` entries (`DEF.client`, client-scoped options,
`contextify`) and three single entries that are not part of any set. Keep it
green, keep `python3 ../tools/check_parity.py` green, and add no runtime
dependencies.

## Implementation notes

- The injection state (`Inj`) is a plain class; a caller-supplied `injdef` is
  just a `Map` (functions can live in a `Map<String, dynamic>`).
- `SKIP` / `DELETE` are `_Sentinel` markers compared with `identical`.
- Numbers follow JS formatting in `stringify` / `jsonify` (an integral `double`
  prints without a trailing `.0`).
- The only regex is the core `RegExp`, which covers the RE2 subset the corpus
  uses for `$LIKE` and the `re_*` API.
