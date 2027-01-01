/// What the corpus cannot hold of the small functions: identity, functions,
/// .NET's number types and the surface's own forms.
module Voxgig.Struct.Test.Minor

open System
open System.Collections.Generic
open System.Numerics
open System.Threading
open Voxgig.Struct
open Voxgig.Struct.Test.Suite
open type Voxgig.Struct.StructUtils

/// A class instance: struct neither copies one nor looks inside it.
type private Bar() =
    member val X = 1 with get, set

let private copies () : unit =
    testcase "clone-keeps-functions-and-instances" (fun () ->
        let fn = box (fun () -> null: obj)
        let bar = box (Bar())
        let source = jm ("a", fn, "b", bar, "c", jt (1, fn))
        let copy = clone source
        check (not (obj.ReferenceEquals(source, copy))) "the map is the same one"
        check (obj.ReferenceEquals(fn, getpath (copy, "a"))) "the function is another one"
        check (obj.ReferenceEquals(bar, getpath (copy, "b"))) "the instance is another one"
        check (obj.ReferenceEquals(fn, getpath (copy, "c.1"))) "the function in the list is another one"
        check (not (obj.ReferenceEquals(source["c"], getpath (copy, "c")))) "the list is the same one")

    testcase "clone-leaves-reference-texts" (fun () ->
        let source = jm ("a", "`$REF:0`", "b", jt ("`$REF:0`", "`$REF:9`"), "`$REF:0`", 1)
        same source (clone source))

    testcase "clone-holds-only-json" (fun () ->
        same (jm ("a", null, "b", jt (null, null, 1))) (clone (amap [ "a", nan; "b", jt (infinity, NONE, 1); "c", NONE ]))
        check (Seq.forall isNull (clone (List<obj>([ NONE ])) :?> List<obj>)) "a list keeps NONE"
        same NONE (clone NONE))

let private texts () : unit =
    testcase "stringify-edge" (fun () ->
        let fn = box (fun () -> 1)
        let cycle = jm ()
        cycle["a"] <- cycle
        same "__STRINGIFY_FAILED__" (stringify cycle)
        same "__JSONIFY_FAILED__" (jsonify cycle)
        same "<function>" (stringify fn)
        same "{a:<function>,b:1}" (stringify (jm ("b", 1, "a", fn)))
        same "[<function>,{c:<function>}]" (stringify (jt (fn, jm ("c", fn))))
        same "" (stringify NONE)
        same [ "{`$SKIP`:true}"; "{`$DELETE`:true}" ] [ stringify SKIP; stringify DELETE ]
        same "null" (stringify null)

        for most, text in [ 0, "..."; 3, "..."; 4, "a..."; 6, "abcdef" ] do
            same text (stringify ("abcdef", most))

        for value, text in
            [ box (jm ("a", jt 9)), "{118ma118m:213m[213m9213m]118m}"
              "{}x", "{118m}81mx" ] do
            let colours = text.Replace("81m", "\x1b[38;5;81m").Replace("118m", "\x1b[38;5;118m").Replace("213m", "\x1b[38;5;213m")
            same ("\x1b[38;5;81m\x1b[38;5;118m" + colours + "\x1b[0m") (stringify (value, pretty = true)))

    testcase "a-node-can-be-in-two-places" (fun () ->
        let shared = jm ("a", 1)
        same "[{\"a\":1},{\"a\":1}]" (jsonify (jt (shared, shared), 0))
        same "{x:{a:1},y:[{a:1}]}" (stringify (jm ("x", shared, "y", jt shared))))

    testcase "jsonify-edge" (fun () ->
        let fn = box (fun () -> 1)
        same "null" (jsonify fn)
        same "{\"b\":1}" (jsonify (jm ("a", fn, "b", 1), 0))
        same "[null]" (jsonify (jt fn, 0))

        for n in [ nan; infinity; -infinity ] do
            same "null" (jsonify n)
            same "[1,null]" (jsonify (jt (1, n), 0))

        same "{\n    \"a\": 1\n  }" (jsonify (jm ("a", 1), offset = 2)))

    testcase "jsonify-escapes-only-half-a-pair" (fun () ->
        // In a literal the compiler would put U+FFFD in the place of half a pair.
        let high, low = string (char 0xD83D), string (char 0xDE00)

        for text, quoted in
            [ "a b", "a b"
              high + low, high + low
              high, "\\ud83d"
              low + high, "\\ude00\\ud83d"
              high + "x", "\\ud83dx"
              "x" + low, "x\\ude00" ] do
            same ("\"" + quoted + "\"") (jsonify text))

    testcase "number-text-in-any-culture" (fun () ->
        cultures (fun () ->
            for value, text in
                [ box 2.5, "2.5"; -2.5m, "-2.5"; 0.1f, "0.1"; 1e-7, "1e-7"; 1e21, "1e+21"; 1e15, "1000000000000000"
                  -997136168279649383.6509016755m, "-997136168279649400"
                  -3L, "-3"; 9007199254740993L, "9007199254740993"; UInt64.MaxValue, "18446744073709551615" ] do
                same text (stringify value)
                same text (jsonify value)))

    testcase "a-key-and-its-text-in-any-culture" (fun () ->
        cultures (fun () ->
            for key in [ box -1; "-1" ] do
                same 2 (getelem (jt (1, 2), key))
                same 5 (getprop (jm ("-1", 5), key))
                same "-1" (strkey key)

            let map = jm ("b", 1, "y", 2, "A", 3, "a", 4, "\u00e9", 5, "-1", 6, "#", 7)
            same [ "#"; "-1"; "A"; "a"; "b"; "y"; "\u00e9" ] (keysof map)
            same "{#:7,-1:6,A:3,a:4,b:1,y:2,\u00e9:5}" (stringify map)))

let private keys () : unit =
    testcase "a-key-and-a-path-part-keep-the-value" (fun () ->
        for key, text in
            [ box 9007199254740993L, "9007199254740993"
              1e19, "10000000000000000000"
              -1e19, "-10000000000000000000"
              -2.5, "-3"
              -0.0, "0"
              infinity, "Infinity"
              nan, "" ] do
            same text (strkey key)

        same "a.9007199254740993.10000000000000000000.-3" (pathify (jt ("a", 9007199254740993L, 1e19, -2.5))))

    testcase "any-number-type-is-a-key" (fun () ->
        for key in [ box 1; 1L; 1.0; 1.0f; 1m; 1uy; 1s; 1u; 1UL; "1" ] do
            same "b" (getprop (jt ("a", "b"), key))
            same "b" (getprop (jm ("1", "b"), key))
            same (jt ("a", "c")) (setprop (jt ("a", "b"), key, "c"))
            same (jt "a") (delprop (jt ("a", "b"), key)))

    testcase "a-list-changes-in-place" (fun () ->
        let list = jt ("a", "b", "c")

        for key, item in [ box 9, "d"; -1, "z"; "99999999999999999999", "e"; "-99999999999999999999", "y" ] do
            check (obj.ReferenceEquals(list, setprop (list, key, item))) "setprop gave another list"

        check (obj.ReferenceEquals(list, delprop (list, "1"))) "delprop gave another list"
        check (obj.ReferenceEquals(list, slice (list, 1, mutate = true))) "slice gave another list"
        same (jt ("a", "b", "c", "d", "e")) list
        same (jt "a") (slice (list, 0, 1))
        same (jt ("a", "b", "c", "d", "e")) list)

    testcase "a-missing-value-and-its-alternative" (fun () ->
        let map = jm ("a", null, "b", 1)

        for key in [ "a"; "c" ] do
            check (isNull (getprop (map, key))) "not null"
            check (isNull (getprop (map, key, null))) "not null"
            check (obj.ReferenceEquals(NONE, getprop (map, key, NONE))) "not NONE"
            same 2 (getprop (map, key, 2))
            same 2 (getdef (getprop (map, key), 2))

        check (isNull (getelem (jt (), 0))) "not null"
        check (obj.ReferenceEquals(NONE, getelem (jt (), 0, NONE))) "not NONE"
        same 2 (getelem (jt (), 1, box (fun () -> 2)))
        same 2 (getelem (jt (), 1, Func<int>(fun () -> 2)))
        same 3 (getelem (jt (1, 3), -1, box (fun () -> 2)))

        // With no list or no key to look for, the function itself comes back.
        let fn = box (fun () -> 2)
        check (obj.ReferenceEquals(fn, getelem (NONE, 0, fn))) "it was called"
        check (obj.ReferenceEquals(fn, getelem (jt 1, NONE, fn))) "it was called")

    testcase "setpath-deletes" (fun () ->
        let store = jm ("y", jm ("z", 1, "q", 2))
        same (jm ("z", 1)) (setpath (store, "y.q", DELETE))
        same (jm ("y", jm ("z", 1))) store)

    testcase "a-path-is-a-text-or-names-or-keys" (fun () ->
        let store = jm ("a", jt (1, jm ("b", 2)))

        let names = [ "a"; "1"; "b" ]

        for path in [ box "a.1.b"; names; Array.ofList names; List<string> names; jt ("a", 1, "b") ] do
            same 2 (getpath (store, path))
            same (if path :? string then "a1b" else "a.1.b") (pathify path)
            same 2 (condenseview(condense store).Get path)
            same (jm ("b", 3)) (setpath (clone store, path, 3))

        // Only an injection gives $KEY a meaning.
        same 5 (getpath (jm ("$KEY", 5), "$KEY"))

        // Without a spec or a meta there is nothing to name, which leaves the data here.
        for path in [ "$REF:a$"; "$META:a$" ] do
            same (jt 1) (getpath (jt null, path, Injection(Key = "1", DParent = jt 1)))
            same null (getpath (jm ("a", 5), path, Injection(Key = "1")))
            same null (getpath (null, path, Injection(Key = "1", DParent = jt 1))))

let private kinds () : unit =
    testcase "typify-edge" (fun () ->
        let scalar, node = T_scalar, T_node

        for value, kind in
            [ NONE, T_noval
              nan, T_noval
              null, scalar ||| T_null
              box (fun () -> 1), scalar ||| T_function
              box (Func<int>(fun () -> 1)), scalar ||| T_function
              box (Action ignore), scalar ||| T_function
              BigInteger.One, T_any
              Bar(), node ||| T_instance
              [| 1 |], node ||| T_instance
              true, scalar ||| T_boolean
              "", scalar ||| T_string
              jm (), node ||| T_map
              jt (), node ||| T_list
              infinity, scalar ||| T_number ||| T_decimal ] do
            same kind (typify value)

        for n in [ box 1; 1L; 1.0; 1.0f; 1m; 1uy; 1y; 1s; 1us; 1u; 1UL ] do
            same (scalar ||| T_number ||| T_integer) (typify n)

        for n in [ box 1.5; 1.5f; 1.5m ] do
            same (scalar ||| T_number ||| T_decimal) (typify n)

        same [ "nil"; "integer"; "map"; "node"; "any" ] ([ T_noval; T_integer; T_map; T_node; 0 ] |> List.map typename)
        same "val" MODENAME[M_VAL])

    testcase "isfunc-sees-every-function" (fun () ->
        let add (a: int) (b: int) = a + b

        for fn in [ box add; box (add 1); box (fun (a: obj) (_: obj) -> a); box (Func<int>(fun () -> 1)); box (Action ignore) ] do
            check (isfunc fn) "a function is none"

        for value in [ null; NONE; box "f"; 1; jm (); Bar() ] do
            check (not (isfunc value)) "a value is a function")

    testcase "a-size-stops-at-the-most-an-int-holds" (fun () ->
        same Int32.MaxValue (size 3000000000L)
        same Int32.MinValue (size -1e19)
        same -3 (size -2.5)
        same 0 (size nan))

    testcase "a-number-in-range-comes-back-as-it-is" (fun () ->
        let exactly (want: obj) (got: obj) =
            check (want.Equals got) (string want + " is not " + string got + " or not of its type")

        let high = 9007199254740993L
        exactly high (slice high)
        exactly 9L (slice (high, 0, 10))
        exactly 5.0 (slice (5.0, 0))
        exactly 1e19 (slice (1e19, 0))
        exactly 2.5m (slice (2.5m, 0, 10))
        exactly 1L (slice (-7, 1)))

    testcase "neighbouring-ids-stay-apart" (fun () ->
        let low, high = 9007199254740992L, 9007199254740993L

        for query in [ box high; jm ("`$GT`", low); jt ("`$RANGE`", jm ("gt", low)) ] do
            let found = select (jt (jm ("id", low), jm ("id", high)), jm ("id", query))
            check (1 = found.Count && high.Equals(getpath (found, "0.id"))) (stringify query + " found " + stringify found)

        same (jt (low, high)) (validate (jt (low, high), jt "`$UNIQUE`"))
        let ids = expand (condense (jt (low, high)))
        check (high.Equals(getprop (ids, 1))) "condense changed an id"

        for data in [ box 3; 3L; 3.0; 3.0f; 3m ] do
            for query in [ box 3; 3L; 3.0; 3.0f; 3m ] do
                same 1 (select(jt (jm ("n", data)), jm ("n", query)).Count)

        same 1 (select(jt (jm ("n", 9223372036854776833UL)), jm ("n", 9223372036854777856.0)).Count))

let private nodes () : unit =
    testcase "merge-special" (fun () ->
        let fn = box (fun () -> 1)
        let bar = box (Bar())
        let is (want: obj) (got: obj) = check (obj.ReferenceEquals(want, got)) ("not itself: " + stringify got)
        is fn (merge (jt fn))
        is fn (merge (jt (null, fn)))
        is null (merge (jt null))
        is fn (getpath (merge (jt (jm ("a", jm ("b", fn)))), "a.b"))
        is bar (merge (jt (jm ("x", 10), bar)))
        same (jm ("a", jm ("x", 11))) (merge (jt (jm ("a", bar), jm ("a", jm ("x", 11)))))
        same (jm ("x", 20)) (merge (jt (bar, jm ("x", 20))))
        is bar (getprop (merge (jt (jm ("a", jm ("x", 21)), jm ("a", bar))), "a"))
        same 1 (bar :?> Bar).X

        // A later element keeps its nulls, and none of it is changed.
        let later = jm ("a", jm ("c", null), "d", null, "e", jt null)
        let out = merge (jt (jm ("a", jm ("b", 1), "e", jt (2, 3)), later))
        same (jm ("a", jm ("b", 1, "c", null), "d", null, "e", jt (null, 3))) out
        same (jm ("a", jm ("c", null), "d", null, "e", jt null)) later

        let first = jm ("a", 1)
        same 5 (merge (jt (first, 5), -1))
        same (jm ("a", 1)) first
        same (jt ()) (merge (jt (first, jt ("x", 1)), -1))
        same "{\"a\":1}" (jsonify (first, 0)))

    testcase "walk-edge" (fun () ->
        let paths = List<string>()

        // A node that a visit puts in a value's place is walked as well.
        let widen: WalkApply =
            fun key value parent path ->
                check (isNull key = (0 = path.Length) && isNull key = isNull parent) "only the top has no key"
                paths.Add(pathify path)
                if Object.Equals("n", value) then jm ("x", "a", "y", "b") else value

        same (jt (1, jm ("x", "a", "y", "b"))) (walk (jt (1, "n"), before = widen))
        same [ "<root>"; "0"; "1"; "1.x"; "1.y" ] paths
        same (jm ("a", null)) (walk (jm ("a", 1), after = (fun key value _ _ -> if "a" = key then null else value)))
        same 1 (walk 1))

    testcase "json-builder" (fun () ->
        same "{\n  \"a\": 1\n}" (jsonify (jm ("a", 1)))
        same "[\n  \"b\",\n  2\n]" (jsonify (jt ("b", 2)))
        same "{\"c\":\"C\",\"d\":{\"x\":true},\"e\":[null,false]}" (jsonify (jm ("c", "C", "d", jm ("x", true), "e", jt (null, false)), 0))
        same "{\"f\":true,\"k\":null}" (jsonify (jm ("f", true, "k"), 0))

        same
            "{\"true\":1,\"false\":2,\"null\":3,\"[a]\":4,\"{b:0}\":5}"
            (jsonify (jm (true, 1, false, 2, null, 3, jt "a", 4, jm ("b", 0), 5), 0))

        same (jt (List<obj>([ null ]))) (jt (jt null))
        same "{\"null\":null}" (jsonify (jm null, 0))
        check (List.ofSeq (jt (NONE, 1)) = [ null; 1 ]) "a list keeps NONE")

    testcase "items-and-filter" (fun () ->
        let map = jm ("b", 2, "a", 1)
        same [ "a=1"; "b=2" ] (items (map, (fun (key, value) -> key + "=" + stringify value)))
        same [ "a"; "b" ] (items map |> Array.map fst)
        same (jt 2) (filter (map, (fun (key, _) -> "b" = key)))
        same [ "0"; "1" ] (keysof (jt (7, 8)))
        same [ 1; 2; 3 ] (flatten (jt (1, jt (2, jt 3)), 2))
        same 5 (flatten 5))

/// What a call gives on a small stack, where a deep value soon meets its end.
/// Without a guard it would end the program.
let private onsmallstack (body: unit -> obj) : string =
    let outcome = ref ""

    let attempt () =
        outcome.Value <-
            try
                stringify (body ())
            with
            | :? InsufficientExecutionStackException -> "too deep"
            | err -> err.Message

    let thread = Thread(attempt, 512 * 1024)
    thread.Start()
    thread.Join()
    outcome.Value

let private deep () : unit =
    testcase "deep-nesting-fails-and-does-not-crash" (fun () ->
        let count = 20000
        let nested = Seq.fold (fun (inner: obj) _ -> box (jt inner)) (jt ()) (seq { 1..count })
        let maps = Seq.fold (fun (inner: obj) _ -> box (jm ("a", inner))) (jm ()) (seq { 1..count })
        let node = List<obj>()
        node.Add(jt 1)

        for at in 1..count do
            node.Add(jt (1, at - 1))

        let condensed = jm ("$condense", 1, "sym", jt (), "node", node, "root", count)
        same "__JSONIFY_FAILED__" (onsmallstack (fun () -> jsonify nested))
        same "__STRINGIFY_FAILED__" (onsmallstack (fun () -> stringify nested))

        let calls: (string * (unit -> obj)) list =
            [ "clone", (fun () -> clone nested)
              "clone of maps", (fun () -> clone maps)
              "flatten", (fun () -> flatten (nested, 1000000))
              "condense", (fun () -> condense nested)
              "expand", (fun () -> expand condensed)
              "walk", (fun () -> walk (nested, maxdepth = 1000000))
              "merge", (fun () -> merge (jt (jt (), nested), 1000000))
              "inject", (fun () -> inject (nested, jm ()))
              "transform", (fun () -> transform (jm (), nested))
              "validate", (fun () -> validate (nested, jt ("`$EXACT`", nested)))
              "validate's spec", (fun () -> validate (jt (), nested))
              "select", (fun () -> select (jt (jm ("a", nested)), jm ("a", nested)))
              "select's $GT", (fun () -> select (jt (jm ("a", nested)), jm ("a", jm ("`$GT`", 1)))) ]

        for name, body in calls do
            same (name + ": too deep") (name + ": " + onsmallstack body))

let run () : unit =
    copies ()
    texts ()
    keys ()
    kinds ()
    nodes ()
    deep ()
