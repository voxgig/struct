/- The shared corpus, run on the shared runner.

   The in-situ runner - a JSON reader, `fixJson`, `eqv`, `matchval`,
   `doMatch`, `resolveArgs`, `checkResult` and `handleError`, all of it this
   port's own copy of omni's algorithm - is gone. Every group is driven
   through voxgig/omni, so this file only says WHICH subject answers each
   group and with which flags.

   omni is consumed as a local checkout: the Makefile copies `Omni.lean` into
   `.omni-build/`, which `lakefile.toml` declares as a lean_lib the RUNNER
   depends on. `lake build VoxgigStruct` compiles the library alone, and
   nothing shipped names omni (register 4.13).

   Flags mirror canonical: typescript/test/utility/StructUtility.test.ts. -/

import VoxgigStruct
import Omni

open VoxgigStruct

def nullmark : String := "__NULL__"

-- ---------------- the bridge ----------------

/-- omni's runner is PURE (`Except String Unit`); this port's library runs in
`IO`, because its node heap is a set of `IO.Ref`s. The subject callback is the
one place the two meet, so it runs the action with `unsafeIO` - the escape
hatch Lean provides for exactly this. Test code only: nothing in `src/` uses
it. -/
unsafe def runsioImpl {α : Type} [Inhabited α] (ctx : Ctx) (act : SIO α)
    : Except String α :=
  match unsafeIO (act.run ctx) with
  | .ok value => .ok value
  | .error err => .error err.toString

@[implemented_by runsioImpl]
opaque runsio {α : Type} [Inhabited α] (ctx : Ctx) (act : SIO α) : Except String α

/-- omni's model -> this port's. Both draw the same absent/null distinction
(`.noval` is canonical `undefined`), so nothing is guessed. Nodes are built
through `newList` / `emptyMap`, so what a subject receives is a real heap node
it may rewrite in place. -/
partial def tostruct (value : Omni.Val) : SIO Value := do
  match value with
  | none => pure .noval
  | some .null => pure .null
  | some (.bool b) => pure (.bool b)
  | some (.num n) => pure (.num n.toFloat)
  | some (.str t) => pure (.str t)
  | some (.arr entries) => do
    let mut out : Array Value := #[]
    for entry in entries do
      out := out.push (← tostruct (some entry))
    newList out
  | some (.obj kvs) => do
    let m ← emptyMap
    for kv in kvs.toArray do
      let _ ← setprop m (.str kv.1) (← tostruct (some kv.2))
    pure m

/-- This port's model -> omni's. A function or a sentinel has no JSON form and
omni only ever stringifies one, so it becomes its own rendering rather than
silently collapsing to null. -/
partial def toomni (value : Value) : SIO Omni.Val := do
  match value with
  | .noval => pure none
  | .null => pure (some Lean.Json.null)
  | .bool b => pure (some (Lean.Json.bool b))
  | .num n => pure (some (
      -- Whole values keep their integer spelling; anything else takes the
      -- shortest digits that read back as it. `JsonNumber.fromFloat?` goes
      -- through `Float.toString`, which keeps six decimals.
      if n == n.floor && n.abs < 9007199254740992.0 then
        Lean.Json.num (Lean.JsonNumber.fromInt (Int.ofNat n.abs.toUInt64.toNat
          |> fun m => if n < 0.0 then -m else m))
      else if n.isFinite then
        let (digits, n10) := shortestDigits n.abs
        let shift : Int := n10 - digits.length
        let m : Int := Int.ofNat (digits.toNat! * 10 ^ shift.toNat)
        Lean.Json.num ⟨if n < 0.0 then -m else m, (-shift).toNat⟩
      else Lean.Json.null))
  | .str t => pure (some (Lean.Json.str t))
  | .list id => do
    let mut out : Array Lean.Json := #[]
    for item in (← listItems id) do
      out := out.push ((← toomni item).getD Lean.Json.null)
    pure (some (Lean.Json.arr out))
  | .map id => do
    let mut out : List (String × Lean.Json) := []
    for (k, v) in (← mapEntries id) do
      out := (k, (← toomni v).getD Lean.Json.null) :: out
    pure (some (Lean.Json.mkObj out.reverse))
  | .func _ => pure (some (Lean.Json.str "[Function]"))
  | .sentinel tag => pure (some (Lean.Json.str ("`$" ++ tag ++ "`")))

/-- Order-independent deep equality, through omni's own rule so the
hand-written comparisons below match the way every group is checked. -/
def eqv (a b : Value) : SIO Bool := do
  pure (Omni.deepequal (← toomni a) (← toomni b))

-- ---------------- result tracking ----------------

initialize npass : IO.Ref Nat ← IO.mkRef 0
initialize nfail : IO.Ref Nat ← IO.mkRef 0
initialize failures : IO.Ref (List String) ← IO.mkRef []

def record (group : String) (ok : Bool) (msg : String) : IO Unit := do
  if ok then npass.modify (· + 1)
  else do
    nfail.modify (· + 1)
    failures.modify (("FAIL " ++ group ++ " - " ++ msg) :: ·)

def omapV (kvs : List (String × Value)) : SIO Value := do
  let m ← emptyMap
  for (k, v) in kvs do
    let _ ← setprop m (.str k) v
  pure m

def getpropRawPub (e : Value) (k : String) : SIO Value := do
  match e with
  | .map id => pure ((omapGet (← mapEntries id) k).getD .noval)
  | _ => pure .noval

-- ---------------- running a group ----------------

initialize runpack : IO.Ref (Option Omni.RunPack) ← IO.mkRef none

/-- Each group is one assertion: omni stops at its first failing entry and
reports the index, the entry and both values.

The subject is handed omni's arguments converted into this port's heap nodes,
and hands the converted arguments BACK - `match.args` asserts an in-place
rewrite in eight of `minor/setpath`'s nine entries and all six of
`merge/integrity`, and Lean is pure, so nothing this port does to a node is
visible through omni's argument list. rust, cpp, ocaml, elixir, haskell,
clojure, scala and swift needed the same entry point for the same reason. -/
def runSet (group : String) (node : Value) (subject : List Value → SIO Value)
    (flagNull : Bool := true) : SIO Unit := do
  let ctx ← read
  let pack ← match (← runpack.get) with
    | some pack => pure pack
    | none => throw (IO.userError "runner not started")
  let spec := (← toomni node).getD Lean.Json.null
  let call : Omni.SubjectArgs := fun cells =>
    runsio ctx (do
      let mut built : List Value := []
      for cell in cells do
        built := (← tostruct cell) :: built
      let args := built.reverse
      let res ← subject args
      let mut back : List Omni.Val := []
      for arg in args do
        back := (← toomni arg) :: back
      pure (back.reverse, ← toomni res))
  match pack.runsetflagsargs spec { null := flagNull, name := some group } call with
  | .ok () => record group true ""
  | .error message => record group false message

/-- `merge.basic`, `inject.basic` and `transform.basic` are single entries, not
sets, so the runner cannot drive them. Compared here, through omni's own
deepequal so the rule is the one every group uses. -/
def runSingle (group : String) (node : Value) (actualFn : Value → SIO Value) : SIO Unit := do
  try
    let expected ← getpropRawPub node "out"
    let actual ← actualFn (← getpropRawPub node "in")
    if ← eqv expected actual then record group true ""
    else
      record group false
        ("Expected: " ++ (← stringify expected) ++ ", got: " ++ (← stringify actual))
  catch e => record group false e.toString

-- ---------------- arg helpers ----------------

def arg1 (f : Value → SIO Value) : List Value → SIO Value :=
  fun args => f (args.headD .noval)

def vget (vin : Value) (k : String) : SIO Value := do
  match vin with
  | .map id => pure ((omapGet (← mapEntries id) k).getD .noval)
  | _ => pure .noval

def vhas (vin : Value) (k : String) : SIO Bool := do
  match vin with
  | .map id => pure (omapHas (← mapEntries id) k)
  | _ => pure false

-- ---------------- test groups ----------------

def nullModifier : ModifyFn := fun v key parent _inj => do
  if v == .str nullmark then
    let _ ← setprop parent key .null
  else match v with
    | .str s =>
      let _ ← setprop parent key (.str (s.replace nullmark "null"))
    | _ => pure ()

def runWalkLog (group : String) (node : Value) : SIO Unit := do
  try
    let testData ← clone node
    let log ← emptyList
    let walklog : WalkFn := fun key v parent path => do
      let ks ← if isNullish key then stringify .noval else stringify key
      let vs ← stringify v
      let ps ← if isNullish parent then stringify .noval else stringify parent
      let ts ← pathify path
      let n ← size log
      let _ ← setprop log (vInt n)
        (.str ("k=" ++ ks ++ ", v=" ++ vs ++ ", p=" ++ ps ++ ", t=" ++ ts))
      pure v
    let _ ← walk (← getpropRawPub testData "in") (after := some walklog)
    let expected ← getprop (← getpropRawPub testData "out") (.str "after")
    if ← eqv expected log then record group true ""
    else
      record group false
        ("Expected: " ++ (← stringify expected) ++ ", got: " ++ (← stringify log))
  catch e => record group false e.toString

def walkCopySubject (vin : Value) : SIO Value := do
  let cur ← IO.mkRef (← newList #[.noval])
  let walkcopy : WalkFn := fun key v _parent path => do
    if isNullish key then do
      let seed ← if ismap v then emptyMap else if islist v then emptyList else pure v
      cur.set (← newList #[seed])
      pure v
    else do
      let i ← size path
      let iN := i.toNat
      let nv ← if isnode v then do
          match (← cur.get) with
          | .list r => do
            let mut xs ← listItems r
            while xs.size <= iN do
              xs := xs.push .noval
            let n ← if ismap v then emptyMap else emptyList
            xs := xs.set! iN n
            setListItems r xs
            pure n
          | _ => pure v
        else pure v
      let tgt ← getelem (← cur.get) (vInt (i - 1))
      let _ ← setprop tgt key nv
      pure v
  let _ ← walk vin (before := some walkcopy)
  getelem (← cur.get) (.num 0.0)

def walkDepthSubject (vin : Value) : SIO Value := do
  let top ← IO.mkRef Value.noval
  let curr ← IO.mkRef Value.noval
  let copy : WalkFn := fun key v _parent _path => do
    if isNullish key || isnode v then do
      let child ← if islist v then emptyList else emptyMap
      if isNullish key then do
        top.set child
        curr.set child
      else do
        let _ ← setprop (← curr.get) key child
        curr.set child
    else
      let _ ← setprop (← curr.get) key v
    pure v
  let _ ← walk (← vget vin "src") (before := some copy) (maxdepth := ← vget vin "maxdepth")
  top.get

-- ---------------- condense: what the corpus cannot express ----------------

-- Identity, sharing and the immutability contract, as canonical's
-- `condense-*` tests check them.

def expectOk (ok : Bool) (what : String) : SIO Unit :=
  if ok then pure () else throw (IO.userError what)

def runLocal (group : String) (act : SIO Unit) : SIO Unit := do
  try
    act
    record group true ""
  catch e => record group false e.toString

def raisesImmutable (act : SIO Value) : SIO Bool := do
  try
    let _ ← act
    pure false
  catch e =>
    pure (decide ((e.toString.splitOn "immutable").length > 1))

def raisesWith (act : SIO Value) (part : String) : SIO Bool := do
  try
    let _ ← act
    pure false
  catch e =>
    pure (decide ((e.toString.splitOn part).length > 1))

def compactJson (v : Value) : SIO String := do
  jsonify v (flags := ← jm [.str "indent", .num 0.0])

def nodeCount (cd : Value) : SIO Int := do
  size (← getpropRawPub cd "node")

def isNum (n : Float) (v : Value) : Bool :=
  match v with
  | .num x => x == n
  | _ => false

def runCondenseLocal : SIO Unit := do
  runLocal "condense.deterministic" do
    let mk : SIO Value := do
      jm [.str "b", ← jm [.str "m", .str "GET"], .str "a", ← jm [.str "m", .str "GET"],
        .str "l", ← jt [.num 1.0, .str "x", .bool true]]
    let s1 ← compactJson (← condense (← mk))
    let s2 ← compactJson (← condense (← mk))
    expectOk (s1 == s2) "condense is not deterministic"
    let reordered ← jm [.str "l", ← jt [.num 1.0, .str "x", .bool true],
      .str "a", ← jm [.str "m", .str "GET"], .str "b", ← jm [.str "m", .str "GET"]]
    let s3 ← compactJson (← condense reordered)
    expectOk (s1 == s3) "insertion order changed the bytes"

  runLocal "condense.shares-identical-subtrees" do
    let xm : SIO Value := jm [.str "m", .str "GET", .str "p", .str "/1"]
    let one ← nodeCount (← condense (← jm [.str "x", ← xm]))
    let two ← nodeCount (← condense (← jm [.str "x", ← xm, .str "y", ← xm]))
    expectOk (one == two) "a second identical subtree added nodes"
    let three ← nodeCount (← condense (← jm [.str "x", ← jm [.str "m", .str "GET"],
      .str "y", ← jm [.str "m", .str "PUT"], .str "z", ← jm [.str "m", .str "POST"]]))
    expectOk (decide (three > two)) "distinct subtrees added no nodes"

  runLocal "condense.round-trips-by-value" do
    let src ← jm [.str "a", ← jm [.str "b",
      ← jt [.num 1.0, .str "x", .bool true, .null, ← emptyMap]], .str "c", .str "z"]
    expectOk (← eqv (← expand (← condense src)) src) "expand did not give back the value"

  runLocal "condense.getpath-is-transparent" do
    let src ← jm [.str "entity", ← jm [.str "p", ← jm [.str "op",
      ← jm [.str "list", ← jm [.str "method", .str "GET"]]]]]
    let cd ← condense src
    let path ← jt [.str "entity", .str "p", .str "op", .str "list"]
    expectOk (← eqv (← getpath cd path) (← getpath src path)) "a node read differs"
    let leaf ← getpath cd (← jt [.str "entity", .str "p", .str "op", .str "list", .str "method"])
    expectOk (leaf == .str "GET") "a leaf read differs"
    let miss ← getpath cd (← jt [.str "entity", .str "nope"])
    expectOk (isNoval miss) "a miss is not absent"

  runLocal "condense.view-reads-without-materialising" do
    let cd ← condense (← jm [.str "entity", ← jm [.str "a", ← jm [.str "v", .num 1.0],
      .str "b", ← jm [.str "v", .num 2.0]], .str "other", .num 9.0])
    let v ← condenseview cd
    expectOk ((← v.keys (.str "entity")) == #["a", "b"]) "keys"
    let e ← CondenseView.«at» v (.str "entity")
    let b ← CondenseView.«at» e (.str "b")
    expectOk (isNum 2.0 (← b.get (.str "v"))) "at then get"
    expectOk (← v.has (.str "entity.a")) "has entity.a"
    expectOk (!(← v.has (.str "entity.zz"))) "has entity.zz"
    expectOk ((← v.size) == 2) "size"

  runLocal "condense.value-copies-and-ref-shares" do
    let v ← condenseview (← condense (← jm [.str "a", ← jm [.str "m", .str "GET"],
      .str "b", ← jm [.str "m", .str "GET"]]))
    -- a and b share one node; get must not let that be observed.
    let x ← v.get (.str "a")
    let y ← v.get (.str "b")
    expectOk (← eqv x y) "a and b differ"
    expectOk (x != y) "get handed out one node twice"
    let _ ← setprop x (.str "m") (.str "MUTATED")
    let m ← getprop (← v.get (.str "b")) (.str "m")
    expectOk (m == .str "GET") "a mutation reached another read"
    let r1 ← (← CondenseView.«at» v (.str "a")).ref
    let r2 ← (← CondenseView.«at» v (.str "a")).ref
    expectOk (r1 == r2) "ref did not share"

  runLocal "condense.preserves-proto-named-keys-and-values" do
    let asValue ← jm [.str "x", .str "__proto__"]
    expectOk (← eqv (← expand (← condense asValue)) asValue) "a value named __proto__"
    let asKey ← jm [.str "__proto__", .num 1.0]
    let shown ← compactJson (← expand (← condense asKey))
    expectOk (shown == "{\"__proto__\":1}") "a key named __proto__"

  runLocal "condense.getpath-matches-plain-on-null-and-options" do
    let plain ← jm [.str "a", .null]
    let viaCondensed ← getpath (← condense plain) (.str "a")
    let viaPlain ← getpath plain (.str "a")
    expectOk (isNoval viaCondensed && isNoval viaPlain) "a stored null is not absent"
    let store ← jm [.str "base", ← jm [.str "x", .num 1.0]]
    let d : InjDef := { dBase := .str "base" }
    let baseCondensed ← getpath (← condense store) (.str "x") (.idef d)
    let basePlain ← getpath store (.str "x") (.idef d)
    expectOk (isNum 1.0 baseCondensed && isNum 1.0 basePlain) "base was ignored"

  -- Unary + would accept these; an ordinary list lookup does not, so
  -- condensing must not change which value a path selects.
  runLocal "condense.list-keys-are-canonical-integers" do
    let plain ← jm [.str "l", ← jt [.num 10.0, .num 20.0]]
    let cd ← condense plain
    for k in ["01", "1e0", " 1", "+1", "1.0", "-0"] do
      let path ← jt [.str "l", .str k]
      expectOk (← eqv (← getpath cd path) (← getpath plain path)) ("list key " ++ k)
    let one ← getpath cd (← jt [.str "l", .str "1"])
    expectOk (isNum 20.0 one) "list key 1"

  runLocal "condense.symbols-sort-by-code-point" do
    let ffff := String.singleton (Char.ofNat 0xFFFF)
    let astral := String.singleton (Char.ofNat 0x10000)
    let sym ← getpropRawPub (← condense (← jm [.str "a", .str astral, .str "b", .str ffff])) "sym"
    let syms ← listItemsOf sym
    let position (s : String) : Nat := (syms.toList.takeWhile (fun x => x != Value.str s)).length
    let shown ← compactJson sym
    expectOk (decide (position ffff < position astral))
      ("symbol table is not in code-point order: " ++ shown)

  runLocal "condense.astral-keys-resolve" do
    let fullwidth := String.singleton (Char.ofNat 0xFF21)
    let grin := String.singleton (Char.ofNat 0x1F600)
    let cd ← condense (← jm [.str fullwidth, .num 1.0, .str grin, .num 2.0])
    expectOk (isNum 2.0 (← getpath cd (← jt [.str grin]))) "the astral key"
    expectOk (isNum 1.0 (← getpath cd (← jt [.str fullwidth]))) "the BMP key"
    expectOk (isNum 2.0 (← (← condenseview cd).get (.str grin))) "the astral key through a view"

  runLocal "condense.invalid-key-mutations-stay-no-ops" do
    let cd ← condense (← jm [.str "a", .num 1.0])
    expectOk ((← delprop cd .noval) == cd) "delprop with an invalid key"
    expectOk ((← setprop cd .noval (.num 1.0)) == cd) "setprop with an invalid key"
    expectOk (← raisesImmutable (delprop cd (.str "sym"))) "a valid delprop did not raise"

  runLocal "condense.is-immutable" do
    let cd ← condense (← jm [.str "a", .num 1.0])
    expectOk (← raisesImmutable (setpath cd (.str "a") (.num 2.0))) "setpath"
    expectOk (← raisesImmutable (setprop cd (.str "a") (.num 2.0))) "setprop"
    expectOk (← raisesImmutable (delprop cd (.str "sym"))) "delprop"
    let e ← expand cd
    let _ ← setpath e (.str "a") (.num 2.0)
    expectOk (isNum 2.0 (← getprop e (.str "a"))) "the expanded copy is not mutable"

-- ---------------- scope: what a block allocates is released ----------------

def ctxSizes : SIO (List Nat) := do
  let ctx ← read
  pure [(← ctx.valueHeap.get).size, (← ctx.funcReg.get).size,
    (← ctx.modifyReg.get).size, (← ctx.injHeap.get).size]

def runScopeLocal : SIO Unit := do
  let data ← jm [.str "a", .num 1.0, .str "b",
    ← jt [← jm [.str "x", .str "p"], ← jm [.str "x", .str "q"]]]
  let spec ← jm [.str "c", .str "`a`", .str "d",
    ← jt [.str "`$EACH`", .str "b", ← jm [.str "y", .str "`$COPY`"]]]
  let vspec ← jm [.str "a", .str "`$NUMBER`", .str "b",
    ← jt [.str "`$CHILD`", ← jm [.str "x", .str "`$STRING`"]]]
  let expected ← compactJson (← transform data spec)
  let calls : SIO Value := do
    let out ← compactJson (← transform data spec)
    let _ ← validate data vspec
    pure (.bool (out == expected))
  let n := 200

  runLocal "scope.releases-the-heap" do
    let _ ← scope calls
    let warm ← ctxSizes
    let mut kept := true
    for _ in [0:n] do
      kept := kept && (← scope calls) == .bool true
    expectOk kept "a scoped call gave a wrong result"
    let afterScope ← ctxSizes
    expectOk (afterScope == warm)
      s!"sizes after {n} scoped calls {afterScope}, after the warm-up {warm}"
    for _ in [0:n] do
      let _ ← calls
    let unscoped ← ctxSizes
    expectOk (unscoped != afterScope) "the same calls unscoped did not grow the heap"

  runLocal "scope.copies-out" do
    let out ← scope (transform data spec)
    expectOk ((← compactJson out) == expected) "a node result did not survive"
    let old ← jm [.str "k", .num 0.0]
    let _ ← scope do
      setprop old (.str "k") (← jm [.str "z", ← jt [.num 1.0, .num 2.0]])
    let want ← jm [.str "k", ← jm [.str "z", ← jt [.num 1.0, .num 2.0]]]
    expectOk ((← compactJson old) == (← compactJson want))
      "a write into an older node did not survive"
    let inner ← scope (scope (jm [.str "n", ← jm [.str "deep", .bool true]]))
    expectOk ((← getpath inner (.str "n.deep")) == .bool true)
      "a nested result did not survive both scopes"

  -- Each stale handle is read only after a later allocation has reused its
  -- index, which is where an unchecked heap answers with another node.
  let stale := "used after the scope"
  runLocal "scope.stale-node-raises" do
    let held ← IO.mkRef Value.noval
    let _ ← scope do
      held.set (← jm [.str "k", .str "inner"])
      pure .noval
    let other ← jm [.str "k", .str "other"]
    let h ← held.get
    expectOk (← raisesWith (getprop h (.str "k")) stale)
      "a node kept past its scope was read without raising"
    expectOk (← raisesWith (setprop h (.str "k") (.num 1.0)) stale)
      "a node kept past its scope was written without raising"
    expectOk ((← getprop other (.str "k")) == .str "other")
      "the node now at that index does not read as itself"
    let outside ← jm [.str "k", .str "outside"]
    held.set outside
    let _ ← scope (jm [.str "k", .str "made"])
    expectOk ((← getprop (← held.get) (.str "k")) == .str "outside")
      "a node made outside every scope did not read after one"

  runLocal "scope.stale-func-raises" do
    let held ← IO.mkRef 0
    let _ ← scope do
      held.set (← registerFunc fun _ _ _ _ => pure (.str "inner"))
      pure .noval
    let _ ← registerFunc fun _ _ _ _ => pure (.str "other")
    let inj ← getDummyInj
    expectOk (← raisesWith (callFunc (← held.get) inj .noval "" .noval) stale)
      "a function id kept past its scope was called without raising"
    let outside ← registerFunc fun _ _ _ _ => pure (.str "outside")
    let _ ← scope (do let _ ← registerFunc fun _ _ _ _ => pure .noval; pure .noval)
    expectOk ((← callFunc outside inj .noval "" .noval) == .str "outside")
      "a function registered outside every scope did not call after one"

  runLocal "scope.survivors-resolve" do
    let old ← jm [.str "k", .noval]
    let out ← scope do
      let _ ← setprop old (.str "k") (← jm [.str "via", .str "older"])
      jm [.str "via", .str "result"]
    let _ ← scope (do let _ ← jm [.str "filler", .num 1.0]; pure .noval)
    let _ ← jm [.str "filler", .num 2.0]
    expectOk ((← getprop out (.str "via")) == .str "result")
      "a handle that left through the result did not resolve"
    expectOk ((← getpath old (.str "k.via")) == .str "older")
      "a handle that left through an older node did not resolve"

  runLocal "scope.client-built-inside" do
    let call ← IO.mkRef (fun (_ : Unit) => (pure .noval : SIO Value))
    let _ ← scope do
      let config ← jm [.str "base", .str "http://x", .str "entity",
        ← jm [.str "planet", ← jm [.str "op", ← jt [.str "load"]]]]
      let client ← jm [.str "config", config]
      call.set fun _ => getpath client (.str "config.entity.planet.op.0")
      pure .noval
    let _ ← jm [.str "config", ← jm [.str "base", .str "elsewhere"]]
    expectOk (← raisesWith ((← call.get) ()) stale)
      "a client built inside a scope was used after it without raising"
    let call2 ← IO.mkRef (fun (_ : Unit) => (pure .noval : SIO Value))
    let client2 ← jm [.str "config", ← jm [.str "base", .str "kept"]]
    let _ ← scope do
      call2.set fun _ => getpath client2 (.str "config.base")
      jm [.str "made", .bool true]
    expectOk ((← (← call2.get) ()) == .str "kept")
      "a client built outside the scope did not work after it"

def runAll (spec : Value) : SIO Unit := do
  let g := getpropRawPub spec
  let condenses ← g "condense"
  runSet "condense.condense" (← getpropRawPub condenses "condense") (arg1 condense)
    (flagNull := false)
  runSet "condense.expand" (← getpropRawPub condenses "expand") (arg1 expand)
    (flagNull := false)
  runSet "condense.iscondensed" (← getpropRawPub condenses "iscondensed")
    (arg1 (fun v => do pure (.bool (← iscondensed v))))
    (flagNull := false)
  runCondenseLocal
  runScopeLocal

  let minor ← g "minor"
  let walks ← g "walk"
  let merges ← g "merge"
  let getpaths ← g "getpath"
  let injects ← g "inject"
  let transforms ← g "transform"
  let validates ← g "validate"
  let selects ← g "select"
  let sentinels ← g "sentinels"
  let mg := getpropRawPub minor

  -- minor
  runSet "minor.isnode" (← mg "isnode") (arg1 (fun v => pure (.bool (isnode v))))
  runSet "minor.ismap" (← mg "ismap") (arg1 (fun v => pure (.bool (ismap v))))
  runSet "minor.islist" (← mg "islist") (arg1 (fun v => pure (.bool (islist v))))
  runSet "minor.iskey" (← mg "iskey") (arg1 (fun v => pure (.bool (iskey v))))
    (flagNull := false)
  runSet "minor.strkey" (← mg "strkey") (arg1 (fun v => pure (.str (strkey v))))
    (flagNull := false)
  runSet "minor.isempty" (← mg "isempty") (arg1 (fun v => do pure (.bool (← isempty v))))
    (flagNull := false)
  runSet "minor.isfunc" (← mg "isfunc") (arg1 (fun v => pure (.bool (isfunc v))))
  runSet "minor.clone" (← mg "clone") (arg1 clone) (flagNull := false)
  runSet "minor.escre" (← mg "escre") (arg1 escre)
  runSet "minor.escurl" (← mg "escurl") (arg1 escurl)
  runSet "minor.stringify" (← mg "stringify")
    (arg1 (fun vin => do
      if ← vhas vin "val" then
        pure (.str (← stringify (← vget vin "val") (maxlen := ← vget vin "max")))
      else
        pure (.str (← stringify .noval))))
    (flagNull := false)
  runSet "minor.jsonify" (← mg "jsonify")
    (arg1 (fun vin => do
      pure (.str (← jsonify (← vget vin "val") (flags := ← vget vin "flags")))))
    (flagNull := false)
  runSet "minor.getelem" (← mg "getelem")
    (arg1 (fun vin => do
      let alt ← vget vin "alt"
      if isNullish alt then getelem (← vget vin "val") (← vget vin "key")
      else getelem (← vget vin "val") (← vget vin "key") alt))
    (flagNull := false)
  runSet "minor.delprop" (← mg "delprop")
    (arg1 (fun vin => do delprop (← vget vin "parent") (← vget vin "key")))
  runSet "minor.size" (← mg "size") (arg1 (fun v => do pure (vInt (← size v))))
    (flagNull := false)
  runSet "minor.slice" (← mg "slice")
    (arg1 (fun vin => do
      slice (← vget vin "val") (start := ← vget vin "start") (stop := ← vget vin "end")))
    (flagNull := false)
  runSet "minor.pad" (← mg "pad")
    (arg1 (fun vin => do
      pure (.str (← pad (← vget vin "val") (padding := ← vget vin "pad")
        (padchar := ← vget vin "char")))))
    (flagNull := false)
  runSet "minor.pathify" (← mg "pathify")
    (arg1 (fun vin => do
      if ← vhas vin "path" then
        pure (.str (← pathify (← vget vin "path") (startin := ← vget vin "from")))
      else
        pure (.str (← pathify .noval (startin := ← vget vin "from") (absent := true)))))
    (flagNull := false)
  runSet "minor.items" (← mg "items") (arg1 items)
  -- Canonical omits `alt` only when the KEY is missing (`undefined ===
  -- vin.alt`), so a present `alt: null` still goes through; getelem's rule is
  -- the looser `null == vin.alt`. `minor/getprop#51` is the entry that
  -- separates them - csharp, c, ocaml and scala carried the same confusion.
  runSet "minor.getprop" (← mg "getprop")
    (arg1 (fun vin => do
      if ← vhas vin "alt" then
        getprop (← vget vin "val") (← vget vin "key") (← vget vin "alt")
      else getprop (← vget vin "val") (← vget vin "key")))
    (flagNull := false)
  runSet "minor.setprop" (← mg "setprop")
    (arg1 (fun vin => do
      setprop (← vget vin "parent") (← vget vin "key") (← vget vin "val")))
  runSet "minor.haskey" (← mg "haskey")
    (arg1 (fun vin => do
      pure (.bool (← haskey (← vget vin "src") (← vget vin "key")))))
    (flagNull := false)
  runSet "minor.keysof" (← mg "keysof")
    (arg1 (fun v => do newList ((← keysof v).map (fun s => Value.str s))))
  runSet "minor.join" (← mg "join")
    (arg1 (fun vin => do
      let url := (← vget vin "url") == .bool true
      pure (.str (← join (← vget vin "val") (sep := ← vget vin "sep") (url := url)))))
    (flagNull := false)
  runSet "minor.typify" (← mg "typify")
    (arg1 (fun v => pure (vInt (typify v))))
    (flagNull := false)
  runSet "minor.setpath" (← mg "setpath")
    (arg1 (fun vin => do
      setpath (← vget vin "store") (← vget vin "path") (← vget vin "val")))
    (flagNull := false)
  runSet "minor.filter" (← mg "filter")
    (arg1 (fun vin => do
      let checkV ← vget vin "check"
      let check : (String × Value) → Bool :=
        if checkV == .str "gt3" then
          fun (_, x) => match x with | .num n => n > 3.0 | _ => false
        else if checkV == .str "lt3" then
          fun (_, x) => match x with | .num n => n < 3.0 | _ => false
        else fun _ => false
      filter (← vget vin "val") check))
  runSet "minor.typename" (← mg "typename")
    (arg1 (fun v => do
      let t : Int := match v with
        | .num n => fToInt n
        | _ => 0
      pure (.str (typename t))))
  runSet "minor.flatten" (← mg "flatten")
    (arg1 (fun vin => do
      match (← vget vin "depth") with
      | .num n => flatten (← vget vin "val") (depth := fToInt n)
      | _ => flatten (← vget vin "val")))

  -- walk
  runWalkLog "walk.log" (← getpropRawPub walks "log")
  runSet "walk.basic" (← getpropRawPub walks "basic")
    (arg1 (fun vin => do
      walk vin (after := some (fun _k v _p path => do
        match v with
        | .str s => do
          let mut parts : List String := []
          for x in (← listItemsOf path) do
            parts := (← jsString x) :: parts
          pure (.str (s ++ "~" ++ String.intercalate "." parts.reverse))
        | _ => pure v))))
  runSet "walk.copy" (← getpropRawPub walks "copy") (arg1 walkCopySubject)
  runSet "walk.depth" (← getpropRawPub walks "depth") (arg1 walkDepthSubject)
    (flagNull := false)

  -- merge
  runSingle "merge.basic" (← getpropRawPub merges "basic")
    (fun vin => do merge (← clone vin))
  runSet "merge.cases" (← getpropRawPub merges "cases") (arg1 (fun v => merge v))
  runSet "merge.array" (← getpropRawPub merges "array") (arg1 (fun v => merge v))
  runSet "merge.integrity" (← getpropRawPub merges "integrity") (arg1 (fun v => merge v))
  runSet "merge.depth" (← getpropRawPub merges "depth")
    (arg1 (fun vin => do
      merge (← vget vin "val") (maxdepth := ← vget vin "depth")))

  -- getpath
  runSet "getpath.basic" (← getpropRawPub getpaths "basic")
    (arg1 (fun vin => do getpath (← vget vin "store") (← vget vin "path")))
  runSet "getpath.relative" (← getpropRawPub getpaths "relative")
    (arg1 (fun vin => do
      let dpath ← match (← vget vin "dpath") with
        | .str s => newList ((s.splitOn ".").map (fun x => Value.str x)).toArray
        | _ => pure Value.noval
      let d : InjDef := { dDparent := ← vget vin "dparent", dDpath := dpath }
      getpath (← vget vin "store") (← vget vin "path") (.idef d)))
  runSet "getpath.special" (← getpropRawPub getpaths "special")
    (arg1 (fun vin => do
      let injm ← vget vin "inj"
      let d : InjDef := {
        dBase := ← getprop injm (.str "base"), dMeta := ← getprop injm (.str "meta"),
        dDparent := ← getprop injm (.str "dparent"), dDpath := ← getprop injm (.str "dpath"),
        dKey := ← getprop injm (.str "key") }
      getpath (← vget vin "store") (← vget vin "path")
        (if isNullish injm then .inone else .idef d)))
  runSet "getpath.handler" (← getpropRawPub getpaths "handler")
    (arg1 (fun vin => do
      let foo ← vFunc (fun _ _ _ _ => pure (.str "foo"))
      let store ← omapV [("$TOP", ← vget vin "store"), ("$FOO", foo)]
      let h ← registerFunc (fun _inj v _ref _store => do
        match v with
        | .func fid => callFunc fid (← getDummyInj) .noval "" .noval
        | _ => pure v)
      let d : InjDef := { dHandler := some h }
      getpath store (← vget vin "path") (.idef d)))

  -- inject
  runSingle "inject.basic" (← getpropRawPub injects "basic")
    (fun vin => do
      inject (← clone (← getpropRawPub vin "val")) (← clone (← getpropRawPub vin "store")))
  runSet "inject.string" (← getpropRawPub injects "string")
    (arg1 (fun vin => do
      let mid ← registerModify nullModifier
      let d : InjDef := { dModify := some mid, dExtra := ← vget vin "current" }
      inject (← vget vin "val") (← vget vin "store") (.idef d)))
  runSet "inject.deep" (← getpropRawPub injects "deep")
    (arg1 (fun vin => do inject (← vget vin "val") (← vget vin "store")))

  -- transform
  runSingle "transform.basic" (← getpropRawPub transforms "basic")
    (fun vin => do
      transform (← getpropRawPub vin "data") (← getpropRawPub vin "spec"))
  for gn in ["paths", "cmds", "each", "pack", "ref"] do
    runSet ("transform." ++ gn) (← getpropRawPub transforms gn)
      (arg1 (fun vin => do transform (← vget vin "data") (← vget vin "spec")))
  runSet "transform.modify" (← getpropRawPub transforms "modify")
    (arg1 (fun vin => do
      let mid ← registerModify (fun v key parent _inj => do
        match v with
        | .str s =>
          if !(isNullish key) && !(isNullish parent) then
            let _ ← setprop parent key (.str ("@" ++ s))
        | _ => pure ())
      let d : InjDef := { dModify := some mid, dExtra := ← vget vin "store" }
      transform (← vget vin "data") (← vget vin "spec") (.idef d)))
  runSet "transform.format" (← getpropRawPub transforms "format")
    (arg1 (fun vin => do transform (← vget vin "data") (← vget vin "spec")))
    (flagNull := false)
  runSet "transform.apply" (← getpropRawPub transforms "apply")
    (arg1 (fun vin => do transform (← vget vin "data") (← vget vin "spec")))

  -- validate
  runSet "validate.basic" (← getpropRawPub validates "basic")
    (arg1 (fun vin => do validate (← vget vin "data") (← vget vin "spec")))
    (flagNull := false)
  for gn in ["child", "exact"] do
    runSet ("validate." ++ gn) (← getpropRawPub validates gn)
      (arg1 (fun vin => do validate (← vget vin "data") (← vget vin "spec")))
  for gn in ["invalid", "directive", "nof", "all", "len", "range", "like", "rest",
             "keys", "match", "contains", "unique", "if", "defs", "unknown"] do
    runSet ("validate." ++ gn) (← getpropRawPub validates gn)
      (arg1 (fun vin => do validate (← vget vin "data") (← vget vin "spec")))
      (flagNull := false)
  runSet "validate.special" (← getpropRawPub validates "special")
    (arg1 (fun vin => do
      let injm ← vget vin "inj"
      let d : InjDef := { dMeta := ← getprop injm (.str "meta") }
      validate (← vget vin "data") (← vget vin "spec")
        (if isNullish injm then .inone else .idef d)))
  -- The corpus pins the message; this counts the errs, root forms included.
  runLocal "validate.child-one-error-per-failure" do
    let cases : List (Value × Value) := [
      (← jm [.str "x", .num 1.0], ← jm [.str "x", ← jm [.str "`$CHILD`", .str "`$NUMBER`"]]),
      (← jm [.str "x", .num 1.0], ← jm [.str "x", ← jt [.str "`$CHILD`", .str "`$NUMBER`"]]),
      (.num 1.0, ← jm [.str "`$CHILD`", .str "`$NUMBER`"]),
      (.num 1.0, ← jt [.str "`$CHILD`", .str "`$NUMBER`"])]
    for (dat, sp) in cases do
      let errs ← emptyList
      let d : InjDef := { dErrs := errs }
      let _ ← validate dat sp (.idef d)
      expectOk ((← size errs) == 1) (← compactJson errs)

  -- Function values are outside the JSON corpus.
  runLocal "validate.names-function-valued-key" do
    let f ← vFunc (fun _ v _ _ => pure v)
    let sink ← jm [.str "sink",
      ← jt [.str "`$NOF`", ← jm [.str "min", .num 1.0], .str "`$FUNCTION`", .str "`$NIL`"]]
    let _ ← validate (← jm [.str "sink", f]) sink
    let sf ← stringify f
    expectOk (sf == "<function>") sf
    let sm ← stringify (← jm [.str "b", .num 1.0, .str "a", f])
    expectOk (sm == "{a:<function>,b:1}") sm
    let sl ← stringify (← jt [f, ← jm [.str "c", f]])
    expectOk (sl == "[<function>,{c:<function>}]") sl
    let spec ← jm [.str "a", ← jt [.str "`$NOF`", ← jm [.str "min", .num 1.0], sink, .str "`$NIL`"]]
    let dat ← jm [.str "a", ← jm [.str "snk", f]]
    expectOk (← raisesWith (validate dat spec) "found map: {snk:<function>}")
      "a stray function-valued key was not named"

  -- select
  for gn in ["basic", "operators", "edge", "alts"] do
    runSet ("select." ++ gn) (← getpropRawPub selects gn)
      (arg1 (fun vin => do select (← vget vin "obj") (← vget vin "query")))

  -- `null: false` keeps a JSON null an ACTUAL null rather than the NULLMARK
  -- string, so select sees a present-but-null field.
  runSet "select.nullkey" (← getpropRawPub selects "nullkey")
    (arg1 (fun vin => do select (← vget vin "obj") (← vget vin "query")))
    (flagNull := false)

  -- regex (parity floor: Go stdlib regexp — see design/REGEX_API.md)
  let regexs ← g "regex"
  runSet "regex.test" (← getpropRawPub regexs "test")
    (arg1 (fun vin => do
      reTest (← vget vin "pattern") (← vget vin "input")))
  runSet "regex.find" (← getpropRawPub regexs "find")
    (arg1 (fun vin => do
      reFind (← vget vin "pattern") (← vget vin "input")))
  runSet "regex.find_all" (← getpropRawPub regexs "find_all")
    (arg1 (fun vin => do
      reFindAll (← vget vin "pattern") (← vget vin "input")))
  runSet "regex.replace" (← getpropRawPub regexs "replace")
    (arg1 (fun vin => do
      reReplace (← vget vin "pattern") (← vget vin "input") (← vget vin "replacement")))
  runSet "regex.escape" (← getpropRawPub regexs "escape")
    (arg1 (fun vin => do
      reEscape (← vget vin "val")))

  -- sentinels
  runSet "sentinels.getprop_unify" (← getpropRawPub sentinels "getprop_unify")
    (arg1 (fun vin => do
      getprop (← vget vin "val") (← vget vin "key") (← vget vin "alt")))
    (flagNull := false)
  runSet "sentinels.getelem_absent" (← getpropRawPub sentinels "getelem_absent")
    (arg1 (fun vin => do
      getelem (← vget vin "val") (← vget vin "key") (← vget vin "alt")))
    (flagNull := false)
  runSet "sentinels.haskey_unify" (← getpropRawPub sentinels "haskey_unify")
    (arg1 (fun vin => do
      pure (.bool (← haskey (← vget vin "val") (← vget vin "key")))))
    (flagNull := false)
  runSet "sentinels.isempty_unify" (← getpropRawPub sentinels "isempty_unify")
    (arg1 (fun v => do pure (.bool (← isempty v))))
    (flagNull := false)
  runSet "sentinels.isnode_unify" (← getpropRawPub sentinels "isnode_unify")
    (arg1 (fun v => pure (.bool (isnode v))))
    (flagNull := false)
  runSet "sentinels.stringify_null" (← getpropRawPub sentinels "stringify_null")
    (arg1 (fun vin => do pure (.str (← stringify vin))))
    (flagNull := false)

-- ---------------- main ----------------

/-- `DEF.client`, client-scoped options, and `contextify`. This port had no
such test. It is the only thing that exercises subject resolution through a
PROVIDER rather than through a callback this file hands over - so nothing here
had ever checked that a corpus `client` key resolves, or that a `DEF.client`
entry's options reach the subject.

The subject talks to omni DIRECTLY, in omni's own value type: the runner
resolves it by name off the provider, so there is no `in` to convert and no
result for the bridge to convert back. -/
def check (options : Lean.Json) : Omni.Subject := fun args =>
  let foo := Omni.jget (some options) "foo"
  let foos := if Omni.isabsent foo then "" else Omni.stringify foo
  let ctx := args.getD 0 none
  let bar := Omni.jget (Omni.jget ctx "meta") "bar"
  let bars := if Omni.isnone bar then "0" else Omni.stringify bar
  .ok (some (Omni.jmap [("zed", Omni.jstr ("ZED" ++ foos ++ "_" ++ bars))]))

partial def clientProvider (options : Lean.Json) : Omni.Provider :=
  Omni.provider
    (subject := some (fun name => if name == "check" then some (check options) else none))
    -- A DEF.client entry becomes another provider, carrying its options.
    (client := some clientProvider)
    -- This port adds nothing to a context; the hook must exist so omni
    -- installs `client` on it.
    (contextify := some (fun value => value))

def runClient (alltests : Lean.Json) : IO Unit := do
  match Omni.makeRunnerSpec alltests (clientProvider (Omni.jmap [])) "check" with
  | .error message => record "check.basic" false message
  | .ok pack =>
    -- No subject: the runner resolves it by name off the provider, which is
    -- the whole point of the group.
    match pack.runsetflags (pack.set "basic") { name := some "check.basic" } none with
    | .ok () => record "check.basic" true ""
    | .error message => record "check.basic" false message

def main (argv : List String) : IO UInt32 := do
  let testfile := argv.headD "../build/test/test.json"
  let alltests ← Omni.loadspec testfile
  let ctx ← mkCtx
  let pack ← match Omni.makeRunnerSpec alltests Omni.emptyProvider "struct" with
    | .ok pack => pure pack
    | .error message => throw (IO.userError message)
  runpack.set (some pack)
  let go : SIO Unit := do
    runAll (← tostruct (some pack.spec))
  go.run ctx
  runClient alltests
  for f in (← failures.get).reverse do
    IO.println f
  IO.println ""
  IO.println (toString ((← npass.get) + (← nfail.get)) ++ " groups, "
    ++ toString (← nfail.get) ++ " failed")
  if (← nfail.get) > 0 then return 1 else return 0
