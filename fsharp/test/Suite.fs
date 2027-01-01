/// The harness, the bridge to voxgig/omni and the helpers of every test.
///
/// No third-party test framework, as in omni's own F# port: a check that
/// fails raises, and the program ends with the number that did.
module Voxgig.Struct.Test.Suite

open System
open System.Collections
open System.Collections.Generic
open System.Globalization
open System.IO
open Voxgig.Omni
open Voxgig.Omni.Util
open type Voxgig.Struct.StructUtils

let mutable only: string option = None
let named = HashSet<string>()
let mutable passcount = 0
let mutable failcount = 0

let testcase (name: string) (body: unit -> unit) : unit =
    named.Add name |> ignore

    if only |> Option.forall name.Contains then
        try
            body ()
            passcount <- passcount + 1
            printfn "ok   - %s" name
        with err ->
            failcount <- failcount + 1
            printfn "FAIL - %s\n%O" name err

let check (holds: bool) (what: string) : unit =
    if not holds then
        failwith what

/// omni's value in this library's model. The corpus writes 1 and 1.0 alike, so
/// `whole` says which .NET type a whole number gets.
let rec tostruct (whole: double -> obj) (value: obj) : obj =
    match value with
    | JMap map ->
        let out = Dictionary<string, obj>()

        for entry in map do
            out[entry.Key] <- tostruct whole entry.Value

        out
    | JList list -> List<obj>(Seq.map (tostruct whole) list)
    | :? Absent -> NONE
    | :? double as n when n = floor n && abs n <= 9007199254740992.0 -> whole n
    | _ -> value

/// This library's value in omni's model. What has no JSON form, such as a
/// function, becomes its text.
let rec toomni (value: obj) : obj =
    match value with
    | null -> null
    | _ when Object.ReferenceEquals(value, NONE) -> Absent.Mark
    | :? string
    | :? bool -> value
    | JNum n -> n
    | JMap map ->
        let out = Dictionary<string, obj>()

        for entry in map do
            out[entry.Key] <- toomni entry.Value

        out
    | :? IEnumerable as items -> List<obj>(items |> Seq.cast<obj> |> Seq.map toomni)
    | _ -> stringify value

/// Equal as JSON, where 1 and 1.0 are the same number.
let same (want: obj) (got: obj) : unit =
    check
        (deepequal (toomni want) (toomni got))
        ("  expected: " + stringify (toomni want) + "\n  actual:   " + stringify (toomni got))

let amap (pairs: (string * obj) list) : Dictionary<string, obj> =
    let out = Dictionary<string, obj>()

    for key, value in pairs do
        out[key] <- value

    out

let alist (items: obj list) : List<obj> = List<obj>(items)

/// The error that `body` has to raise.
let fails (part: string) (body: unit -> obj) : unit =
    let message =
        try
            Error(body ())
        with :? Voxgig.Struct.StructError as err ->
            Ok err.Message

    match message with
    | Ok text -> check (text.Contains part) ("the error lacks [" + part + "]: " + text)
    | Error got -> failwith ("no error, but: " + stringify got)

let inculture (name: string) (body: unit -> unit) : unit =
    let saved = CultureInfo.CurrentCulture
    CultureInfo.CurrentCulture <- CultureInfo name

    try
        body ()
    finally
        CultureInfo.CurrentCulture <- saved

/// Runs `body` under each culture. German and Swedish write 2,5, and Swedish a
/// minus sign that is no hyphen. In Turkish the small letter of I has no dot.
let cultures (body: unit -> unit) : unit =
    for name in [ "de-DE"; "sv-SE"; "tr-TR"; "en-US" ] do
        inculture name body

/// The shared corpus, found from the folder of the test program upwards.
let corpusfile: string =
    let rec up (dir: DirectoryInfo) =
        if isNull dir then
            failwith "struct: build/test/test.json not found"

        let found = Path.Combine(dir.FullName, "build", "test", "test.json")
        if File.Exists found then found else up dir.Parent

    up (DirectoryInfo AppContext.BaseDirectory)

/// The client of the `check` group. What it answers shows which options it has.
let rec client (options: obj) : Provider =
    let words (value: obj) (path: string) (none: string) : string =
        match getpath (value, path) with
        | null -> none
        | found -> stringify found

    let answer: Subject =
        fun args ->
            let foo, bar = words options "foo" "", words args[0] "meta.bar" "0"
            amap [ "zed", box ("ZED" + foo + "_" + bar) ]

    { Provider.Empty with
        Subject = fun name -> if "check" = name then Some answer else None
        Client = Some client
        Contextify = Some id
        Inject = Some(fun options store -> inject (options, store) |> ignore) }

let spec: obj = Runner.loadspec corpusfile
let pack: Runner.RunPack = (Runner.makeRunner spec Provider.Empty).Run "struct"

/// Part of the library's section, in its own model.
let section (path: string) : obj =
    tostruct (int64 >> box) (Util.getpath pack.Spec (List.ofArray (path.Split '.')))

/// A named value of a corpus entry. A null is not the same as none.
let at (name: string) (entry: obj) : obj =
    match entry with
    | JMap map when map.ContainsKey name -> map[name]
    | _ -> NONE

let optional (read: obj -> 'T) (name: string) (entry: obj) : 'T option =
    match at name entry with
    | value when Object.ReferenceEquals(value, NONE) -> None
    | value -> Some(read value)

let whole: obj -> int = Convert.ToInt32

/// Puts what the subject changed in place back into the runner's own argument,
/// where `match.args` looks for it.
let private writeback (target: obj) (source: obj) : unit =
    match target, toomni source with
    | JMap target, JMap source ->
        target.Clear()

        for entry in source do
            target[entry.Key] <- entry.Value
    | JList target, JList source ->
        target.Clear()
        Seq.iter target.Add source
    | _ -> ()

/// Runs a group of the corpus, with its whole numbers as int64 and then as double.
let private runs (flags: Flags) (group: string) (subject: obj -> obj) : unit =
    testcase (group.Replace('.', '-')) (fun () ->
        let testspec = Util.getpath pack.Spec (List.ofArray (group.Split '.'))

        for form in [ int64 >> box; box ] do
            let called: Subject =
                fun args ->
                    let entry = tostruct form args[0]
                    let found = subject entry
                    writeback args[0] entry
                    toomni found

            pack.RunSetFlags(testspec, flags, called))

/// A group whose nulls arrive as marks.
let marked (group: string) (subject: obj -> obj) : unit = runs Flags.Default group subject

/// A group whose nulls stay nulls.
let plain (group: string) (subject: obj -> obj) : unit = runs Flags.NoNull group subject
