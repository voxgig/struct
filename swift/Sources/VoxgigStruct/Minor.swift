// Minor utilities — type predicates, property access, slicing,
// formatting. Each function mirrors its canonical TS counterpart in
// typescript/src/StructUtility.ts.

import Foundation

// MARK: - typename / typify / getdef

public func typename(_ t: Int) -> String {
  let masked = t & 0x7FFF_FFFF
  if masked == 0 { return TYPENAME_ARR[0] }
  // clz32: the human name is the name of the highest set bit.
  var hb = 0
  var v = masked
  while v > 1 {
    v >>= 1
    hb += 1
  }
  let clz = 31 - hb
  if clz >= 0, clz < TYPENAME_ARR.count {
    let name = TYPENAME_ARR[clz]
    if !name.isEmpty { return name }
  }
  return S_any
}

public func getdef(_ v: Value, _ alt: Value) -> Value {
  return v.isNoval ? alt : v
}

public func typify(_ v: Value) -> Int {
  switch v {
  case .noval: return T_noval
  case .null: return T_scalar | T_null
  case .bool: return T_scalar | T_boolean
  case .int: return T_scalar | T_number | T_integer
  case .double(let d):
    if d.isNaN { return T_noval }
    let whole = d.isFinite && d == d.rounded(.down)
    return T_scalar | T_number | (whole ? T_integer : T_decimal)
  case .string: return T_scalar | T_string
  case .list: return T_node | T_list
  case .map, .sentinel: return T_node | T_map
  case .function, .native: return T_scalar | T_function
  }
}

// MARK: - isnode / ismap / islist / iskey / isempty / isfunc

public func isnode(_ v: Value) -> Bool { v.isNode }
public func ismap(_ v: Value) -> Bool { v.isMap }
public func islist(_ v: Value) -> Bool { v.isList }

public func iskey(_ v: Value) -> Bool {
  switch v {
  case .string(let s): return !s.isEmpty
  case .int, .double: return true
  default: return false
  }
}

public func isempty(_ v: Value) -> Bool {
  switch v {
  case .noval, .null: return true
  case .string(let s): return s.isEmpty
  case .list(let l): return l.items.isEmpty
  case .map(let m): return m.entries.isEmpty
  default: return false
  }
}

public func isfunc(_ v: Value) -> Bool { v.isFunction }

// MARK: - size

public func size(_ v: Value) -> Int {
  switch v {
  case .list(let l): return l.items.count
  case .map(let m): return m.entries.count
  case .string(let s): return s.count
  case .int(let n): return Int(n)
  case .double(let d):
    guard d.isFinite else { return 0 }
    return Int(exactly: d.rounded(.down)) ?? (d < 0 ? Int.min : Int.max)
  case .bool(let b): return b ? 1 : 0
  default: return 0
  }
}

// MARK: - slice

@discardableResult
public func slice(_ val: Value, _ start: Int? = nil, _ end: Int? = nil, mutate: Bool = false)
  -> Value
{
  // Numeric input: clamp.
  if case .int(let n) = val {
    let low = max(n, Int64(start ?? .min))
    guard let end = end else { return .int(low) }
    return .int(low < Int64(end) ? low : max(Int64(end), .min + 1) - 1)
  }
  if case .double(let d) = val {
    let low = start.map { max(d, Double($0)) } ?? d
    return .double(end.map { min(low, Double($0) - 1) } ?? low)
  }
  let vlen = size(val)
  var s = start
  let e = end
  if e != nil, s == nil { s = 0 }
  guard var ss = s else { return val }
  var ee = e ?? vlen
  if ss < 0 {
    ee = vlen + ss
    if ee < 0 { ee = 0 }
    ss = 0
  } else if e != nil {
    if ee < 0 {
      ee = vlen + ee
      if ee < 0 { ee = 0 }
    } else if vlen < ee {
      ee = vlen
    }
  } else {
    ee = vlen
  }
  if vlen < ss { ss = vlen }
  if ss <= ee, ee <= vlen, ss >= 0 {
    switch val {
    case .list(let l):
      let sliced = Array(l.items[ss..<ee])
      if mutate {
        l.items = sliced
        return val
      }
      return .list(VList(sliced))
    case .string(let s):
      let utf16 = s.utf16
      let start = utf16.index(utf16.startIndex, offsetBy: ss)
      let end = utf16.index(utf16.startIndex, offsetBy: ee)
      return .string(String(utf16[start..<end]) ?? "")
    default: return val
    }
  } else {
    switch val {
    case .list(let l):
      if mutate {
        l.items = []
        return val
      }
      return .list([])
    case .string: return .string("")
    default: return val
    }
  }
}

// MARK: - pad

public func pad(_ str: Value, _ padding: Int? = nil, _ padchar: Character = " ") -> Value {
  let p = padding ?? 44
  let s = stringify(str)
  let need = abs(p) - s.count
  if need <= 0 { return .string(s) }
  let fill = String(repeating: String(padchar), count: need)
  return .string(p < 0 ? fill + s : s + fill)
}

// MARK: - strkey

public func strkey(_ key: Value) -> String {
  switch key {
  case .noval, .null: return ""
  case .string(let s): return s
  case .int(let n): return String(n)
  case .double(let d): return d.isNaN ? "" : numtext(.double(d.rounded(.down)))
  default: return ""
  }
}

// JavaScript's String(n) for a number.
func numtext(_ n: Value) -> String {
  switch n {
  case .int(let i): return String(i)
  case .double(let d):
    if d.isNaN { return "NaN" }
    if d.isInfinite { return 0 < d ? "Infinity" : "-Infinity" }
    return JSON.formatDouble(d)
  default: return ""
  }
}

// Whether two numbers stand in an order. A Double may hold two integers as
// one, so they compare as integers. False where one is no number.
func ordered(_ a: Value, _ b: Value, orEqual: Bool) -> Bool {
  if case .int(let x) = a, case .int(let y) = b { return orEqual ? x <= y : x < y }
  guard let x = a.asDouble, let y = b.asDouble else { return false }
  return orEqual ? x <= y : x < y
}

// JavaScript's Number(v) over a scalar: NaN where it holds no number.
func jsNumber(_ v: Value) -> Double {
  switch v {
  case .int(let n): return Double(n)
  case .double(let d): return d
  case .bool(let b): return b ? 1 : 0
  case .string(let s):
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return 0 }
    let r = NSRange(location: 0, length: t.utf16.count)
    if R_DECIMAL.firstMatch(in: t, range: r) != nil { return Double(t) ?? .nan }
    if R_RADIX.firstMatch(in: t, range: r) != nil { return radixNumber(t) }
    return .nan
  default: return .nan
  }
}

// The digits after a 0x, 0o or 0b, rounded once however many there are.
private func radixNumber(_ t: String) -> Double {
  let mark = t.dropFirst().prefix(1).lowercased()
  let bits = mark == "x" ? 4 : mark == "o" ? 3 : 1
  var n: UInt64 = 0
  var scale = 1.0
  for c in t.dropFirst(2) {
    let digit = UInt64(c.hexDigitValue ?? 0)
    if n < (1 << 56) {
      n = (n << bits) | digit
    } else {
      if digit != 0 { n |= 1 }
      scale *= Double(1 << bits)
    }
  }
  return Double(n) * scale
}

// MARK: - list keys

// "0", or digits with no leading zero, after a "-" when signed: the text
// JavaScript's String(n) prints for an integer, so "01", "+1", " 1", "-0" and
// "1.0" name no element.
func isListIndex(_ key: String, signed: Bool = false) -> Bool {
  var digits = Array(key.utf8)
  if signed, UInt8(ascii: "-") == digits.first {
    digits.removeFirst()
    if UInt8(ascii: "0") == digits.first { return false }
  }
  guard let first = digits.first else { return false }
  if UInt8(ascii: "0") == first { return 1 == digits.count }
  return digits.allSatisfy { UInt8(ascii: "0") <= $0 && $0 <= UInt8(ascii: "9") }
}

// The integer a list key names, read or write: an integral number, or a string
// isListIndex accepts signed. Past Int's range it saturates, so a read misses
// and a write appends or prepends, as a JavaScript number that large does.
func listKey(_ key: Value) -> Int? {
  switch key {
  case .int(let n):
    return Int(exactly: n) ?? (n < 0 ? Int.min : Int.max)
  case .double(let d):
    guard d.isFinite, d == d.rounded() else { return nil }
    return Int(exactly: d) ?? (d < 0 ? Int.min : Int.max)
  case .string(let s):
    guard isListIndex(s, signed: true) else { return nil }
    return Int(s) ?? (s.hasPrefix("-") ? Int.min : Int.max)
  default:
    return nil
  }
}

// The element a list read selects: a list key that is not negative.
func listIndex(_ key: Value) -> Int? {
  guard let i = listKey(key), 0 <= i else { return nil }
  return i
}

// MARK: - getelem

public func getelem(_ val: Value, _ key: Value, _ alt: Value = .noval) -> Value {
  guard case .list(let l) = val, var i = listKey(key) else { return alt }
  // A negative key counts from the end.
  if i < 0 { i += l.items.count }
  guard 0 <= i, i < l.items.count else { return alt }
  let v = l.items[i]
  // Group A: a null (or absent) slot counts as "no value" → alt.
  return (v.isNoval || v.isNull) ? alt : v
}

// MARK: - getprop (Group A: stored null counts as absent)

public func getprop(_ val: Value, _ key: Value, _ alt: Value = .noval) -> Value {
  switch val {
  case .list(let l):
    guard let i = listIndex(key), i < l.items.count else { return alt }
    let v = l.items[i]
    return (v.isNoval || v.isNull) ? alt : v
  case .map(let m):
    let k = strkey(key)
    if k.isEmpty { return alt }
    guard let v = m.entries[k] else { return alt }
    if v.isNoval || v.isNull { return alt }
    return v
  default:
    return alt
  }
}

// Group B: read raw stored value (including JSON null) at a slot.
public func lookup(_ val: Value, _ key: Value) -> Value {
  switch val {
  case .list(let l):
    guard let i = listIndex(key), i < l.items.count else { return .noval }
    return l.items[i]
  case .map(let m):
    let k = strkey(key)
    if k.isEmpty { return .noval }
    return m.entries[k] ?? .noval
  case .sentinel(let s):
    // Sentinels look like maps with one marker key for inject's
    // setval-of-NONE detection.
    if strkey(key) == s.marker { return .bool(true) }
    return .noval
  default:
    return .noval
  }
}

// MARK: - setprop / delprop

/// Throws a `StructError` when `val` is condensed and `key` is a valid key.
@discardableResult
public func setprop(_ val: Value, _ key: Value, _ newval: Value) throws -> Value {
  if !iskey(key) { return val }
  if iscondensed(val) { throw StructError(S_condimmutable) }
  return _setprop(val, key, newval)
}

/// Throws a `StructError` when `val` is condensed and `key` is a valid key.
@discardableResult
public func delprop(_ val: Value, _ key: Value) throws -> Value {
  if !iskey(key) { return val }
  if iscondensed(val) { throw StructError(S_condimmutable) }
  return _delprop(val, key)
}

// The library's own writes. They do not refuse a condensed node, so a write
// inside inject, transform, validate or select never throws.
@discardableResult
func _setprop(_ val: Value, _ key: Value, _ newval: Value) -> Value {
  // Sentinel handling.
  if case .sentinel(let s) = newval {
    if s === SKIP { return val }
    if s === DELETE { return _delprop(val, key) }
  }
  if newval.isNoval { return _delprop(val, key) }
  switch val {
  case .list(let l):
    guard let idx = listKey(key) else { return val }
    if idx >= 0 {
      // Set or append; an out-of-range index clamps to the end (no null gap).
      let target = min(idx, l.items.count)
      if target < l.items.count { l.items[target] = newval } else { l.items.append(newval) }
    } else {
      // A negative index prepends.
      l.items.insert(newval, at: 0)
    }
    return val
  case .map(let m):
    let k = strkey(key)
    if k.isEmpty { return val }
    m.entries[k] = newval
    return val
  default:
    return val
  }
}

@discardableResult
func _delprop(_ val: Value, _ key: Value) -> Value {
  switch val {
  case .list(let l):
    // A negative or out-of-range index is a no-op (no end-relative delete).
    if let idx = listIndex(key), idx < l.items.count { l.items.remove(at: idx) }
    return val
  case .map(let m):
    let k = strkey(key)
    if !k.isEmpty { m.entries.removeValue(forKey: k) }
    return val
  default:
    return val
  }
}

// MARK: - keysof / haskey / items / flatten / filter

public func keysof(_ v: Value) -> [String] {
  switch v {
  case .list(let l): return (0..<l.items.count).map { String($0) }
  case .map(let m): return m.entries.keys.sorted()
  default: return []
  }
}

public func haskey(_ v: Value, _ key: Value) -> Bool {
  switch v {
  case .list(let l):
    guard let i = listIndex(key), i < l.items.count else { return false }
    let v = l.items[i]
    return !(v.isNoval || v.isNull)
  case .map(let m):
    let k = strkey(key)
    guard !k.isEmpty, let v = m.entries[k] else { return false }
    return !(v.isNoval || v.isNull)
  default: return false
  }
}

public func items(_ v: Value) -> [[Value]] {
  // keysof() sorts map keys (and yields "0","1",… for lists), so items are in
  // the same order the canonical implementation produces. lookup preserves a
  // stored JSON null in the tuple.
  if !isnode(v) { return [] }
  return keysof(v).map { k in [.string(k), lookup(v, .string(k))] }
}

public func flatten(_ v: Value, _ depth: Int? = nil) -> Value {
  guard case .list(let l) = v else { return v }
  return .list(flattenDepth(l.items, depth ?? 1))
}

private func flattenDepth(_ items: [Value], _ depth: Int) -> [Value] {
  var out: [Value] = []
  for item in items {
    if depth > 0, case .list(let inner) = item {
      out.append(contentsOf: flattenDepth(inner.items, depth - 1))
    } else {
      out.append(item)
    }
  }
  return out
}

public func filter(_ v: Value, _ pred: (Value, Value) -> Bool) -> Value {
  // Canonical filter passes each [key,value] pair to the check and returns the
  // matched VALUES (not the pairs).
  var out: [Value] = []
  for pair in items(v) where pred(pair[0], pair[1]) {
    out.append(pair[1])
  }
  return .list(out)
}

// MARK: - escre / escurl / join / pathify

public func escre(_ v: Value) -> String {
  let s = (v.asString) ?? ""
  var out = ""
  for c in s {
    switch c {
    case ".", "*", "+", "?", "^", "$", "{", "}", "(", ")", "|", "[", "]", "\\":
      out.append("\\")
      out.append(c)
    default: out.append(c)
    }
  }
  return out
}

// Keeps what encodeURIComponent keeps: the unreserved set and `!*'()`.
public func escurl(_ v: Value) -> String {
  let s = (v.asString) ?? ""
  var allowed = CharacterSet.urlPathAllowed
  allowed.remove(charactersIn: "/:?#[]@$&+,;=%")
  return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

// Named `join` to match the canonical TS export. Free function, doesn't
// shadow `Array.joined(separator:)` (different signature, different name).
public func join(_ parts: Value, _ sep: String = ",", _ url: Bool = false) -> String {
  guard case .list(let l) = parts else { return "" }
  let sarr = l.items.count
  let sc: Character? = sep.count == 1 ? sep.first : nil
  // Keep only the non-empty string elements.
  var inner: [String] = []
  for it in l.items {
    if case .string(let s) = it, !s.isEmpty { inner.append(s) }
  }
  var mapped: [String] = []
  for (i, orig) in inner.enumerated() {
    var s = orig
    if let sc = sc {
      let scs = String(sc)
      if url && i == 0 {
        while s.hasSuffix(scs) { s.removeLast() }
        mapped.append(s)
        continue
      }
      if i > 0 {
        while s.hasPrefix(scs) { s.removeFirst() }
      }
      if i < sarr - 1 || !url {
        while s.hasSuffix(scs) { s.removeLast() }
      }
      s = collapseSep(s, sc, sep)
    }
    mapped.append(s)
  }
  return mapped.filter { !$0.isEmpty }.joined(separator: sep)
}

// Collapse internal runs of the separator (when bounded by non-separator chars
// on both sides) down to a single separator.
private func collapseSep(_ s: String, _ sc: Character, _ sepdef: String) -> String {
  let chars = Array(s)
  var out = ""
  var i = 0
  while i < chars.count {
    if chars[i] == sc {
      var j = i
      while j < chars.count && chars[j] == sc { j += 1 }
      let prevNon = i > 0 && chars[i - 1] != sc
      let nextNon = j < chars.count && chars[j] != sc
      if prevNon && nextNon {
        out += sepdef
      } else {
        out += String(repeating: String(sc), count: j - i)
      }
      i = j
    } else {
      out.append(chars[i])
      i += 1
    }
  }
  return out
}

public func pathify(_ v: Value, _ startin: Int? = nil, _ endin: Int? = nil) -> String {
  var path: [Value]? = nil
  switch v {
  case .list(let l): path = l.items
  case .string, .int, .double: path = [v]
  default: path = nil
  }
  let start = startin == nil ? 0 : (startin! > -1 ? startin! : 0)
  let end = endin == nil ? 0 : (endin! > -1 ? endin! : 0)

  var pathstr: String? = nil
  if let p = path, start >= 0 {
    let lo = min(start, p.count)
    let hiRaw = p.count - end
    let hi = hiRaw < lo ? lo : min(hiRaw, p.count)
    let sliced = lo < hi ? Array(p[lo..<hi]) : []
    if sliced.isEmpty {
      pathstr = "<root>"
    } else {
      // Keep only key segments; floor numbers and strip dots from strings.
      let segs = sliced.filter { iskey($0) }.map { seg -> String in
        switch seg {
        case .int(let n): return String(n)
        case .double: return strkey(seg)
        case .string(let s): return s.replacingOccurrences(of: ".", with: "")
        default: return ""
        }
      }
      pathstr = segs.joined(separator: ".")
    }
  }
  if pathstr == nil {
    let suffix = v.isNoval ? "" : (":" + stringify(v, 47))
    pathstr = "<unknown-path" + suffix + ">"
  }
  return pathstr!
}

// MARK: - jsonify / stringify

public func jsonify(_ v: Value, indent: Int = 2, offset: Int = 0) -> String {
  var str = JSON.stringify(v, indent: indent)
  if offset > 0 {
    // Left-offset the entire indented JSON so it aligns with surrounding code
    // indented by `offset`; the first brace stays on the assignment line.
    var lines = str.components(separatedBy: "\n")
    if !lines.isEmpty { lines.removeFirst() }
    let pad = String(repeating: " ", count: offset)
    str = "{\n" + lines.map { pad + $0 }.joined(separator: "\n")
  }
  return str
}

// Human-friendly stringification — sorts map keys alphabetically and
// strips double-quotes (matches canonical TS stringify).
public func stringify(_ v: Value, _ maxlen: Int? = nil) -> String {
  var s: String
  switch v {
  case .noval: s = ""
  case .null: s = "null"
  case .bool(let b): s = b ? "true" : "false"
  case .int(let n): s = String(n)
  case .double(let d): s = JSON.formatDouble(d)
  case .string(let str): s = str
  case .sentinel(let sen): s = sen.marker
  case .function, .native: s = "<function>"
  case .list, .map:
    s = emitSorted(v)
    s = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 != "\"" }))
  }
  if let m = maxlen, m > 0, s.count > m {
    if m < 3 {
      s = String(s.prefix(m))
    } else {
      s = String(s.prefix(m - 3)) + "..."
    }
  }
  return s
}

private func emitSorted(_ v: Value) -> String {
  // Append into a single buffer instead of concatenating/joining a fresh
  // string at every level (which re-copied the whole subtree per ancestor —
  // O(n * depth)). Output is byte-identical; this is O(n).
  var out = ""
  emitSortedInto(v, &out)
  return out
}

private func emitSortedInto(_ v: Value, _ out: inout String) {
  switch v {
  case .list(let l):
    if l.items.isEmpty { out += "[]"; return }
    out += "["
    for (i, item) in l.items.enumerated() {
      if i > 0 { out += "," }
      emitSortedInto(item, &out)
    }
    out += "]"
  case .map(let m):
    if m.entries.isEmpty { out += "{}"; return }
    out += "{"
    for (i, k) in m.entries.keys.sorted().enumerated() {
      if i > 0 { out += "," }
      out += JSON.quotedKey(k)
      out += ":"
      emitSortedInto(m.entries[k]!, &out)
    }
    out += "}"
  case .noval, .null: out += "null"
  case .bool(let b): out += b ? "true" : "false"
  case .int(let n): out += String(n)
  case .double(let d): out += JSON.formatDouble(d)
  case .string(let s): out += JSON.quotedKey(s)
  case .sentinel(let s): out += "\"" + s.marker + "\""
  case .function, .native: out += "\"<function>\""
  }
}

// MARK: - clone

public func clone(_ v: Value) -> Value {
  var seen: [ObjectIdentifier: Value] = [:]
  return cloneInner(v, &seen)
}

private func cloneInner(_ v: Value, _ seen: inout [ObjectIdentifier: Value]) -> Value {
  switch v {
  case .list(let l):
    let id = ObjectIdentifier(l)
    if let c = seen[id] { return c }
    let nl = VList()
    let nv: Value = .list(nl)
    seen[id] = nv
    for item in l.items { nl.items.append(cloneInner(item, &seen)) }
    return nv
  case .map(let m):
    let id = ObjectIdentifier(m)
    if let c = seen[id] { return c }
    let nm = VMap()
    let nv: Value = .map(nm)
    seen[id] = nv
    for (k, item) in m.entries { nm.entries[k] = cloneInner(item, &seen) }
    return nv
  default: return v
  }
}

// MARK: - quotedKey helper exposed for stringify

extension JSON {
  internal static func quotedKey(_ s: String) -> String { quoted(s) }

  // Canonical's numbers are JS numbers and their text is ECMA-262's
  // Number::toString, which is NOT `Double.description`. Both pick the same
  // SHORTEST round-tripping digits - "%.17g" printed 4.4 as 4.4000000000000004,
  // and `validate/basic` asserts "Expected integer, but found decimal: 4.4."
  // verbatim - but they place the decimal point differently. Swift goes
  // exponential from 1e16 and pads the exponent to two digits, so 1e16 printed
  // as "1e+16" where JS gives "10000000000000000", 1e-6 as "1e-06" where JS
  // gives "0.000001", and 1e-7 as "1e-07" where JS gives "1e-7". So take the
  // digits from `description` and re-place the point by ECMA's rules.
  public static func formatDouble(_ d: Double) -> String {
    if d.isNaN || d.isInfinite { return "null" }
    if d == d.rounded() && abs(d) < 1e16 {
      return String(Int64(d))
    }

    // `description` is "-?<digits>(.<digits>)?(e[+-]<digits>)?".
    var rep = d.description
    var sign = ""
    if rep.hasPrefix("-") {
      sign = "-"
      rep.removeFirst()
    }
    var exp = 0
    if let epos = rep.firstIndex(where: { "eE".contains($0) }) {
      exp = Int(rep[rep.index(after: epos)...]) ?? 0
      rep = String(rep[..<epos])
    }
    var digits: String
    var point: Int
    if let dot = rep.firstIndex(of: ".") {
      point = rep.distance(from: rep.startIndex, to: dot)
      digits = String(rep[..<dot]) + String(rep[rep.index(after: dot)...])
    } else {
      point = rep.count
      digits = rep
    }

    // ECMA-262 Number::toString names `s`, `k` and `n`: `s` is the digits with
    // no leading or trailing zero, `k` its length, and `s * 10^(n-k)` the value.
    var n = point + exp
    while digits.hasPrefix("0") {
      digits.removeFirst()
      n -= 1
    }
    while digits.hasSuffix("0") { digits.removeLast() }
    let k = digits.count
    if 0 == k { return "0" }

    // Integral, point past the last digit: pad with zeros.
    if k <= n && n <= 21 {
      return sign + digits + String(repeating: "0", count: n - k)
    }
    // Point falls inside the digits.
    if 0 < n && n <= 21 {
      let cut = digits.index(digits.startIndex, offsetBy: n)
      return sign + String(digits[..<cut]) + "." + String(digits[cut...])
    }
    // Point falls just left of them: "0." and up to five leading zeros.
    if -6 < n && n <= 0 {
      return sign + "0." + String(repeating: "0", count: -n) + digits
    }
    // Exponential, and the exponent carries no leading zero.
    let esign = (n - 1) < 0 ? "-" : "+"
    let emag = String(abs(n - 1))
    if 1 == k {
      return sign + digits + "e" + esign + emag
    }
    let head = digits.index(after: digits.startIndex)
    return sign + String(digits[..<head]) + "." + String(digits[head...]) + "e" + esign + emag
  }
}
