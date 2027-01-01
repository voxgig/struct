# Struct for F# — the full guide

> A **port**. The canonical behaviour is defined in TypeScript
> ([`../typescript/`](../typescript/)); this F# port is held to the same
> shared corpus. This guide is the in-depth companion to
> [`README.md`](./README.md) (the quick-start + signature reference) and the
> language-neutral [`../DOCS.md`](../DOCS.md).

Four parts, each with a different job:

- **[Tutorial](#1-tutorial)** — install and learn the whole API hands-on.
- **[How-to guides](#2-how-to-guides)** — recipes for specific tasks.
- **[Reference](#3-reference)** — signatures live in
  [`README.md`](./README.md#function-reference); this section adds the exact
  F# semantics and types.
- **[Explanation](#4-explanation--port-specifics)** — the model, the port's
  role, and F#-specific behaviour.

Then: [Build, test, extend](#build-test-and-extend).

---

## 1. Tutorial

### Install

Work from a clone of the monorepo (there is no published NuGet package). The
whole port is one source file, so F# Interactive can load it without a
project:

```bash
cd fsharp
dotnet fsi --load:src/Struct.fs
```

At its prompt, open the namespace and the functions. Interactive reads an
entry up to a `;;`, which these pages leave out:

```fsharp
open Voxgig.Struct
open type Voxgig.Struct.StructUtils
```

### Your first program

Data is JSON-shaped: `jm` builds a map from keys and values in turn, and
`jt` a list. Let us merge a program's defaults with what its user has set:

```fsharp
let config =
    merge (
        jt (
            jm ("db", jm ("host", "localhost", "port", 5432), "debug", false),
            jm ("db", jm ("host", "db.internal"), "debug", true)
        )
    )
// {db:{host:db.internal,port:5432},debug:true}

getpath (config, "db.host")   // "db.internal"
getpath (config, "db.port")   // 5432
```

The port survived, because maps merge key by key. A path that leads nowhere
is no error, and you can name what to use in its place:

```fsharp
getpath (config, "db.timeout")                     // null
getprop (getpath (config, "db"), "timeout", 30)   // 30
```

### Reshape data

A spec looks like the result that you want. A text in backticks names the
value to put there:

```fsharp
let person = jm ("user", jm ("first", "Ada", "last", "Lovelace"), "age", 36)

transform (person, jm ("name", "`user.first` `user.last`", "years", "`age`"))
// {name:Ada Lovelace,years:36}
```

### Check data

`validate` reads a spec the same way, with a type in place of each value:

```fsharp
let shape = jm ("name", "`$STRING`", "age", "`$INTEGER`")

validate (jm ("name", "Ada", "age", 36), shape)   // {age:36,name:Ada}

validate (jm ("name", "Ada", "age", "old"), shape)
// raises StructError: Expected field age to be integer, but found string: old.
```

### Visit every value

`walk` calls a function on the way down, on the way up, or both, and puts
what it gives in the value's place:

```fsharp
walk (jm ("a", null, "b", jt (1, null)), after = (fun _ value _ _ -> if isNull value then box "none" else value))
// {a:none,b:[1,none]}
```

### Pick records

`select` gives the children that match a query, each with its key:

```fsharp
select (jm ("a", jm ("name", "Alice", "age", 30), "b", jm ("name", "Bob", "age", 25)), jm ("age", 30))
// [{$KEY:a,age:30,name:Alice}]
```

That is the core of it. The
[language-neutral tour](../DOCS.md#1-tutorial-a-guided-tour) takes the same
steps more slowly.

---

## 2. How-to guides

### Read JSON into maps and lists

The library works on values and has no parser. .NET has one, and this
function turns what it reads into maps and lists:

```fsharp
open System.Collections.Generic
open System.Text.Json

let rec value (element: JsonElement) : obj =
    match element.ValueKind with
    | JsonValueKind.Object ->
        let map = Dictionary<string, obj>()

        for entry in element.EnumerateObject() do
            map[entry.Name] <- value entry.Value

        map
    | JsonValueKind.Array -> List<obj>(Seq.map value (element.EnumerateArray()))
    | JsonValueKind.String -> element.GetString()
    | JsonValueKind.Number ->
        match element.TryGetInt64() with
        | true, whole -> whole
        | _ -> element.GetDouble()
    | JsonValueKind.True -> true
    | JsonValueKind.False -> false
    | _ -> null

let parsed = value (JsonDocument.Parse("""{"user":{"name":"Ada"},"scores":[1,2.5]}""").RootElement)

getpath (parsed, "scores.1")   // 2.5
```

`jsonify` is the way back.

### Build a list from an F# sequence

An F# list, array or `Map` is no node, so `jt names` is a list that holds
one F# list. Give `jt` the items as an array of `obj`:

```fsharp
let names = [ "Ada"; "Grace" ]

jt [| for name in names -> box name |]   // [Ada,Grace]
```

### Collect all validation errors instead of raising

`validate` raises what it finds unless the options have a list for it:

```fsharp
let errs = List<obj>()
let spec = jm ("id", "`$INTEGER`", "tags", jt ("`$CHILD`", "`$STRING`"))

validate (jm ("id", "x", "tags", jt ("a", 1)), spec, Injection(Errs = errs)) |> ignore

errs[0]   // "Expected field id to be integer, but found string: x."
errs[1]   // "Expected field tags.1 to be string, but found integer: 1."
```

`transform` takes the same option.

### Run your own function in a transform

`$APPLY` takes the function itself, then the spec of its argument:

```fsharp
let total (scores: obj) : int = items scores |> Array.sumBy (fun (_, score) -> unbox score)

transform (jm ("scores", jt (1, 2, 3)), jm ("total", jt ("`$APPLY`", box total, "`scores`")))
// {total:6}
```

`box` is there because F# turns most values into an `obj` by itself, and a
function not. The function also gets the store and the state, if it takes
more than one argument.

### Write a command of your own

A command is an `Injector`, and `Extra` holds it under its name, which is a
`$` and capital letters:

```fsharp
let upper: Injector =
    fun inj _ _ _ ->
        let value = getprop (inj.DParent, inj.Key)
        (string value).ToUpperInvariant()

transform (jm ("name", "Ada", "age", 36), jm ("name", "`$UPPER`"), Injection(Extra = jm ("$UPPER", box upper)))
// {name:ADA}
```

`inj.DParent` is the node of the data at the place of the spec that is being
read, and `inj.Key` the key there. A command that gives `NONE` leaves its
key out. To take arguments from a list, as `$EACH` does, start from
`injectorArgs` and `checkPlacement`.

### Apply a spec to each item

`$EACH` stands first in a list, before the path of the items and the spec of
each:

<!-- example: transform/each#basic -->
```fsharp
transform (
    jm ("v", 1, "a", jt (jm ("q", 13), jm ("q", 23))),
    jm ("x", jm ("y", jt ("`$EACH`", "a", jm ("q", "`$COPY`", "r", "`.q`", "p", "`...v`"))))
)
// {x:{y:[{p:1,q:13,r:13},{p:1,q:23,r:23}]}}
```

<!-- => {"x": {"y": [{"p": 1, "q": 13, "r": 13}, {"p": 1, "q": 23, "r": 23}]}} -->

A command in a place where it cannot work is an error:

<!-- example: transform/apply#badkey -->
```fsharp
transform (jm (), jm ("x", "`$APPLY`"))
// raises StructError: $APPLY: invalid placement in parent map, expected: list.
```

### Keep a path after the visit

Visits at one depth share the array of their path, so copy it to keep it:

```fsharp
let paths = List<string[]>()

let visit: WalkApply =
    fun _ value _ path ->
        paths.Add(Array.copy path)
        value

walk (jm ("a", jm ("b", 1)), before = visit) |> ignore

paths |> Seq.map pathify |> Array.ofSeq   // [|"<root>"; "a"; "a.b"|]
```

### Write a value as text

`jsonify` is for programs, and `stringify` for a log:

<!-- example: minor/jsonify#brace -->
```fsharp
jsonify (jm ("a", 1, "b", jt (2, 3)))
// "{
//   "a": 1,
//   "b": [
//     2,
//     3
//   ]
// }"
```

<!-- => "{\n  \"a\": 1,\n  \"b\": [\n    2,\n    3\n  ]\n}" -->

<!-- example: minor/stringify#brace -->
```fsharp
stringify (jm ("a", 1, "b", jt (2, 3)))   // "{a:1,b:[2,3]}"
```

<!-- => "{a:1,b:[2,3]}" -->

A number as the second argument of `stringify` cuts the text to that
length, where `jsonify` takes its indent.

### Match a pattern that you do not trust

.NET's default engine can take a very long time over a hostile pattern.
Compile one with the engine that cannot, and pass the `Regex`:

```fsharp
open System.Text.RegularExpressions

let pattern = Regex("^(a+)+$", RegexOptions.NonBacktracking)

re_test (pattern, String.replicate 40 "a" + "!")   // false
```

The library compiles the patterns of `$LIKE` and `$MATCH` itself, with the
default engine, so take no such spec from a stranger.

The [language-neutral recipes](../DOCS.md#2-how-to-guides) cover the specs
themselves. Their syntax is the same here, and only the host literals
differ.

---

## 3. Reference

The F# signatures, with an example of each function, are in
[`README.md` → Function reference](./README.md#function-reference).
[`../tools/check_parity.py`](../tools/check_parity.py) compares the public
names with the canonical TypeScript. This section has what the signatures do
not show.

### Values

| Value | F# type | `typename (typify value)` |
|---|---|---|
| map | `Dictionary<string, obj>` | `"map"` |
| list | `List<obj>` | `"list"` |
| string | `string` | `"string"` |
| boolean | `bool` | `"boolean"` |
| whole number | `int`, `int64`, `double` or another number type | `"integer"` |
| number with a fraction | `double`, `single` or `decimal` | `"decimal"` |
| null | `null` | `"null"` |
| no value | `NONE` | `"nil"` |
| function | an F# function or a .NET delegate | `"function"` |
| any other object | its own | `"instance"` |

A subclass of `Dictionary<string, obj>` or `List<obj>` is a map or a list
too. Another dictionary, such as a `SortedDictionary`, is an instance.

A number's type makes no difference: `2`, `2L`, `2.0` and `2m` are one value.
Two numbers of integer types, such as `int64` and `uint64`, are one value only
if all of their digits agree. A number of another type is compared as a
`double`, so past 2^53 it can equal a whole number that is next to it. A
`BigInteger` is no number, and `NaN` reads as no value.

A number that a command makes is an `int64` if it is whole and less than 2^53
in size, and a `double` otherwise.

### Absent values

A function that finds nothing gives `null`. Where you pass an `alt`, it gives
that object in place of an absent value or a stored null, so the answer of
`getprop (node, key, NONE)` is `NONE` exactly where `haskey (node, key)` is
`false`.

`getelem` calls an `alt` that is a function and gives its result. `getprop`
and `getdef` do not.

### Callbacks

| Callback | Takes | `null` as its result | `NONE` as its result |
|---|---|---|---|
| `WalkApply` | key, value, parent, path | a null in the value's place | no value in its place |
| `Injector` | state, value, reference, store | a null at the key | the key goes |
| `Modify` | value, key, parent, state, store | | |

At the top of a `walk`, the key and the parent are `null` and the path is
empty. Where the data holds no value, the value is `NONE`.

A function in a spec or a store is called by reflection, with as many
arguments as it takes. A parameter takes what .NET converts by itself: an
`int` fits one of type `int64`, and not the other way round. For no value, a
parameter of type `obj` gets `NONE`, and one of any other type its default,
such as `null` or `0`.

### The state of a command

These are the members of an `Injection` that a command reads most:

| Member | Holds |
|---|---|
| `Mode` | `M_KEYPRE`, `M_VAL` or `M_KEYPOST`, for the three times a key is read |
| `Key`, `Parent` | the key, and the node of the spec that holds it |
| `Path`, `Nodes` | the keys and the nodes from the top of the spec down to it |
| `Keys`, `KeyI` | the keys of the loop it is in, and the place in them |
| `DParent`, `DPath` | the node of the data at the same place, and its path |
| `Errs`, `Meta` | the list of errors, and the map that every command shares |
| `Prior` | the state one level up |

`SetVal (value)` writes at the key, and `SetVal (value, 2)` in the place of
the node that holds the key. `NONE` removes either. `ToString` gives the
whole state as a text, for a look while you write a command.

### Errors

| Raised | By |
|---|---|
| `StructError` | `transform` and `validate` without `Errs`, a write to a condensed structure, and a `$AND` or `$OR` query without a list |
| `RegexParseException` | every `re_` function given a pattern that .NET cannot read |
| `ArgumentException` | `re_compile` given an unknown flag, and a function in a spec given a value that its parameter does not take |
| `InsufficientExecutionStackException` | a value nested too deeply for the stack |

`jsonify` and `stringify` raise nothing. They give `__JSONIFY_FAILED__` and
`__STRINGIFY_FAILED__` for a value that cannot be written, such as one that
holds itself.

---

## 4. Explanation & port specifics

### This is a port, not the canonical

Behaviour is defined by the canonical TypeScript and pinned by the shared
corpus in [`../build/test/`](../build/test/). Practically:

- A behaviour question is answered by reading
  [`../typescript/src/StructUtility.ts`](../typescript/src/StructUtility.ts)
  and the corpus, not by reading this port in isolation.
- A change to canonical behaviour starts in TypeScript, then flows to the
  corpus and out to every port including this one.

### Static members rather than functions

F# has functions in modules, and a library for F# alone would use them. They
can be neither overloaded nor given optional arguments, and half of this API
has one or the other. So the functions are static members of one type, which
`open type` lets you call by their bare names. The cost is that a member
takes its arguments in parentheses and cannot be applied to a part of them.

### No value, null, and `NONE`

A single `null` cannot say both "null" and "absent". The
[Group A/B rule](../DOCS.md#null-versus-absent-group-ab) needs the two apart,
so the library holds an object, `NONE`, where TypeScript has no value. The
public functions turn it into `null` on the way out, because an F# program
tests for that, and keep it where you named it yourself as an `alt`.

Commands and visits see it as it is. They stand inside the library, where
"the data has a null here" and "the data has nothing here" are two answers.

### Reference-stable containers

`walk`, `merge`, `inject` and `setpath` change nodes in place, and a change
through one reference has to show through every other. `Dictionary` and `List`
are reference types, so this port needs no wrapper around a list, as the Go
and Rust ports do.

A `Dictionary` keeps the order of insertion until a key is removed, and then
fills the gap with the next one. Only `jsonify` shows that order, since
everything else sorts the keys.

### Where this port differs

| Where | TypeScript | F# |
|---|---|---|
| `jsonify`, keys such as `"10"` | first, by their number | where they were inserted |
| `stringify`, keys such as `"10"` | first, by their number | sorted with the rest as text |
| `size` of a number past 2^31 | the number | the last `int` on that side |
| `upper` in `$FORMAT`, for `"ß"` | `"SS"` | `"ß"` |
| `$AND` in a query, without a list | a `TypeError` | a `StructError` |
| `$` in a pattern | the end of the text | also before a last newline |

[`../design/NOTES.md`](../design/NOTES.md) lists where the other ports
differ.

### Regex

The six `re_` functions wrap .NET's own engine, which reads more than the
**RE2 subset**: backreferences and lookaround work here and do not port. It
backtracks, so this port stands with the ECMA, PCRE, and Java ones on both
sharp edges, catastrophic backtracking and a zero-width `re_replace`. The
[README](./README.md#regex) shows them, and
[`REGEX_PATHOLOGICAL.md`](../design/REGEX_PATHOLOGICAL.md) compares the
engines.

`$LIKE` and `$MATCH` match with this engine too, and no options. A pattern
there means what it means to .NET, and either one reports a pattern that .NET
refuses as an invalid pattern.

### Very deep values

A stack overflow ends a .NET program, whatever its handlers say. Each
function that calls itself asks for room on the stack first, so a value
nested some thousands of levels deep raises an exception instead.

---

## Build, test, and extend

From [`Makefile`](./Makefile) (the .NET SDK must be on PATH):

```bash
cd fsharp
make build                # the library alone, without the test runner
make test                 # the corpus and the port's own tests
make test ONLY=getpath    # the tests whose name holds that text
make lint                 # build again, with every warning an error
make bench                # the cross-port performance harness
make audit                # fails on a dependency with a known CVE
```

The library's only dependency is `FSharp.Core`, which every F# program has.

The suite is a program of its own, in [`test/`](./test/), and prints a line
for each test. [`test/Corpus.fs`](./test/Corpus.fs) runs the corpus through
[omni](https://github.com/voxgig/omni), which it finds at `$OMNI_HOME` or
beside this repository. The other files test what JSON cannot hold.

**To change behaviour:** this port follows the canonical TypeScript. Fix a
disagreement by matching [`src/Struct.fs`](./src/Struct.fs) to the canonical
and the corpus — do not edit the corpus. A genuine canonical change starts in
TypeScript, then propagates here; re-run `make test` and
`python3 ../tools/check_parity.py`. The .NET SDK is pinned to the 8.0 line in
[`global.json`](./global.json).
