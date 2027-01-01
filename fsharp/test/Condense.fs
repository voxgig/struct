/// What the corpus cannot hold of the condensed form: sharing, order of the
/// bytes, reads by a view, and that it does not change.
module Voxgig.Struct.Test.Condense

open System.Collections.Generic
open Voxgig.Struct
open Voxgig.Struct.Test.Suite
open type Voxgig.Struct.StructUtils

let private nodes (cond: obj) : int = size (getprop (cond, "node"))

let private form () : unit =
    testcase "condense-gives-the-same-bytes" (fun () ->
        let get () = jm ("m", "GET")
        let list () = jt (1, "x", true)
        let first = condense (jm ("b", get (), "a", get (), "l", list ()))
        let second = condense (jm ("l", list (), "a", get (), "b", get ()))
        same (jsonify (first, 0)) (jsonify (second, 0)))

    testcase "condense-shares-equal-nodes" (fun () ->
        let get () = jm ("m", "GET", "p", "/1")
        let one = condense (jm ("x", get ()))
        same (nodes one) (nodes (condense (jm ("x", get (), "y", get ()))))
        check (nodes one < nodes (condense (jm ("x", get (), "y", jm ("m", "PUT"))))) "a distinct node has no place of its own")

    testcase "condense-round-trips" (fun () ->
        for value in [ box (jm ("a", jm ("b", jt (1, "x", true, false, null, jm ())), "c", "z")); jm ("__proto__", 1); "__proto__"; null; 2.5 ] do
            same value (expand (condense value)))

    testcase "condense-sorts-by-code-point" (fun () ->
        for map in [ jm ("ab", 1, "a/b", 2, "a.b", 3, "a", 4); jm ("a", 4, "a.b", 3, "a/b", 2, "ab", 1) ] do
            same [ "a"; "a.b"; "a/b"; "ab" ] (getprop (condense map, "sym"))

        let astral, last = "\U00010000", "\uffff"
        let sym = getprop (condense (jm ("a", astral, "b", last)), "sym") :?> List<obj>
        check (sym.IndexOf last < sym.IndexOf astral) "not in the order of code points"

        // In UTF-16's own order the astral key is the first of these two.
        let cond = condense (jm ("\uff21", 1, "\U0001f600", 2))
        same 2 (getpath (cond, [ "\U0001f600" ]))
        same 1 (getpath (cond, [ "\uff21" ]))
        same 2 (condenseview(cond).Get "\U0001f600"))

    testcase "condensed-reads-as-plain" (fun () ->
        let plain = jm ("e", jm ("p", jm ("m", "GET")), "n", null, "l", jt (10, 20), "base", jm ("x", 1))
        let cond = condense plain

        for path in [ "e.p"; "e.p.m"; "e.nope"; "e.n"; "e.x"; "n"; "l.0"; "l.1"; "l.01"; "l.1e0"; "l. 1"; "l.+1"; "l.-0"; "l.2"; "" ] do
            same (getpath (plain, path)) (getpath (cond, path))

        let options () = Injection(Base = "base")
        same 1 (getpath (cond, "x", options ()))
        same (getpath (plain, "x", options ())) (getpath (cond, "x", options ())))

    testcase "condensed-does-not-change" (fun () ->
        let cond = condense (jm ("a", 1))
        fails "immutable" (fun () -> setpath (cond, "a", 2))
        fails "immutable" (fun () -> setprop (cond, "a", 2))
        fails "immutable" (fun () -> delprop (cond, "sym"))

        // A call that could write nothing anyway gives no error.
        check (obj.ReferenceEquals(cond, setprop (cond, null, 1))) "setprop gave another value"
        check (obj.ReferenceEquals(cond, delprop (cond, null))) "delprop gave another value"

        let copy = expand cond
        setpath (copy, "a", 2) |> ignore
        same (jm ("a", 2)) copy)

let private view () : unit =
    testcase "condenseview-reads-without-the-values" (fun () ->
        let view = condenseview (condense (jm ("e", jm ("b", jm ("v", 2), "a", jm ("v", 1)), "l", jt (7, 8), "n", null)))
        same [ "a"; "b" ] (view.Keys "e")
        same [ "0"; "1" ] (view.Keys "l")
        same [] (view.Keys "n")
        same 2 (view.At("e").At("b").Get "v")
        same [ 3; 2; 2; 0; 0 ] [ view.Size(); view.At("e").Size(); view.At("l").Size(); view.At("n").Size(); view.At("x").Size() ]
        same [ true; true; true; false ] [ view.Has(); view.Has "e.a"; view.Has "n"; view.Has "e.z" ]
        same [ true; false ] [ view.At("n").Exists(); view.At("x").Exists() ]
        check (isNull (view.Get "x") && isNull (view.At("x").Value())) "a value where there is none"
        same (jt (7, 8)) (view.At("l").Value()))

    testcase "condenseview-copies-and-ref-shares" (fun () ->
        let view = condenseview (condense (jm ("a", jm ("m", "GET"), "b", jm ("m", "GET"))))
        let first = view.Get "a"
        setprop (first, "m", "PUT") |> ignore
        same "GET" (view.Get "b.m")
        check (obj.ReferenceEquals(view.At("a").Ref(), view.At("b").Ref())) "one node, but two references")

    testcase "condenseview-of-a-single-node" (fun () ->
        for value in [ box 5; "x"; false; jt (); jm () ] do
            let view = condenseview (condense value)
            same value (view.Get())
            check (view.Exists() && view.Has()) "the node is not there"
            check (isNull (view.Get "x") && not (view.Has "x")) "it holds something"

        let view = condenseview (condense (jt 0.1))
        check (view.Has 0 && not (view.Has 1)) "only the first is there")

    testcase "condenseview-of-what-is-not-condensed" (fun () ->
        for value in [ box (jm ("a", 1)); null; 1; jm ("$condense", 2, "sym", jt (), "node", jt (jt 6), "root", 0) ] do
            let view = condenseview value
            check (not (view.Exists() || view.Has "a" || iscondensed value)) ("a view of " + stringify value)
            same [] (view.Keys())
            same value (expand value))

let run () : unit =
    form ()
    view ()
