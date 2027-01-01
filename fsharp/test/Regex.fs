/// The regex functions beside the corpus: flags, a compiled pattern, a function
/// for a replacement, and the panel of hard patterns that every port runs.
module Voxgig.Struct.Test.Regex

open System
open System.Diagnostics
open System.Text.RegularExpressions
open Voxgig.Struct.Test.Suite
open type Voxgig.Struct.StructUtils

let private functions () : unit =
    testcase "regex-flags" (fun () ->
        for flags, pattern, text, found in
            [ "", "^b$", "a\nB", false
              "i", "^b$", "a\nB", false
              "im", "^b$", "a\nB", true
              "gu", "b", "b", true
              "s", "a.b", "a\nb", true
              "", "a.b", "a\nb", false ] do
            same found (re_test (re_compile (pattern, flags), text))

        let refused =
            try
                re_compile ("a", "x") |> ignore
                false
            with :? ArgumentException ->
                true

        check refused "the flag x")

    testcase "regex-takes-a-compiled-pattern-or-a-text" (fun () ->
        let text, both = "a1 b22", "([a-z])([0-9]+)"
        let compiled = re_compile both
        same (jt ("a1", "a", "1")) (re_find (compiled, text))
        same (jt (jt ("a1", "a", "1"), jt ("b22", "b", "22"))) (re_find_all (compiled, text))
        same "1a 22b" (re_replace (compiled, text, "$2$1"))
        let swap (found: string[]) = found[2] + found[1]
        same "1a 22b" (re_replace (compiled, text, swap))
        same "1a 22b" (re_replace (both, text, swap))
        check (isNull (re_find (compiled, "-"))) "a match"
        same [] (re_find_all (both, "-"))
        same (jt ("b", null, "b")) (re_find ("(a)|(b)", "b")))

    testcase "regex-ignores-the-culture" (fun () ->
        cultures (fun () ->
            same true (re_test (re_compile ("^FILE$", "i"), "file"))
            same true (re_test ("(?i)^FILE$", "file"))))

/// What the engine makes of each pattern, for a person to compare. Not a check.
let private panel () : unit =
    let record (label: string) (body: unit -> obj) : unit =
        let watch = Stopwatch.StartNew()

        let outcome =
            try
                "OK | " + jsonify (body (), 0)
            with err ->
                "ERR | " + err.GetType().Name + ": " + err.Message

        printfn "[regex-discovery] %s | %.2fms | %s" label watch.Elapsed.TotalMilliseconds outcome

    testcase "regex-pathological" (fun () ->
        let many = String('a', 22)
        record "P1_redos_nested_plus" (fun () -> re_test ("^(a+)+$", many + "!"))
        record "P2_redos_alt_overlap" (fun () -> re_test ("^(a|aa)+$", many + "!"))
        record "P3_empty_repeat_replace" (fun () -> re_replace ("a*", "abc", "X"))
        record "P4_unicode_replace_dot" (fun () -> re_replace ("\\.", "caf\u00e9.au.lait", "/"))
        record "P5_unicode_find_codepoint" (fun () -> jt (Seq.cast<obj> (re_find ("\u00e9", "caf\u00e9 au lait")) |> Array.ofSeq))
        record "P6_deep_nesting_compile" (fun () -> re_test (String('(', 40) + "a" + String(')', 40), "a"))
        record "P7_big_bounded_quantifier" (fun () -> re_test ("^a{0,10000}b$", String('a', 10) + "b"))
        record "P8_invalid_pattern" (fun () -> re_compile "[abc")
        record "P9_backref_re2_forbidden" (fun () -> re_test ("^(a+)\\1$", "aaaa"))
        record "P10_find_all_zero_width" (fun () -> jt (re_find_all ("a*", "bbb") |> Array.map (fun found -> box found[0]))))

let run () : unit =
    functions ()
    panel ()
