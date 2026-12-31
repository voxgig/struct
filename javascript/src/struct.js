/* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE. */
// VERSION: @voxgig/struct-js 0.3.9
/* Voxgig Struct
 * =============
 *
 * Utility functions to manipulate in-memory JSON-like data
 * structures. These structures assumed to be composed of nested
 * "nodes", where a node is a list or map, and has named or indexed
 * fields.  The general design principle is "by-example". Transform
 * specifications mirror the desired output.  This implementation is
 * designed for porting to multiple language, and to be tolerant of
 * undefined values.
 *
 * Main utilities
 * - getpath: get the value at a key path deep inside an object.
 * - merge: merge multiple nodes, overriding values in earlier nodes.
 * - walk: walk a node tree, applying a function at each node and leaf.
 * - inject: inject values from a data store into a new data structure.
 * - transform: transform a data structure to an example structure.
 * - validate: valiate a data structure against a shape specification.
 *
 * Minor utilities
 * - isnode, islist, ismap, iskey, isfunc: identify value kinds.
 * - isempty: undefined values, or empty nodes.
 * - keysof: sorted list of node keys (ascending).
 * - haskey: true if key value is defined.
 * - clone: create a copy of a JSON-like data structure.
 * - items: list entries of a map or list as [key, value] pairs.
 * - getprop: safely get a property value by key.
 * - setprop: safely set a property value by key.
 * - stringify: human-friendly string version of a value.
 * - escre: escape a regular expresion string.
 * - escurl: escape a url.
 * - join: join parts of a url, merging forward slashes.
 *
 * This set of functions and supporting utilities is designed to work
 * uniformly across many languages, meaning that some code that may be
 * functionally redundant in specific languages is still retained to
 * keep the code human comparable.
 *
 * NOTE: Lists are assumed to be mutable and reference stable.
 *
 * NOTE: In this code JSON nulls are in general *not* considered the
 * same as the undefined value in the given language. However most
 * JSON parsers do use the undefined value to represent JSON
 * null. This is ambiguous as JSON null is a separate value, not an
 * undefined value. You should convert such values to a special value
 * to represent JSON null, if this ambiguity creates issues
 * (thankfully in most APIs, JSON nulls are not used). For example,
 * the unit tests use the string "__NULL__" where necessary.
 *
 */
// String constants are explicitly defined.
// Mode value for inject step (bitfield).
const M_KEYPRE = 1
const M_KEYPOST = 2
const M_VAL = 4
// Special strings.
const S_BKEY = '`$KEY`'
const S_BANNO = '`$ANNO`'
const S_BEXACT = '`$EXACT`'
const S_BVAL = '`$VAL`'
const S_BDS = '`$'
const S_DKEY = '$KEY'
const S_DTOP = '$TOP'
const S_DERRS = '$ERRS'
const S_DSPEC = '$SPEC'
// General strings.
const S_list = 'list'
const S_base = 'base'
const S_boolean = 'boolean'
const S_function = 'function'
const S_symbol = 'symbol'
const S_instance = 'instance'
const S_key = 'key'
const S_any = 'any'
const S_nil = 'nil'
const S_null = 'null'
const S_number = 'number'
const S_object = 'object'
const S_string = 'string'
const S_decimal = 'decimal'
const S_integer = 'integer'
const S_map = 'map'
const S_scalar = 'scalar'
const S_node = 'node'
// Character strings.
const S_BT = '`'
const S_CN = ':'
const S_CS = ']'
const S_DS = '$'
const S_DT = '.'
const S_FS = '/'
const S_KEY = 'KEY'
const S_MT = ''
const S_OS = '['
const S_SP = ' '
const S_CM = ','
const S_VIZ = ': '
const S_FUNCVIZ = '<function>'
// Types
let t = 31
const T_any = (1 << t--) - 1
const T_noval = 1 << t-- // Means property absent, undefined. Also NOT a scalar!
const T_boolean = 1 << t--
const T_decimal = 1 << t--
const T_integer = 1 << t--
const T_number = 1 << t--
const T_string = 1 << t--
const T_function = 1 << t--
const T_symbol = 1 << t--
const T_null = 1 << t-- // The actual JSON null value.
t -= 7
const T_list = 1 << t--
const T_map = 1 << t--
const T_instance = 1 << t--
t -= 4
const T_scalar = 1 << t--
const T_node = 1 << t--
const TYPENAME = [
  S_any,
  S_nil,
  S_boolean,
  S_decimal,
  S_integer,
  S_number,
  S_string,
  S_function,
  S_symbol,
  S_null,
  '',
  '',
  '',
  '',
  '',
  '',
  '',
  S_list,
  S_map,
  S_instance,
  '',
  '',
  '',
  '',
  S_scalar,
  S_node,
]
// The standard undefined value for this language.
const NONE = undefined
// Private markers
const SKIP = { '`$SKIP`': true }
const DELETE = { '`$DELETE`': true }
// Regular expression constants
const R_INTEGER_KEY = /^(0|-?[1-9][0-9]*)$/ // Integer keys as String(n) prints them (including <0).
const R_ESCAPE_REGEXP = /[.*+?^${}()|[\]\\]/g // Chars that need escaping in regexp.
const R_QUOTES = /"/g // Double quotes for removal.
const R_DOT = /\./g // Dots in path strings.
const R_CLONE_REF = /^`\$REF:([0-9]+)`$/ // Copy reference in cloning.
const R_META_PATH = /^([^$]+)\$([=~])(.+)$/ // Meta path syntax.
const R_DOUBLE_DOLLAR = /\$\$/g // Double dollar escape sequence.
const R_TRANSFORM_NAME = /`\$([A-Z]+)`/g // Transform command names.
const R_INJECTION_FULL = /^`(\$[A-Z]+|[^`]*)[0-9]*`$/ // Full string injection pattern.
const R_CHECKER_NAME = /^\$[A-Z]+$/ // Validate checker name.
const R_COMMAND_FULL = /^`\$[A-Z]+[0-9]*`$/ // Full string command name.
const R_BT_ESCAPE = /\$BT/g // Backtick escape sequence.
const R_DS_ESCAPE = /\$DS/g // Dollar sign escape sequence.
const R_INJECTION_PARTIAL = /`([^`]+)`/g // Partial string injection pattern.
// Default max depth (for walk etc).
const MAXDEPTH = 32
// Return type string for narrowest type.
function typename(t) {
  return getelem(TYPENAME, Math.clz32(t), TYPENAME[0])
}
// Get a defined value. Returns alt if val is undefined.
function getdef(val, alt) {
  if (NONE === val) {
    return alt
  }
  return val
}
// Value is a node - defined, and a map (hash) or list (array).
// NOTE: typescript
// things
function isnode(val) {
  return null != val && S_object == typeof val
}
// Value is a defined map (hash) with string keys.
function ismap(val) {
  return null != val && S_object == typeof val && !Array.isArray(val)
}
// Value is a defined list (array) with integer keys (indexes).
function islist(val) {
  return Array.isArray(val)
}
// Value is a defined string (non-empty) or integer key.
function iskey(key) {
  const keytype = typeof key
  return (S_string === keytype && S_MT !== key) || S_number === keytype
}
// Check for an "empty" value - undefined, empty string, array, object.
function isempty(val) {
  return (
    null == val ||
    S_MT === val ||
    (Array.isArray(val) && 0 === val.length) ||
    (S_object === typeof val && 0 === Object.keys(val).length)
  )
}
// Value is a function.
function isfunc(val) {
  return S_function === typeof val
}
// The integer size of the value. For arrays and strings, the length,
// for numbers, the integer part, for boolean, true is 1 and falso 0, for all other values, 0.
function size(val) {
  if (islist(val)) {
    return val.length
  } else if (ismap(val)) {
    return Object.keys(val).length
  }
  const valtype = typeof val
  if (S_string == valtype) {
    return val.length
  } else if (S_number == typeof val) {
    return Math.floor(val)
  } else if (S_boolean == typeof val) {
    return true === val ? 1 : 0
  } else {
    return 0
  }
}
// Extract part of an array or string into a new value, from the start
// point to the end point.  If no end is specified, extract to the
// full length of the value. Negative arguments count from the end of
// the value. For numbers, perform min and max bounding, where start
// is inclusive, and end is *exclusive*.
// NOTE: input lists are not mutated by default. Use the mutate
// argument to mutate lists in place.
function slice(val, start, end, mutate) {
  if (S_number === typeof val) {
    start = null == start || S_number !== typeof start ? -Infinity : start
    end = (null == end || S_number !== typeof end ? Infinity : end) - 1
    return Math.min(Math.max(val, start), end)
  }
  const vlen = size(val)
  if (null != end && null == start) {
    start = 0
  }
  if (null != start) {
    if (start < 0) {
      end = vlen + start
      if (end < 0) {
        end = 0
      }
      start = 0
    } else if (null != end) {
      if (end < 0) {
        end = vlen + end
        if (end < 0) {
          end = 0
        }
      } else if (vlen < end) {
        end = vlen
      }
    } else {
      end = vlen
    }
    if (vlen < start) {
      start = vlen
    }
    if (-1 < start && start <= end && end <= vlen) {
      if (islist(val)) {
        if (mutate) {
          for (let i = 0, j = start; j < end; i++, j++) {
            val[i] = val[j]
          }
          val.length = end - start
        } else {
          val = val.slice(start, end)
        }
      } else if (S_string === typeof val) {
        val = val.substring(start, end)
      }
    } else {
      if (islist(val)) {
        val = []
      } else if (S_string === typeof val) {
        val = S_MT
      }
    }
  }
  return val
}
// String padding.
function pad(str, padding, padchar) {
  str = S_string === typeof str ? str : stringify(str)
  padding = null == padding ? 44 : padding
  padchar = null == padchar ? S_SP : (padchar + S_SP)[0]
  return -1 < padding ? str.padEnd(padding, padchar) : str.padStart(0 - padding, padchar)
}
// Determine the type of a value as a bit code.
function typify(value) {
  if (undefined === value) {
    return T_noval
  }
  const typestr = typeof value
  if (null === value) {
    return T_scalar | T_null
  } else if (S_number === typestr) {
    if (Number.isInteger(value)) {
      return T_scalar | T_number | T_integer
    } else if (isNaN(value)) {
      return T_noval
    } else {
      return T_scalar | T_number | T_decimal
    }
  } else if (S_string === typestr) {
    return T_scalar | T_string
  } else if (S_boolean === typestr) {
    return T_scalar | T_boolean
  } else if (S_function === typestr) {
    return T_scalar | T_function
  }
  // For languages that have symbolic atoms.
  else if (S_symbol === typestr) {
    return T_scalar | T_symbol
  } else if (Array.isArray(value)) {
    return T_node | T_list
  } else if (S_object === typestr) {
    if (value.constructor instanceof Function) {
      let cname = value.constructor.name
      if ('Object' !== cname && 'Array' !== cname) {
        return T_node | T_instance
      }
    }
    return T_node | T_map
  }
  // Anything else (e.g. bigint) is considered T_any
  return T_any
}
// A list key's index: an integral number, or the string String(n) prints, else NaN.
function _listkey(key) {
  if (S_number === typeof key) {
    return Number.isInteger(key) ? key + 0 : NaN
  }
  return S_string === typeof key && R_INTEGER_KEY.test(key) ? +key : NaN
}
// The stored value; a plain map yields own properties only, never __proto__.
function _readprop(val, key) {
  if (islist(val)) {
    const keyI = _listkey(key)
    return 0 <= keyI ? val[keyI] : NONE
  }
  if (S_string !== typeof key && S_number !== typeof key) {
    return NONE
  }
  if (0 < (T_instance & typify(val))) {
    return val[key]
  }
  return Object.prototype.hasOwnProperty.call(val, key) ? val[key] : NONE
}
function _setown(obj, key, val) {
  if ('__proto__' === key) {
    Object.defineProperty(obj, key, {
      value: val,
      enumerable: true,
      writable: true,
      configurable: true,
    })
  } else {
    obj[key] = val
  }
}
// Get a list element; a negative integer key counts from the end.
function getelem(val, key, alt) {
  let out = NONE
  if (NONE === val || NONE === key) {
    return alt
  }
  if (islist(val)) {
    let keyI = _listkey(key)
    if (keyI < 0) {
      keyI = val.length + keyI
    }
    if (0 <= keyI) {
      out = val[keyI]
    }
  }
  // Group A: a stored JSON null is treated as "no value".
  if (null == out) {
    return 0 < (T_function & typify(alt)) ? alt() : alt
  }
  return out
}
// Safely get a property of a node. Group A semantics (UNDEF_SPEC.md):
// a stored null is treated as "no value" and returns alt.
function getprop(val, key, alt) {
  let out = alt
  if (NONE === val || NONE === key) {
    return alt
  }
  if (isnode(val)) {
    out = _readprop(val, key)
  }
  if (null == out) {
    return alt
  }
  return out
}
// Internal raw read: returns the literally-stored value (including null),
// or NONE when absent. Group B callers use this to distinguish null from
// absent. Group A's getprop conflates them.
function _lookup(val, key) {
  if (NONE === val || NONE === key) return NONE
  if (isnode(val)) return _readprop(val, key)
  return NONE
}
// Convert different types of keys to string representation.
// String keys are returned as is.
// Number keys are converted to strings.
// Floats are truncated to integers.
// Booleans, objects, arrays, null, undefined all return empty string.
function strkey(key = NONE) {
  if (NONE === key) {
    return S_MT
  }
  const t = typify(key)
  if (0 < (T_string & t)) {
    return key
  } else if (0 < (T_boolean & t)) {
    return S_MT
  } else if (0 < (T_number & t)) {
    return key % 1 === 0 ? String(key) : String(Math.floor(key))
  }
  return S_MT
}
// Sorted keys of a map, or indexes (as strings) of a list.
// Root utility - only uses language facilities.
function keysof(val) {
  return !isnode(val) ? [] : ismap(val) ? Object.keys(val).sort() : val.map((_n, i) => S_MT + i)
}
// Value of property with name key in node val is defined.
// Root utility - only uses language facilities.
function haskey(val, key) {
  return null != getprop(val, key)
}
function items(val, apply) {
  let out = keysof(val).map((k) => [k, val[k]])
  if (null != apply) {
    out = out.map(apply)
  }
  return out
}
// To replicate the array spread operator:
// a=1, b=[2,3], c=[4,5]
// [a,...b,c] -> [1,2,3,[4,5]]
// flatten([a,b,[c]]) -> [1,2,3,[4,5]]
// NOTE: [c] ensures c is not expanded
function flatten(list, depth) {
  if (!islist(list)) {
    return list
  }
  return list.flat(getdef(depth, 1))
}
// Filter item values using check function.
function filter(val, check) {
  let all = items(val)
  let numall = size(all)
  let out = []
  for (let i = 0; i < numall; i++) {
    if (check(all[i])) {
      out.push(all[i][1])
    }
  }
  return out
}
// Escape regular expression.
function escre(s) {
  return re_replace(R_ESCAPE_REGEXP, s, '\\$&')
}

// Regex utility — uniform re_* API. See /REGEX_API.md.
// The JS port wraps the built-in RegExp; the dialect is the RE2 subset.
function re_compile(pattern, flags) {
  if (pattern instanceof RegExp) return pattern
  return new RegExp(pattern, flags)
}
function re_find(pattern, input) {
  const re = pattern instanceof RegExp ? pattern : new RegExp(pattern)
  return input.match(re)
}
function re_find_all(pattern, input) {
  let re
  if (pattern instanceof RegExp) {
    re = pattern.global ? pattern : new RegExp(pattern.source, pattern.flags + 'g')
  } else {
    re = new RegExp(pattern, 'g')
  }
  const out = []
  let m
  while ((m = re.exec(input)) !== null) {
    out.push(m)
    if (m[0] === '') re.lastIndex++
  }
  return out
}
function re_replace(pattern, input, replacement) {
  let re
  if (pattern instanceof RegExp) {
    re = pattern.global ? pattern : new RegExp(pattern.source, pattern.flags + 'g')
  } else {
    re = new RegExp(pattern, 'g')
  }
  if (typeof replacement === 'function') {
    return input.replace(re, (...args) => replacement(args.slice(0, -2)))
  }
  return input.replace(re, replacement)
}
function re_test(pattern, input) {
  const re = pattern instanceof RegExp ? pattern : new RegExp(pattern)
  return re.test(input)
}
function re_escape(s) {
  return escre(s)
}

// Escape URLs.
function escurl(s) {
  s = null == s ? S_MT : s
  return encodeURIComponent(s)
}
// Replace a search string (all), or a regexp, in a source string.
function replace(s, from, to) {
  let rs = s
  let ts = typify(s)
  if (0 === (T_string & ts)) {
    rs = stringify(s)
  } else if (0 < ((T_noval | T_null) & ts)) {
    rs = S_MT
  } else {
    rs = stringify(s)
  }
  return rs.replace(from, to)
}
// Concatenate url part strings, merging sep char as needed.
function join(arr, sep, url) {
  const sarr = size(arr)
  const sepdef = getdef(sep, S_CM)
  const sepre = 1 === size(sepdef) ? escre(sepdef) : NONE
  const out = filter(
    items(
      // filter(arr, (n) => null != n[1] && S_MT !== n[1]),
      filter(arr, (n) => 0 < (T_string & typify(n[1])) && S_MT !== n[1]),
      (n) => {
        let i = +n[0]
        let s = n[1]
        if (NONE !== sepre && S_MT !== sepre) {
          if (url && 0 === i) {
            s = replace(s, RegExp(sepre + '+$'), S_MT)
            return s
          }
          if (0 < i) {
            s = replace(s, RegExp('^' + sepre + '+'), S_MT)
          }
          if (i < sarr - 1 || !url) {
            s = replace(s, RegExp(sepre + '+$'), S_MT)
          }
          // A match uses up the character after its run, which hides a run right
          // behind that character, so the pattern runs twice.
          const runre = re_compile(
            '([^' + sepre + ']' + sepre + ')' + sepre + '+([^' + sepre + '])',
          )
          s = re_replace(runre, s, '$1$2')
          s = re_replace(runre, s, '$1$2')
        }
        return s
      },
    ),
    (n) => S_MT !== n[1],
  ).join(sepdef)
  return out
}
// Output JSON in a "standard" format, with 2 space indents, each property on a new line,
// and spaces after {[: and before ]}. Any "wierd" values (NaN, etc) are output as null.
// In general, the behaivor of of JavaScript's JSON.stringify(val,null,2) is followed.
function jsonify(val, flags) {
  let str = S_null
  if (null != val) {
    try {
      const indent = getprop(flags, 'indent', 2)
      str = JSON.stringify(val, null, indent)
      if (NONE === str) {
        str = S_null
      }
      const offset = getprop(flags, 'offset', 0)
      if (0 < offset) {
        // Left offset entire indented JSON so that it aligns with surrounding code
        // indented by offset. Assume first brace is on line with asignment, so not offset.
        str =
          '{\n' +
          join(
            items(slice(str.split('\n'), 1), (n) => pad(n[1], 0 - offset - size(n[1]))),
            '\n',
          )
      }
    } catch {
      str = '__JSONIFY_FAILED__'
    }
  }
  return str
}
// Safely stringify a value for humans (NOT JSON!).
function stringify(val, maxlen, pretty) {
  let valstr = S_MT
  pretty = !!pretty
  if (NONE === val) {
    return pretty ? '<>' : valstr
  }
  if (S_string === typeof val) {
    valstr = val
  } else {
    try {
      valstr = JSON.stringify(val, function (_key, val) {
        // JSON.stringify would drop a function-valued key, so name the value.
        if (S_function === typeof val) {
          return S_FUNCVIZ
        }
        if (val !== null && typeof val === 'object' && !Array.isArray(val)) {
          // Emit map keys in sorted order without the intermediate key/tuple
          // arrays items() would allocate for every node.
          const keys = Object.keys(val).sort()
          const sortedObj = {}
          for (let i = 0; i < keys.length; i++) {
            sortedObj[keys[i]] = val[keys[i]]
          }
          return sortedObj
        }
        return val
      })
      valstr = valstr.replace(R_QUOTES, S_MT)
    } catch {
      valstr = '__STRINGIFY_FAILED__'
    }
  }
  if (null != maxlen && -1 < maxlen) {
    let js = valstr.substring(0, maxlen)
    valstr = maxlen < valstr.length ? js.substring(0, maxlen - 3) + '...' : valstr
  }
  if (pretty) {
    // Indicate deeper JSON levels with different terminal colors (simplistic wrt strings).
    let c = items(
        [81, 118, 213, 39, 208, 201, 45, 190, 129, 51, 160, 121, 226, 33, 207, 69],
        (n) => '\x1b[38;5;' + n[1] + 'm',
      ),
      r = '\x1b[0m',
      d = 0,
      o = c[0],
      t = o
    for (const ch of valstr) {
      if (ch === '{' || ch === '[') {
        d++
        o = c[d % c.length]
        t += o + ch
      } else if (ch === '}' || ch === ']') {
        t += o + ch
        d--
        o = c[d % c.length]
      } else {
        t += o + ch
      }
    }
    return t + r
  }
  return valstr
}
// Build a human friendly path string.
function pathify(val, startin, endin) {
  let pathstr = NONE
  let path = islist(val)
    ? val
    : S_string == typeof val
      ? [val]
      : S_number == typeof val
        ? [val]
        : NONE
  const start = null == startin ? 0 : -1 < startin ? startin : 0
  const end = null == endin ? 0 : -1 < endin ? endin : 0
  if (NONE != path && 0 <= start) {
    path = slice(path, start, path.length - end)
    if (0 === path.length) {
      pathstr = '<root>'
    } else {
      pathstr = join(
        items(
          filter(path, (n) => iskey(n[1])),
          (n) => {
            let p = n[1]
            return S_number === typeof p ? S_MT + Math.floor(p) : p.replace(R_DOT, S_MT)
          },
        ),
        S_DT,
      )
    }
  }
  if (NONE === pathstr) {
    pathstr = '<unknown-path' + (NONE === val ? S_MT : S_CN + stringify(val, 47)) + '>'
  }
  return pathstr
}
// Clone a JSON-like data structure.
// NOTE: function and instance values are copied, *not* cloned.
function clone(val) {
  const refs = []
  // Copy (don't clone) functions and non-plain-object instances by reference.
  // Inlines `0 < ((T_function | T_instance) & typify(v))` (functions, class
  // instances, bigints) without a typify() call per value.
  const replacer = (_k, v) => {
    const t = typeof v
    if (
      S_function === t ||
      'bigint' === t ||
      // A text that reads like a placeholder has to come back as itself.
      (S_string === t && S_BT === v[0] && re_test(R_CLONE_REF, v)) ||
      (S_object === t &&
        null !== v &&
        !Array.isArray(v) &&
        v.constructor instanceof Function &&
        'Object' !== v.constructor.name &&
        'Array' !== v.constructor.name)
    ) {
      return (refs.push(v), '`$REF:' + (refs.length - 1) + '`')
    }
    return v
  }
  const reviver = (_k, v, m) =>
    S_string === typeof v ? ((m = v.match(R_CLONE_REF)), m ? refs[m[1]] : v) : v
  if (NONE === val) {
    return NONE
  }
  const json = JSON.stringify(val, replacer)
  // A reviver forces V8 off its native JSON.parse fast path (a large cost),
  // and is only needed to swap `$REF:n` placeholders back for the captured
  // values — so skip it when none were captured.
  return 0 === refs.length ? JSON.parse(json) : JSON.parse(json, reviver)
}
// Define a JSON Object using function arguments.
function jm(...kv) {
  const kvsize = size(kv)
  const o = {}
  for (let i = 0; i < kvsize; i += 2) {
    // Builders are Group B (value processing): preserve literal stored
    // values, including null. Direct array index distinguishes "slot exists
    // with value null" from "slot beyond end of kv".
    let k = i < kv.length ? kv[i] : '$KEY' + i
    k = 'string' === typeof k ? k : stringify(k)
    _setown(o, k, i + 1 < kv.length ? kv[i + 1] : null)
  }
  return o
}
// Define a JSON Array using function arguments.
function jt(...v) {
  const vsize = size(v)
  const a = new Array(vsize)
  for (let i = 0; i < vsize; i++) {
    a[i] = getprop(v, i, null)
  }
  return a
}
// Safely delete a property from an object or array element.
// Undefined arguments and invalid keys are ignored.
// Returns the (possibly modified) parent.
// For objects, the property is deleted using the delete operator.
// For arrays, the element at the index is removed and remaining elements are shifted down.
// NOTE: parent list may be new list, thus update references.
function delprop(parent, key) {
  if (!iskey(key)) {
    return parent
  }
  if (iscondensed(parent)) {
    throw new Error(
      'struct: condensed structures are immutable - ' + 'expand() first, then modify the copy',
    )
  }
  if (ismap(parent)) {
    key = strkey(key)
    delete parent[key]
  } else if (islist(parent)) {
    const keyI = _listkey(key)
    if (isNaN(keyI)) {
      return parent
    }
    // Delete list element at position keyI, shifting later elements down.
    const psize = size(parent)
    if (0 <= keyI && keyI < psize) {
      for (let pI = keyI; pI < psize - 1; pI++) {
        parent[pI] = parent[pI + 1]
      }
      parent.length = parent.length - 1
    }
  }
  return parent
}
// Safely set a property. Undefined arguments and invalid keys are ignored.
// Returns the (possibly modified) parent.
// If the parent is a list, and the key is negative, prepend the value.
// NOTE: If the key is above the list size, append the value; below, prepend.
// NOTE: parent list may be new list, thus update references.
function setprop(parent, key, val) {
  if (!iskey(key)) {
    return parent
  }
  if (iscondensed(parent)) {
    throw new Error(
      'struct: condensed structures are immutable - ' + 'expand() first, then modify the copy',
    )
  }
  if (ismap(parent)) {
    _setown(parent, S_MT + key, val)
  } else if (islist(parent)) {
    const keyI = _listkey(key)
    if (isNaN(keyI)) {
      return parent
    }
    // Set or append value at position keyI, or append if keyI out of bounds.
    if (0 <= keyI) {
      parent[slice(keyI, 0, size(parent) + 1)] = val
    }
    // Prepend value if keyI is negative
    else {
      parent.unshift(val)
    }
  }
  return parent
}
// Walk a data structure depth first, applying a function to each value.
// The `path` argument passed to the before/after callbacks is a single
// mutable array per depth, shared across all callback invocations for the
// lifetime of this top-level walk call. Callbacks that need to store the
// path MUST clone it (e.g. `path.slice()`); the contents will otherwise
// be overwritten by subsequent visits.
function walk(
  // These arguments are the public interface.
  val,
  // Before descending into a node.
  before,
  // After descending into a node.
  after,
  // Maximum recursive depth, default: 32. Use null for infinite depth.
  maxdepth,
  // These areguments are used for recursive state.
  key,
  parent,
  path,
  pool,
) {
  if (NONE === pool) {
    pool = [[]]
  }
  if (NONE === path) {
    path = pool[0]
  }
  const depth = path.length
  let out = null == before ? val : before(key, val, parent, path)
  maxdepth = null != maxdepth && 0 <= maxdepth ? maxdepth : MAXDEPTH
  if (0 === maxdepth || (0 < maxdepth && maxdepth <= depth)) {
    return out
  }
  if (isnode(out)) {
    const childDepth = depth + 1
    let childPath = pool[childDepth]
    if (NONE === childPath) {
      childPath = new Array(childDepth)
      pool[childDepth] = childPath
    }
    // Sync prefix [0..depth-1] from the current path. Only needed once per
    // parent: siblings share the same prefix and will each overwrite slot
    // [depth] below.
    for (let i = 0; i < depth; i++) {
      childPath[i] = path[i]
    }
    // Iterate the sorted keys directly (as items() would order them) without
    // building the intermediate [key, value] tuple array per node.
    const ckeys = keysof(out)
    for (let cI = 0; cI < ckeys.length; cI++) {
      const ckey = ckeys[cI]
      childPath[depth] = S_MT + ckey
      setprop(out, ckey, walk(out[ckey], before, after, maxdepth, ckey, out, childPath, pool))
    }
  }
  out = null == after ? out : after(key, out, parent, path)
  return out
}
// Merge a list of values into each other. Later values have
// precedence.  Nodes override scalars. Node kinds (list or map)
// override each other, and do *not* merge.  The first element is
// modified; the others are not.
function merge(val, maxdepth) {
  // const md: number = null == maxdepth ? MAXDEPTH : maxdepth < 0 ? 0 : maxdepth
  const md = slice(maxdepth ?? MAXDEPTH, 0)
  let out = NONE
  // Handle edge cases.
  if (!islist(val)) {
    return val
  }
  const list = val
  const lenlist = list.length
  if (0 === lenlist) {
    return NONE
  } else if (1 === lenlist) {
    return list[0]
  }
  // Merge a list of values.
  out = getprop(list, 0, {})
  for (let oI = 1; oI < lenlist; oI++) {
    let obj = list[oI]
    if (!isnode(obj)) {
      // Nodes win.
      out = obj
    } else {
      // Current value at path end in overriding node.
      let cur = [out]
      // Current value at path end in destination node.
      let dst = [out]
      function before(key, val, _parent, path) {
        const pI = size(path)
        if (md <= pI) {
          setprop(cur[pI - 1], key, val)
        }
        // Scalars just override directly.
        else if (!isnode(val)) {
          cur[pI] = val
        }
        // Descend into override node - Set up correct target in `after` function.
        else {
          // Descend into destination node using same key.
          dst[pI] = 0 < pI ? getprop(dst[pI - 1], key) : dst[pI]
          const tval = dst[pI]
          const vtype = typify(val)
          // Matching override and destination so continue with their values.
          if (vtype === typify(tval)) {
            cur[pI] = tval
          }
          // Otherwise the override wins: a plain node is copied, taking
          // nothing from the destination, so no later merge writes into it.
          else if (0 === (T_instance & vtype)) {
            cur[pI] = islist(val) ? [] : {}
            dst[pI] = NONE
          }
          // A class instance is kept as is, so there is nothing to descend.
          else {
            cur[pI] = val
            val = NONE
          }
        }
        return val
      }
      function after(key, _val, parent, path) {
        const cI = size(path)
        const target = cur[cI - 1]
        const value = cur[cI]
        setprop(target, key, value)
        // walk writes this back into the override, so below the root it is
        // the override's own child (_lookup keeps a null, getprop would not).
        return 0 === cI ? value : _lookup(parent, key)
      }
      // Walk overriding node, creating paths in output as needed.
      out = walk(obj, before, after, maxdepth)
      // console.log('WALK-DONE', out, obj)
    }
  }
  if (0 === md) {
    out = getelem(list, -1)
    out = islist(out) ? [] : ismap(out) ? {} : out
  }
  return out
}
// Set a value using a path. Missing path parts are created.
// String paths create only maps. Use a string list to create list  parts.
function setpath(store, path, val, injdef) {
  // Same contract as setprop/delprop: a condensed store is immutable.
  if (iscondensed(store)) {
    throw new Error(
      'struct: condensed structures are immutable - ' + 'expand() first, then modify the copy',
    )
  }
  const pathType = typify(path)
  const parts =
    0 < (T_list & pathType)
      ? path
      : 0 < (T_string & pathType)
        ? path.split(S_DT)
        : 0 < (T_number & pathType)
          ? [path]
          : NONE
  if (NONE === parts) {
    return NONE
  }
  const base = getprop(injdef, S_base)
  const numparts = size(parts)
  let parent = getprop(store, base, store)
  for (let pI = 0; pI < numparts - 1; pI++) {
    const partKey = getelem(parts, pI)
    let nextParent = getprop(parent, partKey)
    if (!isnode(nextParent)) {
      nextParent = 0 < (T_number & typify(getelem(parts, pI + 1))) ? [] : {}
      setprop(parent, partKey, nextParent)
    }
    parent = nextParent
  }
  if (DELETE === val) {
    delprop(parent, getelem(parts, -1))
  } else {
    setprop(parent, getelem(parts, -1), val)
  }
  return parent
}
function getpath(store, path, injdef) {
  // Operate on a string array.
  let parts = NONE
  if (islist(path)) {
    parts = []
    for (const part of path) {
      if (S_number === typeof part) {
        parts.push(S_MT + part)
      } else if (S_string === typeof part) {
        parts.push(part)
      } else {
        return NONE
      }
    }
  } else if (S_string === typeof path) {
    parts = path.split(S_DT)
  } else if (S_number === typeof path) {
    parts = [S_MT + path]
  }
  if (NONE === parts) {
    return NONE
  }
  // TRANSPARENT CONDENSED READ. A condensed store answers the same path with
  // the same value as the ordinary node it was built from - the caller does
  // not need to know which it holds. Only the nodes ON the path are touched,
  // so this never materialises the whole structure.
  if (iscondensed(store)) {
    // The fast path applies only when there are no injection options to
    // honour. base/dparent/dpath/meta change what the walk below resolves
    // against, and silently ignoring them would make a condensed store
    // answer differently from the node it was built from - the opposite of
    // the transparent-read contract. Rare enough to be worth materialising.
    if (null == injdef || null == getprop(injdef, S_base)) {
      const found = condenseResolve(store, store[S_condroot], parts)
      const val = 0 > found ? undefined : condenseMaterialise(store, found)
      // Group A null-as-absent: an ordinary getpath observes a stored null
      // through getprop and reports it as absent, so this must too.
      return null == val ? undefined : val
    }
    store = expand(store)
  }
  // let root = store
  let val = store
  const base = getprop(injdef, S_base)
  const src = getprop(store, base, store)
  const numparts = size(parts)
  const dparent = getprop(injdef, 'dparent')
  // An empty path (incl empty string) just finds the store.
  if (null == path || null == store || (1 === numparts && S_MT === parts[0])) {
    val = src
  } else if (0 < numparts) {
    // Check for $ACTIONs
    if (1 === numparts) {
      val = getprop(store, parts[0])
    }
    if (!isfunc(val)) {
      val = src
      const m = parts[0].match(R_META_PATH)
      if (m && injdef && injdef.meta) {
        val = getprop(injdef.meta, m[1])
        parts[0] = m[3]
      }
      const dpath = getprop(injdef, 'dpath')
      for (let pI = 0; NONE !== val && pI < numparts; pI++) {
        let part = parts[pI]
        if (injdef && S_DKEY === part) {
          part = getprop(injdef, S_key)
        } else if (injdef && part.startsWith('$GET:')) {
          // $GET:path$ -> get store value, use as path part (string)
          part = stringify(getpath(src, slice(part, 5, -1)))
        } else if (injdef && part.startsWith('$REF:')) {
          // $REF:refpath$ -> get spec value, use as path part (string)
          part = stringify(getpath(getprop(store, S_DSPEC), slice(part, 5, -1)))
        } else if (injdef && part.startsWith('$META:')) {
          // $META:metapath$ -> get meta value, use as path part (string)
          part = stringify(getpath(getprop(injdef, 'meta'), slice(part, 6, -1)))
        }
        // $$ escapes $ (skip the regex for the common no-`$$` segment).
        if (-1 !== part.indexOf('$$')) {
          part = part.replace(R_DOUBLE_DOLLAR, '$')
        }
        if (S_MT === part) {
          let ascends = 0
          while (S_MT === parts[1 + pI]) {
            ascends++
            pI++
          }
          if (injdef && 0 < ascends) {
            if (pI === parts.length - 1) {
              ascends--
            }
            if (0 === ascends) {
              val = dparent
            } else {
              // const fullpath = slice(dpath, 0 - ascends).concat(parts.slice(pI + 1))
              const fullpath = flatten([slice(dpath, 0 - ascends), parts.slice(pI + 1)])
              if (ascends <= size(dpath)) {
                val = getpath(store, fullpath)
              } else {
                val = NONE
              }
              break
            }
          } else {
            val = dparent
          }
        } else {
          val = getprop(val, part)
        }
      }
    }
  }
  // Inj may provide a custom handler to modify found value.
  const handler = getprop(injdef, 'handler')
  if (null != injdef && isfunc(handler)) {
    const ref = pathify(path)
    val = handler(injdef, val, ref, store)
  }
  // console.log('GETPATH', path, val)
  return val
}
// Inject values from a data store into a node recursively, resolving
// paths against the store, or current if they are local. The modify
// argument allows custom modification of the result.  The inj
// (Injection) argument is used to maintain recursive state.
function inject(val, store, injdef) {
  const valtype = typeof val
  let inj = injdef
  // Create state if at root of injection.  The input value is placed
  // inside a virtual parent holder to simplify edge cases.
  if (NONE === injdef || null == injdef.mode) {
    // Set up state assuming we are starting in the virtual parent.
    inj = new Injection(val, { [S_DTOP]: val })
    inj.dparent = store
    inj.errs = getprop(store, S_DERRS, [])
    inj.meta.__d = 0
    if (NONE !== injdef) {
      inj.modify = null == injdef.modify ? inj.modify : injdef.modify
      inj.extra = null == injdef.extra ? inj.extra : injdef.extra
      inj.meta = null == injdef.meta ? inj.meta : injdef.meta
      inj.handler = null == injdef.handler ? inj.handler : injdef.handler
    }
  }
  inj.descend()
  // console.log('INJ-START', val, inj.mode, inj.key, inj.val,
  //  't=', inj.path, 'P=', inj.parent, 'dp=', inj.dparent, 'ST=', store.$TOP)
  inj.named = false
  // Descend into node.
  if (isnode(val)) {
    // Keys are sorted alphanumerically to ensure determinism.
    // Injection transforms ($FOO) are processed *after* other keys.
    // NOTE: the optional digits suffix of the transform can thus be
    // used to order the transforms.
    let nodekeys
    nodekeys = keysof(val)
    if (ismap(val)) {
      const named = filter(nodekeys, (n) => !n[1].includes(S_BDS))
      nodekeys = flatten([named, filter(nodekeys, (n) => n[1].includes(S_BDS))])
      inj.named = 0 < size(named)
    } else {
      nodekeys = keysof(val)
    }
    // Each child key-value pair is processed in three injection phases:
    // 1. inj.mode=M_KEYPRE - Key string is injected, returning a possibly altered key.
    // 2. inj.mode=M_VAL - The child value is injected.
    // 3. inj.mode=M_KEYPOST - Key string is injected again, allowing child mutation.
    for (let nkI = 0; nkI < nodekeys.length; nkI++) {
      const childinj = inj.child(nkI, nodekeys)
      const nodekey = childinj.key
      childinj.mode = M_KEYPRE
      // Peform the key:pre mode injection on the child key.
      const prekey = _injectstr(nodekey, store, childinj)
      // The injection may modify child processing.
      nkI = childinj.keyI
      nodekeys = childinj.keys
      // Prevent further processing by returning an undefined prekey
      if (NONE !== prekey) {
        childinj.val = getprop(val, prekey)
        childinj.mode = M_VAL
        // Perform the val mode injection on the child value.
        // NOTE: return value is not used.
        inject(childinj.val, store, childinj)
        // The injection may modify child processing.
        nkI = childinj.keyI
        nodekeys = childinj.keys
        // Peform the key:post mode injection on the child key.
        childinj.mode = M_KEYPOST
        _injectstr(nodekey, store, childinj)
        // The injection may modify child processing.
        nkI = childinj.keyI
        nodekeys = childinj.keys
      }
    }
    if (islist(val)) {
      let kept = 0
      for (let i = 0; i < val.length; i++) {
        if (SKIP !== val[i]) {
          val[kept++] = val[i]
        }
      }
      val.length = kept
    }
  }
  // Inject paths into string scalars.
  else if (S_string === valtype) {
    inj.mode = M_VAL
    val = _injectstr(val, store, inj)
    if (SKIP !== val) {
      inj.setval(val)
    }
  }
  // Custom modification.
  if (inj.modify && SKIP !== val) {
    let mkey = inj.key
    let mparent = inj.parent
    let mval = getprop(mparent, mkey)
    inj.modify(SKIP === mval ? NONE : mval, mkey, mparent, inj, store)
  }
  // console.log('INJ-VAL', val)
  inj.val = val
  // Original val reference may no longer be correct.
  // This return value is only used as the top level result.
  return _lookup(inj.parent, S_DTOP)
}
// The transform_* functions are special command inject handlers (see Injector).
// Delete a key from a map or list.
const transform_DELETE = (inj) => {
  inj.setval(NONE)
  return NONE
}
// Copy value from source data.
const transform_COPY = (inj, _val) => {
  const ijname = 'COPY'
  if (!checkPlacement(M_VAL, ijname, T_any, inj)) {
    return NONE
  }
  let out = getprop(inj.dparent, inj.key)
  inj.setval(out)
  return out
}
// As a value, inject the key of the parent node.
// As a key, defined the name of the key property in the source object.
const transform_KEY = (inj) => {
  const { mode, path, parent } = inj
  // Do nothing in val mode - not an error.
  if (M_VAL !== mode) {
    return NONE
  }
  // Key is defined by $KEY meta property.
  const keyspec = _lookup(parent, S_BKEY)
  if (NONE !== keyspec) {
    delprop(parent, S_BKEY)
    return _lookup(inj.dparent, keyspec)
  }
  // Key is defined within general purpose $META object.
  return _lookup(_lookup(parent, S_BANNO), S_KEY) ?? getelem(path, -2)
}
// Annotate node.  Does nothing itself, just used by
// other injectors, and is removed when called.
const transform_ANNO = (inj) => {
  const { parent } = inj
  delprop(parent, S_BANNO)
  return NONE
}
// Merge a list of objects into the current object.
// Must be a key in an object. The value is merged over the current object.
// If the value is an array, the elements are first merged using `merge`.
// If the value is the empty string, merge the top level store.
// Format: { '`$MERGE`': '`source-path`' | ['`source-paths`', ...] }
const transform_MERGE = (inj) => {
  const { mode, key, parent } = inj
  // Ensures $MERGE is removed from parent list (val mode).
  let out = NONE
  if (M_KEYPRE === mode) {
    out = key
  }
  // Operate after child values have been transformed.
  else if (M_KEYPOST === mode) {
    out = key
    let args = getprop(parent, key)
    args = Array.isArray(args) ? args : [args]
    // Remove the $MERGE command from a parent map.
    inj.setval(NONE)
    // Literals in the parent have precedence, but we still merge onto
    // the parent object, so that node tree references are not changed.
    const mergelist = flatten([[parent], args, [clone(parent)]])
    merge(mergelist)
  }
  return out
}
// Convert a node to a list.
// Format: ['`$EACH`', '`source-path-of-node`', child-template]
const transform_EACH = (inj, _val, _ref, store) => {
  const ijname = 'EACH'
  if (!checkPlacement(M_VAL, ijname, T_list, inj)) {
    return NONE
  }
  // Remove remaining keys to avoid spurious processing.
  slice(inj.keys, 0, 1, true)
  // const [err, srcpath, child] = injectorArgs([T_string, T_any], inj)
  const [err, srcpath, child] = injectorArgs([T_string, T_any], slice(inj.parent, 1))
  if (NONE !== err) {
    inj.errs.push('$' + ijname + ': ' + err)
    return NONE
  }
  // Source data.
  const srcstore = getprop(store, inj.base, store)
  const src = getpath(srcstore, srcpath, inj)
  const srctype = typify(src)
  // Create parallel data structures:
  // source entries :: child templates
  let tcur = []
  let tval = []
  const tkey = getelem(inj.path, -2)
  const target = getelem(inj.nodes, -2, () => getelem(inj.nodes, -1))
  // Create clones of the child template for each value of the current soruce.
  if (0 < (T_list & srctype)) {
    tval = items(src, () => clone(child))
  } else if (0 < (T_map & srctype)) {
    tval = items(src, (n) =>
      merge(
        [
          clone(child),
          // Make a note of the key for $KEY transforms.
          { [S_BANNO]: { KEY: n[0] } },
        ],
        1,
      ),
    )
  }
  let rval = []
  if (0 < size(tval)) {
    tcur = null == src ? NONE : Object.values(src)
    const ckey = getelem(inj.path, -2)
    const tpath = slice(inj.path, -1)
    const dpath = flatten([S_DTOP, srcpath.split(S_DT), '$:' + ckey])
    // Parent structure.
    tcur = { [ckey]: tcur }
    if (1 < size(tpath)) {
      const pkey = getelem(inj.path, -3, S_DTOP)
      tcur = { [pkey]: tcur }
      dpath.push('$:' + pkey)
    }
    const tinj = inj.child(0, [ckey])
    tinj.path = tpath
    tinj.nodes = slice(inj.nodes, -1)
    tinj.parent = getelem(tinj.nodes, -1)
    setprop(tinj.parent, ckey, tval)
    tinj.val = tval
    tinj.dpath = dpath
    tinj.dparent = tcur
    inject(tval, store, tinj)
    rval = tinj.val
  }
  // _updateAncestors(inj, target, tkey, rval)
  setprop(target, tkey, rval)
  // Prevent callee from damaging first list entry (since we are in `val` mode).
  return rval[0]
}
// Convert a node to a map.
// Format: { '`$PACK`':['source-path', child-template]}
const transform_PACK = (inj, _val, _ref, store) => {
  const { key, path, parent, nodes } = inj
  const ijname = 'PACK'
  if (!checkPlacement(M_KEYPRE, ijname, T_map, inj)) {
    return NONE
  }
  // Get arguments.
  const args = getprop(parent, key)
  const [err, srcpath, origchildspec] = injectorArgs([T_string, T_any], args)
  if (NONE !== err) {
    inj.errs.push('$' + ijname + ': ' + err)
    return NONE
  }
  // Find key and target node.
  const tkey = getelem(path, -2)
  const pathsize = size(path)
  const target = getelem(nodes, pathsize - 2, () => getelem(nodes, pathsize - 1))
  // Source data
  const srcstore = getprop(store, inj.base, store)
  let src = getpath(srcstore, srcpath, inj)
  // Prepare source as a list.
  if (!islist(src)) {
    if (ismap(src)) {
      src = items(src, (item) => {
        setprop(item[1], S_BANNO, { KEY: item[0] })
        return item[1]
      })
    } else {
      src = NONE
    }
  }
  if (null == src) {
    return NONE
  }
  // Get keypath.
  const keypath = getprop(origchildspec, S_BKEY)
  const childspec = delprop(origchildspec, S_BKEY)
  const child = getprop(childspec, S_BVAL, childspec)
  // Build parallel target object.
  let tval = {}
  items(src, (item) => {
    const srckey = item[0]
    const srcnode = item[1]
    let key = srckey
    if (NONE !== keypath) {
      if (keypath.startsWith('`')) {
        key = inject(keypath, merge([{}, store, { $TOP: srcnode }], 1))
      } else {
        key = getpath(srcnode, keypath, inj)
      }
    }
    const tchild = clone(child)
    setprop(tval, key, tchild)
    const anno = getprop(srcnode, S_BANNO)
    if (NONE === anno) {
      delprop(tchild, S_BANNO)
    } else {
      setprop(tchild, S_BANNO, anno)
    }
  })
  let rval = {}
  if (!isempty(tval)) {
    // Build parallel source object.
    let tsrc = {}
    src.reduce((a, n, i) => {
      let kn =
        null == keypath
          ? i
          : keypath.startsWith('`')
            ? inject(keypath, merge([{}, store, { $TOP: n }], 1))
            : getpath(n, keypath, inj)
      setprop(a, kn, n)
      return a
    }, tsrc)
    const tpath = slice(inj.path, -1)
    const ckey = getelem(inj.path, -2)
    const dpath = flatten([S_DTOP, srcpath.split(S_DT), '$:' + ckey])
    let tcur = { [ckey]: tsrc }
    if (1 < size(tpath)) {
      const pkey = getelem(inj.path, -3, S_DTOP)
      tcur = { [pkey]: tcur }
      dpath.push('$:' + pkey)
    }
    const tinj = inj.child(0, [ckey])
    tinj.path = tpath
    tinj.nodes = slice(inj.nodes, -1)
    tinj.parent = getelem(tinj.nodes, -1)
    tinj.val = tval
    tinj.dpath = dpath
    tinj.dparent = tcur
    inject(tval, store, tinj)
    rval = tinj.val
  }
  // _updateAncestors(inj, target, tkey, rval)
  setprop(target, tkey, rval)
  // Drop transform key.
  return NONE
}
// Reference original spec (enables recursice transformations)
// Format: ['`$REF`', '`spec-path`']
const transform_REF = (inj, _val, _ref, store) => {
  if (M_VAL !== inj.mode) {
    return NONE
  }
  // ['`$REF`', 'ref-path']: a relative path starts where this slot is, so .x is a sibling.
  const refpath = _lookup(inj.parent, 1)
  inj.keyI = size(inj.keys)
  // Spec reference.
  const spec = getprop(store, S_DSPEC)()
  const dpath = slice(inj.path, 1, -2)
  const refinj = { dpath, dparent: getpath(spec, dpath) }
  let ref = getpath(spec, refpath, refinj)
  // A chain of references that comes back to a path it has named names nothing.
  const seen = [refpath]
  for (let next = ref; islist(next) && '`$REF`' === next[0];) {
    if (seen.includes(next[1])) {
      ref = NONE
      break
    }
    seen.push(next[1])
    next = getpath(spec, next[1], refinj)
  }
  let hasSubRef = false
  if (isnode(ref)) {
    walk(ref, (_k, v) => {
      if ('`$REF`' === v) {
        hasSubRef = true
      }
      return v
    })
  }
  // A recursive reference stops where the data does.
  const tval = getpath(store, slice(inj.path, -1))
  const rval = !hasSubRef || NONE !== tval ? clone(ref) : NONE
  // The enclosing loop injects the referenced spec in this list's place, so
  // neither this pass nor this element leaves a value for modify to check.
  const grandparent = inj.setval(rval, 2)
  const prior = inj.prior
  if (prior) {
    prior.modify = NONE
    if (islist(grandparent) || NONE !== rval) {
      prior.keyI--
    }
  }
  return SKIP
}
const transform_FORMAT = (inj, _val, _ref, store) => {
  // console.log('FORMAT-START', inj, _val)
  // Remove remaining keys to avoid spurious processing.
  slice(inj.keys, 0, 1, true)
  if (M_VAL !== inj.mode) {
    return NONE
  }
  // Get arguments: ['`$FORMAT`', 'name', child].
  // TODO: EACH and PACK should accept customm functions too
  const name = _lookup(inj.parent, 1)
  const child = _lookup(inj.parent, 2)
  // Source data.
  const tkey = getelem(inj.path, -2)
  const target = getelem(inj.nodes, -2, () => getelem(inj.nodes, -1))
  const cinj = injectChild(child, store, inj)
  const resolved = cinj.val
  let formatter = 0 < (T_function & typify(name)) ? name : getprop(FORMATTER, name)
  if (NONE === formatter) {
    inj.errs.push('$FORMAT: unknown format: ' + stringify(name) + '.')
    return NONE
  }
  let out = walk(resolved, formatter)
  setprop(target, tkey, out)
  // _updateAncestors(inj, target, tkey, out)
  return out
}
const FORMATTER = {
  identity: (_k, v) => v,
  upper: (_k, v) => (isnode(v) ? v : ('' + v).toUpperCase()),
  lower: (_k, v) => (isnode(v) ? v : ('' + v).toLowerCase()),
  string: (_k, v) => (isnode(v) ? v : '' + v),
  number: (_k, v) => {
    if (isnode(v)) {
      return v
    } else {
      let n = Number(v)
      if (isNaN(n)) {
        n = 0
      }
      return n
    }
  },
  integer: (_k, v) => {
    if (isnode(v)) {
      return v
    } else {
      let n = Number(v)
      if (isNaN(n)) {
        n = 0
      }
      return n | 0
    }
  },
  concat: (k, v) =>
    null == k && islist(v)
      ? join(
          items(v, (n) => (isnode(n[1]) ? S_MT : S_MT + n[1])),
          S_MT,
        )
      : v,
}
const transform_APPLY = (inj, _val, _ref, store) => {
  const ijname = 'APPLY'
  if (!checkPlacement(M_VAL, ijname, T_list, inj)) {
    return NONE
  }
  // const [err, apply, child] = injectorArgs([T_function, T_any], inj)
  const [err, apply, child] = injectorArgs([T_function, T_any], slice(inj.parent, 1))
  if (NONE !== err) {
    inj.errs.push('$' + ijname + ': ' + err)
    return NONE
  }
  const tkey = getelem(inj.path, -2)
  const target = getelem(inj.nodes, -2, () => getelem(inj.nodes, -1))
  const cinj = injectChild(child, store, inj)
  const resolved = cinj.val
  const out = apply(resolved, store, cinj)
  setprop(target, tkey, out)
  return out
}
// Transform data using spec.
// Only operates on static JSON-like data.
// Arrays are treated as if they are objects with indices as keys.
function transform(
  data, // Source data to transform into new data (original not mutated)
  spec, // Transform specification; output follows this shape
  injdef,
) {
  // Clone the spec so that the clone can be modified in place as the transform result.
  const origspec = spec
  spec = clone(origspec)
  const extra = injdef?.extra
  const collect = null != injdef?.errs
  const errs = injdef?.errs || []
  const extraTransforms = {}
  const extraData =
    null == extra
      ? NONE
      : items(extra).reduce(
          (a, n) => (n[0].startsWith(S_DS) ? (extraTransforms[n[0]] = n[1]) : (a[n[0]] = n[1]), a),
          {},
        )
  // Without extra data the clone is already a private copy, so no merge.
  const dataClone = isempty(extraData) ? clone(data) : merge([clone(extraData), clone(data)])
  // Define a top level store that provides transform operations.
  const store = merge(
    [
      {
        // The inject function recognises this special location for the root of the source data.
        // NOTE: to escape data that contains "`$FOO`" keys at the top level,
        // place that data inside a holding map: { myholder: mydata }.
        $TOP: dataClone,
        $SPEC: () => origspec,
        // Escape backtick (this also works inside backticks).
        $BT: () => S_BT,
        // Escape dollar sign (this also works inside backticks).
        $DS: () => S_DS,
        // Insert current date and time as an ISO string.
        $WHEN: () => new Date().toISOString(),
        $DELETE: transform_DELETE,
        $COPY: transform_COPY,
        $KEY: transform_KEY,
        $ANNO: transform_ANNO,
        $MERGE: transform_MERGE,
        $EACH: transform_EACH,
        $PACK: transform_PACK,
        $REF: transform_REF,
        $FORMAT: transform_FORMAT,
        $APPLY: transform_APPLY,
      },
      // Custom extra transforms, if any.
      extraTransforms,
      {
        $ERRS: errs,
      },
    ],
    1,
  )
  const out = inject(spec, store, injdef)
  const generr = 0 < size(errs) && !collect
  if (generr) {
    throw new Error(join(errs, ' | '))
  }
  return out
}
// A required string value. NOTE: Rejects empty strings.
const validate_STRING = (inj) => {
  let out = _lookup(inj.dparent, inj.key)
  const t = typify(out)
  if (0 === (T_string & t)) {
    let msg = _invalidTypeMsg(inj.path, S_string, t, out, 'V1010')
    inj.errs.push(msg)
    return out
  }
  if (S_MT === out) {
    let msg = 'Empty string at ' + pathify(inj.path, 1)
    inj.errs.push(msg)
    return out
  }
  return out
}
const validate_TYPE = (inj, _val, ref) => {
  const tname = slice(ref, 1).toLowerCase()
  // $NIL is absent or null.
  const typev = (1 << (31 - TYPENAME.indexOf(tname))) | (S_nil === tname ? T_null : 0)
  let out = _lookup(inj.dparent, inj.key)
  const t = typify(out)
  // console.log('TYPE', tname, typev, tn(typev), 'O=', t, tn(t), out, 'C=', t & typev)
  if (0 === (t & typev)) {
    inj.errs.push(_invalidTypeMsg(inj.path, tname, t, out, 'V1001'))
    return out
  }
  return out
}
// Allow any value.
const validate_ANY = (inj) => {
  let out = _lookup(inj.dparent, inj.key)
  return out
}
// Specify child values for map or list.
// Map syntax: {'`$CHILD`': child-template }
// List syntax: ['`$CHILD`', child-template ]
const validate_CHILD = (inj) => {
  const { mode, key, parent, keys, path } = inj
  // Setup data structures for validation by cloning child template.
  // Map syntax.
  if (M_KEYPRE === mode) {
    const childtm = _lookup(parent, key)
    // Get corresponding current object.
    const pkey = getelem(path, -2)
    let tval = getprop(inj.dparent, pkey)
    if (NONE == tval) {
      tval = {}
    } else if (!ismap(tval)) {
      // _validation reports the mismatch, once.
      return NONE
    }
    const ckeys = _ownkeys(inj, tval)
    for (let ckey of ckeys) {
      setprop(parent, ckey, clone(childtm))
      // NOTE: modifying inj! This extends the child value loop in inject.
      keys.push(ckey)
    }
    // Remove $CHILD to cleanup ouput.
    inj.setval(NONE)
    return NONE
  }
  // List syntax.
  if (M_VAL === mode) {
    if (!islist(parent)) {
      // $CHILD was not inside a list.
      inj.errs.push('Invalid $CHILD as value')
      return NONE
    }
    const childtm = getprop(parent, 1)
    if (NONE === inj.dparent) {
      // Empty list as default.
      // parent.length = 0
      slice(parent, 0, 0, true)
      return NONE
    }
    if (!islist(inj.dparent)) {
      inj.keyI = size(parent)
      return inj.dparent
    }
    // Clone children and reset inj key index.
    // The inject child loop will now iterate over the cloned children,
    // validating them against the current list values.
    items(inj.dparent, (n) => setprop(parent, n[0], clone(childtm)))
    slice(parent, 0, inj.dparent.length, true)
    // NOTE: modifying inj! This extends the child value loop in inject
    // to cover every cloned child.
    for (let ckeyI = size(keys); ckeyI < size(parent); ckeyI++) {
      keys.push(strkey(ckeyI))
    }
    // Restart the child value loop at the first element (the loop
    // increments keyI on resume) so that the first element is also
    // validated against the child template.
    inj.keyI = -1
    // SKIP leaves the cloned child template in place at the first
    // element so the resumed loop can validate it.
    return SKIP
  }
  return NONE
}
// The members a spec does not name: the map form is a key, the list form a
// tuple's last item. Each places clones of its spec for the loop to check.
const validate_REST = (inj) => {
  const { mode, key, parent, keys, path } = inj
  if (M_KEYPRE === mode) {
    const resttm = _lookup(parent, key)
    const tval = getprop(inj.dparent, getelem(path, -2))
    if (ismap(tval)) {
      for (const ckey of _ownkeys(inj, tval)) {
        if (!keys.includes(ckey)) {
          setprop(parent, ckey, clone(resttm))
          keys.push(ckey)
        }
      }
    }
    inj.setval(NONE)
    return NONE
  }
  const prior = inj.prior
  if (M_VAL !== mode || NONE === prior || !islist(prior.parent) || 0 !== inj.keyI) {
    inj.errs.push(_restmsg(slice(path, 1), ' must be the last element of an array.'))
    return NONE
  }
  inj.keyI = size(keys)
  prior.modify = NONE
  const tuple = prior.parent
  const slot = _listkey(prior.key)
  const dlist = prior.dparent
  const numitems = islist(dlist) ? size(dlist) : 0
  if (numitems <= slot) {
    inj.setval(NONE, 2)
    return SKIP
  }
  const resttm = _lookup(parent, 1)
  for (let i = slot; i < numitems; i++) {
    setprop(tuple, i, clone(resttm))
  }
  for (let i = size(prior.keys); i < numitems; i++) {
    prior.keys.push(strkey(i))
  }
  prior.keyI--
  return SKIP
}
function _restmsg(path, problem) {
  return 'The $REST validator at field ' + pathify(path) + problem
}
const validate_EXACT = (inj) => {
  const { mode, parent, key, keyI } = inj
  // Only operate in val mode, since parent is a list.
  if (M_VAL === mode) {
    if (!islist(parent) || 0 !== keyI) {
      inj.errs.push(
        'The $EXACT validator at field ' +
          pathify(inj.path, 1, 1) +
          ' must be the first element of an array.',
      )
      return
    }
    const cval = _slotval(inj)
    inj.keyI = size(inj.keys)
    // Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
    inj.setval(cval, 2)
    inj.path = slice(inj.path, 0, -1)
    let tvals = slice(parent, 1)
    if (0 === size(tvals)) {
      inj.errs.push(
        'The $EXACT validator at field ' +
          pathify(inj.path, 1, 1) +
          ' must have at least one argument.',
      )
      return SKIP
    }
    // See if we can find an exact value match.
    for (let tval of tvals) {
      if (_deepequal(tval, cval)) {
        return SKIP
      }
    }
    // There was no match.
    const valdesc = replace(
      join(
        items(tvals, (n) => stringify(n[1])),
        ', ',
      ),
      R_TRANSFORM_NAME,
      (_m, p1) => p1.toLowerCase(),
    )
    inj.errs.push(
      _invalidTypeMsg(
        inj.path,
        (1 < size(inj.path) ? '' : 'value ') +
          'exactly equal to ' +
          (1 === size(tvals) ? '' : 'one of ') +
          valdesc,
        typify(cval),
        cval,
        'V0110',
      ),
    )
    return SKIP
  } else {
    delprop(parent, key)
  }
}
// Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
// count is an integer, or a map holding min, max or both.
const validate_NOF = (inj, _val, _ref, store) => _validatecount(inj, store, '$NOF', true)
// Every spec admits the value: ['`$ALL`', spec, ...].
const validate_ALL = (inj, _val, _ref, store) => _validatecount(inj, store, '$ALL', false)
// The counting list directives. Without a count, every spec has to admit.
function _validatecount(inj, store, name, counted) {
  const { mode, parent, keyI } = inj
  if (M_VAL !== mode) {
    return NONE
  }
  if (!islist(parent) || 0 !== keyI) {
    inj.errs.push(
      'The ' +
        name +
        ' validator at field ' +
        pathify(inj.path, 1, 1) +
        ' must be the first element of an array.',
    )
    return NONE
  }
  const cval = _slotval(inj)
  inj.keyI = size(inj.keys)
  // Replace the directive's list with the data value. Each return is SKIP, so
  // that inject leaves the detached list alone and validates nothing in it.
  inj.setval(cval, 2)
  inj.path = slice(inj.path, -1)
  const count = counted ? _lookup(parent, 1) : NONE
  const tvals = slice(parent, counted ? 2 : 1)
  const numtvals = size(tvals)
  const field = 'The ' + name + ' validator at field ' + pathify(inj.path, 1)
  if (0 === numtvals) {
    inj.errs.push(
      field + (counted ? ' must have a count and' : ' must have') + ' at least one argument.',
    )
    return SKIP
  }
  const [lo, hi, countdesc] = counted ? _nofcount(count, numtvals) : [numtvals, numtvals, 'all']
  if (NONE === countdesc) {
    inj.errs.push(field + ' has an invalid count: ' + stringify(count) + '.')
    return SKIP
  }
  let admitted = 0
  for (let tI = 0; tI < numtvals; tI++) {
    const left = numtvals - tI
    // Stop once the specs left cannot change the verdict.
    if (hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi)) {
      break
    }
    if (_admits(cval, tvals[tI], inj, store)) {
      admitted++
    }
  }
  if (admitted < lo || hi < admitted) {
    const valdesc = replace(
      join(
        items(tvals, (n) => stringify(n[1])),
        ', ',
      ),
      R_TRANSFORM_NAME,
      (_m, p1) => p1.toLowerCase(),
    )
    inj.errs.push(
      _invalidTypeMsg(inj.path, countdesc + ' of ' + valdesc, typify(cval), cval, 'V0310'),
    )
  }
  return SKIP
}
// The value's length is within a bound: ['`$LEN`', bound, spec?], where the
// bound is as for a $NOF count. A string's length is in code points.
const validate_LEN = (inj, _val, _ref, store) => _validatebound(inj, store, '$LEN')
// The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
// bound holds min or gt, max or lt, or one of each.
const validate_RANGE = (inj, _val, _ref, store) => _validatebound(inj, store, '$RANGE')
const validate_LIKE = (inj, _val, _ref, store) => _validatebound(inj, store, '$LIKE')
// The bounding list directives: a bound or pattern, then at most one spec that also admits.
function _validatebound(inj, store, name) {
  const { mode, parent, keyI } = inj
  if (M_VAL !== mode) {
    return NONE
  }
  if (!islist(parent) || 0 !== keyI) {
    inj.errs.push(
      'The ' +
        name +
        ' validator at field ' +
        pathify(inj.path, 1, 1) +
        ' must be the first element of an array.',
    )
    return NONE
  }
  const cval = _slotval(inj)
  inj.keyI = size(inj.keys)
  // As for the counting directives: SKIP keeps inject off the detached list.
  inj.setval(cval, 2)
  inj.path = slice(inj.path, -1)
  const field = 'The ' + name + ' validator at field ' + pathify(inj.path, 1)
  const nargs = size(parent) - 1
  const islen = '$LEN' === name
  const islike = '$LIKE' === name
  const argname = islike ? 'pattern' : 'bound'
  if (nargs < 1 || 2 < nargs) {
    inj.errs.push(field + ' must have a ' + argname + ' and at most one spec.')
    return SKIP
  }
  const bound = _lookup(parent, 1)
  const like = islike ? _likere(bound) : NONE
  const [lo, hi, desc] = islen
    ? _lenbound(bound)
    : [0, 0, islike ? (NONE === like ? NONE : 'like /' + bound + '/') : _rangedesc(bound)]
  if (NONE === desc) {
    inj.errs.push(field + ' has an invalid ' + argname + ': ' + stringify(bound) + '.')
    return SKIP
  }
  const ctype = typify(cval)
  if (2 === nargs && !_admits(cval, _lookup(parent, 2), inj, store)) {
    const specdesc = replace(stringify(_lookup(parent, 2)), R_TRANSFORM_NAME, (_m, p1) =>
      p1.toLowerCase(),
    )
    inj.errs.push(_invalidTypeMsg(inj.path, specdesc, ctype, cval, 'V0410'))
    return SKIP
  }
  if (0 === ((islen ? T_string | T_list | T_map : islike ? T_string : T_number) & ctype)) {
    const needtype = islen ? 'string, list or map' : islike ? S_string : S_number
    inj.errs.push(_invalidTypeMsg(inj.path, needtype, ctype, cval, 'V0420'))
    return SKIP
  }
  const len = islen
    ? S_string === typeof cval
      ? Array.from(cval).length
      : size(ismap(cval) ? _ownkeys(inj, cval) : cval)
    : 0
  const inbound = islen
    ? lo <= len && (-1 === hi || len <= hi)
    : islike
      ? re_test(like, cval)
      : _inrange(bound, cval)
  if (!inbound) {
    const needtype = (1 < size(inj.path) ? '' : 'value ') + desc
    inj.errs.push(_invalidTypeMsg(inj.path, needtype, ctype, cval, 'V0430'))
  }
  return SKIP
}
// The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
// which are absent when the bound is invalid.
function _lenbound(bound) {
  const [lo, hi, countdesc] = _nofcount(bound, -1)
  if (NONE === countdesc) {
    return [0, 0, NONE]
  }
  const desc =
    'of length ' +
    (lo === hi ? lo : -1 === hi ? 'at least ' + lo : 0 === lo ? 'at most ' + hi : lo + ' to ' + hi)
  return [lo, hi, desc]
}
// A $LIKE pattern compiled by the port's own regex engine; absent unless it compiles.
function _likere(pattern) {
  if (S_string !== typeof pattern) {
    return NONE
  }
  try {
    return re_compile(pattern)
  } catch {
    return NONE
  }
}
// The words for a $RANGE bound, which are absent when the bound is invalid.
function _rangedesc(bound) {
  if (!ismap(bound)) {
    return NONE
  }
  const min = _lookup(bound, 'min')
  const max = _lookup(bound, 'max')
  const gt = _lookup(bound, 'gt')
  const lt = _lookup(bound, 'lt')
  const lower = NONE === min ? gt : min
  const upper = NONE === max ? lt : max
  const isnum = (n) => NONE === n || 0 < (T_number & typify(n))
  const valid =
    0 < size(bound) &&
    size(bound) === [min, max, gt, lt].filter((n) => NONE !== n).length &&
    (NONE === min || NONE === gt) &&
    (NONE === max || NONE === lt) &&
    isnum(min) &&
    isnum(max) &&
    isnum(gt) &&
    isnum(lt) &&
    (NONE === lower || NONE === upper || lower <= upper)
  if (!valid) {
    return NONE
  }
  return join(
    [
      NONE !== min
        ? 'at least ' + stringify(min)
        : NONE !== gt
          ? 'greater than ' + stringify(gt)
          : NONE,
      NONE !== max
        ? 'at most ' + stringify(max)
        : NONE !== lt
          ? 'less than ' + stringify(lt)
          : NONE,
    ],
    ' and ',
  )
}
// A number within a valid $RANGE bound.
function _inrange(bound, val) {
  const min = _lookup(bound, 'min')
  const max = _lookup(bound, 'max')
  const gt = _lookup(bound, 'gt')
  const lt = _lookup(bound, 'lt')
  return (
    (NONE === min || min <= val) &&
    (NONE === max || val <= max) &&
    (NONE === gt || gt < val) &&
    (NONE === lt || val < lt)
  )
}
// Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
const validate_KEYS = (inj, _val, _ref, store) => {
  const { mode, key, parent, path } = inj
  if (M_KEYPRE !== mode) {
    inj.errs.push(_keyonlymsg('$KEYS', path))
    return NONE
  }
  const keyspec = _lookup(parent, key)
  const tval = getprop(inj.dparent, getelem(path, -2))
  if (ismap(tval)) {
    for (const ckey of _ownkeys(inj, tval)) {
      if (!_admits(ckey, keyspec, inj, store)) {
        inj.errs.push(
          'Expected key ' +
            ckey +
            ' at field ' +
            pathify(path, 1, 1) +
            ' to match ' +
            _specdesc(keyspec) +
            '.',
        )
      }
    }
  }
  inj.setval(NONE)
  return NONE
}
// The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
// Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
const validate_MATCH = (inj) => {
  const { mode, key, parent, keys, path } = inj
  if (M_KEYPRE !== mode) {
    inj.errs.push(_keyonlymsg('$MATCH', path))
    return NONE
  }
  const matchtm = _lookup(parent, key)
  const tval = getprop(inj.dparent, getelem(path, -2))
  const field = 'The $MATCH validator at field ' + pathify(path, 1, 1)
  inj.setval(NONE)
  // Patterns name keys, so the map is closed even when they find none.
  inj.prior.named = true
  if (!ismap(matchtm)) {
    inj.errs.push(field + ' must be a map of patterns.')
    return NONE
  }
  const pats = keysof(matchtm)
  const likes = []
  for (const pat of pats) {
    const like = _likere(pat)
    if (NONE === like) {
      inj.errs.push(field + ' has an invalid pattern: ' + pat + '.')
      return NONE
    }
    likes.push(like)
  }
  if (ismap(tval)) {
    for (const ckey of _ownkeys(inj, tval)) {
      if (keys.includes(ckey)) {
        continue
      }
      const found = []
      for (let pI = 0; pI < size(pats); pI++) {
        if (re_test(likes[pI], ckey)) {
          found.push(clone(_lookup(matchtm, pats[pI])))
        }
      }
      if (0 < size(found)) {
        setprop(parent, ckey, 1 === size(found) ? found[0] : flatten([['`$ALL`'], found]))
        keys.push(ckey)
      }
    }
  }
  return NONE
}
// Definitions a $REF can name, which the data is never matched against:
// { '`$DEFS`': { name: spec, ... } }.
const validate_DEFS = (inj) => {
  if (M_KEYPRE !== inj.mode) {
    inj.errs.push(_keyonlymsg('$DEFS', inj.path))
    return NONE
  }
  inj.setval(NONE)
  return NONE
}
function _keyonlymsg(name, path) {
  return 'The ' + name + ' validator at field ' + pathify(path, 1) + ' must be a key of a map.'
}
// A spec as an error message shows it.
function _specdesc(spec) {
  return replace(stringify(spec), R_TRANSFORM_NAME, (_m, p1) => p1.toLowerCase())
}
// The number of a list's items that a spec admits is within a count:
// ['`$CONTAINS`', count, spec], where the count is as for $NOF.
const validate_CONTAINS = (inj, _val, _ref, store) => _validateitems(inj, store, '$CONTAINS')
// No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
// its map items hold equal values there: ['`$UNIQUE`', key].
const validate_UNIQUE = (inj, _val, _ref, store) => _validateitems(inj, store, '$UNIQUE')
// The list directives that read a list's items.
function _validateitems(inj, store, name) {
  const { mode, parent, keyI } = inj
  if (M_VAL !== mode) {
    return NONE
  }
  if (!islist(parent) || 0 !== keyI) {
    inj.errs.push(
      'The ' +
        name +
        ' validator at field ' +
        pathify(inj.path, 1, 1) +
        ' must be the first element of an array.',
    )
    return NONE
  }
  const cval = _slotval(inj)
  inj.keyI = size(inj.keys)
  // As for the counting directives: SKIP keeps inject off the detached list.
  inj.setval(cval, 2)
  inj.path = slice(inj.path, -1)
  const field = 'The ' + name + ' validator at field ' + pathify(inj.path, 1)
  const nargs = size(parent) - 1
  const contains = '$CONTAINS' === name
  if (contains ? 2 !== nargs : 1 < nargs) {
    inj.errs.push(
      field + (contains ? ' must have a count and one spec.' : ' must have at most one key.'),
    )
    return SKIP
  }
  const arg = _lookup(parent, 1)
  const numitems = islist(cval) ? size(cval) : 0
  const [lo, hi, countdesc] = contains ? _nofcount(arg, numitems) : [0, 0, S_MT]
  const validarg = contains
    ? NONE !== countdesc
    : 0 === nargs || (S_string === typeof arg && S_MT !== arg)
  if (!validarg) {
    inj.errs.push(
      field + ' has an invalid ' + (contains ? 'count' : 'key') + ': ' + stringify(arg) + '.',
    )
    return SKIP
  }
  if (!islist(cval)) {
    inj.errs.push(_invalidTypeMsg(inj.path, S_list, typify(cval), cval, 'V0510'))
    return SKIP
  }
  if (contains) {
    const tval = _lookup(parent, 2)
    let admitted = 0
    for (let iI = 0; iI < numitems; iI++) {
      const left = numitems - iI
      // Stop once the items left cannot change the verdict.
      if (hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi)) {
        break
      }
      if (_admits(cval[iI], tval, inj, store)) {
        admitted++
      }
    }
    if (admitted < lo || hi < admitted) {
      const needtype = 'a list containing ' + countdesc + ' of ' + _specdesc(tval)
      inj.errs.push(_invalidTypeMsg(inj.path, needtype, typify(cval), cval, 'V0520'))
    }
    return SKIP
  }
  // The values to compare, and the item each came from. With a key, an item
  // that lacks it is not compared.
  const ukey = 0 === nargs ? NONE : arg
  const uvals = []
  const uitems = []
  for (let iI = 0; iI < numitems; iI++) {
    const item = cval[iI]
    if (NONE === ukey) {
      uvals.push(item)
      uitems.push(iI)
    } else if (!ismap(item)) {
      const ipath = flatten([inj.path, strkey(iI)])
      inj.errs.push(_invalidTypeMsg(ipath, S_map, typify(item), item, 'V0610'))
    } else if (NONE !== _lookup(item, ukey)) {
      uvals.push(_lookup(item, ukey))
      uitems.push(iI)
    }
  }
  for (let bI = 1; bI < size(uvals); bI++) {
    for (let aI = 0; aI < bI; aI++) {
      if (_deepequal(uvals[aI], uvals[bI])) {
        inj.errs.push(
          'Expected unique ' +
            (NONE === ukey ? 'items' : ukey) +
            ' at field ' +
            pathify(inj.path, 1) +
            ', but ' +
            uitems[aI] +
            ' and ' +
            uitems[bI] +
            ' are both: ' +
            stringify(uvals[bI]) +
            '.',
        )
        return SKIP
      }
    }
  }
  return SKIP
}
// The spec a condition picks: ['`$IF`', cond, then, else?], then when the
// condition admits the value. The condition is read as a select query is.
const validate_IF = (inj, _val, _ref, store) => {
  const { mode, parent, keyI } = inj
  if (M_VAL !== mode) {
    return NONE
  }
  if (!islist(parent) || 0 !== keyI) {
    inj.errs.push(
      'The $IF validator at field ' +
        pathify(inj.path, 1, 1) +
        ' must be the first element of an array.',
    )
    return NONE
  }
  const cval = _slotval(inj)
  const prior = inj.prior
  const nargs = size(parent) - 1
  inj.keyI = size(inj.keys)
  if (nargs < 2 || 3 < nargs) {
    inj.setval(cval, 2)
    inj.errs.push(
      'The $IF validator at field ' +
        pathify(inj.path, 1, 1) +
        ' must have a condition, a spec, and at most one other spec.',
    )
    return SKIP
  }
  const admitted = _admitsquery(cval, _lookup(parent, 1), inj, store)
  // Without an else, a value the condition refuses stands as it is.
  if (!admitted && 2 === nargs) {
    inj.setval(cval, 2)
    return SKIP
  }
  const branch = clone(_lookup(parent, admitted ? 2 : 3))
  // The branch takes this list's place and is validated there. Neither this
  // pass nor this element leaves a value for modify to check.
  prior.modify = NONE
  if (NONE === prior.prior) {
    // A root has no enclosing loop to inject the branch, so validate it here.
    const vstore = merge([{}, store], 1)
    vstore.$TOP = cval
    const out = validate(cval, branch, { extra: vstore, errs: inj.errs, meta: inj.meta })
    inj.setval(out, 2)
  } else {
    inj.setval(branch, 2)
    prior.keyI--
  }
  return SKIP
}
// This is the "modify" argument to inject. Use this to perform
// generic validation. Runs *after* any special commands.
const _validation = (pval, key, parent, inj) => {
  if (NONE === inj) {
    return
  }
  if (SKIP === pval) {
    return
  }
  // select needs exact matches
  const exact = getprop(inj.meta, S_BEXACT, false)
  // Current val to verify.
  const cval = getprop(inj.dparent, key)
  if (NONE === inj || (!exact && NONE === cval)) {
    return
  }
  const ptype = typify(pval)
  // Skip only a whole command: any other text that holds a $ is compared.
  if (0 < (T_string & ptype) && re_test(R_COMMAND_FULL, pval)) {
    return
  }
  const ctype = typify(cval)
  // Type mismatch.
  if (ptype !== ctype && NONE !== pval) {
    inj.errs.push(_invalidTypeMsg(inj.path, typename(ptype), ctype, cval, 'V0010'))
    return
  }
  if (ismap(cval)) {
    if (!ismap(pval)) {
      inj.errs.push(_invalidTypeMsg(inj.path, typename(ptype), ctype, cval, 'V0020'))
      return
    }
    const ckeys = _ownkeys(inj, cval)
    const pkeys = keysof(pval)
    // Only a spec written as {} is open, even if named keys resolved away.
    if ((0 < size(pkeys) || inj.named) && true !== getprop(pval, '`$OPEN`')) {
      const badkeys = []
      for (let ckey of ckeys) {
        if (NONE === _lookup(pval, ckey)) {
          badkeys.push(ckey)
        }
      }
      // Closed object, so reject extra keys not in shape.
      if (0 < size(badkeys)) {
        const msg = 'Unexpected keys at field ' + pathify(inj.path, 1) + S_VIZ + join(badkeys, ', ')
        inj.errs.push(msg)
      }
    } else {
      // Object is open, so merge in extra keys.
      merge([pval, cval])
      if (isnode(pval)) {
        delprop(pval, '`$OPEN`')
      }
    }
  } else if (islist(cval)) {
    if (!islist(pval)) {
      inj.errs.push(_invalidTypeMsg(inj.path, typename(ptype), ctype, cval, 'V0030'))
    } else if (0 < size(pval)) {
      // Closed list, so reject items past the end of the shape.
      const badkeys = []
      for (let i = size(pval); i < size(cval); i++) {
        badkeys.push(strkey(i))
      }
      if (0 < size(badkeys)) {
        const msg = 'Unexpected keys at field ' + pathify(inj.path, 1) + S_VIZ + join(badkeys, ', ')
        inj.errs.push(msg)
      }
    } else {
      // Empty spec list [] means list can be open (any items).
      merge([pval, cval])
    }
  } else if (exact) {
    if (cval !== pval) {
      const pathmsg = 1 < size(inj.path) ? 'at field ' + pathify(inj.path, 1) + S_VIZ : S_MT
      inj.errs.push('Value ' + pathmsg + cval + ' should equal ' + pval + S_DT)
    }
  } else {
    // Spec value was a default, copy over data
    setprop(parent, key, cval)
  }
  return
}
// Validate a data structure against a shape specification.  The shape
// specification follows the "by example" principle.  Plain data in
// teh shape is treated as default values that also specify the
// required type.  Thus shape {a:1} validates {a:2}, since the types
// (number) match, but not {a:'A'}.  Shape {a;1} against data {}
// returns {a:1} as a=1 is the default value of the a key.  Special
// validation commands (in the same syntax as transform ) are also
// provided to specify required values.  Thus shape {a:'`$STRING`'}
// validates {a:'A'} but not {a:1}. Empty map or list means the node
// is open, and if missing an empty default is inserted.
function validate(
  data, // Source data to transform into new data (original not mutated)
  spec, // Transform specification; output follows this shape
  injdef,
) {
  const extra = injdef?.extra
  const collect = null != injdef?.errs
  const errs = injdef?.errs || []
  const store = merge(
    [
      {
        // Remove the transform commands.
        $DELETE: null,
        $COPY: null,
        $KEY: null,
        $META: null,
        $MERGE: null,
        $EACH: null,
        $PACK: null,
        $STRING: validate_STRING,
        $NUMBER: validate_TYPE,
        $INTEGER: validate_TYPE,
        $DECIMAL: validate_TYPE,
        $BOOLEAN: validate_TYPE,
        $NULL: validate_TYPE,
        $NIL: validate_TYPE,
        $MAP: validate_TYPE,
        $LIST: validate_TYPE,
        $FUNCTION: validate_TYPE,
        $INSTANCE: validate_TYPE,
        $ANY: validate_ANY,
        $CHILD: validate_CHILD,
        $EXACT: validate_EXACT,
        $NOF: validate_NOF,
        $ALL: validate_ALL,
        $LEN: validate_LEN,
        $RANGE: validate_RANGE,
        $LIKE: validate_LIKE,
        $REST: validate_REST,
        $KEYS: validate_KEYS,
        $MATCH: validate_MATCH,
        $CONTAINS: validate_CONTAINS,
        $UNIQUE: validate_UNIQUE,
        $IF: validate_IF,
        $DEFS: validate_DEFS,
      },
      getdef(extra, {}),
      // A special top level value to collect errors.
      // NOTE: collecterrs parameter always wins.
      {
        $ERRS: errs,
      },
    ],
    1,
  )
  let meta = getprop(injdef, 'meta', {})
  setprop(meta, S_BEXACT, getprop(meta, S_BEXACT, false))
  // A spec that names an unknown checker validates nothing.
  const numerrs = size(errs)
  _checknames(spec, store, [], errs)
  const out =
    numerrs < size(errs)
      ? clone(data)
      : transform(data, spec, {
          meta,
          extra: store,
          modify: _validation,
          handler: _validatehandler,
          errs,
        })
  const generr = 0 < size(errs) && !collect
  if (generr) {
    throw new Error(join(errs, ' | '))
  }
  return out
}
const select_AND = (inj, _val, _ref, store) => {
  if (M_KEYPRE === inj.mode) {
    const terms = _lookup(inj.parent, inj.key)
    const ppath = slice(inj.path, -1)
    const point = getpath(store, ppath)
    const vstore = merge([{}, store], 1)
    vstore.$TOP = point
    for (let term of terms) {
      let terrs = []
      validate(point, term, {
        extra: vstore,
        errs: terrs,
        meta: inj.meta,
      })
      if (0 != size(terrs)) {
        inj.errs.push(
          'AND:' + pathify(ppath) + S_VIZ + stringify(point) + ' fail:' + stringify(terms),
        )
      }
    }
    const gkey = getelem(inj.path, -2)
    const gp = getelem(inj.nodes, -2)
    setprop(gp, gkey, point)
  }
}
const select_OR = (inj, _val, _ref, store) => {
  if (M_KEYPRE === inj.mode) {
    const terms = _lookup(inj.parent, inj.key)
    const ppath = slice(inj.path, -1)
    const point = getpath(store, ppath)
    const vstore = merge([{}, store], 1)
    vstore.$TOP = point
    for (let term of terms) {
      let terrs = []
      validate(point, term, {
        extra: vstore,
        errs: terrs,
        meta: inj.meta,
      })
      if (0 === size(terrs)) {
        const gkey = getelem(inj.path, -2)
        const gp = getelem(inj.nodes, -2)
        setprop(gp, gkey, point)
        return
      }
    }
    inj.errs.push('OR:' + pathify(ppath) + S_VIZ + stringify(point) + ' fail:' + stringify(terms))
  }
}
const select_NOT = (inj, _val, _ref, store) => {
  if (M_KEYPRE === inj.mode) {
    const term = _lookup(inj.parent, inj.key)
    const ppath = slice(inj.path, -1)
    const point = getpath(store, ppath)
    const vstore = merge([{}, store], 1)
    vstore.$TOP = point
    let terrs = []
    validate(point, term, {
      extra: vstore,
      errs: terrs,
      meta: inj.meta,
    })
    if (0 == size(terrs)) {
      inj.errs.push('NOT:' + pathify(ppath) + S_VIZ + stringify(point) + ' fail:' + stringify(term))
    }
    const gkey = getelem(inj.path, -2)
    const gp = getelem(inj.nodes, -2)
    setprop(gp, gkey, point)
  }
}
const select_CMP = (inj, _val, ref, store) => {
  // The list form of $LIKE is validate's checker; the key form is this operator.
  if (M_VAL === inj.mode && '$LIKE' === ref) {
    return validate_LIKE(inj, _val, ref, store)
  }
  if (M_KEYPRE === inj.mode) {
    const term = _lookup(inj.parent, inj.key)
    // const src = getprop(store, inj.base, store)
    const gkey = getelem(inj.path, -2)
    // const tval = getprop(src, gkey)
    const ppath = slice(inj.path, -1)
    const point = getpath(store, ppath)
    let pass = false
    if ('$GT' === ref && point > term) {
      pass = true
    } else if ('$LT' === ref && point < term) {
      pass = true
    } else if ('$GTE' === ref && point >= term) {
      pass = true
    } else if ('$LTE' === ref && point <= term) {
      pass = true
    } else if ('$LIKE' === ref && stringify(point).match(RegExp(term))) {
      pass = true
    }
    if (pass) {
      // Update spec to match found value so that _validate does not complain.
      const gp = getelem(inj.nodes, -2)
      setprop(gp, gkey, point)
    } else {
      inj.errs.push(
        'CMP: ' +
          pathify(ppath) +
          S_VIZ +
          stringify(point) +
          ' fail:' +
          ref +
          ' ' +
          stringify(term),
      )
    }
  }
  return NONE
}
// Select children from a top-level object that match a MongoDB-style query.
// Supports $and, $or, and equality comparisons.
// For arrays, children are elements; for objects, children are values.
// TODO: swap arg order for consistency
function select(children, query) {
  if (!isnode(children)) {
    return []
  }
  if (ismap(children)) {
    children = items(children, (n) => {
      setprop(n[1], S_DKEY, n[0])
      return n[1]
    })
  } else {
    children = items(children, (n) => (setprop(n[1], S_DKEY, +n[0]), n[1]))
  }
  const results = []
  const meta = { [S_BEXACT]: true }
  const injdef = {
    errs: [],
    meta,
    extra: {
      $AND: select_AND,
      $OR: select_OR,
      $NOT: select_NOT,
      $GT: select_CMP,
      $LT: select_CMP,
      $GTE: select_CMP,
      $LTE: select_CMP,
      $LIKE: select_CMP,
    },
  }
  const q = clone(query)
  _openquery(q)
  for (const child of children) {
    injdef.errs = []
    // The record whose $KEY is the tag, and no key of its own.
    setprop(meta, S_BKEY, child)
    validate(child, clone(q), injdef)
    if (0 === size(injdef.errs)) {
      results.push(child)
    }
  }
  return results
}
// Open every map in a select query, so a child may hold keys the query does
// not name, but leave a directive's literals as written: what $EXACT
// compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
// maps $MATCH and $DEFS hold are not specs, though their members are.
function _openquery(q) {
  if (ismap(q)) {
    setprop(q, '`$OPEN`', getprop(q, '`$OPEN`', true))
    for (const key of keysof(q)) {
      const holder = ('`$MATCH`' === key || '`$DEFS`' === key) && ismap(q[key])
      if (holder) {
        for (const hkey of keysof(q[key])) {
          _openquery(q[key][hkey])
        }
      } else {
        _openquery(q[key])
      }
    }
  } else if (islist(q)) {
    const head = q[0]
    const exact = '`$EXACT`' === head
    const bounded =
      '`$NOF`' === head || '`$LEN`' === head || '`$RANGE`' === head || '`$CONTAINS`' === head
    for (let i = 0; i < size(q); i++) {
      if (0 === i || !(exact || (bounded && 1 === i))) {
        _openquery(q[i])
      }
    }
  }
}
// Injection state used for recursive injection into JSON - like data structures.
class Injection {
  constructor(val, parent) {
    this.val = val
    this.parent = parent
    this.errs = []
    this.named = false // Current map node names keys of its own (not $ commands).
    this.dparent = NONE
    this.dpath = [S_DTOP]
    this.mode = M_VAL
    this.full = false
    this.keyI = 0
    this.keys = [S_DTOP]
    this.key = S_DTOP
    this.path = [S_DTOP]
    this.nodes = [parent]
    this.handler = _injecthandler
    this.base = S_DTOP
    this.meta = {}
  }
  toString(prefix) {
    return (
      'INJ' +
      (null == prefix ? '' : S_FS + prefix) +
      S_CN +
      pad(pathify(this.path, 1)) +
      MODENAME[this.mode] +
      (this.full ? '/full' : '') +
      S_CN +
      'key=' +
      this.keyI +
      S_FS +
      this.key +
      S_FS +
      S_OS +
      this.keys +
      S_CS +
      '  p=' +
      stringify(this.parent, -1, 1) +
      '  m=' +
      stringify(this.meta, -1, 1) +
      '  d/' +
      pathify(this.dpath, 1) +
      '=' +
      stringify(this.dparent, -1, 1) +
      '  r=' +
      stringify(this.nodes[0]?.[S_DTOP], -1, 1)
    )
  }
  descend() {
    this.meta.__d++
    const parentkey = getelem(this.path, -2)
    // Resolve current node in store for local paths.
    if (NONE === this.dparent) {
      // Even if there's no data, dpath should continue to match path, so that
      // relative paths work properly.
      if (1 < size(this.dpath)) {
        this.dpath = flatten([this.dpath, parentkey])
      }
    } else {
      // this.dparent is the containing node of the current store value.
      if (null != parentkey) {
        this.dparent = getprop(this.dparent, parentkey)
        let lastpart = getelem(this.dpath, -1)
        if (lastpart === '$:' + parentkey) {
          this.dpath = slice(this.dpath, -1)
        } else {
          this.dpath = flatten([this.dpath, parentkey])
        }
      }
    }
    // TODO: is this needed?
    return this.dparent
  }
  child(keyI, keys) {
    const key = strkey(keys[keyI])
    const val = this.val
    const cinj = new Injection(getprop(val, key), val)
    cinj.keyI = keyI
    cinj.keys = keys
    cinj.key = key
    cinj.path = flatten([getdef(this.path, []), key])
    cinj.nodes = flatten([getdef(this.nodes, []), [val]])
    cinj.mode = this.mode
    cinj.handler = this.handler
    cinj.modify = this.modify
    cinj.base = this.base
    cinj.meta = this.meta
    cinj.errs = this.errs
    cinj.prior = this
    cinj.dpath = flatten([this.dpath])
    cinj.dparent = this.dparent
    return cinj
  }
  setval(val, ancestor) {
    let parent = NONE
    if (null == ancestor || ancestor < 2) {
      // A list keeps the removed slot as a hole until inject's loop ends.
      parent =
        NONE === val
          ? islist(this.parent)
            ? setprop(this.parent, this.key, SKIP)
            : (this.parent = delprop(this.parent, this.key))
          : setprop(this.parent, this.key, val)
    } else {
      const aval = getelem(this.nodes, 0 - ancestor)
      const akey = getelem(this.path, 0 - ancestor)
      parent = NONE === val ? delprop(aval, akey) : setprop(aval, akey, val)
    }
    // console.log('SETVAL', val, this.key, this.parent)
    return parent
  }
}
// Internal utilities
// ==================
// // Update all references to target in inj.nodes.
// function _updateAncestors(_inj: Injection, target: any, tkey: any, tval: any) {
//   // SetProp is sufficient in TypeScript as target reference remains consistent even for lists.
//   setprop(target, tkey, tval)
// }
// Build a type validation error message.
function _invalidTypeMsg(path, needtype, vt, v, _whence) {
  let vs = null == v ? 'no value' : stringify(v)
  return (
    'Expected ' +
    (1 < size(path) ? 'field ' + pathify(path, 1) + ' to be ' : '') +
    needtype +
    ', but found ' +
    (null != v ? typename(vt) + S_VIZ : '') +
    vs +
    // Uncomment to help debug validation errors.
    // ' [' + _whence + ']' +
    '.'
  )
}
// Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
const VALIDATE_NAMES = [
  '$TOP',
  '$SPEC',
  '$BT',
  '$DS',
  '$WHEN',
  '$ANNO',
  '$REF',
  '$FORMAT',
  '$APPLY',
  '$OPEN',
]
// Report each checker the spec names that validate lacks, and each misplaced
// $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
function _checknames(spec, store, path, errs, last) {
  const name = _refname(spec)
  if (NONE !== name) {
    if (_unknownname(name, store)) {
      errs.push('Unknown validator ' + name + ' at field ' + pathify(path) + '.')
    } else if ('$REST' === name) {
      errs.push(_restmsg(path, ' must be the last element of an array.'))
    }
    return
  }
  const head = islist(spec) ? _refname(spec[0]) : NONE
  if ('$EXACT' === head) {
    return
  }
  if ('$REST' === head) {
    if (true !== last) {
      errs.push(_restmsg(path, ' must be the last element of an array.'))
    } else if (2 !== size(spec)) {
      errs.push(_restmsg(path, ' must have exactly one spec.'))
    }
    _checknames(spec[1], store, flatten([path, 1]), errs)
    return
  }
  const restkey = '`$REST`'
  if (ismap(spec) && NONE !== _lookup(spec, '`$CHILD`')) {
    if (NONE !== _lookup(spec, restkey)) {
      errs.push(_restmsg(path, ' cannot be used with $CHILD.'))
    }
    if (NONE !== _lookup(spec, '`$MATCH`')) {
      errs.push('The $MATCH validator at field ' + pathify(path) + ' cannot be used with $CHILD.')
    }
  }
  const lastkey = islist(spec) ? strkey(size(spec) - 1) : NONE
  for (const key of keysof(spec)) {
    if (ismap(spec) && restkey !== key) {
      _checknames(key, store, path, errs)
    }
    _checknames(spec[key], store, flatten([path, key]), errs, lastkey === key)
  }
}
// The name a whole-string reference gives, when it is a checker name in any case.
function _refname(val) {
  const m = S_string === typeof val ? _injectfull(val) : null
  return null != m && re_test(R_CHECKER_NAME, m[1].toUpperCase()) ? m[1] : NONE
}
// R_INJECTION_FULL backtracks quadratically on an unclosed string, so it runs
// only where it matches: the second backtick is the last character.
function _injectfull(val) {
  return 1 < val.length && S_BT === val[0] && val.length - 1 === val.indexOf(S_BT, 1)
    ? re_find(R_INJECTION_FULL, val)
    : null
}
// Unknown: undefined and upper case, or a defined name in another case. Null disables a name.
function _unknownname(name, store) {
  const known = (n) => VALIDATE_NAMES.includes(n) || null != _lookup(store, n)
  const upper = name.toUpperCase()
  return !known(name) && (upper === name || known(upper))
}
// The data value at a list directive's slot. The directive's own dparent was
// read with getprop, which reports a stored null as absent.
function _slotval(inj) {
  const prior = inj.prior
  return NONE === prior ? inj.dparent : _lookup(prior.dparent, prior.key)
}
// JSON equality: numbers by value, lists in order, maps by key in any order.
function _deepequal(a, b) {
  if (a === b) {
    return true
  }
  const atype = typify(a)
  if (atype !== typify(b) || 0 === ((T_list | T_map) & atype)) {
    return false
  }
  const akeys = keysof(a)
  const bkeys = keysof(b)
  if (size(akeys) !== size(bkeys)) {
    return false
  }
  for (let kI = 0; kI < size(akeys); kI++) {
    const k = akeys[kI]
    if (k !== bkeys[kI] || !_deepequal(a[k], b[k])) {
      return false
    }
  }
  return true
}
// Every member val has is in out, unchanged. A member only out has is a
// default the spec supplied, and is ignored. So is the tag of a tagged
// record, which a closed spec passes over and does not give back.
function _keeps(val, out, tagged) {
  if (NONE === val) {
    return true
  }
  if (0 === ((T_list | T_map) & typify(val)) || islist(val) !== islist(out) || !isnode(out)) {
    return _deepequal(val, out)
  }
  for (const k of keysof(val)) {
    if (!(tagged && S_DKEY === k) && !_keeps(val[k], _lookup(out, k))) {
      return false
    }
  }
  return true
}
// The keys of a data map that are its own. The $KEY that select tags a
// record with is not one of the record's, though a query can still name it.
function _ownkeys(inj, val) {
  const keys = keysof(val)
  return _tagged(inj.meta, val) ? keys.filter((k) => S_DKEY !== k) : keys
}
// A value is the record select tagged when it equals the one meta holds.
// No part of a record equals the whole, so a map inside it never is.
function _tagged(meta, val) {
  const record = getprop(meta, S_BKEY)
  return NONE !== record && haskey(val, S_DKEY) && _deepequal(val, record)
}
// The types each name takes that a trial can check by itself.
const NAMEDTYPES = new Map([
  ['`$STRING`', T_string],
  ['`$NUMBER`', T_number],
  ['`$INTEGER`', T_integer],
  ['`$DECIMAL`', T_decimal],
  ['`$BOOLEAN`', T_boolean],
  ['`$NIL`', T_noval | T_null],
  ['`$MAP`', T_map],
  ['`$LIST`', T_list],
  ['`$FUNCTION`', T_function],
  ['`$INSTANCE`', T_instance],
])
const PLAINTYPES = T_string | T_number | T_boolean | T_noval | T_null

// The types a spec takes when it is one type name, else 0, which is also the
// answer for a name the caller gave a checker.
function _nametype(spec, store) {
  const namet = NAMEDTYPES.get(spec)
  const own = '`$STRING`' === spec ? validate_STRING : validate_TYPE
  return namet && own === store[spec.slice(1, -1)] ? namet : 0
}

// A spec admits a value when validating the value against it finds no error
// and gives back the value as it is.
function _admits(val, spec, inj, store, meta) {
  // A type name needs no validation, but for a node, a function and NaN.
  const namet = _nametype(spec, store)
  if (0 < namet) {
    const valt = typify(val)
    if (0 === (namet & valt)) {
      return false
    }
    if (0 < (PLAINTYPES & valt) && val === val) {
      return S_MT !== val
    }
  }

  const terrs = []
  const vstore = merge([{}, store], 1)
  vstore.$TOP = val
  const vmeta = getdef(meta, inj.meta)
  const out = validate(val, spec, {
    extra: vstore,
    errs: terrs,
    meta: vmeta,
  })
  return 0 === size(terrs) && _keeps(val, out, _tagged(vmeta, val))
}
// A condition admits a value as a select query would: its maps are open and
// its literals are what the value has to equal.
function _admitsquery(val, cond, inj, store) {
  const query = clone(cond)
  _openquery(query)
  const meta = merge([{}, inj.meta], 1)
  setprop(meta, S_BEXACT, true)
  return _admits(val, query, inj, store, meta)
}
// The bounds of a $NOF count, and the words for it, which are absent when
// the count is invalid. Without a max, the bound is the number of specs.
function _nofcount(count, numtvals) {
  const isnat = (n) => 0 < (T_integer & typify(n)) && 0 <= n
  if (isnat(count)) {
    return [count, count, 0 === count ? 'none' : 'exactly ' + count]
  }
  const min = _lookup(count, 'min')
  const max = _lookup(count, 'max')
  const valid =
    ismap(count) &&
    0 < size(count) &&
    size(count) === (NONE === min ? 0 : 1) + (NONE === max ? 0 : 1) &&
    (NONE === min || isnat(min)) &&
    (NONE === max || isnat(max)) &&
    (NONE === min || NONE === max || min <= max)
  if (!valid) {
    return [0, 0, NONE]
  }
  const lo = NONE === min ? 0 : min
  const hi = NONE === max ? numtvals : max
  const desc =
    NONE === max
      ? 'at least ' + lo
      : 0 === hi
        ? 'none'
        : NONE === min
          ? 'at most ' + hi
          : lo === hi
            ? 'exactly ' + lo
            : lo + ' to ' + hi
  return [lo, hi, desc]
}
// Default inject handler for transforms. If the path resolves to a function,
// call the function passing the injection inj. This is how transforms operate.
const _injecthandler = (inj, val, ref, store) => {
  let out = val
  const iscmd = isfunc(val) && (NONE === ref || ref.startsWith(S_DS))
  // Only call val function if it is a special command ($NAME format).
  // TODO: OR if meta.'$CALL'
  if (iscmd) {
    out = val(inj, val, ref, store)
  }
  // Update parent with value. Ensures references remain in node tree.
  else if (M_VAL === inj.mode && inj.full) {
    inj.setval(val)
  }
  return out
}
const _validatehandler = (inj, val, ref, store) => {
  let out = val
  // Only a value's reference in backticks leads to metadata: a plain text is its own ref.
  const m = M_VAL === inj.mode && ref !== inj.val ? ref.match(R_META_PATH) : null
  const ismetapath = null != m
  if (ismetapath) {
    if ('=' === m[2]) {
      inj.setval([S_BEXACT, val])
    } else {
      inj.setval(val)
    }
    inj.keyI = -1
    out = SKIP
  } else {
    out = _injecthandler(inj, val, ref, store)
  }
  return out
}
// Inject values from a data store into a string. Not a public utility - used by
// `inject`.  Inject are marked with `path` where path is resolved
// with getpath against the store or current (if defined)
// arguments. See `getpath`.  Custom injection handling can be
// provided by inj.handler (this is used for transform functions).
// The path can also have the special syntax $NAME999 where NAME is
// upper case letters only, and 999 is any digits, which are
// discarded. This syntax specifies the name of a transform, and
// optionally allows transforms to be ordered by alphanumeric sorting.
function _injectstr(val, store, inj) {
  // Can't inject into non-strings
  if (S_string !== typeof val || S_MT === val) {
    return S_MT
  }
  let out = val
  // Pattern examples: "`a.b.c`", "`$NAME`", "`$NAME1`"
  const m = _injectfull(val)
  // Full string of the val is an injection.
  if (m) {
    if (null != inj) {
      inj.full = true
    }
    let pathref = m[1]
    // Special escapes inside injection.
    if (3 < size(pathref)) {
      pathref = pathref.replace(R_BT_ESCAPE, S_BT).replace(R_DS_ESCAPE, S_DS)
    }
    // Get the extracted path reference.
    out = getpath(store, pathref, inj)
  } else {
    // Check for injections within the string.
    const partial = (_m, ref) => {
      // Special escapes inside injection.
      if (3 < size(ref)) {
        ref = ref.replace(R_BT_ESCAPE, S_BT).replace(R_DS_ESCAPE, S_DS)
      }
      if (inj) {
        inj.full = false
      }
      const found = getpath(store, ref, inj)
      // Ensure inject value is a string.
      return NONE === found ? S_MT : S_string === typeof found ? found : JSON.stringify(found)
    }
    out = val.replace(R_INJECTION_PARTIAL, partial)
    // Also call the inj handler on the entire string, providing the
    // option for custom injection.
    if (null != inj && isfunc(inj.handler)) {
      inj.full = true
      out = inj.handler(inj, out, val, store)
    }
  }
  return out
}
// Handler Utilities
// =================
const MODENAME = {
  [M_VAL]: 'val',
  [M_KEYPRE]: 'key:pre',
  [M_KEYPOST]: 'key:post',
}
const PLACEMENT = {
  [M_VAL]: 'value',
  [M_KEYPRE]: S_key,
  [M_KEYPOST]: S_key,
}
function checkPlacement(modes, ijname, parentTypes, inj) {
  if (0 === (modes & inj.mode)) {
    inj.errs.push(
      '$' +
        ijname +
        ': invalid placement as ' +
        PLACEMENT[inj.mode] +
        ', expected: ' +
        join(
          items(
            [M_KEYPRE, M_KEYPOST, M_VAL].filter((m) => modes & m),
            (n) => PLACEMENT[n[1]],
          ),
          ',',
        ) +
        '.',
    )
    return false
  }
  if (!isempty(parentTypes)) {
    const ptype = typify(inj.parent)
    if (0 === (parentTypes & ptype)) {
      inj.errs.push(
        '$' +
          ijname +
          ': invalid placement in parent ' +
          typename(ptype) +
          ', expected: ' +
          typename(parentTypes) +
          '.',
      )
      return false
    }
  }
  return true
}
// function injectorArgs(argTypes: number[], inj: Injection): any {
function injectorArgs(argTypes, args) {
  const numargs = size(argTypes)
  const found = new Array(1 + numargs)
  found[0] = NONE
  for (let argI = 0; argI < numargs; argI++) {
    // const arg = inj.parent[1 + argI]
    const arg = _lookup(args, argI)
    const argType = typify(arg)
    if (0 === (argTypes[argI] & argType)) {
      found[0] =
        'invalid argument: ' +
        stringify(arg, 22) +
        ' (' +
        typename(argType) +
        ' at position ' +
        (1 + argI) +
        ') is not of type: ' +
        typename(argTypes[argI]) +
        '.'
      break
    }
    found[1 + argI] = arg
  }
  return found
}
function injectChild(child, store, inj) {
  let cinj = inj
  // Replace ['`$FORMAT`',...] with child
  if (null != inj.prior) {
    if (null != inj.prior.prior) {
      cinj = inj.prior.prior.child(inj.prior.keyI, inj.prior.keys)
      cinj.val = child
      setprop(cinj.parent, inj.prior.key, child)
    } else {
      cinj = inj.prior.child(inj.keyI, inj.keys)
      cinj.val = child
      setprop(cinj.parent, inj.key, child)
    }
  }
  // console.log('FORMAT-INJECT-CHILD', child)
  inject(child, store, cinj)
  return cinj
}
class StructUtility {
  constructor() {
    this.clone = clone
    this.condense = condense
    this.condenseview = condenseview
    this.delprop = delprop
    this.escre = escre
    this.escurl = escurl
    this.expand = expand
    this.filter = filter
    this.flatten = flatten
    this.getdef = getdef
    this.getelem = getelem
    this.getpath = getpath
    this.getprop = getprop
    this.haskey = haskey
    this.inject = inject
    this.isempty = isempty
    this.iscondensed = iscondensed
    this.isfunc = isfunc
    this.iskey = iskey
    this.islist = islist
    this.ismap = ismap
    this.isnode = isnode
    this.items = items
    this.join = join
    this.jsonify = jsonify
    this.keysof = keysof
    this.merge = merge
    this.pad = pad
    this.pathify = pathify
    this.select = select
    this.setpath = setpath
    this.setprop = setprop
    this.size = size
    this.slice = slice
    this.strkey = strkey
    this.stringify = stringify
    this.transform = transform
    this.typify = typify
    this.typename = typename
    this.validate = validate
    this.walk = walk
    this.re_compile = re_compile
    this.re_find = re_find
    this.re_find_all = re_find_all
    this.re_replace = re_replace
    this.re_test = re_test
    this.re_escape = re_escape
    this.SKIP = SKIP
    this.DELETE = DELETE
    this.jm = jm
    this.jt = jt
    this.tn = typename
    this.T_any = T_any
    this.T_noval = T_noval
    this.T_boolean = T_boolean
    this.T_decimal = T_decimal
    this.T_integer = T_integer
    this.T_number = T_number
    this.T_string = T_string
    this.T_function = T_function
    this.T_symbol = T_symbol
    this.T_null = T_null
    this.T_list = T_list
    this.T_map = T_map
    this.T_instance = T_instance
    this.T_scalar = T_scalar
    this.T_node = T_node
    this.checkPlacement = checkPlacement
    this.injectorArgs = injectorArgs
    this.injectChild = injectChild
  }
}
const CONDENSE_VERSION = 1
const CONDENSE_MAP = 0
const CONDENSE_LIST = 1
const CONDENSE_STR = 2
const CONDENSE_NUM = 3
const CONDENSE_TRUE = 4
const CONDENSE_FALSE = 5
const CONDENSE_NULL = 6
const S_condense = '$condense'
const S_condsym = 'sym'
const S_condnode = 'node'
const S_condroot = 'root'
function condenseCmp(a, b) {
  let i = 0
  let j = 0
  while (i < a.length && j < b.length) {
    const ca = a.codePointAt(i)
    const cb = b.codePointAt(j)
    if (ca !== cb) {
      return ca < cb ? -1 : 1
    }
    i += 0xffff < ca ? 2 : 1
    j += 0xffff < cb ? 2 : 1
  }
  return a.length - i - (b.length - j)
}
function iscondensed(val) {
  // The version must MATCH, not merely be numeric: a future profile would
  // otherwise be decoded under this one's schema.
  return (
    ismap(val) &&
    CONDENSE_VERSION === val[S_condense] &&
    islist(val[S_condsym]) &&
    islist(val[S_condnode]) &&
    'number' === typeof val[S_condroot]
  )
}
// Condense any JSON-shaped node. Pure: the same input always produces a
// byte-identical result, on every port.
function condense(val) {
  // Pass one: every distinct map key and string value, once, sorted.
  const symset = Object.create(null)
  const collect = (n) => {
    if (ismap(n)) {
      const keys = keysof(n)
      for (let i = 0; i < keys.length; i++) {
        symset[keys[i]] = true
        collect(n[keys[i]])
      }
    } else if (islist(n)) {
      for (let i = 0; i < n.length; i++) {
        collect(n[i])
      }
    } else if ('string' === typeof n) {
      symset[n] = true
    }
  }
  collect(val)
  const sym = Object.keys(symset).sort(condenseCmp)
  const symid = Object.create(null)
  for (let i = 0; i < sym.length; i++) {
    symid[sym[i]] = i
  }
  // Pass two: build post-order, interning on the canonical encoding. Because
  // children are built first, identical subtrees have already been interned
  // by the time a parent references them, so sharing costs nothing extra.
  const node = []
  const seen = Object.create(null)
  const intern = (enc) => {
    // The kind tag leads every encoding, so a string node and a number node
    // can never collide on the same joined key.
    const enckey = enc.join(',')
    const hit = seen[enckey]
    if (undefined !== hit) {
      return hit
    }
    const idx = node.length
    node.push(enc)
    seen[enckey] = idx
    return idx
  }
  const build = (n) => {
    if (ismap(n)) {
      const enc = [CONDENSE_MAP]
      // Code-point order, not keysof's code-unit order, so the key ids ascend for bisection.
      const keys = keysof(n).sort(condenseCmp)
      for (let i = 0; i < keys.length; i++) {
        enc.push(symid[keys[i]])
        enc.push(build(n[keys[i]]))
      }
      return intern(enc)
    }
    if (islist(n)) {
      const enc = [CONDENSE_LIST]
      for (let i = 0; i < n.length; i++) {
        enc.push(build(n[i]))
      }
      return intern(enc)
    }
    if ('string' === typeof n) {
      return intern([CONDENSE_STR, symid[n]])
    }
    if ('number' === typeof n) {
      return intern([CONDENSE_NUM, n])
    }
    if (true === n) {
      return intern([CONDENSE_TRUE])
    }
    if (false === n) {
      return intern([CONDENSE_FALSE])
    }
    return intern([CONDENSE_NULL])
  }
  const root = build(val)
  const out = {}
  out[S_condense] = CONDENSE_VERSION
  out[S_condsym] = sym
  out[S_condnode] = node
  out[S_condroot] = root
  return out
}
// Resolve a symbol to its id by bisecting the sorted symbol table. -1 when
// the string does not occur anywhere in the structure, which is itself a fast
// negative answer for a key lookup.
function condenseSymId(cond, key) {
  const sym = cond[S_condsym]
  let lo = 0
  let hi = sym.length - 1
  while (lo <= hi) {
    const mid = (lo + hi) >> 1
    if (sym[mid] === key) {
      return mid
    }
    if (0 > condenseCmp(sym[mid], key)) {
      lo = mid + 1
    } else {
      hi = mid - 1
    }
  }
  return -1
}
// The node index of `key` inside node `idx`, or -1. Touches only this node.
function condenseChild(cond, idx, key) {
  const enc = cond[S_condnode][idx]
  if (null == enc || (S_string !== typeof key && S_number !== typeof key)) {
    return -1
  }
  if (CONDENSE_MAP === enc[0]) {
    const symid = condenseSymId(cond, S_MT + key)
    if (0 > symid) {
      return -1
    }
    // Pairs live at [1,2], [3,4], ... with keys ascending: bisect the pairs.
    let lo = 0
    let hi = (enc.length - 1) / 2 - 1
    while (lo <= hi) {
      const mid = (lo + hi) >> 1
      const k = enc[1 + mid * 2]
      if (k === symid) {
        return enc[2 + mid * 2]
      }
      if (k < symid) {
        lo = mid + 1
      } else {
        hi = mid - 1
      }
    }
    return -1
  }
  if (CONDENSE_LIST === enc[0]) {
    // Canonical integer keys ONLY. Unary + would accept "01", "1e0", " 1"
    // and "+1", which an ordinary list lookup treats as plain (absent)
    // properties - condensing must not change which value a path selects.
    const k = S_MT + key
    if (!/^(0|[1-9][0-9]*)$/.test(k)) {
      return -1
    }
    const i = +k
    if (i >= enc.length - 1) {
      return -1
    }
    return enc[1 + i]
  }
  return -1
}
// Walk a path from a starting node, returning the node index or -1.
function condenseResolve(cond, idx, path) {
  const parts = islist(path)
    ? path
    : 'string' === typeof path
      ? '' === path
        ? []
        : path.split(S_DT)
      : null == path
        ? []
        : [S_MT + path]
  let at = idx
  for (let i = 0; i < parts.length; i++) {
    if (0 > at) {
      return -1
    }
    if (S_MT === parts[i]) {
      continue
    }
    at = condenseChild(cond, at, parts[i])
  }
  return at
}
function condenseMaterialise(cond, idx) {
  const sym = cond[S_condsym]
  const node = cond[S_condnode]
  const rebuild = (i) => {
    const enc = node[i]
    if (null == enc) {
      return undefined
    }
    const kind = enc[0]
    if (CONDENSE_MAP === kind) {
      const out = {}
      for (let j = 1; j < enc.length; j += 2) {
        _setown(out, sym[enc[j]], rebuild(enc[j + 1]))
      }
      return out
    }
    if (CONDENSE_LIST === kind) {
      const out = []
      for (let j = 1; j < enc.length; j++) {
        out.push(rebuild(enc[j]))
      }
      return out
    }
    if (CONDENSE_STR === kind) {
      return sym[enc[1]]
    }
    if (CONDENSE_NUM === kind) {
      return enc[1]
    }
    if (CONDENSE_TRUE === kind) {
      return true
    }
    if (CONDENSE_FALSE === kind) {
      return false
    }
    return null
  }
  return 0 > idx ? undefined : rebuild(idx)
}
// Fully materialise a condensed structure. The escape hatch: correct for any
// caller, but it gives up every benefit of condensing, so prefer a view or a
// path read.
function expand(cond) {
  if (!iscondensed(cond)) {
    return cond
  }
  return condenseMaterialise(cond, cond[S_condroot])
}
// The keys of node `idx`, WITHOUT materialising any of its values. This is
// the point of the whole exercise for enumeration: listing the names in a
// large collection should cost a symbol-table read, not a full decode.
function condenseKeys(cond, idx) {
  const enc = cond[S_condnode][idx]
  if (null == enc) {
    return []
  }
  const sym = cond[S_condsym]
  const out = []
  if (CONDENSE_MAP === enc[0]) {
    for (let j = 1; j < enc.length; j += 2) {
      out.push(sym[enc[j]])
    }
    return out
  }
  if (CONDENSE_LIST === enc[0]) {
    for (let j = 1; j < enc.length; j++) {
      out.push(S_MT + (j - 1))
    }
    return out
  }
  return []
}
// A cursor into a condensed structure. Reads resolve by integer index and
// touch only the nodes on the path, so the cost of a lookup is proportional
// to path depth and result size, never to total structure size.
function condenseview(cond, idx, memo) {
  const start = null == idx ? (iscondensed(cond) ? cond[S_condroot] : -1) : idx
  // Shared materialisations, handed out ONLY by ref(). Threaded through at()
  // so every cursor into the same structure shares one memo - otherwise
  // ref() would hand out a different object per cursor and quietly stop
  // being the shared-reference escape hatch it claims to be.
  const refmemo = null == memo ? {} : memo
  const view = {
    // The value at path, materialised. Scalars come back directly; a
    // container comes back as an independent copy.
    get: (path) => condenseMaterialise(cond, condenseResolve(cond, start, path)),
    // Key names at path, with no value decoding at all.
    keys: (path) => {
      const at = condenseResolve(cond, start, path)
      return 0 > at ? [] : condenseKeys(cond, at)
    },
    has: (path) => 0 <= condenseResolve(cond, start, path),
    // Chainable cursor. Cheap: no decoding happens here.
    at: (path) => condenseview(cond, condenseResolve(cond, start, path), refmemo),
    value: () => condenseMaterialise(cond, start),
    size: () => {
      const enc = 0 > start ? null : cond[S_condnode][start]
      if (null == enc) {
        return 0
      }
      if (CONDENSE_MAP === enc[0]) {
        return (enc.length - 1) / 2
      }
      if (CONDENSE_LIST === enc[0]) {
        return enc.length - 1
      }
      return 0
    },
    exists: () => 0 <= start,
    // DANGER, and named to say so. Returns a SHARED materialisation: the same
    // object for the same node, every time. Mutating it corrupts every other
    // reader of that node, including ones reached by a different path,
    // because the structure is a DAG. Use value() unless a profile says this
    // matters.
    ref: () => {
      const k = S_MT + start
      if (undefined === refmemo[k]) {
        refmemo[k] = condenseMaterialise(cond, start)
      }
      return refmemo[k]
    },
  }
  return view
}

module.exports = {
  StructUtility,
  Injection,

  re_compile,
  re_find,
  re_find_all,
  re_replace,
  re_test,
  re_escape,

  clone,
  condense,
  condenseview,
  expand,
  iscondensed,
  delprop,
  escre,
  escurl,
  filter,
  flatten,
  getdef,
  getelem,
  getpath,
  getprop,
  haskey,
  inject,
  isempty,
  isfunc,
  iskey,
  islist,
  ismap,
  isnode,
  items,
  join,
  jsonify,
  keysof,
  merge,
  pad,
  pathify,
  select,
  setpath,
  setprop,
  size,
  slice,
  strkey,
  stringify,
  transform,
  typify,
  typename,
  validate,
  walk,

  SKIP,
  DELETE,

  jm,
  jt,

  T_any,
  T_noval,
  T_boolean,
  T_decimal,
  T_integer,
  T_number,
  T_string,
  T_function,
  T_symbol,
  T_null,
  T_list,
  T_map,
  T_instance,
  T_scalar,
  T_node,

  M_KEYPRE,
  M_KEYPOST,
  M_VAL,

  MODENAME,

  checkPlacement,
  injectorArgs,
  injectChild,
}
