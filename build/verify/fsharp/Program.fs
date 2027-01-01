// Universal struct smoke: getpath({ db: { host: "localhost" } }, "db.host").
open type Voxgig.Struct.StructUtils

let got = getpath (jm ("db", jm ("host", "localhost")), "db.host")

if got = box "localhost" then
    printfn "OK fsharp: getpath(db.host) = localhost"
else
    eprintfn "FAIL fsharp: getpath(db.host) = %A (want localhost)" got
    exit 1
