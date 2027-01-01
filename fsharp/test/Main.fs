// RUN: make test
// RUN-SOME: make test ONLY=getpath
module Voxgig.Struct.Test.Main

open Voxgig.Struct.Test.Suite

[<EntryPoint>]
let main args =
    only <- Array.tryHead args

    Corpus.run ()
    Minor.run ()
    Condense.run ()
    Shape.run ()
    Regex.run ()

    printfn "\n%d passed, %d failed" passcount failcount
    if 0 = failcount then 0 else 1
