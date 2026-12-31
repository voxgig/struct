// inject — recursive descent that resolves backtick references and
// command-table injectors. The three-phase key processing
// (M_KEYPRE → M_VAL → M_KEYPOST) is canonical: command handlers can
// rewrite the parent map mid-iteration via `setval`, and `keyI = -1`
// causes the outer loop to re-process the same slot with the new value.

import Foundation

// MARK: - Default handler

public func _injecthandler(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let isCmd: Bool = {
    guard case .function = val else { return false }
    return ref.isEmpty || ref.hasPrefix(S_DS)
  }()
  if isCmd {
    guard case .function(let fn) = val else { return val }
    return fn(inj, val, ref, store)
  }
  if inj.mode == M_VAL && inj.full {
    inj.setval(val)
  }
  return val
}

// R_INJECTION_FULL backtracks quadratically on an unclosed string, so it runs
// only where it matches: the second backtick is the last character.
func _injectfull(_ s: String) -> NSTextCheckingResult? {
  let u = s.utf16
  let bt = UInt16(UInt8(ascii: "`"))
  guard 1 < u.count, bt == u.first, u.index(before: u.endIndex) == u.dropFirst().firstIndex(of: bt)
  else { return nil }
  let r = NSRange(location: 0, length: u.count)
  guard let m = R_INJECTION_FULL.firstMatch(in: s, range: r), m.range == r else { return nil }
  return m
}

// MARK: - _injectstr — full or partial backtick injection

public func _injectstr(_ raw: String, _ store: Value, _ inj: Injection?) -> Value {
  if raw.isEmpty { return .string("") }
  let nsRaw = raw as NSString
  // Full pattern: ^`($NAME|[^`]*)[0-9]*`$
  if let m = _injectfull(raw) {
    var pathref = nsRaw.substring(with: m.range(at: 1))
    if pathref.count > 3 {
      pathref =
        pathref
        .replacingOccurrences(of: "$BT", with: "`")
        .replacingOccurrences(of: "$DS", with: "$")
    }
    inj?.full = true
    return getpath(store, .string(pathref), inj)
  }
  if !raw.contains("`") { return .string(raw) }
  inj?.full = false
  // Partial: replace each `...` segment.
  var out = ""
  var idx = raw.startIndex
  while idx < raw.endIndex {
    if raw[idx] == "`" {
      if let close = raw.range(of: "`", range: raw.index(after: idx)..<raw.endIndex) {
        var ref = String(raw[raw.index(after: idx)..<close.lowerBound])
        if ref.count > 3 {
          ref =
            ref
            .replacingOccurrences(of: "$BT", with: "`")
            .replacingOccurrences(of: "$DS", with: "$")
        }
        inj?.full = false
        let found = getpath(store, .string(ref), inj)
        switch found {
        case .noval: break
        case .null: out += "null"
        case .string(let s): out += s
        case .bool(let b): out += b ? "true" : "false"
        case .int(let n): out += String(n)
        case .double(let d): out += JSON.formatDouble(d)
        // A node interpolated into a string uses compact JSON (canonical TS
        // uses JSON.stringify(found), not the pretty default jsonify).
        case .list, .map: out += jsonify(found, indent: 0)
        case .function, .native: out += "<function>"
        case .sentinel(let s): out += s.marker
        }
        idx = raw.index(after: close.lowerBound)
        continue
      }
    }
    out.append(raw[idx])
    idx = raw.index(after: idx)
  }
  // Run a final handler pass over the partial result.
  if let inj = inj {
    inj.full = true
    let res = inj.handler(inj, .string(out), raw, store)
    return res
  }
  return .string(out)
}

// MARK: - Top-level inject

@discardableResult
public func inject(_ val: Value, _ store: Value, _ injdef: Injection? = nil) -> Value {
  let inj: Injection
  let rootInit = injdef == nil || injdef!.mode == 0
  if rootInit {
    // Virtual parent holder.
    let vp = VMap()
    vp.entries[S_DTOP] = val
    let root = Injection(val: val, parent: .map(vp))
    root.mode = M_VAL
    root.dparent = store
    // Wire $ERRS from store if present.
    if case .map(let sm) = store, let errs = sm.entries[S_DERRS], case .list(let el) = errs {
      root.errs = el
    }
    root.meta.entries["__d"] = .int(0)
    // Carry over caller-supplied options from injdef. Canonical carries
    // modify, extra, meta AND handler; this port dropped `handler`, so
    // `validate`'s `_validatehandler` never ran and the meta-path exact form
    // (`\`q0$=x1\``) silently fell through to ordinary literal validation.
    // `validate/special#19` is the entry that notices.
    if let idef = injdef {
      if let m = idef.modify { root.modify = m }
      if !idef.extra.isNoval { root.extra = idef.extra }
      if !idef.meta.entries.isEmpty { root.meta = idef.meta }
      if !idef.errs.items.isEmpty { root.errs = idef.errs }
      root.handler = idef.handler
      // Caller-provided meta/errs override above.
    }
    inj = root
  } else {
    inj = injdef!
  }
  _ = inj.descend()
  inj.named = false
  var out = val
  if isnode(val) {
    var nodekeys: [String] = []
    if case .map(let m) = val {
      // Plain keys first, then command keys, each in alphabetical order.
      let allSorted = m.entries.keys.sorted()
      let plain = allSorted.filter { !$0.contains("`$") }
      let cmd = allSorted.filter { $0.contains("`$") }
      nodekeys = plain + cmd
      inj.named = !plain.isEmpty
    } else if case .list(let l) = val {
      nodekeys = (0..<l.items.count).map { String($0) }
    }
    var nkI = 0
    while nkI < nodekeys.count {
      let childinj = inj.child(nkI, nodekeys)
      let nodekey = childinj.key
      childinj.mode = M_KEYPRE
      let prekey = _injectstr(nodekey, store, childinj)
      nkI = childinj.keyI
      nodekeys = childinj.keys
      if !prekey.isNoval {
        childinj.val = getprop(val, prekey)
        childinj.mode = M_VAL
        inject(childinj.val, store, childinj)
        nkI = childinj.keyI
        nodekeys = childinj.keys
        childinj.mode = M_KEYPOST
        _ = _injectstr(nodekey, store, childinj)
        nkI = childinj.keyI
        nodekeys = childinj.keys
      }
      nkI += 1
    }
    if case .list(let l) = val {
      l.items.removeAll { item in
        if case .sentinel(let sn) = item { return sn === SKIP }
        return false
      }
    }
  } else if case .string(let s) = val {
    inj.mode = M_VAL
    out = _injectstr(s, store, inj)
    let isSkip: Bool = {
      if case .sentinel(let sn) = out { return sn === SKIP }
      return false
    }()
    if !isSkip {
      inj.setval(out)
    }
  }
  // Modify hook (runs after injection).
  if let mod = inj.modify {
    let isSkip: Bool = {
      if case .sentinel(let sn) = out { return sn === SKIP }
      return false
    }()
    if !isSkip {
      let mkey = inj.key
      let mparent = inj.parent
      let mval = getprop(mparent, .string(mkey))
      let hole: Bool = {
        if case .sentinel(let sn) = mval { return sn === SKIP }
        return false
      }()
      mod(hole ? .noval : mval, .string(mkey), mparent, inj, store)
    }
  }
  inj.val = out
  return lookup(inj.parent, .string(S_DTOP))
}

// MARK: - Helpers for transform / validate / select commands

public func checkPlacement(_ modes: Int, _ name: String, _ parentTypes: Int, _ inj: Injection)
  -> Bool
{
  if (modes & inj.mode) == 0 {
    // Canonical's wording (StructUtility.ts checkPlacement): the PLACEMENT
    // names, in [KEYPRE, KEYPOST, VAL] order, and a trailing period. The old
    // message used MODENAME ("key:pre", "val"), listed the modes in a
    // different order and dropped the period - `transform/apply` asserts the
    // text verbatim.
    let allowed = [M_KEYPRE, M_KEYPOST, M_VAL]
      .filter { (modes & $0) != 0 }
      .compactMap { PLACEMENT[$0] }
      .joined(separator: ",")
    inj.errs.items.append(
      .string(
        "$\(name): invalid placement as " + (PLACEMENT[inj.mode] ?? "?") + ", expected: "
          + allowed + "."))
    return false
  }
  if parentTypes != 0 {
    let ptype = typify(inj.parent)
    if (parentTypes & ptype) == 0 {
      inj.errs.items.append(
        .string(
          "$\(name): invalid placement in parent " + typename(ptype) + ", expected: "
            + typename(parentTypes) + "."))
      return false
    }
  }
  return true
}

public func injectorArgs(_ types: [Int], _ args: Value) -> (Value, [Value]) {
  var given: [Value] = []
  if case .list(let l) = args { given = l.items }
  var out: [Value] = []
  for i in 0..<types.count {
    let expected = types[i]
    let arg = i < given.count ? given[i] : Value.noval
    let atype = typify(arg)
    if expected != T_any && (expected & atype) == 0 {
      // Canonical's exact wording (StructUtility.ts injectorArgs): the value,
      // its type, its ONE-BASED position, and the type expected. The corpus
      // asserts it verbatim in `transform/apply`; the old message named a
      // zero-based index and dropped the value entirely.
      return (
        .string(
          "invalid argument: " + stringify(arg, 22) + " (" + typename(atype)
            + " at position " + String(1 + i) + ") is not of type: "
            + typename(expected) + "."),
        given
      )
    }
    out.append(arg)
  }
  return (.noval, out)
}

public func injectChild(_ child: Value, _ store: Value, _ inj: Injection) -> Injection {
  var cinj = inj
  if let prior = inj.prior {
    if let prior2 = prior.prior {
      cinj = prior2.child(prior.keyI, prior.keys)
      cinj.val = child
      _setprop(cinj.parent, .string(prior.key), child)
    } else {
      cinj = prior.child(inj.keyI, inj.keys)
      cinj.val = child
      _setprop(cinj.parent, .string(inj.key), child)
    }
  }
  inject(child, store, cinj)
  return cinj
}

// MARK: - Builder helpers (jm / jt)
//
// `jm` takes alternating key/value args (Swift variadics can't carry a
// tuple type without ambiguity at the call site). It accepts a key, a
// value, then any number of additional (key, value) tuples for further
// pairs. Use `jmd` to pass a Dictionary or OrderedDictionary literal.

public func jm(_ k1: String, _ v1: Value, _ pairs: (String, Value)...) -> Value {
  let m = VMap()
  m.entries[k1] = v1
  for (k, v) in pairs { m.entries[k] = v }
  return .map(m)
}

public func jmd(_ entries: OrderedDictionary<String, Value>) -> Value {
  return .map(VMap(entries))
}

public func jt(_ items: Value...) -> Value {
  return .list(VList(items))
}
