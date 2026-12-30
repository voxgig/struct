(* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
 *
 * Voxgig Struct — OCaml port.
 *
 * A faithful port of the canonical TypeScript implementation
 * (typescript/src/StructUtility.ts). Like TypeScript (and the Rust port),
 * OCaml keeps `undefined` (Noval) and JSON `null` (Null) distinct, so this
 * port mirrors the canonical TS logic directly. Nodes are mutable and
 * reference-stable: lists are `value list ref`, maps are an in-tree ordered
 * map (insertion order preserved). Zero third-party runtime dependencies; the
 * regex helper is the in-tree Vregex engine (RE2 subset, captures tracked). *)

(* ---------------------------------------------------------------------------
 * Value model
 * ------------------------------------------------------------------------- *)

type value =
  | Noval                          (* TS undefined — property absent *)
  | Null                           (* JSON null *)
  | Bool of bool
  | Num of float
  | Str of string
  | List of value list ref
  | Map of omap
  | Func of injector
  | Sentinel of string             (* SKIP / DELETE, by tag *)

and omap = { mutable entries : (string * value) list }

and injector = inj -> value -> string -> value -> value

and modifyfn = value -> value -> value -> inj -> unit

and inj = {
  mutable mode : int;
  mutable full : bool;
  mutable keyi : int;
  mutable keys : value;            (* List of Str *)
  mutable key : value;             (* Str *)
  mutable ival : value;
  mutable parent : value;
  mutable path : value;            (* List of Str *)
  mutable nodes : value;           (* List *)
  mutable handler : injector;
  mutable errs : value;            (* List *)
  mutable meta : value;            (* Map *)
  mutable dparent : value;
  mutable dpath : value;           (* List *)
  mutable base : value;            (* Str or Noval *)
  mutable modify : modifyfn option;
  mutable prior : inj option;
  mutable extra : value;
  mutable named : bool;            (* map node names keys of its own, not $ commands *)
}

(* injdef: the loose Partial<Injection> the public API accepts. *)
and injdef = {
  mutable d_meta : value;
  mutable d_extra : value;
  mutable d_errs : value;
  mutable d_modify : modifyfn option;
  mutable d_handler : injector option;
  mutable d_base : value;
  mutable d_dparent : value;
  mutable d_dpath : value;
  mutable d_key : value;
}

type injarg = IInj of inj | IDef of injdef | INone

exception Struct_error of string

(* ---------------------------------------------------------------------------
 * Constants
 * ------------------------------------------------------------------------- *)

let m_keypre = 1
let m_keypost = 2
let m_val = 4

let s_dkey = "$KEY"
let s_banno = "`$ANNO`"
let s_dtop = "$TOP"
let s_derrs = "$ERRS"
let s_dspec = "$SPEC"
let s_bexact = "`$EXACT`"
let s_bval = "`$VAL`"
let s_bkey = "`$KEY`"
let s_bopen = "`$OPEN`"

let s_mt = ""
let s_bt = "`"
let s_ds = "$"
let s_dt = "."
let s_cn = ":"
let s_fs = "/"
let s_key = "KEY"
let s_viz = ": "
let s_funcviz = "<function>"

let s_string = "string"
let s_object = "object"
let s_list = "list"
let s_map = "map"
let s_nil = "nil"
let s_null = "null"

let t_any = (1 lsl 31) - 1
let t_noval = 1 lsl 30
let t_boolean = 1 lsl 29
let t_decimal = 1 lsl 28
let t_integer = 1 lsl 27
let t_number = 1 lsl 26
let t_string = 1 lsl 25
let t_function = 1 lsl 24
let t_null = 1 lsl 22
let t_list = 1 lsl 14
let t_map = 1 lsl 13
let t_instance = 1 lsl 12
let t_scalar = 1 lsl 7
let t_node = 1 lsl 6

let typename_tbl = [|
  "any"; "nil"; "boolean"; "decimal"; "integer"; "number"; "string"; "function";
  "symbol"; "null"; ""; ""; ""; ""; ""; ""; ""; "list"; "map"; "instance";
  ""; ""; ""; ""; "scalar"; "node" |]

let skip = Sentinel "skip"
let delete = Sentinel "delete"

let maxdepth = 32

let condense_version = 1.0

(* Encoding kinds: the first element of every node table entry. *)
let condense_map = 0.0
let condense_list = 1.0
let condense_str = 2.0
let condense_num = 3.0
let condense_true = 4.0
let condense_false = 5.0
let condense_null = 6.0

let s_condense = "$condense"
let s_condsym = "sym"
let s_condnode = "node"
let s_condroot = "root"

let s_condimmutable =
  "struct: condensed structures are immutable - expand() first, then modify the copy"

(* ---------------------------------------------------------------------------
 * Small helpers
 * ------------------------------------------------------------------------- *)

let lst l = List (ref l)
let empty_list () = List (ref [])
let empty_map () = Map { entries = [] }
let vstr s = Str s
let vint i = Num (float_of_int i)

let is_noval = function Noval -> true | _ -> false
let is_nullish = function Noval | Null -> true | _ -> false
let is_skip v = (match v with Sentinel "skip" -> true | _ -> false)
let is_delete v = (match v with Sentinel "delete" -> true | _ -> false)

let is_integer_f n = Float.is_finite n && Float.rem n 1.0 = 0.0

let num_to_string n =
  if Float.is_nan n then "NaN"
  (* -0 included: String(-0) is "0". *)
  else if n = 0.0 then "0"
  else if Float.is_integer n && Float.abs n < 1e16 then Printf.sprintf "%.0f" n
  else if not (Float.is_finite n) then if n > 0.0 then "Infinity" else "-Infinity"
  else begin
    (* The fewest digits that read back as n, laid out as JavaScript lays them out. *)
    let a = Float.abs n in
    let rec shortest p =
      let s = Printf.sprintf "%.*e" p a in
      if p >= 16 || float_of_string s = a then s else shortest (p + 1) in
    let s = shortest 0 in
    let at = String.index s 'e' in
    let digits = String.concat "" (String.split_on_char '.' (String.sub s 0 at)) in
    let point = 1 + int_of_string (String.sub s (at + 1) (String.length s - at - 1)) in
    let size = String.length digits in
    let text =
      if size <= point && point <= 21 then digits ^ String.make (point - size) '0'
      else if 0 < point && point <= 21 then
        String.sub digits 0 point ^ "." ^ String.sub digits point (size - point)
      else if -6 < point && point <= 0 then "0." ^ String.make (-point) '0' ^ digits
      else
        String.sub digits 0 1
        ^ (if 1 < size then "." ^ String.sub digits 1 (size - 1) else "")
        ^ Printf.sprintf "e%+d" (point - 1) in
    if n < 0.0 then "-" ^ text else text
  end

(* JS `'' + v` / String(v) for keys and concatenation. *)
let rec js_string v =
  match v with
  | Noval -> "undefined"
  | Null -> "null"
  | Bool b -> if b then "true" else "false"
  | Num n -> num_to_string n
  | Str s -> s
  | List r ->
    String.concat ","
      (List.map (fun x -> match x with Noval | Null -> "" | _ -> js_string x) !r)
  | Map _ -> "[object Object]"
  | Func _ -> "function"
  | Sentinel s -> s

(* A canonical integer key, as String(n) prints one: 0, or digits with no
   leading zero after an optional minus. *)
let is_canon_index s =
  let n = String.length s in
  let d = if n > 1 && s.[0] = '-' then 1 else 0 in
  s = "0" ||
  (n > d && s.[d] >= '1' && s.[d] <= '9'
   && String.for_all (fun c -> c >= '0' && c <= '9') (String.sub s d (n - d)))

(* The canonical _listkey: a whole number, or a string is_canon_index accepts.
   A float, so that a key past the end of any list still compares. *)
let list_key k =
  match k with
  | Num n when is_integer_f n -> Some n
  | Str s when is_canon_index s -> float_of_string_opt s
  | _ -> None

let clz32 n =
  let n = n land 0xFFFFFFFF in
  if n = 0 then 32
  else begin
    let r = ref 0 and x = ref n in
    while !x land 0x80000000 = 0 do incr r; x := (!x lsl 1) land 0xFFFFFFFF done;
    !r
  end

(* R_CHECKER_NAME: a dollar sign then capitals, nothing else. *)
let is_checker_name s =
  let n = String.length s in
  n > 1 && s.[0] = '$' &&
  (let ok = ref true in
   for i = 1 to n - 1 do if s.[i] < 'A' || s.[i] > 'Z' then ok := false done;
   !ok)

(* R_COMMAND_FULL: a checker name and any digits, in backticks, nothing else. *)
let is_command s =
  let n = String.length s in
  let rec past lo hi i = if i < n && s.[i] >= lo && s.[i] <= hi then past lo hi (i + 1) else i in
  n > 3 && s.[0] = '`' && s.[1] = '$' &&
  (let j = past 'A' 'Z' 2 in
   j > 2 && past '0' '9' j = n - 1 && s.[n - 1] = '`')

(* Code points in a UTF-8 string: the bytes that do not continue a sequence. *)
let utf8_length s =
  let n = ref 0 in
  String.iter (fun c -> if Char.code c land 0xC0 <> 0x80 then incr n) s;
  !n

(* Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN. *)
let validate_names =
  ["$TOP"; "$SPEC"; "$BT"; "$DS"; "$WHEN"; "$ANNO"; "$REF"; "$FORMAT"; "$APPLY"; "$OPEN"]

(* ----- ordered map ops ----- *)
let omap_get m k = try Some (List.assoc k m.entries) with Not_found -> None
let omap_has m k = List.mem_assoc k m.entries
let omap_keys m = List.map fst m.entries
let omap_len m = List.length m.entries
let omap_set m k v =
  if List.mem_assoc k m.entries then
    m.entries <- List.map (fun (k', v') -> if k' = k then (k, v) else (k', v')) m.entries
  else m.entries <- m.entries @ [(k, v)]
let omap_del m k = m.entries <- List.filter (fun (k', _) -> k' <> k) m.entries

(* ---------------------------------------------------------------------------
 * The big mutually-recursive block of library functions
 * ------------------------------------------------------------------------- *)

(* a placeholder inj for the (corpus-unreached) getelem function-alt path *)
let dummy_inj_ref : inj option ref = ref None

let rec isnode v = match v with Map _ | List _ -> true | _ -> false
and ismap v = match v with Map _ -> true | _ -> false
and islist v = match v with List _ -> true | _ -> false
and isfunc v = match v with Func _ -> true | _ -> false

and iskey k = match k with Str s -> s <> "" | Num _ -> true | _ -> false

and isempty v =
  is_nullish v || v = Str "" ||
  (match v with List r -> !r = [] | Map m -> m.entries = [] | _ -> false)

and getdef v alt = if is_noval v then alt else v

and typify v =
  match v with
  | Noval -> t_noval
  | Null -> t_scalar lor t_null
  | Bool _ -> t_scalar lor t_boolean
  | Num n ->
    if Float.is_nan n then t_noval
    else if is_integer_f n then t_scalar lor t_number lor t_integer
    else t_scalar lor t_number lor t_decimal
  | Str _ -> t_scalar lor t_string
  | Func _ -> t_scalar lor t_function
  | List _ -> t_node lor t_list
  | Map _ -> t_node lor t_map
  | Sentinel _ -> t_node lor t_map

and typename t =
  let i = clz32 t in
  if i >= 0 && i < Array.length typename_tbl then typename_tbl.(i) else typename_tbl.(0)

and size v =
  match v with
  | List r -> List.length !r
  | Map m -> omap_len m
  | Str s -> String.length s
  | Bool b -> if b then 1 else 0
  | Num n -> int_of_float (Float.floor n)
  | _ -> 0

and strkey ?(key = Noval) () =
  match key with
  | Noval -> s_mt
  | Str s -> s
  | Bool _ -> s_mt
  | Num n -> if is_integer_f n then num_to_string n else num_to_string (Float.floor n)
  | _ -> s_mt

and keysof v =
  match v with
  | Map m -> List.sort compare (omap_keys m)
  | List r -> List.mapi (fun i _ -> string_of_int i) !r
  | _ -> []

(* internal: a list read as JS reads an array: a list_key from 0, so 01, +1,
   -0 and -1 miss. Noval if oob. *)
and list_index lr key =
  match list_key key with
  | Some k when 0.0 <= k && k < float_of_int (List.length !lr) -> List.nth !lr (int_of_float k)
  | _ -> Noval

(* internal: the stored value at a key, as the canonical _readprop. A map
   reads only a string or number key. *)
and readprop v key =
  match v, key with
  | List r, _ -> list_index r key
  | Map m, (Str _ | Num _) -> (match omap_get m (js_string key) with Some x -> x | None -> Noval)
  | _ -> Noval

and getprop ?(alt = Noval) v key =
  if is_noval v || is_noval key then alt
  else
    let out = readprop v key in
    if is_nullish out then alt else out

and lookup_ v key =
  if is_noval v || is_noval key then Noval
  else readprop v key

and haskey v key = not (is_nullish (getprop v key))

and getelem ?(alt = Noval) v key =
  if is_noval v || is_noval key then alt
  else begin
    let out = ref Noval in
    (match v with
     | List r ->
       (* A negative key counts from the end; any other reads as getprop does. *)
       (match list_key key with
        | Some k when k < 0.0 -> out := list_index r (Num (float_of_int (List.length !r) +. k))
        | Some _ -> out := list_index r key
        | None -> ())
     | _ -> ());
    if is_nullish !out then
      (match alt with
       | Func f -> f (Option.get !dummy_inj_ref) Noval "" Noval
       | _ -> alt)
    else !out
  end

and items_pairs v : (string * value) list =
  if not (isnode v) then []
  else List.map (fun k -> (k, getprop_raw v k)) (keysof v)

and getprop_raw v k =
  (* literal stored value at sorted-key k (string), preserving null *)
  match v with
  | Map m -> (match omap_get m k with Some x -> x | None -> Noval)
  | List r -> (try List.nth !r (int_of_string k) with _ -> Noval)
  | _ -> Noval

and items_v v (f : (string * value) -> value) : value =
  lst (List.map f (items_pairs v))

and items v : value =
  lst (List.map (fun (k, x) -> lst [Str k; x]) (items_pairs v))

and flatten ?(depth = 1) l =
  if not (islist l) then l
  else begin
    let out = ref [] in
    (match l with List r ->
      List.iter (fun item ->
          if islist item && depth > 0 then
            (match flatten ~depth:(depth - 1) item with
             | List r2 -> List.iter (fun x -> out := x :: !out) !r2
             | _ -> ())
          else out := item :: !out) !r
     | _ -> ());
    lst (List.rev !out)
  end

and filter v check =
  let out = ref [] in
  List.iter (fun (k, x) -> if check (k, x) then out := x :: !out) (items_pairs v);
  lst (List.rev !out)

and setprop parent key v =
  if not (iskey key) then parent
  else begin
    condense_guard parent;
    (match parent with
     | Map m -> omap_set m (js_string key) v
     | List r ->
       (match list_key key with
        | None -> ()
        | Some k ->
          if k >= 0.0 then begin
            if k >= float_of_int (List.length !r) then r := !r @ [v]
            else let ki = int_of_float k in r := List.mapi (fun i x -> if i = ki then v else x) !r
          end else r := v :: !r)
     | _ -> ());
    parent
  end

and delprop parent key =
  if not (iskey key) then parent
  else begin
    condense_guard parent;
    (match parent with
     | Map m -> omap_del m (js_string key)
     | List r ->
       (match list_key key with
        | Some k when 0.0 <= k && k < float_of_int (List.length !r) ->
          let ki = int_of_float k in
          r := List.filteri (fun i _ -> i <> ki) !r
        | _ -> ())
     | _ -> ());
    parent
  end

and clone v =
  match v with
  | List r -> List (ref (List.map clone !r))
  | Map m -> Map { entries = List.map (fun (k, x) -> (k, clone x)) m.entries }
  | _ -> v

and slice ?(start = Noval) ?(stop = Noval) ?(mutate = false) v =
  match v with
  | Num n ->
    let lo = (match start with Num s -> s | _ -> neg_infinity) in
    let hi = (match stop with Num e -> e -. 1.0 | _ -> infinity) in
    Num (Float.min (Float.max n lo) hi)
  | List _ | Str _ ->
    let vlen = size v in
    let start = (match start, stop with Noval, x when not (is_noval x) -> Num 0.0 | _ -> start) in
    (match start with
     | Num sf ->
       let s = int_of_float sf in
       let s, e =
         if s < 0 then 0, (let e = vlen + s in if e < 0 then 0 else e)
         else match stop with
           | Num ef ->
             let e = int_of_float ef in
             if e < 0 then s, (let e = vlen + e in if e < 0 then 0 else e)
             else if vlen < e then s, vlen
             else s, e
           | _ -> s, vlen
       in
       let s = if vlen < s then vlen else s in
       if s > -1 && s <= e && e <= vlen then
         (match v with
          | List r ->
            if mutate then begin
              r := (let arr = Array.of_list !r in Array.to_list (Array.sub arr s (e - s))); v
            end else lst (let arr = Array.of_list !r in Array.to_list (Array.sub arr s (e - s)))
          | Str str -> Str (String.sub str s (e - s))
          | _ -> v)
       else
         (match v with
          | List r -> if mutate then (r := []; v) else empty_list ()
          | Str _ -> Str s_mt
          | _ -> v)
     | _ -> v)
  | _ -> v

(* ----- regex helpers (uniform re_* API + targeted hand-rolled matchers) ----- *)

and re_compile ?flags:_ p = (match p with Str _ -> p | _ -> Str (js_string p))
and re_str p = (match p with Str s -> s | _ -> js_string p)
and re_find p input =
  (match Vregex.find (Vregex.compile (re_str p)) (re_str input) with
   | Some groups -> lst (List.map (fun g -> Str g) groups)
   | None -> Null)
and re_find_all p input =
  lst (List.map (fun m -> lst (List.map (fun g -> Str g) m))
         (Vregex.find_all (Vregex.compile (re_str p)) (re_str input)))
and re_replace p input r =
  Str (Vregex.replace_all (Vregex.compile (re_str p)) (re_str input) (re_str r))
and re_test p input = Bool (Vregex.test_str (re_str p) (re_str input))
and re_escape s = escre s

and escre s =
  let s = (match s with Str x -> x | Noval -> s_mt | _ -> js_string s) in
  let b = Buffer.create (String.length s) in
  String.iter (fun c ->
      (match c with
       | '.' | '*' | '+' | '?' | '^' | '$' | '{' | '}' | '(' | ')' | '|'
       | '[' | ']' | '\\' -> Buffer.add_char b '\\'
       | _ -> ());
      Buffer.add_char b c) s;
  Str (Buffer.contents b)

and escurl s =
  let s = (match s with Str x -> x | Noval -> s_mt | _ -> js_string s) in
  let b = Buffer.create (String.length s) in
  String.iter (fun c ->
      let unreserved =
        (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
        || c = '-' || c = '_' || c = '.' || c = '!' || c = '~' || c = '*'
        || c = '\'' || c = '(' || c = ')' in
      if unreserved then Buffer.add_char b c
      else Buffer.add_string b (Printf.sprintf "%%%02X" (Char.code c))) s;
  Str (Buffer.contents b)

(* ----- stringify / jsonify / pathify / join ----- *)

and json_encode ?(sort = false) ?indent ?func v =
  let buf = Buffer.create 64 in
  let esc s =
    Buffer.add_char buf '"';
    String.iter (fun c ->
        match c with
        | '"' -> Buffer.add_string buf "\\\""
        | '\\' -> Buffer.add_string buf "\\\\"
        | '\n' -> Buffer.add_string buf "\\n"
        | '\r' -> Buffer.add_string buf "\\r"
        | '\t' -> Buffer.add_string buf "\\t"
        | c when Char.code c < 32 -> Buffer.add_string buf (Printf.sprintf "\\u%04x" (Char.code c))
        | c -> Buffer.add_char buf c) s;
    Buffer.add_char buf '"'
  in
  let rec enc v level =
    match v with
    | Noval | Null -> Buffer.add_string buf "null"
    | Bool b -> Buffer.add_string buf (if b then "true" else "false")
    | Num n -> Buffer.add_string buf (if Float.is_finite n then num_to_string n else "null")
    | Str s -> esc s
    | Func _ -> (match func with Some f -> esc f | None -> Buffer.add_string buf "null")
    | Sentinel _ -> Buffer.add_string buf "null"
    | List r ->
      if !r = [] then Buffer.add_string buf "[]"
      else (match indent with
          | Some ind ->
            let pad = String.make (ind * (level + 1)) ' ' in
            let cpad = String.make (ind * level) ' ' in
            Buffer.add_string buf "[\n";
            List.iteri (fun i x ->
                if i > 0 then Buffer.add_string buf ",\n";
                Buffer.add_string buf pad; enc x (level + 1)) !r;
            Buffer.add_string buf "\n"; Buffer.add_string buf cpad; Buffer.add_char buf ']'
          | None ->
            Buffer.add_char buf '[';
            List.iteri (fun i x -> if i > 0 then Buffer.add_char buf ','; enc x (level + 1)) !r;
            Buffer.add_char buf ']')
    | Map m ->
      let ks = List.map fst m.entries in
      let ks = if sort then List.sort compare ks else ks in
      if ks = [] then Buffer.add_string buf "{}"
      else (match indent with
          | Some ind ->
            let pad = String.make (ind * (level + 1)) ' ' in
            let cpad = String.make (ind * level) ' ' in
            Buffer.add_string buf "{\n";
            List.iteri (fun i k ->
                if i > 0 then Buffer.add_string buf ",\n";
                Buffer.add_string buf pad; esc k; Buffer.add_string buf ": ";
                enc (Option.get (omap_get m k)) (level + 1)) ks;
            Buffer.add_string buf "\n"; Buffer.add_string buf cpad; Buffer.add_char buf '}'
          | None ->
            Buffer.add_char buf '{';
            List.iteri (fun i k ->
                if i > 0 then Buffer.add_char buf ',';
                esc k; Buffer.add_char buf ':'; enc (Option.get (omap_get m k)) (level + 1)) ks;
            Buffer.add_char buf '}')
  in
  enc v 0; Buffer.contents buf

and has_cycle v =
  (* Track only the current recursion PATH (push on entry, pop on exit) rather
     than every node ever seen. `memq` then scans a depth-sized list, so this is
     O(n * depth) instead of O(n^2). A node reachable on its own ancestor path
     is a genuine cycle; a shared-but-acyclic subtree is simply revisited. *)
  let seen = ref [] in
  let rec go v =
    match v with
    | List r ->
        if List.memq v !seen then true
        else (seen := v :: !seen; let c = List.exists go !r in seen := List.tl !seen; c)
    | Map m ->
        if List.memq v !seen then true
        else (seen := v :: !seen; let c = List.exists (fun (_, x) -> go x) m.entries in seen := List.tl !seen; c)
    | _ -> false
  in go v

and stringify ?(maxlen = Noval) ?(pretty = false) v =
  match v with
  | Noval -> if pretty then "<>" else s_mt
  | _ ->
    let valstr =
      match v with
      | Str s -> s
      | _ -> if has_cycle v then "__STRINGIFY_FAILED__"
        else (try let s = json_encode ~sort:true ~func:s_funcviz v in
                (* TS removes all double quotes *)
                String.concat "" (String.split_on_char '"' s)
              with _ -> "__STRINGIFY_FAILED__")
    in
    let valstr =
      match maxlen with
      | Num m when m > -1.0 ->
        let m = int_of_float m in
        let l = String.length valstr in
        if m < l then String.sub valstr 0 (max 0 (m - 3)) ^ "..."
        else valstr
      | _ -> valstr
    in
    if pretty then begin
      let colors = [81;118;213;39;208;201;45;190;129;51;160;121;226;33;207;69] in
      let c = Array.of_list (List.map (fun n -> Printf.sprintf "\027[38;5;%dm" n) colors) in
      let r = "\027[0m" in
      let d = ref 0 and o = ref c.(0) and t = Buffer.create 64 in
      Buffer.add_string t c.(0);
      String.iter (fun ch ->
          if ch = '{' || ch = '[' then begin
            incr d; o := c.(!d mod Array.length c);
            Buffer.add_string t !o; Buffer.add_char t ch
          end else if ch = '}' || ch = ']' then begin
            Buffer.add_string t !o; Buffer.add_char t ch;
            decr d; o := c.((((!d mod Array.length c) + Array.length c) mod Array.length c))
          end else (Buffer.add_string t !o; Buffer.add_char t ch)) valstr;
      Buffer.contents t ^ r
    end else valstr

and jsonify ?(flags = Noval) v =
  match v with
  | Noval -> s_null
  | _ ->
    let indent = (match getprop ~alt:(Num 2.0) flags (Str "indent") with Num n -> int_of_float n | _ -> 2) in
    (try
       let str = if indent > 0 then json_encode ~indent v else json_encode v in
       let offset = (match getprop ~alt:(Num 0.0) flags (Str "offset") with Num n -> int_of_float n | _ -> 0) in
       if offset > 0 then
         (match String.split_on_char '\n' str with
          | _ :: rest -> "{\n" ^ String.concat "\n" (List.map (fun l -> String.make offset ' ' ^ l) rest)
          | [] -> str)
       else str
     with _ -> s_null)

and pad ?(padding = Noval) ?(padchar = Noval) s =
  let s = (match s with Str x -> x | Null -> "null" | _ -> stringify s) in
  let padding = (match padding with Num n -> int_of_float n | _ -> 44) in
  let padchar = (match padchar with Str x -> String.sub (x ^ " ") 0 1 | _ -> " ") in
  if padding > -1 then
    let n = padding - String.length s in
    if n > 0 then s ^ String.concat "" (List.init n (fun _ -> padchar)) else s
  else
    let n = (- padding) - String.length s in
    if n > 0 then String.concat "" (List.init n (fun _ -> padchar)) ^ s else s

and join ?(sep = Noval) ?(url = false) arr =
  if not (islist arr) then s_mt
  else begin
    let sepdef = (match sep with Noval | Null -> "," | Str s -> s | _ -> js_string sep) in
    let single = (String.length sepdef = 1) in
    let sc = if single then sepdef.[0] else ' ' in
    let items_ = (match arr with List r -> !r | _ -> []) in
    let sarr = List.length items_ in
    let strip_trailing s = let n = String.length s in let i = ref n in
      while !i > 0 && s.[!i - 1] = sc do decr i done; String.sub s 0 !i in
    let strip_leading s = let n = String.length s in let i = ref 0 in
      while !i < n && s.[!i] = sc do incr i done; String.sub s !i (n - !i) in
    (* Collapse runs of the sep char to one, but only when the run is bounded
       by a non-sep char on both sides. Boundary runs (leading / trailing) are
       left untouched. *)
    let collapse s =
      let n = String.length s in
      let b = Buffer.create n in
      let i = ref 0 in
      while !i < n do
        if s.[!i] <> sc then (Buffer.add_char b s.[!i]; incr i)
        else begin
          let j = ref !i in
          while !j < n && s.[!j] = sc do incr j done;
          let before_nonsep = !i > 0 && s.[!i - 1] <> sc in
          let after_nonsep = !j < n in
          if before_nonsep && after_nonsep then Buffer.add_char b sc
          else Buffer.add_string b (String.sub s !i (!j - !i));
          i := !j
        end
      done;
      Buffer.contents b in
    let out = ref [] in
    let filtered = List.filter_map (function Str s when s <> s_mt -> Some s | _ -> None) items_ in
    List.iteri (fun idx s ->
        let s =
          if single then begin
            if url && idx = 0 then strip_trailing s
            else begin
              let s = if idx > 0 then strip_leading s else s in
              let s = if idx < sarr - 1 || not url then strip_trailing s else s in
              collapse s
            end
          end else s
        in
        if s <> s_mt then out := s :: !out) filtered;
    String.concat sepdef (List.rev !out)
  end

and joinurl arr = join ~sep:(Str "/") ~url:true arr

and replace s from_ to_ =
  let ts = typify s in
  let rs =
    if (t_string land ts) = 0 then stringify s
    else if ((t_noval lor t_null) land ts) > 0 then s_mt
    else stringify s in
  let to_s = (match to_ with Str x -> x | _ -> js_string to_) in
  match from_ with
  | Str f ->
    (* replace all occurrences *)
    if f = "" then rs
    else begin
      let b = Buffer.create (String.length rs) in
      let flen = String.length f in let i = ref 0 in let n = String.length rs in
      while !i < n do
        if !i + flen <= n && String.sub rs !i flen = f then (Buffer.add_string b to_s; i := !i + flen)
        else (Buffer.add_char b rs.[!i]; incr i)
      done; Buffer.contents b
    end
  | _ -> rs

and pathify ?(startin = Noval) ?(endin = Noval) ?(absent = false) v =
  let path =
    if islist v then Some (match v with List r -> !r | _ -> [])
    else if iskey v then Some [v]
    else None in
  let start = (match startin with Num n -> if n > -1.0 then int_of_float n else 0 | _ -> 0) in
  let endn = (match endin with Num n -> if n > -1.0 then int_of_float n else 0 | _ -> 0) in
  let pathstr =
    match path with
    | Some p when start >= 0 ->
      let len = List.length p in
      let arr = Array.of_list p in
      let e = max 0 (len - endn) in
      let s = min start len in
      let sub = if s <= e then Array.to_list (Array.sub arr s (e - s)) else [] in
      if sub = [] then Some "<root>"
      else
        let fp = List.filter iskey sub in
        let mapped = List.map (fun pp ->
            match pp with
            | Num n -> num_to_string (Float.floor n)
            | _ -> String.concat "" (String.split_on_char '.' (js_string pp))) fp in
        Some (String.concat "." mapped)
    | _ -> None
  in
  match pathstr with
  | Some s -> s
  | None -> "<unknown-path" ^ (if absent then s_mt else s_cn ^ stringify ~maxlen:(Num 47.0) v) ^ ">"

(* ----- walk ----- *)

and walk ?before ?after ?maxdepth:(md = Noval) ?(key = Noval) ?(parent = Noval) ?path ?pool v =
  let pool = (match pool with Some p -> p | None -> [| ref [Noval] |] ) in
  ignore pool;
  walk_impl before after md key parent path v

and walk_impl before after md key parent path v =
  (* path is a string list ref shared per depth (we keep it simple: an int-indexed value list) *)
  let path = (match path with Some p -> p | None -> empty_list ()) in
  let depth = size path in
  let out = ref (match before with None -> v | Some f -> f key v parent path) in
  let mdv = (match md with Num n -> if n >= 0.0 then int_of_float n else maxdepth | Noval | Null -> maxdepth | _ -> maxdepth) in
  if mdv = 0 || (mdv > 0 && mdv <= depth) then !out
  else begin
    (if isnode !out then begin
        let prefix = (match path with List r -> !r | _ -> []) in
        List.iter (fun (ckey, child) ->
            let childpath = lst (prefix @ [Str ckey]) in
            let result = walk_impl before after (Num (float_of_int mdv)) (Str ckey) !out (Some childpath) child in
            (match !out with
             | Map m -> omap_set m ckey result
             | List r -> r := List.mapi (fun i x -> if i = int_of_string ckey then result else x) !r
             | _ -> ())) (items_pairs !out)
      end);
    (match after with None -> !out | Some f -> f key !out parent path)
  end

(* ----- merge ----- *)

and merge ?(maxdepth = Noval) objs =
  let md = (match maxdepth with Num n -> if n < 0.0 then 0 else int_of_float n | Noval | Null -> 32 | _ -> 32) in
  if not (islist objs) then objs
  else begin
    let l = (match objs with List r -> !r | _ -> []) in
    let lenlist = List.length l in
    if lenlist = 0 then Noval
    else if lenlist = 1 then List.nth l 0
    else begin
      let out = ref (getprop ~alt:(empty_map ()) objs (Num 0.0)) in
      for oi = 1 to lenlist - 1 do
        let obj = List.nth l oi in
        if not (isnode obj) then out := obj
        else begin
          let cur = ref [| !out |] in
          let dst = ref [| !out |] in
          let grow a n = if Array.length !a <= n then begin
              let na = Array.make (n + 1) Noval in
              Array.blit !a 0 na 0 (Array.length !a); a := na end in
          let before key v _parent path =
            let pi = size path in
            if md <= pi then begin
              grow cur pi; !cur.(pi) <- v;
              if pi > 0 then ignore (setprop !cur.(pi - 1) key v);
              Noval
            end else if not (isnode v) then begin
              grow cur pi; !cur.(pi) <- v; v
            end else begin
              grow dst pi; grow cur pi;
              !dst.(pi) <- (if pi > 0 then getprop !dst.(pi - 1) key else !dst.(pi));
              let tval = !dst.(pi) in
              if (islist v && islist tval) || (ismap v && ismap tval) then
                (!cur.(pi) <- tval; v)
              else begin
                (* Otherwise the override wins: it is copied, taking nothing
                   from the destination, so no later merge writes into it. *)
                !cur.(pi) <- (if islist v then empty_list () else empty_map ());
                !dst.(pi) <- Noval;
                v
              end
            end
          in
          let after key _v parent path =
            let ci = size path in
            if ci < 1 then (if Array.length !cur > 0 then !cur.(0) else _v)
            else begin
              let target = if ci - 1 < Array.length !cur then !cur.(ci - 1) else Noval in
              let value = if ci < Array.length !cur then !cur.(ci) else Noval in
              ignore (setprop target key value);
              (* walk writes this back into the override, so it is the
                 override's own child, leaving the override unchanged. *)
              lookup_ parent key
            end
          in
          out := walk ~before ~after obj
        end
      done;
      if md = 0 then begin
        let o = getprop objs (Num (float_of_int (lenlist - 1))) in
        out := (if islist o then empty_list () else if ismap o then empty_map () else o)
      end;
      !out
    end
  end

(* ----- getpath / setpath ----- *)

and ia_base = function IInj i -> i.base | IDef d -> d.d_base | INone -> Noval
and ia_dparent = function IInj i -> i.dparent | IDef d -> d.d_dparent | INone -> Noval
and ia_meta = function IInj i -> i.meta | IDef d -> d.d_meta | INone -> Noval
and ia_key = function IInj i -> i.key | IDef d -> d.d_key | INone -> Noval
and ia_dpath = function IInj i -> i.dpath | IDef d -> d.d_dpath | INone -> Noval
and ia_handler = function IInj i -> Some i.handler | IDef d -> d.d_handler | INone -> None
and ia_is_some = function INone -> false | _ -> true

and getpath ?(inj = INone) store path =
  let pa =
    match path with
    (* A number part reads as String(n); any other part misses the path. *)
    | List r when List.for_all (function Str _ | Num _ -> true | _ -> false) !r ->
      Some (Array.of_list (List.map (function Num n -> Str (num_to_string n) | p -> p) !r))
    | Str s -> Some (Array.of_list (List.map (fun x -> Str x) (String.split_on_char '.' s)))
    | Num n -> Some [| Str (num_to_string n) |]
    | _ -> None
  in
  match pa with
  | None -> Noval
  (* A condensed store answers as the node it was built from, touching only
     the nodes on the path. base would change what the walk resolves against,
     so with one the store is expanded instead. *)
  | Some pa when iscondensed store && is_nullish (ia_base inj) ->
    let found = condense_resolve store (condense_root store) (lst (Array.to_list pa)) in
    let v = if found < 0 then Noval else condense_materialise store found in
    (* Group A: an ordinary getpath reads a stored null as absent. *)
    if is_nullish v then Noval else v
  | Some pa ->
    let store = expand store in
    let base = ia_base inj in
    let dparent = ia_dparent inj in
    let inj_meta = ia_meta inj in
    let inj_key = ia_key inj in
    let dpath = ia_dpath inj in
    let src = if iskey base then getprop ~alt:store store base else store in
    let numparts = Array.length pa in
    let v = ref store in
    let arr_get i = if i >= 0 && i < Array.length pa then pa.(i) else Noval in
    (if is_noval path || is_noval store
        || (numparts = 1 && pa.(0) = Str s_mt) || numparts = 0 then
       v := src
     else begin
       if numparts = 1 then v := getprop store pa.(0);
       if not (isfunc !v) then begin
         v := src;
         (match pa.(0) with
          | Str s0 ->
            (match meta_path_match s0 with
             | Some (g1, _, g3) when not (is_noval inj_meta) && ia_is_some inj ->
               v := getprop inj_meta (Str g1); pa.(0) <- Str g3
             | _ -> ())
          | _ -> ());
         let pi = ref 0 in
         let continue = ref true in
         while !continue && not (is_noval !v) && !pi < numparts do
           let raw = pa.(!pi) in
           let part =
             match raw with
             | Str s when ia_is_some inj && s = s_dkey -> if not (is_noval inj_key) then inj_key else raw
             | Str s when starts_with s "$GET:" ->
               Str (stringify (getpath ~inj:INone src (slice ~start:(Num 5.0) ~stop:(Num (-1.0)) (Str s))))
             | Str s when starts_with s "$REF:" ->
               Str (stringify (getpath ~inj:INone (getprop store (Str s_dspec)) (slice ~start:(Num 5.0) ~stop:(Num (-1.0)) (Str s))))
             | Str s when ia_is_some inj && starts_with s "$META:" ->
               Str (stringify (getpath ~inj:INone inj_meta (slice ~start:(Num 6.0) ~stop:(Num (-1.0)) (Str s))))
             | _ -> raw
           in
           (* $$ escapes $; skip replace_all (which rebuilds via a Buffer) when
              the segment has no '$' at all — the common case. *)
           let part = (match part with
               | Str s -> Str (if String.contains s '$' then replace_all s "$$" "$" else s)
               | _ -> Str (strkey ~key:part ())) in
           if part = Str s_mt then begin
             let ascends = ref 0 in
             while arr_get (!pi + 1) = Str s_mt do incr ascends; incr pi done;
             if ia_is_some inj && !ascends > 0 then begin
               if !pi = numparts - 1 then decr ascends;
               if !ascends = 0 then v := dparent
               else begin
                 let tailparts = Array.to_list (Array.sub pa (!pi + 1) (numparts - (!pi + 1))) in
                 let fullpath = flatten (lst [slice ~start:(Num (float_of_int (- !ascends))) dpath; lst tailparts]) in
                 v := (if !ascends <= size dpath then getpath ~inj:INone store fullpath else Noval);
                 continue := false
               end
             end else v := dparent
           end else v := getprop !v part;
           if !continue then incr pi
         done
       end
     end);
    (match ia_handler inj with
     | Some h when ia_is_some inj ->
       let refp = pathify path in
       (match inj with
        | IInj i -> v := h i !v refp store
        | _ -> v := h (Option.get !dummy_inj_ref) !v refp store)
     | _ -> ());
    !v

and setpath ?(inj = INone) store path v =
  condense_guard store;
  let ptype = typify path in
  let parts =
    if (t_list land ptype) > 0 then (match path with List r -> lst !r | _ -> empty_list ())
    else if (t_string land ptype) > 0 then (match path with Str s -> lst (List.map (fun x -> Str x) (String.split_on_char '.' s)) | _ -> empty_list ())
    else if (t_number land ptype) > 0 then lst [path]
    else Noval
  in
  if is_noval parts then Noval
  else begin
    let base = (match inj with INone -> Noval | _ -> ia_base inj) in
    let numparts = size parts in
    let parent = ref (if iskey base then getprop ~alt:store store base else store) in
    for pi = 0 to numparts - 2 do
      let pkey = getelem parts (Num (float_of_int pi)) in
      let np = getprop !parent pkey in
      let np = if not (isnode np) then begin
          let nextpart = getelem parts (Num (float_of_int (pi + 1))) in
          let nn = if (t_number land typify nextpart) > 0 then empty_list () else empty_map () in
          ignore (setprop !parent pkey nn); nn
        end else np in
      parent := np
    done;
    if is_delete v then ignore (delprop !parent (getelem parts (Num (-1.0))))
    else ignore (setprop !parent (getelem parts (Num (-1.0))) v);
    !parent
  end

(* ----- string-pattern helpers (hand-rolled, RE2-subset-free) ----- *)

and starts_with s pre =
  String.length s >= String.length pre && String.sub s 0 (String.length pre) = pre

and replace_all s find_ repl =
  if find_ = "" then s
  else begin
    let b = Buffer.create (String.length s) in
    let flen = String.length find_ in let n = String.length s in let i = ref 0 in
    while !i < n do
      if !i + flen <= n && String.sub s !i flen = find_ then (Buffer.add_string b repl; i := !i + flen)
      else (Buffer.add_char b s.[!i]; incr i)
    done; Buffer.contents b
  end

(* R_META_PATH = ^([^$]+)\$([=~])(.+)$ *)
and meta_path_match s =
  match String.index_opt s '$' with
  | Some i when i > 0 && i + 1 < String.length s
                && (s.[i + 1] = '=' || s.[i + 1] = '~')
                && i + 2 <= String.length s - 1 ->
    Some (String.sub s 0 i, String.make 1 s.[i + 1], String.sub s (i + 2) (String.length s - i - 2))
  | _ -> None

(* R_INJECTION_FULL: whole string is a single backtick injection; returns the
   captured reference ($NAME with trailing digits stripped, or the literal). *)
and injection_full s =
  let n = String.length s in
  if n >= 2 && s.[0] = '`' && s.[n - 1] = '`' then begin
    let inner = String.sub s 1 (n - 2) in
    if String.contains inner '`' then None
    else begin
      (* $[A-Z]+[0-9]*$ -> group is $ + uppercase run *)
      let is_dollar_upper =
        String.length inner > 1 && inner.[0] = '$' &&
        (let j = ref 1 in
         while !j < String.length inner && inner.[!j] >= 'A' && inner.[!j] <= 'Z' do incr j done;
         let letters_end = !j in
         letters_end > 1 &&
         (let k = ref letters_end in
          while !k < String.length inner && inner.[!k] >= '0' && inner.[!k] <= '9' do incr k done;
          !k = String.length inner))
      in
      if is_dollar_upper then begin
        let j = ref 1 in
        while !j < String.length inner && inner.[!j] >= 'A' && inner.[!j] <= 'Z' do incr j done;
        Some (String.sub inner 0 !j)
      end else Some inner
    end
  end else None

(* replace each `...` (R_INJECTION_PARTIAL) using f on the inner text *)
and injection_partial_replace s f =
  let n = String.length s in
  let b = Buffer.create n in
  let i = ref 0 in
  while !i < n do
    if s.[!i] = '`' then begin
      match String.index_from_opt s (!i + 1) '`' with
      | Some j ->
        let inner = String.sub s (!i + 1) (j - !i - 1) in
        Buffer.add_string b (f inner);
        i := j + 1
      | None -> Buffer.add_char b s.[!i]; incr i
    end else (Buffer.add_char b s.[!i]; incr i)
  done;
  Buffer.contents b

(* replace `$NAME` -> name (lowercase), used in validate error descriptions *)
and replace_transform_names s =
  let n = String.length s in
  let b = Buffer.create n in
  let i = ref 0 in
  while !i < n do
    if s.[!i] = '`' && !i + 1 < n && s.[!i + 1] = '$' then begin
      let j = ref (!i + 2) in
      while !j < n && s.[!j] >= 'A' && s.[!j] <= 'Z' do incr j done;
      if !j < n && s.[!j] = '`' && !j > !i + 2 then begin
        Buffer.add_string b (String.lowercase_ascii (String.sub s (!i + 2) (!j - !i - 2)));
        i := !j + 1
      end else (Buffer.add_char b s.[!i]; incr i)
    end else (Buffer.add_char b s.[!i]; incr i)
  done;
  Buffer.contents b

(* ----- Injection ----- *)

and new_inj v parent =
  { mode = m_val; full = false; keyi = 0;
    keys = lst [Str s_dtop]; key = Str s_dtop; ival = v; parent;
    path = lst [Str s_dtop]; nodes = lst [parent]; handler = inject_handler;
    errs = empty_list (); meta = empty_map (); dparent = Noval; dpath = lst [Str s_dtop];
    base = Str s_dtop; modify = None; prior = None; extra = Noval; named = false }

and inj_descend inj =
  (match inj.meta with Map m ->
    let d = (match omap_get m "__d" with Some (Num n) -> n | _ -> 0.0) in
    omap_set m "__d" (Num (d +. 1.0)) | _ -> ());
  let parentkey = getelem inj.path (Num (-2.0)) in
  if is_noval inj.dparent then begin
    if size inj.dpath > 1 then
      inj.dpath <- (match inj.dpath, parentkey with List r, _ -> lst (!r @ [parentkey]) | _ -> inj.dpath)
  end else if not (is_noval parentkey) then begin
    inj.dparent <- getprop inj.dparent parentkey;
    let lastpart = getelem inj.dpath (Num (-1.0)) in
    if lastpart = Str ("$:" ^ js_string parentkey) then
      inj.dpath <- slice ~start:(Num (-1.0)) inj.dpath
    else inj.dpath <- (match inj.dpath with List r -> lst (!r @ [parentkey]) | _ -> inj.dpath)
  end;
  inj.dparent

and inj_child inj keyi keys =
  let key = strkey ~key:(getelem keys (Num (float_of_int keyi))) () in
  let v = inj.ival in
  let cinj = {
    mode = inj.mode; full = inj.full; keyi; keys; key = Str key;
    ival = getprop v (Str key); parent = v;
    path = (match inj.path with List r -> lst (!r @ [Str key]) | _ -> lst [Str key]);
    nodes = (match inj.nodes with List r -> lst (!r @ [v]) | _ -> lst [v]);
    handler = inj.handler; errs = inj.errs; meta = inj.meta; base = inj.base;
    modify = inj.modify; prior = Some inj;
    dpath = (match inj.dpath with List r -> lst !r | _ -> inj.dpath);
    dparent = inj.dparent; extra = inj.extra; named = false;
  } in
  cinj

and inj_setval ?(ancestor = 1) inj v =
  let target, key =
    if ancestor < 2 then inj.parent, inj.key
    else getelem inj.nodes (Num (float_of_int (- ancestor))), getelem inj.path (Num (float_of_int (- ancestor)))
  in
  (* A list keeps the removed slot as a hole until inject's loop ends. *)
  if is_noval v then (if ancestor < 2 && islist target then setprop target key skip else delprop target key)
  else setprop target key v

(* ----- inject ----- *)

(* A key that holds a command, such as `$MERGE0`. *)
and iscmdkey k =
  let n = String.length k in
  let rec at i = i + 1 < n && ((k.[i] = '`' && k.[i + 1] = '$') || at (i + 1)) in
  at 0

and inject ?(inj = INone) v store =
  let state =
    match inj with
    | IInj i -> i
    | _ ->
      let parent = Map { entries = [(s_dtop, v)] } in
      let i = new_inj v parent in
      i.dparent <- store;
      i.errs <- getprop ~alt:(empty_list ()) store (Str s_derrs);
      (match i.meta with Map m -> omap_set m "__d" (Num 0.0) | _ -> ());
      (match inj with
       | IDef d ->
         (match d.d_modify with Some _ -> i.modify <- d.d_modify | None -> ());
         (if not (is_noval d.d_extra) then i.extra <- d.d_extra);
         (if not (is_noval d.d_meta) then i.meta <- d.d_meta);
         (match d.d_handler with Some h -> i.handler <- h | None -> ())
       | _ -> ());
      i
  in
  ignore (inj_descend state);
  state.named <- false;
  let v =
    if isnode v then begin
      let nodekeys = ref (
        match v with
        | Map m ->
          let ks = List.map fst m.entries in
          let normal = List.sort compare (List.filter (fun k -> not (iscmdkey k)) ks) in
          let trans = List.sort compare (List.filter iscmdkey ks) in
          state.named <- normal <> [];
          normal @ trans
        | List r -> List.mapi (fun i _ -> string_of_int i) !r
        | _ -> [])
      in
      let nki = ref 0 in
      let continue = ref true in
      while !continue && !nki < List.length !nodekeys do
        let childinj = inj_child state !nki (lst (List.map (fun s -> Str s) !nodekeys)) in
        let nodekey = childinj.key in
        childinj.mode <- m_keypre;
        let prekey = injectstr (js_string nodekey) store (Some childinj) in
        nodekeys := List.map js_string (match childinj.keys with List r -> !r | _ -> []);
        (if not (is_noval prekey) then begin
            childinj.ival <- getprop v prekey;
            childinj.mode <- m_val;
            ignore (inject ~inj:(IInj childinj) childinj.ival store);
            nodekeys := List.map js_string (match childinj.keys with List r -> !r | _ -> []);
            childinj.mode <- m_keypost;
            ignore (injectstr (js_string nodekey) store (Some childinj));
            nodekeys := List.map js_string (match childinj.keys with List r -> !r | _ -> [])
          end);
        nki := childinj.keyi + 1;
        ignore continue
      done;
      (match v with List r -> r := List.filter (fun x -> not (is_skip x)) !r | _ -> ());
      v
    end else if (match v with Str _ -> true | _ -> false) then begin
      state.mode <- m_val;
      let nv = injectstr (js_string v) store (Some state) in
      (if not (is_skip nv) then ignore (inj_setval state nv));
      nv
    end else v
  in
  (match state.modify with
   | Some f when not (is_skip v) ->
     let mkey = state.key in let mparent = state.parent in let mval = getprop mparent mkey in
     f (if is_skip mval then Noval else mval) mkey mparent state
   | _ -> ());
  state.ival <- v;
  lookup_ state.parent (Str s_dtop)

and inject_handler inj v refstr store =
  let iscmd = isfunc v && (refstr = "" || starts_with refstr s_ds) in
  if iscmd then (match v with Func f -> f inj v refstr store | _ -> v)
  else if state_mode_is_val inj && inj.full then (ignore (inj_setval inj v); v)
  else v

and state_mode_is_val inj = (inj.mode = m_val)

and injectstr v store inj_opt =
  if v = s_mt then Str s_mt
  else begin
    match injection_full v with
    | Some pathref0 ->
      (match inj_opt with Some i -> i.full <- true | None -> ());
      let pathref = if String.length pathref0 > 3 then
          replace_all (replace_all pathref0 "$BT" s_bt) "$DS" s_ds else pathref0 in
      let ia = (match inj_opt with Some i -> IInj i | None -> INone) in
      let out = getpath ~inj:ia store (Str pathref) in
      (* out may be any value, returned as the injected value *)
      out_to_val out
    | None ->
      let out = injection_partial_replace v (fun ref0 ->
          let refp = if String.length ref0 > 3 then
              replace_all (replace_all ref0 "$BT" s_bt) "$DS" s_ds else ref0 in
          (match inj_opt with Some i -> i.full <- false | None -> ());
          let ia = (match inj_opt with Some i -> IInj i | None -> INone) in
          let found = getpath ~inj:ia store (Str refp) in
          match found with
          | Noval -> s_mt
          | Str s -> if s = "__NULL__" then "null" else s
          | Func _ -> s_mt
          | _ -> (try json_encode found with _ -> stringify found))
      in
      (match inj_opt with
       | Some i when isfunc_handler i ->
         i.full <- true; out_to_val (i.handler i (Str out) v store)
       | _ -> Str out)
  end

and out_to_val v = v
and isfunc_handler _i = true

(* ----- transform commands ----- *)

and transform_delete inj _v _ref _store = ignore (inj_setval inj Noval); Noval

and transform_copy inj _v _ref _store =
  if not (check_placement m_val "COPY" t_any inj) then Noval
  else begin
    let out = lookup_ inj.dparent inj.key in
    ignore (inj_setval inj out); out
  end

and transform_key inj _v _ref _store =
  if inj.mode <> m_val then Noval
  else begin
    let keyspec = lookup_ inj.parent (Str s_bkey) in
    if not (is_noval keyspec) then (ignore (delprop inj.parent (Str s_bkey)); getprop inj.dparent keyspec)
    else
      let anno = lookup_ inj.parent (Str s_banno) in
      let fromanno = lookup_ anno (Str s_key) in
      if not (is_noval fromanno) then fromanno
      else getelem inj.path (Num (-2.0))
  end

and transform_anno inj _v _ref _store = ignore (delprop inj.parent (Str s_banno)); Noval

and transform_merge inj _v _ref _store =
  if inj.mode = m_keypre then inj.key
  else if inj.mode = m_keypost then begin
    let args0 = getprop inj.parent inj.key in
    let args = if islist args0 then args0 else lst [args0] in
    ignore (inj_setval inj Noval);
    let mergelist = flatten (lst [lst [inj.parent]; args; lst [clone inj.parent]]) in
    ignore (merge mergelist);
    inj.key
  end else Noval

and transform_each inj _v _ref store =
  if not (check_placement m_val "EACH" t_list inj) then Noval
  else begin
    (if islist inj.keys then ignore (slice ~start:(Num 0.0) ~stop:(Num 1.0) ~mutate:true inj.keys));
    let args = injector_args [t_string; t_any] (slice ~start:(Num 1.0) inj.parent) in
    let err = List.nth args 0 in
    if not (is_noval err) then (push_err inj ("$EACH: " ^ js_string err); Noval)
    else begin
      let srcpath = List.nth args 1 in
      let child_tm = List.nth args 2 in
      let srcstore = getprop ~alt:store store inj.base in
      let src = getpath ~inj:(IInj inj) srcstore srcpath in
      let tkey = getelem inj.path (Num (-2.0)) in
      let nodes = inj.nodes in
      let target =
        let t = getelem nodes (Num (-2.0)) in
        if is_nullish t then getelem nodes (Num (-1.0)) else t in
      let tval = ref [] in
      let rval = ref (empty_list ()) in
      (if isnode src then begin
          (match src with
           | List r -> List.iter (fun _ -> tval := clone child_tm :: !tval) !r
           | Map m -> List.iter (fun (k, _) ->
               let cc = clone child_tm in
               (if ismap cc then ignore (setprop cc (Str s_banno) (Map { entries = [(s_key, Str k)] })));
               tval := cc :: !tval) m.entries
           | _ -> ());
          let tvall = List.rev !tval in
          let tvalv = lst tvall in
          let tcurrent = (match src with
              | Map m -> lst (List.map snd m.entries)
              | List r -> lst !r | _ -> src) in
          if List.length tvall > 0 then begin
            let path = inj.path in
            let ckey = getelem path (Num (-2.0)) in
            let plist = (match path with List r -> !r | _ -> []) in
            let tpath = lst (if plist = [] then [] else List.filteri (fun i _ -> i < List.length plist - 1) plist) in
            let dpath = ref [Str s_dtop] in
            (match srcpath with Str sp when sp <> s_mt ->
              List.iter (fun p -> if p <> s_mt then dpath := !dpath @ [Str p]) (String.split_on_char '.' sp)
                                  | _ -> ());
            (if not (is_noval ckey) then dpath := !dpath @ [Str ("$:" ^ js_string ckey)]);
            let tcur = ref (Map { entries = [(js_string ckey, tcurrent)] }) in
            (if size tpath > 1 then begin
                let pkey = getelem ~alt:(Str s_dtop) path (Num (-3.0)) in
                dpath := !dpath @ [Str ("$:" ^ js_string pkey)];
                tcur := Map { entries = [(js_string pkey, !tcur)] }
              end);
            let tinj = inj_child inj 0 (if not (is_noval ckey) then lst [ckey] else empty_list ()) in
            tinj.path <- tpath;
            let nlist = (match nodes with List r -> !r | _ -> []) in
            tinj.nodes <- lst (if nlist = [] then [] else List.filteri (fun i _ -> i < List.length nlist - 1) nlist);
            tinj.parent <- (if size tinj.nodes > 0 then getelem tinj.nodes (Num (-1.0)) else Noval);
            (if not (is_noval ckey) && not (is_noval tinj.parent) then ignore (setprop tinj.parent ckey tvalv));
            tinj.ival <- tvalv;
            tinj.dpath <- lst !dpath;
            tinj.dparent <- !tcur;
            ignore (inject ~inj:(IInj tinj) tvalv store);
            rval := tinj.ival
          end
        end);
      ignore (setprop target tkey !rval);
      if islist !rval && size !rval > 0 then getelem !rval (Num 0.0) else Noval
    end
  end

and transform_pack inj _v _ref store =
  if not (check_placement m_keypre "PACK" t_map inj) then Noval
  else begin
    let path = inj.path in let nodes = inj.nodes in
    let args = injector_args [t_string; t_any] (getprop inj.parent inj.key) in
    let err = List.nth args 0 in
    if not (is_noval err) then (push_err inj ("$PACK: " ^ js_string err); Noval)
    else begin
      let srcpath = List.nth args 1 in
      let origchildspec = List.nth args 2 in
      let tkey = getelem path (Num (-2.0)) in
      let pathsize = size path in
      let target =
        let t = getelem nodes (Num (float_of_int (pathsize - 2))) in
        if is_nullish t then getelem nodes (Num (float_of_int (pathsize - 1))) else t in
      let srcstore = getprop ~alt:store store inj.base in
      let src0 = getpath ~inj:(IInj inj) srcstore srcpath in
      let src =
        if not (islist src0) then
          (if ismap src0 then
             lst (List.map (fun (k, node) ->
                 ignore (setprop node (Str s_banno) (Map { entries = [(s_key, Str k)] })); node)
                 (items_pairs src0))
           else Noval)
        else src0 in
      if is_noval src then Noval
      else begin
        let keypath = getprop origchildspec (Str s_bkey) in
        let childspec = delprop origchildspec (Str s_bkey) in
        let child = getprop ~alt:childspec childspec (Str s_bval) in
        let tval = empty_map () in
        List.iter (fun (srckey, srcnode) ->
            let k =
              if is_noval keypath then Str srckey
              else (match keypath with
                  | Str kp when starts_with kp s_bt ->
                    inject (Str kp) (merge ~maxdepth:(Num 1.0) (lst [empty_map (); store; Map { entries = [(s_dtop, srcnode)] }]))
                  | _ -> getpath ~inj:(IInj inj) srcnode keypath) in
            let tchild = clone child in
            ignore (setprop tval k tchild);
            let anno = getprop srcnode (Str s_banno) in
            if is_noval anno then ignore (delprop tchild (Str s_banno))
            else ignore (setprop tchild (Str s_banno) anno)) (items_pairs src);
        let rval = ref (empty_map ()) in
        (if not (isempty tval) then begin
            let tsrc = empty_map () in
            List.iteri (fun i node ->
                let kn =
                  if is_noval keypath then vint i
                  else (match keypath with
                      | Str kp when starts_with kp s_bt ->
                        inject (Str kp) (merge ~maxdepth:(Num 1.0) (lst [empty_map (); store; Map { entries = [(s_dtop, node)] }]))
                      | _ -> getpath ~inj:(IInj inj) node keypath) in
                ignore (setprop tsrc kn node))
              (match src with List r -> !r | _ -> []);
            let tpath = slice ~start:(Num (-1.0)) inj.path in
            let ckey = getelem inj.path (Num (-2.0)) in
            let dpath = ref [Str s_dtop] in
            (match srcpath with Str sp ->
              List.iter (fun p -> if p <> s_mt then dpath := !dpath @ [Str p]) (String.split_on_char '.' sp)
                                  | _ -> ());
            dpath := !dpath @ [Str ("$:" ^ js_string ckey)];
            let tcur = ref (Map { entries = [(js_string ckey, tsrc)] }) in
            (if size tpath > 1 then begin
                let pkey = getelem ~alt:(Str s_dtop) inj.path (Num (-3.0)) in
                dpath := !dpath @ [Str ("$:" ^ js_string pkey)];
                tcur := Map { entries = [(js_string pkey, !tcur)] }
              end);
            let tinj = inj_child inj 0 (lst [ckey]) in
            tinj.path <- tpath;
            tinj.nodes <- slice ~start:(Num (-1.0)) inj.nodes;
            tinj.parent <- getelem tinj.nodes (Num (-1.0));
            tinj.ival <- tval;
            tinj.dpath <- lst !dpath;
            tinj.dparent <- !tcur;
            ignore (inject ~inj:(IInj tinj) tval store);
            rval := tinj.ival
          end);
        ignore (setprop target tkey !rval);
        Noval
      end
    end
  end

and transform_ref inj _v _ref store =
  if inj.mode <> m_val then Noval
  else begin
    let refpath = lookup_ inj.parent (Num 1.0) in
    inj.keyi <- size inj.keys;
    let spec_func = getprop store (Str s_dspec) in
    (match spec_func with
     | Func f ->
       let spec = f inj Noval "" Noval in
       (* A relative path starts where this slot is, so .x is a sibling. *)
       let dpath = slice ~start:(Num 1.0) ~stop:(Num (-2.0)) inj.path in
       let dparent = getpath ~inj:INone spec dpath in
       let refinj = IDef { (default_injdef ()) with d_dpath = dpath; d_dparent = dparent } in
       let found = getpath ~inj:refinj spec refpath in
       (* A chain of references that comes back to a path it has named names nothing. *)
       let rec cycles seen next =
         islist next && lookup_ next (Num 0.0) = Str "`$REF`"
         && (let np = lookup_ next (Num 1.0) in
             List.exists (deepequal np) seen || cycles (np :: seen) (getpath ~inj:refinj spec np))
       in
       let refv = if cycles [refpath] found then Noval else found in
       let has_sub = ref false in
       (if isnode refv then ignore (walk ~before:(fun _k v2 _p _path -> (if v2 = Str "`$REF`" then has_sub := true); v2) refv));
       (* A recursive reference stops where the data does. *)
       let tval = getpath ~inj:INone store (slice ~start:(Num (-1.0)) inj.path) in
       let rval = if not !has_sub || not (is_noval tval) then clone refv else Noval in
       (* The enclosing loop injects the referenced spec in this list's place, so
          neither this pass nor this element leaves a value for modify to check. *)
       let grandparent = inj_setval ~ancestor:2 inj rval in
       (match inj.prior with
        | Some p ->
          p.modify <- None;
          if islist grandparent || not (is_noval rval) then p.keyi <- p.keyi - 1
        | None -> ());
       skip
     | _ -> Noval)
  end

and jsstr v = match v with Null -> "null" | Bool b -> if b then "true" else "false" | _ -> js_string v

(* The digits after a 0x, 0o or 0b, rounded once however many there are. *)
and radix_number t =
  let bits = match t.[1] with 'x' | 'X' -> 4 | 'o' | 'O' -> 3 | _ -> 1 in
  let n = ref 0 and scale = ref 1.0 and ok = ref true in
  String.iteri (fun i c ->
      if 1 < i then begin
        let digit = match c with
          | '0'..'9' -> Char.code c - Char.code '0'
          | 'a'..'f' | 'A'..'F' -> Char.code (Char.lowercase_ascii c) - Char.code 'a' + 10
          | _ -> 16 in
        if 1 lsl bits <= digit then ok := false
        else if !n < 1 lsl 56 then n := (!n lsl bits) lor digit
        else begin
          if digit <> 0 then n := !n lor 1;
          scale := !scale *. float_of_int (1 lsl bits)
        end
      end) t;
  if !ok then float_of_int !n *. !scale else Float.nan

(* JavaScript's Number(v) over a scalar: NaN where it holds no number. *)
and js_number v = match v with
  | Num n -> n
  | Bool b -> if b then 1.0 else 0.0
  | Str s ->
    let t = String.trim s in
    let radix = 2 < String.length t && t.[0] = '0'
                && String.contains "xXoObB" t.[1] in
    (* float_of_string also reads digit separators, hex floats, inf and nan. *)
    let decimal = t = "Infinity" || t = "+Infinity" || t = "-Infinity"
                  || String.for_all (String.contains "0123456789.eE+-") t in
    if t = "" then 0.0
    else if radix then radix_number t
    else if decimal then Option.value (float_of_string_opt t) ~default:Float.nan
    else Float.nan
  | _ -> Float.nan

and formatter_tbl = [
  ("identity", (fun _k v -> v));
  ("upper", (fun _k v -> if isnode v then v else Str (String.uppercase_ascii (jsstr v))));
  ("lower", (fun _k v -> if isnode v then v else Str (String.lowercase_ascii (jsstr v))));
  ("string", (fun _k v -> if isnode v then v else Str (jsstr v)));
  ("number", (fun _k v -> if isnode v then v else
                 let n = js_number v in Num (if Float.is_nan n then 0.0 else n)));
  ("integer", (fun _k v -> if isnode v then v else
                  let n = js_number v in
                  Num (if Float.is_finite n then Float.of_int (int_of_float n) else 0.0)));
  ("concat", (fun k v -> if is_noval k && islist v then
                 Str (join ~sep:(Str s_mt) (items_v v (fun (_, x) -> if isnode x then Str s_mt else Str (jsstr x))))
               else v));
]

and check_placement modes ijname parenttypes inj =
  let modenum = inj.mode in
  if (modes land modenum) = 0 then begin
    let allowed = List.filter (fun m -> (modes land m) <> 0) [m_keypre; m_keypost; m_val] in
    let placements = String.concat "," (List.map (fun m -> if m = m_val then "value" else "key") allowed) in
    let cur = if modenum = m_val then "value" else "key" in
    ignore (setprop inj.errs (Num (float_of_int (size inj.errs))) (Str (Printf.sprintf "$%s: invalid placement as %s, expected: %s." ijname cur placements)));
    false
  end else if not (isempty (Num (float_of_int parenttypes))) then begin
    let ptype = typify inj.parent in
    if (parenttypes land ptype) = 0 then begin
      ignore (setprop inj.errs (Num (float_of_int (size inj.errs)))
                (Str (Printf.sprintf "$%s: invalid placement in parent %s, expected: %s." ijname (typename ptype) (typename parenttypes))));
      false
    end else true
  end else true

and injector_args argtypes args =
  let numargs = List.length argtypes in
  let found = Array.make (1 + numargs) Noval in
  let err = ref None in
  (try
     List.iteri (fun argi at ->
         let arg = lookup_ args (Num (float_of_int argi)) in
         let argtype = typify arg in
         if (at land argtype) = 0 then begin
           found.(0) <- Str (Printf.sprintf "invalid argument: %s (%s at position %d) is not of type: %s."
                               (stringify ~maxlen:(Num 22.0) arg) (typename argtype) (1 + argi) (typename at));
           err := Some (); raise Exit
         end else found.(1 + argi) <- arg) argtypes
   with Exit -> ());
  ignore !err;
  Array.to_list found

and inject_child child store inj =
  let cinj = ref inj in
  (match inj.prior with
   | Some prior ->
     (match prior.prior with
      | Some pprior ->
        let c = inj_child pprior prior.keyi prior.keys in
        c.ival <- child; ignore (setprop c.parent prior.key child); cinj := c
      | None ->
        let c = inj_child prior inj.keyi inj.keys in
        c.ival <- child; ignore (setprop c.parent inj.key child); cinj := c)
   | None -> ());
  ignore (inject ~inj:(IInj !cinj) child store);
  !cinj

and transform_format inj _v _ref store =
  ignore (slice ~start:(Num 0.0) ~stop:(Num 1.0) ~mutate:true inj.keys);
  if inj.mode <> m_val then Noval
  else begin
    let name = lookup_ inj.parent (Num 1.0) in
    let child = lookup_ inj.parent (Num 2.0) in
    let tkey = getelem inj.path (Num (-2.0)) in
    let target = let t = getelem inj.nodes (Num (-2.0)) in if is_nullish t then getelem inj.nodes (Num (-1.0)) else t in
    let cinj = inject_child child store inj in
    let resolved = cinj.ival in
    let formatter =
      if (t_function land typify name) > 0 then
        Some (fun k v -> match name with Func f -> f (Option.get !dummy_inj_ref) v (js_string k) Noval | _ -> v)
      else (match List.assoc_opt (js_string name) formatter_tbl with Some f -> Some f | None -> None)
    in
    match formatter with
    | None -> ignore (setprop inj.errs (Num (float_of_int (size inj.errs))) (Str (Printf.sprintf "$FORMAT: unknown format: %s." (stringify name)))); Noval
    | Some f ->
      let out = walk ~before:(fun k v _p _path -> f k v) resolved in
      ignore (setprop target tkey out); out
  end

and transform_apply inj _v _ref store =
  if not (check_placement m_val "APPLY" t_list inj) then Noval
  else begin
    let res = injector_args [t_function; t_any] (slice ~start:(Num 1.0) inj.parent) in
    let err = List.nth res 0 in
    let apply_fn = List.nth res 1 in
    let child = if List.length res > 2 then List.nth res 2 else Noval in
    if not (is_noval err) then (ignore (setprop inj.errs (Num (float_of_int (size inj.errs))) (Str ("$APPLY: " ^ js_string err))); Noval)
    else begin
      let tkey = getelem inj.path (Num (-2.0)) in
      let target = let t = getelem inj.nodes (Num (-2.0)) in if is_nullish t then getelem inj.nodes (Num (-1.0)) else t in
      let cinj = inject_child child store inj in
      let resolved = cinj.ival in
      let out = (match apply_fn with Func f -> f cinj resolved "" store | _ -> Noval) in
      ignore (setprop target tkey out); out
    end
  end

and transform ?(inj = INone) data spec =
  let origspec = spec in
  let spec = clone spec in
  let extra = (match inj with IDef d -> d.d_extra | _ -> Noval) in
  let collect = (match inj with IDef d -> not (is_noval d.d_errs) | _ -> false) in
  let errs = (match inj with IDef d when collect -> d.d_errs | _ -> empty_list ()) in
  let extra_transforms = empty_map () in
  let extra_data = empty_map () in
  (if not (is_noval extra) then
     List.iter (fun (k, v) ->
         if starts_with k s_ds then ignore (setprop extra_transforms (Str k) v)
         else ignore (setprop extra_data (Str k) v)) (items_pairs extra));
  (* Without extra data the clone is already a private copy, so no merge. *)
  let data_clone =
    if isempty extra_data then clone data
    else merge (lst [clone extra_data; clone data]) in
  let store = empty_map () in
  let put k v = ignore (setprop store (Str k) v) in
  put s_dtop data_clone;
  put s_dspec (Func (fun _ _ _ _ -> origspec));
  put "$BT" (Func (fun _ _ _ _ -> Str s_bt));
  put "$DS" (Func (fun _ _ _ _ -> Str s_ds));
  put "$WHEN" (Func (fun _ _ _ _ -> Str "1970-01-01T00:00:00.000Z"));
  put "$DELETE" (Func transform_delete);
  put "$COPY" (Func transform_copy);
  put "$KEY" (Func transform_key);
  put "$ANNO" (Func transform_anno);
  put "$MERGE" (Func transform_merge);
  put "$EACH" (Func transform_each);
  put "$PACK" (Func transform_pack);
  put "$REF" (Func transform_ref);
  put "$FORMAT" (Func transform_format);
  put "$APPLY" (Func transform_apply);
  List.iter (fun (k, v) -> put k v) (items_pairs extra_transforms);
  put s_derrs errs;
  let idef = { (default_injdef ()) with d_errs = errs } in
  (match inj with
   | IDef d ->
     idef.d_meta <- d.d_meta; idef.d_modify <- d.d_modify; idef.d_handler <- d.d_handler;
     idef.d_base <- d.d_base
   | _ -> ());
  let out = inject ~inj:(IDef idef) spec store in
  if size errs > 0 && not collect then raise (Struct_error (join ~sep:(Str " | ") errs));
  out

and default_injdef () =
  { d_meta = Noval; d_extra = Noval; d_errs = Noval; d_modify = None; d_handler = None;
    d_base = Noval; d_dparent = Noval; d_dpath = Noval; d_key = Noval }

(* ----- validate ----- *)

and invalid_type_msg path needtype vt v _whence =
  let vs = if is_nullish v then "no value" else stringify v in
  "Expected "
  ^ (if size path > 1 then "field " ^ pathify ~startin:(Num 1.0) path ^ " to be " else "")
  ^ needtype ^ ", but found "
  ^ (if not (is_nullish v) then typename vt ^ s_viz else "")
  ^ vs ^ "."

and validate_string inj _v _ref _store =
  let out = lookup_ inj.dparent inj.key in
  let t = typify out in
  if (t_string land t) = 0 then (push_err inj (invalid_type_msg inj.path s_string t out "V1010"); out)
  else if out = Str s_mt then (push_err inj ("Empty string at " ^ pathify ~startin:(Num 1.0) inj.path); out)
  else out

and push_err inj msg = ignore (setprop inj.errs (Num (float_of_int (size inj.errs))) (Str msg))

and validate_type inj _v refstr _store =
  let tname = if String.length refstr > 1 then String.lowercase_ascii (String.sub refstr 1 (String.length refstr - 1)) else "any" in
  let idx = (let r = ref (-1) in Array.iteri (fun i x -> if x = tname && !r < 0 then r := i) typename_tbl; !r) in
  let typev0 = if idx >= 0 then 1 lsl (31 - idx) else 0 in
  let typev = if tname = s_nil then typev0 lor t_null else typev0 in
  let out = lookup_ inj.dparent inj.key in
  let t = typify out in
  if (t land typev) = 0 then (push_err inj (invalid_type_msg inj.path tname t out "V1001"); out)
  else out

and validate_any inj _v _ref _store = lookup_ inj.dparent inj.key

and validate_child inj _v _ref _store =
  let parent = inj.parent in let key = inj.key in let path = inj.path in let keys = inj.keys in
  if inj.mode = m_keypre then begin
    let childtm = getprop parent key in
    let pkey = getelem path (Num (-2.0)) in
    let tval = getprop inj.dparent pkey in
    if is_noval tval then begin
      List.iter (fun ckey -> ignore (setprop parent (Str ckey) (clone childtm)); ignore (setprop keys (Num (float_of_int (size keys))) (Str ckey))) (keysof (empty_map ()));
      ignore (delprop parent key); Noval
    end else if not (ismap tval) then
      (* validation reports the mismatch, once. *)
      Noval
    else begin
      List.iter (fun ckey -> ignore (setprop parent (Str ckey) (clone childtm)); ignore (setprop keys (Num (float_of_int (size keys))) (Str ckey))) (ownkeys inj tval);
      ignore (delprop parent key); Noval
    end
  end else if inj.mode = m_val then begin
    let childtm = getprop parent (Num 1.0) in
    if not (islist parent) then (push_err inj "Invalid $CHILD as value"; Noval)
    else if is_noval inj.dparent then (match parent with List r -> r := []; Noval | _ -> Noval)
    else if not (islist inj.dparent) then begin
      inj.keyi <- size parent; inj.dparent
    end else begin
      List.iter (fun (k, _) -> ignore (setprop parent (Str k) (clone childtm))) (items_pairs inj.dparent);
      (match parent with List r -> let n = size inj.dparent in r := (let a = Array.of_list !r in Array.to_list (Array.sub a 0 (min n (Array.length a)))) | _ -> ());
      (* NOTE: modifying inj! This extends the child value loop in inject
         to cover every cloned child. *)
      for ckeyi = size keys to size parent - 1 do
        ignore (setprop keys (Num (float_of_int (size keys))) (Str (strkey ~key:(Num (float_of_int ckeyi)) ())))
      done;
      (* Restart the child value loop at the first element (the loop
         increments keyi on resume) so that the first element is also
         validated against the child template. *)
      inj.keyi <- -1;
      (* skip leaves the cloned child template in place at the first
         element so the resumed loop can validate it. *)
      skip
    end
  end else Noval

(* The members a spec does not name: the map form is a key, the list form a
   tuple's last item. Each places clones of its spec for the loop to check. *)
and validate_rest inj _v _ref _store =
  let parent = inj.parent in let key = inj.key in let path = inj.path in let keys = inj.keys in
  if inj.mode = m_keypre then begin
    let resttm = lookup_ parent key in
    let tval = getprop inj.dparent (getelem path (Num (-2.0))) in
    (if ismap tval then
       List.iter (fun ckey ->
           if not (List.mem (Str ckey) (match keys with List r -> !r | _ -> [])) then begin
             ignore (setprop parent (Str ckey) (clone resttm));
             ignore (setprop keys (Num (float_of_int (size keys))) (Str ckey))
           end) (ownkeys inj tval));
    ignore (inj_setval inj Noval);
    Noval
  end else
    match inj.prior with
    | Some prior when inj.mode = m_val && islist prior.parent && inj.keyi = 0 ->
      inj.keyi <- size keys;
      prior.modify <- None;
      let tuple = prior.parent in
      let dlist = prior.dparent in
      let numitems = if islist dlist then size dlist else 0 in
      (match list_key prior.key with
       | Some slot when float_of_int numitems <= slot -> ignore (inj_setval ~ancestor:2 inj Noval)
       | slot ->
         let resttm = lookup_ parent (Num 1.0) in
         (match slot with
          | Some s ->
            for i = int_of_float s to numitems - 1 do
              ignore (setprop tuple (Num (float_of_int i)) (clone resttm))
            done
          | None -> ());
         for i = size prior.keys to numitems - 1 do
           ignore (setprop prior.keys (Num (float_of_int (size prior.keys)))
                     (Str (strkey ~key:(Num (float_of_int i)) ())))
         done;
         prior.keyi <- prior.keyi - 1);
      skip
    | _ ->
      push_err inj (restmsg (slice ~start:(Num 1.0) path) " must be the last element of an array.");
      Noval

and restmsg path problem = "The $REST validator at field " ^ pathify path ^ problem

and validate_exact inj _v _ref _store =
  if inj.mode = m_val then begin
    let parent = inj.parent in
    if not (islist parent) || inj.keyi <> 0 then
      (push_err inj ("The $EXACT validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) inj.path ^ " must be the first element of an array."); Noval)
    else begin
      let cval = slotval inj in
      inj.keyi <- size inj.keys;
      (* Replace [$EXACT, ...] with the data value; skip keeps inject off the detached list. *)
      ignore (inj_setval ~ancestor:2 inj cval);
      inj.path <- slice ~start:(Num 0.0) ~stop:(Num (float_of_int (size inj.path - 1))) inj.path;
      let tvals = slice ~start:(Num 1.0) parent in
      if size tvals = 0 then
        (push_err inj ("The $EXACT validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) inj.path ^ " must have at least one argument."); skip)
      else begin
        if not (List.exists (fun tval -> deepequal tval cval) (match tvals with List r -> !r | _ -> [])) then begin
          let valdesc = String.concat ", " (List.map (fun (_, x) -> stringify x) (items_pairs tvals)) in
          let valdesc = replace_transform_names valdesc in
          push_err inj (invalid_type_msg inj.path
                          ((if size inj.path > 1 then "" else "value ") ^ "exactly equal to " ^ (if size tvals = 1 then "" else "one of ") ^ valdesc)
                          (typify cval) cval "V0110")
        end;
        skip
      end
    end
  end else (ignore (delprop inj.parent inj.key); Noval)

(* Count the specs that admit the value: [`$NOF`, count, spec, ...], where
   count is an integer, or a map holding min, max or both. *)
and validate_nof inj _v _ref store = validatecount inj store "$NOF" true

(* Every spec admits the value: [`$ALL`, spec, ...]. *)
and validate_all inj _v _ref store = validatecount inj store "$ALL" false

(* The counting list directives. Without a count, every spec has to admit. *)
and validatecount inj store name counted =
  if inj.mode <> m_val then Noval
  else if not (islist inj.parent) || inj.keyi <> 0 then begin
    push_err inj ("The " ^ name ^ " validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) inj.path ^ " must be the first element of an array.");
    Noval
  end else begin
    let parent = inj.parent in
    let cval = slotval inj in
    inj.keyi <- size inj.keys;
    (* Replace the directive's list with the data value. Each return is skip, so
       that inject leaves the detached list alone and validates nothing in it. *)
    ignore (inj_setval ~ancestor:2 inj cval);
    inj.path <- slice ~start:(Num (-1.0)) inj.path;
    let count = if counted then lookup_ parent (Num 1.0) else Noval in
    let tvals = slice ~start:(Num (if counted then 2.0 else 1.0)) parent in
    let numtvals = size tvals in
    let field = "The " ^ name ^ " validator at field " ^ pathify ~startin:(Num 1.0) inj.path in
    (if numtvals = 0 then
       push_err inj (field ^ (if counted then " must have a count and" else " must have") ^ " at least one argument.")
     else begin
       let lo, hi, countdesc =
         if counted then nofcount count (float_of_int numtvals)
         else (float_of_int numtvals, float_of_int numtvals, Some "all") in
       match countdesc with
       | None -> push_err inj (field ^ " has an invalid count: " ^ stringify count ^ ".")
       | Some countdesc ->
         let tarr = Array.of_list (match tvals with List r -> !r | _ -> []) in
         let admitted = ref 0.0 in
         let ti = ref 0 in
         (* Stop once the specs left cannot change the verdict. *)
         let decided () =
           let left = float_of_int (numtvals - !ti) in
           hi < !admitted || !admitted +. left < lo || (lo <= !admitted && !admitted +. left <= hi) in
         while !ti < numtvals && not (decided ()) do
           if admits cval tarr.(!ti) inj store then admitted := !admitted +. 1.0;
           incr ti
         done;
         if !admitted < lo || hi < !admitted then begin
           let valdesc = String.concat ", " (List.map (fun (_, x) -> stringify x) (items_pairs tvals)) in
           let valdesc = replace_transform_names valdesc in
           push_err inj (invalid_type_msg inj.path (countdesc ^ " of " ^ valdesc) (typify cval) cval "V0310")
         end
     end);
    skip
  end

(* The value's length is within a bound: [`$LEN`, bound, spec?], where the
   bound is as for a $NOF count. A string's length is in code points. *)
and validate_len inj _v _ref store = validatebound inj store "$LEN"

(* The value is a number within a bound: [`$RANGE`, bound, spec?], where the
   bound holds min or gt, max or lt, or one of each. *)
and validate_range inj _v _ref store = validatebound inj store "$RANGE"

and validate_like inj _v _ref store = validatebound inj store "$LIKE"

(* The bounding list directives: a bound or pattern, then at most one spec that also admits. *)
and validatebound inj store name =
  if inj.mode <> m_val then Noval
  else if not (islist inj.parent) || inj.keyi <> 0 then begin
    push_err inj ("The " ^ name ^ " validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) inj.path ^ " must be the first element of an array.");
    Noval
  end else begin
    let parent = inj.parent in
    let cval = slotval inj in
    inj.keyi <- size inj.keys;
    (* As for the counting directives: skip keeps inject off the detached list. *)
    ignore (inj_setval ~ancestor:2 inj cval);
    inj.path <- slice ~start:(Num (-1.0)) inj.path;
    let field = "The " ^ name ^ " validator at field " ^ pathify ~startin:(Num 1.0) inj.path in
    let nargs = size parent - 1 in
    let islen = (name = "$LEN") in
    let islike = (name = "$LIKE") in
    let argname = if islike then "pattern" else "bound" in
    (if nargs < 1 || 2 < nargs then push_err inj (field ^ " must have a " ^ argname ^ " and at most one spec.")
     else begin
       let bound = lookup_ parent (Num 1.0) in
       let like = if islike then likere bound else None in
       let lo, hi, desc =
         if islen then lenbound bound
         else (0.0, 0.0,
               if islike then (match bound, like with Str p, Some _ -> Some ("like /" ^ p ^ "/") | _ -> None)
               else rangedesc bound) in
       match desc with
       | None -> push_err inj (field ^ " has an invalid " ^ argname ^ ": " ^ stringify bound ^ ".")
       | Some desc ->
         let ctype = typify cval in
         let spec = lookup_ parent (Num 2.0) in
         if nargs = 2 && not (admits cval spec inj store) then
           push_err inj (invalid_type_msg inj.path (replace_transform_names (stringify spec)) ctype cval "V0410")
         else if (if islen then t_string lor t_list lor t_map else if islike then t_string else t_number) land ctype = 0 then
           push_err inj (invalid_type_msg inj.path
                           (if islen then "string, list or map" else if islike then s_string else "number")
                           ctype cval "V0420")
         else begin
           let inbound =
             if islen then
               let len =
                 float_of_int (match cval with
                     | Str s -> utf8_length s
                     | Map _ -> List.length (ownkeys inj cval)
                     | _ -> size cval) in
               lo <= len && (hi = -1.0 || len <= hi)
             else if islike then (match like, cval with Some re, Str s -> Vregex.test re s | _ -> false)
             else inrange bound cval in
           if not inbound then
             push_err inj (invalid_type_msg inj.path ((if size inj.path > 1 then "" else "value ") ^ desc) ctype cval "V0430")
         end
     end);
    skip
  end

(* The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
   which are absent when the bound is invalid. *)
and lenbound bound =
  match nofcount bound (-1.0) with
  | _, _, None -> (0.0, 0.0, None)
  | lo, hi, Some _ ->
    let words =
      if lo = hi then num_to_string lo
      else if hi = -1.0 then "at least " ^ num_to_string lo
      else if lo = 0.0 then "at most " ^ num_to_string hi
      else num_to_string lo ^ " to " ^ num_to_string hi in
    (lo, hi, Some ("of length " ^ words))

(* A $LIKE pattern compiled by the port's own regex engine; absent unless it compiles. *)
and likere pattern =
  match pattern with
  | Str p -> (try Some (Vregex.compile p) with _ -> None)
  | _ -> None

(* The words for a $RANGE bound, which are absent when the bound is invalid. *)
and rangedesc bound =
  if not (ismap bound) then None
  else begin
    let mn = lookup_ bound (Str "min") and mx = lookup_ bound (Str "max") in
    let gt = lookup_ bound (Str "gt") and lt = lookup_ bound (Str "lt") in
    let lower = if is_noval mn then gt else mn in
    let upper = if is_noval mx then lt else mx in
    let isnum n = is_noval n || (t_number land typify n) > 0 in
    let num n = (match n with Num x -> x | _ -> 0.0) in
    let valid =
      size bound > 0
      && size bound = List.length (List.filter (fun n -> not (is_noval n)) [mn; mx; gt; lt])
      && (is_noval mn || is_noval gt)
      && (is_noval mx || is_noval lt)
      && isnum mn && isnum mx && isnum gt && isnum lt
      && (is_noval lower || is_noval upper || num lower <= num upper) in
    let part a awords b bwords =
      if not (is_noval a) then Str (awords ^ stringify a)
      else if not (is_noval b) then Str (bwords ^ stringify b)
      else Noval in
    if not valid then None
    else Some (join ~sep:(Str " and ")
                 (lst [part mn "at least " gt "greater than "; part mx "at most " lt "less than "]))
  end

(* A number within a valid $RANGE bound. *)
and inrange bound v =
  let mn = lookup_ bound (Str "min") and mx = lookup_ bound (Str "max") in
  let gt = lookup_ bound (Str "gt") and lt = lookup_ bound (Str "lt") in
  let num n = (match n with Num x -> x | _ -> Float.nan) in
  let x = num v in
  (is_noval mn || num mn <= x) && (is_noval mx || x <= num mx)
  && (is_noval gt || num gt < x) && (is_noval lt || x < num lt)

(* Every key of the data map is admitted by a spec: { `$KEYS`: spec }. *)
and validate_keys inj _v _ref store =
  let path = inj.path in
  if inj.mode <> m_keypre then (push_err inj (keyonlymsg "$KEYS" path); Noval)
  else begin
    let keyspec = lookup_ inj.parent inj.key in
    let tval = getprop inj.dparent (getelem path (Num (-2.0))) in
    (if ismap tval then
       List.iter (fun ckey ->
           if not (admits (Str ckey) keyspec inj store) then
             push_err inj ("Expected key " ^ ckey ^ " at field "
                           ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) path
                           ^ " to match " ^ specdesc keyspec ^ "."))
         (ownkeys inj tval));
    ignore (inj_setval inj Noval);
    Noval
  end

(* The unnamed keys a pattern finds: { `$MATCH`: { pattern: spec, ... } }.
   Each gets a clone of its pattern's spec, or of every one that finds it under $ALL. *)
and validate_match inj _v _ref _store =
  let parent = inj.parent in let key = inj.key in let path = inj.path in let keys = inj.keys in
  if inj.mode <> m_keypre then (push_err inj (keyonlymsg "$MATCH" path); Noval)
  else begin
    let matchtm = lookup_ parent key in
    let tval = getprop inj.dparent (getelem path (Num (-2.0))) in
    let field = "The $MATCH validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) path in
    ignore (inj_setval inj Noval);
    (* Patterns name keys, so the map is closed even when they find none. *)
    (match inj.prior with Some prior -> prior.named <- true | None -> ());
    (if not (ismap matchtm) then push_err inj (field ^ " must be a map of patterns.")
     else begin
       let rec compile likes = function
         | [] -> Some (List.rev likes)
         | pat :: pats ->
           (match likere (Str pat) with
            | None -> push_err inj (field ^ " has an invalid pattern: " ^ pat ^ "."); None
            | Some like -> compile ((pat, like) :: likes) pats) in
       match compile [] (keysof matchtm) with
       | None -> ()
       | Some likes ->
         if ismap tval then
           List.iter (fun ckey ->
               if not (List.mem (Str ckey) (match keys with List r -> !r | _ -> [])) then begin
                 let found = List.filter_map (fun (pat, like) ->
                     if Vregex.test like ckey then Some (clone (lookup_ matchtm (Str pat))) else None) likes in
                 if found <> [] then begin
                   ignore (setprop parent (Str ckey)
                             (match found with [one] -> one | _ -> lst (Str "`$ALL`" :: found)));
                   ignore (setprop keys (Num (float_of_int (size keys))) (Str ckey))
                 end
               end) (ownkeys inj tval)
     end);
    Noval
  end

(* Definitions a $REF can name, which the data is never matched against:
   { `$DEFS`: { name: spec, ... } }. *)
and validate_defs inj _v _ref _store =
  if inj.mode <> m_keypre then (push_err inj (keyonlymsg "$DEFS" inj.path); Noval)
  else (ignore (inj_setval inj Noval); Noval)

and keyonlymsg name path =
  "The " ^ name ^ " validator at field " ^ pathify ~startin:(Num 1.0) path ^ " must be a key of a map."

(* A spec as an error message shows it. *)
and specdesc spec = replace_transform_names (stringify spec)

(* The number of a list's items that a spec admits is within a count:
   [`$CONTAINS`, count, spec], where the count is as for $NOF. *)
and validate_contains inj _v _ref store = validateitems inj store "$CONTAINS"

(* No two of a list's items are equal: [`$UNIQUE`]. With a key, no two of
   its map items hold equal values there: [`$UNIQUE`, key]. *)
and validate_unique inj _v _ref store = validateitems inj store "$UNIQUE"

(* The list directives that read a list's items. *)
and validateitems inj store name =
  if inj.mode <> m_val then Noval
  else if not (islist inj.parent) || inj.keyi <> 0 then begin
    push_err inj ("The " ^ name ^ " validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) inj.path ^ " must be the first element of an array.");
    Noval
  end else begin
    let parent = inj.parent in
    let cval = slotval inj in
    inj.keyi <- size inj.keys;
    (* As for the counting directives: skip keeps inject off the detached list. *)
    ignore (inj_setval ~ancestor:2 inj cval);
    inj.path <- slice ~start:(Num (-1.0)) inj.path;
    let field = "The " ^ name ^ " validator at field " ^ pathify ~startin:(Num 1.0) inj.path in
    let nargs = size parent - 1 in
    let contains = (name = "$CONTAINS") in
    let arg = lookup_ parent (Num 1.0) in
    let items = (match cval with List r -> Array.of_list !r | _ -> [||]) in
    let numitems = Array.length items in
    let lo, hi, countdesc =
      if contains then nofcount arg (float_of_int numitems) else (0.0, 0.0, Some s_mt) in
    let validarg =
      if contains then countdesc <> None
      else nargs = 0 || (match arg with Str s -> s <> s_mt | _ -> false) in
    (if (if contains then nargs <> 2 else 1 < nargs) then
       push_err inj (field ^ (if contains then " must have a count and one spec." else " must have at most one key."))
     else if not validarg then
       push_err inj (field ^ " has an invalid " ^ (if contains then "count" else "key") ^ ": " ^ stringify arg ^ ".")
     else if not (islist cval) then
       push_err inj (invalid_type_msg inj.path s_list (typify cval) cval "V0510")
     else if contains then begin
       let tval = lookup_ parent (Num 2.0) in
       let admitted = ref 0.0 in
       let ii = ref 0 in
       (* Stop once the items left cannot change the verdict. *)
       let decided () =
         let left = float_of_int (numitems - !ii) in
         hi < !admitted || !admitted +. left < lo || (lo <= !admitted && !admitted +. left <= hi) in
       while !ii < numitems && not (decided ()) do
         if admits items.(!ii) tval inj store then admitted := !admitted +. 1.0;
         incr ii
       done;
       if !admitted < lo || hi < !admitted then begin
         let needtype = "a list containing " ^ Option.value ~default:s_mt countdesc ^ " of " ^ specdesc tval in
         push_err inj (invalid_type_msg inj.path needtype (typify cval) cval "V0520")
       end
     end else begin
       (* The values to compare, and the item each came from. With a key, an item
          that lacks it is not compared. *)
       let ukey = if nargs = 0 then None else Some (js_string arg) in
       let uvals = ref [] in
       Array.iteri (fun i item ->
           match ukey with
           | None -> uvals := (i, item) :: !uvals
           | Some k ->
             if not (ismap item) then begin
               let ipath = (match inj.path with List r -> lst (!r @ [Str (string_of_int i)]) | p -> p) in
               push_err inj (invalid_type_msg ipath s_map (typify item) item "V0610")
             end else begin
               let uval = lookup_ item (Str k) in
               if not (is_noval uval) then uvals := (i, uval) :: !uvals
             end) items;
       let uvals = Array.of_list (List.rev !uvals) in
       try
         for bi = 1 to Array.length uvals - 1 do
           for ai = 0 to bi - 1 do
             let (aitem, aval) = uvals.(ai) and (bitem, bval) = uvals.(bi) in
             if deepequal aval bval then begin
               push_err inj ("Expected unique " ^ Option.value ~default:"items" ukey
                             ^ " at field " ^ pathify ~startin:(Num 1.0) inj.path
                             ^ ", but " ^ string_of_int aitem ^ " and " ^ string_of_int bitem
                             ^ " are both: " ^ stringify bval ^ ".");
               raise Exit
             end
           done
         done
       with Exit -> ()
     end);
    skip
  end

(* The spec a condition picks: [`$IF`, cond, then, else?], then when the
   condition admits the value. The condition is read as a select query is. *)
and validate_if inj _v _ref store =
  if inj.mode <> m_val then Noval
  else if not (islist inj.parent) || inj.keyi <> 0 then begin
    push_err inj ("The $IF validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) inj.path ^ " must be the first element of an array.");
    Noval
  end else begin
    let parent = inj.parent in
    let cval = slotval inj in
    let nargs = size parent - 1 in
    inj.keyi <- size inj.keys;
    if nargs < 2 || 3 < nargs then begin
      ignore (inj_setval ~ancestor:2 inj cval);
      push_err inj ("The $IF validator at field " ^ pathify ~startin:(Num 1.0) ~endin:(Num 1.0) inj.path
                    ^ " must have a condition, a spec, and at most one other spec.");
      skip
    end else begin
      let admitted = admitsquery cval (lookup_ parent (Num 1.0)) inj store in
      (* Without an else, a value the condition refuses stands as it is. *)
      if not admitted && nargs = 2 then (ignore (inj_setval ~ancestor:2 inj cval); skip)
      else begin
        let branch = clone (lookup_ parent (Num (if admitted then 2.0 else 3.0))) in
        (match inj.prior with
         | Some prior ->
           (* The branch takes this list's place and is validated there. Neither this
              pass nor this element leaves a value for modify to check. *)
           prior.modify <- None;
           (match prior.prior with
            | None ->
              (* A root has no enclosing loop to inject the branch, so validate it here. *)
              let vstore = merge ~maxdepth:(Num 1.0) (lst [empty_map (); store]) in
              ignore (setprop vstore (Str s_dtop) cval);
              let idef = { (default_injdef ()) with d_extra = vstore; d_errs = inj.errs; d_meta = inj.meta } in
              let out = validate ~inj:(IDef idef) cval branch in
              ignore (inj_setval ~ancestor:2 inj out)
            | Some _ ->
              ignore (inj_setval ~ancestor:2 inj branch);
              prior.keyi <- prior.keyi - 1)
         | None -> ());
        skip
      end
    end
  end

(* The bounds of a $NOF count, and the words for it, which are absent when
   the count is invalid. Without a max, the bound is the number of specs. *)
and nofcount count numtvals =
  let isnat n = (t_integer land typify n) > 0 && (match n with Num x -> 0.0 <= x | _ -> false) in
  let num n = (match n with Num x -> x | _ -> 0.0) in
  if isnat count then
    let c = num count in
    (c, c, Some (if c = 0.0 then "none" else "exactly " ^ num_to_string c))
  else begin
    let mn = lookup_ count (Str "min") in
    let mx = lookup_ count (Str "max") in
    let valid =
      ismap count && size count > 0
      && size count = (if is_noval mn then 0 else 1) + (if is_noval mx then 0 else 1)
      && (is_noval mn || isnat mn)
      && (is_noval mx || isnat mx)
      && (is_noval mn || is_noval mx || num mn <= num mx) in
    if not valid then (0.0, 0.0, None)
    else begin
      let lo = if is_noval mn then 0.0 else num mn in
      let hi = if is_noval mx then numtvals else num mx in
      let desc =
        if is_noval mx then "at least " ^ num_to_string lo
        else if hi = 0.0 then "none"
        else if is_noval mn then "at most " ^ num_to_string hi
        else if lo = hi then "exactly " ^ num_to_string lo
        else num_to_string lo ^ " to " ^ num_to_string hi in
      (lo, hi, Some desc)
    end
  end

(* The keys of a data map that are its own. The $KEY that select tags a
   record with is not one of the record's, though a query can still name it. *)
and ownkeys inj v =
  let keys = keysof v in
  if tagged inj.meta v then List.filter (fun k -> k <> s_dkey) keys else keys

(* A value is the record select tagged when it equals the one meta holds.
   No part of a record equals the whole, so a map inside it never is. *)
and tagged meta v =
  let record = getprop meta (Str s_bkey) in
  not (is_noval record) && haskey v (Str s_dkey) && deepequal v record

(* The types a spec takes when it is one type name that a trial can check by
   itself, else 0, which is also the answer for a name the caller gave a
   checker. *)
and nametype spec store =
  let named name own types =
    match lookup_ store (Str name) with
    | Func held when held == own -> types
    | _ -> 0 in
  match spec with
  | Str "`$STRING`" -> named "$STRING" validate_string t_string
  | Str "`$NUMBER`" -> named "$NUMBER" validate_type t_number
  | Str "`$INTEGER`" -> named "$INTEGER" validate_type t_integer
  | Str "`$DECIMAL`" -> named "$DECIMAL" validate_type t_decimal
  | Str "`$BOOLEAN`" -> named "$BOOLEAN" validate_type t_boolean
  | Str "`$NIL`" -> named "$NIL" validate_type (t_noval lor t_null)
  | Str "`$MAP`" -> named "$MAP" validate_type t_map
  | Str "`$LIST`" -> named "$LIST" validate_type t_list
  | Str "`$FUNCTION`" -> named "$FUNCTION" validate_type t_function
  | Str "`$INSTANCE`" -> named "$INSTANCE" validate_type t_instance
  | _ -> 0

(* A spec admits a value when validating the value against it finds no error
   and gives back the value as it is. A type name needs no validation, but for
   a node, a function and NaN. *)
and admits ?meta v spec inj store =
  let namet = nametype spec store in
  match v with
  | _ when namet > 0 && namet land typify v = 0 -> false
  | Str s when namet > 0 -> s <> s_mt
  | (Noval | Null | Bool _) when namet > 0 -> true
  | Num n when namet > 0 && not (Float.is_nan n) -> true
  | _ ->
    let terrs = empty_list () in
    let vstore = merge ~maxdepth:(Num 1.0) (lst [empty_map (); store]) in
    ignore (setprop vstore (Str s_dtop) v);
    let vmeta = Option.value ~default:inj.meta meta in
    let idef = { (default_injdef ()) with d_extra = vstore; d_errs = terrs; d_meta = vmeta } in
    let out = validate ~inj:(IDef idef) v spec in
    size terrs = 0 && keeps ~tagged:(tagged vmeta v) v out

(* A condition admits a value as a select query would: its maps are open and
   its literals are what the value has to equal. *)
and admitsquery v cond inj store =
  let query = clone cond in
  openquery query;
  let meta = merge ~maxdepth:(Num 1.0) (lst [empty_map (); inj.meta]) in
  ignore (setprop meta (Str s_bexact) (Bool true));
  admits ~meta v query inj store

(* Every member v has is in out, unchanged. A member only out has is a
   default the spec supplied, and is ignored. So is the tag of a tagged
   record, which a closed spec passes over and does not give back. *)
and keeps ?(tagged = false) v out =
  if is_noval v then true
  else if (t_list lor t_map) land typify v = 0 || islist v <> islist out || not (isnode out) then
    deepequal v out
  else
    List.for_all (fun k -> (tagged && k = s_dkey) || keeps (lookup_ v (Str k)) (lookup_ out (Str k)))
      (keysof v)

(* JSON equality: numbers by value, lists in order, maps by key in any order. *)
and deepequal a b =
  match a, b with
  | Noval, Noval | Null, Null -> true
  | Bool x, Bool y -> x = y
  | Num x, Num y -> x = y
  | Str x, Str y -> x = y
  | Func f, Func g -> f == g
  | Sentinel x, Sentinel y -> x = y
  | List x, List y -> x == y || (List.length !x = List.length !y && List.for_all2 deepequal !x !y)
  | Map x, Map y ->
    x == y ||
    (let ks = keysof a in
     ks = keysof b && List.for_all (fun k -> deepequal (lookup_ a (Str k)) (lookup_ b (Str k))) ks)
  | _ -> false

(* The data value at a list directive's slot. The directive's own dparent was
   read with getprop, which reports a stored null as absent. *)
and slotval inj =
  match inj.prior with
  | None -> inj.dparent
  | Some prior -> lookup_ prior.dparent prior.key

(* Report each checker the spec names that validate lacks, and each misplaced
   $REST; $EXACT's arguments are literals. Last: spec is a list's last item. *)
and checknames ?(last = false) spec store path errs =
  let push msg = ignore (setprop errs (Num (float_of_int (size errs))) (Str msg)) in
  match refname spec with
  | Some name ->
    if unknownname name store then
      push ("Unknown validator " ^ name ^ " at field " ^ pathify (lst path) ^ ".")
    else if name = "$REST" then
      push (restmsg (lst path) " must be the last element of an array.")
  | None ->
    let head = if islist spec then refname (lookup_ spec (Num 0.0)) else None in
    if head = Some "$EXACT" then ()
    else if head = Some "$REST" then begin
      if not last then push (restmsg (lst path) " must be the last element of an array.")
      else if size spec <> 2 then push (restmsg (lst path) " must have exactly one spec.");
      checknames (lookup_ spec (Num 1.0)) store (path @ [Num 1.0]) errs
    end else begin
      let restkey = "`$REST`" in
      if ismap spec && not (is_noval (lookup_ spec (Str "`$CHILD`"))) then begin
        if not (is_noval (lookup_ spec (Str restkey))) then
          push (restmsg (lst path) " cannot be used with $CHILD.");
        if not (is_noval (lookup_ spec (Str "`$MATCH`"))) then
          push ("The $MATCH validator at field " ^ pathify (lst path) ^ " cannot be used with $CHILD.")
      end;
      let lastkey = if islist spec then Some (strkey ~key:(Num (float_of_int (size spec - 1))) ()) else None in
      List.iter (fun k ->
          if ismap spec && k <> restkey then checknames (Str k) store path errs;
          checknames ~last:(lastkey = Some k) (lookup_ spec (Str k)) store (path @ [Str k]) errs)
        (keysof spec)
    end

(* The name a whole-string reference gives, when it is a checker name in any case. *)
and refname v =
  match v with
  | Str s ->
    (match injection_full s with
     | Some name when is_checker_name (String.uppercase_ascii name) -> Some name
     | _ -> None)
  | _ -> None

(* Unknown: undefined and upper case, or a defined name in another case. Null disables a name. *)
and unknownname name store =
  let known n = List.mem n validate_names || not (is_nullish (lookup_ store (Str n))) in
  let upper = String.uppercase_ascii name in
  not (known name) && (upper = name || known upper)

and validation pval key parent inj =
  if not (is_skip pval) then begin
    let exact = getprop ~alt:(Bool false) inj.meta (Str s_bexact) in
    let cval = getprop inj.dparent key in
    let exact_b = (match exact with Bool true -> true | _ -> false) in
    if not ((not exact_b) && is_noval cval) then begin
      let ptype = typify pval in
      (* Skip only a whole command: any other text that holds a $ is compared. *)
      if not ((t_string land ptype) > 0 && is_command (js_string pval)) then begin
        let ctype = typify cval in
        if ptype <> ctype && not (is_noval pval) then
          push_err inj (invalid_type_msg inj.path (typename ptype) ctype cval "V0010")
        else if ismap cval then begin
          if not (ismap pval) then push_err inj (invalid_type_msg inj.path (typename ptype) ctype cval "V0020")
          else begin
            let ckeys = ownkeys inj cval in
            let pkeys = keysof pval in
            (* Only a spec written as {} is open, even if named keys resolved away. *)
            if (List.length pkeys > 0 || inj.named) && not (getprop pval (Str s_bopen) = Bool true) then begin
              let badkeys = List.filter (fun ck -> is_noval (lookup_ pval (Str ck))) ckeys in
              if List.length badkeys > 0 then
                push_err inj ("Unexpected keys at field " ^ pathify ~startin:(Num 1.0) inj.path ^ s_viz ^ String.concat ", " badkeys)
            end else begin
              ignore (merge (lst [pval; cval]));
              if isnode pval then ignore (delprop pval (Str s_bopen))
            end
          end
        end else if islist cval then begin
          if not (islist pval) then push_err inj (invalid_type_msg inj.path (typename ptype) ctype cval "V0030")
          else if size pval > 0 then begin
            (* Closed list, so reject items past the end of the shape. *)
            let psz = size pval in
            let badkeys = List.init (max 0 (size cval - psz))
                (fun i -> strkey ~key:(Num (float_of_int (psz + i))) ()) in
            if List.length badkeys > 0 then
              push_err inj ("Unexpected keys at field " ^ pathify ~startin:(Num 1.0) inj.path ^ s_viz ^ String.concat ", " badkeys)
          end else
            (* Empty spec list [] means list can be open (any items). *)
            ignore (merge (lst [pval; cval]))
        end else if exact_b then
          (if not (deepequal cval pval) then
             let pathmsg = if size inj.path > 1 then "at field " ^ pathify ~startin:(Num 1.0) inj.path ^ ": " else "" in
             push_err inj ("Value " ^ pathmsg ^ js_string cval ^ " should equal " ^ js_string pval ^ "."))
        else ignore (setprop parent key cval)
      end
    end
  end

and validate_handler inj v refstr store =
  (* Only a value's reference in backticks leads to metadata: a plain text is its own ref. *)
  let plain = (match inj.ival with Str s -> s = refstr | _ -> false) in
  let found = if inj.mode = m_val && not plain then meta_path_match refstr else None in
  match found with
  | Some (_, g2, _) ->
    (if g2 = "=" then ignore (inj_setval inj (lst [Str s_bexact; v])) else ignore (inj_setval inj v));
    inj.keyi <- -1; skip
  | None -> inject_handler inj v refstr store

and validate ?(inj = INone) data spec =
  let extra = (match inj with IDef d -> d.d_extra | _ -> Noval) in
  let collect = (match inj with IDef d -> not (is_noval d.d_errs) | _ -> false) in
  let errs = (match inj with IDef d when collect -> d.d_errs | _ -> empty_list ()) in
  let base = empty_map () in
  let put k v = ignore (setprop base (Str k) v) in
  List.iter (fun k -> put k Null) ["$DELETE"; "$COPY"; "$KEY"; "$META"; "$MERGE"; "$EACH"; "$PACK"];
  put "$STRING" (Func validate_string);
  List.iter (fun k -> put k (Func validate_type))
    ["$NUMBER"; "$INTEGER"; "$DECIMAL"; "$BOOLEAN"; "$NULL"; "$NIL"; "$MAP"; "$LIST"; "$FUNCTION"; "$INSTANCE"];
  put "$ANY" (Func validate_any);
  put "$CHILD" (Func validate_child);
  put "$EXACT" (Func validate_exact);
  put "$NOF" (Func validate_nof);
  put "$ALL" (Func validate_all);
  put "$LEN" (Func validate_len);
  put "$RANGE" (Func validate_range);
  put "$LIKE" (Func validate_like);
  put "$REST" (Func validate_rest);
  put "$KEYS" (Func validate_keys);
  put "$MATCH" (Func validate_match);
  put "$CONTAINS" (Func validate_contains);
  put "$UNIQUE" (Func validate_unique);
  put "$IF" (Func validate_if);
  put "$DEFS" (Func validate_defs);
  let store = merge ~maxdepth:(Num 1.0) (lst [base; (if is_noval extra then empty_map () else extra); Map { entries = [(s_derrs, errs)] }]) in
  let meta = (match inj with IDef d when not (is_noval d.d_meta) -> d.d_meta | _ -> empty_map ()) in
  ignore (setprop meta (Str s_bexact) (getprop ~alt:(Bool false) meta (Str s_bexact)));
  let idef = { (default_injdef ()) with d_meta = meta; d_extra = store; d_modify = Some validation; d_handler = Some validate_handler; d_errs = errs } in
  (* A spec that names an unknown checker validates nothing. *)
  let numerrs = size errs in
  checknames spec store [] errs;
  let out = if numerrs < size errs then clone data else transform ~inj:(IDef idef) data spec in
  if size errs > 0 && not collect then raise (Struct_error (join ~sep:(Str " | ") errs));
  out

(* ----- select ----- *)

and select_and inj _v _ref store =
  (if inj.mode = m_keypre then begin
      let terms = getprop inj.parent inj.key in
      let ppath = slice ~start:(Num (-1.0)) inj.path in
      let point = getpath ~inj:INone store ppath in
      let vstore = merge ~maxdepth:(Num 1.0) (lst [empty_map (); store]) in
      ignore (setprop vstore (Str s_dtop) point);
      List.iter (fun (_, term) ->
          let terrs = empty_list () in
          let idef = { (default_injdef ()) with d_extra = vstore; d_errs = terrs; d_meta = inj.meta } in
          ignore (validate ~inj:(IDef idef) point term);
          if size terrs <> 0 then push_err inj ("AND:" ^ pathify ppath ^ "\xe2\xa8\xaf" ^ stringify point ^ " fail:" ^ stringify terms)) (items_pairs terms);
      let gkey = getelem inj.path (Num (-2.0)) in
      let gp = getelem inj.nodes (Num (-2.0)) in
      ignore (setprop gp gkey point)
    end); Noval

and select_or inj _v _ref store =
  (if inj.mode = m_keypre then begin
      let terms = getprop inj.parent inj.key in
      let ppath = slice ~start:(Num (-1.0)) inj.path in
      let point = getpath ~inj:INone store ppath in
      let vstore = merge ~maxdepth:(Num 1.0) (lst [empty_map (); store]) in
      ignore (setprop vstore (Str s_dtop) point);
      let done_ = ref false in
      List.iter (fun (_, term) ->
          if not !done_ then begin
            let terrs = empty_list () in
            let idef = { (default_injdef ()) with d_extra = vstore; d_errs = terrs; d_meta = inj.meta } in
            ignore (validate ~inj:(IDef idef) point term);
            if size terrs = 0 then begin
              let gkey = getelem inj.path (Num (-2.0)) in
              let gp = getelem inj.nodes (Num (-2.0)) in
              ignore (setprop gp gkey point); done_ := true
            end
          end) (items_pairs terms);
      if not !done_ then push_err inj ("OR:" ^ pathify ppath ^ "\xe2\xa8\xaf" ^ stringify point ^ " fail:" ^ stringify terms)
    end); Noval

and select_not inj _v _ref store =
  (if inj.mode = m_keypre then begin
      let term = getprop inj.parent inj.key in
      let ppath = slice ~start:(Num (-1.0)) inj.path in
      let point = getpath ~inj:INone store ppath in
      let vstore = merge ~maxdepth:(Num 1.0) (lst [empty_map (); store]) in
      ignore (setprop vstore (Str s_dtop) point);
      let terrs = empty_list () in
      let idef = { (default_injdef ()) with d_extra = vstore; d_errs = terrs; d_meta = inj.meta } in
      ignore (validate ~inj:(IDef idef) point term);
      if size terrs = 0 then push_err inj ("NOT:" ^ pathify ppath ^ "\xe2\xa8\xaf" ^ stringify point ^ " fail:" ^ stringify term);
      let gkey = getelem inj.path (Num (-2.0)) in
      let gp = getelem inj.nodes (Num (-2.0)) in
      ignore (setprop gp gkey point)
    end); Noval

(* A text whose bytes are in the order of its UTF-16 code units, as JavaScript
   compares text: U+E000 to U+FFFF, which 0xEE or 0xEF leads in UTF-8, come
   after every other character. *)
and utf16_ranked text =
  String.map (function '\xee' -> '\xfe' | '\xef' -> '\xff' | c -> c) text

(* Text beside text compares as text, anything else as numbers. A null bound is 0. *)
and js_cmp a b op =
  let x, y = match a, b with
    | Str s, Str t -> float_of_int (String.compare (utf16_ranked s) (utf16_ranked t)), 0.0
    | _, (Noval | Null) -> js_number a, 0.0
    | _ -> js_number a, js_number b in
  match op with `Gt -> x > y | `Lt -> x < y | `Gte -> x >= y | `Lte -> x <= y

and select_cmp inj v refstr store =
  (* The list form of $LIKE is validate's checker; the key form is this operator. *)
  if inj.mode = m_val && refstr = "$LIKE" then validate_like inj v refstr store
  else begin
    (if inj.mode = m_keypre then begin
        let term = getprop inj.parent inj.key in
        let gkey = getelem inj.path (Num (-2.0)) in
        let ppath = slice ~start:(Num (-1.0)) inj.path in
        let point = getpath ~inj:INone store ppath in
        let pass =
          if refstr = "$GT" then js_cmp point term `Gt
          else if refstr = "$LT" then js_cmp point term `Lt
          else if refstr = "$GTE" then js_cmp point term `Gte
          else if refstr = "$LTE" then js_cmp point term `Lte
          else if refstr = "$LIKE" then (match term with Str t -> Vregex.test_str t (stringify point) | _ -> false)
          else false in
        if pass then (let gp = getelem inj.nodes (Num (-2.0)) in ignore (setprop gp gkey point))
        else push_err inj ("CMP: " ^ pathify ppath ^ "\xe2\xa8\xaf" ^ stringify point ^ " fail:" ^ refstr ^ " " ^ stringify term)
      end); Noval
  end

and select children query =
  if not (isnode children) then empty_list ()
  else begin
    let children =
      if ismap children then
        lst (List.map (fun (k, n) -> ignore (setprop n (Str s_dkey) (Str k)); n) (items_pairs children))
      else
        lst (List.mapi (fun i n -> if ismap n then (ignore (setprop n (Str s_dkey) (vint i)); n) else n)
               (match children with List r -> !r | _ -> [])) in
    let results = empty_list () in
    let extra = empty_map () in
    List.iter (fun (k, f) -> ignore (setprop extra (Str k) (Func f)))
      [("$AND", select_and); ("$OR", select_or); ("$NOT", select_not);
       ("$GT", select_cmp); ("$LT", select_cmp); ("$GTE", select_cmp); ("$LTE", select_cmp); ("$LIKE", select_cmp)];
    let q = clone query in
    openquery q;
    let meta = empty_map () in
    ignore (setprop meta (Str s_bexact) (Bool true));
    List.iter (fun child ->
        let errs = empty_list () in
        (* The record whose $KEY is the tag, and no key of its own. *)
        ignore (setprop meta (Str s_bkey) child);
        let idef = { (default_injdef ()) with d_errs = errs; d_meta = meta; d_extra = extra } in
        ignore (validate ~inj:(IDef idef) child (clone q));
        if size errs = 0 then ignore (setprop results (Num (float_of_int (size results))) child))
      (match children with List r -> !r | _ -> []);
    results
  end

(* Open every map in a select query, so a child may hold keys the query does
   not name, but leave a directive's literals as written: what $EXACT
   compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
   maps $MATCH and $DEFS hold are not specs, though their members are. *)
and openquery q =
  match q with
  | Map _ ->
    ignore (setprop q (Str s_bopen) (getprop ~alt:(Bool true) q (Str s_bopen)));
    List.iter (fun (k, v) ->
        if (k = "`$MATCH`" || k = "`$DEFS`") && ismap v then
          List.iter (fun (_, hv) -> openquery hv) (items_pairs v)
        else openquery v) (items_pairs q)
  | List r ->
    let head = lookup_ q (Num 0.0) in
    let exact = (head = Str s_bexact) in
    let bounded = List.mem head [Str "`$NOF`"; Str "`$LEN`"; Str "`$RANGE`"; Str "`$CONTAINS`"] in
    List.iteri (fun i v -> if i = 0 || not (exact || (bounded && i = 1)) then openquery v) !r
  | _ -> ()

(* ----- builders ----- *)

and jm kv =
  let m = empty_map () in
  let arr = Array.of_list kv in
  let n = Array.length arr in
  let i = ref 0 in
  while !i < n do
    let k0 = arr.(!i) in
    let k = (match k0 with Null -> "null" | Str s -> s | _ -> stringify k0) in
    omap_set (match m with Map mm -> mm | _ -> assert false) k (if !i + 1 < n then arr.(!i + 1) else Null);
    i := !i + 2
  done; m

and jt v = lst v

(* ----- condense ----- *)

and condense_guard v =
  if iscondensed v then raise (Struct_error s_condimmutable)

(* The version must match, not merely be numeric: a future profile would
   otherwise be decoded under this one's schema. *)
and iscondensed v =
  match v with
  | Map m ->
    (match omap_get m s_condense, omap_get m s_condsym, omap_get m s_condnode,
           omap_get m s_condroot with
     | Some (Num n), Some (List _), Some (List _), Some (Num _) -> n = condense_version
     | _ -> false)
  | _ -> false

(* Pure: the same input gives byte-identical output, on every port. *)
and condense v =
  let symset = Hashtbl.create 64 in
  let rec collect n =
    match n with
    | Map m -> List.iter (fun (k, x) -> Hashtbl.replace symset k (); collect x) m.entries
    | List r -> List.iter collect !r
    | Str s -> Hashtbl.replace symset s ()
    | _ -> ()
  in
  collect v;
  let sym = List.sort compare (Hashtbl.fold (fun s () acc -> s :: acc) symset []) in
  let symid = Hashtbl.create 64 in
  List.iteri (fun i s -> Hashtbl.replace symid s i) sym;
  let symref s = vint (Hashtbl.find symid s) in
  (* Built post-order and interned on the encoding, so identical subtrees are
     already one node by the time a parent references them. *)
  let node = ref [] and count = ref 0 and seen = Hashtbl.create 64 in
  let intern enc =
    (* -0 is 0: one JS number, so one node. *)
    let part = function Num n when n = 0.0 -> "0" | x -> js_string x in
    let key = String.concat "," (List.map part enc) in
    match Hashtbl.find_opt seen key with
    | Some i -> i
    | None ->
      let i = !count in
      node := lst enc :: !node;
      incr count;
      Hashtbl.replace seen key i;
      i
  in
  let rec build n =
    match n with
    | Map m ->
      let enc = ref [Num condense_map] in
      List.iter (fun k ->
          let child = build (match omap_get m k with Some x -> x | None -> Noval) in
          enc := vint child :: symref k :: !enc) (keysof n);
      intern (List.rev !enc)
    | List r ->
      let enc = ref [Num condense_list] in
      List.iter (fun x -> let child = build x in enc := vint child :: !enc) !r;
      intern (List.rev !enc)
    | Str s -> intern [Num condense_str; symref s]
    | Num x -> intern [Num condense_num; Num x]
    | Bool true -> intern [Num condense_true]
    | Bool false -> intern [Num condense_false]
    | _ -> intern [Num condense_null]
  in
  let root = build v in
  Map { entries = [ (s_condense, Num condense_version);
                    (s_condsym, lst (List.map vstr sym));
                    (s_condnode, lst (List.rev !node));
                    (s_condroot, vint root) ] }

and condense_field cond name =
  match cond with
  | Map m -> (match omap_get m name with Some x -> x | None -> Noval)
  | _ -> Noval

and condense_items cond name =
  match condense_field cond name with List r -> Array.of_list !r | _ -> [||]

and condense_item a i = if i >= 0 && i < Array.length a then a.(i) else Noval

(* A node or symbol index read out of the structure; -1 when it is not one. *)
and condense_index v =
  match v with
  | Num n when n >= 0.0 && n < 1e15 && is_integer_f n -> int_of_float n
  | _ -> -1

and condense_root cond = condense_index (condense_field cond s_condroot)

and condense_enc cond idx =
  match condense_field cond s_condnode with
  | List r when idx >= 0 -> (match List.nth_opt !r idx with Some e -> e | None -> Noval)
  | _ -> Noval

and condense_encoding enc = match enc with List r -> Array.of_list !r | _ -> [||]

and condense_kind enc =
  match enc with List r -> (match !r with Num k :: _ -> Some k | _ -> None) | _ -> None

(* -1 when the string occurs nowhere in the structure: itself a fast miss. *)
and condense_symid cond key =
  let sym = condense_items cond s_condsym in
  let rec bisect lo hi =
    if lo > hi then -1
    else
      let mid = (lo + hi) / 2 in
      match sym.(mid) with
      | Str s when s = key -> mid
      | Str s when compare s key < 0 -> bisect (mid + 1) hi
      | _ -> bisect lo (mid - 1)
  in
  bisect 0 (Array.length sym - 1)

(* The node index of key inside node idx, or -1. Touches only this node. *)
and condense_child cond idx key =
  let enc = condense_enc cond idx in
  let e = condense_encoding enc in
  let at j = condense_item e j in
  let kind = condense_kind enc in
  if (match key with Str _ | Num _ -> false | _ -> true) then -1
  else if kind = Some condense_map then begin
    let symid = condense_symid cond (js_string key) in
    let target = float_of_int symid in
    (* Pairs live at [1,2], [3,4], ... with keys ascending: bisect them. *)
    let rec bisect lo hi =
      if lo > hi then -1
      else
        let mid = (lo + hi) / 2 in
        match at (1 + mid * 2) with
        | Num k when k = target -> condense_index (at (2 + mid * 2))
        | Num k when k < target -> bisect (mid + 1) hi
        | _ -> bisect lo (mid - 1)
    in
    if symid < 0 then -1 else bisect 0 ((Array.length e - 1) / 2 - 1)
  end
  else if kind = Some condense_list then begin
    (* A list_key from 0 only, as a JS list lookup: 01, 1e0, " 1", +1 and -1
       miss, so condensing never changes which value a path selects. *)
    match list_key key with
    | Some k when 0.0 <= k && k < float_of_int (Array.length e - 1) ->
      condense_index (at (1 + int_of_float k))
    | _ -> -1
  end
  else -1

(* Walk a path from a starting node, returning the node index or -1. *)
and condense_resolve cond idx path =
  let parts =
    match path with
    | List r -> !r
    | Str "" | Noval | Null -> []
    | Str s -> List.map vstr (String.split_on_char '.' s)
    | p -> [Str (js_string p)]
  in
  List.fold_left (fun at part ->
      if at < 0 then -1
      else match part with Str "" -> at | _ -> condense_child cond at part) idx parts

and condense_materialise cond idx =
  let sym = condense_items cond s_condsym in
  let node = condense_items cond s_condnode in
  let rec rebuild i =
    let enc = condense_item node i in
    let e = condense_encoding enc in
    let at j = condense_item e j in
    let kind = condense_kind enc in
    if is_nullish enc then Noval
    else if kind = Some condense_map then begin
      let m = { entries = [] } in
      let rec pairs j =
        if j < Array.length e then begin
          omap_set m (js_string (condense_item sym (condense_index (at j))))
            (rebuild (condense_index (at (j + 1))));
          pairs (j + 2)
        end
      in
      pairs 1;
      Map m
    end
    else if kind = Some condense_list then
      lst (List.init (Array.length e - 1) (fun j -> rebuild (condense_index (at (j + 1)))))
    else if kind = Some condense_str then condense_item sym (condense_index (at 1))
    else if kind = Some condense_num then at 1
    else if kind = Some condense_true then Bool true
    else if kind = Some condense_false then Bool false
    else Null
  in
  if idx < 0 then Noval else rebuild idx

(* Correct for any caller, but it gives up every benefit of condensing. *)
and expand cond =
  if iscondensed cond then condense_materialise cond (condense_root cond) else cond

(* The keys of node idx, decoding none of its values. *)
and condense_keys cond idx =
  let enc = condense_enc cond idx in
  let e = condense_encoding enc in
  let kind = condense_kind enc in
  if kind = Some condense_map then begin
    let sym = condense_items cond s_condsym in
    let rec pairs j =
      if j >= Array.length e then []
      else js_string (condense_item sym (condense_index e.(j))) :: pairs (j + 2)
    in
    pairs 1
  end
  else if kind = Some condense_list then List.init (Array.length e - 1) string_of_int
  else []

and condense_size cond idx =
  let enc = condense_enc cond idx in
  let n = Array.length (condense_encoding enc) in
  let kind = condense_kind enc in
  if kind = Some condense_map then (n - 1) / 2
  else if kind = Some condense_list then n - 1
  else 0

(* A cursor: reads resolve by node index and touch only the nodes on the
   path. ref alone hands out shared materialisations, memoised per node and
   threaded through at, so every cursor into one structure shares them. *)
and condenseview ?idx ?memo cond =
  let start =
    match idx with Some i -> i | None -> if iscondensed cond then condense_root cond else -1 in
  let refmemo = match memo with Some m -> m | None -> Hashtbl.create 8 in
  object
    method get path = condense_materialise cond (condense_resolve cond start path)
    method keys path =
      let at = condense_resolve cond start path in
      if at < 0 then [] else condense_keys cond at
    method has path = 0 <= condense_resolve cond start path
    method at path = condenseview ~idx:(condense_resolve cond start path) ~memo:refmemo cond
    method value = condense_materialise cond start
    method size = condense_size cond start
    method exists = 0 <= start
    method ref =
      match Hashtbl.find_opt refmemo start with
      | Some v -> v
      | None ->
        let v = condense_materialise cond start in
        Hashtbl.replace refmemo start v;
        v
  end

(* ---------------------------------------------------------------------------
 * Finish: set the dummy inj for getelem's function-alt path
 * ------------------------------------------------------------------------- *)

let () =
  let parent = Map { entries = [(s_dtop, Noval)] } in
  dummy_inj_ref := Some (new_inj Noval parent)

let tn = typename
