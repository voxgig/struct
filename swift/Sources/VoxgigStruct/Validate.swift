// Validate checkers — 26 injectors plus the top-level `validate`
// driver, the `_validation` modify hook, and the validate-mode
// `_validatehandler`. Mirrors canonical TS `validate*`.

import Foundation

// MARK: - Error formatter

private func invalidTypeMsg(
  _ path: [String], _ needtype: String, _ vt: Int, _ v: Value, _ whence: String
) -> String {
  // Canonical: `null == v ? 'no value' : stringify(v)`. In JS `null == v` is
  // true for BOTH undefined and null, so a null value also reads "no value" -
  // this port tested only for absent, and `validate/invalid#0` (`data: null`
  // against `$STRING`) is the entry that notices.
  let novalue = v.isNoval || v.isNull
  let vs = novalue ? "no value" : stringify(v)
  let field =
    path.count > 1
    ? "field " + pathify(.list(VList(path.map { Value.string($0) })), 1) + " to be " : ""
  let extra = novalue ? "" : typename(vt) + S_VIZ
  return "Expected " + field + needtype + ", but found " + extra + vs + "."
}

// MARK: - validate_STRING / TYPE / ANY

public func validate_STRING(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value
{
  let out = lookup(inj.dparent, .string(inj.key))
  let t = typify(out)
  if (t & T_string) == 0 {
    inj.errs.items.append(.string(invalidTypeMsg(inj.path, S_string, t, out, "V1010")))
    return out
  }
  if case .string(let s) = out, s.isEmpty {
    inj.errs.items.append(
      .string("Empty string at " + pathify(.list(VList(inj.path.map { Value.string($0) })), 1)))
    return out
  }
  return out
}

private let TNAME_TO_BIT: [String: Int] = [
  S_nil: T_noval,
  S_boolean: T_boolean,
  S_decimal: T_decimal,
  S_integer: T_integer,
  S_number: T_integer | T_decimal | T_number,
  S_string: T_string,
  S_function: T_function,
  S_symbol: T_symbol,
  S_null: T_null,
  S_list: T_list,
  S_map: T_map,
  S_instance: T_instance,
  S_scalar: T_scalar,
  S_node: T_node,
  S_any: T_any,
]

public func validate_TYPE(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let tname = String(ref.dropFirst()).lowercased()

  // $NIL is absent or null.
  let typev = (TNAME_TO_BIT[tname] ?? 0) | (S_nil == tname ? T_null : 0)
  let out = lookup(inj.dparent, .string(inj.key))
  let t = typify(out)
  if (t & typev) == 0 {
    inj.errs.items.append(.string(invalidTypeMsg(inj.path, tname, t, out, "V1001")))
    return out
  }
  return out
}

public func validate_ANY(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  return lookup(inj.dparent, .string(inj.key))
}

// MARK: - validate_CHILD

public func validate_CHILD(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let mode = inj.mode
  let key = inj.key
  let parent = inj.parent
  let path = inj.path
  if mode == M_KEYPRE {
    let childtm = getprop(parent, .string(key))
    let pkey = path.count >= 2 ? path[path.count - 2] : ""
    var tval = getprop(inj.dparent, .string(pkey))
    if tval.isNoval {
      tval = .map(VMap())
    } else if !tval.isMap {
      // _validation reports the mismatch, once.
      return .noval
    }
    let ckeys = _ownkeys(inj, tval)
    for ck in ckeys {
      _setprop(parent, .string(ck), clone(childtm))
      inj.keys.append(ck)
    }
    inj.setval(.noval)
    return .noval
  }
  if mode == M_VAL {
    if !parent.isList {
      inj.errs.items.append(.string("Invalid $CHILD as value"))
      return .noval
    }
    let childtm = lookup(parent, .int(1))
    if inj.dparent.isNoval {
      slice(parent, 0, 0, mutate: true)
      return .noval
    }
    if !inj.dparent.isList {
      inj.keyI = size(parent)
      return inj.dparent
    }
    if case .list(let dl) = inj.dparent {
      for i in 0..<dl.items.count {
        _setprop(parent, .int(Int64(i)), clone(childtm))
      }
      slice(parent, 0, dl.items.count, mutate: true)

      // NOTE: modifying inj! This extends the child value loop in inject
      // to cover every cloned child (the loop re-reads `childinj.keys`
      // after each phase). Canonical's counting `for` is a no-op when the
      // data list is shorter than the template keys; a Swift `a..<b`
      // range would trap there, so use `while`.
      var ckeyI = inj.keys.count
      while ckeyI < size(parent) {
        inj.keys.append(strkey(.int(Int64(ckeyI))))
        ckeyI += 1
      }

      // Restart the child value loop at the first element (the loop
      // increments keyI on resume) so that the first element is also
      // validated against the child template.
      inj.keyI = -1

      // SKIP leaves the cloned child template in place at the first
      // element so the resumed loop can validate it.
      return .sentinel(SKIP)
    }
  }
  return .noval
}

// MARK: - validate_REST

// The members a spec does not name: the map form is a key, the list form a
// tuple's last item. Each places clones of its spec for the loop to check.
public func validate_REST(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let mode = inj.mode
  let parent = inj.parent
  let path = inj.path

  if mode == M_KEYPRE {
    let resttm = lookup(parent, .string(inj.key))
    let pkey = path.count >= 2 ? path[path.count - 2] : ""
    let tval = getprop(inj.dparent, .string(pkey))

    if tval.isMap {
      for ckey in _ownkeys(inj, tval) where !inj.keys.contains(ckey) {
        _setprop(parent, .string(ckey), clone(resttm))
        inj.keys.append(ckey)
      }
    }

    inj.setval(.noval)
    return .noval
  }

  guard mode == M_VAL, let prior = inj.prior, prior.parent.isList, inj.keyI == 0 else {
    inj.errs.items.append(
      .string(_restmsg(Array(path.dropFirst()), " must be the last element of an array.")))
    return .noval
  }

  inj.keyI = inj.keys.count
  prior.modify = nil

  let tuple = prior.parent
  let slot = listIndex(.string(prior.key)) ?? -1
  let dlist = prior.dparent
  let numitems = dlist.isList ? size(dlist) : 0

  if numitems <= slot {
    inj.setval(.noval, ancestor: 2)
    return .sentinel(SKIP)
  }

  let itemtm = lookup(parent, .int(1))
  var i = slot
  while i < numitems {
    _setprop(tuple, .int(Int64(i)), clone(itemtm))
    i += 1
  }
  var ki = prior.keys.count
  while ki < numitems {
    prior.keys.append(strkey(.int(Int64(ki))))
    ki += 1
  }

  prior.keyI -= 1
  return .sentinel(SKIP)
}

private func _restmsg(_ path: [String], _ problem: String) -> String {
  return "The $REST validator at field "
    + pathify(.list(VList(path.map { Value.string($0) }))) + problem
}

// MARK: - validate_EXACT

public func validate_EXACT(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let mode = inj.mode
  let parent = inj.parent
  let key = inj.key
  let keyI = inj.keyI
  if mode == M_VAL {
    if !parent.isList || keyI != 0 {
      inj.errs.items.append(
        .string(
          "The $EXACT validator at field "
            + pathify(.list(VList(inj.path.map { Value.string($0) })), 1, 1)
            + " must be the first element of an array."))
      return .noval
    }
    let cval = _slotval(inj)
    inj.keyI = inj.keys.count

    // Replace [$EXACT, ...] with the data value; SKIP keeps inject off the
    // detached list.
    inj.setval(cval, ancestor: 2)

    if !inj.path.isEmpty { inj.path = Array(inj.path.dropLast()) }
    guard case .list(let tl) = slice(parent, 1) else { return .sentinel(SKIP) }
    if tl.items.isEmpty {
      inj.errs.items.append(
        .string(
          "The $EXACT validator at field "
            + pathify(.list(VList(inj.path.map { Value.string($0) })), 1, 1)
            + " must have at least one argument."))
      return .sentinel(SKIP)
    }
    for tval in tl.items {
      if _deepequal(tval, cval) { return .sentinel(SKIP) }
    }
    inj.errs.items.append(
      .string(
        invalidTypeMsg(
          inj.path,
          (inj.path.count > 1 ? "" : "value ") + "exactly equal to "
            + (tl.items.count == 1 ? "" : "one of ") + _valdesc(tl.items),
          typify(cval), cval, "V0110")))
    return .sentinel(SKIP)
  }
  _delprop(parent, .string(key))
  return .noval
}

// MARK: - validate_NOF / validate_ALL

// Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
// count is an integer, or a map holding min, max or both.
public func validate_NOF(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  return _validatecount(inj, store, "$NOF", true)
}

// Every spec admits the value: ['`$ALL`', spec, ...].
public func validate_ALL(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  return _validatecount(inj, store, "$ALL", false)
}

// The counting list directives. Without a count, every spec has to admit.
private func _validatecount(
  _ inj: Injection, _ store: Value, _ name: String, _ counted: Bool
) -> Value {
  let parent = inj.parent
  if inj.mode != M_VAL { return .noval }

  if !parent.isList || inj.keyI != 0 {
    inj.errs.items.append(
      .string(
        "The " + name + " validator at field "
          + pathify(.list(VList(inj.path.map { Value.string($0) })), 1, 1)
          + " must be the first element of an array."))
    return .noval
  }

  let cval = _slotval(inj)
  inj.keyI = inj.keys.count

  // Replace the directive's list with the data value. Each return is SKIP, so
  // that inject leaves the detached list alone and validates nothing in it.
  inj.setval(cval, ancestor: 2)

  if !inj.path.isEmpty { inj.path = Array(inj.path.dropLast()) }

  let count = counted ? lookup(parent, .int(1)) : Value.noval
  guard case .list(let tl) = slice(parent, counted ? 2 : 1) else { return .sentinel(SKIP) }
  let tvals = tl.items
  let field =
    "The " + name + " validator at field "
    + pathify(.list(VList(inj.path.map { Value.string($0) })), 1)

  if tvals.isEmpty {
    inj.errs.items.append(
      .string(
        field + (counted ? " must have a count and" : " must have") + " at least one argument."))
    return .sentinel(SKIP)
  }

  var lo = tvals.count
  var hi = tvals.count
  var countdesc: String? = "all"
  if counted { (lo, hi, countdesc) = _nofcount(count, tvals.count) }

  guard let words = countdesc else {
    inj.errs.items.append(.string(field + " has an invalid count: " + stringify(count) + "."))
    return .sentinel(SKIP)
  }

  var admitted = 0
  for tI in 0..<tvals.count {
    let left = tvals.count - tI

    // Stop once the specs left cannot change the verdict.
    if hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi) {
      break
    }

    if _admits(cval, tvals[tI], inj, store) {
      admitted += 1
    }
  }

  if admitted < lo || hi < admitted {
    inj.errs.items.append(
      .string(
        invalidTypeMsg(inj.path, words + " of " + _valdesc(tvals), typify(cval), cval, "V0310")))
  }

  return .sentinel(SKIP)
}

// MARK: - validate_LEN / validate_RANGE / validate_LIKE

// The value's length is within a bound: ['`$LEN`', bound, spec?], where the
// bound is as for a $NOF count. A string's length is in code points.
public func validate_LEN(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  return _validatebound(inj, store, "$LEN")
}

// The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
// bound holds min or gt, max or lt, or one of each.
public func validate_RANGE(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  return _validatebound(inj, store, "$RANGE")
}

public func validate_LIKE(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  return _validatebound(inj, store, "$LIKE")
}

// The bounding list directives: a bound or pattern, then at most one spec that
// also admits.
private func _validatebound(_ inj: Injection, _ store: Value, _ name: String) -> Value {
  let parent = inj.parent
  if inj.mode != M_VAL { return .noval }

  if !parent.isList || inj.keyI != 0 {
    inj.errs.items.append(
      .string(
        "The " + name + " validator at field "
          + pathify(.list(VList(inj.path.map { Value.string($0) })), 1, 1)
          + " must be the first element of an array."))
    return .noval
  }

  let cval = _slotval(inj)
  inj.keyI = inj.keys.count

  // As for the counting directives: SKIP keeps inject off the detached list.
  inj.setval(cval, ancestor: 2)

  if !inj.path.isEmpty { inj.path = Array(inj.path.dropLast()) }

  let field =
    "The " + name + " validator at field "
    + pathify(.list(VList(inj.path.map { Value.string($0) })), 1)
  let nargs = size(parent) - 1
  let islen = "$LEN" == name
  let islike = "$LIKE" == name
  let argname = islike ? "pattern" : "bound"

  if nargs < 1 || 2 < nargs {
    inj.errs.items.append(.string(field + " must have a " + argname + " and at most one spec."))
    return .sentinel(SKIP)
  }

  let bound = lookup(parent, .int(1))
  let like = islike ? _likere(bound) : nil
  let likedesc: String? = nil == like ? nil : "like /" + (bound.asString ?? "") + "/"
  let (lo, hi, desc) = islen ? _lenbound(bound) : (0, 0, islike ? likedesc : _rangedesc(bound))

  guard let words = desc else {
    inj.errs.items.append(
      .string(field + " has an invalid " + argname + ": " + stringify(bound) + "."))
    return .sentinel(SKIP)
  }

  let ctype = typify(cval)
  let spec = lookup(parent, .int(2))

  if 2 == nargs && !_admits(cval, spec, inj, store) {
    inj.errs.items.append(
      .string(invalidTypeMsg(inj.path, _valdesc([spec]), ctype, cval, "V0410")))
    return .sentinel(SKIP)
  }

  if 0 == ((islen ? T_string | T_list | T_map : islike ? T_string : T_number) & ctype) {
    let needtype = islen ? "string, list or map" : islike ? S_string : S_number
    inj.errs.items.append(.string(invalidTypeMsg(inj.path, needtype, ctype, cval, "V0420")))
    return .sentinel(SKIP)
  }

  let len =
    islen
    ? (cval.asString?.unicodeScalars.count
      ?? (ismap(cval) ? _ownkeys(inj, cval).count : size(cval))) : 0
  let inbound =
    islen
    ? lo <= len && (-1 == hi || len <= hi)
    : islike ? re_test(bound, cval.asString ?? "") : _inrange(bound, cval)

  if !inbound {
    let needtype = (inj.path.count > 1 ? "" : "value ") + words
    inj.errs.items.append(.string(invalidTypeMsg(inj.path, needtype, ctype, cval, "V0430")))
  }

  return .sentinel(SKIP)
}

// The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
// which are nil when the bound is invalid.
private func _lenbound(_ bound: Value) -> (Int, Int, String?) {
  let (lo, hi, countdesc) = _nofcount(bound, -1)
  if nil == countdesc { return (0, 0, nil) }

  let desc: String
  if lo == hi {
    desc = String(lo)
  } else if -1 == hi {
    desc = "at least " + String(lo)
  } else if 0 == lo {
    desc = "at most " + String(hi)
  } else {
    desc = String(lo) + " to " + String(hi)
  }

  return (lo, hi, "of length " + desc)
}

// A $LIKE pattern compiled by the port's own regex engine; nil unless it compiles.
private func _likere(_ pattern: Value) -> NSRegularExpression? {
  guard case .string(let source) = pattern else { return nil }
  return re_compile(source)
}

// The words for a $RANGE bound, which are nil when the bound is invalid.
private func _rangedesc(_ bound: Value) -> String? {
  if !ismap(bound) { return nil }

  let min = lookup(bound, .string("min"))
  let max = lookup(bound, .string("max"))
  let gt = lookup(bound, .string("gt"))
  let lt = lookup(bound, .string("lt"))
  let lower = (min.isNoval ? gt : min).asDouble
  let upper = (max.isNoval ? lt : max).asDouble
  let numkeys = [min, max, gt, lt].filter { !$0.isNoval }.count
  func isnum(_ n: Value) -> Bool { n.isNoval || 0 < (T_number & typify(n)) }

  let valid =
    0 < numkeys && size(bound) == numkeys
    && (min.isNoval || gt.isNoval) && (max.isNoval || lt.isNoval)
    && isnum(min) && isnum(max) && isnum(gt) && isnum(lt)
    && (nil == lower || nil == upper || lower! <= upper!)

  if !valid { return nil }

  var words: [String] = []
  if !min.isNoval {
    words.append("at least " + stringify(min))
  } else if !gt.isNoval {
    words.append("greater than " + stringify(gt))
  }
  if !max.isNoval {
    words.append("at most " + stringify(max))
  } else if !lt.isNoval {
    words.append("less than " + stringify(lt))
  }

  return words.joined(separator: " and ")
}

// A number within a valid $RANGE bound.
private func _inrange(_ bound: Value, _ val: Value) -> Bool {
  let min = lookup(bound, .string("min"))
  let max = lookup(bound, .string("max"))
  let gt = lookup(bound, .string("gt"))
  let lt = lookup(bound, .string("lt"))
  return (nil == min.asDouble || ordered(min, val, orEqual: true))
    && (nil == max.asDouble || ordered(val, max, orEqual: true))
    && (nil == gt.asDouble || ordered(gt, val, orEqual: false))
    && (nil == lt.asDouble || ordered(val, lt, orEqual: false))
}

// MARK: - validate_KEYS / MATCH / DEFS

// Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
public func validate_KEYS(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let path = inj.path

  if inj.mode != M_KEYPRE {
    inj.errs.items.append(.string(_keyonlymsg("$KEYS", path)))
    return .noval
  }

  let keyspec = lookup(inj.parent, .string(inj.key))
  let pkey = path.count >= 2 ? path[path.count - 2] : ""
  let tval = getprop(inj.dparent, .string(pkey))

  if tval.isMap {
    for ckey in _ownkeys(inj, tval) where !_admits(.string(ckey), keyspec, inj, store) {
      inj.errs.items.append(
        .string(
          "Expected key " + ckey + " at field " + pathify(_pathlist(path), 1, 1) + " to match "
            + _specdesc(keyspec) + "."))
    }
  }

  inj.setval(.noval)
  return .noval
}

// The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
// Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
public func validate_MATCH(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let parent = inj.parent
  let path = inj.path

  if inj.mode != M_KEYPRE {
    inj.errs.items.append(.string(_keyonlymsg("$MATCH", path)))
    return .noval
  }

  let matchtm = lookup(parent, .string(inj.key))
  let pkey = path.count >= 2 ? path[path.count - 2] : ""
  let tval = getprop(inj.dparent, .string(pkey))
  let field = "The $MATCH validator at field " + pathify(_pathlist(path), 1, 1)

  inj.setval(.noval)

  // Patterns name keys, so the map is closed even when they find none.
  inj.prior?.named = true

  if !matchtm.isMap {
    inj.errs.items.append(.string(field + " must be a map of patterns."))
    return .noval
  }

  let pats = keysof(matchtm)
  var likes: [NSRegularExpression] = []
  for pat in pats {
    guard let like = _likere(.string(pat)) else {
      inj.errs.items.append(.string(field + " has an invalid pattern: " + pat + "."))
      return .noval
    }
    likes.append(like)
  }

  if tval.isMap {
    for ckey in _ownkeys(inj, tval) where !inj.keys.contains(ckey) {
      let crange = NSRange(location: 0, length: (ckey as NSString).length)
      var found: [Value] = []
      for pI in 0..<pats.count where nil != likes[pI].firstMatch(in: ckey, range: crange) {
        found.append(clone(lookup(matchtm, .string(pats[pI]))))
      }

      if !found.isEmpty {
        _setprop(
          parent, .string(ckey), 1 == found.count ? found[0] : .list([.string("`$ALL`")] + found))
        inj.keys.append(ckey)
      }
    }
  }

  return .noval
}

// Definitions a $REF can name, which the data is never matched against:
// { '`$DEFS`': { name: spec, ... } }.
public func validate_DEFS(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  if inj.mode != M_KEYPRE {
    inj.errs.items.append(.string(_keyonlymsg("$DEFS", inj.path)))
    return .noval
  }

  inj.setval(.noval)
  return .noval
}

private func _keyonlymsg(_ name: String, _ path: [String]) -> String {
  return "The " + name + " validator at field " + pathify(_pathlist(path), 1)
    + " must be a key of a map."
}

private func _pathlist(_ path: [String]) -> Value {
  return .list(VList(path.map { Value.string($0) }))
}

// A spec as an error message shows it.
private func _specdesc(_ spec: Value) -> String {
  return _valdesc([spec])
}

// MARK: - validate_CONTAINS / UNIQUE

// The number of a list's items that a spec admits is within a count:
// ['`$CONTAINS`', count, spec], where the count is as for $NOF.
public func validate_CONTAINS(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value)
  -> Value
{
  return _validateitems(inj, store, "$CONTAINS")
}

// No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
// its map items hold equal values there: ['`$UNIQUE`', key].
public func validate_UNIQUE(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value
{
  return _validateitems(inj, store, "$UNIQUE")
}

// The list directives that read a list's items.
private func _validateitems(_ inj: Injection, _ store: Value, _ name: String) -> Value {
  let parent = inj.parent
  if inj.mode != M_VAL { return .noval }

  if !parent.isList || inj.keyI != 0 {
    inj.errs.items.append(
      .string(
        "The " + name + " validator at field " + pathify(_pathlist(inj.path), 1, 1)
          + " must be the first element of an array."))
    return .noval
  }

  let cval = _slotval(inj)
  inj.keyI = inj.keys.count

  // As for the counting directives: SKIP keeps inject off the detached list.
  inj.setval(cval, ancestor: 2)

  if !inj.path.isEmpty { inj.path = Array(inj.path.dropLast()) }

  let field = "The " + name + " validator at field " + pathify(_pathlist(inj.path), 1)
  let nargs = size(parent) - 1
  let contains = "$CONTAINS" == name

  if contains ? 2 != nargs : 1 < nargs {
    inj.errs.items.append(
      .string(
        field + (contains ? " must have a count and one spec." : " must have at most one key.")))
    return .sentinel(SKIP)
  }

  let arg = lookup(parent, .int(1))
  let citems = cval.asList?.items ?? []
  let numitems = citems.count
  let (lo, hi, countdesc) = contains ? _nofcount(arg, numitems) : (0, 0, S_MT)
  let validarg =
    contains
    ? nil != countdesc
    : 0 == nargs || (nil != arg.asString && .string(S_MT) != arg)

  if !validarg {
    inj.errs.items.append(
      .string(
        field + " has an invalid " + (contains ? "count" : "key") + ": " + stringify(arg) + "."))
    return .sentinel(SKIP)
  }

  if !cval.isList {
    inj.errs.items.append(.string(invalidTypeMsg(inj.path, S_list, typify(cval), cval, "V0510")))
    return .sentinel(SKIP)
  }

  if contains {
    let tval = lookup(parent, .int(2))

    var admitted = 0
    for iI in 0..<numitems {
      let left = numitems - iI

      // Stop once the items left cannot change the verdict.
      if hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi) {
        break
      }

      if _admits(citems[iI], tval, inj, store) {
        admitted += 1
      }
    }

    if admitted < lo || hi < admitted {
      let needtype = "a list containing " + (countdesc ?? "") + " of " + _specdesc(tval)
      inj.errs.items.append(
        .string(invalidTypeMsg(inj.path, needtype, typify(cval), cval, "V0520")))
    }

    return .sentinel(SKIP)
  }

  // The values to compare, and the item each came from. With a key, an item
  // that lacks it is not compared.
  let ukey: String? = 0 == nargs ? nil : arg.asString
  var uvals: [Value] = []
  var uitems: [Int] = []
  for (iI, item) in citems.enumerated() {
    if let k = ukey {
      if !item.isMap {
        let ipath = inj.path + [String(iI)]
        inj.errs.items.append(
          .string(invalidTypeMsg(ipath, S_map, typify(item), item, "V0610")))
      } else if !lookup(item, .string(k)).isNoval {
        uvals.append(lookup(item, .string(k)))
        uitems.append(iI)
      }
    } else {
      uvals.append(item)
      uitems.append(iI)
    }
  }

  for bI in stride(from: 1, to: uvals.count, by: 1) {
    for aI in 0..<bI where _deepequal(uvals[aI], uvals[bI]) {
      inj.errs.items.append(
        .string(
          "Expected unique " + (ukey ?? "items") + " at field " + pathify(_pathlist(inj.path), 1)
            + ", but " + String(uitems[aI]) + " and " + String(uitems[bI]) + " are both: "
            + stringify(uvals[bI]) + "."))
      return .sentinel(SKIP)
    }
  }

  return .sentinel(SKIP)
}

// MARK: - validate_IF

// The spec a condition picks: ['`$IF`', cond, then, else?], then when the
// condition admits the value. The condition is read as a select query is.
public func validate_IF(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value {
  let parent = inj.parent
  if inj.mode != M_VAL { return .noval }

  guard parent.isList, inj.keyI == 0, let prior = inj.prior else {
    inj.errs.items.append(
      .string(
        "The $IF validator at field " + pathify(_pathlist(inj.path), 1, 1)
          + " must be the first element of an array."))
    return .noval
  }

  let cval = _slotval(inj)
  let nargs = size(parent) - 1

  inj.keyI = inj.keys.count

  if nargs < 2 || 3 < nargs {
    inj.setval(cval, ancestor: 2)
    inj.errs.items.append(
      .string(
        "The $IF validator at field " + pathify(_pathlist(inj.path), 1, 1)
          + " must have a condition, a spec, and at most one other spec."))
    return .sentinel(SKIP)
  }

  let admitted = _admitsquery(cval, lookup(parent, .int(1)), inj, store)

  // Without an else, a value the condition refuses stands as it is.
  if !admitted && 2 == nargs {
    inj.setval(cval, ancestor: 2)
    return .sentinel(SKIP)
  }

  let branch = clone(lookup(parent, .int(admitted ? 2 : 3)))

  // The branch takes this list's place and is validated there. Neither this
  // pass nor this element leaves a value for modify to check.
  prior.modify = nil

  if nil == prior.prior {
    // A root has no enclosing loop to inject the branch, so validate it here.
    let vstore = merge(.list([.map(VMap()), store]), 1)
    if case .map(let vm) = vstore { vm.entries[S_DTOP] = cval }
    let sub = Injection(val: .noval, parent: .noval)
    sub.extra = vstore
    sub.errs = inj.errs
    sub.meta = inj.meta
    let out = validateCollect(cval, branch, sub, inj.errs)
    inj.setval(out, ancestor: 2)
  } else {
    inj.setval(branch, ancestor: 2)
    prior.keyI -= 1
  }

  return .sentinel(SKIP)
}

// MARK: - _validation modify hook

// One whole command, such as `$STRING` or `$MERGE1`.
private func _iscommand(_ s: String) -> Bool {
  let r = NSRange(location: 0, length: s.utf16.count)
  return R_COMMAND_FULL.firstMatch(in: s, range: r)?.range == r
}

public func _validation(
  _ pval: Value, _ key: Value, _ parent: Value, _ inj: Injection, _ store: Value
) {
  // Skip if pval is a SKIP sentinel.
  if case .sentinel(let s) = pval, s === SKIP { return }
  let exactRaw = getprop(.map(inj.meta), .string(S_BEXACT), .bool(false))
  let exact: Bool = exactRaw.asBool ?? false
  let cval = getprop(inj.dparent, key)
  if !exact && cval.isNoval { return }
  let ptype = typify(pval)
  // Skip only a whole command: any other text that holds a $ is compared.
  if (ptype & T_string) != 0, case .string(let s) = pval, _iscommand(s) {
    return
  }
  let ctype = typify(cval)
  if ptype != ctype && !pval.isNoval {
    inj.errs.items.append(.string(invalidTypeMsg(inj.path, typename(ptype), ctype, cval, "V0010")))
    return
  }
  if cval.isMap {
    if !pval.isMap {
      inj.errs.items.append(
        .string(invalidTypeMsg(inj.path, typename(ptype), ctype, cval, "V0020")))
      return
    }
    if case .map(let cm) = cval, case .map(let pm) = pval {
      let ckeys = _ownkeys(inj, .map(cm))
      let pkeys = keysof(.map(pm))
      let openV = getprop(.map(pm), .string(S_BOPEN))
      let isOpen: Bool = openV.asBool ?? false
      if (pkeys.count > 0 || inj.named) && !isOpen {
        var badkeys: [String] = []
        for ck in ckeys {
          if lookup(.map(pm), .string(ck)).isNoval { badkeys.append(ck) }
        }
        if !badkeys.isEmpty {
          inj.errs.items.append(
            .string(
              "Unexpected keys at field "
                + pathify(.list(VList(inj.path.map { Value.string($0) })), 1) + S_VIZ
                + badkeys.joined(separator: ", ")))
        }
      } else {
        _ = merge(.list([.map(pm), .map(cm)]))
        _delprop(.map(pm), .string(S_BOPEN))
      }
    }
  } else if cval.isList {
    if !pval.isList {
      inj.errs.items.append(
        .string(invalidTypeMsg(inj.path, typename(ptype), ctype, cval, "V0030")))
    } else if 0 < size(pval) {
      // Closed list, so reject items past the end of the shape.
      var badkeys: [String] = []
      for i in stride(from: size(pval), to: size(cval), by: 1) {
        badkeys.append(strkey(.int(Int64(i))))
      }
      if !badkeys.isEmpty {
        inj.errs.items.append(
          .string(
            "Unexpected keys at field "
              + pathify(.list(VList(inj.path.map { Value.string($0) })), 1) + S_VIZ
              + badkeys.joined(separator: ", ")))
      }
    } else {
      // Empty spec list [] means list can be open (any items).
      _ = merge(.list([pval, cval]))
    }
  } else if exact {
    if cval != pval {
      let pathmsg =
        inj.path.count > 1
        ? "at field " + pathify(.list(VList(inj.path.map { Value.string($0) })), 1) + S_VIZ
        : S_MT
      inj.errs.items.append(
        .string("Value " + pathmsg + stringify(cval) + " should equal " + stringify(pval) + S_DT))
    }
  } else {
    _setprop(parent, key, cval)
  }
}

// MARK: - _validatehandler

public func _validatehandler(_ inj: Injection, _ val: Value, _ ref: String, _ store: Value) -> Value
{
  // Only a value's reference in backticks leads to metadata: a plain text is its own ref.
  let isref = inj.mode == M_VAL && inj.val != .string(ref)
  let ns = ref as NSString
  let mr = NSRange(location: 0, length: ns.length)
  if isref, let m = R_META_PATH.firstMatch(in: ref, range: mr) {
    let sym = ns.substring(with: m.range(at: 2))
    if sym == "=" {
      inj.setval(.list([.string(S_BEXACT), val]))
    } else {
      inj.setval(val)
    }
    inj.keyI = -1
    return .sentinel(SKIP)
  }
  return _injecthandler(inj, val, ref, store)
}

// MARK: - validate top-level

/// Validate `data` against the by-example `spec`.
///
/// Throws a `StructError` carrying the collected errors, joined with " | ",
/// unless the caller supplied an error sink - canonical's
/// `collect = null != injdef?.errs`, which here is `Injection.errssupplied`
/// (assign `inj.errs` to collect). This port read `collect` off
/// `injdef?.errs != nil`, and `errs` was a non-optional VList, so `collect` was
/// true whenever ANY injdef was passed and every corpus entry with an `err:`
/// expectation passed vacuously.
public func validate(_ data: Value, _ spec: Value, _ injdef: Injection? = nil) throws -> Value {
  let collect = injdef?.errssupplied ?? false
  let errs = injdef?.errs ?? VList()
  let out = validateCollect(data, spec, injdef, errs)
  if 0 < errs.items.count && !collect {
    throw StructError(join(.list(errs), " | "))
  }
  return out
}

// The collecting core: never throws, and appends to the caller's `errs`.
func validateCollect(
  _ data: Value, _ spec: Value, _ injdef: Injection?, _ errs: VList
) -> Value {
  let extra = injdef?.extra ?? .noval
  let base = VMap()
  // Suppress transform commands.
  base.entries["$DELETE"] = .null
  base.entries["$COPY"] = .null
  base.entries["$KEY"] = .null
  base.entries["$META"] = .null
  base.entries["$MERGE"] = .null
  base.entries["$EACH"] = .null
  base.entries["$PACK"] = .null
  base.entries["$STRING"] = .function(validate_STRING)
  base.entries["$NUMBER"] = .function(validate_TYPE)
  base.entries["$INTEGER"] = .function(validate_TYPE)
  base.entries["$DECIMAL"] = .function(validate_TYPE)
  base.entries["$BOOLEAN"] = .function(validate_TYPE)
  base.entries["$NULL"] = .function(validate_TYPE)
  base.entries["$NIL"] = .function(validate_TYPE)
  base.entries["$MAP"] = .function(validate_TYPE)
  base.entries["$LIST"] = .function(validate_TYPE)
  base.entries["$FUNCTION"] = .function(validate_TYPE)
  base.entries["$INSTANCE"] = .function(validate_TYPE)
  base.entries["$ANY"] = .function(validate_ANY)
  base.entries["$CHILD"] = .function(validate_CHILD)
  base.entries["$EXACT"] = .function(validate_EXACT)
  base.entries["$NOF"] = .function(validate_NOF)
  base.entries["$ALL"] = .function(validate_ALL)
  base.entries["$LEN"] = .function(validate_LEN)
  base.entries["$RANGE"] = .function(validate_RANGE)
  base.entries["$LIKE"] = .function(validate_LIKE)
  base.entries["$REST"] = .function(validate_REST)
  base.entries["$KEYS"] = .function(validate_KEYS)
  base.entries["$MATCH"] = .function(validate_MATCH)
  base.entries["$CONTAINS"] = .function(validate_CONTAINS)
  base.entries["$UNIQUE"] = .function(validate_UNIQUE)
  base.entries["$IF"] = .function(validate_IF)
  base.entries["$DEFS"] = .function(validate_DEFS)
  let errsMap = VMap()
  errsMap.entries[S_DERRS] = .list(errs)
  let extraMap = extra.isNoval ? Value.map(VMap()) : extra
  let store = merge(.list([.map(base), extraMap, .map(errsMap)]), 1)
  let meta = (injdef?.meta) ?? VMap()
  if meta.entries[S_BEXACT] == nil { meta.entries[S_BEXACT] = .bool(false) }

  // A spec that names an unknown checker validates nothing.
  let numerrs = errs.items.count
  _checknames(spec, store, [], errs)
  if numerrs < errs.items.count { return clone(data) }

  let runInj = Injection(val: .noval, parent: .noval)
  runInj.meta = meta
  runInj.extra = store
  runInj.modify = _validation
  runInj.handler = _validatehandler
  runInj.errs = errs
  // The core, not the throwing wrapper: this `validate` decides what to do
  // with what transform collects.
  return transformCollect(data, spec, runInj, errs)
}

// MARK: - Validate helpers

// Names a validate spec may use besides its checkers: transform's that it
// keeps, and $OPEN.
private let VALIDATE_NAMES = [
  "$TOP", "$SPEC", "$BT", "$DS", "$WHEN", "$ANNO", "$REF", "$FORMAT", "$APPLY", "$OPEN",
]

// Report each checker the spec names that validate lacks, and each misplaced
// $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
private func _checknames(
  _ spec: Value, _ store: Value, _ path: [String], _ errs: VList, _ last: Bool = false
) {
  if let name = _refname(spec) {
    if _unknownname(name, store) {
      errs.items.append(
        .string(
          "Unknown validator " + name + " at field "
            + pathify(.list(VList(path.map { Value.string($0) }))) + "."))
    } else if "$REST" == name {
      errs.items.append(.string(_restmsg(path, " must be the last element of an array.")))
    }
    return
  }

  let head = spec.isList ? _refname(lookup(spec, .int(0))) : nil
  if "$EXACT" == head {
    return
  }

  if "$REST" == head {
    if !last {
      errs.items.append(.string(_restmsg(path, " must be the last element of an array.")))
    } else if 2 != size(spec) {
      errs.items.append(.string(_restmsg(path, " must have exactly one spec.")))
    }
    _checknames(lookup(spec, .int(1)), store, path + ["1"], errs)
    return
  }

  let restkey = "`$REST`"
  if ismap(spec) && !lookup(spec, .string("`$CHILD`")).isNoval {
    if !lookup(spec, .string(restkey)).isNoval {
      errs.items.append(.string(_restmsg(path, " cannot be used with $CHILD.")))
    }
    if !lookup(spec, .string("`$MATCH`")).isNoval {
      errs.items.append(
        .string(
          "The $MATCH validator at field " + pathify(.list(VList(path.map { Value.string($0) })))
            + " cannot be used with $CHILD."))
    }
  }

  let lastkey = spec.isList ? strkey(.int(Int64(size(spec) - 1))) : nil
  for key in keysof(spec) {
    if ismap(spec) && restkey != key {
      _checknames(.string(key), store, path, errs)
    }
    _checknames(lookup(spec, .string(key)), store, path + [key], errs, lastkey == key)
  }
}

// The name a whole-string reference gives, when it is a checker name in any
// case.
private func _refname(_ val: Value) -> String? {
  guard case .string(let s) = val, let m = _injectfull(s) else { return nil }
  let name = (s as NSString).substring(with: m.range(at: 1))
  let upper = name.uppercased()
  let ur = NSRange(location: 0, length: (upper as NSString).length)
  guard let c = R_CHECKER_NAME.firstMatch(in: upper, range: ur), c.range == ur else { return nil }
  return name
}

// Unknown: undefined and upper case, or a defined name in another case. Null
// disables a name.
private func _unknownname(_ name: String, _ store: Value) -> Bool {
  func known(_ n: String) -> Bool {
    let v = lookup(store, .string(n))
    return VALIDATE_NAMES.contains(n) || !(v.isNoval || v.isNull)
  }
  let upper = name.uppercased()
  return !known(name) && (upper == name || known(upper))
}

// The data value at a list directive's slot. The directive's own dparent was
// read with getprop, which reports a stored null as absent.
private func _slotval(_ inj: Injection) -> Value {
  guard let prior = inj.prior else { return inj.dparent }
  return lookup(prior.dparent, .string(prior.key))
}

// JSON equality, which is Value's ==: numbers by value, lists in order, maps
// by key in any order. A function has no identity here, so equals nothing.
private func _deepequal(_ a: Value, _ b: Value) -> Bool {
  return a == b
}

// Every member val has is in out, unchanged. A member only out has is a
// default the spec supplied, and is ignored. So is the tag of a tagged
// record, which a closed spec passes over and does not give back.
private func _keeps(_ val: Value, _ out: Value, _ tagged: Bool = false) -> Bool {
  if val.isNoval { return true }
  if 0 == ((T_list | T_map) & typify(val)) || islist(val) != islist(out) || !isnode(out) {
    return _deepequal(val, out)
  }
  for k in keysof(val) where !(tagged && S_DKEY == k) {
    if !_keeps(lookup(val, .string(k)), lookup(out, .string(k))) { return false }
  }
  return true
}

// The keys of a data map that are its own. The $KEY that select tags a
// record with is not one of the record's, though a query can still name it.
private func _ownkeys(_ inj: Injection, _ val: Value) -> [String] {
  let keys = keysof(val)
  return _tagged(inj.meta, val) ? keys.filter { S_DKEY != $0 } : keys
}

// A value is the record select tagged when it equals the one meta holds.
// No part of a record equals the whole, so a map inside it never is.
private func _tagged(_ meta: VMap, _ val: Value) -> Bool {
  let record = getprop(.map(meta), .string(S_BKEY))
  return !record.isNoval && haskey(val, .string(S_DKEY)) && _deepequal(val, record)
}

// A spec admits a value when validating the value against it finds no error
// and gives back the value as it is.
private func _admits(
  _ val: Value, _ spec: Value, _ inj: Injection, _ store: Value, _ meta: VMap? = nil
) -> Bool {
  let terrs = VList()
  let vstore = merge(.list([.map(VMap()), store]), 1)
  if case .map(let vm) = vstore { vm.entries[S_DTOP] = val }
  let sub = Injection(val: .noval, parent: .noval)
  sub.extra = vstore
  sub.errs = terrs
  let vmeta = meta ?? inj.meta
  sub.meta = vmeta
  let out = validateCollect(val, spec, sub, terrs)
  return terrs.items.isEmpty && _keeps(val, out, _tagged(vmeta, val))
}

// A condition admits a value as a select query would: its maps are open and
// its literals are what the value has to equal.
private func _admitsquery(_ val: Value, _ cond: Value, _ inj: Injection, _ store: Value) -> Bool {
  let query = clone(cond)
  _openquery(query)

  let meta = VMap()
  for (k, v) in inj.meta.entries { meta.entries[k] = v }
  meta.entries[S_BEXACT] = .bool(true)

  return _admits(val, query, inj, store, meta)
}

// The bounds of a $NOF count, and the words for it, which are nil when the
// count is invalid. Without a max, the bound is the number of specs.
private func _nofcount(_ count: Value, _ numtvals: Int) -> (Int, Int, String?) {
  // An integral decimal counts too: 2.0 is 2 in JavaScript.
  func nat(_ n: Value) -> Int? {
    switch n {
    case .int(let i): return 0 <= i ? Int(exactly: i) : nil
    case .double(let d): return 0 <= d && d == d.rounded() ? Int(exactly: d) : nil
    default: return nil
    }
  }

  if let c = nat(count) {
    return (c, c, 0 == c ? "none" : "exactly " + String(c))
  }

  let min = lookup(count, .string("min"))
  let max = lookup(count, .string("max"))
  let minn = nat(min)
  let maxn = nat(max)

  let valid =
    ismap(count) && 0 < size(count)
    && size(count) == (min.isNoval ? 0 : 1) + (max.isNoval ? 0 : 1)
    && (min.isNoval || nil != minn)
    && (max.isNoval || nil != maxn)
    && (nil == minn || nil == maxn || minn! <= maxn!)

  if !valid { return (0, 0, nil) }

  let lo = minn ?? 0
  let hi = maxn ?? numtvals

  let desc: String
  if max.isNoval {
    desc = "at least " + String(lo)
  } else if 0 == hi {
    desc = "none"
  } else if min.isNoval {
    desc = "at most " + String(hi)
  } else if lo == hi {
    desc = "exactly " + String(lo)
  } else {
    desc = String(lo) + " to " + String(hi)
  }

  return (lo, hi, desc)
}

// The specs as a message lists them, each `$NAME` as its lower-case name.
private func _valdesc(_ tvals: [Value]) -> String {
  let parts: [Value] = tvals.map { Value.string(stringify($0)) }
  let s = join(.list(parts), ", ")
  let ns = s as NSString
  var out = ""
  var last = 0
  for m in R_TRANSFORM_NAME.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
    out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
    out += ns.substring(with: m.range(at: 1)).lowercased()
    last = m.range.location + m.range.length
  }
  return out + ns.substring(from: last)
}
