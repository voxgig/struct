# Struct for F#

> F# / .NET port of the canonical TypeScript implementation.
>
> **Status: complete.** Every canonical function is here under its own
> name, with the 15 type bit-flags, the 3 mode constants (`M_KEYPRE`,
> `M_KEYPOST`, `M_VAL`), the `SKIP` and `DELETE` sentinels, 11 transform
> commands, 26 validate checkers, and the select operators.
>
> It passes every entry of the shared corpus. Its suite in
> [`test/`](./test/) also covers what JSON cannot hold: functions, class
> instances, other cultures, and very deep values.

For motivation, language-neutral concepts, and the cross-language
parity matrix, see the [top-level README](../README.md).


## Install

Inside the monorepo:

```bash
cd fsharp
make build
```

- Project: [`src/Struct.fsproj`](./src/Struct.fsproj), targeting `net8.0`.
- Namespace: `Voxgig.Struct`.
- Type: `StructUtils` (all functions are static members).

There is no published NuGet package. Refer to the project from your own, or
compile its one source file into it:

```xml
<Compile Include="path/to/struct/fsharp/src/Struct.fs" />
```


## Quick start

```fsharp
open Voxgig.Struct
open type Voxgig.Struct.StructUtils

let store =
    jm (
        "db", jm ("host", "localhost"),
        "user", jm ("first", "Ada", "last", "Lovelace"),
        "age", 36
    )

let host = getpath (store, "db.host")   // "localhost"

let named = transform (store, jm ("name", "`user.first`", "surname", "`user.last`", "years", "`age`"))
// {name:Ada,surname:Lovelace,years:36}

let person = validate (named, jm ("name", "`$STRING`", "surname", "`$STRING`", "years", "`$INTEGER`"))
// {name:Ada,surname:Lovelace,years:36}
```

A comment on these pages shows a node as `stringify` writes it, so `{a:1}`
is a map and `[1,2]` a list.


## Naming convention

The names are the canonical ones, in lower case as TypeScript has them.
They are static members that take their arguments in parentheses, so you can
leave an optional one out or give it by name:

```fsharp
jsonify (jm ("a", 1), indent = 0)   // "{"a":1}"
```

`open type Voxgig.Struct.StructUtils` lets you call them without the type's
name. Without it, `StructUtils.jsonify` is the same function.


## Function reference

Source: [`src/Struct.fs`](./src/Struct.fs).

### Predicates

```fsharp
isnode: value: obj -> bool
ismap: value: obj -> bool
islist: value: obj -> bool
iskey: key: obj -> bool
isempty: value: obj -> bool
isfunc: value: obj -> bool
```

<!-- example: minor/isnode#map -->
```fsharp
isnode (jm ("a", 1))   // true
```

<!-- => true -->

<!-- example: minor/ismap#map -->
```fsharp
ismap (jm ("a", 1))   // true
```

<!-- => true -->

<!-- example: minor/islist#list -->
```fsharp
islist (jt (1, 2))   // true
```

<!-- => true -->

<!-- example: minor/iskey#str -->
```fsharp
iskey "name"   // true
```

<!-- => true -->

<!-- example: minor/isempty#empty -->
```fsharp
isempty (jt ())   // true
```

<!-- => true -->

### Type inspection

```fsharp
typify: value: obj -> int
typename: kind: int -> string
```

`typify` gives a bit-field, here `T_scalar ||| T_number ||| T_integer`:

<!-- example: minor/typify#int -->
```fsharp
typify 1   // 201326720
```

<!-- => 201326720 -->

<!-- example: minor/typename#map -->
```fsharp
typename 8192   // "map"
```

<!-- => "map" -->

```fsharp
typename (typify "hi")   // "string"
```

### Size, slice, pad

```fsharp
size: value: obj -> int
slice: value: obj * ?start: int * ?stop: int * ?mutate: bool -> obj
pad: value: obj * ?padding: int * ?padchar: string -> string
```

<!-- example: minor/size#three -->
```fsharp
size (jt (1, 2, 3))   // 3
```

<!-- => 3 -->

`slice` keeps what stands from `start` to below `stop`, and a negative
`start` drops that many from the end:

<!-- example: minor/slice#mid -->
```fsharp
slice (jt (1, 2, 3, 4, 5), 1, 4)   // [2,3,4]
```

<!-- => [2, 3, 4] -->

<!-- example: minor/slice#strhead -->
```fsharp
slice ("abcdef", -3)   // "abc"
```

<!-- => "abc" -->

<!-- example: minor/pad#right -->
```fsharp
pad ("a", 3)   // "a  "
```

<!-- => "a  " -->

### Property access

```fsharp
getprop: value: obj * key: obj * ?alt: obj -> obj
setprop: parent: obj * key: obj * value: obj -> obj
delprop: parent: obj * key: obj -> obj
getelem: value: obj * key: obj * ?alt: obj -> obj
getdef: value: obj * alt: obj -> obj
haskey: value: obj * key: obj -> bool
keysof: value: obj -> string[]
items: value: obj -> (string * obj)[]
items: value: obj * apply: (string * obj -> 'T) -> 'T[]
strkey: key: obj -> string
```

<!-- example: minor/getprop#hit -->
```fsharp
getprop (jm ("x", 1), "x")   // 1
```

<!-- => 1 -->

<!-- example: minor/setprop#set -->
```fsharp
setprop (jm ("a", 1), "b", 2)   // {a:1,b:2}
```

<!-- => {"a": 1, "b": 2} -->

<!-- example: minor/delprop#del -->
```fsharp
delprop (jm ("a", 1, "b", 2), "a")   // {b:2}
```

<!-- => {"b": 2} -->

<!-- example: minor/getelem#neg -->
```fsharp
getelem (jt (10, 20, 30), -1)   // 30
```

<!-- => 30 -->

<!-- example: minor/haskey#hit -->
```fsharp
haskey (jm ("a", 1), "a")   // true
```

<!-- => true -->

<!-- example: minor/keysof#sorted -->
```fsharp
keysof (jm ("b", 4, "a", 5))   // [|"a"; "b"|]
```

<!-- => ["a", "b"] -->

<!-- example: minor/items#map -->
```fsharp
items (jm ("a", 1, "b", 2))   // [|("a", 1); ("b", 2)|]
```

<!-- => [["a", 1], ["b", 2]] -->

<!-- example: minor/strkey#num -->
```fsharp
strkey 2.2   // "2"
```

<!-- => "2" -->

### Path operations

```fsharp
getpath: store: obj * path: obj * ?injdef: Injection -> obj
setpath: store: obj * path: obj * value: obj * ?injdef: Injection -> obj
pathify: value: obj * ?startin: int * ?endin: int -> string
```

A path is a string with dots, a number, or a list or array of strings and
numbers:

<!-- example: getpath/basic#deep -->
```fsharp
getpath (jm ("a", jm ("b", jm ("c", 42))), "a.b.c")   // 42
```

<!-- => 42 -->

`setpath` changes the store in place and gives the node that now holds the
value:

<!-- example: minor/setpath#nested -->
```fsharp
setpath (jm ("a", 1, "b", 2), "b", 22)   // {a:1,b:22}
```

<!-- => {"a": 1, "b": 22} -->

<!-- example: minor/pathify#parts -->
```fsharp
pathify (jt ("a", "b", "c"))   // "a.b.c"
```

<!-- => "a.b.c" -->

### Tree operations

```fsharp
walk: value: obj * ?before: WalkApply * ?after: WalkApply * ?maxdepth: int -> obj
merge: value: obj * ?maxdepth: int -> obj
clone: value: obj -> obj
flatten: list: obj * ?depth: int -> obj
filter: value: obj * check: (string * obj -> bool) -> List<obj>

type WalkApply = string -> obj -> obj -> string[] -> obj
```

A `WalkApply` gets the key, the value, its parent and the path, and gives
the value to put there. Of the values that `merge` takes, a later one wins,
maps merge by key and lists by index:

<!-- example: merge#basic -->
```fsharp
merge (
    jt (
        jm ("a", 1, "b", 2, "k", jt (10, 20), "x", jm ("y", 5, "z", 6)),
        jm ("b", 3, "d", 4, "e", 8, "k", jt 11, "x", jm ("y", 7))
    )
)
// {a:1,b:3,d:4,e:8,k:[11,20],x:{y:7,z:6}}
```

<!-- => {"a": 1, "b": 3, "d": 4, "e": 8, "k": [11, 20], "x": {"y": 7, "z": 6}} -->

<!-- example: minor/clone#deep -->
```fsharp
clone (jm ("a", jm ("b", jt (1, 2))))   // {a:{b:[1,2]}}
```

<!-- => {"a": {"b": [1, 2]}} -->

<!-- example: minor/flatten#nested -->
```fsharp
flatten (jt (1, jt (2, jt 3)))   // [1,2,[3]]
```

<!-- => [1, 2, [3]] -->

`filter` checks each key and value, and gives the **values** that pass:

<!-- example: minor/filter#gt3 -->
```fsharp
filter (jt (1, 2, 3, 4, 5), fun (_, value) -> 3 < unbox value)   // [4,5]
```

<!-- => [4, 5] -->

### String / URL / JSON

```fsharp
escre: text: string -> string
escurl: text: string -> string
join: list: obj * ?sep: string * ?url: bool -> string
jsonify: value: obj * ?indent: int * ?offset: int -> string
stringify: value: obj * ?maxlen: int * ?pretty: bool -> string
```

<!-- example: minor/escre#dots -->
```fsharp
escre "a.b+c"   // "a\.b\+c"
```

<!-- => "a\\.b\\+c" -->

<!-- example: minor/escurl#space -->
```fsharp
escurl "hello world?"   // "hello%20world%3F"
```

<!-- => "hello%20world%3F" -->

<!-- example: minor/join#sep -->
```fsharp
join (jt ("a", "b", "c"), "/")   // "a/b/c"
```

<!-- => "a/b/c" -->

`jsonify` indents by 2 unless you say otherwise:

<!-- example: minor/jsonify#map -->
```fsharp
jsonify (jm ("a", 1))
// "{
//   "a": 1
// }"
```

<!-- => "{\n  \"a\": 1\n}" -->

<!-- example: minor/jsonify#compact -->
```fsharp
jsonify (jm ("a", 1, "b", 2), indent = 0)   // "{"a":1,"b":2}"
```

<!-- => "{\"a\":1,\"b\":2}" -->

`stringify` is for people. It sorts the keys and leaves out the quotes, and
its `maxlen` counts the `...` that stands for what it cuts:

<!-- example: minor/stringify#brace -->
```fsharp
stringify (jm ("a", 1, "b", jt (2, 3)))   // "{a:1,b:[2,3]}"
```

<!-- => "{a:1,b:[2,3]}" -->

<!-- example: minor/stringify#max -->
```fsharp
stringify ("verylongstring", 5)   // "ve..."
```

<!-- => "ve..." -->

### Inject / transform / validate / select

```fsharp
inject: value: obj * store: obj * ?injdef: Injection -> obj
transform: data: obj * spec: obj * ?injdef: Injection -> obj
validate: data: obj * spec: obj * ?injdef: Injection -> obj
select: children: obj * query: obj -> List<obj>
```

<!-- example: inject#basic -->
```fsharp
inject (jm ("x", "`a`", "y", 2), jm ("a", 1))   // {x:1,y:2}
```

<!-- => {"x": 1, "y": 2} -->

<!-- example: validate#shape -->
```fsharp
validate (jm ("name", "Ada", "age", 36), jm ("name", "`$STRING`", "age", "`$INTEGER`"))
// {age:36,name:Ada}
```

<!-- => {"age": 36, "name": "Ada"} -->

<!-- example: select#query -->
```fsharp
select (jm ("a", jm ("name", "Alice", "age", 30), "b", jm ("name", "Bob", "age", 25)), jm ("age", 30))
// [{$KEY:a,age:30,name:Alice}]
```

<!-- => [{"$KEY": "a", "age": 30, "name": "Alice"}] -->

The options go in an `Injection`, each set by its name:

| Option | Type | Use |
|---|---|---|
| `Extra` | `obj` | a map of more values, and of commands under names that start with `$` |
| `Errs` | `List<obj>` | collects the errors; without it, they are raised |
| `Modify` | `Modify` | called for each value after its injection |
| `Handler` | `Injector` | called for each reference in place of the library's own |
| `Meta` | `Dictionary<string, obj>` | passed on to each command as it is |

```fsharp
type Injector = Injection -> obj -> string -> obj -> obj
type Modify = obj -> string -> obj -> Injection -> obj -> unit
```

An `Injector` gets the state, the value, the text of the reference, and the
store, and gives the value to use. A `Modify` gets the value, its key, its
parent, the state, and the store, and changes the parent.

Three more functions help you write a command of your own:

```fsharp
checkPlacement: modes: int * ijname: string * parentTypes: int * inj: Injection -> bool
injectorArgs: argTypes: int[] * args: obj -> obj[]
injectChild: child: obj * store: obj * inj: Injection -> Injection
```

### Condensed structures

```fsharp
condense: value: obj -> obj
expand: cond: obj -> obj
iscondensed: value: obj -> bool
condenseview: cond: obj -> CondenseView
```

A view reads a condensed structure at a path, and takes only the nodes on
the way there:

```fsharp
let view = condenseview (condense (jm ("db", jm ("host", "localhost", "port", 5432))))

view.Get "db.host"      // "localhost"
view.Keys "db"          // [|"host"; "port"|]
view.Has "db.name"      // false
view.At("db").Value()   // {host:localhost,port:5432}
```

`Size` and `Exists` complete it, and so does `Ref`: where `Value` copies,
`Ref` gives one object that every cursor into the structure shares.

### Builders

```fsharp
jm: [<ParamArray>] kv: obj[] -> Dictionary<string, obj>
jt: [<ParamArray>] values: obj[] -> List<obj>
```


## Constants

### Sentinels

```fsharp
SKIP     // emit nothing
DELETE   // remove from parent
NONE     // no value, where null would be JSON null
```

`NONE` is this port's own: see [No value and null](#no-value-and-null).

### Type bit-flags

```
T_any         T_noval       T_boolean    T_decimal
T_integer     T_number      T_string     T_function
T_symbol      T_null        T_list       T_map
T_instance    T_scalar      T_node
```

### Walk / inject phase flags

```
M_KEYPRE   M_KEYPOST   M_VAL
```

`MODENAME` is a dictionary of their names.


## Transform commands

```
$DELETE  $COPY    $KEY     $META    $ANNO
$MERGE   $EACH    $PACK    $REF     $FORMAT  $APPLY
```


## Validate checkers

```
$MAP   $LIST   $STRING   $NUMBER   $INTEGER   $DECIMAL  $BOOLEAN
$NULL  $NIL    $FUNCTION $INSTANCE $ANY       $CHILD    $EXACT
$NOF   $ALL    $LEN      $RANGE    $LIKE      $REST
$KEYS  $MATCH  $CONTAINS $UNIQUE   $IF        $DEFS
```

What each command and checker does is the same in every port, and the
[language-neutral reference](../DOCS.md#3-reference) says it once for all of
them. `$LIKE` and `$MATCH` read a pattern as [.NET does](#regex).


## Notes

### No value and null

The functions give `null` for a JSON null and for an absent value alike.
Inside, the library keeps the two apart, with the object `NONE` for no
value. A command or a `walk` callback gets `NONE` for an absent value, and a
command that returns it removes its key. Pass it yourself where `null` would
be JSON null:

```fsharp
typename (typify null)   // "null"
typename (typify NONE)   // "nil"
```

### The data model

A map is a `Dictionary<string, obj>` and a list a `List<obj>`. An F# `Map`,
list, array, tuple or record is no node to the library, which passes it on
as it is, so build nodes with `jm` and `jt`. A number is a `double`,
`single`, `decimal` or an integer type of up to 64 bits, and `1`, `1L` and
`1.0` are the same number.

### Functions as values

Where a spec or a store holds a function, it can be any F# function or
.NET delegate. It is called with as many arguments as it takes:

```fsharp
transform (jm ("name", "Ada"), jt ("`$APPLY`", box (fun (name: string) -> name.Length), "`name`"))   // 3
```

Give a parameter the type of the value that it gets, or `obj` for any.

### Errors

`transform` and `validate` raise a `StructError`, whose `reason` holds the
text, and so does a write to a condensed structure. What a callback of your
own raises passes through unchanged.

A value nested too deeply for the stack raises .NET's
`InsufficientExecutionStackException`, and does not end the program. The two
functions that write text give `__JSONIFY_FAILED__` or
`__STRINGIFY_FAILED__` instead.

### Key order and culture

`keysof`, `items`, `walk` and `stringify` sort the keys by UTF-16 code unit.
`jsonify` writes them in the order the `Dictionary` has them, which is that
of insertion until a key is removed. No result follows the culture the
program runs in.


## Regex

Uniform six-function regex API (see
[`REGEX_API.md`](../design/REGEX_API.md)). The F# port wraps .NET's
`System.Text.RegularExpressions.Regex`.

### API

| Function | Gives |
|---|---|
| `re_compile (pattern, ?flags)` | a `Regex`, where the flags are `i`, `m` and `s` |
| `re_test (pattern, text)` | `bool` |
| `re_find (pattern, text)` | the first match as `string[]` of the whole and each group, or `null` |
| `re_find_all (pattern, text)` | `string[][]` |
| `re_replace (pattern, text, replacement)` | `string`, for a replacement text or a function of the match |
| `re_escape text` | `string` |

A pattern is a `string` or a compiled `Regex`:

```fsharp
let word = re_compile ("^[a-z]+", "i")

re_find (word, "Ada Lovelace")                             // [|"Ada"|]
re_replace ("[0-9]+", "a1b22", fun found -> "<" + found[0] + ">")   // "a<1>b<22>"
```

### Dialect

Patterns must stay inside the **RE2 subset** documented in
[`REGEX.md`](../design/REGEX.md). .NET also has backreferences and
lookaround, and a pattern that uses them does not port.

### Sharp edges

- **Catastrophic backtracking.** The engine of .NET backtracks: the discovery
  panel reports P1 (`^(a+)+$` over 22 repetitions of `a`, then `!`) in
  ~280 ms here. Compile a pattern you do not trust with
  the option `NonBacktracking`, and pass the `Regex`.
- **Zero-width `re_replace`.** `re_replace ("a*", "abc", "X")` gives
  `"XXbXcX"`, as the ECMA, PCRE and Java engines do. Go's RE2 gives
  `"XbXcX"`.
- **`$` matches before a last newline.** In .NET, `^a$` finds `"a\n"` and
  `^a\z` does not.

See [`REGEX_PATHOLOGICAL.md`](../design/REGEX_PATHOLOGICAL.md) for the
cross-port pathological-input panel.


## Build and test

```bash
cd fsharp
make build
make test
```

The suite reads the corpus from [`../build/test/`](../build/test/) through
the [omni](https://github.com/voxgig/omni) runner. Set `OMNI_HOME` to its
checkout, or put that beside this repository.

The [full guide](./DOCS.md) has a tutorial, recipes and the F# details.
