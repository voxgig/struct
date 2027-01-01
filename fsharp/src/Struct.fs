// Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
//
// Voxgig Struct: utilities for JSON-shaped data, ported from the canonical
// typescript/src/StructUtility.ts.
//
// Inside, NONE is the canonical's `undefined` and null is JSON null. The
// public surface, StructUtils, gives null for both.

namespace Voxgig.Struct

open System
open System.Collections.Concurrent
open System.Collections.Generic
open System.Globalization
open System.Numerics
open System.Reflection
open System.Runtime.CompilerServices
open System.Text
open System.Text.RegularExpressions
open Microsoft.FSharp.Reflection

/// No value at all, as distinct from a JSON null.
[<Sealed>]
type NoValue internal () =
    override _.ToString() = "undefined"

/// What a spec got wrong, or a change to a condensed structure.
exception StructError of reason: string with
    override this.Message = this.reason

/// A visit of `walk`: key (null at the top), value, parent, path. Visits at one
/// depth share the path's array, so copy it to keep it.
type WalkApply = string -> obj -> obj -> string[] -> obj

/// Values, text, readers and writers: whatever needs no injection.
module internal Basis =

    // Injection modes, as bits.
    [<Literal>]
    let M_KEYPRE = 1

    [<Literal>]
    let M_KEYPOST = 2

    [<Literal>]
    let M_VAL = 4

    [<Literal>]
    let S_BKEY = "`$KEY`"

    [<Literal>]
    let S_BANNO = "`$ANNO`"

    [<Literal>]
    let S_BEXACT = "`$EXACT`"

    [<Literal>]
    let S_BOPEN = "`$OPEN`"

    [<Literal>]
    let S_DKEY = "$KEY"

    [<Literal>]
    let S_DTOP = "$TOP"

    [<Literal>]
    let S_DERRS = "$ERRS"

    [<Literal>]
    let S_DSPEC = "$SPEC"

    // Types, as bits. TYPENAME names them from the top bit down.
    [<Literal>]
    let T_any = 0x7FFFFFFF

    [<Literal>]
    let T_noval = 0x40000000

    [<Literal>]
    let T_boolean = 0x20000000

    [<Literal>]
    let T_decimal = 0x10000000

    [<Literal>]
    let T_integer = 0x08000000

    [<Literal>]
    let T_number = 0x04000000

    [<Literal>]
    let T_string = 0x02000000

    [<Literal>]
    let T_function = 0x01000000

    [<Literal>]
    let T_symbol = 0x00800000

    [<Literal>]
    let T_null = 0x00400000

    [<Literal>]
    let T_list = 0x00004000

    [<Literal>]
    let T_map = 0x00002000

    [<Literal>]
    let T_instance = 0x00001000

    [<Literal>]
    let T_scalar = 0x00000080

    [<Literal>]
    let T_node = 0x00000040

    let TYPENAME =
        [| "any"; "nil"; "boolean"; "decimal"; "integer"; "number"; "string"; "function"; "symbol"; "null"
           ""; ""; ""; ""; ""; ""; ""
           "list"; "map"; "instance"
           ""; ""; ""; ""
           "scalar"; "node" |]

    let MODENAME = dict [ M_VAL, "val"; M_KEYPRE, "key:pre"; M_KEYPOST, "key:post" ]

    [<Literal>]
    let MAXDEPTH = 32

    [<Literal>]
    let S_IMMUTABLE = "struct: condensed structures are immutable - expand() first, then modify the copy"

    let NONE: obj = NoValue()
    let SKIP: obj = Dictionary<string, obj>(dict [ "`$SKIP`", box true ])
    let DELETE: obj = Dictionary<string, obj>(dict [ "`$DELETE`", box true ])

    let fail (reason: string) : 'T = raise (StructError reason)

    let regex (pattern: string) = Regex(pattern, RegexOptions.CultureInvariant)

    // `\z` is the canonical's `$`, which in .NET also matches before a last newline.
    let R_INTEGER_KEY = regex @"^(0|-?[1-9][0-9]*)\z"
    let R_ESCAPE_REGEXP = regex @"[.*+?^${}()|[\]\\]"
    let R_META_PATH = regex @"^([^$]+)\$([=~])([^\n\r\u2028\u2029]+)\z"
    let R_TRANSFORM_NAME = regex @"`\$([A-Z]+)`"
    let R_INJECTION_PARTIAL = regex @"`([^`]+)`"
    let R_NUMBER = regex @"^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?\z"
    let R_RADIX = regex @"^0([xX][0-9a-fA-F]+|[oO][0-7]+|[bB][01]+)\z"

    let amap (pairs: (string * obj) list) : obj = Dictionary<string, obj>(dict pairs)

    let alist (values: obj list) : obj = List<obj>(values)

    let isnone (value: obj) : bool = value :? NoValue

    /// Null or NONE.
    let isnil (value: obj) : bool = isNull value || isnone value

    let ornone (value: obj) : obj = if isNull value then NONE else value

    let ornull (value: obj) : obj = if isnone value then null else value

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    [<return: Struct>]
    let (|JMap|_|) (value: obj) =
        match value with
        | :? Dictionary<string, obj> as map -> ValueSome map
        | _ -> ValueNone

    [<return: Struct>]
    let (|JList|_|) (value: obj) =
        match value with
        | :? List<obj> as list -> ValueSome list
        | _ -> ValueNone

    /// A number of a whole type, which may hold more digits than a double does.
    [<return: Struct>]
    let (|JWhole|_|) (value: obj) =
        match value with
        | :? int64 as n -> ValueSome(decimal n)
        | :? int as n -> ValueSome(decimal n)
        | :? uint64 as n -> ValueSome(decimal n)
        | :? uint32 as n -> ValueSome(decimal n)
        | :? int16 as n -> ValueSome(decimal n)
        | :? uint16 as n -> ValueSome(decimal n)
        | :? sbyte as n -> ValueSome(decimal n)
        | :? byte as n -> ValueSome(decimal n)
        | _ -> ValueNone

    [<return: Struct>]
    let (|JNum|_|) (value: obj) =
        match value with
        | :? double as n -> ValueSome n
        | :? int64 as n -> ValueSome(double n)
        | :? int as n -> ValueSome(double n)
        // By its own digits: 0.1f is 0.1, not 0.10000000149011612, and a cast
        // of the other two can miss the nearest double.
        | :? single
        | :? decimal
        | :? uint64 ->
            let digits = (value :?> IFormattable).ToString(null, CultureInfo.InvariantCulture)
            ValueSome(Double.Parse(digits, CultureInfo.InvariantCulture))
        | JWhole n -> ValueSome(double n)
        | _ -> ValueNone

    let ismap (value: obj) : bool = value :? Dictionary<string, obj>

    let islist (value: obj) : bool = value :? List<obj>

    let isnode (value: obj) : bool = ismap value || islist value

    let isnum (value: obj) : bool = (|JNum|_|) value |> ValueOption.isSome

    let iskey (key: obj) : bool =
        match key with
        | :? string as name -> "" <> name
        | _ -> isnum key

    let isempty (value: obj) : bool =
        match value with
        | null
        | :? NoValue -> true
        | :? string as text -> "" = text
        | JList list -> 0 = list.Count
        | JMap map -> 0 = map.Count
        | _ -> false

    let private functypes = ConcurrentDictionary<Type, bool>()
    let private isfunctype = Func<Type, bool>(FSharpType.IsFunction)

    /// An F# function or a .NET delegate.
    let isfunc (value: obj) : bool =
        match value with
        | null
        | :? string
        | :? Dictionary<string, obj>
        | :? List<obj> -> false
        | :? Delegate -> true
        | _ -> functypes.GetOrAdd(value.GetType(), isfunctype)

    let typename (kind: int) : string =
        let index = BitOperations.LeadingZeroCount(uint kind)
        if index < TYPENAME.Length then TYPENAME[index] else TYPENAME[0]

    let typify (value: obj) : int =
        match value with
        | null -> T_scalar ||| T_null
        | :? string -> T_scalar ||| T_string
        | :? bool -> T_scalar ||| T_boolean
        | JMap _ -> T_node ||| T_map
        | JList _ -> T_node ||| T_list
        | JNum n ->
            if Double.IsInteger n then T_scalar ||| T_number ||| T_integer
            elif Double.IsNaN n then T_noval
            else T_scalar ||| T_number ||| T_decimal
        | :? NoValue -> T_noval
        | :? BigInteger -> T_any
        | _ when isfunc value -> T_scalar ||| T_function
        | _ -> T_node ||| T_instance

    let istype (kinds: int) (value: obj) : bool = 0 <> (kinds &&& typify value)

    /// The canonical's `===`.
    let same (a: obj) (b: obj) : bool =
        match a, b with
        | JWhole a, JWhole b -> a = b
        | JNum a, JNum b -> a = b
        | _ -> Object.Equals(a, b)

    /// A double as a value: a whole type where it holds the number exactly.
    let number (n: double) : obj =
        if Double.IsInteger n && abs n < 9007199254740992.0 then int64 n else n

    let size (value: obj) : int =
        match value with
        | JList list -> list.Count
        | JMap map -> map.Count
        | :? string as text -> text.Length
        | :? bool as flag -> if flag then 1 else 0
        | JNum n when Double.IsNaN n -> 0
        | JNum n -> int (Math.Clamp(Math.Floor n, double Int32.MinValue, double Int32.MaxValue))
        | _ -> 0

    // ------------------------------------------------------------------
    // Text
    // ------------------------------------------------------------------

    // "R" gives the fewest digits that read back, laid out as 1E-07 and
    // 1E+21: JavaScript's String(val) lays the same digits out its own way.
    let private layout (number: double) : string =
        let text = Math.Abs(number).ToString("R", CultureInfo.InvariantCulture)
        let mark = text.IndexOf 'E'
        let mantissa = if 0 > mark then text else text.Substring(0, mark)

        let exp =
            if 0 > mark then
                0
            else
                Int32.Parse(text.Substring(mark + 1), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture)

        let dot = mantissa.IndexOf '.'
        let whole = if 0 > dot then mantissa.Length else dot
        let all = mantissa.Replace(".", "")
        let digits = all.TrimStart '0'
        let point = whole + exp - (all.Length - digits.Length)
        let digits = digits.TrimEnd '0'
        let count = digits.Length
        let sign = if number < 0.0 then "-" else ""

        if count <= point && point <= 21 then
            sign + digits + String('0', point - count)
        elif 0 < point && point <= 21 then
            sign + digits.Substring(0, point) + "." + digits.Substring point
        elif -6 < point && point <= 0 then
            sign + "0." + String('0', -point) + digits
        else
            let fraction = if 1 < count then "." + digits.Substring 1 else ""
            let power = if point < 1 then "e-" else "e+"
            sign + digits.Substring(0, 1) + fraction + power + string (abs (point - 1))

    let numtext (number: double) : string =
        if Double.IsNaN number then "NaN"
        elif Double.IsInfinity number then (if 0.0 < number then "Infinity" else "-Infinity")
        elif 0.0 = number then "0"
        else layout number

    /// JavaScript's `'' + value`.
    let rec text (value: obj) : string =
        match value with
        | null -> "null"
        | :? string as text -> text
        | :? bool as flag -> if flag then "true" else "false"
        | JWhole n -> n.ToString CultureInfo.InvariantCulture
        | JNum n -> numtext n
        | JList list ->
            RuntimeHelpers.EnsureSufficientExecutionStack()
            String.Join(",", list |> Seq.map (fun item -> if isnil item then "" else text item))
        | JMap _ -> "[object Object]"
        | _ -> string value

    /// JavaScript's Number(value).
    let tonumber (value: obj) : double =
        match value with
        | null -> 0.0
        | :? bool as flag -> if flag then 1.0 else 0.0
        | JNum n -> n
        | :? string as text ->
            let text = text.Trim()

            if "" = text then
                0.0
            elif R_NUMBER.IsMatch text then
                Double.Parse(text, NumberStyles.Float, CultureInfo.InvariantCulture)
            elif R_RADIX.IsMatch text then
                let radix =
                    match Char.ToLowerInvariant text[1] with
                    | 'x' -> 16.0
                    | 'o' -> 8.0
                    | _ -> 2.0

                text |> Seq.skip 2 |> Seq.fold (fun n digit -> n * radix + double (Convert.ToInt32(string digit, 16))) 0.0
            else
                match text with
                | "Infinity"
                | "+Infinity" -> Double.PositiveInfinity
                | "-Infinity" -> Double.NegativeInfinity
                | _ -> Double.NaN
        | _ -> Double.NaN

    /// How JavaScript's `<` and `>` order two values: not at all where one of them
    /// is no number. Two texts go by their code units.
    let order (a: obj) (b: obj) : int voption =
        let plain (value: obj) : obj = if isnode value then text value else value

        match plain a, plain b with
        | (:? string as a), (:? string as b) -> ValueSome(String.CompareOrdinal(a, b))
        | JWhole a, JWhole b -> ValueSome(compare a b)
        | a, b ->
            let a = tonumber a
            let b = tonumber b
            if Double.IsNaN a || Double.IsNaN b then ValueNone else ValueSome(compare a b)

    let less (a: obj) (b: obj) : bool =
        match order a b with
        | ValueSome side -> side < 0
        | _ -> false

    let private quote (out: StringBuilder) (text: string) : unit =
        let paired index =
            (Char.IsHighSurrogate text[index]
             && index + 1 < text.Length
             && Char.IsLowSurrogate text[index + 1])
            || (Char.IsLowSurrogate text[index]
                && 0 < index
                && Char.IsHighSurrogate text[index - 1])

        out.Append '"' |> ignore

        for index in 0 .. text.Length - 1 do
            match text[index] with
            | '"' -> out.Append "\\\""
            | '\\' -> out.Append "\\\\"
            | '\b' -> out.Append "\\b"
            | '\f' -> out.Append "\\f"
            | '\n' -> out.Append "\\n"
            | '\r' -> out.Append "\\r"
            | '\t' -> out.Append "\\t"
            | ch when ' ' > ch || (Char.IsSurrogate ch && not (paired index)) ->
                out.Append("\\u").Append((int ch).ToString("x4", CultureInfo.InvariantCulture))
            | ch -> out.Append ch
            |> ignore

        out.Append '"' |> ignore

    /// JSON.stringify's text, or null where it gives none. `named` is the form
    /// `stringify` shows: map keys sorted, and a function named, not dropped.
    let jsontext (named: bool) (indent: int) (root: obj) : string =
        let out = StringBuilder()
        let above = HashSet<obj>(HashIdentity.Reference)

        let line (depth: int) =
            if 0 < indent then
                out.Append('\n').Append(' ', indent * depth) |> ignore

        let silent (value: obj) = isnone value || (not named && isfunc value)

        let rec write (depth: int) (value: obj) : unit =
            match value with
            | null -> out.Append "null" |> ignore
            | :? string as text -> quote out text
            | :? bool as flag -> out.Append(if flag then "true" else "false") |> ignore
            | JNum n -> out.Append(if Double.IsFinite n then text value else "null") |> ignore
            | JList list -> nest '[' ']' depth value (list |> Seq.map (fun item -> null, (if silent item then null else item)))
            | JMap map ->
                let keys = Array.ofSeq map.Keys

                if named then
                    Array.Sort(keys, StringComparer.Ordinal)

                keys
                |> Seq.map (fun key -> key, map[key])
                |> Seq.filter (fun (_, item) -> not (silent item))
                |> nest '{' '}' depth value
            | _ when isfunc value -> quote out "<function>"
            | _ -> quote out (string value)

        and nest (first: char) (last: char) (depth: int) (node: obj) (entries: seq<string * obj>) : unit =
            RuntimeHelpers.EnsureSufficientExecutionStack()

            if not (above.Add node) then
                fail "struct: a value holds itself"

            out.Append first |> ignore
            let start = out.Length

            for key, item in entries do
                if start < out.Length then
                    out.Append ',' |> ignore

                line (depth + 1)

                if not (isNull key) then
                    quote out key
                    out.Append(if 0 < indent then ": " else ":") |> ignore

                write (depth + 1) item

            if start < out.Length then
                line depth

            out.Append last |> ignore
            above.Remove node |> ignore

        if silent root then
            null
        else
            write 0 root
            out.ToString()

    let stringify (value: obj) (maxlen: int) : string =
        let text =
            match value with
            | :? NoValue -> ""
            | :? string as text -> text
            | _ ->
                try
                    (jsontext true 0 value).Replace("\"", "")
                with _ ->
                    "__STRINGIFY_FAILED__"

        if -1 < maxlen && maxlen < text.Length then
            text.Substring(0, max 0 (maxlen - 3)) + "..."
        else
            text

    let private COLORS = [| 81; 118; 213; 39; 208; 201; 45; 190; 129; 51; 160; 121; 226; 33; 207; 69 |]

    /// `stringify` for a terminal: each depth of the JSON in a color of its own.
    let pretty (value: obj) (maxlen: int) : string =
        if isnone value then
            "<>"
        else
            let color depth = "\x1b[38;5;" + string COLORS[depth % COLORS.Length] + "m"
            let out = StringBuilder(color 0)
            let mutable depth = 0

            for rune in (stringify value maxlen).EnumerateRunes() do
                let ch = rune.ToString()

                if "{" = ch || "[" = ch then
                    depth <- depth + 1

                out.Append(color depth).Append ch |> ignore

                if "}" = ch || "]" = ch then
                    depth <- max 0 (depth - 1)

            out.Append("\x1b[0m").ToString()

    let pad (value: obj) (padding: int) (padchar: string) : string =
        let text =
            match value with
            | :? string as text -> text
            | _ -> stringify value -1

        let fill = if String.IsNullOrEmpty padchar then ' ' else padchar[0]

        if -1 < padding then
            text.PadRight(padding, fill)
        else
            text.PadLeft(-padding, fill)

    // ------------------------------------------------------------------
    // Slices
    // ------------------------------------------------------------------

    /// The range that a start and a stop name. A negative start drops that many
    /// from the end, whatever the stop, and a negative stop does the same.
    let range (length: int) (start: int option) (stop: int option) : struct (int * int) =
        match start with
        | Some start when start < 0 -> struct (0, max 0 (length + start))
        | _ ->
            let first = min length (defaultArg start 0)

            let last =
                match stop with
                | None -> length
                | Some stop when stop < 0 -> max 0 (length + stop)
                | Some stop -> min length stop

            struct (first, max first last)

    let cut (items: 'T[]) (start: int) (stop: int) : 'T[] =
        let struct (first, last) = range items.Length (Some start) (Some stop)
        Array.sub items first (last - first)

    /// All but the last `count` items.
    let drop (count: int) (items: 'T[]) : 'T[] =
        Array.sub items 0 (max 0 (items.Length - count))

    /// The item `back` from the end, where 1 is the last, or null.
    let fromend (back: int) (items: 'T[]) : 'T =
        if back <= items.Length then items[items.Length - back] else null

    let slice (value: obj) (start: int option) (stop: int option) (mutate: bool) : obj =
        match value with
        | JNum n ->
            let least = start |> Option.fold (fun n start -> max n (double start)) n
            let bound = stop |> Option.fold (fun n stop -> min n (double stop - 1.0)) least

            // A number in range comes back as it is, with its type and every digit.
            if bound = n then value else number bound
        | _ when start.IsNone && stop.IsNone -> value
        | JList list ->
            let struct (first, last) = range list.Count start stop

            if mutate then
                list.RemoveRange(last, list.Count - last)
                list.RemoveRange(0, first)
                list
            else
                list.GetRange(first, last - first)
        | :? string as text ->
            let struct (first, last) = range text.Length start stop
            text.Substring(first, last - first)
        | _ -> value

    // ------------------------------------------------------------------
    // Readers
    // ------------------------------------------------------------------

    // Past any list, so a read misses and a write appends or prepends.
    [<Literal>]
    let private FAR = 1000000000000000000L

    /// A list key's index: a whole number, or the text String(n) prints for one.
    let listkey (key: obj) : int64 voption =
        match key with
        | :? int as index -> ValueSome(int64 index)
        | :? string as text ->
            match Int64.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture) with
            | true, index when text = index.ToString CultureInfo.InvariantCulture ->
                ValueSome(Math.Clamp(index, -FAR, FAR))
            | false, _ when R_INTEGER_KEY.IsMatch text -> ValueSome(if text.StartsWith '-' then -FAR else FAR)
            | _ -> ValueNone
        | JNum n when Double.IsInteger n -> ValueSome(int64 (Math.Clamp(n, -(double FAR), double FAR)))
        | _ -> ValueNone

    /// The value stored at a key, a null included, or NONE.
    let lookup (value: obj) (key: obj) : obj =
        match value with
        | JMap map ->
            let name =
                match key with
                | :? string as name -> name
                | JNum _ -> text key
                | _ -> null

            if isNull name then
                NONE
            else
                match map.TryGetValue name with
                | true, item -> item
                | _ -> NONE
        | JList list ->
            match listkey key with
            | ValueSome index when 0L <= index && index < int64 list.Count -> list[int index]
            | _ -> NONE
        | _ -> NONE

    /// A stored null reads as no value, as in every public reader.
    let getprop (value: obj) (key: obj) (alt: obj) : obj =
        let out = lookup value key
        if isnil out then alt else out

    let haskey (value: obj) (key: obj) : bool = not (isnil (lookup value key))

    // Calls a function value with as many of `args` as it takes, as JavaScript
    // does. Reflection calls one of any type, such as an int64 -> int64.
    let call (fn: obj) (args: obj list) : obj =
        let invoke (kind: Type) (target: obj) (args: obj[]) : obj =
            kind.GetMethod("Invoke").Invoke(target, BindingFlags.DoNotWrapExceptions, null, args, null)

        // Only an obj can be NONE.
        let fit (kind: Type) (arg: obj) : obj =
            if isnone arg && kind <> typeof<obj> then null else arg

        // A closure's own type only derives from the one that says what it takes.
        let rec signature (kind: Type) : Type =
            if kind.IsGenericType && kind.GetGenericTypeDefinition() = typedefof<obj -> obj> then
                kind
            else
                signature kind.BaseType

        let rec apply (kind: Type) (fn: obj) (args: obj list) : obj =
            let types = kind.GetGenericArguments()

            if types[0] = typeof<unit> then
                invoke kind fn [| null |]
            else
                let arg, rest =
                    match args with
                    | arg :: rest -> arg, rest
                    | [] -> NONE, []

                let out = invoke kind fn [| fit types[0] arg |]
                if FSharpType.IsFunction types[1] then apply types[1] out rest else out

        match fn with
        | :? Delegate ->
            let kind = fn.GetType()

            kind.GetMethod("Invoke").GetParameters()
            |> Array.mapi (fun index slot -> args |> List.tryItem index |> Option.defaultValue NONE |> fit slot.ParameterType)
            |> invoke kind fn
        | _ -> apply (signature (fn.GetType())) fn args

    /// A list element; a negative key counts from the end. A function for `alt`
    /// is called for its value.
    let getelem (value: obj) (key: obj) (alt: obj) : obj =
        let out =
            match value, listkey key with
            | JList list, ValueSome index when index < 0L -> lookup list (index + int64 list.Count)
            | _, ValueSome _ when islist value -> lookup value key
            | _ -> NONE

        if not (isnil out) then out
        elif not (isnone value || isnone key) && isfunc alt then call alt []
        else alt

    let strkey (key: obj) : string =
        match key with
        | :? string as name -> name
        | JWhole _ -> text key
        | JNum n when not (Double.IsNaN n) -> numtext (Math.Floor n)
        | _ -> ""

    /// A map's sorted keys, or a list's indexes as text.
    let keysof (value: obj) : string[] =
        match value with
        | JMap map ->
            let keys = Array.ofSeq map.Keys
            Array.Sort(keys, StringComparer.Ordinal)
            keys
        | JList list -> Array.init list.Count string
        | _ -> [||]

    let items (value: obj) : (string * obj)[] =
        keysof value |> Array.map (fun key -> key, lookup value key)

    let rec flatten (depth: int) (list: List<obj>) : List<obj> =
        RuntimeHelpers.EnsureSufficientExecutionStack()
        let out = List<obj>()

        for item in list do
            match item with
            | JList inner when 0 < depth -> out.AddRange(flatten (depth - 1) inner)
            | _ -> out.Add item

        out

    let filter (value: obj) (check: string * obj -> bool) : List<obj> =
        List<obj>(items value |> Seq.filter check |> Seq.map snd)

    // ------------------------------------------------------------------
    // Patterns
    // ------------------------------------------------------------------

    let re_options (flags: string) : RegexOptions =
        let option (flag: char) =
            match flag with
            | 'i' -> RegexOptions.IgnoreCase
            | 'm' -> RegexOptions.Multiline
            | 's' -> RegexOptions.Singleline
            | 'g'
            | 'u' -> RegexOptions.None
            | _ -> invalidArg "flags" ("struct: unknown regex flag: " + string flag)

        flags |> Seq.map option |> Seq.fold (|||) RegexOptions.CultureInvariant

    /// The whole match, then each group: null for one that took no part.
    let re_groups (found: Match) : string[] =
        [| for group in found.Groups -> if group.Success then group.Value else null |]

    let escre (text: string) : string =
        if isNull text then "" else R_ESCAPE_REGEXP.Replace(text, @"\$&")

    let escurl (text: string) : string =
        if isNull text then
            ""
        else
            // encodeURIComponent keeps five characters that .NET escapes.
            Uri
                .EscapeDataString(text)
                .Replace("%21", "!")
                .Replace("%2A", "*")
                .Replace("%27", "'")
                .Replace("%28", "(")
                .Replace("%29", ")")

    // ------------------------------------------------------------------
    // Joined and rendered
    // ------------------------------------------------------------------

    /// Join texts, each separator once: a part gives up those at its ends, and
    /// a run inside one becomes one. A url keeps its first and last as written.
    let join (value: obj) (sep: string) (url: bool) : string =
        let count = size value
        let sep = if isNull sep then "," else sep

        let squeeze (mark: char) (part: string) : string =
            let core = part.Trim mark

            if "" = core then
                part
            else
                let start = part.IndexOf(core, StringComparison.Ordinal)
                let once = String.Join(mark, core.Split(mark, StringSplitOptions.RemoveEmptyEntries))
                part.Substring(0, start) + once + part.Substring(start + core.Length)

        let tidy (index: int) (part: string) : string =
            if 1 <> sep.Length then
                part
            elif url && 0 = index then
                part.TrimEnd sep[0]
            else
                let part = if 0 < index then part.TrimStart sep[0] else part
                let part = if index < count - 1 || not url then part.TrimEnd sep[0] else part
                squeeze sep[0] part

        items value
        |> Array.choose (fun (_, item) ->
            match item with
            | :? string as part when "" <> part -> Some part
            | _ -> None)
        |> Array.mapi tidy
        |> Array.filter ((<>) "")
        |> String.concat sep

    let jsonify (value: obj) (indent: int) (offset: int) : string =
        if isnil value then
            "null"
        else
            try
                let text = jsontext false (min 10 indent) value
                let text = if isNull text then "null" else text

                if 0 < offset then
                    // The first brace stands on a line of the code around it.
                    let lines = text.Split '\n' |> Array.skip 1 |> Array.map (fun line -> String(' ', offset) + line)
                    "{\n" + String.Join('\n', lines)
                else
                    text
            with _ ->
                "__JSONIFY_FAILED__"

    /// The items of a path given as a list or as an F# sequence of names.
    [<return: Struct>]
    let (|Parts|_|) (path: obj) =
        match path with
        | JList list -> ValueSome(list.ToArray())
        | :? string -> ValueNone
        | :? seq<string> as names -> ValueSome(names |> Seq.map box |> Array.ofSeq)
        | _ -> ValueNone

    let pathify (value: obj) (startin: int) (endin: int) : string =
        let path: obj[] =
            match value with
            | :? string
            | JNum _ -> [| value |]
            | Parts parts -> parts
            | _ -> null

        if isNull path then
            "<unknown-path" + (if isnone value then "" else ":" + stringify value 47) + ">"
        else
            let part (item: obj) =
                match item with
                | JNum n when not (Double.IsInteger n) -> numtext (Math.Floor n)
                | _ -> (text item).Replace(".", "")

            let path = cut path (max 0 startin) (path.Length - max 0 endin)

            if 0 = path.Length then
                "<root>"
            else
                path |> Array.filter iskey |> Array.map part |> Array.filter ((<>) "") |> String.concat "."

    // ------------------------------------------------------------------
    // Builders and writers
    // ------------------------------------------------------------------

    /// Copies each map and list. A function or a class instance is kept as it is.
    let rec clone (value: obj) : obj =
        match value with
        | JMap map ->
            RuntimeHelpers.EnsureSufficientExecutionStack()
            let out = Dictionary<string, obj>(map.Count)

            for entry in map do
                if not (isnone entry.Value) then
                    out[entry.Key] <- clone entry.Value

            out
        | JList list ->
            RuntimeHelpers.EnsureSufficientExecutionStack()
            let out = List<obj>(list.Count)

            for item in list do
                out.Add(if isnone item then null else clone item)

            out
        // JSON has no such number.
        | JNum n when not (Double.IsFinite n) -> null
        | _ -> value

    /// F# takes a lone null for the whole array of arguments.
    let nulls (args: obj[]) : obj[] = if isNull args then [| null |] else args

    let jm (kv: obj[]) : Dictionary<string, obj> =
        let out = Dictionary<string, obj>()

        for index in 0..2 .. kv.Length - 1 do
            let key =
                match kv[index] with
                | :? string as key -> key
                | key -> stringify key -1

            out[key] <- if index + 1 < kv.Length then kv[index + 1] else null

        out

    let jt (values: obj[]) : List<obj> =
        List<obj>(values |> Seq.map (fun value -> if isnone value then null else value))

    [<Literal>]
    let S_condense = "$condense"

    [<Literal>]
    let CONDENSE_VERSION = 1

    let iscondensed (value: obj) : bool =
        match value with
        | JMap map when map.ContainsKey S_condense ->
            // The version has to match: another would be read by this one's rules.
            same CONDENSE_VERSION map[S_condense]
            && islist (lookup map "sym")
            && islist (lookup map "node")
            && isnum (lookup map "root")
        | _ -> false

    let refuse (value: obj) : unit =
        if iscondensed value then
            fail S_IMMUTABLE

    let delprop (parent: obj) (key: obj) : obj =
        if iskey key then
            refuse parent

            match parent, listkey key with
            | JMap map, _ -> map.Remove(strkey key) |> ignore
            | JList list, ValueSome index when 0L <= index && index < int64 list.Count -> list.RemoveAt(int index)
            | _ -> ()

        parent

    /// A list key past the end appends, and a negative one prepends.
    let setprop (parent: obj) (key: obj) (value: obj) : obj =
        if iskey key then
            refuse parent

            match parent with
            | JMap map -> map[text key] <- value
            | JList list ->
                match listkey key with
                | ValueSome index when index < 0L -> list.Insert(0, value)
                | ValueSome index when index < int64 list.Count -> list[int index] <- value
                | ValueSome _ -> list.Add value
                | ValueNone -> ()
            | _ -> ()

        parent

    // ------------------------------------------------------------------
    // Walk and merge
    // ------------------------------------------------------------------

    /// `before` and `after` may be null.
    let walk (before: WalkApply) (after: WalkApply) (maxdepth: int) (value: obj) : obj =
        let limit = if 0 <= maxdepth then maxdepth else MAXDEPTH

        // One path for each depth, which all visits at that depth share.
        let pool = List<string[]>([ [||] ])

        let rec visit (key: string) (value: obj) (parent: obj) (path: string[]) : obj =
            RuntimeHelpers.EnsureSufficientExecutionStack()
            let depth = path.Length
            let out = if isNull (box before) then value else before key value parent path

            if limit <= depth then
                out
            else
                if isnode out then
                    if pool.Count = depth + 1 then
                        pool.Add(Array.zeroCreate (depth + 1))

                    let childpath = pool[depth + 1]
                    Array.blit path 0 childpath 0 depth

                    for childkey in keysof out do
                        childpath[depth] <- childkey
                        setprop out childkey (visit childkey (lookup out childkey) out childpath) |> ignore

                if isNull (box after) then out else after key out parent path

        visit null value null pool[0]

    /// Later values win. Nodes of one kind merge, and the first is changed in place.
    let merge (value: obj) (maxdepth: int) : obj =
        let limit = max 0 maxdepth

        let at (values: List<obj>) (index: int) : obj =
            if 0 <= index && index < values.Count then values[index] else NONE

        let put (values: List<obj>) (index: int) (value: obj) : unit =
            while values.Count <= index do
                values.Add NONE

            values[index] <- value

        let over (out: obj) (node: obj) : obj =
            // The value at each depth of the path, in the result and in what it covers.
            let cur = List<obj>([ out ])
            let dst = List<obj>([ out ])

            let before: WalkApply =
                fun key value _ path ->
                    let depth = path.Length

                    if limit <= depth then
                        setprop (at cur (depth - 1)) key value |> ignore
                    elif not (isnode value) then
                        put cur depth value
                    else
                        if 0 < depth then
                            put dst depth (getprop (at dst (depth - 1)) key NONE)

                        if typify value = typify (at dst depth) then
                            put cur depth (at dst depth)
                        else
                            // The override wins: a copy, so that no later merge writes into it.
                            put cur depth (if islist value then box (List<obj>()) else box (Dictionary<string, obj>()))
                            put dst depth NONE

                    value

            let after: WalkApply =
                fun key _ parent path ->
                    let depth = path.Length
                    let value = at cur depth
                    setprop (at cur (depth - 1)) key value |> ignore

                    // walk writes this back, so below the root it is the override's own child.
                    if 0 = depth then value else lookup parent key

            walk before after maxdepth node

        match value with
        | JList list when 0 = list.Count -> NONE
        | JList list when 1 = list.Count -> list[0]
        | JList list ->
            let first = getprop list 0 (Dictionary<string, obj>())
            let out = list |> Seq.skip 1 |> Seq.fold (fun out item -> if isnode item then over out item else item) first

            if 0 < limit then
                out
            else
                match getelem list -1 NONE with
                | JList _ -> List<obj>()
                | JMap _ -> Dictionary<string, obj>()
                | last -> last
        | _ -> value

    // ------------------------------------------------------------------
    // The condensed form
    // ------------------------------------------------------------------

    [<Literal>]
    let CONDENSE_MAP = 0

    [<Literal>]
    let CONDENSE_LIST = 1

    [<Literal>]
    let CONDENSE_STR = 2

    [<Literal>]
    let CONDENSE_NUM = 3

    [<Literal>]
    let CONDENSE_TRUE = 4

    [<Literal>]
    let CONDENSE_FALSE = 5

    [<Literal>]
    let CONDENSE_NULL = 6

    /// Code-point order. UTF-16's own puts an astral character before U+E000.
    let private BYPOINT =
        let point (text: string) (index: int) : int =
            if index + 1 < text.Length && Char.IsSurrogatePair(text[index], text[index + 1]) then
                Char.ConvertToUtf32(text[index], text[index + 1])
            else
                int text[index]

        Comparer<string>.Create(fun a b ->
            let rec from (index: int) : int =
                if a.Length <= index || b.Length <= index then
                    compare a.Length b.Length
                else
                    let apoint = point a index
                    let bpoint = point b index

                    if apoint <> bpoint then compare apoint bpoint
                    else from (if 0xFFFF < apoint then index + 2 else index + 1)

            from 0)

    /// Every text once, sorted, and every distinct node once, children first. The
    /// same value always gives the same bytes, in every port.
    let condense (value: obj) : obj =
        let symset = HashSet<string>()

        let rec collect (value: obj) : unit =
            RuntimeHelpers.EnsureSufficientExecutionStack()

            match value with
            | :? string as text -> symset.Add text |> ignore
            | JMap map ->
                for entry in map do
                    symset.Add entry.Key |> ignore
                    collect entry.Value
            | JList list ->
                for item in list do
                    collect item
            | _ -> ()

        collect value
        let sym = Array.ofSeq symset
        Array.Sort(sym, BYPOINT)
        let symid = dict (sym |> Array.mapi (fun index text -> text, box (int64 index)))
        let node = List<obj>()
        let seen = Dictionary<string, obj>()

        let intern (kind: int) (rest: obj list) : obj =
            let enc = List<obj>(box (int64 kind) :: rest)
            let key = text enc

            match seen.TryGetValue key with
            | true, index -> index
            | _ ->
                let index = box (int64 node.Count)
                node.Add enc
                seen[key] <- index
                index

        let rec build (value: obj) : obj =
            RuntimeHelpers.EnsureSufficientExecutionStack()

            match value with
            | JMap map ->
                let keys = Array.ofSeq map.Keys
                Array.Sort(keys, BYPOINT)

                intern
                    CONDENSE_MAP
                    [ for key in keys do
                          symid[key]
                          build map[key] ]
            | JList list -> intern CONDENSE_LIST [ for item in list -> build item ]
            | :? string as text -> intern CONDENSE_STR [ symid[text] ]
            | :? bool as flag -> intern (if flag then CONDENSE_TRUE else CONDENSE_FALSE) []
            | _ when isnum value -> intern CONDENSE_NUM [ value ]
            | _ -> intern CONDENSE_NULL []

        let root = build value

        amap [ S_condense, int64 CONDENSE_VERSION; "sym", List<obj>(Seq.cast<obj> sym); "node", node; "root", root ]

    let private indexof (value: obj) : int =
        match value with
        | JNum n -> int n
        | _ -> -1

    let condenseroot (cond: obj) : int =
        if iscondensed cond then indexof (lookup cond "root") else -1

    /// The encoding of a node, or null where there is none.
    let private encoding (cond: obj) (at: int) : List<obj> =
        match lookup (lookup cond "node") at with
        | JList enc when 0 < enc.Count -> enc
        | _ -> null

    /// The place from 0 to count - 1 for which `order` is 0, or -1.
    let private bisect (count: int) (order: int -> int) : int =
        let rec within (lo: int) (hi: int) : int =
            let mid = (lo + hi) / 2

            if hi < lo then -1
            else
                match order mid with
                | 0 -> mid
                | side when side < 0 -> within (mid + 1) hi
                | _ -> within lo (mid - 1)

        within 0 (count - 1)

    let private condensechild (cond: obj) (at: int) (key: obj) : int =
        match encoding cond at with
        | null -> -1
        | enc ->
            match indexof enc[0], listkey key with
            | CONDENSE_MAP, _ when (key :? string) || isnum key ->
                let name = text key
                let sym = lookup cond "sym"
                let id = bisect (size sym) (fun index -> BYPOINT.Compare(text (lookup sym index), name))
                let pair = bisect ((enc.Count - 1) / 2) (fun index -> compare (indexof enc[1 + 2 * index]) id)
                if id < 0 || pair < 0 then -1 else indexof enc[2 + 2 * pair]
            | CONDENSE_LIST, ValueSome index when 0L <= index && index < int64 (enc.Count - 1) -> indexof enc[1 + int index]
            | _ -> -1

    /// The node that a path leads to, or -1.
    let condenseresolve (cond: obj) (start: int) (path: obj) : int =
        let parts: obj[] =
            match path with
            | null
            | :? NoValue -> [||]
            | Parts parts -> parts
            | _ -> (text path).Split '.' |> Array.map box

        parts
        |> Array.fold (fun at part -> if at < 0 || same "" part then at else condensechild cond at part) start

    let rec condensevalue (cond: obj) (at: int) : obj =
        RuntimeHelpers.EnsureSufficientExecutionStack()

        match encoding cond at with
        | null -> NONE
        | enc ->
            let symbol (id: obj) : obj = lookup (lookup cond "sym") id

            match indexof enc[0] with
            | CONDENSE_MAP ->
                let out = Dictionary<string, obj>()

                for index in 1..2 .. enc.Count - 2 do
                    out[text (symbol enc[index])] <- condensevalue cond (indexof enc[index + 1])

                out
            | CONDENSE_LIST -> List<obj>(enc |> Seq.skip 1 |> Seq.map (fun id -> condensevalue cond (indexof id)))
            | CONDENSE_STR -> symbol (lookup enc 1)
            | CONDENSE_NUM -> lookup enc 1
            | CONDENSE_TRUE -> true
            | CONDENSE_FALSE -> false
            | _ -> null

    let expand (cond: obj) : obj =
        if iscondensed cond then condensevalue cond (condenseroot cond) else cond

    let condensesize (cond: obj) (at: int) : int =
        match encoding cond at with
        | null -> 0
        | enc ->
            match indexof enc[0] with
            | CONDENSE_MAP -> (enc.Count - 1) / 2
            | CONDENSE_LIST -> enc.Count - 1
            | _ -> 0

    /// A node's keys, without a look at its values.
    let condensekeys (cond: obj) (at: int) : string[] =
        match encoding cond at with
        | null -> [||]
        | enc ->
            match indexof enc[0] with
            | CONDENSE_MAP -> [| for index in 1..2 .. enc.Count - 2 -> text (lookup (lookup cond "sym") enc[index]) |]
            | CONDENSE_LIST -> Array.init (enc.Count - 1) string
            | _ -> [||]

open Basis

/// The state of one injection: where it is in the spec, in the data and in the
/// keys still to come. With `Mode` left at 0 it is a set of options instead.
[<AllowNullLiteral>]
type Injection() =
    /// M_KEYPRE, M_VAL or M_KEYPOST.
    member val Mode = 0 with get, set

    /// The whole text is one reference in backticks.
    member val Full = false with get, set

    /// The place of `Key` in `Keys`. A command moves the loop over them by it.
    member val KeyI = 0 with get, set

    member val Keys = List<string>() with get, set
    member val Key: string = null with get, set
    member val Val: obj = NONE with get, set

    /// The node of the spec that holds `Val`.
    member val Parent: obj = NONE with get, set

    member val Path: string[] = [||] with get, set

    /// The spec's nodes from the top down to `Parent`.
    member val Nodes: obj[] = [||] with get, set

    member val Handler: Injector = Unchecked.defaultof<Injector> with get, set

    /// Where errors go. Without a list, the first failed run raises them.
    member val Errs: List<obj> = null with get, set

    /// Passed on as it is, never copied.
    member val Meta: Dictionary<string, obj> = null with get, set

    /// The node of the data that holds the current value.
    member val DParent: obj = NONE with get, set

    member val DPath: string[] = [||] with get, set

    /// The store's key for the data, if it has one.
    member val Base: string = null with get, set

    member val Modify: Modify = Unchecked.defaultof<Modify> with get, set
    member val Prior: Injection = null with get, set

    /// Values, and by a name that starts with $ commands, beside the data's own.
    member val Extra: obj = NONE with get, set

    /// The current map has keys that are not commands.
    member val Named = false with get, set

    /// Moves `DParent` and `DPath` down to the current node.
    member inj.Descend() : obj =
        let depth =
            match lookup inj.Meta "__d" with
            | JNum n -> int64 n
            | _ -> 0L

        inj.Meta["__d"] <- depth + 1L
        let key = fromend 2 inj.Path

        if isnone inj.DParent then
            // With no data left, DPath still follows Path: relative paths need it.
            if 1 < inj.DPath.Length then
                inj.DPath <- Array.append inj.DPath [| key |]
        elif not (isNull key) then
            inj.DParent <- getprop inj.DParent key NONE

            inj.DPath <-
                if fromend 1 inj.DPath = "$:" + key then
                    drop 1 inj.DPath
                else
                    Array.append inj.DPath [| key |]

        inj.DParent

    member inj.Child(keyI: int, keys: List<string>) : Injection =
        let key = if 0 <= keyI && keyI < keys.Count then keys[keyI] else ""

        Injection(
            Mode = inj.Mode,
            KeyI = keyI,
            Keys = keys,
            Key = key,
            Val = getprop inj.Val key NONE,
            Parent = inj.Val,
            Path = Array.append inj.Path [| key |],
            Nodes = Array.append inj.Nodes [| inj.Val |],
            Handler = inj.Handler,
            Errs = inj.Errs,
            Meta = inj.Meta,
            DParent = inj.DParent,
            DPath = inj.DPath,
            Base = inj.Base,
            Modify = inj.Modify,
            Prior = inj
        )

    /// Writes a value at `Key`, or at the key of an ancestor that many back.
    /// NONE removes the key.
    member inj.SetVal(value: obj, ?ancestor: int) : obj =
        match ancestor with
        | Some back when 1 < back ->
            let node = fromend back inj.Nodes
            let key = fromend back inj.Path
            if isnone value then delprop node key else setprop node key value
        | _ when not (isnone value) -> setprop inj.Parent inj.Key value
        // A list keeps the slot until the loop over its items ends.
        | _ when islist inj.Parent -> setprop inj.Parent inj.Key SKIP
        | _ -> delprop inj.Parent inj.Key

    member inj.ToString(prefix: string) : string =
        let show (value: obj) = pretty value -1

        String.Join(
            "",
            "INJ",
            (if isNull prefix then "" else "/" + prefix),
            ":",
            pad (pathify inj.Path 1 0) 44 " ",
            (if MODENAME.ContainsKey inj.Mode then MODENAME[inj.Mode] else ""),
            (if inj.Full then "/full" else ""),
            ":key=",
            string inj.KeyI,
            "/",
            inj.Key,
            "/[",
            String.Join(",", inj.Keys),
            "]  p=",
            show inj.Parent,
            "  m=",
            show (ornone inj.Meta),
            "  d/",
            pathify inj.DPath 1 0,
            "=",
            show inj.DParent,
            "  r=",
            show (if 0 = inj.Nodes.Length then NONE else lookup inj.Nodes[0] S_DTOP)
        )

    override inj.ToString() : string = inj.ToString null

/// A command: state, value, reference and store in; the value to use out, where
/// NONE is no value.
and Injector = Injection -> obj -> string -> obj -> obj

/// Called for each value after its injection: value, key, parent, state, store.
/// It changes the value through its parent.
and Modify = obj -> string -> obj -> Injection -> obj -> unit

/// Paths, injection, transform, validate and select.
module internal Core =

    [<Literal>]
    let S_BREF = "`$REF`"

    let isname (name: string) : bool =
        1 < name.Length && '$' = name[0] && name |> Seq.skip 1 |> Seq.forall Char.IsAsciiLetterUpper

    /// The reference in a text that is one reference in backticks, without the
    /// digits that tell a command's repeats apart. Null for any other text.
    let reference (text: string) : string =
        if 1 < text.Length && '`' = text[0] && text.Length - 1 = text.IndexOf('`', 1) then
            let inner = text.Substring(1, text.Length - 2)
            let name = inner.TrimEnd [| '0' .. '9' |]
            if isname name then name else inner
        else
            null

    // ------------------------------------------------------------------
    // Paths
    // ------------------------------------------------------------------

    let setpath (store: obj) (path: obj) (value: obj) (inj: Injection) : obj =
        refuse store

        let parts =
            match path with
            | :? string as path -> path.Split '.' |> Array.map box
            | JNum _ -> [| path |]
            | Parts parts -> parts
            | _ -> null

        // A missing part becomes a list where a number comes next, and else a map.
        let into (parent: obj) (key: obj, next: obj) : obj =
            match getprop parent key NONE with
            | node when isnode node -> node
            | _ ->
                let node: obj = if isnum next then List<obj>() else Dictionary<string, obj>()
                setprop parent key node |> ignore
                node

        if isNull parts then
            NONE
        else
            let top = if isNull inj then store else getprop store inj.Base store
            let parent = parts |> Array.pairwise |> Array.fold into top
            let key = fromend 1 parts

            if obj.ReferenceEquals(value, DELETE) then
                delprop parent key
            else
                setprop parent key value

    /// `inj` may be null. Its handler, if it has one, decides what comes back.
    let rec getpath (store: obj) (path: obj) (inj: Injection) : obj =
        let parts =
            match path with
            | :? string as path -> path.Split '.'
            | JNum _ -> [| text path |]
            | Parts parts when parts |> Array.forall (fun part -> part :? string || isnum part) -> Array.map text parts
            | _ -> null

        if isNull parts then
            NONE
        elif iscondensed store && (isNull inj || isNull inj.Base) then
            // Only the nodes on the path are read, and a stored null is no value here too.
            ornone (condensevalue store (condenseresolve store (condenseroot store) parts))
        else
            let store = expand store
            let source = if isNull inj then store else getprop store inj.Base store
            let value = if 1 = parts.Length then getprop store parts[0] NONE else store

            let value =
                if isnil store || (1 = parts.Length && "" = parts[0]) then source
                elif 0 = parts.Length || isfunc value then value
                else find store source parts inj

            if isNull inj || isNull (box inj.Handler) then
                value
            else
                inj.Handler inj value (pathify path 0 0) store

    and private find (store: obj) (source: obj) (parts: string[]) (inj: Injection) : obj =
        let meta = if isNull inj then NONE else ornone inj.Meta
        let dparent = if isNull inj then NONE else ornone inj.DParent

        // `name$=path` and `name$~path` start at the metadata of that name.
        let found =
            if isnone meta || not (parts[0].Contains '$') then
                Match.Empty
            else
                R_META_PATH.Match parts[0]

        let source = if found.Success then getprop meta found.Groups[1].Value NONE else source

        // A part that names what to use in its place.
        let resolve (part: string) : string =
            let within (from: obj) (mark: string) =
                stringify (getpath from (part.Substring(mark.Length, max 0 (part.Length - mark.Length - 1))) null) -1

            if isNull inj || not (part.StartsWith '$') then part
            elif "$KEY" = part then inj.Key
            elif part.StartsWith("$GET:", StringComparison.Ordinal) then within source "$GET:"
            elif part.StartsWith("$REF:", StringComparison.Ordinal) then within (getprop store S_DSPEC NONE) "$REF:"
            elif part.StartsWith("$META:", StringComparison.Ordinal) then within meta "$META:"
            else part

        let rec step (index: int) (value: obj) : obj =
            if isnone value || parts.Length <= index then
                value
            else
                let part = if found.Success && 0 = index then found.Groups[3].Value else parts[index]

                match resolve part with
                | null -> NONE
                | "" ->
                    // The first empty part is the data here, and each one more is a level up.
                    let more = parts |> Seq.skip (index + 1) |> Seq.takeWhile ((=) "") |> Seq.length
                    let index = index + more
                    let up = if index = parts.Length - 1 then more - 1 else more

                    if isNull inj || up < 1 then
                        step (index + 1) dparent
                    elif up <= inj.DPath.Length then
                        getpath store (Array.append (drop up inj.DPath) (Array.skip (index + 1) parts)) null
                    else
                        NONE
                | part -> step (index + 1) (getprop value (part.Replace("$$", "$")) NONE)

        step 0 source

    // ------------------------------------------------------------------
    // Injection
    // ------------------------------------------------------------------

    let skipped (value: obj) : bool = obj.ReferenceEquals(value, SKIP)

    /// Calls the command that a reference gave, or writes the value it gave.
    let injecthandler (inj: Injection) (value: obj) (ref: string) (store: obj) : obj =
        if isfunc value && (isNull ref || ref.StartsWith '$') then
            match value with
            | :? Injector as command -> command inj value ref store
            | _ -> call value [ inj; value; ref; store ]
        else
            if M_VAL = inj.Mode && inj.Full then
                inj.SetVal value |> ignore

            value

    let private injectstr (source: string) (store: obj) (inj: Injection) : obj =
        // $BT and $DS stand for the two characters that a reference cannot hold.
        let unescape (ref: string) =
            if 3 < ref.Length then ref.Replace("$BT", "`").Replace("$DS", "$") else ref

        let partial (found: Match) : string =
            inj.Full <- false

            match getpath store (unescape found.Groups[1].Value) inj with
            | :? NoValue -> ""
            | :? string as text -> text
            | value ->
                let json = jsontext false 0 value
                if isNull json then text NONE else json

        match reference source with
        | _ when "" = source -> ""
        | null ->
            let out = if source.Contains '`' then R_INJECTION_PARTIAL.Replace(source, partial) else source

            // The handler sees the whole text as well, for an injection of its own.
            if isNull (box inj.Handler) then
                out
            else
                inj.Full <- true
                inj.Handler inj out source store
        | ref ->
            inj.Full <- true
            getpath store (unescape ref) inj

    let rec inject (value: obj) (store: obj) (injdef: Injection) : obj =
        RuntimeHelpers.EnsureSufficientExecutionStack()

        let inj =
            if isNull injdef || 0 = injdef.Mode then
                root value store injdef
            else
                injdef

        inj.Descend() |> ignore
        inj.Named <- false

        let value =
            match value with
            | JMap _
            | JList _ ->
                children value store inj
                value
            | :? string as text ->
                inj.Mode <- M_VAL
                let out = injectstr text store inj

                if not (skipped out) then
                    inj.SetVal out |> ignore

                out
            | _ -> value

        if not (isNull (box inj.Modify) || skipped value) then
            let current = getprop inj.Parent inj.Key NONE
            inj.Modify (if skipped current then NONE else current) inj.Key inj.Parent inj store

        inj.Val <- value
        lookup inj.Parent S_DTOP

    /// The top's state. A holder above it spares every command a special case.
    and private root (value: obj) (store: obj) (options: Injection) : Injection =
        let parent = amap [ S_DTOP, value ]
        let options = if isNull options then Injection() else options

        Injection(
            Mode = M_VAL,
            Keys = List<string>([ S_DTOP ]),
            Key = S_DTOP,
            Val = value,
            Parent = parent,
            Path = [| S_DTOP |],
            Nodes = [| parent |],
            Handler = (if isNull (box options.Handler) then injecthandler else options.Handler),
            Errs =
                (match lookup store S_DERRS with
                 | JList errs -> errs
                 | _ -> List<obj>()),
            Meta = (if isNull options.Meta then Dictionary<string, obj>() else options.Meta),
            DParent = store,
            DPath = [| S_DTOP |],
            Base = S_DTOP,
            Modify = options.Modify,
            Extra = options.Extra
        )

    and private children (node: obj) (store: obj) (inj: Injection) : unit =
        let names = keysof node

        let names =
            if islist node then
                names
            else
                // Commands go last, once the keys they act on have their values.
                let commands, named = names |> Array.partition (fun name -> name.Contains "`$")
                inj.Named <- 0 < named.Length
                Array.append named commands

        let mutable keys = List<string>(names)
        let mutable index = 0

        while index < keys.Count do
            let child = inj.Child(index, keys)
            let key = child.Key
            child.Mode <- M_KEYPRE
            let prekey = injectstr key store child

            // NONE where the key was a command that has dealt with the value too.
            if not (isnone prekey) then
                child.Val <- getprop node prekey NONE
                child.Mode <- M_VAL
                inject child.Val store child |> ignore
                child.Mode <- M_KEYPOST
                injectstr key store child |> ignore

            // A command can move the loop, or give it other keys.
            index <- child.KeyI + 1
            keys <- child.Keys

        match node with
        | JList list -> list.RemoveAll skipped |> ignore
        | _ -> ()

    // ------------------------------------------------------------------
    // For commands
    // ------------------------------------------------------------------

    /// Reports a command that stands where it cannot work.
    let checkplacement (modes: int) (name: string) (parents: int) (inj: Injection) : bool =
        let place (mode: int) = if M_VAL = mode then "value" else "key"
        let parent = typify inj.Parent

        let refuse (reason: string) =
            inj.Errs.Add("$" + name + ": invalid placement " + reason + ".")
            false

        if 0 = (modes &&& inj.Mode) then
            let expected =
                [ M_KEYPRE; M_KEYPOST; M_VAL ] |> List.filter (fun mode -> 0 <> (modes &&& mode)) |> List.map place

            refuse ("as " + place inj.Mode + ", expected: " + String.concat "," expected)
        elif 0 = (parents &&& parent) then
            refuse ("in parent " + typename parent + ", expected: " + typename parents)
        else
            true

    /// The arguments, after the error of the first one of a wrong type, or NONE.
    let injectorargs (types: int[]) (args: obj) : obj[] =
        let given = types |> Array.mapi (fun index _ -> lookup args index)

        let error: obj =
            match Seq.zip types given |> Seq.tryFindIndex (fun (kind, arg) -> not (istype kind arg)) with
            | None -> NONE
            | Some index ->
                let place = typename (typify given[index]) + " at position " + string (index + 1)
                box $"invalid argument: {stringify given[index] 22} ({place}) is not of type: {typename types[index]}."

        Array.append [| error |] given

    /// Injects a node in the place of the command that holds it.
    let injectchild (child: obj) (store: obj) (inj: Injection) : Injection =
        let place (holder: Injection) (at: Injection) : Injection =
            let cinj = holder.Child(at.KeyI, at.Keys)
            cinj.Val <- child
            setprop cinj.Parent at.Key child |> ignore
            cinj

        let cinj =
            match inj.Prior with
            | null -> inj
            | prior when isNull prior.Prior -> place prior inj
            | prior -> place prior.Prior prior

        inject child store cinj |> ignore
        cinj

    /// A command's arguments, or null once an error is reported.
    let private arguments (inj: Injection) (name: string) (types: int[]) (args: obj) : obj[] =
        let found = injectorargs types args

        if isnone found[0] then
            Array.tail found
        else
            inj.Errs.Add("$" + name + ": " + text found[0])
            null

    /// The node that holds the command's own list.
    let private holder (inj: Injection) : obj =
        match fromend 2 inj.Nodes with
        | null -> fromend 1 inj.Nodes
        | node -> node

    /// Ends the loop over the command's own list.
    let private lastkey (inj: Injection) : unit =
        if 1 < inj.Keys.Count then
            inj.Keys.RemoveRange(1, inj.Keys.Count - 1)

    /// The store with another value at its top.
    let private storewith (top: obj) (store: obj) : obj =
        let out =
            match store with
            | JMap map -> Dictionary<string, obj>(map)
            | _ -> Dictionary<string, obj>()

        out[S_DTOP] <- top
        out

    // ------------------------------------------------------------------
    // Transform
    // ------------------------------------------------------------------

    let private transform_DELETE (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        inj.SetVal NONE |> ignore
        NONE

    let private transform_COPY (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        if checkplacement M_VAL "COPY" T_any inj then
            let out = lookup inj.DParent inj.Key
            inj.SetVal out |> ignore
            out
        else
            NONE

    /// As a value, the key of the node that holds it. As a key, it names the
    /// data's own property to use for that.
    let private transform_KEY (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        if M_VAL <> inj.Mode then
            NONE
        else
            match lookup inj.Parent S_BKEY with
            | :? NoValue ->
                match lookup (lookup inj.Parent S_BANNO) "KEY" with
                | name when isnil name -> ornone (fromend 2 inj.Path)
                | name -> name
            | name ->
                delprop inj.Parent S_BKEY |> ignore
                getprop inj.DParent name NONE

    /// Notes for other commands, which go once they are read.
    let private transform_ANNO (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        delprop inj.Parent S_BANNO |> ignore
        NONE

    /// { "`$MERGE`": source or [source, ...] }
    let private transform_MERGE (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        match inj.Mode with
        | M_KEYPRE -> inj.Key
        | M_KEYPOST ->
            let sources =
                match getprop inj.Parent inj.Key NONE with
                | JList list -> List.ofSeq list
                | source -> [ source ]

            inj.SetVal NONE |> ignore

            // The node's own values stay over those it takes in.
            merge (alist ([ inj.Parent ] @ sources @ [ clone inj.Parent ])) MAXDEPTH |> ignore
            inj.Key
        | _ -> NONE

    /// Injects templates in the place of a command's node, each against the
    /// source value at its own key.
    let private spread (inj: Injection) (srcpath: string) (sources: obj) (templates: obj) (store: obj) : obj =
        let key = fromend 2 inj.Path
        let names = if 2 < inj.Path.Length then [| key; fromend 3 inj.Path |] else [| key |]
        let cinj = inj.Child(0, List<string>([ key ]))
        cinj.Path <- drop 1 inj.Path
        cinj.Nodes <- drop 1 inj.Nodes
        cinj.Parent <- fromend 1 cinj.Nodes
        cinj.Val <- templates
        cinj.DPath <- Array.concat [ [| S_DTOP |]; srcpath.Split '.'; names |> Array.map (fun name -> "$:" + name) ]
        cinj.DParent <- names |> Array.fold (fun data name -> amap [ name, data ]) sources
        inject templates store cinj |> ignore
        cinj.Val

    /// ["`$EACH`", source path, template] makes a list.
    let private transform_EACH (inj: Injection) (_: obj) (_: string) (store: obj) : obj =
        if not (checkplacement M_VAL "EACH" T_list inj) then
            NONE
        else
            lastkey inj

            match arguments inj "EACH" [| T_string; T_any |] (slice inj.Parent (Some 1) None false) with
            | null -> NONE
            | args ->
                let srcpath = text args[0]
                let source = getpath (getprop store inj.Base store) srcpath inj
                let sources = items source

                // A map's template also notes the key, for $KEY.
                let template (key: string, _: obj) : obj =
                    if ismap source then
                        merge (alist [ clone args[1]; amap [ S_BANNO, amap [ "KEY", key ] ] ]) 1
                    else
                        clone args[1]

                let templates: obj = List<obj>(Seq.map template sources)
                setprop (holder inj) (fromend 2 inj.Path) templates |> ignore

                let out =
                    if 0 = sources.Length then
                        templates
                    else
                        spread inj srcpath (List<obj>(Seq.map snd sources)) templates store

                setprop (holder inj) (fromend 2 inj.Path) out |> ignore
                lookup out 0

    /// { "`$PACK`": [source path, template] } makes a map.
    let private transform_PACK (inj: Injection) (_: obj) (_: string) (store: obj) : obj =
        let args =
            if checkplacement M_KEYPRE "PACK" T_map inj then
                arguments inj "PACK" [| T_string; T_any |] (getprop inj.Parent inj.Key NONE)
            else
                null

        if not (isNull args) then
            let srcpath = text args[0]
            let source = getpath (getprop store inj.Base store) srcpath inj

            for key, item in items source do
                if ismap source then
                    setprop item S_BANNO (amap [ "KEY", key ]) |> ignore

            if isnode source then
                let keypath = getprop args[1] S_BKEY NONE
                let template = delprop args[1] S_BKEY
                let template = getprop template "`$VAL`" template

                let keyof (index: int) (_: string, item: obj) : obj =
                    match keypath with
                    | :? NoValue -> index
                    | :? string as path when path.StartsWith '`' -> inject path (storewith item store) null
                    | _ -> getpath item keypath inj

                let templates: obj = Dictionary<string, obj>()
                let sources: obj = Dictionary<string, obj>()

                for key, (_, item) in items source |> Array.mapi (fun index entry -> keyof index entry, entry) do
                    let child = clone template
                    setprop templates key child |> ignore
                    setprop sources key item |> ignore

                    match getprop item S_BANNO NONE with
                    | :? NoValue -> delprop child S_BANNO |> ignore
                    | note -> setprop child S_BANNO note |> ignore

                let out = if isempty templates then templates else spread inj srcpath sources templates store
                setprop (holder inj) (fromend 2 inj.Path) out |> ignore

        NONE

    /// ["`$REF`", path] takes another part of the spec. A path that starts with
    /// a dot starts here, so .x is a sibling.
    let private transform_REF (inj: Injection) (_: obj) (_: string) (store: obj) : obj =
        if M_VAL <> inj.Mode then
            NONE
        else
            let refpath = lookup inj.Parent 1
            inj.KeyI <- inj.Keys.Count
            let spec = call (getprop store S_DSPEC NONE) []
            let dpath = cut inj.Path 1 -2
            let here = Injection(DPath = dpath, DParent = getpath spec dpath null)
            let target = getpath spec refpath here

            // A chain of references that comes back to a path it has named.
            let rec circular (seen: obj list) (next: obj) : bool =
                islist next
                && same S_BREF (lookup next 0)
                && (let path = lookup next 1
                    List.exists (same path) seen || circular (path :: seen) (getpath spec path here))

            let rec refers (value: obj) : bool =
                RuntimeHelpers.EnsureSufficientExecutionStack()
                same S_BREF value || (isnode value && items value |> Array.exists (snd >> refers))

            // A reference to itself goes only as deep as the data does.
            let out =
                if circular [ refpath ] target then NONE
                elif refers target && isnone (getpath store (drop 1 inj.Path) null) then NONE
                else clone target

            let grandparent = inj.SetVal(out, 2)

            // The loop above injects the new spec in this list's place, so neither
            // this pass nor this item leaves modify a value to look at.
            if not (isNull inj.Prior) then
                inj.Prior.Modify <- Unchecked.defaultof<Modify>

                if islist grandparent || not (isnone out) then
                    inj.Prior.KeyI <- inj.Prior.KeyI - 1

            SKIP

    let private formatter (name: obj) : WalkApply option =
        let scalar (change: obj -> obj) : WalkApply option =
            Some(fun _ value _ _ -> if isnode value then value else change value)

        let tonumber (value: obj) =
            let n = tonumber value
            if Double.IsNaN n then 0.0 else n

        match name with
        | :? string as name ->
            match name with
            | "identity" -> scalar id
            | "upper" -> scalar (fun value -> (text value).ToUpperInvariant())
            | "lower" -> scalar (fun value -> (text value).ToLowerInvariant())
            | "string" -> scalar (fun value -> text value)
            | "number" -> scalar (fun value -> if isnum value then value else number (tonumber value))
            // JavaScript's `n | 0`: the low 32 bits.
            | "integer" ->
                scalar (fun value ->
                    let n = tonumber value
                    if Double.IsFinite n then int64 (int (int64 (Math.Truncate n % 4294967296.0))) else 0L)
            | "concat" ->
                let part (item: obj) = if isnode item then "" else text item

                Some(fun key value _ _ ->
                    match value with
                    | JList list when isNull key -> box (list |> Seq.map part |> String.concat "")
                    | _ -> value)
            | _ -> None
        | _ when isfunc name -> Some(fun key value parent path -> call name [ key; value; parent; path ])
        | _ -> None

    /// ["`$FORMAT`", name or function, node]
    let private transform_FORMAT (inj: Injection) (_: obj) (_: string) (store: obj) : obj =
        lastkey inj

        if M_VAL <> inj.Mode then
            NONE
        else
            let name = lookup inj.Parent 1
            let child = injectchild (lookup inj.Parent 2) store inj

            match formatter name with
            | None ->
                inj.Errs.Add("$FORMAT: unknown format: " + stringify name -1 + ".")
                NONE
            | Some apply ->
                let out = walk apply Unchecked.defaultof<WalkApply> -1 child.Val
                setprop (holder inj) (fromend 2 inj.Path) out |> ignore
                out

    /// ["`$APPLY`", function, node]
    let private transform_APPLY (inj: Injection) (_: obj) (_: string) (store: obj) : obj =
        let args =
            if checkplacement M_VAL "APPLY" T_list inj then
                arguments inj "APPLY" [| T_function; T_any |] (slice inj.Parent (Some 1) None false)
            else
                null

        if isNull args then
            NONE
        else
            let child = injectchild args[1] store inj
            let out = call args[0] [ child.Val; store; child ]
            setprop (holder inj) (fromend 2 inj.Path) out |> ignore
            out

    let private command (fn: Injector) : obj = fn

    let private table (commands: (string * obj) list) = Dictionary<string, obj>(dict commands)

    let private COMMANDS =
        table
            [ "$BT", command (fun _ _ _ _ -> "`")
              "$DS", command (fun _ _ _ _ -> "$")
              "$WHEN",
              command (fun _ _ _ _ ->
                  DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture))
              "$DELETE", command transform_DELETE
              "$COPY", command transform_COPY
              "$KEY", command transform_KEY
              "$ANNO", command transform_ANNO
              "$MERGE", command transform_MERGE
              "$EACH", command transform_EACH
              "$PACK", command transform_PACK
              "$REF", command transform_REF
              "$FORMAT", command transform_FORMAT
              "$APPLY", command transform_APPLY ]

    let transform (data: obj) (spec: obj) (injdef: Injection) : obj =
        let options = if isNull injdef then Injection() else injdef
        let errs = if isNull options.Errs then List<obj>() else options.Errs
        let store = Dictionary<string, obj>(COMMANDS)
        let values = Dictionary<string, obj>()

        // Data with a command's text among its own top keys belongs inside another map.
        store[S_DTOP] <- NONE
        store[S_DSPEC] <- fun () -> spec

        for key, value in items options.Extra do
            (if key.StartsWith '$' then store else values)[key] <- value

        if isnone store[S_DTOP] then
            store[S_DTOP] <-
                if 0 = values.Count then
                    clone data
                else
                    merge (alist [ clone values; clone data ]) MAXDEPTH

        store[S_DERRS] <- errs
        let out = inject (clone spec) store injdef

        if isNull options.Errs && 0 < errs.Count then
            fail (join errs " | " false)

        out

    // ------------------------------------------------------------------
    // Validate
    // ------------------------------------------------------------------

    /// validate's commands. Some of them call validate, so they come after it.
    let private CHECKERS = Dictionary<string, obj>()

    /// The names a spec may use beside the checkers.
    let private NAMES =
        HashSet<string>([ "$TOP"; "$SPEC"; "$BT"; "$DS"; "$WHEN"; "$ANNO"; "$REF"; "$FORMAT"; "$APPLY"; "$OPEN" ])

    let private at (path: string[]) : string = " at field " + pathify path 1 0

    let private wrongtype (path: string[]) (need: string) (value: obj) : string =
        let field = if 1 < path.Length then "field " + pathify path 1 0 + " to be " else ""

        let found =
            if isnil value then "no value" else typename (typify value) + ": " + stringify value -1

        "Expected " + field + need + ", but found " + found + "."

    /// Specs as an error shows them, with the names of types in plain words.
    let private describe (specs: seq<obj>) : string =
        let shown = specs |> Seq.map (fun spec -> stringify spec -1) |> Seq.filter ((<>) "") |> String.concat ", "
        R_TRANSFORM_NAME.Replace(shown, fun found -> found.Groups[1].Value.ToLowerInvariant())

    let rec deepequal (a: obj) (b: obj) : bool =
        RuntimeHelpers.EnsureSufficientExecutionStack()

        match a, b with
        | JMap a, JMap b -> a.Count = b.Count && a |> Seq.forall (fun entry -> deepequal entry.Value (lookup b entry.Key))
        | JList a, JList b -> a.Count = b.Count && Seq.forall2 deepequal a b
        | _ -> same a b

    /// A record is the one select tagged where it equals the one that meta holds:
    /// no part of a record equals the whole.
    let private istagged (meta: obj) (value: obj) : bool =
        match lookup meta S_BKEY with
        | record when isnil record -> false
        | record -> haskey value S_DKEY && deepequal value record

    /// The keys of a data map that are its own, which select's tag is not.
    let private ownkeys (inj: Injection) (value: obj) : string[] =
        let keys = keysof value
        if istagged inj.Meta value then keys |> Array.filter ((<>) S_DKEY) else keys

    /// Everything in the value is in what came out, unchanged. What only the
    /// second has is a default, and the tag of a tagged record does not count.
    let rec private keeps (tagged: bool) (value: obj) (out: obj) : bool =
        RuntimeHelpers.EnsureSufficientExecutionStack()

        match value, out with
        | JMap value, JMap out ->
            value
            |> Seq.forall (fun entry -> (tagged && S_DKEY = entry.Key) || keeps false entry.Value (lookup out entry.Key))
        | JList value, JList out -> value |> Seq.indexed |> Seq.forall (fun (index, item) -> keeps false item (lookup out index))
        | _ -> isnone value || deepequal value out

    /// Reports each unknown checker that a spec names and each misplaced $REST.
    /// `last` is whether the spec is the last item of a list.
    let rec private checknames (spec: obj) (store: obj) (path: string[]) (errs: List<obj>) (last: bool) : unit =
        RuntimeHelpers.EnsureSufficientExecutionStack()
        let field = " at field " + pathify path 0 0

        // A name in any case: $string is a mistake for $STRING.
        let named (value: obj) : string =
            match value with
            | :? string as text ->
                match reference text with
                | null -> null
                | name -> if isname (name.ToUpperInvariant()) then name else null
            | _ -> null

        // A null in the store switches a name off.
        let known (name: string) = NAMES.Contains name || not (isnil (lookup store name))

        let misplaced () =
            errs.Add("The $REST validator" + field + " must be the last element of an array.")

        let head = if islist spec then named (lookup spec 0) else null

        match named spec, head, spec with
        | null, "$EXACT", _ -> ()
        | null, "$REST", _ ->
            if not last then
                misplaced ()
            elif 2 <> size spec then
                errs.Add("The $REST validator" + field + " must have exactly one spec.")

            checknames (lookup spec 1) store (Array.append path [| "1" |]) errs false
        | null, _, JList list ->
            for index in 0 .. list.Count - 1 do
                checknames list[index] store (Array.append path [| string index |]) errs (index = list.Count - 1)
        | null, _, JMap map ->
            if map.ContainsKey "`$CHILD`" then
                for name in [ "$REST"; "$MATCH" ] do
                    if map.ContainsKey("`" + name + "`") then
                        errs.Add("The " + name + " validator" + field + " cannot be used with $CHILD.")

            for key in keysof map do
                if "`$REST`" <> key then
                    checknames key store path errs false

                checknames map[key] store (Array.append path [| key |]) errs false
        | null, _, _ -> ()
        | "$REST", _, _ -> misplaced ()
        | name, _, _ ->
            let upper = name.ToUpperInvariant()

            if not (known name) && (upper = name || known upper) then
                errs.Add("Unknown validator " + name + field + ".")

    /// Compares each value with its spec once the commands around it have run.
    let private validation (spec: obj) (key: string) (parent: obj) (inj: Injection) (_: obj) : unit =
        let exact = same true (lookup inj.Meta S_BEXACT)
        let value = getprop inj.DParent key NONE
        let wrong () = inj.Errs.Add(wrongtype inj.Path (typename (typify spec)) value)

        let unexpected (keys: string[]) =
            if 0 < keys.Length then
                inj.Errs.Add("Unexpected keys" + at inj.Path + ": " + join (List<obj>(Seq.cast<obj> keys)) ", " false)

        match spec, value with
        | _ when isnone value && not exact -> ()
        // Only a whole command is passed over: any other text with a $ is compared.
        | (:? string as text), _ when isname (string (reference text)) -> ()
        | _ when not (isnone spec) && typify spec <> typify value -> wrong ()
        | JMap shape, JMap data ->
            // Only a spec written as {} is open, even where its named keys resolved away.
            if (0 < shape.Count || inj.Named) && not (same true (lookup shape S_BOPEN)) then
                ownkeys inj data |> Array.filter (fun key -> isnone (lookup shape key)) |> unexpected
            else
                merge (alist [ shape; data ]) MAXDEPTH |> ignore
                shape.Remove S_BOPEN |> ignore
        | JList shape, JList data ->
            // [] takes any items, and another list only as many as it has.
            if 0 < shape.Count then
                unexpected [| for index in shape.Count .. data.Count - 1 -> string index |]
            else
                merge (alist [ shape; data ]) MAXDEPTH |> ignore
        | _ when isnode value -> wrong ()
        | _ when exact ->
            if not (same value spec) then
                let field = if 1 < inj.Path.Length then "at field " + pathify inj.Path 1 0 + ": " else ""
                inj.Errs.Add("Value " + field + text value + " should equal " + text spec + ".")
        // A default gives way to the data.
        | _ -> setprop parent key value |> ignore

    let private validatehandler (inj: Injection) (value: obj) (ref: string) (store: obj) : obj =
        // A reference in backticks can lead to metadata. A plain text is its own reference.
        let meta =
            if M_VAL = inj.Mode && not (same ref inj.Val) && ref.Contains '$' then
                R_META_PATH.Match ref
            else
                Match.Empty

        if meta.Success then
            inj.SetVal(if "=" = meta.Groups[2].Value then alist [ S_BEXACT; value ] else value) |> ignore
            inj.KeyI <- -1
            SKIP
        else
            injecthandler inj value ref store

    let validate (data: obj) (spec: obj) (injdef: Injection) : obj =
        let options = if isNull injdef then Injection() else injdef
        let errs = if isNull options.Errs then List<obj>() else options.Errs
        let meta = if isNull options.Meta then Dictionary<string, obj>() else options.Meta
        let store = Dictionary<string, obj>(CHECKERS)

        match options.Extra with
        | JMap extra ->
            for entry in extra do
                store[entry.Key] <- entry.Value
        | _ -> ()

        store[S_DERRS] <- errs

        if not (haskey meta S_BEXACT) then
            meta[S_BEXACT] <- false

        // A spec that names an unknown checker validates nothing.
        let before = errs.Count
        checknames spec store [||] errs false

        let out =
            if before < errs.Count then
                clone data
            else
                transform
                    data
                    spec
                    (Injection(Meta = meta, Extra = store, Modify = validation, Handler = validatehandler, Errs = errs))

        if isNull options.Errs && 0 < errs.Count then
            fail (join errs " | " false)

        out

    // ------------------------------------------------------------------
    // Checkers
    // ------------------------------------------------------------------

    let private validate_STRING (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        let out = lookup inj.DParent inj.Key

        if not (istype T_string out) then
            inj.Errs.Add(wrongtype inj.Path "string" out)
        elif same "" out then
            inj.Errs.Add("Empty string at " + pathify inj.Path 1 0)

        out

    let private validate_TYPE (inj: Injection) (_: obj) (ref: string) (_: obj) : obj =
        let out = lookup inj.DParent inj.Key
        let name = ref.Substring(1).ToLowerInvariant()
        let kind = 1 <<< (31 - Array.IndexOf(TYPENAME, name))

        // $NIL takes a null as well as no value.
        if not (istype (if T_noval = kind then kind ||| T_null else kind) out) then
            inj.Errs.Add(wrongtype inj.Path name out)

        out

    let private STRING = command validate_STRING
    let private TYPE = command validate_TYPE

    /// The types that a name stands for, where a look at the value settles it.
    let private KINDS =
        dict
            [ "`$STRING`", T_string
              "`$NUMBER`", T_number
              "`$INTEGER`", T_integer
              "`$DECIMAL`", T_decimal
              "`$BOOLEAN`", T_boolean
              "`$NIL`", T_noval ||| T_null
              "`$MAP`", T_map
              "`$LIST`", T_list
              "`$FUNCTION`", T_function
              "`$INSTANCE`", T_instance ]

    /// A spec admits a value where validation finds no error and gives the value
    /// back as it is.
    let private admits (value: obj) (spec: obj) (meta: Dictionary<string, obj>) (store: obj) : bool =
        // None for a name that the caller gave a checker of its own.
        let kinds =
            match spec with
            | :? string as name when KINDS.ContainsKey name ->
                let own = if "`$STRING`" = name then STRING else TYPE
                if obj.ReferenceEquals(own, lookup store (name.Trim '`')) then KINDS[name] else 0
            | _ -> 0

        if 0 <> kinds && not (istype kinds value) then
            false
        elif 0 <> kinds && istype (T_string ||| T_number ||| T_boolean ||| T_noval ||| T_null) value && same value value then
            not (same "" value)
        else
            let errs = List<obj>()
            let out = validate value spec (Injection(Extra = storewith value store, Errs = errs, Meta = meta))
            0 = errs.Count && keeps (istagged meta value) value out

    /// Opens every map of a query, so that a record may hold keys it does not name.
    let rec private openquery (query: obj) : unit =
        RuntimeHelpers.EnsureSufficientExecutionStack()

        match query with
        | JMap map ->
            for key, item in items map do
                // What these hold are names and patterns, whose members are the specs.
                if ("`$MATCH`" = key || "`$DEFS`" = key) && ismap item then
                    for _, spec in items item do
                        openquery spec
                else
                    openquery item

            if not (haskey map S_BOPEN) then
                map[S_BOPEN] <- true
        | JList list ->
            // A command's literals stay as written: what $EXACT compares, a count, a bound.
            let literals =
                match string (lookup list 0) with
                | S_BEXACT -> list.Count
                | "`$NOF`"
                | "`$LEN`"
                | "`$RANGE`"
                | "`$CONTAINS`" -> 2
                | _ -> 0

            for index in literals .. list.Count - 1 do
                openquery list[index]
        | _ -> ()

    /// As `admits`, for a condition: its maps are open, and its literals are what
    /// the value has to equal.
    let private admitsquery (value: obj) (condition: obj) (inj: Injection) (store: obj) : bool =
        let query = clone condition
        openquery query
        let meta = Dictionary<string, obj>(inj.Meta)
        meta[S_BEXACT] <- true
        admits value query meta store

    let private validate_ANY (inj: Injection) (_: obj) (_: string) (_: obj) : obj = lookup inj.DParent inj.Key

    /// The data map that a command in a map's keys is about.
    let private datamap (inj: Injection) : obj = getprop inj.DParent (fromend 2 inj.Path) NONE

    /// Gives a key of the data a spec, which the loop over the keys goes on to.
    let private addkey (inj: Injection) (key: string) (spec: obj) : unit =
        setprop inj.Parent key spec |> ignore
        inj.Keys.Add key

    /// The spec of every child: { "`$CHILD`": spec } or ["`$CHILD`", spec].
    let private validate_CHILD (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        match inj.Mode, inj.Parent, inj.DParent with
        | M_KEYPRE, parent, _ ->
            let spec = getprop parent inj.Key NONE
            let data = datamap inj

            // `validation` reports any other data, once.
            if isnone data || ismap data then
                for key in ownkeys inj data do
                    addkey inj key (clone spec)

                inj.SetVal NONE |> ignore

            NONE
        | M_VAL, JList list, :? NoValue ->
            list.Clear()
            NONE
        | M_VAL, JList list, JList data ->
            let spec = lookup list 1
            list.Clear()

            for index in 0 .. data.Count - 1 do
                list.Add(clone spec)

                if inj.Keys.Count <= index then
                    inj.Keys.Add(string index)

            // Starts the loop again, for the first item too. SKIP leaves its spec in place.
            inj.KeyI <- -1
            SKIP
        | M_VAL, JList list, data ->
            inj.KeyI <- list.Count
            data
        | M_VAL, _, _ ->
            inj.Errs.Add "Invalid $CHILD as value"
            NONE
        | _ -> NONE

    /// The spec of what a spec does not name: { "`$REST`": spec } for keys, and
    /// ["`$REST`", spec] as a list's last item for the items from there on.
    let private validate_REST (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        match inj.Mode, inj.Prior with
        | M_KEYPRE, _ ->
            let spec = lookup inj.Parent inj.Key
            let data = datamap inj

            if ismap data then
                for key in ownkeys inj data do
                    if not (inj.Keys.Contains key) then
                        addkey inj key (clone spec)

            inj.SetVal NONE |> ignore
            NONE
        | M_VAL, prior when 0 = inj.KeyI && not (isNull prior) && islist prior.Parent ->
            inj.KeyI <- inj.Keys.Count
            prior.Modify <- Unchecked.defaultof<Modify>
            let first = prior.KeyI
            let count = if islist prior.DParent then size prior.DParent else 0

            if count <= first then
                inj.SetVal(NONE, 2) |> ignore
            else
                for index in first .. count - 1 do
                    setprop prior.Parent index (clone (lookup inj.Parent 1)) |> ignore

                    if prior.Keys.Count <= index then
                        prior.Keys.Add(string index)

                prior.KeyI <- first - 1

            SKIP
        | _ ->
            inj.Errs.Add("The $REST validator" + at inj.Path + " must be the last element of an array.")
            NONE

    /// Whether a list command stands where it works: first, and not as a key.
    let private heads (inj: Injection) (name: string) : bool =
        let first = islist inj.Parent && 0 = inj.KeyI

        if M_VAL = inj.Mode && not first then
            inj.Errs.Add("The " + name + " validator at field " + pathify inj.Path 1 1 + " must be the first element of an array.")

        M_VAL = inj.Mode && first

    /// The data's value where a list command stands, a null included.
    let private slot (inj: Injection) : obj =
        match inj.Prior with
        | null -> inj.DParent
        | prior -> lookup prior.DParent prior.Key

    /// Runs a list command: the data's own value takes the place of the command's
    /// list, and `check` gives what is wrong with it, or null. SKIP then keeps
    /// injection off the list, which is no longer part of the spec.
    let private checklist (name: string) (check: Injection -> string -> obj -> obj -> string) : obj =
        command (fun inj _ _ store ->
            if heads inj name then
                let value = slot inj
                inj.KeyI <- inj.Keys.Count
                inj.SetVal(value, 2) |> ignore
                inj.Path <- drop 1 inj.Path

                match check inj ("The " + name + " validator" + at inj.Path) value store with
                | null -> ()
                | error -> inj.Errs.Add error

                SKIP
            else
                NONE)

    /// What a value has to be, for an error at the top or at a field.
    let private needed (inj: Injection) (need: string) : string =
        if 1 < inj.Path.Length then need else "value " + need

    let private validate_EXACT: obj =
        let check (inj: Injection) (_: string) (value: obj) (_: obj) : string =
            let options = (slice inj.Parent (Some 1) None false) :?> List<obj>

            if 0 = options.Count then
                "The $EXACT validator at field " + pathify inj.Path 1 1 + " must have at least one argument."
            elif options |> Seq.exists (fun option -> deepequal option value) then
                null
            else
                let need = "exactly equal to " + (if 1 = options.Count then "" else "one of ") + describe options
                wrongtype inj.Path (needed inj need) value

        let list = checklist "$EXACT" check :?> Injector

        command (fun inj value ref store ->
            if M_VAL <> inj.Mode then
                delprop inj.Parent inj.Key |> ignore

            list inj value ref store)

    /// The least and the most that a count allows, and the words for them, which
    /// are null where the count is not valid. `most` stands in for no maximum.
    let private counted (count: obj) (most: double) : struct (double * double * string) =
        let isnat (n: obj) = istype T_integer n && not (less n 0)
        let min = lookup count "min"
        let max = lookup count "max"
        let bounds = [ min; max ] |> List.filter (isnone >> not)

        if isnat count then
            let n = tonumber count
            struct (n, n, (if 0.0 = n then "none" else "exactly " + text count))
        elif ismap count && 0 < bounds.Length && size count = bounds.Length && List.forall isnat bounds && not (less max min) then
            let lo = if isnone min then 0.0 else tonumber min
            let hi = if isnone max then most else tonumber max

            let words =
                if isnone max then "at least " + text min
                elif 0.0 = hi then "none"
                elif isnone min then "at most " + text max
                elif lo = hi then "exactly " + text min
                else text min + " to " + text max

            struct (lo, hi, words)
        else
            struct (0.0, 0.0, null)

    /// Whether from `lo` to `hi` of the items pass. It looks at no more of them
    /// than it takes to tell.
    let private within (lo: double) (hi: double) (pass: obj -> bool) (items: List<obj>) : bool =
        let rec from (index: int) (passed: double) : bool =
            let left = double (items.Count - index)

            if hi < passed || passed + left < lo then false
            elif lo <= passed && passed + left <= hi then true
            else from (index + 1) (if pass items[index] then passed + 1.0 else passed)

        from 0 0.0

    /// ["`$NOF`", count, spec, ...]: how many of the specs admit the value.
    let private validate_NOF =
        checklist "$NOF" (fun inj field value store ->
            let count = lookup inj.Parent 1
            let specs = (slice inj.Parent (Some 2) None false) :?> List<obj>
            let struct (lo, hi, words) = counted count specs.Count

            if 0 = specs.Count then
                field + " must have a count and at least one argument."
            elif isNull words then
                field + " has an invalid count: " + stringify count -1 + "."
            elif within lo hi (fun spec -> admits value spec inj.Meta store) specs then
                null
            else
                wrongtype inj.Path (words + " of " + describe specs) value)

    /// ["`$ALL`", spec, ...]: each of the specs admits the value.
    let private validate_ALL =
        checklist "$ALL" (fun inj field value store ->
            let specs = (slice inj.Parent (Some 1) None false) :?> List<obj>

            if 0 = specs.Count then
                field + " must have at least one argument."
            elif specs |> Seq.forall (fun spec -> admits value spec inj.Meta store) then
                null
            else
                wrongtype inj.Path ("all of " + describe specs) value)

    /// A command that bounds a value: [name, bound, spec?]. `read` gives the words
    /// for a valid bound, and whether a value is within it.
    let private bounding (name: string) (argument: string) (kinds: int) (need: string) (read: Injection -> obj -> string * (obj -> bool)) =
        checklist name (fun inj field value store ->
            let count = size inj.Parent - 1
            let bound = lookup inj.Parent 1
            let words, inside = read inj bound

            if count < 1 || 2 < count then
                field + " must have a " + argument + " and at most one spec."
            elif isNull words then
                field + " has an invalid " + argument + ": " + stringify bound -1 + "."
            elif 2 = count && not (admits value (lookup inj.Parent 2) inj.Meta store) then
                wrongtype inj.Path (describe [ lookup inj.Parent 2 ]) value
            elif not (istype kinds value) then
                wrongtype inj.Path need value
            elif inside value then
                null
            else
                wrongtype inj.Path (needed inj words) value)

    let private invalid: string * (obj -> bool) = null, (fun _ -> false)

    /// A text's length is in code points.
    let private validate_LEN =
        bounding "$LEN" "bound" (T_string ||| T_list ||| T_map) "string, list or map" (fun inj bound ->
            let struct (lo, hi, words) = counted bound Double.PositiveInfinity

            let length (value: obj) : double =
                match value with
                | :? string as text -> text.EnumerateRunes() |> Seq.length
                | JMap _ -> (ownkeys inj value).Length
                | _ -> size value
                |> double

            let words =
                if isNull words then null
                elif lo = hi then numtext lo
                elif Double.IsInfinity hi then "at least " + numtext lo
                elif 0.0 = lo then "at most " + numtext hi
                else numtext lo + " to " + numtext hi

            if isNull words then
                invalid
            else
                "of length " + words,
                (fun value ->
                    let count = length value
                    lo <= count && count <= hi))

    /// The bound holds `min` or `gt`, `max` or `lt`, or one of each.
    let private validate_RANGE =
        bounding "$RANGE" "bound" T_number "number" (fun _ bound ->
            let min = lookup bound "min"
            let max = lookup bound "max"
            let gt = lookup bound "gt"
            let lt = lookup bound "lt"
            let given = [ min; gt; max; lt ] |> List.filter (isnone >> not)

            let valid =
                ismap bound
                && 0 < given.Length
                && size bound = given.Length
                && List.forall (istype T_number) given
                && (isnone min || isnone gt)
                && (isnone max || isnone lt)
                && not (less (if isnone max then lt else max) (if isnone min then gt else min))

            if not valid then
                invalid
            else
                [ "at least ", min; "greater than ", gt; "at most ", max; "less than ", lt ]
                |> List.filter (snd >> isnone >> not)
                |> List.map (fun (words, n) -> words + text n)
                |> String.concat " and ",
                (fun value ->
                    not (less value min)
                    && not (less max value)
                    && (isnone gt || less gt value)
                    && (isnone lt || less value lt)))

    /// A pattern as a regex, or null where it is not one.
    let private pattern (source: obj) : Regex =
        match source with
        | :? string as source ->
            try
                regex source
            with :? ArgumentException ->
                null
        | _ -> null

    let private validate_LIKE =
        bounding "$LIKE" "pattern" T_string "string" (fun _ bound ->
            match pattern bound with
            | null -> invalid
            | like -> "like /" + text bound + "/", (fun value -> like.IsMatch(text value)))

    /// ["`$CONTAINS`", count, spec]: how many of a list's items the spec admits.
    let private validate_CONTAINS =
        checklist "$CONTAINS" (fun inj field value store ->
            let count = lookup inj.Parent 1
            let spec = lookup inj.Parent 2
            let struct (lo, hi, words) = counted count (if islist value then size value else 0)

            if 3 <> size inj.Parent then
                field + " must have a count and one spec."
            elif isNull words then
                field + " has an invalid count: " + stringify count -1 + "."
            else
                match value with
                | JList list when within lo hi (fun item -> admits item spec inj.Meta store) list -> null
                | JList _ -> wrongtype inj.Path ("a list containing " + words + " of " + describe [ spec ]) value
                | _ -> wrongtype inj.Path "list" value)

    /// ["`$UNIQUE`"], or ["`$UNIQUE`", key] for maps that differ at a key. A map
    /// without the key is not compared.
    let private validate_UNIQUE =
        checklist "$UNIQUE" (fun inj field value _ ->
            let key = lookup inj.Parent 1

            match value with
            | _ when 2 < size inj.Parent -> field + " must have at most one key."
            | _ when 2 = size inj.Parent && not (istype T_string key && iskey key) ->
                field + " has an invalid key: " + stringify key -1 + "."
            | JList list ->
                let values =
                    [| for index in 0 .. list.Count - 1 do
                           let item = list[index]

                           if isnone key then
                               index, item
                           elif not (ismap item) then
                               inj.Errs.Add(wrongtype (Array.append inj.Path [| string index |]) "map" item)
                           elif not (isnone (lookup item key)) then
                               index, lookup item key |]

                // The place of the first value equal to this one, or -1.
                let twin (place: int) : int =
                    Array.FindIndex(values, 0, place, (fun (_, other) -> deepequal other (snd values[place])))

                match Seq.init values.Length id |> Seq.tryFind (fun place -> 0 <= twin place) with
                | None -> null
                | Some place ->
                    let first = fst values[twin place]
                    let second, shared = values[place]
                    let what = if isnone key then "items" else text key
                    $"Expected unique {what}{at inj.Path}, but {first} and {second} are both: {stringify shared -1}."
            | _ -> wrongtype inj.Path "list" value)

    /// ["`$IF`", condition, spec, other?]: the spec to use, where the other one
    /// stands for a value that the condition refuses.
    let private validate_IF (inj: Injection) (_: obj) (_: string) (store: obj) : obj =
        if heads inj "$IF" then
            let value = slot inj
            let count = size inj.Parent - 1
            let valid = 2 <= count && count <= 3
            let admitted = valid && admitsquery value (lookup inj.Parent 1) inj store
            inj.KeyI <- inj.Keys.Count

            if not valid then
                inj.SetVal(value, 2) |> ignore

                inj.Errs.Add(
                    "The $IF validator at field "
                    + pathify inj.Path 1 1
                    + " must have a condition, a spec, and at most one other spec."
                )
            elif not admitted && 2 = count then
                inj.SetVal(value, 2) |> ignore
            else
                let spec = clone (lookup inj.Parent (if admitted then 2 else 3))

                // The spec takes this list's place, so neither this pass nor this
                // item leaves modify a value to look at.
                inj.Prior.Modify <- Unchecked.defaultof<Modify>

                if isNull inj.Prior.Prior then
                    // At the top there is no loop to inject the spec, so it is done here.
                    let options = Injection(Extra = storewith value store, Errs = inj.Errs, Meta = inj.Meta)
                    inj.SetVal(validate value spec options, 2) |> ignore
                else
                    inj.SetVal(spec, 2) |> ignore
                    inj.Prior.KeyI <- inj.Prior.KeyI - 1

            SKIP
        else
            NONE

    /// Reports a command that works only as a key of a map.
    let private keys (inj: Injection) (name: string) : bool =
        if M_KEYPRE <> inj.Mode then
            inj.Errs.Add("The " + name + " validator" + at inj.Path + " must be a key of a map.")

        M_KEYPRE = inj.Mode

    /// { "`$KEYS`": spec }: the spec admits every key.
    let private validate_KEYS (inj: Injection) (_: obj) (_: string) (store: obj) : obj =
        if keys inj "$KEYS" then
            let spec = lookup inj.Parent inj.Key
            let data = datamap inj

            if ismap data then
                for key in ownkeys inj data do
                    if not (admits key spec inj.Meta store) then
                        inj.Errs.Add($"Expected key {key} at field {pathify inj.Path 1 1} to match {describe [ spec ]}.")

            inj.SetVal NONE |> ignore

        NONE

    /// { "`$MATCH`": { pattern: spec, ... } }: a spec for each key that is not
    /// named, and every one of them where several patterns find it.
    let private validate_MATCH (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        if keys inj "$MATCH" then
            let specs = lookup inj.Parent inj.Key
            let data = datamap inj
            let field = "The $MATCH validator at field " + pathify inj.Path 1 1
            inj.SetVal NONE |> ignore

            // Patterns name keys too, so the map is closed even where they find none.
            inj.Prior.Named <- true
            let patterns = items specs |> Array.map (fun (source, spec) -> source, pattern source, spec)

            match patterns |> Array.tryFind (fun (_, like, _) -> isNull like) with
            | _ when not (ismap specs) -> inj.Errs.Add(field + " must be a map of patterns.")
            | Some(source, _, _) -> inj.Errs.Add(field + " has an invalid pattern: " + source + ".")
            | None when ismap data ->
                for key in ownkeys inj data do
                    if not (inj.Keys.Contains key) then
                        match [ for _, like, spec in patterns do if like.IsMatch key then clone spec ] with
                        | [] -> ()
                        | [ spec ] -> addkey inj key spec
                        | specs -> addkey inj key (alist ("`$ALL`" :: specs))
            | None -> ()

        NONE

    /// { "`$DEFS`": { name: spec, ... } }: specs for $REF to name.
    let private validate_DEFS (inj: Injection) (_: obj) (_: string) (_: obj) : obj =
        if keys inj "$DEFS" then
            inj.SetVal NONE |> ignore

        NONE

    for name in [ "$DELETE"; "$COPY"; "$KEY"; "$META"; "$MERGE"; "$EACH"; "$PACK" ] do
        CHECKERS[name] <- null

    for name in [ "$NUMBER"; "$INTEGER"; "$DECIMAL"; "$BOOLEAN"; "$NULL"; "$NIL"; "$MAP"; "$LIST"; "$FUNCTION"; "$INSTANCE" ] do
        CHECKERS[name] <- TYPE

    for name, checker in
        [ "$STRING", STRING
          "$ANY", command validate_ANY
          "$CHILD", command validate_CHILD
          "$EXACT", validate_EXACT
          "$NOF", validate_NOF
          "$ALL", validate_ALL
          "$LEN", validate_LEN
          "$RANGE", validate_RANGE
          "$LIKE", validate_LIKE
          "$REST", command validate_REST
          "$KEYS", command validate_KEYS
          "$MATCH", command validate_MATCH
          "$CONTAINS", validate_CONTAINS
          "$UNIQUE", validate_UNIQUE
          "$IF", command validate_IF
          "$DEFS", command validate_DEFS ] do
        CHECKERS[name] <- checker

    // ------------------------------------------------------------------
    // Select
    // ------------------------------------------------------------------

    /// An operator of a query, which is a key whose value it reads as its term.
    /// One that passes puts the record's own value in its place, so that nothing
    /// is left to compare. Nobody reads the errors: select only counts them.
    let private operator (check: string -> obj -> obj -> (obj -> bool) -> bool) : obj =
        command (fun inj _ ref store ->
            if M_KEYPRE = inj.Mode then
                let value = getpath store (drop 1 inj.Path) null
                let own = storewith value store

                let admits (spec: obj) : bool =
                    let errs = List<obj>()
                    validate value spec (Injection(Extra = own, Errs = errs, Meta = inj.Meta)) |> ignore
                    0 = errs.Count

                if check ref value (lookup inj.Parent inj.Key) admits then
                    setprop (fromend 2 inj.Nodes) (fromend 2 inj.Path) value |> ignore
                else
                    inj.Errs.Add ref

            NONE)

    let private select_LOGIC =
        operator (fun ref _ term admits ->
            match ref, term with
            | "$NOT", _ -> not (admits term)
            | "$OR", JList terms -> Seq.exists admits terms
            | _, JList terms -> terms |> Seq.map admits |> List.ofSeq |> List.forall id
            | _ -> fail ("struct: " + ref + " takes a list of queries, not: " + stringify term -1))

    let private select_CMP =
        operator (fun ref value term _ ->
            match ref, order value term with
            | "$LIKE", _ -> (regex (text term)).IsMatch(stringify value -1)
            | "$GT", ValueSome side -> 0 < side
            | "$GTE", ValueSome side -> 0 <= side
            | "$LT", ValueSome side -> side < 0
            | "$LTE", ValueSome side -> side <= 0
            | _ -> false)

    let private OPERATORS =
        // A list that starts with $LIKE is validate's checker.
        let like (inj: Injection) (value: obj) (ref: string) (store: obj) : obj =
            let own = if M_VAL = inj.Mode then validate_LIKE else select_CMP
            (own :?> Injector) inj value ref store

        table
            [ "$AND", select_LOGIC
              "$OR", select_LOGIC
              "$NOT", select_LOGIC
              "$GT", select_CMP
              "$LT", select_CMP
              "$GTE", select_CMP
              "$LTE", select_CMP
              "$LIKE", command like ]

    let select (children: obj) (query: obj) : List<obj> =
        let query = clone query
        openquery query

        for key, child in items children do
            setprop child S_DKEY (if islist children then box (int64 key) else key) |> ignore

        let matches (_: string, child: obj) : bool =
            let errs = List<obj>()
            // The record itself, whose $KEY is a tag and no key of its own.
            let meta = Dictionary<string, obj>(dict [ S_BEXACT, box true; S_BKEY, child ])
            validate child (clone query) (Injection(Extra = OPERATORS, Errs = errs, Meta = meta)) |> ignore
            0 = errs.Count

        filter children matches

open Core

/// A cursor into a condensed structure. A read takes only the nodes on its path.
[<Sealed>]
type CondenseView internal (cond: obj, start: int, memo: Dictionary<int, obj>) =
    let at (path: obj option) : int = condenseresolve cond start (defaultArg path null)

    /// The value at a path. A node comes back as a copy of its own.
    member _.Get(?path: obj) : obj = ornull (condensevalue cond (at path))

    /// The names of the keys at a path, without a look at their values.
    member _.Keys(?path: obj) : string[] = condensekeys cond (at path)

    member _.Has(?path: obj) : bool = 0 <= at path
    member _.At(?path: obj) : CondenseView = CondenseView(cond, at path, memo)
    member _.Value() : obj = ornull (condensevalue cond start)
    member _.Size() : int = condensesize cond start
    member _.Exists() : bool = 0 <= start

    /// The value as one object that every cursor into the structure shares. A
    /// change to it changes what they all read.
    member view.Ref() : obj =
        match memo.TryGetValue start with
        | true, value -> value
        | _ ->
            let value = view.Value()
            memo[start] <- value
            value

/// The library, under the names that each port gives its functions. They give
/// null for no value, and take NONE for it where null would be JSON's own.
[<AbstractClass; Sealed>]
type StructUtils =

    static member NONE: obj = Basis.NONE

    /// In a spec's place, leaves it out of what comes back.
    static member SKIP: obj = Basis.SKIP

    /// As a value for setpath, removes what is there.
    static member DELETE: obj = Basis.DELETE

    static member T_any: int = Basis.T_any
    static member T_noval: int = Basis.T_noval
    static member T_boolean: int = Basis.T_boolean
    static member T_decimal: int = Basis.T_decimal
    static member T_integer: int = Basis.T_integer
    static member T_number: int = Basis.T_number
    static member T_string: int = Basis.T_string
    static member T_function: int = Basis.T_function
    static member T_symbol: int = Basis.T_symbol
    static member T_null: int = Basis.T_null
    static member T_list: int = Basis.T_list
    static member T_map: int = Basis.T_map
    static member T_instance: int = Basis.T_instance
    static member T_scalar: int = Basis.T_scalar
    static member T_node: int = Basis.T_node

    static member M_KEYPRE: int = Basis.M_KEYPRE
    static member M_KEYPOST: int = Basis.M_KEYPOST
    static member M_VAL: int = Basis.M_VAL
    static member MODENAME: IDictionary<int, string> = Basis.MODENAME

    /// A value's type, as bits: of its own kind, and scalar or node.
    static member typify(value: obj) : int = Basis.typify value

    /// The name of a type's highest bit.
    static member typename(kind: int) : string = Basis.typename kind

    static member isnode(value: obj) : bool = Basis.isnode value
    static member ismap(value: obj) : bool = Basis.ismap value
    static member islist(value: obj) : bool = Basis.islist value

    /// A text that is not empty, or a number.
    static member iskey(key: obj) : bool = Basis.iskey key

    static member isempty(value: obj) : bool = Basis.isempty value
    static member isfunc(value: obj) : bool = Basis.isfunc value
    static member size(value: obj) : int = Basis.size value

    static member getdef(value: obj, alt: obj) : obj = if isnil value then alt else value

    /// Part of a list or a text, or a number kept from `start` to below `stop`. A
    /// negative start drops that many from the end, and so does a negative stop.
    static member slice(value: obj, ?start: int, ?stop: int, ?mutate: bool) : obj =
        ornull (Basis.slice value start stop (defaultArg mutate false))

    /// Fills to the right, or to the left where the padding is negative.
    static member pad(value: obj, ?padding: int, ?padchar: string) : string =
        Basis.pad value (defaultArg padding 44) (defaultArg padchar " ")

    /// A list's element, where -1 is the last. A function for `alt` is called for
    /// its value.
    static member getelem(value: obj, key: obj, ?alt: obj) : obj =
        match alt with
        | Some alt -> Basis.getelem value key alt
        | None -> ornull (Basis.getelem value key NONE)

    /// The value at a key, or `alt` where there is none or a null.
    static member getprop(value: obj, key: obj, ?alt: obj) : obj =
        match alt with
        | Some alt -> Basis.getprop value key alt
        | None -> ornull (Basis.getprop value key NONE)

    static member haskey(value: obj, key: obj) : bool = Basis.haskey value key
    static member strkey(key: obj) : string = Basis.strkey key

    /// A map's keys, sorted, or a list's indexes as text.
    static member keysof(value: obj) : string[] = Basis.keysof value

    static member items(value: obj) : (string * obj)[] = Basis.items value

    static member items(value: obj, apply: string * obj -> 'T) : 'T[] = Basis.items value |> Array.map apply

    static member flatten(list: obj, ?depth: int) : obj =
        match list with
        | JList items -> Basis.flatten (defaultArg depth 1) items
        | _ -> list

    static member filter(value: obj, check: string * obj -> bool) : List<obj> = Basis.filter value check

    /// A property's value is set in place. A list key past the end appends, and a
    /// negative one prepends.
    static member setprop(parent: obj, key: obj, value: obj) : obj = Basis.setprop parent key value

    static member delprop(parent: obj, key: obj) : obj = Basis.delprop parent key

    static member escre(text: string) : string = Basis.escre text
    static member escurl(text: string) : string = Basis.escurl text

    /// `flags` are i, m and s. A pattern is .NET's own, as in every re_ function.
    static member re_compile(pattern: string, ?flags: string) : Regex =
        Regex(pattern, re_options (defaultArg flags ""))

    static member re_test(pattern: Regex, text: string) : bool = pattern.IsMatch text
    static member re_test(pattern: string, text: string) : bool = (regex pattern).IsMatch text

    /// The first match and its groups, or null. A group that took no part is null.
    static member re_find(pattern: Regex, text: string) : string[] =
        let found = pattern.Match text
        if found.Success then re_groups found else null

    static member re_find(pattern: string, text: string) : string[] = StructUtils.re_find (regex pattern, text)

    static member re_find_all(pattern: Regex, text: string) : string[][] =
        [| for found in pattern.Matches text -> re_groups found |]

    static member re_find_all(pattern: string, text: string) : string[][] =
        StructUtils.re_find_all (regex pattern, text)

    static member re_replace(pattern: Regex, text: string, replacement: string) : string =
        pattern.Replace(text, replacement)

    static member re_replace(pattern: string, text: string, replacement: string) : string =
        (regex pattern).Replace(text, replacement)

    static member re_replace(pattern: Regex, text: string, replacement: string[] -> string) : string =
        pattern.Replace(text, (fun found -> replacement (re_groups found)))

    static member re_replace(pattern: string, text: string, replacement: string[] -> string) : string =
        StructUtils.re_replace (regex pattern, text, replacement)

    static member re_escape(text: string) : string = Basis.escre text

    /// Joins the texts of a list, each separator once. For a url the first part
    /// keeps what it starts with, and the last what it ends with.
    static member join(list: obj, ?sep: string, ?url: bool) : string =
        Basis.join list (defaultArg sep ",") (defaultArg url false)

    /// JSON text. With an offset, each line but the first stands that far in.
    static member jsonify(value: obj, ?indent: int, ?offset: int) : string =
        Basis.jsonify value (defaultArg indent 2) (defaultArg offset 0)

    /// A short text for people, which is not JSON.
    static member stringify(value: obj, ?maxlen: int, ?pretty: bool) : string =
        let show = if defaultArg pretty false then Basis.pretty else Basis.stringify
        show value (defaultArg maxlen -1)

    static member pathify(value: obj, ?startin: int, ?endin: int) : string =
        Basis.pathify value (defaultArg startin 0) (defaultArg endin 0)

    /// Copies each map and list. A function or a class instance is kept as it is.
    static member clone(value: obj) : obj = Basis.clone value

    /// A map of keys and values in turn.
    static member jm([<ParamArray>] kv: obj[]) : Dictionary<string, obj> = Basis.jm (nulls kv)

    static member jt([<ParamArray>] values: obj[]) : List<obj> = Basis.jt (nulls values)

    /// Visits each node and leaf, and puts what a visit gives in the value's place.
    static member walk(value: obj, ?before: WalkApply, ?after: WalkApply, ?maxdepth: int) : obj =
        let apply (visit: WalkApply option) = defaultArg visit Unchecked.defaultof<WalkApply>
        ornull (Basis.walk (apply before) (apply after) (defaultArg maxdepth -1) value)

    /// Merges a list of values, the later over the earlier. The first changes in
    /// place, and the others stay as they are.
    static member merge(value: obj, ?maxdepth: int) : obj =
        ornull (Basis.merge value (defaultArg maxdepth MAXDEPTH))

    /// Sets a value and makes what its path lacks. It gives the node that holds it.
    static member setpath(store: obj, path: obj, value: obj, ?injdef: Injection) : obj =
        ornull (Core.setpath store path value (Option.toObj injdef))

    static member getpath(store: obj, path: obj, ?injdef: Injection) : obj =
        ornull (Core.getpath store path (Option.toObj injdef))

    /// Puts values of the store in the place of their references, in the value itself.
    static member inject(value: obj, store: obj, ?injdef: Injection) : obj =
        ornull (Core.inject value store (Option.toObj injdef))

    /// Data in the shape of a spec. Neither of them changes.
    static member transform(data: obj, spec: obj, ?injdef: Injection) : obj =
        ornull (Core.transform data spec (Option.toObj injdef))

    /// Data checked against a spec, with the spec's defaults. It raises what is
    /// wrong, or adds it to `Errs` where the options have that list.
    static member validate(data: obj, spec: obj, ?injdef: Injection) : obj =
        ornull (Core.validate data spec (Option.toObj injdef))

    /// The children that match a query. Each map among the children gets a $KEY.
    static member select(children: obj, query: obj) : List<obj> = Core.select children query

    static member iscondensed(value: obj) : bool = Basis.iscondensed value
    static member condense(value: obj) : obj = Basis.condense value
    static member expand(cond: obj) : obj = ornull (Basis.expand cond)

    static member condenseview(cond: obj) : CondenseView =
        CondenseView(cond, condenseroot cond, Dictionary<int, obj>())

    /// For a command: reports one that stands where it cannot work.
    static member checkPlacement(modes: int, ijname: string, parentTypes: int, inj: Injection) : bool =
        Core.checkplacement modes ijname parentTypes inj

    /// For a command: its arguments, after the error of the first one of a wrong
    /// type, or null.
    static member injectorArgs(argTypes: int[], args: obj) : obj[] =
        Core.injectorargs argTypes args |> Array.map ornull

    /// For a command: injects a node in the place of the command that holds it.
    static member injectChild(child: obj, store: obj, inj: Injection) : Injection =
        Core.injectchild child store inj
