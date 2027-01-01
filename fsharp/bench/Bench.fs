/// Times the core operations on a fixed tree and prints one line of JSON, the
/// contract of build/bench/README.md. Anything else goes to stderr.
module Voxgig.Struct.Bench

open System
open System.Collections.Generic
open System.Diagnostics
open Voxgig.Struct
open type Voxgig.Struct.StructUtils

let private setting (name: string) (standard: int) : int =
    match Int32.TryParse(Environment.GetEnvironmentVariable name) with
    | true, n -> n
    | _ -> standard

let private width = setting "BENCH_WIDTH" 5
let private depth = setting "BENCH_DEPTH" 6
let private warmup = setting "BENCH_WARMUP" 3
let private runs = setting "BENCH_RUNS" 21
let private lookups = setting "BENCH_GETPATH_ITERS" 2000

let rec private tree (depth: int) (leaf: int) : obj =
    if 0 = depth then
        leaf
    else
        let map = Dictionary<string, obj>()

        for index in 0 .. width - 1 do
            map["k" + string index] <- tree (depth - 1) leaf

        map

/// What each run adds to, so that none of its work can be left out.
let mutable private sink = 0L

let private measure (op: string, units: int64, body: unit -> int) : obj =
    let run () = sink <- sink + int64 (body ())

    for _ in 1..warmup do
        run ()

    let times =
        Array.init runs (fun _ ->
            let watch = Stopwatch.StartNew()
            run ()
            watch.Elapsed.TotalMilliseconds)
        |> Array.sort

    jm ("op", op, "runs", runs, "unit_count", units, "min_ms", times[0], "median_ms", times[runs / 2], "mean_ms", Array.average times)

[<EntryPoint>]
let main _ =
    let nodes = Seq.init (depth + 1) (pown (int64 width)) |> Seq.sum
    let plain, first, second = tree depth 0, tree depth 1, tree depth 2
    let path = String.Join(".", Array.create depth "k0")
    let given (value: obj) = if isNull value then 0 else 1

    let count: WalkApply =
        fun _ value _ path ->
            sink <- sink + int64 path.Length
            value

    let ops =
        [| "clone", nodes, (fun () -> given (clone plain))
           "walk", nodes, (fun () -> given (walk (plain, before = count)))
           "merge", nodes, (fun () -> given (merge (jt (first, second))))
           "stringify", nodes, (fun () -> (stringify plain).Length)
           "getpath", int64 lookups, (fun () -> Seq.init lookups (fun _ -> given (getpath (plain, path))) |> Seq.sum) |]
        |> Array.map measure

    let pars = jm ("width", width, "depth", depth, "warmup", warmup, "runs", runs, "getpath_iters", lookups)
    let runtime = ".NET " + string Environment.Version
    printfn "%s" (jsonify (jm ("lang", "fsharp", "runtime", runtime, "nodes", nodes, "params", pars, "ops", jt ops), 0))
    eprintfn "fsharp: sink=%d" sink
    0
