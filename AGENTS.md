# AGENTS.md — working in the `voxgig/struct` repo

Guidance for AI coding agents (and the humans reviewing them) working in
this repository. If you read one file before touching anything, read this
one. For the user-facing documentation see [`README.md`](./README.md) (overview)
and [`DOCS.md`](./DOCS.md) (the full guide); before writing a sentence that
ships, read [`STYLE-GUIDE.md`](./STYLE-GUIDE.md).

> **TL;DR**
> 1. **TypeScript is canonical.** Behaviour is defined by
>    [`typescript/src/StructUtility.ts`](./typescript/src/StructUtility.ts).
>    Every other language is a *port* of it.
> 2. **The shared JSON corpus is the contract.** The `.aon` files in
>    [`build/test/`](./build/test/) run against every port. If a port
>    disagrees with the corpus, the port is wrong.
> 3. **Change the canonical first, then propagate.** A behaviour change
>    means: edit the TS source, add/adjust a corpus case, then update
>    every port and re-run its tests.
> 4. **Keep parity.** Every "complete" port defines every canonical
>    public function. `python3 tools/check_parity.py` must stay green.
> 5. **Zero runtime dependencies.** No port may add a third-party
>    runtime dependency. Test-only tooling is the only exception.


## What this repository is

`struct` is one small, fixed API for manipulating JSON-shaped data —
lookups, deep merge, by-example transform, by-example validate, tree
walk, path get/set, selection. It is defined **once** in TypeScript and
**ported faithfully** to every language a Voxgig SDK runs in, so that
`getpath(store, 'a.b.c')` returns the same value in TypeScript, Python,
Go, Rust, C, and every other port.

The value of the project *is* that uniformity. The job when working here
is almost never "make this port clever"; it is "make this port agree with
the canonical TypeScript, case for case, in idiomatic local style."

Ports and their status (full table in [`README.md`](./README.md), parity
matrix in [`REPORT.md`](design/REPORT.md)):

| Canonical | Complete | Partial |
|---|---|---|
| typescript | javascript, python, go, php, ruby, lua, rust, c, csharp, zig, cpp, perl, swift, clojure, ocaml, scala, java, kotlin, dart, elixir, haskell, lean, fsharp, boru | — |


## Prime directives (do not break these)

1. **Do not change behaviour in a single port.** If a port's output is
   "wrong", confirm against the corpus and the canonical TS. Either it's a
   port bug (fix the port to match) or it's a canonical change (change TS +
   corpus + *all* ports). Never let one port drift.
2. **Do not edit the corpus to make a failing port pass.** The corpus
   encodes canonical TS behaviour. Change it only when you are
   deliberately changing canonical behaviour, and then verify the
   canonical TS still passes it first.
3. **Do not add runtime dependencies.** Every port's library proper has
   zero third-party runtime deps (it uses the host stdlib, or a small
   in-tree helper — see [`REPORT.md`](design/REPORT.md)). Test harnesses may use
   a JSON/test library; the library may not.
4. **Do not rename public functions.** The public surface is the
   `export { … }` block in the canonical TS. Casing is per-language
   convention (see below) but the names are fixed.
5. **Do not push to `main`.** Work on the branch you were given; commit
   with clear messages; only open a PR if explicitly asked.


## Repository map

```
.
├── README.md            # user-facing overview + language-neutral reference
├── DOCS.md              # the language-neutral guide in full (tutorial→reference)
├── AGENTS.md            # this file
├── STYLE-GUIDE.md       # normative for the reader-facing pages; two CI gates
├── design/              # reports & specs:
│   ├── REPORT.md        #   cross-port parity matrix (per-port function/test counts)
│   ├── NOTES.md         #   cross-cutting quirks & edge cases that fit nowhere else
│   ├── UNDEF.md / UNDEF_SPEC.md        # the absent-vs-null ("Group A/B") semantics
│   └── REGEX.md / REGEX_API.md / REGEX_PATHOLOGICAL.md   # the regex dialect & API
├── Makefile             # top-level aggregate targets (test/lint/audit/scan)
├── build/test/*.aon  # the shared test corpus — the behavioural contract
├── tools/               # check_parity.py, check_corpus_regex.py
├── patch/               # TRANSIENT: changes an agent could not push (see below)
├── typescript/          # the canonical implementation (+ its own AGENTS.md/DOCS.md)
└── <lang>/              # one directory per port, each with the same layout
```

Each `<lang>/` directory contains: the implementation source, a test
runner that loads `build/test/*.aon`, a `Makefile` (at least `test`
and `lint`), a `README.md` (overview), a `DOCS.md` (comprehensive), and an
`AGENTS.md` (port-specific agent notes).


### `patch/` — a legitimate folder, and a temporary one

**Whether an agent session can write `.github/workflows/` depends on the
credentials it runs with, not on this repository.** A session holding an
OAuth App token without the `workflow` scope is refused on both write paths:
`git push` rejects the ref (*"refusing to allow an OAuth App to create or
update workflow ... without workflow scope"*), and the GitHub App's file API
fails on that path while writing every other file in the repository fine.
Those sessions were refused tag pushes and ref deletions too. Other sessions
are not refused: on 2026-12-04 one pushed a `build.yml` change to `main`, at
the maintainer's request, and merged it into an open pull request's branch.

So try the push before reaching for `patch/`. A workflow change goes on a
branch like any other change, and prime directive 5 is unchanged. Whether a
session that can write workflows can also push a tag or delete a ref is
untested, and not something to find out by experiment: a `<lang>/v<version>`
tag is a release here. For typescript, javascript and rust, `publish.yml`
publishes on one; for the registry-less ports the tag is the whole release,
and a Go tag is permanent.

A refused push is a hard boundary, not a bug to route around, and it means
that change cannot arrive as a branch from that session. `patch/` is how it
arrives instead: a `git format-patch` file plus a `README.md` naming the
apply command, what the patch touches, and why. Apply it with

```sh
git am < patch/0001-<name>.patch
```

**Then delete the folder.** It is a delivery vehicle, never repository
content:

- Once applied, the file only duplicates the history it just created.
- Left behind untracked it blocks releases — `make publish-all` and the port
  `publish` targets refuse to run against `git status --porcelain` output.
- A patch that has drifted from `main` is worse than no patch, and nothing
  here revalidates one.

So a `patch/` on `main` is a bug; a `patch/` on a short-lived branch, with an
open PR explaining it, is the mechanism working. If you find one, check
whether its change already landed before applying it — `git apply --check`
answers that quickly.

**Do not use it as a general escape hatch.** Anything an agent *can* push
belongs on a branch, workflow changes included: a patch exists only because
a push was refused, and one whose change could have been pushed has no
reason to exist. Splitting a change so the pushable half lands alone is
usually worse than waiting: the tag-scheme patch is the standing example,
where `tools/bump.py` composes the tag `publish.yml`'s trigger listens for,
so the tooling half alone would cut a tag the workflow ignores — a release
that silently publishes nothing.


## The shared test corpus (the contract)

The behavioural spec lives in [`build/test/`](./build/test/) as `.aon`
files (JSON with comments), one per area: `getpath`, `merge`, `walk`,
`inject`, `transform`, `validate`, `select`, `minor`, `sentinels`, etc.
`test.json` is the compiled/aggregated form the runners read.

Each entry is roughly `{ in, out }` (or `{ in, err }`, or `{ args, out }`):
call the named function with `in`/`args`, expect `out` (or an error
matching `err`). Special string sentinels bridge representations the test
language cannot express directly:

- `"__NULL__"` — a real JSON `null` (distinct from "absent").
- `"__UNDEF__"` / `"__EXISTS__"` — absent vs. present markers used by the
  `match` mechanism.

Every port ships a runner that walks these entries and asserts equality
the same way (see [`typescript/test/runner.ts`](./typescript/test/runner.ts)
for the reference). The in-situ runners are being replaced, port by port,
by [voxgig/omni](https://github.com/voxgig/omni) — the same algorithm as a
shared library. Most ports consume it as a local checkout (`$OMNI_HOME`,
then sibling paths; see `javascript/test/omni.js`, the first migrated
port). **typescript takes it from npm instead**, as the `@voxgig/omni`
devDependency — no checkout, no `OMNI_HOME` — and `typescript/tools/
omni-isolation.js` proves nothing shipped can reach it. The plan
and per-port status live in omni's `doc/plan/` register.

**Register 4.13 — omni is a test dependency of every port and a published
dependency of none.** Nothing a consumer resolves may declare it.
`python3 tools/omni_isolation.py` (`make scan-omni-isolation`) asserts that
across every port's library manifest, and it is a *declaration* check, not a
build-without-omni check. The difference matters: omni is a public repo, so
`github.com/voxgig/omni/go` resolves from proxy.golang.org with no tags at
all, and `go mod tidy` in a module with no checkout anywhere still writes the
require line, so for Go a checkout-absent build can pass while proving
nothing. That hole is Go's specifically — rust, swift, dart, haskell and
lean name omni by a literal *path*, which has no fallback — but a
declaration check is worth having everywhere for a separate reason: it
catches an omni import at the commit that introduces it, rather than at
the `go mod tidy` that publishes it. The CI job checks omni out *on
purpose* and then asserts the manifests stay clean. Four ports are UNCOVERED and say so in the output
rather than passing silently — `c`, `cpp` and `scala` have no manifest a
consumer resolves, and `zig` is not migrated. **A change is
"done" only when the corpus passes in the canonical TS and in every port
you touched.**


## Per-language quick reference

Run from the repo root: `make test-<lang>` / `make lint-<lang>`. Or `cd`
into the directory and use its `Makefile`. First run installs deps.

| Lang | Dir | Test | Lint | Notes |
|---|---|---|---|---|
| TypeScript | `typescript/` | `npm test` (needs `npm run build` first) | `npm run lint` + prettier | canonical; ESLint 10, TS 6 |
| JavaScript | `javascript/` | `npm test` | `npm run lint` + prettier | |
| Python | `python/` | `python3 -m unittest discover -s tests` | ruff + mypy | function names match TS (not PEP8) |
| Go | `go/` | `make test` (corpus in `testutil/`) | golangci-lint, `go vet`, gofmt | PascalCase; `ListRef` wrapper |
| PHP | `php/` | `vendor/bin/phpunit` (`composer install` first) | phpcs (PSR-12) + phpstan | PHPUnit 12 |
| Ruby | `ruby/` | `ruby test_voxgig_struct.rb` | rubocop | |
| Rust | `rust/` | `cargo test` | clippy + `cargo fmt --check` | snake_case; in-tree `OrderedMap`/regex |
| C | `c/` | `make test` (gcc, no deps) | clang-tidy + clang-format | `voxgig_` prefix; vendored JSON + regex |
| C++ | `cpp/` | `make test` (needs `nlohmann/json` header) | clang-tidy + clang-format | `_v`/`_str` suffix variants |
| C# | `csharp/` | `dotnet test` | Roslyn analyzers | PascalCase; SDK pinned to 8.0 on purpose |
| Zig | `zig/` | `zig build test` | `zig build` + `zig fmt` | `allocator` is the first parameter |
| Java | `java/` | `mvn test` | checkstyle + spotbugs | lowercase names; JUnit 6 |
| Kotlin | `kotlin/` | `./gradlew test` | detekt + ktlint | |
| Perl | `perl/` | `prove -Ilib t/` | perlcritic | `Tie::IxHash`-style ordered hash |
| Swift | `swift/` | `swift test` | swift-format | `allocator`-free; in-tree ordered dict |
| Clojure | `clojure/` | `clojure -M:test` | namespace compile check | mutable `LinkedHashMap`/`ArrayList` nodes; lower-smushed names |
| OCaml | `ocaml/` | `make test` (`ocamlc`) | type-check (`ocamlc -c`) | `value` variant; distinct Noval/Null (like TS); in-tree regex engine |
| Scala | `scala/` | `make test` (`scala-cli`) | compile check (`scala-cli compile`) | **Scala 3** — `scala-cli` for build/test/lint, Scala 3 `scalac` + `java` for `make bench`; apt's Scala 2 cannot build it; `Value` ADT; distinct Noval/VNull (like TS); `java.util.regex` |
| Dart | `dart/` | `dart run test/runner.dart` | `dart analyze` | native `Map`/`List` nodes; single `null` (like Python); core `RegExp` |
| Elixir | `elixir/` | `elixir test/runner.exs` | compile check (`elixirc`) | ETS-backed heap nodes (`{:vmap,_}`/`{:vlist,_}`); single `nil` (like Python); core `Regex` |
| Haskell | `haskell/` | `ghc … test/Runner.hs` | type-check (`ghc -fno-code`) | `IORef`-backed nodes (whole API in `IO`); distinct `VNoval`/`VNull` (like OCaml); in-tree Vregex |
| Lean | `lean/` | `lake build` + runner | type-check (`lake build`) | heap-handle nodes (whole API in `SIO = ReaderT Ctx IO`); distinct `noval`/`null` (like OCaml); in-tree Vregex |
| F# | `fsharp/` | `make test` | compiler, warnings as errors | lowercase names; native `Dictionary`/`List` nodes; `NONE` inside and `null` at the surface; one source file, for SDKs that vendor it |
| boru | `boru/` | `boru run … test/runner.boru` | module load smoke | written in the boru language itself; `flex` nodes; single `none` (like Python); `mini re` (Go RE2); fn-box carriers for function values |

**boru is on hold**, so `make test` and `make lint` skip it — see `HOLD` in
the root `Makefile` for why and how to restore it. `make test-boru` still
runs the port. **CI is held too**, since 2026-09-04: the `test-boru` job in
`.github/workflows/build.yml` runs only on a manual dispatch, so nothing
gates the port against the engine commit that workflow pins on a push or a
pull request. Dispatching the workflow by hand still runs it.

**macOS builds only in the nightly run, or a dispatch that asks.** On a
push, a pull request or a plain manual dispatch, `build.yml` runs every port
on Linux, and on Windows where the port has a leg there; its macOS legs run
only in the nightly scheduled run on `main`, at 01:41 UTC, or in a dispatch
that sets the `macos` input:
`gh workflow run build.yml --ref main -f macos=true`. GitHub caps how many
macOS jobs the organisation runs at once, and per-PR macOS legs queued for
hours behind other repositories' runs. So a pull request's green CI says
nothing about macOS: after a platform-sensitive change lands (a toolchain, a
path, a filesystem or Foundation API), read the next nightly run.

Repo-wide: `make test` / `make lint` / `make audit` (supply-chain) /
`make scan` (secrets, SAST, parity, regex, spelling, markdown) /
`make analyze` (all three). Some `scan`/`lint` tools must be on PATH
(gitleaks, semgrep, osv-scanner, actionlint, shellcheck, cspell,
markdownlint, plus each language's linters).


## Standard workflows

### Fix a bug in one port (port disagrees with the corpus)
1. Reproduce: `make test-<lang>` and read the failing corpus case.
2. Compare the port's logic to the canonical TS for that function.
3. Fix the **port** to match the canonical. Do **not** touch the corpus.
4. `make test-<lang>` green, then `make lint-<lang>`.

### Change canonical behaviour (rare; affects everyone)
1. Edit [`typescript/src/StructUtility.ts`](./typescript/src/StructUtility.ts).
2. Add/adjust the corpus case(s) in `build/test/*.aon`.
3. `cd typescript && npm run build && npm test` — canonical passes.
4. Propagate the same logic to **every** port; run each port's tests.
5. `python3 tools/check_parity.py` and `make test` stay green.
6. Document any unavoidable per-port variance in the port's `README.md`
   and, if cross-cutting, in [`NOTES.md`](design/NOTES.md).

### Add a new public function
1. Implement + export it in the canonical TS; add corpus coverage.
2. Add it to the canonical export list (the parity tool reads that block).
3. Port it to every "complete" port, in local casing.
4. `python3 tools/check_parity.py` must report every complete port `ok`.


## Conventions

- **Casing.** `getpath` (TS/JS/Py/Ruby/PHP/Lua/Perl/Java/Kotlin/Swift/Clojure/OCaml/Scala/Dart/Elixir/Haskell/Lean/F#/boru),
  `GetPath` (Go/C#), `get_path` (Rust), `voxgig_getpath` (C — and C++ adds
  `_v`/`_str` variants). Parity is checked case/underscore-insensitively.
- **Absent vs. null ("Group A/B").** See [`UNDEF_SPEC.md`](design/UNDEF_SPEC.md).
  Group A readers (`getprop`, `getelem`, `haskey`, `isempty`, `isnode`)
  treat a stored `null` as "no value". Group B value-processors
  (`setprop`, `clone`, `walk`, `merge`, `inject`, `transform`, `validate`,
  `select`, …) preserve `null` literally. This distinction is the single
  most common source of port bugs — get it right.
- **Ordered maps.** Map key order must match insertion order (TS object
  semantics). Languages without an ordered-map stdlib type hand-roll one
  in-tree (see `REPORT.md`); never swap in an unordered map.
- **Regex.** The Go stdlib `regexp` behaviour is the minimum `re_*`
  functionality for every port (find with captures, find_all, replace with
  `$1`..`$9` expansion) — enforced by the corpus `regex` group; see
  [`REGEX_API.md`](design/REGEX_API.md). Patterns must stay inside the **RE2 subset**
  ([`REGEX.md`](design/REGEX.md)); the uniform six-function API is in
  [`REGEX_API.md`](design/REGEX_API.md). `python3 tools/check_corpus_regex.py`
  enforces the corpus stays in-subset. Backtracking-engine ports
  (Python/PHP/Perl/Ruby/JS) and RE2/NFA ports differ on a few pathological
  inputs — documented in [`REGEX_PATHOLOGICAL.md`](design/REGEX_PATHOLOGICAL.md);
  do not "fix" these by diverging.
- **Commit messages.** Conventional, scoped (`fix(go): …`, `deps(php): …`,
  `docs: …`). Describe *what changed and why*, and note test results.


## Gotchas that trip up agents

- **`npm test` needs a build first.** The TS runner executes compiled JS
  in `dist-test/`; run `npm run build` (or `npm run reset`) before `npm test`.
- **Editing only the failing port might be a canonical bug.** If multiple
  ports fail the same way, suspect the corpus/canonical, not the port.
- **`null` is not `undefined`.** Most JSON parsers conflate them; this
  library does not. Re-read the Group A/B rule before touching any
  read/merge/clone path.
- **Don't reorder map keys** to satisfy a diff — fix the comparison or the
  ordered-map usage instead.
- **Function-value signatures** (`$APPLY`, `$FORMAT`, callable `alt`) vary
  by port and are covered by *port-local unit tests*, not the JSON corpus —
  see [`NOTES.md`](design/NOTES.md).
- **Toolchains may be missing** in a given environment (Lua, C#, Zig,
  Swift are common gaps). If you can't build a port, say so — don't guess
  that a change works.


## Prose follows STYLE-GUIDE.md

[`STYLE-GUIDE.md`](./STYLE-GUIDE.md) is normative for the root
`README.md` and `DOCS.md` and for every port's `README.md` and `DOCS.md` —
52 pages. It carries the voice, the four-part section rules, the
banned-phrase list, the spaced em dash and its ration, and the rule that
documentation never cites a working document. Read it before writing a
sentence that ships; every rule in it was added after something went
wrong, and the counts behind each one are recorded.

Two gates enforce it and both run in CI, in `.github/workflows/docs.yml`:

| Gate | Runs | Covers |
| --- | --- | --- |
| `vale --minAlertLevel=error $(python3 tools/check_prose.py --files)` | `make scan-prose`, docs.yml | Google's rules plus the banned list, at the levels in `.vale.ini` |
| `python3 tools/check_prose.py` | `make scan-prose`, docs.yml | the banned list, em-dash spacing and ration, first person, no emoji, no working-document citations, resolving relative links, a complete page set |

The banned list is one file,
`.vale/styles/config/vocabularies/Struct/reject.txt`, read by both. The
page set is one function, `pages()` in `tools/check_prose.py`, printed by
`--files` and handed to Vale. Add a phrase or a page in one place and both
gates pick it up; there is no second copy to keep in step.

**Every port carries both a `README.md` and a `DOCS.md`, and the gate
fails if one goes missing.** Existence is not membership: a page that is
simply absent would otherwise drop out of the set and both gates would
report green on the 51 that remain, with nothing saying the fifty-second had
stopped being read.

**This file is not documentation, and the docs may not cite it.** Nor may
they cite `CLAUDE.md`, `design/DOC_EXAMPLES.md`, the assessments, or any
future `*_PLAN.md`. They are working documents: written for the people
changing this repository and revised as the code moves. State the fact in
the page that owns it instead. `design/`'s *specifications* — `REGEX*.md`,
`UNDEF*.md`, `TESTSPEC_MODEL.md`, `REPORT.md`, `NOTES.md` — are normative
and stay freely citable; the guide's "What stays linkable, and why"
explains the split.

**Three Google rules are switched off** in `.vale.ini` in favour of house
rules that live in `tools/check_prose.py`: `Google.EmDash` (this project
spaces the em dash — 589 of them, none unspaced), `Google.We` and
`Google.FirstPerson`. A Google rule switched off in favour of a house rule
that is not real is worse than no rule at all, so if you switch one off,
write the replacement first.

## Release and publish

Two tag namespaces, because there are two kinds of thing to release.

| what | version lives in | released by | tag |
| --- | --- | --- | --- |
| npm `@voxgig/struct` | `typescript/package.json` | `publish.yml` (CI, OIDC) | `typescript/v<version>` |
| npm `@voxgig/struct-js` | `javascript/package.json` | `publish.yml` (CI, OIDC) | `javascript/v<version>` |
| crates.io `voxgig-struct` | `rust/Cargo.toml` | `publish.yml` (CI, OIDC) | `rust/v<version>` |
| each of the 22 other ports | that port's manifest | `make publish-<lang>` | `<lang>/v<version>` |

**Three ports are on the CI path**: typescript and javascript on npm, rust
on crates.io — released by dispatching `publish.yml` rather than by
`make publish-<lang>`. All three use the `<lang>/v<version>` tag shape every
other port uses; only the credential and the operator changed. All three
have a trusted publisher registered against `publish.yml`, so each release
from CI carries a provenance attestation.

**The seven registry-less ports can be released from CI too**, by a
`target:` dispatch of `go`, `php`, `c`, `cpp`, `swift`, `zig` or `lean`.
Each runs the tests its `make publish-<lang>` runs (go's also builds and
runs `vet`), then writes the same annotated `<lang>/v<version>` tag. None
has a registry, so no credential is involved and the tag is the whole
release; the dispatch exists so that such a release needs no workstation.
`make publish-<lang>` still works.

Typescript joined that shape late. It released under a bare `v<version>`
up to `v0.3.4`, and those 16 tags stay — they are what those releases went
out under. Everything from the next release on is `typescript/v<version>`,
which is the only shape `tools/release_status.py` can read.

**`@voxgig/struct-js` got its trusted publisher after its first release.**
npm registers one only on a package that already exists, so 0.1.2 went out
as one plain token publish — it sits on npm under a person's name with no
provenance attestation. A `target: javascript` dispatch on 2026-09-03 then
failed the OIDC exchange, which npm reports as a 404 on the `PUT` of
`@voxgig/struct-js`: the tests passed and the tarball packed, the upload was
refused. The publisher was registered against this repository and the
filename `publish.yml` by the next day, and every release since, 0.1.4 to
0.3.0, went out from `publish.yml` with provenance. If a dispatch fails that
way again, check that registration on the package's npm settings page first.

**A first release under a NEW package name is one plain `npm publish`, not
`make publish`** — the case `@voxgig/struct-js` was in at 0.1.2, and the
only one. The two paths this repository normally uses both need the package
to exist already:
OIDC for the reason above, and `make -C <lang> publish` because
`npm stage publish` posts to `/-/stage/package/<name>`, an endpoint
addressed at an existing package. Staging a name npm has never seen answers
`404 Package "<name>" not found`, and does it after running the tests and
packing the tarball, so it reads as a late failure rather than an
unsupported one. So bootstrap by hand from the port directory —
`npm publish --access public --registry https://registry.npmjs.org`, adding
`--otp=<code>` if the account prompts — and then `make -C <lang> tag`, which
reads the registry and refuses until that publish has landed.

The old `@voxgig/structjs` ends at 0.1.1 and is not published again;
deprecate it at the new name. The new package starts at **0.1.2**, because
`javascript/v0.1.1` is already tagged for the old one and every guard on
the release path compares `javascript/package.json` against that one tag
namespace, whatever the npm name under it.

**Targets are named by port, not by registry** — `typescript`,
`javascript`, `rust`. The dispatch input used to offer `npm`, which stopped
identifying anything the moment a second npm package joined it.

`PUBLISH_LANGS` in the root `Makefile` lists every port with a publish flow
(all but boru); `typescript` and `rust` are in it but should go through CI,
per above. Each `make publish-<lang>` publishes to that ecosystem's
registry **where one exists** (npm, PyPI, crates.io, NuGet, RubyGems,
LuaRocks, Maven Central, CPAN) and **always** pushes `<lang>/vX.Y.Z`.
Registry-less ports — Go, PHP/Packagist, Swift, Zig, C, C++ — release *purely*
by that tag.

**`make publish-all CONFIRM=yes` releases every port in `PUBLISH_LANGS`.** It
bumps the patch, commits that and pushes it to `main`, then works three groups
that release differently: the seven registry-less ports through their own
`make publish-<lang>`; typescript, javascript and rust by pushing the release
tag `publish.yml` triggers on, so those go over OIDC rather than a local token;
and the thirteen registry ports through `make publish-<lang>`, which uploads
under that ecosystem's own credentials.

**A port that fails does not stop the rest.** The first real run died on zig —
a local toolchain older than the 0.16 the port requires — and took `lean` and
all three OIDC ports with it, none of which had anything wrong. Every port is
now attempted independently; the run ends with a summary naming what failed,
and exits non-zero.

It is resumable: `tools/bump.py` will not bump past a version whose tag is
missing, so a run that stops half way — a failing test, a refused push, a
missing credential — picks up the ports it has not released yet rather than
skipping them and bumping the rest twice.

**Leave ports already released by dispatch out of `make publish-all`.**
Its bump step finds them tagged, patch-bumps them and releases them a second
time. `PUBLISH_ALL_TAGONLY=` and `PUBLISH_ALL_OIDC=` on the command line
empty those two groups, leaving the fourteen registry ports.

`make status` (`tools/release_status.py`) is the dashboard. Start there — but
know what it does and does not do:

- **It covers 23 of the 25 ports.** Its `PORTS` table omits `lean` and `boru`.
  `boru` has no publish flow so that is right; **`lean` does** — it is in
  `PUBLISH_LANGS` — so a pending or mismatched Lean release shows up nowhere.
- **STATUS compares LOCAL against TAG only.** The registry column is a
  cross-check, not an input: `status()` reports `released` whenever local and
  tag agree and the registry is anything other than `absent`/`?`. It never
  compares the registry version to the other two, so it can call a release
  complete while the registry still serves an older version.
- **It reads only `<lang>/v*` tags.** `_add_tag` matches `^([a-z+]+)/v(.+)$`
  and silently drops anything else — including the 16 bare `v*` tags the npm
  package released under up to `v0.3.4`. That was typescript's whole problem:
  the dashboard reported it at `typescript/v0.2.1`, a stale Makefile tag, while
  0.3.4 was live. `publish.yml` writes `typescript/v<version>` now, so every
  release from the next one on reads correctly; the bare tags stay as history
  and remain invisible to this tool.

### The three OIDC ports go through CI, not the Makefile

**Actions → publish → Run workflow** on `main`, picking `target:
typescript`, `javascript` or `rust` (or a registry-less port, for a
tag-only release);
or push the matching tag by hand
(`typescript/v<version>`, `javascript/v<version>`, `rust/v<version>`). One
target per run: the three packages version independently and every publish is
irreversible. `make publish-all` drives exactly this tag-push path for all
three, which is why it never needs a registry credential of its own.

`make publish` from `typescript/` and `javascript/`, and `make
publish-rust`, also exist — **prefer the workflow**:

- The Makefile path publishes over a long-lived registry token (an **npm
  token**, a **`CARGO_REGISTRY_TOKEN`**), bypassing OIDC trusted publishing
  and its provenance attestation entirely.
- It cuts the same tag as the workflow now. It always cut
  `typescript/v<version>`; `publish.yml` used to write a bare `v<version>`
  instead, so the two paths disagreed and only one of them produced a tag the
  rest of the tooling could read. Both write `typescript/v<version>` today —
  the 16 bare tags up to `v0.3.4` are what that history left behind.
- **Both npm ports need two commands, not one.** `make publish` runs
  `npm stage publish`, which uploads the tarball and defers the 2FA
  proof-of-presence: the version is *staged*, not released. `npm stage
  approve` is what puts it on the registry, and only then does `make tag`
  cut `<lang>/v<version>`. The tag is deliberately a second command,
  gated on the registry actually serving the version — the same order
  `publish.yml` keeps by having its tag job `needs` a successful publish,
  so that a tag only ever exists for a version a consumer can install.
  The single-command version of this used to tag and report "Published"
  the moment staging returned, which left a release tag with no release
  behind it whenever an approval was rejected, expired or forgotten.
- **`npm stage publish` needs npm >= 11.19** (it landed between 11.9.0 and
  11.19.1). Older npm answers `Unknown command: "stage"`, which reads like
  a typo and is not one.

**`make status` reads typescript correctly from 0.3.5 on**, the first
release cut under `typescript/v<version>`. Before that the dashboard tracked
the abandoned `typescript/v0.2.1` and reported publish-pending for versions
that were live on npm. The bare `v*` tags up to `v0.3.4` stay invisible to
it, so for those releases read `git ls-remote --tags origin 'v*'`.

**`make publish-rust` cuts the same `rust/v<version>` tag the workflow does**,
so unlike typescript there is no split namespace to reconcile — the only
difference is the credential. `make status` reads rust's row correctly.

The workflow reads the version from `typescript/package.json` or
`rust/Cargo.toml`, so **bump it first in a reviewed PR**, then dispatch. It
refuses a pushed tag that disagrees with the manifest version, and refuses a
tag that already points at a different commit.

**Rehearse with `dry_run: true`** before a first release, or after touching
`publish.yml`. It runs every guard and every test, packs the artifact with
`--dry-run`, and publishes and tags nothing. For rust it also mints and
immediately revokes a real crates.io token — the only way to prove the
registry-side trusted publisher is configured correctly without spending a
version number on finding out. A dry run is the one path exempt from the
"dispatches must come from main" guard, precisely because it cannot leave
anything behind.

**A pushed tag is not checked against `main`.** The "Dispatches must come from
main" guard is gated on `github.event_name == 'workflow_dispatch'`; the push
path only checks the tag against the package version. Tag a feature commit and
the workflow publishes *that commit* — code that never landed in the reviewed
release, irreversibly, since npm will not take the version again. If you push
a tag by hand, point it at a commit on `main`. The dispatch path has no such
hole, which is the strongest reason to prefer it.

### Why publish and tag are two jobs, and why both registries share one file

`publish.yml` holds six jobs, a publish/tag pair per port: `publish` / `tag`
for typescript, `publish-javascript` / `tag-javascript`, and `publish-rust` /
`tag-rust`. Each pair splits `id-token: write, contents: read` from
`contents: write`. That split is load-bearing, not tidiness:

- OIDC **cannot** write a tag — its audience is the registry, not GitHub.
- `checkout` persists its token into the git config for a whole job, so one
  combined job would run every dependency `postinstall` — or every `cargo`
  build script and proc macro — alongside a repository-write credential.
- They cannot be split across two **files**: npm and crates.io each register a
  trusted publisher against a single workflow **filename**, and a ref pushed
  with `GITHUB_TOKEN` starts no further workflow run — so "tag in A, publish
  on the tag" publishes nothing, silently. npm refuses an unregistered
  workflow's OIDC token as **404, not 403**, which reads as "package does not
  exist"; crates.io fails the exchange in `crates-io-auth-action`, before
  `cargo publish` runs.

That is also why both registries live in *this* file rather than one each:
each can name only one filename, and they both name `publish.yml`. Renaming
it breaks both until both are updated.

### Irreversible

- **npm never allows republishing a version.** Bump and release again.
- **crates.io never allows republishing a version either**, and `yank` only
  stops *new* dependents resolving it — the artifact stays downloadable.
- **A Go tag is permanent**: `proxy.golang.org` and `sum.golang.org` cache a
  version immutably, and moving or deleting the tag reaches users as a
  security error. Withdraw only via `retract` in a new version. The same
  caution applies to every registry-less port here.

`voxgig/apidef`'s `docs/how-to/release-and-tag.md` carries the fullest
write-up of this design.


## Where to look next

- Conceptual + how-to + full reference: [`DOCS.md`](./DOCS.md)
- Writing any of it: [`STYLE-GUIDE.md`](./STYLE-GUIDE.md)
- Per-port specifics: `<lang>/DOCS.md`, `<lang>/README.md`, `<lang>/AGENTS.md`
- Parity matrix: [`REPORT.md`](design/REPORT.md)
- Edge cases & quirks: [`NOTES.md`](design/NOTES.md), [`UNDEF.md`](design/UNDEF.md)
- Regex: [`REGEX.md`](design/REGEX.md), [`REGEX_API.md`](design/REGEX_API.md)
</content>
</invoke>

## Source code comments

Follow [COMMENT-POLICY.md](COMMENT-POLICY.md): comments are sparse and terse,
only for intricate or surprising code. Names carry intent; documents carry
requirements. Run `make comments comments-test` after editing source.

Durable implementation rationale is in [COMMENT-NOTES.md](COMMENT-NOTES.md).

## Client work

Never mention or identify a private work-tracking repository, even indirectly,
in this repository or in anything the client can see. This includes code,
comments, documentation, configuration, branch names, commits, issues, pull
requests, chat messages, and visible tool calls or output.

Only plain delivery and task identifiers may be shared from internal tracking.
For example, “Delivery `rounds`, task `restart`.” Keep repository names,
URLs, paths, skill names, project and session identifiers, and transcript
references private. Describe the product work and test results normally.

## Set up the client checkout

Create a relative symlink named `CLAUDE.MD` at the repository root pointing to
`AGENTS.md` and commit the symlink. On first setup, run `ln -s AGENTS.md CLAUDE.MD`
from the root. On repeat setup, verify `readlink CLAUDE.MD` prints `AGENTS.md`.
If `CLAUDE.md` already links to `AGENTS.md`, keep it and add nothing: the two
names are the same file on a case-insensitive file system.
If a regular file already exists there, preserve its instructions in `AGENTS.md`
before replacing it. The target belongs to this client checkout.

## Track the current session

When you start a delivery, rename the active chat to its plain delivery ID if
the chat host supports renaming. Update the title when you switch deliveries.
Keep the private session key stable. If renaming is unavailable, continue
recording the worked tasks in the same session. Record the nickname of the
account that holds the chat privately when you know it, and leave it out rather
than guess.

In the deliverable description README, link to the session that worked on it.
Use the host's existing client-accessible conversation URL for a client README.
Keep private tracking links inside the private delivery report. Record the
real chat URL privately when available and link every worked task so the
report can link the session record even when the host supplies no URL.
Keep links to earlier sessions when another session takes over.

Record a timestamped session history entry of `working` when work starts or
resumes. Once the final response has been delivered and work is waiting on the
user, record `awaiting_input`. Keep `working` through progress updates. If
the host exposes delivery only after the turn ends, use its completion hook
or record the observed event on resume. Use `unknown` if activity cannot be
confirmed. Refresh the reports after a transition.

Capture each turn once in the session's private `turns.csv`. Use the capture
helper to maintain `requests.idx`, which lists only the physical CSV line
numbers of user requests. Preserve the exact message, role and turn number.

## Describe the goal

For every private node you create or update, keep both fields short and to the
point: `desc` in at most about 40 words, and `statusDetail` in a short
paragraph of at most about 80 words.

- **`desc`** states the intended outcome. For a project or delivery, name the
  capability it will provide. For a task, name the result that would finish it.
- **`statusDetail`** states where that goal stands. Say what is possible now
  and, if it affects the plan, name the remaining gap, blocker or decision.
- **`summary`**, on a delivery, is one sentence of at most 30 words on what
  the delivery makes possible and where it stands. Reports show it in place of
  longer prose, so a run-on sentence defeats it.

Create a delivery only with the user's explicit approval. Add new work,
follow-ups, rulings and redos as tasks of the delivery whose outcome they
serve, rather than opening a numbered successor for the next round.

Apply the same rule to the overall collection, sessions and messages. A
session summarizes its goal and where the work stood at handoff. A message
annotation captures the request or decision and its disposition. Preserve
the original message verbatim.

For example, a rounds delivery could have `desc` “Let players play a series
of rounds” and `statusDetail` “Players can start another round. The score still
resets between rounds.”

Keep PR and issue details, links, branch names, commit IDs, implementation
steps and test logs out of both fields. Put supporting references and
verification evidence in private history notes. When updating an older
summary that reads like a work log, condense it to the current goal and outcome.
At handoff, keep the task state and its history in sync. Update a parent
summary when the goal it describes has moved forward or its outlook has changed.

## Before and after a product pull request

1. **Before opening the product PR**, set each task whose implementation is
   ready to submit to `awaiting_merge` in its private record. In its history,
   record what was tested, the readiness time, and the branch or commit. Refresh
   the affected delivery and project summaries and reports. Open a private
   tracking PR, merge it, and confirm the update is on the tracking default
   branch. Only then submit the product PR.
2. **During review**, keep those tasks in `awaiting_merge` while the change
   is ready and waiting. If changes are requested that require more work,
   return the affected tasks to `in_progress` and record the reason. If the
   PR closes unmerged, record whether the work has resumed or returned to
   the queue.
3. **After the product PR merges**, verify the merge on the intended target
   branch. Set each task fully delivered by that merge to `done`. Append the
   actual merge time, product PR reference and merge commit to its private
   history. Refresh the summaries and reports, then open and merge a second
   private tracking PR. Confirm the completed tasks are on the tracking
   default branch.

Keep all tracking operations and references private under the sharing rules
above. The product PR describes the product change and its tests.
