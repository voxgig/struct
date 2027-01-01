/// The shared corpus: every group of build/test/test.json.
module Voxgig.Struct.Test.Corpus

open System
open System.Collections.Generic
open Voxgig.Omni
open Voxgig.Omni.Util
open Voxgig.Struct
open Voxgig.Struct.Test.Suite
open type Voxgig.Struct.StructUtils

let private isnull (value: obj) : bool = Object.Equals(NULLMARK, value)

/// The mark of a null becomes the null again, and the word inside a text.
let private nullmodifier: Modify =
    fun value key parent _ _ ->
        match value with
        | _ when isnull value -> setprop (parent, key, null) |> ignore
        | :? string as text -> setprop (parent, key, text.Replace(NULLMARK, "null")) |> ignore
        | _ -> ()

let private condensed () : unit =
    plain "condense.condense" condense
    plain "condense.expand" expand
    plain "condense.iscondensed" (iscondensed >> box)

let private minor () : unit =
    marked "minor.isnode" (isnode >> box)
    marked "minor.ismap" (ismap >> box)
    marked "minor.islist" (islist >> box)
    plain "minor.iskey" (iskey >> box)
    plain "minor.strkey" (strkey >> box)
    plain "minor.isempty" (isempty >> box)
    marked "minor.isfunc" (isfunc >> box)
    plain "minor.clone" clone

    marked "minor.filter" (fun entry ->
        let keep (value: double) =
            if "gt3" = string (at "check" entry) then 3.0 < value else value < 3.0

        filter (
            at "val" entry,
            fun (_, value) ->
                match value with
                | JNum n -> keep n
                | _ -> false
        ))

    marked "minor.flatten" (fun entry -> flatten (at "val" entry, ?depth = optional whole "depth" entry))
    marked "minor.escre" (string >> escre >> box)
    marked "minor.escurl" (string >> escurl >> box)

    marked "minor.stringify" (fun entry ->
        let value = at "val" entry
        let value = if isnull value then box "null" else value
        stringify (value, ?maxlen = optional whole "max" entry))

    plain "minor.jsonify" (fun entry ->
        let flags = at "flags" entry
        let indent, offset = optional whole "indent" flags, optional whole "offset" flags
        jsonify (at "val" entry, ?indent = indent, ?offset = offset))

    marked "minor.pathify" (fun entry ->
        let path = at "path" entry
        let text = pathify ((if isnull path then NONE else path), ?startin = optional whole "from" entry)
        let first = text.IndexOf(NULLMARK + ".")
        let text = if first < 0 then text else text.Remove(first, NULLMARK.Length + 1)
        if isnull path then text.Replace(">", ":null>") else text)

    marked "minor.items" (fun value -> items (value, (fun (key, item) -> alist [ key; item ])))

    plain "minor.getelem" (fun entry ->
        match at "alt" entry with
        | null -> getelem (at "val" entry, at "key" entry, NONE)
        | alt -> getelem (at "val" entry, at "key" entry, alt))

    plain "minor.getprop" (fun entry -> getprop (at "val" entry, at "key" entry, at "alt" entry))
    marked "minor.setprop" (fun entry -> setprop (at "parent" entry, at "key" entry, at "val" entry))
    marked "minor.delprop" (fun entry -> delprop (at "parent" entry, at "key" entry))
    plain "minor.haskey" (fun entry -> haskey (at "src" entry, at "key" entry))
    marked "minor.keysof" (keysof >> box)

    plain "minor.join" (fun entry ->
        join (at "val" entry, ?sep = optional string "sep" entry, ?url = optional unbox "url" entry))

    marked "minor.typename" (whole >> typename >> box)
    plain "minor.typify" (typify >> box)
    plain "minor.size" (size >> box)

    plain "minor.slice" (fun entry ->
        slice (at "val" entry, ?start = optional whole "start" entry, ?stop = optional whole "end" entry))

    plain "minor.pad" (fun entry ->
        pad (at "val" entry, ?padding = optional whole "pad" entry, ?padchar = optional string "char" entry))

    plain "minor.setpath" (fun entry -> setpath (at "store" entry, at "path" entry, at "val" entry))

let private walked () : unit =
    testcase "walk-log" (fun () ->
        let seen = List<obj>()

        let log: WalkApply =
            fun key value parent path ->
                let text (value: obj) = if isNull value then "" else stringify value
                seen.Add("k=" + text key + ", v=" + text value + ", p=" + text parent + ", t=" + pathify path)

                value

        let logged (name: string) (before: WalkApply option) (after: WalkApply option) =
            seen.Clear()
            walk (section "walk.log.in", ?before = before, ?after = after) |> ignore
            same (section ("walk.log.out." + name)) seen

        logged "after" None (Some log)
        logged "before" (Some log) None
        logged "both" (Some log) (Some log))

    marked "walk.basic" (fun value ->
        walk (
            value,
            before =
                fun _ value _ path ->
                    match value with
                    | :? string as text -> box (text + "~" + String.Join(".", path))
                    | _ -> value
        ))

    plain "walk.depth" (fun entry ->
        let mutable top: obj = NONE
        let mutable current: obj = null

        let copy: WalkApply =
            fun key value _ _ ->
                if isNull key || isnode value then
                    let child: obj = if islist value then List<obj>() else Dictionary<string, obj>()

                    if isNull key then
                        top <- child
                    else
                        setprop (current, key, child) |> ignore

                    current <- child
                else
                    setprop (current, key, value) |> ignore

                value

        walk (at "src" entry, before = copy, ?maxdepth = optional whole "maxdepth" entry) |> ignore
        top)

    marked "walk.copy" (fun value ->
        let current = Dictionary<int, obj>()

        let copy: WalkApply =
            fun key value _ path ->
                let found: obj =
                    if ismap value then Dictionary<string, obj>()
                    elif islist value then List<obj>()
                    else value

                current[path.Length] <- found

                if not (isNull key) then
                    setprop (current[path.Length - 1], key, found) |> ignore

                value

        walk (value, before = copy) |> ignore
        current[0])

let private merged () : unit =
    testcase "merge-basic" (fun () -> same (section "merge.basic.out") (merge (section "merge.basic.in")))
    marked "merge.cases" merge
    marked "merge.array" merge
    marked "merge.integrity" merge
    marked "merge.depth" (fun entry -> merge (at "val" entry, ?maxdepth = optional whole "depth" entry))

/// The options that a corpus entry writes as a map.
let private options (written: obj) : Injection =
    let injdef = Injection()

    match written with
    | JMap map ->
        for entry in map do
            match entry.Key, entry.Value with
            | "key", value -> injdef.Key <- string value
            | "meta", JMap meta -> injdef.Meta <- Dictionary<string, obj>(meta)
            | "dparent", value -> injdef.DParent <- value
            | other, _ -> failwith ("struct: this test does not know the option " + other)
    | _ -> ()

    injdef

let private paths () : unit =
    marked "getpath.basic" (fun entry -> getpath (at "store" entry, at "path" entry))

    marked "getpath.relative" (fun entry ->
        let injdef = Injection(DParent = at "dparent" entry)

        match at "dpath" entry with
        | :? string as path -> injdef.DPath <- path.Split '.'
        | _ -> ()

        getpath (at "store" entry, at "path" entry, injdef))

    marked "getpath.special" (fun entry ->
        let given = at "inj" entry

        if ismap given then
            getpath (at "store" entry, at "path" entry, options given)
        else
            getpath (at "store" entry, at "path" entry))

    marked "getpath.handler" (fun entry ->
        let store = amap [ "$TOP", at "store" entry; "$FOO", box (fun () -> box "foo") ]
        let handler: Injector = fun _ value _ _ -> (value :?> (unit -> obj)) ()
        getpath (store, at "path" entry, Injection(Handler = handler)))

let private injected () : unit =
    testcase "inject-basic" (fun () ->
        same (section "inject.basic.out") (inject (section "inject.basic.in.val", section "inject.basic.in.store")))

    marked "inject.string" (fun entry ->
        inject (at "val" entry, at "store" entry, Injection(Modify = nullmodifier)))

    marked "inject.deep" (fun entry -> inject (at "val" entry, at "store" entry))

let private shape (apply: obj * obj -> obj) (entry: obj) : obj = apply (at "data" entry, at "spec" entry)
let private shaped = shape (fun (data, spec) -> transform (data, spec))
let private valid = shape (fun (data, spec) -> validate (data, spec))

let private transformed () : unit =
    testcase "transform-basic" (fun () ->
        same (section "transform.basic.out") (shaped (section "transform.basic.in")))

    for group in [ "paths"; "cmds"; "each"; "pack"; "ref"; "apply" ] do
        marked ("transform." + group) shaped

    plain "transform.format" shaped

    marked "transform.modify" (fun entry ->
        let modify: Modify =
            fun value key parent _ _ ->
                match value with
                | :? string as text when not (isNull key || isNull parent) ->
                    setprop (parent, key, "@" + text) |> ignore
                | _ -> ()

        transform (at "data" entry, at "spec" entry, Injection(Modify = modify)))

let private validated () : unit =
    for group in [ "child"; "exact" ] do
        marked ("validate." + group) valid

    marked "validate.special" (fun entry ->
        let given = at "inj" entry

        if ismap given then
            validate (at "data" entry, at "spec" entry, options given)
        else
            valid entry)

    for group in
        [ "basic"; "invalid"; "directive"; "nof"; "all"; "len"; "range"; "like"; "rest"
          "keys"; "match"; "contains"; "unique"; "if"; "defs"; "unknown" ] do
        plain ("validate." + group) valid

let private selected () : unit =
    let found (entry: obj) : obj = select (at "obj" entry, at "query" entry)

    for group in [ "basic"; "operators"; "edge"; "alts" ] do
        marked ("select." + group) found

    plain "select.nullkey" found

let private expressions () : unit =
    let given (apply: string * string -> obj) (entry: obj) : obj =
        apply (string (at "pattern" entry), string (at "input" entry))

    marked "regex.test" (given (fun (pattern, text) -> re_test (pattern, text)))
    marked "regex.find" (given (fun (pattern, text) -> re_find (pattern, text)))
    marked "regex.find_all" (given (fun (pattern, text) -> re_find_all (pattern, text)))

    marked "regex.replace" (fun entry ->
        given (fun (pattern, text) -> re_replace (pattern, text, string (at "replacement" entry))) entry)

    marked "regex.escape" (fun entry -> re_escape (string (at "val" entry)))

let private sentinels () : unit =
    let keyed (apply: obj * obj -> obj) (entry: obj) : obj = apply (at "val" entry, at "key" entry)

    plain "sentinels.getprop_unify" (fun entry ->
        keyed (fun (value, key) -> getprop (value, key, at "alt" entry)) entry)

    plain "sentinels.getelem_absent" (fun entry ->
        keyed (fun (value, key) -> getelem (value, key, at "alt" entry)) entry)

    plain "sentinels.haskey_unify" (keyed (fun (value, key) -> haskey (value, key)))
    plain "sentinels.isempty_unify" (isempty >> box)
    plain "sentinels.isnode_unify" (isnode >> box)
    plain "sentinels.stringify_null" (fun value -> stringify value)

/// The client path: no subject is given, so the runner asks each client for its own.
let private clients () : unit =
    testcase "client-check-basic" (fun () ->
        let pack = (Runner.makeRunner spec (client null)).Run "check"
        pack.RunSet(pack.Set "basic"))

/// A group that no test names would pass unseen.
let private complete () : unit =
    testcase "corpus-has-no-group-without-a-test" (fun () ->
        for section in pack.Spec :?> IDictionary<string, obj> do
            for group in keysof section.Value do
                if ismap (getprop (section.Value, group)) then
                    check (named.Contains(section.Key + "-" + group)) ("no test for " + section.Key + "." + group))

let run () : unit =
    clients ()
    condensed ()
    minor ()
    walked ()
    merged ()
    paths ()
    injected ()
    transformed ()
    validated ()
    selected ()
    expressions ()
    sentinels ()
    complete ()
