# AGENTS.md — Lua port

Port-specific notes for AI agents. **Read the repo-wide
[`../AGENTS.md`](../AGENTS.md) first** — it holds the rules that matter most
(canonical-first, corpus-is-contract, parity, zero-deps). This file covers
only what is specific to the Lua port.

> **This is a port, not the canonical.** Behaviour is defined by the
> TypeScript in [`../typescript/src/StructUtility.ts`](../typescript/src/StructUtility.ts)
> and pinned by [`../build/test/`](../build/test/). A behaviour change is
> never "just fix it in Lua" — change the canonical + corpus first, then
> mirror it here.

## Layout

```
lua/
├── makefile                # lowercase — note the casing
├── setup.sh                # bootstrap: installs Lua/LuaRocks + test deps
├── struct.rockspec         # package metadata; test-only deps listed here
├── src/
│   ├── struct.lua          # the library (the public module table)
│   └── regex.lua           # in-tree RE2-subset Thompson-NFA engine (pure Lua)
└── test/
    ├── omni.lua            # resolves the voxgig/omni checkout (the corpus runner)
    ├── struct_test.lua     # busted suite (corpus-driven)
    ├── regex_test.lua      # regex unit tests
    ├── locale_test.lua     # number text, case and key order under three locales
    ├── regex_pathological.lua  # cross-port pathological-input panel
    └── walk_bench.lua      # walk() benchmark (gated on WALK_BENCH=1)
```

The public API is the table `src/struct.lua` returns at the bottom of the
file. `../tools/check_parity.py` checks that table against the canonical
`export { … }` block (case/underscore-insensitively), so adding/removing a
field there changes parity.

## Commands

```bash
make setup           # ./setup.sh — install Lua/LuaRocks + test deps (first run)
make test            # busted over test/*test.lua (against the shared corpus)
make lint            # luacheck src test  +  stylua --check src test
make format-check    # stylua --check src test
make bench           # WALK_BENCH=1 lua test/walk_bench.lua
make clean           # rm -rf luacov.* .busted
```

`make test-lua` / `make lint-lua` from the repo root wrap the same commands.
The toolchain (Lua, LuaRocks, busted, luacheck, StyLua) is **not always
installed** — if you can't run a target, say so; don't claim a change works.

## Conventions specific to this port

- **Casing:** lowercase canonical names (`getpath`, `setpath`, …), exposed
  as fields on the module table. `select` is exported under that name but is
  `select_fn` internally to avoid shadowing the Lua built-in.
- **Lua >= 5.3** is required for the native bitwise operators (`&`, `|`,
  `<<`) that `typify` and the type flags use. Don't backport to 5.1/5.2.
- **Zero third-party runtime deps.** `src/struct.lua` + `src/regex.lua` use
  only the Lua stdlib. The rockspec's `busted`/`luassert` are **test-only** —
  never `require` them from `src/`.
- **The corpus runner is voxgig/omni**, a local checkout found via
  `$OMNI_HOME` (see `test/omni.lua`); it is not a rock, and the rockspec
  gains nothing for it. `test/omni.lua` appends exactly one directory to
  `package.path` and it must stay that way: omni ships `src/regex.lua` too,
  so putting omni's `src/` on the path ahead of this port's shadows
  `require("regex")` and every `re_*` matcher silently becomes nil. The
  clash runs the other way too: omni's runner loads its engine as
  `src.regex`, which `./?.lua` resolves to this port's file, so
  `test/omni.lua` pins that name to omni's engine before loading the shim.
- **One `nil`, two meanings.** A function that returns nothing and one that
  returns JSON null both return `nil`, so the runner reads a bare `nil` as
  *absent*. That is the cheap side by a wide margin (43 entries against 6,
  measured over the minor and `validate.basic` groups); the entries it costs
  are dropped by index, with guards, in `test/struct_test.lua`. So are the
  `validate.basic`, `validate.directive`, `validate.nof`, `validate.all` and
  `condense.condense` entries that turn on a null inside a node: a null map
  member arrives absent, a null list element as the string `"null"`. `NOVAL`
  covers the argument side of the same problem — see below.
- **A checker is taken away with `false`.** Canonical `validate` treats a
  null in its store (from `extra`, or the transform commands it disables) as
  no checker, so naming it is an unknown checker. A Lua table cannot hold
  `nil`, so this port's store spells that null `false`.
- **One table type, two roles.** Maps and lists are both tables; the
  `__jsontype` metatable field (`'object'` / `'array'`) distinguishes them.
  Build with `jm`/`jt` (or set the field) — don't leave an empty or literal
  table unclassified.
- **`injdef` collapses trailing args.** `transform`/`validate` take one
  optional `injdef` table (`{ extra =, errs =, modify = }`) where canonical
  TS spreads `extra`/`modify`/`collecterrs`; `$APPLY` is called
  `fn(resolved, store, inj)`. These signatures are port-local (unit tests,
  not the corpus — see [`../NOTES.md`](../design/NOTES.md)).

## Gotchas

- **`nil` is the only absent value.** Lua has no separate null, so the port
  is **Group A throughout** — a stored `nil` is "no value". The corpus uses
  `"__NULL__"` / `"__UNDEF__"` / `"__EXISTS__"` sentinels where it must
  distinguish them (see [`../UNDEF_SPEC.md`](../design/UNDEF_SPEC.md)).
- **0-based external paths, 1-based storage.** `getpath(list, '0')` is the
  first element; the translation is internal. Don't "fix" call sites.
- **The C library's locale reaches Lua's string library.** `string.lower`,
  `string.upper`, `<` between two strings (it is `strcoll`), `table.sort`
  without a function, and the classes `%a`, `%l`, `%u` and `%w` all follow
  whatever locale the application set. Use `clocale.lower`, `clocale.upper`,
  `clocale.lt`, `clocale.le` and `clocale.sort` in `src/struct.lua`, and
  write a class out (`[A-Za-z0-9]`). `test/locale_test.lua` runs under a
  German and a Turkish locale; add a check there for a new site.
- **The main chunk of `src/struct.lua` holds 200 locals, Lua's limit.** A
  new helper goes in a `do` block or on an existing table, as `clocale`'s do.
- **`escre` escapes Lua patterns, not RE2.** It is for `string.match` /
  `string.gsub` callers and is distinct from the `re_*` engine in
  `regex.lua`. Don't conflate the two.
- **Regex is the in-tree Thompson NFA** in `regex.lua` (RE2 subset;
  ECMA-style zero-width `re_replace` → `"XXbXcX"`). Backref/lookaround don't
  match by design; pathological-input differences across engine families are
  **documented, not bugs** ([`../REGEX_PATHOLOGICAL.md`](../design/REGEX_PATHOLOGICAL.md)) —
  don't diverge to "fix" them.
- **Editing here is downstream.** After any canonical behaviour change:
  update `../build/test/*.aon`, make the canonical TS pass, then mirror
  here, `make test`, and run `python3 ../tools/check_parity.py` + `make test`.

## See also

- Port guide: [`DOCS.md`](./DOCS.md) · Reference + quick start:
  [`README.md`](./README.md)
- Repo rules & workflows: [`../AGENTS.md`](../AGENTS.md)
- The contract: [`../build/test/`](../build/test/) · Parity:
  [`../tools/check_parity.py`](../tools/check_parity.py)
