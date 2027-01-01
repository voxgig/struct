/// What the corpus cannot hold of inject, transform, validate and select:
/// functions, a caller's own commands, and .NET's number types and cultures.
module Voxgig.Struct.Test.Shape

open System
open System.Collections.Generic
open System.Diagnostics
open System.Globalization
open Voxgig.Struct
open Voxgig.Struct.Test.Suite
open type Voxgig.Struct.StructUtils

/// What validate gives, and the errors it collects.
let private collect (data: obj) (spec: obj) (extra: (string * obj) list) : obj * List<obj> =
    let errs = List<obj>()
    let out = validate (data, spec, Injection(Errs = errs, Extra = amap extra))
    out, errs

let private errors (data: obj) (spec: obj) : List<obj> = snd (collect data spec [])

let private injected () : unit =
    testcase "inject-takes-linear-time-over-an-open-backtick" (fun () ->
        let text = "`" + String('1', 64000)
        let watch = Stopwatch.StartNew()
        same text (getprop (inject (jm ("a", text), jm ()), "a"))
        same text (getprop (validate (jm ("a", text), jm ("a", text)), "a"))
        same "`" (getprop (inject (jm ("a", text + "``"), jm ()), "a"))
        check (watch.ElapsedMilliseconds < 1000) (string watch.ElapsedMilliseconds + "ms"))

    testcase "inject-full-has-no-final-newline" (fun () ->
        same (jm ("x", "1\n")) (inject (jm ("x", "`a`\n"), jm ("a", 1))))

    testcase "inject-finds-nothing-by-a-relative-path" (fun () ->
        for path in [ "`..b`"; "`...b`" ] do
            same (jm ("x", jt (), "y", jm ("z", jt ()))) (inject (jm ("x", jt path, "y", jm ("z", jt path)), jm ("b", 1))))

    testcase "inject-changes-the-value-itself" (fun () ->
        let value = jm ("x", jt ("`a`", "b`a`"))
        check (obj.ReferenceEquals(value, inject (value, jm ("a", 1)))) "another map"
        same (jm ("x", jt (1, "b1"))) value)

    testcase "a-handler-sees-no-value-as-NONE" (fun () ->
        let seen = List<obj>()

        let handler: Injector =
            fun _ value ref _ ->
                seen.Add(jt ((if obj.ReferenceEquals(value, NONE) then "none" else stringify value), ref))
                value

        for path in [ "a"; "n"; "x" ] do
            getpath (jm ("a", 1, "n", null), path, Injection(Handler = handler)) |> ignore

        same (jt (jt ("1", "a"), jt ("none", "n"), jt ("none", "x"))) seen)

    testcase "a-handler-sees-where-it-is" (fun () ->
        let seen = List<obj>()

        let handler: Injector =
            fun inj value ref _ ->
                seen.Add(jt (inj.Mode, pathify (inj.Path, 1), inj.Full, ref, value))
                value

        inject (jm ("x", "`a`", "y", "b`a`"), jm ("a", 1), Injection(Handler = handler)) |> ignore

        same
            [ jt (M_KEYPRE, "x", true, "x", "x")
              jt (M_VAL, "x", true, "a", 1)
              jt (M_KEYPOST, "x", true, "x", "x")
              jt (M_KEYPRE, "y", true, "y", "y")
              jt (M_VAL, "y", false, "a", 1)
              jt (M_VAL, "y", true, "b`a`", "b1")
              jt (M_KEYPOST, "y", true, "y", "y") ]
            seen

        seen.Clear()
        inject (jm ("", "`a`"), jm ("a", 1), Injection(Handler = handler)) |> ignore
        same [ jt (M_VAL, "", true, "a", 1) ] seen)

    testcase "a-command-is-a-dollar-and-capital-letters" (fun () ->
        let store = jm ("$1", 5, "$a1", 6, "$a", 7, "$", 8, "$A1", 9, "$A", box (fun (_: obj) -> "f"))
        same (jm ("v", 5, "w", 6, "x", 8)) (inject (jm ("v", "`$1`", "w", "`$a1`", "x", "`$`"), store))

        // The digits after a command's name only tell its repeats apart.
        let extra = jm ("$A", box (fun (_: Injection) -> "f"))
        same (jm ("v", "f")) (transform (jm ("$A1", 9), jm ("v", "`$A1`"), Injection(Extra = extra))))

let private transformed () : unit =
    testcase "transform-leaves-data-and-spec" (fun () ->
        let data = jm ("a", jt (jm ("b", 1), jm ("b", 2)))
        let spec = jm ("x", jt ("`$EACH`", "a", jm ("c", "`.b`")), "`$MERGE`", "`a.0`")
        let copies = clone (jt (data, spec))
        same (jm ("x", jt (jm ("c", 1), jm ("c", 2)), "b", 1)) (transform (data, spec))
        same copies (jt (data, spec)))

    testcase "apply-calls-a-function-of-any-type" (fun () ->
        for fn in
            [ box (fun (n: int64) -> n + 1L)
              box (fun (n: obj) -> Convert.ToInt64 n + 1L)
              box (fun (n: int64) (store: obj) -> n + int64 (size (getpath (store, "$TOP"))))
              box (fun (n: int64) (_: obj) (inj: Injection) -> n + int64 inj.Path.Length - 1L)
              box (fun () -> 2L)
              box (Func<int64, int64>(fun n -> n + 1L))
              box (Func<obj>(fun () -> 2)) ] do
            same 2 (transform (jm ("k", 0), jt ("`$APPLY`", fn, 1))))

    testcase "apply-without-a-function-keeps-the-rest" (fun () ->
        let errs = List<obj>()
        same (jm ("x", jt (null, 1))) (transform (jm (), jm ("x", jt ("`$APPLY`", null, 1)), Injection(Errs = errs)))
        same [ "$APPLY: invalid argument: null (null at position 1) is not of type: function." ] errs

        errs.Clear()
        same (jm ("`$PACK`", null)) (transform (jm (), jm ("`$PACK`", null), Injection(Errs = errs)))
        same [ "$PACK: invalid argument:  (nil at position 1) is not of type: string." ] errs)

    testcase "delete-as-a-key-takes-the-key-away" (fun () ->
        same (jm ("a", 2)) (transform (jm (), jm ("`$DELETE`", 1, "a", 2))))

    testcase "a-misplaced-command-gives-one-error" (fun () ->
        for name in [ "COPY"; "EACH"; "APPLY" ] do
            let errs = List<obj>()
            let spec () = jm ("`$" + name + "`", "x", "b", 1)
            same (spec ()) (transform (jm ("a", 1), spec (), Injection(Errs = errs)))
            same [ "$" + name + ": invalid placement as key, expected: value." ] errs)

    testcase "a-command-runs-inside-another" (fun () ->
        let show = box (fun (value: obj) -> stringify value)

        for spec, out in
            [ jt ("`$FORMAT`", "upper", jt ("`$EACH`", "b", 7)), box (jt ("B", "7"))
              jt ("`$APPLY`", show, jt ("`$EACH`", "a", 7)), "[7,a,7]"
              jt ("`$APPLY`", show, jt ("`$REF`", "x")), "[`$REF`,x]" ] do
            same out (transform (jm ("a", jt (1, 2)), spec)))

    testcase "apply-calls-a-typed-function-without-a-value" (fun () ->
        same true (transform (jm (), jt ("`$APPLY`", box (fun (name: string) -> isNull name), "`nope`")))
        same 1 (transform (jm (), jt ("`$APPLY`", box (fun (n: int) -> box (n + 1)), "`nope`"))))

    testcase "format-by-an-unknown-name-keeps-the-rest" (fun () ->
        for name in [ null; box "nope" ] do
            let errs = List<obj>()
            same (jt (name, "`x`")) (transform (jm (), jt ("`$FORMAT`", name, "`x`"), Injection(Errs = errs)))
            same [ "$FORMAT: unknown format: " + stringify name + "." ] errs

        let keyed = jt (jt ("`$FORMAT`", "nope", jt ("`$KEY`", "`a.0`", false)))
        same (jt (jt ("0", false))) (transform (jt (jt 3, jt ()), keyed, Injection(Errs = List<obj>())))

        let inner = jt ("`$FORMAT`", "nope", jm ())
        same "nope" (transform (jm (), jt ("`$FORMAT`", "concat", inner), Injection(Errs = List<obj>()))))

    testcase "a-reference-to-a-sibling-copies-its-spec" (fun () ->
        let spec = jm ("c", jm ("x", 1), "b", jt ("`$REF`", "c"))
        same (jm ("c", jm ("x", 1), "b", jm ("x", 1))) (transform (jm (), spec)))

    testcase "a-reference-to-itself-goes-as-deep-as-the-data" (fun () ->
        let spec () = jm ("c", jm ("x", jt ("`$REF`", "c")))
        same (jm ("c", jm ())) (transform (jm (), spec ()))
        same (jm ("c", jm ("x", jm ()))) (transform (jm ("c", jm ("x", jm ())), spec ()))

        // A reference to no path at all takes its key away.
        same (jm ()) (transform (jm (), jm ("y", jt ("`$REF`", null))))
        same (jm ("y", jt (jm ()))) (transform (jm ("a", jt 1), jm ("y", jt ("`$EACH`", "a", jm ("q", jt ("`$REF`", null)))))))

    testcase "a-key-with-a-reference-takes-the-value-there" (fun () ->
        same (jm ("x`a`", "vk", "xk", "vk")) (transform (jm ("a", "k"), jm ("x`a`", "`a`", "xk", "v`a`"))))

    testcase "a-node-within-a-text-keeps-its-order" (fun () ->
        same "x{\"b\":1,\"a\":2}" (inject ("x`a`", jm ("a", jm ("b", 1, "a", 2)))))

    testcase "a-function-within-a-text-has-none" (fun () ->
        same "xundefined" (transform (jm ("f", box (fun () -> 1)), "x`f`")))

    testcase "when-in-any-culture" (fun () ->
        for name in [ "th-TH"; "ar-SA"; "fi-FI" ] do
            inculture name (fun () ->
                let text = string (getprop (transform (jm (), jm ("at", "`$WHEN`")), "at"))
                let form = "yyyy-MM-dd'T'HH:mm:ss.fff'Z'"
                let at = DateTime.ParseExact(text, form, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal)
                check ((DateTime.UtcNow - at).Duration() < TimeSpan.FromMinutes 1.0) text))

    testcase "apply-and-format-take-a-callers-error" (fun () ->
        let raises = box (fun (_: obj) -> raise (ArithmeticException "mine"): obj)

        for spec in [ jt ("`$APPLY`", raises, 1); jt ("`$FORMAT`", raises, 1) ] do
            let message =
                try
                    stringify (transform (jm (), spec))
                with :? ArithmeticException as err ->
                    err.Message

            same "mine" message)

    testcase "format-in-any-culture" (fun () ->
        cultures (fun () ->
            for name, value, out in
                [ "number", box "1.5", box 1.5
                  "number", " -2.50025e3 ", -2500.25
                  "integer", "1.5", 1
                  "number", "1,5", 0
                  "integer", "1,5", 0
                  "string", 2.5, "2.5"
                  "upper", -2.5, "-2.5"
                  "upper", "id", "ID"
                  "lower", "ID", "id"
                  "lower", 1e15, "1000000000000000"
                  "concat", jt (2.5, "/", -3L), "2.5/-3" ] do
                same (jm ("x", out)) (transform (null, jm ("x", jt ("`$FORMAT`", name, value))))

            let rows = jm ("x", jt (jm ("k", 2.5, "y", 1), jm ("k", -3L, "y", 2)))

            for key in [ "k"; "`k`" ] do
                same
                    (jm ("z", jm ("2.5", jm ("y", 1), "-3", jm ("y", 2))))
                    (transform (rows, jm ("z", jm ("`$PACK`", jt ("x", jm ("`$KEY`", key, "y", "`$COPY`"))))))))

    testcase "transform-extra" (fun () ->
        let upper: Injector = fun inj _ _ _ -> (Array.last inj.Path).ToUpperInvariant()

        same
            (jm ("x", 1, "b", 2, "c", "C"))
            (transform (jm ("a", 1), jm ("x", "`a`", "b", "`$COPY`", "c", "`$UPPER`"), Injection(Extra = jm ("b", 2, "$UPPER", box upper)))))

    testcase "transform-extra-comes-first-and-sorted" (fun () ->
        same "{\"a\":2,\"z\":1,\"q\":3}" (transform (jm ("q", 3), "`$COPY``$DELETE`", Injection(Extra = jm ("z", 1, "a", 2)))))

    testcase "a-function-of-the-data-is-a-value" (fun () ->
        let fn = box (fun () -> 99)

        for data, spec in [ jm (), jm ("x", fn); jm ("f0", fn), jm ("x", "`f0`") ] do
            check (obj.ReferenceEquals(fn, getprop (transform (data, spec), "x"))) "it was called or copied")

    // Everything a command of the library does, it does through these.
    testcase "a-callers-command-has-the-librarys-tools" (fun () ->
        let twice: Injector =
            fun inj _ _ store ->
                if checkPlacement (M_VAL, "TWICE", T_list, inj) then
                    let args = injectorArgs ([| T_string; T_any |], slice (inj.Parent, 1))

                    if isNull args[0] then
                        inj.Keys.RemoveRange(1, inj.Keys.Count - 1)
                        let child = injectChild (args[2], store, inj)
                        inj.SetVal(jt (args[1], child.Val, child.Val), 2)
                    else
                        inj.Errs.Add("$TWICE: " + string args[0])
                        NONE
                else
                    NONE

        let apply (spec: obj) =
            let errs = List<obj>()
            transform (jm ("a", 1), spec, Injection(Extra = amap [ "$TWICE", box twice ], Errs = errs)), errs

        let out, errs = apply (jm ("x", jt ("`$TWICE`", "n", jm ("y", "`a`"))))
        same (jm ("x", jt ("n", jm ("y", 1), jm ("y", 1)))) out
        same [] errs
        same [ "$TWICE: invalid argument: 5 (integer at position 1) is not of type: string." ] (snd (apply (jm ("x", jt ("`$TWICE`", 5, 1)))))
        same [ "$TWICE: invalid placement in parent map, expected: list." ] (snd (apply (jm ("x", "`$TWICE`"))))

        same [ "$TWICE: invalid placement as key, expected: value." ] (snd (apply (jm ("`$TWICE`", 1)))))

    testcase "a-callers-command-steers-the-loop" (fun () ->
        let stop: Injector =
            fun inj _ _ _ ->
                inj.Keys <- List<string>([ "0"; "1" ])
                9

        same (jt (9, 1, "`a`")) (transform (jm ("a", 1), jt ("`$STOP`", "`a`", "`a`"), Injection(Extra = amap [ "$STOP", box stop ]))))

    testcase "a-callers-errors-join-as-they-are" (fun () ->
        let report (text: string) : Injector =
            fun inj _ _ _ ->
                inj.Errs.Add text
                NONE

        fails "/a/ | /b/" (fun () ->
            transform (jm (), jm ("x", "`$A`", "y", "`$B`"), Injection(Extra = amap [ "$A", box (report "/a/"); "$B", report "/b/" ]))))

    testcase "an-injection-as-a-text" (fun () ->
        let seen = List<string>()

        let show: Injector =
            fun inj _ _ _ ->
                seen.Add(inj.ToString "h")
                seen.Add(string inj)
                1

        transform (jm ("x", jm ("y", 2)), jm ("x", jm ("y", "`$SHOW`")), Injection(Extra = amap [ "$SHOW", box show ])) |> ignore
        let part (name: string) (value: obj) = name + stringify (value, pretty = true)

        let text =
            pad "x.y"
            + "val/full:key=0/y/[y]"
            + part "  p=" (jm ("y", "`$SHOW`"))
            + part "  m=" (jm ("__d", 3))
            + part "  d/$TOP.x=" (jm ("y", 2))
            + part "  r=" (jm ("x", jm ("y", "`$SHOW`")))

        same [ "INJ/h:" + text; "INJ:" + text ] seen)

    testcase "a-modifier-runs-after-each-value" (fun () ->
        let seen = List<string>()

        let modify: Modify =
            fun value key parent inj _ ->
                seen.Add(pathify inj.Path + "=" + stringify value)
                if Object.Equals(1L, value) then setprop (parent, key, "one") |> ignore

        same (jm ("x", "one", "y", jt "b")) (transform (jm ("a", 1L), jm ("x", "`a`", "y", jt "b"), Injection(Modify = modify)))
        same [ "$TOP.x=1"; "$TOP.y.0=b"; "$TOP.y=[b]"; "$TOP={x:one,y:[b]}" ] seen

        // A command's list is a list of its own, until it stands in the output.
        seen.Clear()
        let note: Modify = fun value key _ _ _ -> seen.Add(key + "=" + (if isnode value then stringify value else string value))
        transform (jm ("a", jt (1, 2)), jm ("x", jt ("`$EACH`", "a", "`$COPY`")), Injection(Modify = note)) |> ignore
        same [ "0=1"; "1=2"; "x=[1,2]"; "0=1"; "x=[1,2]"; "$TOP={x:[1,2]}" ] seen

        // What a command leaves out is no value to a modifier.
        seen.Clear()
        transform (jm (), jt (jt ("`$EACH`", "b", 1), "`$NOPE`"), Injection(Modify = note)) |> ignore
        same [ "0=undefined"; "1=undefined" ] (seen |> Seq.filter (fun text -> text.EndsWith "undefined")))

    testcase "key-without-a-note-is-the-key-above" (fun () ->
        for note in [ jm (); jm ("KEY", null) ] do
            same (jm ("a", jm ("k", "a"))) (transform (jm (), jm ("a", jm ("`$ANNO`", note, "k", "`$KEY`")))))

    testcase "key-as-a-key-names-the-property-to-use" (fun () ->
        for data, spec, out in
            [ jm ("a", "x"), jm ("`$KEY`", "b", "b", "`$NOPE`", "c", "`a`"), jm ("`$KEY`", "b", "c", "x")
              jm ("name", jm ("b", "z")), jm ("`$KEY`", "b", "c", "`$KEY`"), jm ("c", "z")
              jm ("a", "x"), jm ("`$KEY`", "b", "c", "`$KEY`"), jm () ] do
            same (jm ("name", out)) (transform (data, jm ("name", spec)))

        // It is no value of the map, so a modifier does not see it.
        let seen = List<string>()
        let note: Modify = fun _ key _ _ _ -> seen.Add key
        transform (jm ("a", "x"), jm ("name", jm ("`$KEY`", "b", "c", "`a`")), Injection(Modify = note)) |> ignore
        same [ "c"; "name"; "$TOP" ] seen)

let private validated () : unit =
    testcase "validate-marks-the-callers-meta" (fun () ->
        for given in [ None; Some true ] do
            let meta = Dictionary<string, obj>()
            given |> Option.iter (fun flag -> meta["`$EXACT`"] <- flag)
            let errs = List<obj>()
            validate (jm ("a", 1), jm ("a", 2), Injection(Errs = errs, Meta = meta)) |> ignore
            same (given = Some true) meta["`$EXACT`"]
            same (if given = Some true then [ "Value at field a: 1 should equal 2." ] else []) errs)

    testcase "validate-collects-or-raises" (fun () ->
        let error = "Expected field a to be string, but found integer: 1."
        fails error (fun () -> validate (jm ("a", 1), jm ("a", "`$STRING`")))
        same [ error ] (errors (jm ("a", 1)) (jm ("a", "`$STRING`")))
        fails (error + " | Expected field b to be number, but found no value.") (fun () ->
            validate (jm ("a", 1), jm ("a", "`$STRING`", "b", "`$NUMBER`"))))

    testcase "validate-names-a-key-that-holds-a-function" (fun () ->
        let spec = jm ("a", jt ("`$NOF`", jm ("min", 1), jm ("sink", jt ("`$NOF`", jm ("min", 1), "`$FUNCTION`", "`$NIL`")), "`$NIL`"))
        fails "found map: {snk:<function>}" (fun () -> validate (jm ("a", jm ("snk", box (fun () -> 1))), spec)))

    testcase "validate-child-gives-one-error" (fun () ->
        for data, spec in
            [ box (jm ("x", 1)), box (jm ("x", jm ("`$CHILD`", "`$NUMBER`")))
              jm ("x", 1), jm ("x", jt ("`$CHILD`", "`$NUMBER`"))
              1, jm ("`$CHILD`", "`$NUMBER`")
              1, jt ("`$CHILD`", "`$NUMBER`") ] do
            same 1 (errors data spec).Count

        // It is a command of a map or a list, and no value of its own.
        let errs = errors (jm ("a", jm ("x", 1))) (jm ("a", "`$CHILD`"))
        same [ "Invalid $CHILD as value"; "Expected field a to be nil, but found map: {x:1}."; "Unexpected keys at field <root>: a" ] errs)

    testcase "validate-rest-gives-one-error-an-item" (fun () ->
        let data = jt ("a", 1, "b")

        for spec, found in
            [ box "`$STRING`", [ "Expected field 1 to be string, but found integer: 1." ]
              jm ("x", 1),
              [ "Expected field 1 to be map, but found integer: 1."
                "Expected field 2 to be map, but found string: b." ]
              jt ("`$LIKE`", "c"),
              [ "Expected field 1 to be string, but found integer: 1."
                "Expected field 2 to be like /c/, but found string: b." ] ] do
            same found (errors data (jt ("`$STRING`", jt ("`$REST`", spec))))

        same
            [ "Expected field 0 to be boolean, but found integer: 1." ]
            (errors (jt (1, 1)) (jt (jt ("`$IF`", "`$STRING`", "`$NUMBER`", false), jt ("`$REST`", "`$NUMBER`"))))

        for data in [ box "x"; jm ("A", "") ] do
            let out, errs = collect data (jt (jt ("`$REST`", "`$NUMBER`"))) []
            same [ "Expected list, but found " + typename (typify data) + ": " + stringify data + "." ] errs
            same (jt ()) out)

    testcase "validate-names-the-place-of-a-malformed-checker" (fun () ->
        let bound (low: string) (high: string) = jt ("`$RANGE`", jm (high, 1, low, 2))

        for spec, error in
            [ box (jt "`$EXACT`"), "$EXACT validator at field a must have at least one argument."
              jt ("`$NOF`", 1), "$NOF validator at field a.b must have a count and at least one argument."
              jt ("`$NOF`", "x", 1), "$NOF validator at field a.b has an invalid count: x."
              jt ("`$NOF`", jm ("min", 2, "max", 1), 1), "$NOF validator at field a.b has an invalid count: {max:1,min:2}."
              jt "`$ALL`", "$ALL validator at field a.b must have at least one argument."
              jt ("`$LEN`", "x"), "$LEN validator at field a.b has an invalid bound: x."
              jt ("`$RANGE`", jm ()), "$RANGE validator at field a.b has an invalid bound: {}."
              bound "min" "max", "$RANGE validator at field a.b has an invalid bound: {max:1,min:2}."
              bound "gt" "lt", "$RANGE validator at field a.b has an invalid bound: {gt:2,lt:1}."
              bound "min" "lt", "$RANGE validator at field a.b has an invalid bound: {lt:1,min:2}."
              bound "gt" "max", "$RANGE validator at field a.b has an invalid bound: {gt:2,max:1}."
              jt ("`$LIKE`", 1), "$LIKE validator at field a.b has an invalid pattern: 1."
              jt ("`$LIKE`", "("), "$LIKE validator at field a.b has an invalid pattern: (."
              jt "`$CONTAINS`", "$CONTAINS validator at field a.b must have a count and one spec."
              jt "`$IF`", "$IF validator at field a.b must have a condition, a spec, and at most one other spec."
              jt ("`$UNIQUE`", 1), "$UNIQUE validator at field a.b has an invalid key: 1."
              jt (1, jt "`$REST`"), "$REST validator at field a.b.1 must have exactly one spec."
              jt (jt ("`$REST`", 1), 2), "$REST validator at field a.b.0 must be the last element of an array."
              jm ("q", jt ("`$REST`", 1)), "$REST validator at field a.b.q must be the last element of an array."
              jt (jt ("`$REST`", jt ("`$REST`", 1))), "$REST validator at field a.b.0.1 must be the last element of an array." ] do
            let data = jm ("a", jm ("b", "x"))
            let out, errs = collect data (jm ("a", jm ("b", spec))) []
            same [ "The " + error ] errs
            same data out

        for patterns, error in [ box 0, " must be a map of patterns."; jm ("(", 1), " has an invalid pattern: (." ] do
            same [ "The $MATCH validator at field a" + error ] (errors (jm ("a", jm ())) (jm ("a", jm ("`$MATCH`", patterns))))

        same [ "The $REST validator at field <root> must be the last element of an array." ] (errors (jt 1) (jt ("`$REST`", 1))))

    testcase "validate-names-in-any-culture" (fun () ->
        cultures (fun () ->
            same [ "Unknown validator $string at field <root>." ] (errors "x" "`$string`")
            same [ "Expected integer, but found string: x." ] (errors "x" "`$INTEGER`")

            same
                [ "Expected exactly 1 of integer, nil, but found string: x." ]
                (errors "x" (jt ("`$NOF`", 1, "`$INTEGER`", "`$NIL`")))))

    testcase "validate-names-unexpected-keys-as-they-are" (fun () ->
        same [ "Unexpected keys at field <root>: /a, b/" ] (errors (jm ("/a", 1, "b/", 2)) (jm ("c", 3)))

        // A map that names no key takes any, unless it says that it is closed.
        let defs = jm ("d", "`$STRING`")
        same [] (errors (jm ("a", 1)) (jm ("`$DEFS`", defs)))
        same [ "Unexpected keys at field <root>: a" ] (errors (jm ("a", 1)) (jm ("`$DEFS`", defs, "`$OPEN`", false)))

        // Only select's own tag is not one of a record's keys.
        for at, data, spec in
            [ "<root>", box (jm ("$KEY", 1, "a", 2)), box (jm ("a", 3))
              "x", jm ("x", jm ("$KEY", 1, "a", 2)), jm ("x", jm ("a", 3)) ] do
            same [ "Unexpected keys at field " + at + ": $KEY" ] (errors data spec))

    testcase "validate-has-no-command-of-transform" (fun () ->
        for name in [ "DELETE"; "COPY"; "KEY"; "META"; "MERGE"; "EACH"; "PACK" ] do
            same [ "Unknown validator $" + name + " at field a." ] (errors (jm ("a", 1)) (jm ("a", "`$" + name + "`")))

        same [ "Unexpected keys at field <root>: a" ] (errors (jm ("a", "x")) (jm ("a`$COPY`b", "x")))
        same [] (errors (jm ("a", 1)) (jm ("a", "`$ERRS`"))))

    testcase "validate-exact-as-a-key-goes" (fun () ->
        same (jm ("a", 1)) (validate (jm ("a", 1), jm ("`$EXACT`", 1)))
        let out, errs = collect (jm ("a", 1)) (jm ("x", jm ("`$EXACT`", 1, "b", 2))) []
        same (jm ("x", jm ("b", 2))) out
        same [ "Unexpected keys at field <root>: a" ] errs)

    testcase "validate-counts-with-any-number-type" (fun () ->
        for two in [ box 2; 2L; 2.0; 2m; 2uy ] do
            same [] (errors "x" (jt ("`$NOF`", two, "`$STRING`", "`$STRING`")))

            same
                [ "Expected exactly 2 of string, number, but found string: x." ]
                (errors "x" (jt ("`$NOF`", two, "`$STRING`", "`$NUMBER`")))

            same [] (errors "x" (jt ("`$NOF`", jm ("min", 1, "max", two), "`$STRING`", "`$NUMBER`"))))

    // A null reads as no value, so a default stays, and what has to be there is missing.
    testcase "validate-null-reads-as-no-value" (fun () ->
        let spec () = jm ("key", "", "base", "http://x", "retries", 3, "on", true)
        let nested () = jm ("o", spec (), "l", jt ("a", "b"))

        for data in [ jm (); jm ("key", null, "base", null, "retries", null, "on", null) ] do
            same (spec ()) (validate (data, spec ()))

        for data in [ jm (); jm ("o", null, "l", null); jm ("o", jm ("key", null), "l", jt (null, null)) ] do
            same (nested ()) (validate (data, nested ()))

        same (jm ("key", "k", "base", "", "retries", 0, "on", false)) (validate (jm ("key", "k", "base", "", "retries", 0, "on", false), spec ()))
        same (jm ("a", 1)) (validate (jm ("a", 1), jm ("a", null)))

        // A key whose spec is null is as unexpected as one without a spec.
        let found = errors (jm ("a", 1, "b", null)) (jm ("`$CHILD`", null))
        same [ "Unexpected keys at field <root>: b" ] found

        for data in [ jm (); jm ("v", null) ] do
            for need in [ "`$STRING`"; "`$NUMBER`"; "`$BOOLEAN`" ] do
                same 1 (errors data (jm ("v", need))).Count

            same 1 (errors data (jm ("v", jt ("`$EXACT`", "yes")))).Count)

    // A list command reads its value as it is, so there a null is one.
    testcase "validate-exact-tells-null-from-none" (fun () ->
        let exact = jm ("v", jt ("`$EXACT`", null))
        same (jm ("v", null)) (validate (jm ("v", null), exact))
        fails "Expected field v to be exactly equal to null, but found no value." (fun () -> validate (jm (), exact)))

    testcase "validate-keeps-a-null-that-a-spec-takes" (fun () ->
        for name in [ "`$ANY`"; "`$NULL`"; "`$NIL`" ] do
            same (jm ("a", null, "b", "x")) (validate (jm ("a", null, "b", "x"), jm ("a", name, "b", "`$STRING`")))
            same (jt (null, "x")) (validate (jt (null, "x"), jt (name, "`$STRING`"))))

    testcase "validate-apply-keeps-a-plain-text" (fun () ->
        for text in [ "a$~b"; "a$=b" ] do
            let spec = jm ("d", jt ("`$APPLY`", box (fun (value: string) -> "got " + value), text))
            same (jm ("d", "got " + text)) (validate (jm (), spec)))

    testcase "validate-instance" (fun () ->
        let spec = jm ("x", "`$INSTANCE`")
        same [] (errors (jm ("x", Uri "http://x")) spec)

        for value, found in [ box 1, "integer: 1"; jm (), "map: {}"; jt (), "list: []" ] do
            same [ "Expected field x to be instance, but found " + found + "." ] (errors (jm ("x", value)) spec))

    testcase "validate-extra" (fun () ->
        let even: Injector =
            fun inj _ _ _ ->
                let n = getprop (inj.DParent, inj.Key)
                if 0L <> (n :?> int64) % 2L then inj.Errs.Add("Odd at " + pathify (inj.Path, 1) + ": " + stringify n)
                n

        // A caller's own checker, in any case.
        same (jm ("n", 2)) (fst (collect (jm ("n", 2L)) (jm ("n", "`$EVEN`")) [ "$EVEN", even ]))
        let out, errs = collect (jm ("n", 3L)) (jm ("n", "`$even`")) [ "$even", even ]
        same (jt (jm ("n", 3), jt "Odd at n: 3")) (jt (out, errs))

        // One for a type's name counts in a trial too.
        for n, count in [ 2L, 0; 3L, 1 ] do
            same count (snd (collect (jm ("n", n)) (jm ("n", jt ("`$NOF`", 1, "`$NUMBER`"))) [ "$NUMBER", even ])).Count

        // A null takes a checker away.
        same [ "Unknown validator $STRING at field <root>." ] (snd (collect "x" "`$STRING`" [ "$STRING", null ])))

    testcase "validate-with-an-unknown-checker-checks-nothing" (fun () ->
        let data = jm ("a", "x")
        let out, errs = collect data (jm ("a", jt ("`$ONE`", "`$STRING`", "`$NIL`"), "b", "`$NUMBER`")) []
        same [ "Unknown validator $ONE at field a.0." ] errs
        same data out

        for spec, field in
            [ box (jt (1, "`$ONE`")), "1"
              jm ("y", jt (jt ("`$REST`", "`$ONE`"))), "y.0.1"
              jm ("y", jm ("`$ONE`", 1)), "y"
              jm ("`$REST`", jt "`$ONE`"), "`$REST`.0" ] do
            same [ "Unknown validator $ONE at field " + field + "." ] (errors (jm ()) spec))

    // A map's key is never a list's first item, whatever its text.
    testcase "validate-a-map-with-the-key-0" (fun () ->
        same [ "Unknown validator $NOPE at field b." ] (errors (jm ()) (jm ("0", "`$EXACT`", "b", "`$NOPE`"))))

let private selected () : unit =
    testcase "select-tags-and-gives-the-records" (fun () ->
        let first, second = jm ("a", 1), jm ("a", 2)
        let found = select (jm ("x", first, "y", second), jm ("a", 2))
        check (1 = found.Count && obj.ReferenceEquals(second, found[0])) "not the record itself"
        same (jm ("a", 2, "$KEY", "y")) second
        same (jt (jm ("a", 1, "$KEY", 0))) (select (jt (jm ("a", 1)), jm ("$KEY", 0)))
        same (jt ()) (select (null, jm ())))

    testcase "select-compares-in-any-culture" (fun () ->
        cultures (fun () ->
            for value, query in
                [ box 2.5m, jm ("`$LT`", 10L); 2.5, jm ("`$LIKE`", 2.5); "i", jm ("`$LIKE`", "^i$"); "I", jm ("`$LT`", "i") ] do
                same 1 (select (jt (jm ("a", value)), jm ("a", query))).Count))

    testcase "select-refuses-a-term-that-is-no-list" (fun () ->
        for name in [ "AND"; "OR" ] do
            let query = jm ("`$" + name + "`", 1)
            fails ("$" + name + " takes a list of queries, not: 1") (fun () -> select (jt (jm ("a", 1)), query)))

    testcase "select-by-a-pattern-of-keys" (fun () ->
        let records = jt (jm ("ab", 1), jm ("ab", "x"), jm ("zz", 2))
        same [ 0; 2 ] (select (records, jm ("`$MATCH`", jm ("^a", "`$INTEGER`"))) |> Seq.map (fun found -> getprop (found, "$KEY"))))

let run () : unit =
    injected ()
    transformed ()
    validated ()
    selected ()
