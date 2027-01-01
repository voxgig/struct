# AGENTS.md — F# port

Port-specific notes for AI agents. **Read the repo-wide
[`../AGENTS.md`](../AGENTS.md) first** — it holds the rules that matter most
(canonical-first, corpus-is-contract, parity, zero-deps). This file covers
only what is specific to the F# port.

> **This is a port, not the canonical.** Behaviour is defined by the
> TypeScript in [`../typescript/`](../typescript/) and pinned by the shared
> corpus. If this port and the corpus disagree, the **port** is wrong — fix
> `src/Struct.fs` to match, never the corpus.

## Layout

```
fsharp/
├── src/
│   ├── Struct.fs          # the whole port: namespace Voxgig.Struct
│   └── Struct.fsproj      # net8.0; the package Voxgig.Struct.FSharp
├── test/
│   ├── Suite.fs           # the test functions: testcase, same, fails, cultures
│   ├── Minor.fs           # what JSON cannot hold, of the small functions
│   ├── Condense.fs        # the same, of condense and its view
│   ├── Shape.fs           # the same, of inject, transform, validate and select
│   ├── Regex.fs           # the re_ functions, and the pathological panel
│   ├── Corpus.fs          # the shared corpus, through omni
│   ├── Main.fs            # runs them all, or the ones a name asks for
│   └── StructTest.fsproj
├── bench/                 # the cross-port performance harness
├── global.json            # SDK pinned to the 8.0 line
└── Makefile               # build / test / bench / lint / audit / inspect / publish
```

The public surface is the type **`StructUtils`** at the end of `Struct.fs`,
with `Injection`, `CondenseView`, `StructError` and the three callback types.
`../tools/check_parity.py` matches `name(` in the source against the
canonical TS [`export { … }`](../typescript/src/StructUtility.ts) block.
Adding or removing a public function changes parity.

## Commands

```bash
make build              # the library alone, without omni
make test               # the corpus and the port's own tests
make test ONLY=getpath  # the tests whose name holds that text
make lint               # build again, every warning an error
make bench              # the cross-port performance harness
make audit              # fail on any NuGet package with a known vulnerability
make inspect            # print the .NET SDK version
make clean / reset      # remove bin/ obj/ (clean); reset == clean
```

From the repo root, `make test-fsharp` / `make lint-fsharp` wrap the same
commands. `make test` needs a checkout of omni that has an F# port, at
`$OMNI_HOME` or beside this repository.

## Conventions specific to this port

- **One source file.** A generated SDK vendors this port, and F# compiles
  files in the order its project names them. So `Struct.fs` stays one file,
  which costs a consumer one `<Compile>` line.
- **The order within it is the order of use.** `Basis` holds what needs no
  state, then comes `Injection`, then `Core` (inject, transform, validate,
  select), then the public `StructUtils`.
- **`NONE` inside, `null` at the surface.** An inner function takes and gives
  `NONE` for no value, as the canonical does `undefined`. Only `StructUtils`
  turns it into `null`, and it keeps an `alt` that the caller named as it is.
- **Callbacks see `NONE`.** A `WalkApply`, `Injector` or `Modify` is called
  from the inside, so a null that it returns is a JSON null.
- **Casing:** lowercase functions, as in the canonical (`getpath`), and
  PascalCase members on `Injection` and `CondenseView`.
- **Text is invariant.** Every conversion of a number names
  `CultureInfo.InvariantCulture`, and every comparison of text is ordinal.
  `cultures` in `Suite.fs` runs a test in the cultures that differ most.
- **Recursion asks for stack first.** A function that calls itself over
  nested data starts with `RuntimeHelpers.EnsureSufficientExecutionStack()`,
  since a stack overflow in .NET ends the program.

## Gotchas

- **Port from the TypeScript, not from `../csharp/`.** The C# port passes the
  corpus and still differs from the canonical where the corpus does not look.
- **Ask the canonical before you write an expectation.** What a test here
  pins is what `../typescript/dist/StructUtility.js` answers.
- **`box` marks what F# will not convert.** A lambda, an `Action` or a
  concatenated text needs it where an `obj` is expected. The first branch of
  an `if` or a `match` sets the type of the others.
- **A `\u` escape of half a surrogate pair becomes U+FFFD** in an F# literal.
  Write `string (char 0xD83D)`.
- **Lint == the compiler.** Warnings are errors in all three projects, with
  unused names (1182) and malformed XML comments (3390) switched on. No
  formatter runs.
- **The .NET SDK may be missing** in a given environment. If you can't build
  or test, say so — don't claim a change passes.
- **The regex engine backtracks** (`System.Text.RegularExpressions`), so this
  port shares the ECMA/PCRE/Java edge cases, not the RE2 ones. Stay in the
  RE2 subset; don't "fix" documented pathological differences by diverging
  (see [`../design/REGEX_PATHOLOGICAL.md`](../design/REGEX_PATHOLOGICAL.md)).

## See also

- Port guide: [`DOCS.md`](./DOCS.md) · Reference + quick start:
  [`README.md`](./README.md)
- Repo rules & workflows: [`../AGENTS.md`](../AGENTS.md)
- The contract: [`../build/test/`](../build/test/) · Parity:
  `../tools/check_parity.py` · Status: [`../design/REPORT.md`](../design/REPORT.md)
