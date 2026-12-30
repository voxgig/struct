-- Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.

-- VERSION: @voxgig/struct 0.0.10

-- RE2-subset regex engine — pure Lua, no external deps. Lua's built-in
-- string.match uses Lua patterns (not regex), so for cross-port uniformity
-- we use this engine. See /REGEX_API.md.
-- Installed (namespaced) layout: voxgig/struct.lua + voxgig/struct/regex.lua.
local _regex_ok, _regex = pcall(require, "voxgig.struct.regex")
if not _regex_ok then
  -- Flat dev layout / the regex-only specs, which put src/ on package.path.
  _regex_ok, _regex = pcall(require, "regex")
end
if not _regex_ok then
  -- When loaded from a sibling test file with package.path tweaked.
  _regex_ok, _regex = pcall(dofile, (debug.getinfo(1, "S").source:sub(2):gsub("struct%.lua$", "regex.lua")))
end
local re_compile = _regex and _regex.re_compile or nil
local re_test = _regex and _regex.re_test or nil
local re_find = _regex and _regex.re_find or nil
local re_find_all = _regex and _regex.re_find_all or nil
local re_replace = _regex and _regex.re_replace or nil
local re_escape = _regex and _regex.re_escape or nil

--[[
  Voxgig Struct
  =============

  Utility functions to manipulate in-memory JSON-like data
  structures. These structures assumed to be composed of nested
  "nodes", where a node is a list or map, and has named or indexed
  fields.  The general design principle is "by-example". Transform
  specifications mirror the desired output. This implementation is
  designed for porting to multiple language, and to be tolerant of
  undefined values.

  Main utilities
  - getpath: get the value at a key path deep inside an object.
  - merge: merge multiple nodes, overriding values in earlier nodes.
  - walk: walk a node tree, applying a function at each node and leaf.
  - inject: inject values from a data store into a new data structure.
  - transform: transform a data structure to an example structure.
  - validate: validate a data structure against a shape specification.

  Minor utilities
  - isnode, islist, ismap, iskey, isfunc: identify value kinds.
  - isempty: undefined values, or empty nodes.
  - keysof: sorted list of node keys (ascending).
  - haskey: true if key value is defined.
  - clone: create a copy of a JSON-like data structure.
  - items: list entries of a map or list as [key, value] pairs.
  - getprop: safely get a property value by key.
  - setprop: safely set a property value by key.
  - stringify: human-friendly string version of a value.
  - escre: escape a regular expresion string.
  - escurl: escape a url.
  - join: join parts of a url, merging forward slashes.

  This set of functions and supporting utilities is designed to work
  uniformly across many languages, meaning that some code that may be
  functionally redundant in specific languages is still retained to
  keep the code human comparable.

  NOTE: Lists are assumed to be mutable and reference stable.

  NOTE: In this code JSON nulls are in general *not* considered the
  same as undefined values in the given language. However most
  JSON parsers do use the undefined value to represent JSON
  null. This is ambiguous as JSON null is a separate value, not an
  undefined value. You should convert such values to a special value
  to represent JSON null, if this ambiguity creates issues
  (thankfully in most APIs, JSON nulls are not used). For example,
  the unit tests use the string "__NULL__" where necessary.
]]
----------------------------------------------------------
-- String constants are explicitly defined.
----------------------------------------------------------

-- Mode value for inject step (bitfield).
local M_KEYPRE = 1
local M_KEYPOST = 2
local M_VAL = 4

local MODENAME = {
  [M_VAL] = "val",
  [M_KEYPRE] = "key:pre",
  [M_KEYPOST] = "key:post",
}

-- Special strings.
local S_BKEY = "`$KEY`"
local S_BANNO = "`$ANNO`"
local S_BEXACT = "`$EXACT`"
local S_BVAL = "`$VAL`"

local S_DKEY = "$KEY"
local S_DTOP = "$TOP"
local S_DERRS = "$ERRS"
local S_DSPEC = "$SPEC"

-- General strings.
local S_list = "list"
local S_base = "base"
local S_boolean = "boolean"
local S_function = "function"
local S_symbol = "symbol"
local S_instance = "instance"
local S_key = "key"
local S_any = "any"
local S_nil = "nil"
local S_null = "null"

-- JSON null sentinel value. Lua has no value distinct from nil for JSON
-- null, so (as the file header notes) the string "__NULL__" carries a JSON
-- null through code and the test harness. This is distinct from nil, which
-- represents an absent/undefined value (the canonical TS `undefined`/NONE).
local NULLMARK = "__NULL__"
local S_number = "number"
local S_string = "string"
local S_decimal = "decimal"
local S_integer = "integer"
local S_map = "map"
local S_scalar = "scalar"
local S_node = "node"

-- Character strings.
local S_BT = "`"
local S_CN = ":"
local S_CS = "]"
local S_DS = "$"
local S_DT = "."
local S_FS = "/"
local S_KEY = "KEY"
local S_MT = ""
local S_OS = "["
local S_SP = " "
local S_CM = ","
local S_VIZ = ": "
local S_FUNCVIZ = "<function>"

-- Types (bit flags)
-- Using explicit bit positions to match TS implementation
local T_any = (1 << 31) - 1 -- All bits set
local T_noval = 1 << 30 -- Property absent, undefined
local T_boolean = 1 << 29
local T_decimal = 1 << 28
local T_integer = 1 << 27
local T_number = 1 << 26
local T_string = 1 << 25
local T_function = 1 << 24
local T_symbol = 1 << 23
local T_null = 1 << 22 -- Actual JSON null value
-- gap of 7
local T_list = 1 << 14
local T_map = 1 << 13
local T_instance = 1 << 12
-- gap of 4
local T_scalar = 1 << 7
local T_node = 1 << 6

local TYPENAME = {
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
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  S_list,
  S_map,
  S_instance,
  "",
  "",
  "",
  "",
  S_scalar,
  S_node,
}

-- The standard undefined value for this language.
local NONE = nil

-- Private markers
local SKIP = { ["`$SKIP`"] = true }
local DELETE = { ["`$DELETE`"] = true }

-- The no-value: absent, as distinct from a JSON null.
--
-- Lua has one `nil` and the corpus needs two states, so this port models the
-- second explicitly - the same move struct/go makes with its `NOVAL`
-- sentinel. `typify()` and `typify(null)` are different results the corpus
-- pins as different (1073741824 against 4194432), and without a sentinel a
-- Lua port simply cannot express the first.
--
-- It is recognised AHEAD of the normal dispatch in `typify`, which is the
-- whole trick: a Lua sentinel is a table, so the ordinary path would class it
-- as a map. Everywhere else it collapses to `nil` via `denoval`, because
-- canonical distinguishes undefined from null in `typify` and nowhere else
-- (`null == val` is true for both in JavaScript).
local NOVAL = setmetatable({}, {
  __tostring = function()
    return "NOVAL"
  end,
})

-- Collapse the no-value to nil for every function that must not see it.
local function denoval(val)
  if NOVAL == val then
    return nil
  end
  return val
end

local MAXDEPTH = 32

-- Condensed structures: the format version, and the kind leading each node.
local CONDENSE_VERSION = 1
local CONDENSE_MAP = 0
local CONDENSE_LIST = 1
local CONDENSE_STR = 2
local CONDENSE_NUM = 3
local CONDENSE_TRUE = 4
local CONDENSE_FALSE = 5
local CONDENSE_NULL = 6

local S_condense = "$condense"
local S_condsym = "sym"
local S_condnode = "node"
local S_condroot = "root"

local S_CONDENSE_IMMUTABLE =
  "struct: condensed structures are immutable - expand() first, then modify the copy"

----------------------------------------------------------
-- Forward declarations to work around the lack of function hoisting
----------------------------------------------------------
local _injectstr
local _injecthandler
local _validatehandler
local _invalidTypeMsg
local _validation
local _checknames
local _refname
local _unknownname
local _slotval
local _deepequal
local _keeps
local _admits
local _ownkeys
local _nofcount
local _openquery
local stringify
local ismap
local islist
local getpath
local setprop
local delprop
local checkPlacement
local injectorArgs
local iscondensed
local expand
local condenseResolve
local condenseMaterialise

-- Return type string for narrowest type.
local function typename(t)
  -- Math.clz32 equivalent: count leading zeros in a 32-bit integer
  local function clz32(x)
    if x == 0 then
      return 32
    end
    local n = 0
    if (x & 0xFFFF0000) == 0 then
      n = n + 16
      x = x << 16
    end
    if (x & 0xFF000000) == 0 then
      n = n + 8
      x = x << 8
    end
    if (x & 0xF0000000) == 0 then
      n = n + 4
      x = x << 4
    end
    if (x & 0xC0000000) == 0 then
      n = n + 2
      x = x << 2
    end
    if (x & 0x80000000) == 0 then
      n = n + 1
    end
    return n
  end
  local idx = clz32(t) + 1 -- 1-based index
  if idx >= 1 and idx <= #TYPENAME then
    return TYPENAME[idx]
  end
  return TYPENAME[1] -- S_any
end

-- Value is a node - defined, and a map (hash) or list (array).
-- @param val (any) The value to check
-- @return (boolean) True if value is a node
local function isnode(val)
  val = denoval(val)
  if val == nil then
    return false
  end

  return ismap(val) or islist(val)
end

-- Value is a defined map (hash) with string keys.
-- @param val (any) The value to check
-- @return (boolean) True if value is a map
ismap = function(val)
  val = denoval(val)
  -- Check if the value is a table
  if type(val) ~= "table" or (getmetatable(val) and getmetatable(val).__jsontype == "array") then
    return false
  end

  -- Check for explicit object metatable
  if getmetatable(val) and getmetatable(val).__jsontype == "object" then
    return true
  end

  -- Iterate over the table to check if it has string keys
  for k, _ in pairs(val) do
    if type(k) ~= "string" then
      return false
    end
  end

  return true
end

-- Value is a defined list (array) with integer keys (indexes).
-- @param val (any) The value to check
-- @return (boolean) True if value is a list
islist = function(val)
  val = denoval(val)
  -- First check metatable indicators (preferred approach)
  if
    getmetatable(val)
    and (
      (getmetatable(val).__jsontype == "array")
      or (getmetatable(val).__jsontype and getmetatable(val).__jsontype.type == "array")
    )
  then
    return true
  end

  -- Check if it's a table
  if type(val) ~= "table" or (getmetatable(val) and getmetatable(val).__jsontype == "object") then
    return false
  end

  -- A list starts at 1, so a map is known without reading its keys.
  if rawget(val, 1) == nil then
    return false
  end

  -- Count total elements and max integer key
  local count = 0
  local max = 0
  for k, _ in pairs(val) do
    if type(k) == S_number then
      if k > max then
        max = k
      end
      count = count + 1
    end
  end

  -- Check if all keys are consecutive integers starting from 1
  return count > 0 and max == count
end

-- Value is a defined string (non-empty) or integer key.
-- @param key (any) The key to check
-- @return (boolean) True if key is valid
local function iskey(key)
  key = denoval(key)
  local keytype = type(key)
  return (keytype == S_string and key ~= S_MT and key ~= NULLMARK) or keytype == S_number
end

-- Get a defined value. Returns alt if val is nil.
local function getdef(val, alt)
  if nil == val then
    return alt
  end
  return val
end

-- The integer size of the value.
local function size(val)
  val = denoval(val)
  if islist(val) then
    return #val
  elseif ismap(val) then
    local count = 0
    for _ in pairs(val) do
      count = count + 1
    end
    return count
  end

  local valtype = type(val)

  if S_string == valtype then
    return #val
  elseif S_number == valtype then
    return math.floor(val)
  elseif S_boolean == valtype then
    return val and 1 or 0
  else
    return 0
  end
end

-- Check for an "empty" value - nil, empty string, array, object.
-- @param val (any) The value to check
-- @return (boolean) True if value is empty
local function isempty(val)
  val = denoval(val)
  -- Check if the value is absent (nil) or JSON null (NULLMARK).
  if val == nil or val == NULLMARK then
    return true
  end

  -- Check if the value is an empty string
  if type(val) == "string" and val == S_MT then
    return true
  end

  -- Check if the value is an empty table (array or map)
  if type(val) == "table" then
    return next(val) == nil
  end

  -- If none of the above, the value is not empty
  return false
end

-- Value is a function.
-- @param val (any) The value to check
-- @return (boolean) True if value is a function
local function isfunc(val)
  val = denoval(val)
  return type(val) == "function"
end

-- Determine the type of a value as a bit code.
-- @param value (any) The value to check
-- @return (number) The type as a bit flag
local function typify(value)
  -- The no-value, checked BEFORE anything else: NOVAL is a table, so the
  -- dispatch below would otherwise class it as a map.
  if NOVAL == value then
    return T_noval
  end

  -- Lua's nil is the representation of JSON null. Canonical TS
  -- typify(null) === T_scalar | T_null; typify(undefined) === T_noval, which
  -- this port spells NOVAL (above).
  if value == nil then
    return T_scalar | T_null
  end

  local luatype = type(value)

  if luatype == S_number then
    if value ~= value then -- NaN check
      return T_noval
    elseif math.type(value) == "integer" or (value % 1 == 0) then
      return T_scalar | T_number | T_integer
    else
      return T_scalar | T_number | T_decimal
    end
  elseif luatype == S_string then
    return T_scalar | T_string
  elseif luatype == S_boolean then
    return T_scalar | T_boolean
  elseif luatype == S_function then
    return T_scalar | T_function
  elseif luatype == "table" then
    if islist(value) then
      return T_node | T_list
    elseif ismap(value) then
      return T_node | T_map
    end
    return T_node | T_map
  end

  -- Anything else is considered T_any
  return T_any
end

-- string.lower, string.upper and `<` on two strings follow the C library's locale. A name's
-- case and a key's order are those of its bytes, as the C locale gives them.
local clocale = {}
do
  local LOWER, UPPER = {}, {}
  for b = 65, 90 do
    LOWER[string.char(b)] = string.char(b + 32)
    UPPER[string.char(b + 32)] = string.char(b)
  end

  function clocale.lower(s)
    return (s:gsub("[A-Z]", LOWER))
  end

  function clocale.upper(s)
    return (s:gsub("[a-z]", UPPER))
  end

  local byte = string.byte
  local function lt(a, b)
    if S_string ~= type(a) or S_string ~= type(b) then
      return a < b
    end
    local alen, blen = #a, #b
    for i = 1, alen < blen and alen or blen do
      local x, y = byte(a, i), byte(b, i)
      if x ~= y then
        return x < y
      end
    end
    return alen < blen
  end
  clocale.lt = lt

  -- A number below zero, zero or above it for a text before, equal to or after another in the
  -- order of their UTF-16 code units, as JavaScript compares text: U+E000 to U+FFFF, which 0xEE
  -- or 0xEF leads in UTF-8, come after every other character.
  function clocale.jscompare(a, b)
    for i = 1, math.min(#a, #b) do
      local x, y = byte(a, i), byte(b, i)
      if x ~= y then
        return (0xEE == x & 0xFE and x + 0x10 or x) - (0xEE == y & 0xFE and y + 0x10 or y)
      end
    end
    return #a - #b
  end

  -- In the C locale `<` already orders by byte, and table.sort is quicker without a function.
  function clocale.sort(keys)
    local collate = os and os.setlocale and os.setlocale(nil, "collate")
    if "C" == collate or "POSIX" == collate then
      table.sort(keys)
    else
      table.sort(keys, lt)
    end
  end
end

-- A value as JavaScript's '' + v writes it, and a number as String(n) does, or with json as
-- JSON.stringify does: the shortest digits that read back as it, laid out as Number::toString
-- lays them out, with no radix character from the locale. An integer keeps its own digits.
local numstr
do
  -- The p significant digits of av nearest to it, and the decimal exponent of the first.
  local function num_digits(av, p)
    local mant, exp = string.format("%." .. (p - 1) .. "e", av):match("^(.-)e(.*)$")
    return (mant:gsub("%D", "")), tonumber(exp)
  end

  -- Read with no radix character, so the locale cannot change it.
  local function num_value(digits, exp)
    return tonumber(digits .. "e" .. (exp - #digits + 1))
  end

  -- The next decimal up with as many digits.
  local function num_bump(digits, exp)
    local i = #digits
    while 0 < i and "9" == digits:sub(i, i) do
      i = i - 1
    end
    if 0 == i then
      return "1" .. string.rep("0", #digits - 1), exp + 1
    end
    local bumped = string.char(digits:byte(i) + 1)
    return digits:sub(1, i - 1) .. bumped .. string.rep("0", #digits - i), exp
  end

  numstr = function(v, json)
    if S_number ~= type(v) then
      return tostring(v)
    elseif "integer" == math.type(v) then
      return string.format("%d", v)
    elseif v ~= v then
      return json and S_null or "NaN"
    elseif math.huge == v or -math.huge == v then
      return json and S_null or (0 < v and "Infinity" or "-Infinity")
    end
    if math.floor(v) == v and math.abs(v) < 1e15 then
      return string.format("%d", v)
    end
    local av = math.abs(v)
    local digits, exp
    -- Fifteen digits identify one double and read back unchanged, except below the smallest
    -- normal double, where the nearest decimal is not always the shortest. Where the nearest of
    -- p digits misses an av on a power of two, the decimal above it can still read back.
    for p = av < 2.2250738585072014e-308 and 1 or 15, 17 do
      digits, exp = num_digits(av, p)
      local r = num_value(digits, exp)
      if r == av or 17 == p then
        break
      end
      if r < av then
        local up, upexp = num_bump(digits, exp)
        if num_value(up, upexp) == av then
          digits, exp = up, upexp
          break
        end
      end
    end
    digits = digits:gsub("0+$", "")
    local k = #digits
    local n = exp + 1
    local sign = v < 0 and "-" or ""
    if k <= n and n <= 21 then
      return sign .. digits .. string.rep("0", n - k)
    elseif 0 < n and n <= 21 then
      return sign .. digits:sub(1, n) .. "." .. digits:sub(n + 1)
    elseif -6 < n and n <= 0 then
      return sign .. "0." .. string.rep("0", -n) .. digits
    end
    local frac = 1 < k and "." .. digits:sub(2) or ""
    return sign .. digits:sub(1, 1) .. frac .. (0 < n and "e+" or "e-") .. math.abs(n - 1)
  end
end

-- A list key's index, or nil: an integral number, or a string as JavaScript's
-- String(n) prints one, so "1" and "-1" but not "01", "+1", " 1", "1.0", "-0" or 1.5.
local function listkey(key)
  if type(key) == S_string then
    if "0" ~= key and nil == key:match("^%-?[1-9][0-9]*$") then
      return nil
    end
    key = tonumber(key)
  elseif type(key) ~= S_number or key % 1 ~= 0 then
    return nil
  end
  -- Beyond the integer range a key can only fall past an end of the list.
  return math.tointeger(key) or (0 < key and math.maxinteger or math.mininteger)
end

-- The 0-based index a key reads in a list, or nil.
local function listindex(key)
  local i = listkey(key)
  if nil ~= i and 0 <= i then
    return i
  end
  return nil
end

-- Safely get a property of a node. Nil arguments return nil.
-- If the key is not found, return the alternative value, if any.
-- @param val (any) The parent object/table
-- @param key (any) The key to access
-- @param alt (any) The alternative value if key not found
-- @return (any) The property value or alternative
local function getprop(val, key, alt)
  -- Handle nil arguments
  if val == NONE or key == NONE then
    return alt
  end

  local out = nil

  -- Handle tables (maps and arrays in Lua)
  if type(val) == "table" then
    if islist(val) then
      local i = listindex(key)
      if nil ~= i and i < #val then
        -- Lua arrays are 1-based
        out = val[i + 1]
      end
    elseif type(key) == S_number then
      out = val[numstr(key)]
    elseif type(key) == S_string then
      out = val[key]
    end
  end

  -- Return alternative if out is absent. Lua's nil is JSON null/undefined;
  -- canonical TS `if (null == out) return alt` unifies null and undefined.
  if out == nil then
    return alt
  end

  return out
end

-- Get a list element; a negative integer key counts from the end.
local function getelem(val, key, alt)
  local out = NONE

  if NONE == val or NONE == key then
    return alt
  end

  if islist(val) then
    local nkey = listkey(key)
    if nil ~= nkey and nkey < 0 then
      nkey = #val + nkey
    end
    if nil ~= nkey and 0 <= nkey and nkey < #val then
      -- Convert 0-based to 1-based
      out = val[nkey + 1]
    end
  end

  -- A nil/JSON-null slot counts as "no value" → alt. Lua arrays cannot hold
  -- a nil hole, so the test harness carries a JSON null list element as the
  -- NULLMARK ("__NULL__") sentinel; treat it as no-value here too.
  -- Canonical TS: `if (null == out) return alt`.
  if NONE == out or NULLMARK == out then
    if NONE ~= alt and type(alt) == S_function then
      return alt()
    end
    return alt
  end

  return out
end

-- Convert different types of keys to string representation.
-- String keys are returned as is.
-- Number keys are converted to strings.
-- Floats are truncated to integers.
-- Booleans, objects, arrays, null, undefined all return empty string.
-- @param key (any) The key to convert
-- @return (string) The string representation of the key
local function strkey(key)
  key = denoval(key)
  if key == NONE or key == NULLMARK then
    return S_MT
  end

  if type(key) == S_string then
    return key
  end

  if type(key) == S_boolean then
    return S_MT
  end

  if type(key) == S_number then
    if key ~= key then
      return S_MT
    end
    return key % 1 == 0 and numstr(key) or numstr(math.floor(key))
  end

  return S_MT
end

-- Sorted keys of a map, or indexes of a list.
-- @param val (any) The object or array to get keys from
-- @return (table) Array of keys as strings
local function keysof(val)
  val = denoval(val)
  -- Marked, not plain. An UNMARKED empty table is a map by this port's own
  -- rules (ismap({}) is true, islist({}) is false), so an unmarked `{}` here
  -- claims keysof returned an object where the corpus wants [].
  if not isnode(val) then
    return setmetatable({}, { __jsontype = "array" })
  end

  if ismap(val) then
    -- For maps, collect all keys and sort them
    local keys = setmetatable({}, { __jsontype = "array" })
    for k, _ in pairs(val) do
      table.insert(keys, k)
    end
    clocale.sort(keys)
    return keys
  else
    -- For lists, create array of stringified indices (0-based to match JS/Go)
    local indexes = setmetatable({}, { __jsontype = "array" })
    for i = 1, #val do
      -- Subtract 1 to convert from Lua's 1-based to 0-based indexing
      table.insert(indexes, tostring(i - 1))
    end
    return indexes
  end
end

-- Value of property with name key in node val is defined.
-- @param val (any) The object to check
-- @param key (any) The key to check
-- @return (boolean) True if key exists in val
local function haskey(val, key)
  return getprop(val, key) ~= NONE
end

-- List the sorted keys of a map or list as an array of tuples of the form {key, value}
-- @param val (any) The object or array to convert to key-value pairs
-- @return (table) Array of {key, value} pairs
local function items(val)
  val = denoval(val)
  if type(val) ~= "table" then
    return setmetatable({}, { __jsontype = "array" })
  end

  local result = setmetatable({}, { __jsontype = "array" })

  if islist(val) then
    -- Handle array-like tables (0-based string keys like JS Object.entries)
    for i, v in ipairs(val) do
      table.insert(result, { tostring(i - 1), v })
    end
  else
    local keys = {}
    for k in pairs(val) do
      table.insert(keys, k)
    end
    clocale.sort(keys)

    for _, k in ipairs(keys) do
      table.insert(result, { k, val[k] })
    end
  end

  return result
end

-- Filter item values using check function.
-- check receives {key, value} pairs (1-indexed: [1]=key, [2]=value).
-- Returns array of values where check returns true.
local function filter(val, check)
  local all = items(val)
  local numall = size(all)
  local out = {}
  setmetatable(out, { __jsontype = "array" })
  for i = 1, numall do
    if check(all[i]) then
      table.insert(out, all[i][2])
    end
  end
  return out
end

-- Escape regular expression.
-- @param s (string) The string to escape
-- @return (string) The escaped string
local function escre(s)
  s = s or S_MT
  local result, _ = s:gsub("([.*+?^${}%(%)%[%]\\|])", "\\%1")
  return result
end

-- Escape URLs.
-- @param s (string) The string to escape
-- @return (string) The URL-encoded string
local function escurl(s)
  s = s or S_MT
  -- Match encodeURIComponent: preserve A-Za-z0-9 - _ . ~ ! ' ( ) *. %w follows the locale.
  local result, _ = s:gsub("([^A-Za-z0-9%-_%.~!'%(%)%*])", function(c)
    return string.format("%%%02X", string.byte(c))
  end)
  return result
end

-- Replace a search string (all), or a pattern, in a source string.
local function replace(s, from, to)
  local rs
  local ts = typify(s)
  if 0 == (T_string & ts) then
    rs = stringify(s)
  elseif 0 < ((T_noval | T_null) & ts) then
    rs = S_MT
  else
    rs = stringify(s)
  end
  if type(from) == "string" then
    -- Plain string replacement (all occurrences)
    return (rs:gsub(escre(from), to))
  else
    -- Pattern replacement
    return (rs:gsub(from, to))
  end
end

-- Return a sub-array. Start and end are 0-based, end is exclusive.
-- For numbers: clamp between start and end-1.
-- For strings: substring from start to end.
-- For lists: sub-list from start to end.
-- For other types: return val unchanged (if no start given).
local function slice(val, start, endidx, mutate)
  -- Number clamping: slice(num, min) or slice(num, min, max)
  if S_number == type(val) then
    local minv = (start ~= nil and S_number == type(start)) and start or (-1 / 0)
    local maxv = 1 / 0
    if S_number == type(endidx) then
      maxv = math.mininteger == endidx and endidx or endidx - 1
    end
    return math.min(math.max(val, minv), maxv)
  end

  local vlen = size(val)

  if endidx ~= nil and start == nil then
    start = 0
  end

  if start ~= nil then
    if start < 0 then
      endidx = vlen + start
      if endidx < 0 then
        endidx = 0
      end
      start = 0
    elseif endidx ~= nil then
      if endidx < 0 then
        endidx = vlen + endidx
        if endidx < 0 then
          endidx = 0
        end
      elseif vlen < endidx then
        endidx = vlen
      end
    else
      endidx = vlen
    end

    if vlen < start then
      start = vlen
    end

    if -1 < start and start <= endidx and endidx <= vlen then
      if islist(val) then
        if mutate then
          local j = start + 1
          for i = 1, endidx - start do
            val[i] = val[j]
            j = j + 1
          end
          for i = endidx - start + 1, #val do
            val[i] = nil
          end
          return val
        else
          local result = {}
          setmetatable(result, { __jsontype = "array" })
          for i = start + 1, endidx do
            table.insert(result, val[i])
          end
          return result
        end
      elseif S_string == type(val) then
        return string.sub(val, start + 1, endidx)
      end
    else
      if islist(val) then
        if mutate then
          for i = 1, #val do
            val[i] = nil
          end
          return val
        end
        return setmetatable({}, { __jsontype = "array" })
      elseif S_string == type(val) then
        return S_MT
      end
    end
  end

  return val
end

-- Flatten nested lists to a given depth.
local function flatten(val, depth)
  if not islist(val) then
    return val
  end
  depth = depth or 1
  local result = {}
  setmetatable(result, { __jsontype = "array" })

  for _, item in ipairs(val) do
    if (islist(item) or (type(item) == "table" and next(item) == nil)) and depth > 0 then
      local sub = flatten(item, depth - 1)
      for _, v in ipairs(sub) do
        table.insert(result, v)
      end
    else
      table.insert(result, item)
    end
  end
  return result
end

-- Pad a string or number.
-- Positive padlen = right-pad (padEnd), negative padlen = left-pad (padStart).
local function pad(val, padlen, padchar)
  -- Mirror TS canonical: stringify(null) is "null". Lua's nil corresponds
  -- to JSON null when input doesn't carry the runner's __NULL__ marker;
  -- explicitly coerce here so padding works the same as in TS.
  if val == nil then
    val = "null"
  else
    val = S_string == type(val) and val or stringify(val)
  end
  padlen = padlen or 44
  padchar = padchar or S_SP
  if #padchar > 1 then
    padchar = padchar:sub(1, 1)
  end

  if padlen >= 0 then
    -- Right-pad (padEnd)
    while #val < padlen do
      val = val .. padchar
    end
  else
    -- Left-pad (padStart)
    local abslen = -padlen
    while #val < abslen do
      val = padchar .. val
    end
  end
  return val
end

-- Delete a property from a node.
delprop = function(parent, key, inmap)
  if not iskey(key) then
    return parent
  end

  if iscondensed(parent) then
    error(S_CONDENSE_IMMUTABLE)
  end

  if inmap or ismap(parent) then
    parent[strkey(key)] = nil
  elseif islist(parent) then
    local keyI = listindex(key)
    if nil ~= keyI and keyI < #parent then
      -- Convert 0-based to 1-based
      table.remove(parent, keyI + 1)
    end
  end

  return parent
end

-- Build a JSON map from alternating key, value arguments.
local function jm(...)
  local kv = { ... }
  local kvsize = size(kv)
  local o = {}
  local i = 0
  while i < kvsize do
    local k = getprop(kv, i, "$KEY" .. i)
    k = S_string == type(k) and k or stringify(k)
    o[k] = getprop(kv, i + 1, nil)
    i = i + 2
  end
  return o
end

-- Define a JSON Array using function arguments.
local function jt(...)
  local v = { ... }
  local vsize = size(v)
  local a = {}
  setmetatable(a, { __jsontype = "array" })
  for i = 0, vsize - 1 do
    a[i + 1] = getprop(v, i, nil)
  end
  return a
end

-- Concatenate strings, merging separator char as needed.
-- Default separator is comma. When url=true, preserve protocol slashes.
-- @param arr (table) Array of parts to join
-- @param sep (string) Separator character (default: ',')
-- @param url (boolean) URL mode preserves leading protocol slashes
-- @return (string) The combined string
local function join(arr, sep, url)
  if not islist(arr) then
    return S_MT
  end

  local arrsize = size(arr)
  local sepdef = getdef(sep, S_CM)

  -- Escape separator for Lua patterns
  local function lua_pat_escape(c)
    return c:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
  end
  local seppat = (size(sepdef) == 1) and lua_pat_escape(sepdef) or nil

  -- Step 1: Filter to only string, non-empty values
  local string_items = {}
  for i = 1, #arr do
    local v = arr[i]
    local ts = typify(v)
    -- Canonical: keep only non-empty string parts and drop JSON nulls. Lua
    -- arrays cannot hold a nil hole, so a JSON null list element is carried as
    -- the placeholder string S_null ("null", null=false) or NULLMARK
    -- ("__NULL__", null=true); both are dropped here.
    if (0 < (T_string & ts)) and v ~= S_MT and v ~= S_null and v ~= NULLMARK then
      table.insert(string_items, { #string_items, v }) -- 0-based index, value
    end
  end

  -- Step 2: Process each element to clean separators
  local processed = {}
  for _, item in ipairs(string_items) do
    local idx = item[1] -- 0-based index among the values kept
    local s = item[2]

    if seppat ~= nil and seppat ~= S_MT then
      if url and idx == 0 then
        -- First element in URL mode: strip trailing seps only
        s = s:gsub(seppat .. "+$", S_MT)
      else
        if idx > 0 then
          -- Strip leading seps
          s = s:gsub("^" .. seppat .. "+", S_MT)
        end

        if idx < arrsize - 1 or not url then
          -- Strip trailing seps
          s = s:gsub(seppat .. "+$", S_MT)
        end

        -- A match uses up the character after its run, which hides a run right
        -- behind that character, so the pattern runs twice.
        local run = "([^" .. seppat .. "]" .. seppat .. ")" .. seppat .. "+([^" .. seppat .. "])"
        s = s:gsub(run, "%1%2")
        s = s:gsub(run, "%1%2")
      end
    end

    if s ~= S_MT then
      table.insert(processed, s)
    end
  end

  return table.concat(processed, sepdef)
end

-- Safely stringify a value for humans (NOT JSON!)
-- Strings are returned as-is (not quoted).
-- @param val (any) The value to stringify
-- @param maxlen (number) Optional maximum length for result
-- @param pretty (boolean) Optional pretty mode with ANSI colors
-- @return (string) String representation of the value
stringify = function(val, maxlen, pretty)
  local valstr = S_MT
  pretty = pretty and true or false

  -- Absent/undefined (canonical TS NONE): empty string (or "<>" pretty).
  if val == nil then
    return pretty and "<>" or valstr
  end

  -- JSON null (canonical TS null): JSON.stringify(null) === "null".
  if val == NULLMARK then
    return "null"
  end

  if type(val) == S_string then
    valstr = val
  else
    local function sort_keys(t)
      local keys = {}
      for k in pairs(t) do
        table.insert(keys, k)
      end
      clocale.sort(keys)
      return keys
    end

    local function serialize(obj, seen)
      seen = seen or {}

      if type(obj) == "table" and seen[obj] then
        return "..."
      end

      local obj_type = type(obj)

      if obj == nil or obj == NULLMARK then
        return "null"
      elseif obj_type == S_number then
        return numstr(obj, true)
      elseif obj_type == S_boolean then
        return tostring(obj)
      elseif obj_type == S_function then
        return S_FUNCVIZ
      elseif obj_type ~= "table" then
        return tostring(obj)
      end

      seen[obj] = true

      local parts = {}
      local is_arr = islist(obj)

      if is_arr then
        for i = 1, #obj do
          table.insert(parts, serialize(obj[i], seen))
        end
      else
        local keys = sort_keys(obj)
        for _, k in ipairs(keys) do
          table.insert(parts, k .. S_CN .. serialize(obj[k], seen))
        end
      end

      seen[obj] = nil

      if is_arr then
        return S_OS .. table.concat(parts, ",") .. S_CS
      else
        return "{" .. table.concat(parts, ",") .. "}"
      end
    end

    local success, result = pcall(function()
      return serialize(val)
    end)

    if success then
      valstr = result
    else
      valstr = "__STRINGIFY_FAILED__"
    end
  end

  -- Handle maxlen
  if maxlen ~= nil and maxlen > -1 then
    if maxlen < #valstr then
      valstr = string.sub(valstr, 1, maxlen - 3) .. "..."
    end
  end

  if pretty then
    local c = { 81, 118, 213, 39, 208, 201, 45, 190, 129, 51, 160, 121, 226, 33, 207, 69 }
    local r = "\x1b[0m"
    local d = 0
    local function cc(n)
      return "\x1b[38;5;" .. n .. "m"
    end
    local o = cc(c[1])
    local t = o
    for i = 1, #valstr do
      local ch = valstr:sub(i, i)
      if ch == "{" or ch == S_OS then
        d = d + 1
        o = cc(c[(d % #c) + 1])
        t = t .. o .. ch
      elseif ch == "}" or ch == S_CS then
        t = t .. o .. ch
        d = d - 1
        o = cc(c[(d % #c) + 1])
      else
        t = t .. o .. ch
      end
    end
    return t .. r
  end

  return valstr
end

-- Convert a value to JSON string representation (matching JSON.stringify behavior).
local function jsonify(val, flags)
  local escapes = {
    ['"'] = '\\"',
    ["\\"] = "\\\\",
    ["\b"] = "\\b",
    ["\f"] = "\\f",
    ["\n"] = "\\n",
    ["\r"] = "\\r",
    ["\t"] = "\\t",
  }

  -- A string or a key as JSON.stringify writes it.
  local function quote(s)
    local body = s:gsub('[\0-\31"\\]', function(c)
      return escapes[c] or string.format("\\u%04x", c:byte())
    end)
    return '"' .. body .. '"'
  end

  local str = S_null

  if val ~= nil then
    local ok, result = pcall(function()
      local indent_size = getprop(flags, "indent", 2)
      local offset = getprop(flags, "offset", 0)

      -- Recursive JSON serializer matching JSON.stringify(val, null, indent)
      local function ser(v, depth)
        if v == nil then
          return S_null
        elseif type(v) == S_boolean then
          return tostring(v)
        elseif type(v) == S_number then
          return numstr(v, true)
        elseif type(v) == S_string then
          return quote(v)
        elseif type(v) == S_function then
          return nil -- Functions are omitted in JSON
        elseif type(v) == "table" then
          if islist(v) then
            if #v == 0 then
              return "[]"
            end
            local parts = {}
            for i = 1, #v do
              local sv = ser(v[i], depth + 1)
              table.insert(parts, sv or S_null)
            end
            if indent_size == 0 then
              return "[" .. table.concat(parts, ",") .. "]"
            end
            local pad_str = string.rep(" ", indent_size * (depth + 1) + offset)
            local close_pad = string.rep(" ", indent_size * depth + offset)
            return "[\n"
              .. pad_str
              .. table.concat(parts, ",\n" .. pad_str)
              .. "\n"
              .. close_pad
              .. "]"
          else
            -- Map/object
            local keys_list = keysof(v)
            if #keys_list == 0 then
              return "{}"
            end
            local parts = {}
            local kv_sep = indent_size == 0 and ":" or ": "
            for _, k in ipairs(keys_list) do
              local sv = ser(v[k], depth + 1)
              if sv ~= nil then -- Skip undefined values
                table.insert(parts, quote(k) .. kv_sep .. sv)
              end
            end
            if #parts == 0 then
              return "{}"
            end
            if indent_size == 0 then
              return "{" .. table.concat(parts, ",") .. "}"
            end
            local pad_str = string.rep(" ", indent_size * (depth + 1) + offset)
            local close_pad = string.rep(" ", indent_size * depth + offset)
            return "{\n"
              .. pad_str
              .. table.concat(parts, ",\n" .. pad_str)
              .. "\n"
              .. close_pad
              .. "}"
          end
        end
        return S_null
      end

      local jsonstr = ser(val, 0)
      if jsonstr == nil then
        return S_null
      end
      return jsonstr
    end)

    if ok and result ~= nil then
      str = result
    else
      str = "__JSONIFY_FAILED__"
    end
  end

  return str
end

-- Build a human friendly path string.
-- @param val (any) The path as array or string
-- @param startin (number) Optional start index
-- @param endin (number) Optional end index
-- @return (string) Formatted path string
local function pathify(val, startin, endin)
  local pathstr = NONE
  local path = NONE

  -- Convert input to path array. A JSON null (NULLMARK) is a scalar value,
  -- not a string path, so it falls through to the <unknown-path:null> branch
  -- (canonical TS: pathify(null) === '<unknown-path:null>').
  if islist(val) then
    path = val
  elseif val == NULLMARK then
    path = NONE
  elseif type(val) == S_string then
    path = { val }
    setmetatable(path, {
      __jsontype = "array",
    })
  elseif type(val) == S_number then
    path = { val }
    setmetatable(path, {
      __jsontype = "array",
    })
  end

  -- Calculate start and end indices
  local start = startin == nil and 0 or startin >= 0 and startin or 0
  local endidx = endin == nil and 0 or endin >= 0 and endin or 0

  if path ~= NONE and start >= 0 then
    -- Slice path array from start to end
    local sliced = {}
    for i = start + 1, #path - endidx do
      table.insert(sliced, path[i])
    end
    path = sliced

    if #path == 0 then
      pathstr = "<root>"
    else
      -- Filter valid path elements using iskey
      local filtered = {}
      for _, p in ipairs(path) do
        if iskey(p) then
          table.insert(filtered, p)
        end
      end

      -- Map elements to strings with special handling
      local mapped = {}
      for _, p in ipairs(filtered) do
        if type(p) == S_number then
          -- Floor number and convert to string
          table.insert(mapped, numstr(math.floor(p)))
        else
          -- Replace dots with S_MT for strings
          local replacedP = string.gsub(p, "%.", S_MT)
          table.insert(mapped, replacedP)
        end
      end

      -- Join with dots
      pathstr = table.concat(mapped, S_DT)
    end
  end

  -- Handle unknown paths
  if pathstr == NONE then
    pathstr = "<unknown-path"
    if val == NONE then
      pathstr = pathstr .. S_MT
    else
      pathstr = pathstr .. (S_CN .. stringify(val, 47))
    end
    pathstr = pathstr .. ">"
  end

  return pathstr
end

-- Set a value deep inside a node at a key path.
local function setpath(store, path, val, injdef)
  -- Same contract as setprop/delprop: a condensed store is immutable.
  if iscondensed(store) then
    error(S_CONDENSE_IMMUTABLE)
  end

  local pathType = typify(path)

  local parts
  if 0 < (T_list & pathType) then
    parts = path
  elseif 0 < (T_string & pathType) then
    parts = {}
    for part in string.gmatch(path, "([^%.]+)") do
      table.insert(parts, part)
    end
  elseif 0 < (T_number & pathType) then
    parts = { path }
    setmetatable(parts, { __jsontype = "array" })
  else
    return NONE
  end

  local base = getprop(injdef, S_base)
  local numparts = size(parts)
  local parent = getprop(store, base, store)

  for pI = 0, numparts - 2 do
    local partKey = getelem(parts, pI)
    local nextParent = getprop(parent, partKey)
    if not isnode(nextParent) then
      local nextKey = getelem(parts, pI + 1)
      if 0 < (T_number & typify(nextKey)) then
        nextParent = {}
        setmetatable(nextParent, { __jsontype = "array" })
      else
        nextParent = {}
      end
      setprop(parent, partKey, nextParent)
    end
    parent = nextParent
  end

  local lastKey = getelem(parts, -1)

  if type(val) == "table" and val["`$DELETE`"] then
    delprop(parent, lastKey)
  else
    setprop(parent, lastKey, val)
  end

  return parent
end

-- Clone a JSON-like data structure.
-- NOTE: function value references are copied, *not* cloned.
-- @param val (any) The value to clone
-- @param flags (table) Optional flags to control cloning behavior
-- @return (any) Deep copy of the value
local function clone(val, flags)
  val = denoval(val)
  -- Handle nil value
  if val == nil then
    return nil
  end

  -- Initialize flags if not provided
  flags = flags or {}
  if flags.func == nil then
    flags.func = true
  end

  -- Handle functions
  if type(val) == "function" then
    if flags.func then
      return val
    end
    return nil
  end

  -- Handle tables (both arrays and objects)
  if type(val) == "table" then
    local refs = {} -- To store function references
    local new_table = {}

    -- Get the original metatable if any
    local mt = getmetatable(val)

    -- Clone table contents
    for k, v in pairs(val) do
      -- Handle function values specially
      if type(v) == "function" then
        if flags.func then
          refs[#refs + 1] = v
          new_table[k] = ("$FUNCTION:" .. #refs)
        end
      elseif type(v) == "string" then
        -- A text that reads like a placeholder has to come back as itself.
        if v:sub(1, 1) == S_DS and v:match("^%$FUNCTION:%d+$") then
          refs[#refs + 1] = v
          v = "$FUNCTION:" .. #refs
        end
        new_table[k] = v
      else
        new_table[k] = clone(v, flags)
      end
    end

    -- If we have kept values, we need to restore them
    if #refs > 0 then
      -- Replace placeholders with the values they stand for
      for k, v in pairs(new_table) do
        if type(v) == "string" then
          local func_idx = v:match("^%$FUNCTION:(%d+)$")
          if func_idx then
            new_table[k] = refs[tonumber(func_idx)]
          end
        end
      end
    end

    -- Restore the original metatable if it existed
    if mt then
      setmetatable(new_table, mt)
    end

    return new_table
  end

  -- For all other types (numbers, strings, booleans), return as is
  return val
end

-- Safely set a property. Undefined arguments and invalid keys are ignored.
-- Returns the (possibly modified) parent.
-- If the parent is a list, and the key is negative, prepend the value.
-- NOTE: If the key is above the list size, append the value; below, prepend.
-- @param parent (table) The parent object or array
-- @param key (any) The key to set
-- @param val (any) The value to set
-- @param inmap (boolean) Parent is known to be a map (for internal calls)
-- @return (table) The modified parent
setprop = function(parent, key, val, inmap)
  if not iskey(key) then
    return parent
  end

  if iscondensed(parent) then
    error(S_CONDENSE_IMMUTABLE)
  end

  if inmap or ismap(parent) then
    parent[type(key) == S_number and numstr(key) or key] = val
  elseif islist(parent) then
    local keyI = listkey(key)

    if keyI == nil then
      return parent
    end

    -- Set or append value at position keyI
    if keyI >= 0 then
      -- Clamp to the end (append), then convert to Lua 1-based indexing.
      parent[math.min(keyI, #parent) + 1] = val
    -- Prepend value if keyI is negative
    else
      table.insert(parent, 1, val)
    end
  end

  return parent
end

-- Walk a data structure depth first, applying a function to each value.
-- The `path` argument passed to the before/after callbacks is a single
-- mutable array per depth, shared across all callback invocations for the
-- lifetime of this top-level walk call. Callbacks that need to store the
-- path MUST clone it (e.g. via a shallow copy); the contents will otherwise
-- be overwritten by subsequent visits.
-- @param val (any) The value to walk
-- @param before (function) Applied before descending into a node
-- @param after (function) Applied after descending into a node
-- @param maxdepth (number) Maximum recursive depth (default MAXDEPTH)
-- @param key (any) Current key (for recursive calls)
-- @param parent (table) Current parent (for recursive calls)
-- @param path (table) Current path (for recursive calls)
-- @param pool (table) Per-depth reusable path arrays (for recursive calls)
-- @return (any) The transformed value
local function walk(val, before, after, maxdepth, key, parent, path, pool)
  val = denoval(val)
  if nil == pool then
    pool = {}
    local rootPath = {}
    setmetatable(rootPath, { __jsontype = "array" })
    pool[0] = rootPath
  end
  if nil == path then
    path = pool[0]
  end

  local depth = #path

  local out
  if nil == before then
    out = val
  else
    out = before(key, val, parent, path)
  end

  maxdepth = (maxdepth ~= nil and maxdepth >= 0) and maxdepth or MAXDEPTH
  if 0 == maxdepth or (0 < maxdepth and maxdepth <= depth) then
    return out
  end

  if isnode(out) then
    local childDepth = depth + 1
    local childPath = pool[childDepth]
    if nil == childPath then
      childPath = {}
      setmetatable(childPath, { __jsontype = "array" })
      pool[childDepth] = childPath
    end
    -- Sync prefix [1..depth] from the current path. Only needed once per
    -- parent: siblings share the same prefix and will each overwrite slot
    -- [childDepth] below.
    for i = 1, depth do
      childPath[i] = path[i]
    end

    local inmap = ismap(out)

    for _, item in ipairs(items(out)) do
      local ckey, child = item[1], item[2]

      childPath[childDepth] = S_MT .. tostring(ckey)

      setprop(out, ckey, walk(child, before, after, maxdepth, ckey, out, childPath, pool), inmap)
    end
  end

  if nil ~= after then
    out = after(key, out, parent, path)
  end

  return out
end

-- Merge a list of values into each other. Later values have
-- precedence. Nodes override scalars. Node kinds (list or map)
-- override each other, and do *not* merge. The first element is
-- modified.
-- @param val (any) Array of values to merge
-- @param maxdepth (number) Optional maximum depth for merge
-- @return (any) The merged result
local function merge(val, maxdepth)
  val = denoval(val)
  local md = slice(getdef(maxdepth, MAXDEPTH), 0)
  local out

  -- Handle edge cases
  if not islist(val) then
    return val
  end

  local list = val

  -- Use rawlen or find max integer key to handle nil gaps in arrays.
  local lenlist = #list
  if lenlist == 0 then
    -- Check for nil gaps: find the actual max integer key.
    for k in pairs(list) do
      if type(k) == S_number and k > lenlist then
        lenlist = k
      end
    end
  end

  if lenlist == 0 then
    return NONE
  elseif lenlist == 1 then
    return list[1]
  end

  out = getprop(list, 0, {})

  for oI = 2, lenlist do
    local obj = list[oI]

    if not isnode(obj) then
      -- Nodes win
      out = obj
    else
      -- Current value at path end in overriding node, and whether it is a map.
      local cur, inmap = { out }, {}

      -- Current value at path end in destination node.
      local dst = { out }

      local function before(key, bval, _parent, path)
        local pI = size(path)

        if md <= pI then
          setprop(cur[pI], key, bval, inmap[pI])

        -- Scalars just override directly.
        elseif not isnode(bval) then
          cur[pI + 1] = bval

        -- Descend into override node.
        else
          -- Descend into destination node using same key.
          -- NOT `a and b or c`: that idiom silently yields `c` whenever `b`
          -- is falsy, and `getprop` returns exactly that for a key the
          -- destination does not have. `dst[pI + 1]` then kept the PREVIOUS
          -- sibling's destination node, so the next key descended into it and
          -- the two ended up sharing ONE table holding the union of both.
          if 0 < pI then
            dst[pI + 1] = getprop(dst[pI], key)
          end
          local tval = dst[pI + 1]

          -- Matching override and destination so continue with their values.
          if typify(bval) == typify(tval) then
            cur[pI + 1], inmap[pI + 1] = tval, ismap(tval)

          -- Otherwise the override wins: a plain node is copied, taking
          -- nothing from the destination, so no later merge writes into it.
          elseif 0 == (T_instance & typify(bval)) then
            inmap[pI + 1] = not islist(bval)
            cur[pI + 1] = inmap[pI + 1] and {} or setmetatable({}, { __jsontype = "array" })
            dst[pI + 1] = NONE

          -- A class instance is kept as is, so there is nothing to descend.
          else
            cur[pI + 1] = bval
            bval = NONE
          end
        end

        return bval
      end

      local function after(key, _aval, parent, path)
        local cI = size(path)
        local target = cur[cI]
        local value = cur[cI + 1]

        setprop(target, key, value, inmap[cI])

        if 0 == cI then
          return value
        end

        -- walk writes this back into the override, so it is the override's
        -- own child.
        if islist(parent) then
          return parent[tonumber(key) + 1]
        end
        return parent[key]
      end

      -- Walk overriding node, creating paths in output as needed.
      out = walk(obj, before, after, maxdepth)
    end
  end

  if 0 == md then
    out = getelem(list, -1)
    out = islist(out) and setmetatable({}, { __jsontype = "array" }) or ismap(out) and {} or out
  end

  return out
end

-- Get a value deep inside a node using a key path.
-- @param store (table) The data store to search in
-- @param path (string|table|number) The path to the value
-- @param injdef (table) Optional injection definition
-- @return (any) The value at the path
getpath = function(store, path, injdef)
  -- Operate on a string array, a copy: a number part reads as its string
  -- form, and any other non-string part misses.
  local parts
  if islist(path) then
    parts = setmetatable({}, { __jsontype = "array" })
    for i = 1, #path do
      local part = path[i]
      if type(part) == S_number then
        parts[i] = numstr(part)
      elseif type(part) == S_string then
        parts[i] = part
      else
        return NONE
      end
    end
  elseif type(path) == S_string then
    -- Split by '.' like JS split('.'): "a.b" -> ["a","b"], "." -> ["",""], "" -> [""]
    parts = {}
    local pos = 1
    local len = #path
    while pos <= len do
      local dotpos = path:find(".", pos, true)
      if dotpos then
        table.insert(parts, path:sub(pos, dotpos - 1))
        pos = dotpos + 1
      else
        table.insert(parts, path:sub(pos))
        pos = len + 1
      end
    end
    if pos == 1 then
      -- Empty string
      parts = { S_MT }
    elseif pos ~= len + 1 then
      -- Path ends with a dot
      table.insert(parts, S_MT)
    end
    -- Handle trailing dot: "a." -> ["a", ""]
    if len > 0 and path:sub(len, len) == "." then
      table.insert(parts, S_MT)
    end
  elseif type(path) == S_number then
    parts = { numstr(path) }
  else
    return NONE
  end

  -- A condensed store answers a path as the node it was built from does,
  -- touching only the nodes on the path. A base changes what the path
  -- resolves against, so then it is expanded instead.
  if iscondensed(store) then
    if nil == injdef or nil == getprop(injdef, S_base) then
      -- A stored null materialises as nil, so it reads as absent (Group A).
      return condenseMaterialise(store, condenseResolve(store, store[S_condroot], parts))
    end
    store = expand(store)
  end

  local val = store
  local base = getprop(injdef, S_base)
  local src = getprop(store, base, store)
  local numparts = #parts
  local dparent = getprop(injdef, "dparent")

  -- An empty path (incl empty string) just finds the store.
  if path == nil or store == nil or (1 == numparts and S_MT == parts[1]) then
    val = src
  elseif 0 < numparts then
    -- Check for $ACTIONs
    if 1 == numparts then
      val = getprop(store, parts[1])
    end

    if not isfunc(val) then
      val = src

      -- Check for meta path syntax: field$=value or field$~value
      local m1, _, m3 = parts[1]:match("^([^$]+)%$([=~])(.+)$")
      if m1 and injdef and injdef.meta then
        val = getprop(injdef.meta, m1)
        parts[1] = m3
      end

      local dpath = getprop(injdef, "dpath")

      local pI = 0
      while NONE ~= val and pI < numparts do
        local part = parts[pI + 1] -- Lua 1-based

        if injdef and S_DKEY == part then
          part = getprop(injdef, S_key)
        elseif injdef and part and #part > 5 and part:sub(1, 5) == "$GET:" then
          -- $GET:path$ -> get store value, use as path part (strip trailing $)
          part = stringify(getpath(src, slice(part, 5, -1)))
        elseif injdef and part and #part > 5 and part:sub(1, 5) == "$REF:" then
          -- $REF:refpath$ -> get spec value, use as path part (strip trailing $)
          part = stringify(getpath(getprop(store, S_DSPEC), slice(part, 5, -1)))
        elseif injdef and part and #part > 6 and part:sub(1, 6) == "$META:" then
          -- $META:metapath$ -> get meta value, use as path part (strip trailing $)
          part = stringify(getpath(getprop(injdef, "meta"), slice(part, 6, -1)))
        end

        -- $$ escapes $ (skip the pattern gsub for the common no-"$$" segment)
        if part and type(part) == S_string and part:find("$$", 1, true) then
          part = part:gsub("%$%$", "$")
        end

        if S_MT == part then
          local ascends = 0
          while pI + 1 < numparts and S_MT == parts[pI + 2] do
            ascends = ascends + 1
            pI = pI + 1
          end

          if injdef and 0 < ascends then
            if pI == numparts - 1 then
              ascends = ascends - 1
            end

            if 0 == ascends then
              val = dparent
            else
              local remaining = {}
              setmetatable(remaining, { __jsontype = "array" })
              for ri = pI + 2, numparts do
                table.insert(remaining, parts[ri])
              end
              local fullpath = flatten({ slice(dpath, 0 - ascends), remaining })

              if ascends <= size(dpath) then
                val = getpath(store, fullpath)
              else
                val = NONE
              end
              break
            end
          else
            val = dparent
          end
        else
          val = getprop(val, part)
        end

        pI = pI + 1
      end
    end
  end

  -- Injdef may provide a custom handler to modify found value.
  local handler = getprop(injdef, "handler")
  if nil ~= injdef and isfunc(handler) then
    local ref = pathify(path)
    val = handler(injdef, val, ref, store)
  end

  return val
end

-- Injection "class" for managing injection state.
-- Methods: descend, child, setval

local Injection = {}
Injection.__index = Injection

function Injection:new(val, parent)
  local o = {
    mode = M_VAL,
    full = false,
    keyI = 0,
    keys = { S_DTOP },
    key = S_DTOP,
    val = val,
    parent = parent,
    path = { S_DTOP },
    nodes = { parent },
    handler = _injecthandler,
    errs = {},
    meta = {},
    dparent = NONE,
    dpath = { S_DTOP },
    base = S_DTOP,
    modify = NONE,
    prior = NONE,
    extra = NONE,
    named = false,
    map = NONE,
  }
  setmetatable(o, self)
  return o
end

-- Whether the parent is a map, as inject found it: ismap would read all its
-- keys again for each of them.
function Injection:inmap()
  return NONE ~= self.map and self.parent == self.map or ismap(self.parent)
end

function Injection:__tostring()
  return "INJ"
    .. S_CN
    .. pad(pathify(self.path, 1))
    .. (MODENAME[self.mode] or "")
    .. (self.full and "/full" or "")
    .. S_CN
    .. "key="
    .. self.keyI
    .. S_FS
    .. tostring(self.key)
    .. S_FS
    .. S_OS
    .. table.concat(self.keys, ",")
    .. S_CS
    .. "  p="
    .. stringify(self.parent, -1, 1)
    .. "  m="
    .. stringify(self.meta, -1, 1)
    .. "  d/"
    .. pathify(self.dpath, 1)
    .. "="
    .. stringify(self.dparent, -1, 1)
    .. "  r="
    .. stringify(getprop(getprop(self.nodes, 0), S_DTOP), -1, 1)
end

function Injection:descend()
  if self.meta.__d == nil then
    self.meta.__d = 0
  end
  self.meta.__d = self.meta.__d + 1

  local parentkey = getelem(self.path, -2)

  if NONE == self.dparent then
    if 1 < size(self.dpath) then
      self.dpath = flatten({ self.dpath, parentkey })
    end
  else
    if parentkey ~= nil then
      self.dparent = denoval(getprop(self.dparent, parentkey))

      local lastpart = getelem(self.dpath, -1)
      if lastpart == "$:" .. tostring(parentkey) then
        self.dpath = slice(self.dpath, -1)
      else
        self.dpath = flatten({ self.dpath, parentkey })
      end
    end
  end

  return self.dparent
end

function Injection:child(keyI, keys)
  local key = strkey(keys[keyI + 1]) -- Lua 1-based
  local val = self.val

  local cinj = Injection:new(getprop(val, key), val)
  cinj.keyI = keyI
  cinj.keys = keys
  cinj.key = key
  cinj.map = self.childmap

  cinj.path = flatten({ getdef(self.path, {}), key })
  cinj.nodes = flatten({ getdef(self.nodes, {}), { val } })

  cinj.mode = self.mode
  cinj.handler = self.handler
  cinj.modify = self.modify
  cinj.base = self.base
  cinj.meta = self.meta
  cinj.errs = self.errs
  cinj.prior = self

  cinj.dpath = flatten({ self.dpath })
  cinj.dparent = self.dparent

  return cinj
end

function Injection:setval(val, ancestor)
  local parent
  if ancestor == nil or ancestor < 2 then
    -- A list keeps the removed slot as a hole until inject's loop ends.
    if NONE == val and islist(self.parent) then
      parent = setprop(self.parent, self.key, SKIP)
    elseif NONE == val then
      self.parent = delprop(self.parent, self.key, self:inmap())
      parent = self.parent
    else
      parent = setprop(self.parent, self.key, val, self:inmap())
    end
  else
    local aval = getelem(self.nodes, 0 - ancestor)
    local akey = getelem(self.path, 0 - ancestor)
    if NONE == val then
      parent = delprop(aval, akey)
    else
      parent = setprop(aval, akey, val)
    end
  end
  return parent
end

-- Inject values from a data store into a node recursively.
-- @param val (any) The value to inject into
-- @param store (table) The data store
-- @param injdef (table) Optional injection definition
-- @return (any) The injected result
local function inject(val, store, injdef)
  local valtype = type(val)
  local inj = injdef

  -- Create state if at root of injection.
  if NONE == injdef or (injdef and injdef.mode == nil) then
    local parent = { [S_DTOP] = val }
    inj = Injection:new(val, parent)
    inj.dparent = store
    inj.errs = getprop(store, S_DERRS, {})
    inj.meta.__d = 0

    if NONE ~= injdef then
      inj.modify = injdef.modify ~= nil and injdef.modify or inj.modify
      inj.extra = injdef.extra ~= nil and injdef.extra or inj.extra
      inj.meta = injdef.meta ~= nil and injdef.meta or inj.meta
      inj.handler = injdef.handler ~= nil and injdef.handler or inj.handler
    end
  end

  inj:descend()

  inj.named = false
  inj.childmap = NONE

  -- Descend into node.
  if isnode(val) then
    local nodekeys

    if ismap(val) then
      local regular_keys = {}
      local ds_keys = {}
      for k, _ in pairs(val) do
        if type(k) == S_string and k:find("`$", 1, true) then
          table.insert(ds_keys, k)
        else
          table.insert(regular_keys, k)
        end
      end
      clocale.sort(regular_keys)
      clocale.sort(ds_keys)
      nodekeys = flatten({ regular_keys, ds_keys })
      inj.named = 0 < #regular_keys
      inj.childmap = val
    else
      nodekeys = {}
      for i = 1, #val do
        table.insert(nodekeys, i - 1) -- 0-based indices
      end
    end

    local nkI = 0
    while nkI < #nodekeys do
      local childinj = inj:child(nkI, nodekeys)
      local nodekey = childinj.key
      childinj.mode = M_KEYPRE

      -- Perform key:pre mode injection
      local prekey = _injectstr(nodekey, store, childinj)

      -- The injection may modify child processing.
      nkI = childinj.keyI
      nodekeys = childinj.keys

      -- Prevent further processing by returning undefined prekey
      if prekey ~= NONE then
        childinj.val = getprop(val, prekey)
        childinj.mode = M_VAL

        -- Perform val mode injection
        inject(childinj.val, store, childinj)

        -- Perform key:post mode injection
        childinj.mode = M_KEYPOST
        _injectstr(nodekey, store, childinj)

        nkI = childinj.keyI
        nodekeys = childinj.keys
      end

      nkI = nkI + 1
    end

    if islist(val) then
      local kept = 0
      for i = 1, #val do
        if SKIP ~= val[i] then
          kept = kept + 1
          val[kept] = val[i]
        end
      end
      slice(val, 0, kept, true)
    end
  elseif S_string == valtype then
    inj.mode = M_VAL
    val = _injectstr(val, store, inj)
    if SKIP ~= val then
      inj:setval(val)
    end
  end

  -- Custom modification
  if inj.modify and SKIP ~= val then
    local mkey = inj.key
    local mparent = inj.parent
    local mval = getprop(mparent, mkey)
    if SKIP == mval then
      mval = NONE
    end
    inj.modify(mval, mkey, mparent, inj, store)
  end

  inj.val = val

  return getprop(inj.parent, S_DTOP)
end

-- Delete a key from a map or list.
local function transform_DELETE(inj)
  inj:setval(NONE)
  return NONE
end

-- Copy value from source data.
local function transform_COPY(inj, _val)
  local ijname = "COPY"

  if not checkPlacement(M_VAL, ijname, T_any, inj) then
    return NONE
  end

  local out = getprop(inj.dparent, inj.key)
  inj:setval(out)
  return out
end

-- As a value, inject the key of the parent node.
local function transform_KEY(inj)
  local mode, path, parent = inj.mode, inj.path, inj.parent

  if M_VAL ~= mode then
    return NONE
  end

  -- Key is defined by $KEY meta property.
  local keyspec = getprop(parent, S_BKEY)
  if keyspec ~= NONE then
    delprop(parent, S_BKEY)
    return getprop(inj.dparent, keyspec)
  end

  return getprop(getprop(parent, S_BANNO), S_KEY, getelem(path, -2))
end

-- Store annotation data about a node.
local function transform_ANNO(inj)
  delprop(inj.parent, S_BANNO)
  return NONE
end

-- Merge a list of objects into the current object.
local function transform_MERGE(inj)
  local mode, key, parent = inj.mode, inj.key, inj.parent

  local out = NONE

  if M_KEYPRE == mode then
    out = key
  elseif M_KEYPOST == mode then
    out = key

    local args = getprop(parent, key)
    if not islist(args) then
      args = { args }
      setmetatable(args, { __jsontype = "array" })
    end

    -- Remove the $MERGE command from parent.
    inj:setval(NONE)

    local mergelist = flatten({ { parent }, args, { clone(parent) } })
    setmetatable(mergelist, { __jsontype = "array" })
    merge(mergelist)
  end

  return out
end

-- Helper: injectChild
local function injectChild(child, store, inj)
  local cinj = inj

  if nil ~= inj.prior then
    if nil ~= inj.prior.prior then
      cinj = inj.prior.prior:child(inj.prior.keyI, inj.prior.keys)
      cinj.val = child
      setprop(cinj.parent, inj.prior.key, child)
    else
      cinj = inj.prior:child(inj.keyI, inj.keys)
      cinj.val = child
      setprop(cinj.parent, inj.key, child)
    end
  end

  inject(child, store, cinj)
  return cinj
end

-- Convert a node to a list.
-- Format: ['`$EACH`', '`source-path-of-node`', child-template]
local function transform_EACH(inj, _val, _ref, store)
  local ijname = "EACH"

  if not checkPlacement(M_VAL, ijname, T_list, inj) then
    return NONE
  end

  -- Remove remaining keys to avoid spurious processing.
  local trimmed = slice(inj.keys, 0, 1)
  -- Replace keys in-place
  for i = #inj.keys, 1, -1 do
    inj.keys[i] = nil
  end
  for i, v in ipairs(trimmed) do
    inj.keys[i] = v
  end

  -- Get arguments: ['`$EACH`', 'source-path', child-template]
  local each_args = injectorArgs({ T_string, T_any }, slice(inj.parent, 1))
  local err = each_args[1]
  if NONE ~= err then
    table.insert(inj.errs, "$" .. ijname .. ": " .. err)
    return NONE
  end
  local srcpath = each_args[2]
  local child = clone(each_args[3])

  -- Source data.
  local srcstore = getprop(store, inj.base, store)
  local src = getpath(srcstore, srcpath, inj)
  local srctype = typify(src)

  local tcur
  local tval = {}
  setmetatable(tval, { __jsontype = "array" })

  local tkey = getelem(inj.path, -2)
  local target = getelem(inj.nodes, -2, function()
    return getelem(inj.nodes, -1)
  end)

  -- Create clones of the child template for each value of the source.
  if 0 < (T_list & srctype) then
    for _, item in ipairs(items(src)) do
      table.insert(tval, clone(child))
    end
  elseif 0 < (T_map & srctype) then
    for _, item in ipairs(items(src)) do
      local merged = merge({ clone(child), { [S_BANNO] = { KEY = item[1] } } }, 1)
      table.insert(tval, merged)
    end
  end

  local rval = {}
  setmetatable(rval, { __jsontype = "array" })

  if 0 < size(tval) then
    -- Get source values
    local srcvals = {}
    setmetatable(srcvals, { __jsontype = "array" })
    if islist(src) then
      for i = 1, #src do
        table.insert(srcvals, src[i])
      end
    elseif ismap(src) then
      for _, item in ipairs(items(src)) do
        table.insert(srcvals, item[2])
      end
    end

    local ckey = getelem(inj.path, -2)
    local tpath = slice(inj.path, -1)

    -- Split srcpath into parts
    local srcparts = {}
    if type(srcpath) == S_string then
      for p in srcpath:gmatch("([^%.]+)") do
        table.insert(srcparts, p)
      end
    end
    local dpath = flatten({ S_DTOP, srcparts, "$:" .. tostring(ckey) })

    tcur = { [ckey] = srcvals }

    if 1 < size(tpath) then
      local pkey = getelem(inj.path, -3, S_DTOP)
      tcur = { [pkey] = tcur }
      table.insert(dpath, "$:" .. tostring(pkey))
    end

    local tinj = inj:child(0, { ckey })
    tinj.path = tpath
    tinj.nodes = slice(inj.nodes, -1)
    tinj.parent = getelem(tinj.nodes, -1)
    setprop(tinj.parent, ckey, tval)
    tinj.val = tval
    tinj.dpath = dpath
    tinj.dparent = tcur

    inject(tval, store, tinj)
    rval = tinj.val
  end

  setprop(target, tkey, rval)

  -- Prevent callee from damaging first list entry.
  return getelem(rval, 0)
end

-- Convert a node to a map.
-- Format: { '`$PACK`':['`source-path`', child-template]}
local function transform_PACK(inj, _val, _ref, store)
  local key, path, parent, nodes = inj.key, inj.path, inj.parent, inj.nodes

  local ijname = "PACK"

  if not checkPlacement(M_KEYPRE, ijname, T_map, inj) then
    return NONE
  end

  -- Get arguments.
  local args = getprop(parent, key)
  local pack_args = injectorArgs({ T_string, T_any }, args)
  local err = pack_args[1]
  if NONE ~= err then
    table.insert(inj.errs, "$" .. ijname .. ": " .. err)
    return NONE
  end
  local srcpath = pack_args[2]
  local origchildspec = pack_args[3]

  -- Find key and target node.
  local tkey = getelem(path, -2)
  local pathsize = size(path)
  local target = getelem(nodes, pathsize - 2, function()
    return getelem(nodes, pathsize - 1)
  end)

  -- Source data
  local srcstore = getprop(store, inj.base, store)
  local src = getpath(srcstore, srcpath, inj)

  -- Prepare source as a list.
  if not islist(src) then
    if ismap(src) then
      local newsrc = {}
      setmetatable(newsrc, { __jsontype = "array" })
      for _, item in ipairs(items(src)) do
        setprop(item[2], S_BANNO, { KEY = item[1] })
        table.insert(newsrc, item[2])
      end
      src = newsrc
    else
      src = NONE
    end
  end

  if src == nil then
    return NONE
  end

  -- Get keypath.
  local keypath = getprop(origchildspec, S_BKEY)
  delprop(origchildspec, S_BKEY)

  local child = getprop(origchildspec, S_BVAL, origchildspec)

  -- Build parallel target object.
  local tval = {}

  for _, item in ipairs(items(src)) do
    local srckey = item[1]
    local srcnode = item[2]

    local kn = srckey
    if NONE ~= keypath then
      if type(keypath) == S_string and keypath:sub(1, 1) == S_BT then
        kn = inject(keypath, merge({ {}, store, { [S_DTOP] = srcnode } }, 1))
      else
        kn = getpath(srcnode, keypath, inj)
      end
    end

    local tchild = clone(child)
    setprop(tval, kn, tchild)

    local anno = getprop(srcnode, S_BANNO)
    if NONE == anno then
      delprop(tchild, S_BANNO)
    else
      setprop(tchild, S_BANNO, anno)
    end
  end

  local rval = {}

  if not isempty(tval) then
    -- Build parallel source object.
    local tsrc = {}
    for srcI, item in ipairs(items(src)) do
      local srcnode = item[2]
      local kn
      if keypath == nil then
        kn = srcI - 1 -- 0-based
      elseif type(keypath) == S_string and keypath:sub(1, 1) == S_BT then
        kn = inject(keypath, merge({ {}, store, { [S_DTOP] = srcnode } }, 1))
      else
        kn = getpath(srcnode, keypath, inj)
      end
      setprop(tsrc, kn, srcnode)
    end

    local tpath = slice(inj.path, -1)
    local ckey = getelem(inj.path, -2)

    local srcparts = {}
    if type(srcpath) == S_string then
      for p in srcpath:gmatch("([^%.]+)") do
        table.insert(srcparts, p)
      end
    end
    local dpath = flatten({ S_DTOP, srcparts, "$:" .. tostring(ckey) })

    local tcur = { [ckey] = tsrc }

    if 1 < size(tpath) then
      local pkey = getelem(inj.path, -3, S_DTOP)
      tcur = { [pkey] = tcur }
      table.insert(dpath, "$:" .. tostring(pkey))
    end

    local tinj = inj:child(0, { ckey })
    tinj.path = tpath
    tinj.nodes = slice(inj.nodes, -1)
    tinj.parent = getelem(tinj.nodes, -1)
    tinj.val = tval
    tinj.dpath = dpath
    tinj.dparent = tcur

    inject(tval, store, tinj)
    rval = tinj.val
  end

  setprop(target, tkey, rval)

  -- Drop transform key.
  return NONE
end

-- Placement labels for error messages.
local PLACEMENT = {
  [M_VAL] = "value",
  [M_KEYPRE] = S_key,
  [M_KEYPOST] = S_key,
}

-- Check that a transform is used in the correct mode and parent type.
checkPlacement = function(modes, ijname, parentTypes, inj)
  if 0 == (modes & inj.mode) then
    local expected = {}
    local allModes = { M_KEYPRE, M_KEYPOST, M_VAL }
    for _, m in ipairs(allModes) do
      if 0 ~= (modes & m) then
        table.insert(expected, PLACEMENT[m])
      end
    end
    table.insert(
      inj.errs,
      "$"
        .. ijname
        .. ": invalid placement as "
        .. PLACEMENT[inj.mode]
        .. ", expected: "
        .. table.concat(expected, ",")
        .. "."
    )
    return false
  end
  if not isempty(parentTypes) then
    local ptype = Injection.inmap(inj) and T_node | T_map or typify(inj.parent)
    if 0 == (parentTypes & ptype) then
      table.insert(
        inj.errs,
        "$"
          .. ijname
          .. ": invalid placement in parent "
          .. typename(ptype)
          .. ", expected: "
          .. typename(parentTypes)
          .. "."
      )
      return false
    end
  end
  return true
end

-- Validate and extract typed arguments from a list.
injectorArgs = function(argTypes, args)
  local numargs = size(argTypes)
  local found = {}
  found[1] = NONE -- err slot (1-based)
  for argI = 1, numargs do
    local arg = getprop(args, argI - 1) -- 0-based access
    local argType = typify(arg)
    if 0 == (argTypes[argI] & argType) then
      found[1] = "invalid argument: "
        .. stringify(arg, 22)
        .. " ("
        .. typename(argType)
        .. " at position "
        .. argI
        .. ") is not of type: "
        .. typename(argTypes[argI])
        .. "."
      break
    end
    found[1 + argI] = arg
  end
  return found
end

local function _includes(list, val)
  for _, item in ipairs(list) do
    if item == val then
      return true
    end
  end
  return false
end

-- Transform: resolve a reference to another part of the spec.
-- Format: ['`$REF`', 'ref-path']
local function transform_REF(inj, _val, _ref, store)
  if M_VAL ~= inj.mode then
    return NONE
  end

  -- ['`$REF`', 'ref-path']: a relative path starts where this slot is, so .x is a sibling.
  local refpath = getprop(inj.parent, 1)
  inj.keyI = size(inj.keys)

  -- Spec reference.
  local specfn = getprop(store, S_DSPEC)
  local spec = specfn()

  local dpath = slice(inj.path, 1, -2)
  local refinj = { dpath = dpath, dparent = getpath(spec, dpath) }
  local ref = getpath(spec, refpath, refinj)

  -- A chain of references that comes back to a path it has named names nothing.
  local seen = { refpath }
  local nextref = ref
  while islist(nextref) and "`$REF`" == getprop(nextref, 0) do
    local nextpath = getprop(nextref, 1)
    if _includes(seen, nextpath) then
      ref = NONE
      break
    end
    table.insert(seen, nextpath)
    nextref = getpath(spec, nextpath, refinj)
  end

  local hasSubRef = false
  if isnode(ref) then
    walk(ref, function(_k, v)
      if "`$REF`" == v then
        hasSubRef = true
      end
      return v
    end)
  end

  -- A recursive reference stops where the data does.
  local tval = getpath(store, slice(inj.path, -1))
  local rval = NONE
  if not hasSubRef or NONE ~= tval then
    rval = clone(ref)
  end

  -- The enclosing loop injects the referenced spec in this list's place, so
  -- neither this pass nor this element leaves a value for modify to check.
  local grandparent = inj:setval(rval, 2)

  local prior = inj.prior
  if prior then
    prior.modify = NONE
    if islist(grandparent) or NONE ~= rval then
      prior.keyI = prior.keyI - 1
    end
  end

  return SKIP
end

-- JavaScript's Number(v) for a scalar, or nil where it gives NaN. Text is read whole,
-- with no radix character, so "1,5" is NaN in every locale.
local function jsnumber(v)
  if S_number == type(v) then
    return v
  elseif S_boolean == type(v) then
    return v and 1 or 0
  elseif S_string ~= type(v) then
    return nil
  end
  local s = v:match("^[ \t\n\v\f\r]*(.-)[ \t\n\v\f\r]*$")
  if S_MT == s then
    return 0
  end
  local base, digits = s:match("^0([xXoObB])([0-9A-Fa-f]+)$")
  if nil ~= base then
    base = clocale.lower(base)
    if "o" == base and digits:find("[^0-7]") or "b" == base and digits:find("[^01]") then
      return nil
    elseif "o" == base then
      digits = digits:gsub("%d", function(c)
        local d = c:byte() - 48
        return (d >> 2) .. (d >> 1 & 1) .. (d & 1)
      end)
    end
    if "x" ~= base then
      digits = string.rep("0", -#digits % 4) .. digits
      digits = digits:gsub("....", function(q)
        return string.format("%x", tonumber(q, 2))
      end)
    end
    local n = tonumber("0x" .. digits .. "p0")
    return math.tointeger(n) or n
  end
  local sign, body = s:match("^([+-]?)(.*)$")
  if "Infinity" == body then
    return "-" == sign and -math.huge or math.huge
  end
  local int, dot, frac, rest = body:match("^(%d*)(%.?)(%d*)(.*)$")
  if S_MT == int .. frac then
    return nil
  end
  local exp = 0
  if S_MT ~= rest then
    local esign, edigits = rest:match("^[eE]([+-]?)(%d+)$")
    if nil == edigits then
      return nil
    end
    edigits = edigits:match("^0*(%d*)$")
    exp = 9 < #edigits and 999999999 or (tonumber(edigits) or 0)
    exp = "-" == esign and -exp or exp
  end
  local n = tonumber(sign .. int .. frac .. "e" .. (exp - #frac))
  return (S_MT == dot .. rest) and math.tointeger(n) or n
end

-- Named formatters for transform_FORMAT.
local FORMATTER = {
  identity = function(_k, v)
    return v
  end,
  upper = function(_k, v)
    return isnode(v) and v or clocale.upper(numstr(v))
  end,
  lower = function(_k, v)
    return isnode(v) and v or clocale.lower(numstr(v))
  end,
  string = function(_k, v)
    return isnode(v) and v or numstr(v)
  end,
  number = function(_k, v)
    if isnode(v) then
      return v
    end
    local n = jsnumber(v)
    return (n == nil or n ~= n) and 0 or n
  end,
  integer = function(_k, v)
    if isnode(v) then
      return v
    end
    local n = jsnumber(v)
    if n == nil or n ~= n or math.huge == n or -math.huge == n then
      return 0
    end
    return math.floor(n)
  end,
  concat = function(k, v)
    if k == nil and islist(v) then
      local parts = {}
      for _, item in ipairs(items(v)) do
        local val = item[2]
        table.insert(parts, isnode(val) and "" or numstr(val))
      end
      return table.concat(parts)
    end
    return v
  end,
}

-- Transform: format values using named formatters.
-- Format: ['`$FORMAT`', 'name', child]
local function transform_FORMAT(inj, _val, _ref, store)
  -- Remove remaining keys to avoid spurious processing.
  slice(inj.keys, 0, 1, true)

  if M_VAL ~= inj.mode then
    return NONE
  end

  -- Get arguments: ['`$FORMAT`', 'name', child].
  local name = getprop(inj.parent, 1)
  local child = getprop(inj.parent, 2)

  -- Source data.
  local tkey = getelem(inj.path, -2)
  local target = getelem(inj.nodes, -2, function()
    return getelem(inj.nodes, -1)
  end)

  local cinj = injectChild(child, store, inj)
  local resolved = cinj.val

  local formatter = (0 < (T_function & typify(name))) and name or getprop(FORMATTER, name)

  if NONE == formatter then
    table.insert(inj.errs, "$FORMAT: unknown format: " .. stringify(name) .. ".")
    return NONE
  end

  local out = walk(resolved, formatter)

  setprop(target, tkey, out)

  return out
end

-- Apply a function to a value.
-- Format: ['`$APPLY`', function, child]
local function transform_APPLY(inj, _val, _ref, store)
  local ijname = "APPLY"

  if not checkPlacement(M_VAL, ijname, T_list, inj) then
    return NONE
  end

  local found = injectorArgs({ T_function, T_any }, slice(inj.parent, 1))
  local err, apply, child = found[1], found[2], found[3]
  if NONE ~= err then
    table.insert(inj.errs, "$" .. ijname .. ": " .. err)
    return NONE
  end

  local tkey = getelem(inj.path, -2)
  local target = getelem(inj.nodes, -2, function()
    return getelem(inj.nodes, -1)
  end)

  local cinj = injectChild(child, store, inj)
  local resolved = cinj.val

  local out = apply(resolved, store, cinj)

  setprop(target, tkey, out)
  return out
end

-- merge reads NOVAL as nil and writes that back into extra, so a $TOP that
-- extra gives as NOVAL (canonical undefined, from a $NOF or $ALL trial) is
-- read before the merge and put back after it.
local function _keeptop(store, top)
  if NOVAL == top then
    store[S_DTOP] = NOVAL
  end
end

-- Transform data using spec.
-- @param data (any) Source data to transform
-- @param spec (any) Transform specification
-- @param injdef (table) Optional injection definition with modify, extra, errs
-- @return (any) The transformed data
local function transform(data, spec, injdef)
  local origspec = spec
  spec = clone(origspec)

  local extra = injdef and injdef.extra or NONE
  local collect = injdef ~= nil and injdef.errs ~= nil
  local errs = (injdef and injdef.errs) or {}

  local extraTransforms = {}
  local extraData = NONE

  if extra ~= nil then
    extraData = {}
    for _, item in ipairs(items(extra)) do
      local k, v = item[1], item[2]
      if type(k) == S_string and k:sub(1, 1) == S_DS then
        extraTransforms[k] = v
      else
        extraData[k] = v
      end
    end
  end

  local dataClone
  if isempty(extraData) then
    dataClone = clone(data)
  else
    dataClone = merge({ clone(extraData), clone(data) })
  end

  -- Define a top level store that provides transform operations.
  local top = getprop(extra, S_DTOP)
  local store = merge({
    {
      [S_DTOP] = dataClone,

      [S_DSPEC] = function()
        return origspec
      end,

      ["$BT"] = function()
        return S_BT
      end,
      ["$DS"] = function()
        return S_DS
      end,
      ["$WHEN"] = function()
        return os.date("!%Y-%m-%dT%H:%M:%S.000Z")
      end,

      ["$DELETE"] = transform_DELETE,
      ["$COPY"] = transform_COPY,
      ["$KEY"] = transform_KEY,
      ["$ANNO"] = transform_ANNO,
      ["$MERGE"] = transform_MERGE,
      ["$EACH"] = transform_EACH,
      ["$PACK"] = transform_PACK,
      ["$REF"] = transform_REF,
      ["$FORMAT"] = transform_FORMAT,
      ["$APPLY"] = transform_APPLY,
    },
    extraTransforms,
    { ["$ERRS"] = errs },
  }, 1)
  _keeptop(store, top)

  local out = inject(spec, store, injdef)

  local generr = 0 < size(errs) and not collect
  if generr then
    error(table.concat(errs, " | "))
  end

  return out
end

-- A required string value. NOTE: Rejects empty strings.
local function validate_STRING(inj)
  local out = getprop(inj.dparent, inj.key)

  local t = typify(out)
  if 0 == (T_string & t) then
    local msg = _invalidTypeMsg(inj.path, S_string, t, out, "V1010")
    table.insert(inj.errs, msg)
    return out
  end

  if S_MT == out then
    local msg = "Empty string at " .. pathify(inj.path, 1)
    table.insert(inj.errs, msg)
    return out
  end

  return out
end

-- A generic type validator. Ref is used to determine which type to check.
local function validate_TYPE(inj, _val, ref)
  local tname = clocale.lower(slice(ref, 1))

  -- Find type index in TYPENAME
  local typev = 0
  for i, tn in ipairs(TYPENAME) do
    if tn == tname then
      typev = 1 << (32 - i)
      break
    end
  end

  -- $NIL is absent or null.
  if tname == S_nil then
    typev = typev | T_null
  end

  local out = getprop(inj.dparent, inj.key)

  -- A Lua node holds no null, so a nil slot below the root is a missing value.
  local t = typify(nil == out and 1 < #inj.path and NOVAL or out)
  if 0 == (t & typev) then
    table.insert(inj.errs, _invalidTypeMsg(inj.path, tname, t, out, "V1001"))
    return out
  end

  return out
end

-- Allow any value.
local function validate_ANY(inj)
  local out = getprop(inj.dparent, inj.key)
  return out
end

-- Specify child values for map or list.
-- Map syntax: {'`$CHILD`': child-template }
-- List syntax: ['`$CHILD`', child-template ]
local function validate_CHILD(inj)
  local mode, key, parent, keys, path = inj.mode, inj.key, inj.parent, inj.keys, inj.path

  -- Map syntax.
  if M_KEYPRE == mode then
    local childtm = getprop(parent, key)

    -- Get corresponding current object.
    local pkey = getelem(path, -2)
    local tval = denoval(getprop(inj.dparent, pkey))

    if NONE == tval then
      tval = {}
    elseif not ismap(tval) then
      -- _validation reports the mismatch, once.
      return NONE
    end

    local ckeys = _ownkeys(inj, tval)
    for _, ckey in ipairs(ckeys) do
      setprop(parent, ckey, clone(childtm), inj:inmap())

      -- NOTE: modifying inj! This extends the child value loop in inject.
      table.insert(keys, ckey)
    end

    -- Remove $CHILD to cleanup output.
    inj:setval(NONE)
    return NONE
  end

  -- List syntax.
  if M_VAL == mode then
    if not islist(parent) then
      -- $CHILD was not inside a list.
      table.insert(inj.errs, "Invalid $CHILD as value")
      return NONE
    end

    local childtm = getprop(parent, 1)

    if NONE == inj.dparent then
      -- Empty list as default.
      slice(parent, 0, 0, true)
      return NONE
    end

    if not islist(inj.dparent) then
      inj.keyI = size(parent)
      return inj.dparent
    end

    -- Clone children and reset inj key index.
    -- The inject child loop will now iterate over the cloned children,
    -- validating them against the current list values.
    for i = 1, #inj.dparent do
      parent[i] = clone(childtm)
    end
    slice(parent, 0, #inj.dparent, true)

    -- NOTE: modifying inj! This extends the child value loop in inject
    -- to cover every cloned child.
    for ckeyI = size(keys), size(parent) - 1 do
      table.insert(keys, ckeyI)
    end

    -- Restart the child value loop at the first element (the loop
    -- increments keyI on resume) so that the first element is also
    -- validated against the child template.
    inj.keyI = -1

    -- SKIP leaves the cloned child template in place at the first
    -- element so the resumed loop can validate it.
    return SKIP
  end

  return NONE
end

local function _restmsg(path, problem)
  return "The $REST validator at field " .. pathify(path) .. problem
end

-- The members a spec does not name: the map form is a key, the list form a
-- tuple's last item. Each places clones of its spec for the loop to check.
local function validate_REST(inj)
  local mode, key, parent, keys, path = inj.mode, inj.key, inj.parent, inj.keys, inj.path

  if M_KEYPRE == mode then
    local resttm = getprop(parent, key)
    local tval = denoval(getprop(inj.dparent, getelem(path, -2)))

    if ismap(tval) then
      for _, ckey in ipairs(_ownkeys(inj, tval)) do
        if not _includes(keys, ckey) then
          setprop(parent, ckey, clone(resttm), inj:inmap())
          table.insert(keys, ckey)
        end
      end
    end

    inj:setval(NONE)
    return NONE
  end

  local prior = inj.prior
  if M_VAL ~= mode or NONE == prior or not islist(prior.parent) or 0 ~= inj.keyI then
    table.insert(inj.errs, _restmsg(slice(path, 1), " must be the last element of an array."))
    return NONE
  end

  inj.keyI = size(keys)
  prior.modify = NONE

  local tuple = prior.parent
  local slot = listkey(prior.key)
  local dlist = prior.dparent
  local numitems = islist(dlist) and size(dlist) or 0

  if numitems <= slot then
    inj:setval(NONE, 2)
    return SKIP
  end

  local resttm = getprop(parent, 1)
  for i = slot, numitems - 1 do
    setprop(tuple, i, clone(resttm))
  end
  for i = size(prior.keys), numitems - 1 do
    table.insert(prior.keys, i)
  end

  prior.keyI = prior.keyI - 1
  return SKIP
end

----------------------------------------------------------
-- Forward declaration for validate to resolve lack of function hoisting
----------------------------------------------------------
local validate

-- Join the alternatives, lowering every `$NAME` marker, nested ones included.
local function describeAlternatives(tvals)
  local valdesc = {}
  for _, v in ipairs(tvals) do
    table.insert(valdesc, stringify(v))
  end
  local out = table.concat(valdesc, ", "):gsub("`%$([A-Z]+)`", clocale.lower)
  return out
end

-- Match exactly one of the specified values.
-- Syntax: ['`$EXACT`', val1, val2, ...]
local function validate_EXACT(inj)
  local mode, parent, key, keyI = inj.mode, inj.parent, inj.key, inj.keyI

  -- Only operate in val mode, since parent is a list.
  if M_VAL == mode then
    if not islist(parent) or 0 ~= keyI then
      table.insert(
        inj.errs,
        "The $EXACT validator at field "
          .. pathify(inj.path, 1, 1)
          .. " must be the first element of an array."
      )
      return
    end

    local cval = _slotval(inj)

    inj.keyI = size(inj.keys)

    -- Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
    inj:setval(cval, 2)

    inj.path = slice(inj.path, 0, -1)

    local tvals = slice(parent, 1)
    if 0 == size(tvals) then
      table.insert(
        inj.errs,
        "The $EXACT validator at field "
          .. pathify(inj.path, 1, 1)
          .. " must have at least one argument."
      )
      return SKIP
    end

    for _, tval in ipairs(tvals) do
      if _deepequal(tval, cval) then
        return SKIP
      end
    end

    local valdesc_str = describeAlternatives(tvals)

    table.insert(
      inj.errs,
      _invalidTypeMsg(
        inj.path,
        (1 < size(inj.path) and "" or "value ")
          .. "exactly equal to "
          .. (1 == size(tvals) and "" or "one of ")
          .. valdesc_str,
        typify(cval),
        cval,
        "V0110"
      )
    )

    return SKIP
  else
    delprop(parent, key)
  end
end

-- The counting list directives. Without a count, every spec has to admit.
local function _validatecount(inj, store, name, counted)
  local mode, parent, keyI = inj.mode, inj.parent, inj.keyI

  if M_VAL ~= mode then
    return NONE
  end

  if not islist(parent) or 0 ~= keyI then
    table.insert(
      inj.errs,
      "The "
        .. name
        .. " validator at field "
        .. pathify(inj.path, 1, 1)
        .. " must be the first element of an array."
    )
    return NONE
  end

  local cval = _slotval(inj)

  inj.keyI = size(inj.keys)

  -- Replace the directive's list with the data value. Each return is SKIP, so
  -- that inject leaves the detached list alone and validates nothing in it.
  inj:setval(cval, 2)

  inj.path = slice(inj.path, -1)

  local count = NONE
  if counted then
    count = getprop(parent, 1)
  end
  local tvals = slice(parent, counted and 2 or 1)
  local numtvals = size(tvals)
  local field = "The " .. name .. " validator at field " .. pathify(inj.path, 1)

  if 0 == numtvals then
    table.insert(
      inj.errs,
      field .. (counted and " must have a count and" or " must have") .. " at least one argument."
    )
    return SKIP
  end

  local lo, hi, countdesc = numtvals, numtvals, "all"
  if counted then
    lo, hi, countdesc = _nofcount(count, numtvals)
  end

  if NONE == countdesc then
    table.insert(inj.errs, field .. " has an invalid count: " .. stringify(count) .. ".")
    return SKIP
  end

  local admitted = 0
  for tI = 0, numtvals - 1 do
    local left = numtvals - tI

    -- Stop once the specs left cannot change the verdict.
    if hi < admitted or admitted + left < lo or (lo <= admitted and admitted + left <= hi) then
      break
    end

    if _admits(cval, tvals[tI + 1], inj, store) then
      admitted = admitted + 1
    end
  end

  if admitted < lo or hi < admitted then
    table.insert(
      inj.errs,
      _invalidTypeMsg(
        inj.path,
        countdesc .. " of " .. describeAlternatives(tvals),
        typify(cval),
        cval,
        "V0310"
      )
    )
  end

  return SKIP
end

-- Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
-- count is an integer, or a map holding min, max or both.
local function validate_NOF(inj, _val, _ref, store)
  return _validatecount(inj, store, "$NOF", true)
end

-- Every spec admits the value: ['`$ALL`', spec, ...].
local function validate_ALL(inj, _val, _ref, store)
  return _validatecount(inj, store, "$ALL", false)
end

-- The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
-- which are absent when the bound is invalid.
local function _lenbound(bound)
  local lo, hi, countdesc = _nofcount(bound, -1)

  if NONE == countdesc then
    return 0, 0, NONE
  end

  local desc
  if lo == hi then
    desc = stringify(lo)
  elseif -1 == hi then
    desc = "at least " .. stringify(lo)
  elseif 0 == lo then
    desc = "at most " .. stringify(hi)
  else
    desc = stringify(lo) .. " to " .. stringify(hi)
  end

  return lo, hi, "of length " .. desc
end

-- The words for a $RANGE bound, which are absent when the bound is invalid.
local function _rangedesc(bound)
  if not ismap(bound) then
    return NONE
  end

  local min = getprop(bound, "min")
  local max = getprop(bound, "max")
  local gt = getprop(bound, "gt")
  local lt = getprop(bound, "lt")

  local lower, upper = min, max
  if NONE == lower then
    lower = gt
  end
  if NONE == upper then
    upper = lt
  end

  local function isnum(n)
    return NONE == n or 0 < (T_number & typify(n))
  end

  local numkeys = 0
  for _, key in ipairs({ "min", "max", "gt", "lt" }) do
    if NONE ~= getprop(bound, key) then
      numkeys = numkeys + 1
    end
  end

  local valid = 0 < size(bound)
    and size(bound) == numkeys
    and (NONE == min or NONE == gt)
    and (NONE == max or NONE == lt)
    and isnum(min)
    and isnum(max)
    and isnum(gt)
    and isnum(lt)
    and (NONE == lower or NONE == upper or lower <= upper)

  if not valid then
    return NONE
  end

  local parts = {}
  if NONE ~= min then
    table.insert(parts, "at least " .. stringify(min))
  elseif NONE ~= gt then
    table.insert(parts, "greater than " .. stringify(gt))
  end
  if NONE ~= max then
    table.insert(parts, "at most " .. stringify(max))
  elseif NONE ~= lt then
    table.insert(parts, "less than " .. stringify(lt))
  end

  return table.concat(parts, " and ")
end

-- A number within a valid $RANGE bound.
local function _inrange(bound, val)
  local min = getprop(bound, "min")
  local max = getprop(bound, "max")
  local gt = getprop(bound, "gt")
  local lt = getprop(bound, "lt")

  return (NONE == min or min <= val)
    and (NONE == max or val <= max)
    and (NONE == gt or gt < val)
    and (NONE == lt or val < lt)
end

-- A $LIKE pattern compiled by the in-tree engine in src/regex.lua, which raises
-- on a bad pattern; absent unless it compiles.
local function _likere(pattern)
  if S_string ~= type(pattern) then
    return NONE
  end
  local ok, re = pcall(re_compile, pattern)
  return ok and re or NONE
end

-- The bounding list directives: a bound or pattern, then at most one spec that also admits.
local function _validatebound(inj, store, name)
  local mode, parent, keyI = inj.mode, inj.parent, inj.keyI

  if M_VAL ~= mode then
    return NONE
  end

  if not islist(parent) or 0 ~= keyI then
    table.insert(
      inj.errs,
      "The "
        .. name
        .. " validator at field "
        .. pathify(inj.path, 1, 1)
        .. " must be the first element of an array."
    )
    return NONE
  end

  local cval = _slotval(inj)

  inj.keyI = size(inj.keys)

  -- As for the counting directives: SKIP keeps inject off the detached list.
  inj:setval(cval, 2)

  inj.path = slice(inj.path, -1)

  local field = "The " .. name .. " validator at field " .. pathify(inj.path, 1)
  local nargs = size(parent) - 1
  local islen = "$LEN" == name
  local islike = "$LIKE" == name
  local argname = islike and "pattern" or "bound"

  if nargs < 1 or 2 < nargs then
    table.insert(inj.errs, field .. " must have a " .. argname .. " and at most one spec.")
    return SKIP
  end

  local bound = getprop(parent, 1)
  local like = islike and _likere(bound) or NONE
  local lo, hi, desc = 0, 0, NONE
  if islen then
    lo, hi, desc = _lenbound(bound)
  elseif islike then
    if NONE ~= like then
      desc = "like /" .. bound .. "/"
    end
  else
    desc = _rangedesc(bound)
  end

  if NONE == desc then
    table.insert(
      inj.errs,
      field .. " has an invalid " .. argname .. ": " .. stringify(bound) .. "."
    )
    return SKIP
  end

  local ctype = typify(cval)

  if 2 == nargs and not _admits(cval, getprop(parent, 2), inj, store) then
    local specdesc = stringify(getprop(parent, 2)):gsub("`%$([A-Z]+)`", clocale.lower)
    table.insert(inj.errs, _invalidTypeMsg(inj.path, specdesc, ctype, cval, "V0410"))
    return SKIP
  end

  if 0 == ((islen and (T_string | T_list | T_map) or islike and T_string or T_number) & ctype) then
    local needtype = islen and "string, list or map" or islike and S_string or S_number
    table.insert(inj.errs, _invalidTypeMsg(inj.path, needtype, ctype, cval, "V0420"))
    return SKIP
  end

  local inbound
  if islen then
    -- utf8.len fails on invalid UTF-8, which then counts its bytes.
    local len = S_string == type(cval) and utf8.len(cval)
      or size(ismap(cval) and _ownkeys(inj, cval) or cval)
    inbound = lo <= len and (-1 == hi or len <= hi)
  elseif islike then
    inbound = re_test(like, cval)
  else
    inbound = _inrange(bound, cval)
  end

  if not inbound then
    local needtype = (1 < size(inj.path) and "" or "value ") .. desc
    table.insert(inj.errs, _invalidTypeMsg(inj.path, needtype, ctype, cval, "V0430"))
  end

  return SKIP
end

-- The value's length is within a bound: ['`$LEN`', bound, spec?], where the
-- bound is as for a $NOF count. A string's length is in code points.
local function validate_LEN(inj, _val, _ref, store)
  return _validatebound(inj, store, "$LEN")
end

-- The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
-- bound holds min or gt, max or lt, or one of each.
local function validate_RANGE(inj, _val, _ref, store)
  return _validatebound(inj, store, "$RANGE")
end

local function validate_LIKE(inj, _val, _ref, store)
  return _validatebound(inj, store, "$LIKE")
end

-- This is the "modify" argument to inject. Use this to perform
-- generic validation. Runs *after* any special commands.
_validation = function(pval, key, parent, inj)
  if NONE == inj then
    return
  end

  if SKIP == pval then
    return
  end

  -- select needs exact matches
  local exact = getprop(inj.meta, S_BEXACT, false)

  -- Current val to verify.
  pval = denoval(pval)
  local cval = denoval(getprop(inj.dparent, key))

  if NONE == inj or (not exact and NONE == cval) then
    return
  end

  local ptype = typify(pval)

  -- Skip only a whole command: any other text that holds a $ is compared.
  if 0 < (T_string & ptype) and string.find(pval, "^`%$[A-Z]+[0-9]*`$") then
    return
  end

  local ctype = typify(cval)

  -- Type mismatch.
  if ptype ~= ctype and NONE ~= pval then
    table.insert(inj.errs, _invalidTypeMsg(inj.path, typename(ptype), ctype, cval, "V0010"))
    return
  end

  if ismap(cval) then
    if not ismap(pval) then
      table.insert(inj.errs, _invalidTypeMsg(inj.path, typename(ptype), ctype, cval, "V0020"))
      return
    end

    local ckeys = _ownkeys(inj, cval)
    local pkeys = keysof(pval)

    -- Only a spec written as {} is open, even if named keys resolved away.
    if (0 < size(pkeys) or inj.named) and true ~= getprop(pval, "`$OPEN`") then
      local badkeys = {}

      for _, ckey in ipairs(ckeys) do
        if not haskey(pval, ckey) then
          table.insert(badkeys, ckey)
        end
      end

      -- Closed object, so reject extra keys not in shape.
      if 0 < size(badkeys) then
        local msg = "Unexpected keys at field "
          .. pathify(inj.path, 1)
          .. S_VIZ
          .. table.concat(badkeys, ", ")
        table.insert(inj.errs, msg)
      end
    else
      -- Object is open, so merge in extra keys.
      merge({ pval, cval })
      if isnode(pval) then
        delprop(pval, "`$OPEN`")
      end
    end
  elseif islist(cval) then
    if not islist(pval) then
      table.insert(inj.errs, _invalidTypeMsg(inj.path, typename(ptype), ctype, cval, "V0030"))
    elseif 0 < size(pval) then
      -- Closed list, so reject items past the end of the shape.
      local badkeys = {}
      for i = size(pval), size(cval) - 1 do
        table.insert(badkeys, strkey(i))
      end
      if 0 < size(badkeys) then
        local msg = "Unexpected keys at field "
          .. pathify(inj.path, 1)
          .. S_VIZ
          .. table.concat(badkeys, ", ")
        table.insert(inj.errs, msg)
      end
    else
      -- Empty spec list [] means list can be open (any items).
      merge({ pval, cval })
    end
  elseif exact then
    if cval ~= pval then
      local pathmsg = 1 < size(inj.path) and ("at field " .. pathify(inj.path, 1) .. S_VIZ) or S_MT
      table.insert(
        inj.errs,
        "Value " .. pathmsg .. numstr(cval) .. " should equal " .. numstr(pval) .. "."
      )
    end
  else
    -- Spec value was a default, copy over data
    setprop(parent, key, cval, inj:inmap())
  end
end

-- A block, so that its locals stay within the main chunk's limit of 200.
do
  -- A condition admits a value as a select query would: its maps are open and
  -- its literals are what the value has to equal.
  local function _admitsquery(val, cond, inj, store)
    local query = clone(cond)
    _openquery(query)

    local meta = merge({ {}, inj.meta }, 1)
    setprop(meta, S_BEXACT, true)

    return _admits(val, query, inj, store, meta)
  end

  local function _keyonlymsg(name, path)
    return "The "
      .. name
      .. " validator at field "
      .. pathify(path, 1)
      .. " must be a key of a map."
  end

  -- A spec as an error message shows it.
  local function _specdesc(spec)
    return (stringify(spec):gsub("`%$([A-Z]+)`", clocale.lower))
  end

  -- Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
  local function validate_KEYS(inj, _val, _ref, store)
    local mode, key, parent, path = inj.mode, inj.key, inj.parent, inj.path

    if M_KEYPRE ~= mode then
      table.insert(inj.errs, _keyonlymsg("$KEYS", path))
      return NONE
    end

    local keyspec = getprop(parent, key)
    local tval = denoval(getprop(inj.dparent, getelem(path, -2)))

    if ismap(tval) then
      for _, ckey in ipairs(_ownkeys(inj, tval)) do
        if not _admits(ckey, keyspec, inj, store) then
          table.insert(
            inj.errs,
            "Expected key "
              .. ckey
              .. " at field "
              .. pathify(path, 1, 1)
              .. " to match "
              .. _specdesc(keyspec)
              .. "."
          )
        end
      end
    end

    inj:setval(NONE)
    return NONE
  end

  -- The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
  -- Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
  local function validate_MATCH(inj)
    local mode, key, parent, keys, path = inj.mode, inj.key, inj.parent, inj.keys, inj.path

    if M_KEYPRE ~= mode then
      table.insert(inj.errs, _keyonlymsg("$MATCH", path))
      return NONE
    end

    local matchtm = getprop(parent, key)
    local tval = denoval(getprop(inj.dparent, getelem(path, -2)))
    local field = "The $MATCH validator at field " .. pathify(path, 1, 1)

    inj:setval(NONE)

    -- Patterns name keys, so the map is closed even when they find none.
    inj.prior.named = true

    if not ismap(matchtm) then
      table.insert(inj.errs, field .. " must be a map of patterns.")
      return NONE
    end

    local pats = keysof(matchtm)
    local likes = {}
    for _, pat in ipairs(pats) do
      local like = _likere(pat)
      if NONE == like then
        table.insert(inj.errs, field .. " has an invalid pattern: " .. pat .. ".")
        return NONE
      end
      table.insert(likes, like)
    end

    if ismap(tval) then
      for _, ckey in ipairs(_ownkeys(inj, tval)) do
        if not _includes(keys, ckey) then
          local found = setmetatable({}, { __jsontype = "array" })
          for pI = 1, size(pats) do
            if re_test(likes[pI], ckey) then
              table.insert(found, clone(getprop(matchtm, pats[pI])))
            end
          end

          if 0 < size(found) then
            local tm = 1 == size(found) and found[1] or flatten({ { "`$ALL`" }, found })
            setprop(parent, ckey, tm, inj:inmap())
            table.insert(keys, ckey)
          end
        end
      end
    end

    return NONE
  end

  -- Definitions a $REF can name, which the data is never matched against:
  -- { '`$DEFS`': { name: spec, ... } }.
  local function validate_DEFS(inj)
    if M_KEYPRE ~= inj.mode then
      table.insert(inj.errs, _keyonlymsg("$DEFS", inj.path))
      return NONE
    end

    inj:setval(NONE)
    return NONE
  end

  -- The list directives that read a list's items.
  local function _validateitems(inj, store, name)
    local mode, parent, keyI = inj.mode, inj.parent, inj.keyI

    if M_VAL ~= mode then
      return NONE
    end

    if not islist(parent) or 0 ~= keyI then
      table.insert(
        inj.errs,
        "The "
          .. name
          .. " validator at field "
          .. pathify(inj.path, 1, 1)
          .. " must be the first element of an array."
      )
      return NONE
    end

    local cval = _slotval(inj)

    inj.keyI = size(inj.keys)

    -- As for the counting directives: SKIP keeps inject off the detached list.
    inj:setval(cval, 2)

    inj.path = slice(inj.path, -1)

    local field = "The " .. name .. " validator at field " .. pathify(inj.path, 1)
    local nargs = size(parent) - 1
    local contains = "$CONTAINS" == name

    if (contains and 2 ~= nargs) or (not contains and 1 < nargs) then
      table.insert(
        inj.errs,
        field .. (contains and " must have a count and one spec." or " must have at most one key.")
      )
      return SKIP
    end

    local arg = getprop(parent, 1)
    local numitems = islist(cval) and size(cval) or 0
    local lo, hi, countdesc = 0, 0, S_MT
    if contains then
      lo, hi, countdesc = _nofcount(arg, numitems)
    end
    local validarg
    if contains then
      validarg = NONE ~= countdesc
    else
      validarg = 0 == nargs or (S_string == type(arg) and S_MT ~= arg)
    end

    if not validarg then
      table.insert(
        inj.errs,
        field
          .. " has an invalid "
          .. (contains and "count" or "key")
          .. ": "
          .. stringify(arg)
          .. "."
      )
      return SKIP
    end

    if not islist(cval) then
      table.insert(inj.errs, _invalidTypeMsg(inj.path, S_list, typify(cval), cval, "V0510"))
      return SKIP
    end

    if contains then
      local tval = getprop(parent, 2)

      local admitted = 0
      for iI = 0, numitems - 1 do
        local left = numitems - iI

        -- Stop once the items left cannot change the verdict.
        if hi < admitted or admitted + left < lo or (lo <= admitted and admitted + left <= hi) then
          break
        end

        if _admits(cval[iI + 1], tval, inj, store) then
          admitted = admitted + 1
        end
      end

      if admitted < lo or hi < admitted then
        local needtype = "a list containing " .. countdesc .. " of " .. _specdesc(tval)
        table.insert(inj.errs, _invalidTypeMsg(inj.path, needtype, typify(cval), cval, "V0520"))
      end

      return SKIP
    end

    -- The values to compare, and the item each came from. With a key, an item
    -- that lacks it is not compared.
    local ukey = 0 == nargs and NONE or arg
    local uvals = {}
    local uitems = {}
    for iI = 0, numitems - 1 do
      local item = cval[iI + 1]
      if NONE == ukey then
        table.insert(uvals, item)
        table.insert(uitems, iI)
      elseif not ismap(item) then
        local ipath = flatten({ inj.path, strkey(iI) })
        table.insert(inj.errs, _invalidTypeMsg(ipath, S_map, typify(item), item, "V0610"))
      elseif NONE ~= getprop(item, ukey) then
        table.insert(uvals, getprop(item, ukey))
        table.insert(uitems, iI)
      end
    end

    for bI = 2, #uvals do
      for aI = 1, bI - 1 do
        if _deepequal(uvals[aI], uvals[bI]) then
          table.insert(
            inj.errs,
            "Expected unique "
              .. (NONE == ukey and "items" or ukey)
              .. " at field "
              .. pathify(inj.path, 1)
              .. ", but "
              .. uitems[aI]
              .. " and "
              .. uitems[bI]
              .. " are both: "
              .. stringify(uvals[bI])
              .. "."
          )
          return SKIP
        end
      end
    end

    return SKIP
  end

  -- The number of a list's items that a spec admits is within a count:
  -- ['`$CONTAINS`', count, spec], where the count is as for $NOF.
  local function validate_CONTAINS(inj, _val, _ref, store)
    return _validateitems(inj, store, "$CONTAINS")
  end

  -- No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
  -- its map items hold equal values there: ['`$UNIQUE`', key].
  local function validate_UNIQUE(inj, _val, _ref, store)
    return _validateitems(inj, store, "$UNIQUE")
  end

  -- The spec a condition picks: ['`$IF`', cond, then, else?], then when the
  -- condition admits the value. The condition is read as a select query is.
  local function validate_IF(inj, _val, _ref, store)
    local mode, parent, keyI = inj.mode, inj.parent, inj.keyI

    if M_VAL ~= mode then
      return NONE
    end

    if not islist(parent) or 0 ~= keyI then
      table.insert(
        inj.errs,
        "The $IF validator at field "
          .. pathify(inj.path, 1, 1)
          .. " must be the first element of an array."
      )
      return NONE
    end

    local cval = _slotval(inj)
    local prior = inj.prior
    local nargs = size(parent) - 1

    inj.keyI = size(inj.keys)

    if nargs < 2 or 3 < nargs then
      inj:setval(cval, 2)
      table.insert(
        inj.errs,
        "The $IF validator at field "
          .. pathify(inj.path, 1, 1)
          .. " must have a condition, a spec, and at most one other spec."
      )
      return SKIP
    end

    local admitted = _admitsquery(cval, getprop(parent, 1), inj, store)

    -- Without an else, a value the condition refuses stands as it is.
    if not admitted and 2 == nargs then
      inj:setval(cval, 2)
      return SKIP
    end

    local branch = clone(getprop(parent, admitted and 2 or 3))

    -- The branch takes this list's place and is validated there. Neither this
    -- pass nor this element leaves a value for modify to check.
    prior.modify = NONE

    if NONE == prior.prior then
      -- A root has no enclosing loop to inject the branch, so validate it here.
      local vstore = merge({ {}, store }, 1)
      vstore["$TOP"] = cval
      local out = validate(cval, branch, { extra = vstore, errs = inj.errs, meta = inj.meta })
      inj:setval(out, 2)
    else
      inj:setval(branch, 2)
      prior.keyI = prior.keyI - 1
    end

    return SKIP
  end

  -- Validate a data structure against a shape specification.  The shape
  -- specification follows the "by example" principle.  Plain data in
  -- the shape is treated as default values that also specify the
  -- required type.  Thus shape {a=1} validates {a=2}, since the types
  -- (number) match, but not {a='A'}.  Shape {a=1} against data {}
  -- returns {a=1} as a=1 is the default value of the a key.  Special
  -- validation commands (in the same syntax as transform) are also
  -- provided to specify required values.  Thus shape {a='`$STRING`'}
  -- validates {a='A'} but not {a=1}. Empty map or list means the node
  -- is open, and if missing an empty default is inserted.
  -- @param data (any) Source data to validate
  -- @param spec (any) Validation specification
  -- @param extra (any) Additional custom checks
  -- @param collecterrs (table) Optional array to collect error messages
  -- @return (any) The validated data
  validate = function(data, spec, injdef)
    local extra = injdef and injdef.extra or nil

    local collect = injdef ~= nil and injdef.errs ~= nil
    local errs = (injdef and injdef.errs) or {}
    setmetatable(errs, { __jsontype = "array" })

    local top = getprop(extra, S_DTOP)
    local store = merge({
      {
        -- Remove the transform commands.
        ["$DELETE"] = false,
        ["$COPY"] = false,
        ["$KEY"] = false,
        ["$META"] = false,
        ["$MERGE"] = false,
        ["$EACH"] = false,
        ["$PACK"] = false,

        -- Validation functions
        ["$STRING"] = validate_STRING,
        ["$NUMBER"] = validate_TYPE,
        ["$INTEGER"] = validate_TYPE,
        ["$DECIMAL"] = validate_TYPE,
        ["$BOOLEAN"] = validate_TYPE,
        ["$NULL"] = validate_TYPE,
        ["$NIL"] = validate_TYPE,
        ["$MAP"] = validate_TYPE,
        ["$LIST"] = validate_TYPE,
        ["$FUNCTION"] = validate_TYPE,
        ["$INSTANCE"] = validate_TYPE,
        ["$ANY"] = validate_ANY,
        ["$CHILD"] = validate_CHILD,
        ["$EXACT"] = validate_EXACT,
        ["$NOF"] = validate_NOF,
        ["$ALL"] = validate_ALL,
        ["$LEN"] = validate_LEN,
        ["$RANGE"] = validate_RANGE,
        ["$LIKE"] = validate_LIKE,
        ["$REST"] = validate_REST,
        ["$KEYS"] = validate_KEYS,
        ["$MATCH"] = validate_MATCH,
        ["$CONTAINS"] = validate_CONTAINS,
        ["$UNIQUE"] = validate_UNIQUE,
        ["$IF"] = validate_IF,
        ["$DEFS"] = validate_DEFS,
      },

      getdef(extra, {}),

      -- A special top level value to collect errors.
      {
        ["$ERRS"] = errs,
      },
    }, 1)
    _keeptop(store, top)

    local meta = (injdef and injdef.meta) or {}
    setprop(meta, S_BEXACT, getprop(meta, S_BEXACT, false))

    -- A spec that names an unknown checker validates nothing.
    local numerrs = size(errs)
    _checknames(spec, store, setmetatable({}, { __jsontype = "array" }), errs)

    local out
    if numerrs < size(errs) then
      out = clone(data)
    else
      out = transform(data, spec, {
        meta = meta,
        extra = store,
        modify = _validation,
        handler = _validatehandler,
        errs = errs,
      })
    end

    local generr = (0 < size(errs) and not collect)

    if generr then
      error(table.concat(errs, " | "))
    end

    return out
  end
end

-- Select query operators
-- ======================

local function select_AND(inj, _val, _ref, store)
  if M_KEYPRE == inj.mode then
    local terms = getprop(inj.parent, inj.key)

    local ppath = slice(inj.path, 0, -1)
    local point = getpath(store, ppath)

    local vstore = merge({ {}, store }, 1)
    vstore["$TOP"] = point

    for _, term in ipairs(terms) do
      local terrs = {}

      validate(point, term, {
        extra = vstore,
        errs = terrs,
        meta = inj.meta,
      })

      if 0 ~= size(terrs) then
        table.insert(
          inj.errs,
          "AND:" .. pathify(ppath) .. S_VIZ .. stringify(point) .. " fail:" .. stringify(terms)
        )
      end
    end

    local gkey = getelem(inj.path, -2)
    local gp = getelem(inj.nodes, -2)
    setprop(gp, gkey, point)
  end
end

local function select_OR(inj, _val, _ref, store)
  if M_KEYPRE == inj.mode then
    local terms = getprop(inj.parent, inj.key)

    local ppath = slice(inj.path, 0, -1)
    local point = getpath(store, ppath)

    local vstore = merge({ {}, store }, 1)
    vstore["$TOP"] = point

    for _, term in ipairs(terms) do
      local terrs = {}

      validate(point, term, {
        extra = vstore,
        errs = terrs,
        meta = inj.meta,
      })

      if 0 == size(terrs) then
        local gkey = getelem(inj.path, -2)
        local gp = getelem(inj.nodes, -2)
        setprop(gp, gkey, point)

        return
      end
    end

    table.insert(
      inj.errs,
      "OR:" .. pathify(ppath) .. S_VIZ .. stringify(point) .. " fail:" .. stringify(terms)
    )
  end
end

local function select_NOT(inj, _val, _ref, store)
  if M_KEYPRE == inj.mode then
    local term = getprop(inj.parent, inj.key)

    local ppath = slice(inj.path, 0, -1)
    local point = getpath(store, ppath)

    local vstore = merge({ {}, store }, 1)
    vstore["$TOP"] = point

    local terrs = {}

    validate(point, term, {
      extra = vstore,
      errs = terrs,
      meta = inj.meta,
    })

    if 0 == size(terrs) then
      table.insert(
        inj.errs,
        "NOT:" .. pathify(ppath) .. S_VIZ .. stringify(point) .. " fail:" .. stringify(term)
      )
    end

    local gkey = getelem(inj.path, -2)
    local gp = getelem(inj.nodes, -2)
    setprop(gp, gkey, point)
  end
end

local function select_CMP(inj, val, ref, store)
  -- The list form of $LIKE is validate's checker; the key form is this operator.
  if M_VAL == inj.mode and "$LIKE" == ref then
    return validate_LIKE(inj, val, ref, store)
  end

  if M_KEYPRE == inj.mode then
    local term = getprop(inj.parent, inj.key)
    local gkey = getelem(inj.path, -2)

    local ppath = slice(inj.path, 0, -1)
    local point = getpath(store, ppath)

    -- Text beside text compares as text, anything else as numbers.
    local left, right
    if S_string == type(point) and S_string == type(term) then
      left, right = clocale.jscompare(point, term), 0
    else
      left, right = jsnumber(point) or 0 / 0, jsnumber(term) or 0 / 0
    end

    local pass = false

    if "$GT" == ref and left > right then
      pass = true
    elseif "$LT" == ref and left < right then
      pass = true
    elseif "$GTE" == ref and left >= right then
      pass = true
    elseif "$LTE" == ref and left <= right then
      pass = true
    elseif "$LIKE" == ref then
      if re_test then
        if re_test(numstr(term), stringify(point)) then pass = true end
      else
        if stringify(point):match(term) then pass = true end
      end
    end

    if pass then
      local gp = getelem(inj.nodes, -2)
      setprop(gp, gkey, point)
    else
      table.insert(
        inj.errs,
        "CMP: "
          .. pathify(ppath)
          .. S_VIZ
          .. stringify(point)
          .. " fail:"
          .. ref
          .. " "
          .. stringify(term)
      )
    end
  end

  return NONE
end

-- Select children matching a query.
local function select_fn(children, query)
  if not isnode(children) then
    return setmetatable({}, { __jsontype = "array" })
  end

  if ismap(children) then
    local child_list = {}
    for _, entry in ipairs(items(children)) do
      setprop(entry[2], S_DKEY, entry[1])
      table.insert(child_list, entry[2])
    end
    children = child_list
  else
    for i, n in ipairs(children) do
      setprop(n, S_DKEY, i - 1)
    end
  end

  local results = setmetatable({}, { __jsontype = "array" })
  local meta = { [S_BEXACT] = true }
  local injdef = {
    errs = {},
    meta = meta,
    extra = {
      ["$AND"] = select_AND,
      ["$OR"] = select_OR,
      ["$NOT"] = select_NOT,
      ["$GT"] = select_CMP,
      ["$LT"] = select_CMP,
      ["$GTE"] = select_CMP,
      ["$LTE"] = select_CMP,
      ["$LIKE"] = select_CMP,
    },
  }

  local q = clone(query)

  _openquery(q)

  for _, child in ipairs(children) do
    injdef.errs = {}

    -- The record whose $KEY is the tag, and no key of its own.
    setprop(meta, S_BKEY, child)

    validate(child, clone(q), injdef)

    if 0 == size(injdef.errs) then
      table.insert(results, child)
    end
  end

  return results
end

-- Open every map in a select query, so a child may hold keys the query does
-- not name, but leave a directive's literals as written: what $EXACT
-- compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
-- maps $MATCH and $DEFS hold are not specs, though their members are.
_openquery = function(q)
  if ismap(q) then
    setprop(q, "`$OPEN`", getprop(q, "`$OPEN`", true))
    for _, key in ipairs(keysof(q)) do
      local holder = ("`$MATCH`" == key or "`$DEFS`" == key) and ismap(q[key])
      if holder then
        for _, hkey in ipairs(keysof(q[key])) do
          _openquery(q[key][hkey])
        end
      else
        _openquery(q[key])
      end
    end
  elseif islist(q) then
    local head = q[1]
    local exact = "`$EXACT`" == head
    local bounded = "`$NOF`" == head
      or "`$LEN`" == head
      or "`$RANGE`" == head
      or "`$CONTAINS`" == head
    for i = 1, size(q) do
      if 1 == i or not (exact or (bounded and 2 == i)) then
        _openquery(q[i])
      end
    end
  end
end

-- Internal utilities
-- ==================

-- Build a type validation error message.
_invalidTypeMsg = function(path, needtype, vt, v, _whence)
  v = denoval(v)
  local vs = (v == nil or v == S_null) and "no value" or stringify(v)
  local vtname = type(vt) == S_number and typename(vt) or tostring(vt)

  local msg = "Expected "
    .. (1 < #path and ("field " .. pathify(path, 1) .. " to be ") or "")
    .. needtype
    .. ", but found "
    .. ((v ~= nil and v ~= S_null) and (vtname .. S_VIZ) or "")
    .. vs

  msg = msg .. "."
  return msg
end

-- Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
local VALIDATE_NAMES = {
  "$TOP",
  "$SPEC",
  "$BT",
  "$DS",
  "$WHEN",
  "$ANNO",
  "$REF",
  "$FORMAT",
  "$APPLY",
  "$OPEN",
}

-- Report each checker the spec names that validate lacks, and each misplaced
-- $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
_checknames = function(spec, store, path, errs, last)
  local name = _refname(spec)
  if NONE ~= name then
    if _unknownname(name, store) then
      table.insert(errs, "Unknown validator " .. name .. " at field " .. pathify(path) .. ".")
    elseif "$REST" == name then
      table.insert(errs, _restmsg(path, " must be the last element of an array."))
    end
    return
  end

  local head = islist(spec) and _refname(spec[1]) or NONE
  if "$EXACT" == head then
    return
  end

  if "$REST" == head then
    if true ~= last then
      table.insert(errs, _restmsg(path, " must be the last element of an array."))
    elseif 2 ~= size(spec) then
      table.insert(errs, _restmsg(path, " must have exactly one spec."))
    end
    _checknames(spec[2], store, flatten({ path, 1 }), errs)
    return
  end

  local restkey = "`$REST`"
  if ismap(spec) and NONE ~= getprop(spec, "`$CHILD`") then
    if NONE ~= getprop(spec, restkey) then
      table.insert(errs, _restmsg(path, " cannot be used with $CHILD."))
    end
    if NONE ~= getprop(spec, "`$MATCH`") then
      table.insert(
        errs,
        "The $MATCH validator at field " .. pathify(path) .. " cannot be used with $CHILD."
      )
    end
  end

  local lastkey = islist(spec) and strkey(size(spec) - 1) or NONE
  local inmap = ismap(spec)
  for _, key in ipairs(keysof(spec)) do
    if inmap and restkey ~= key then
      _checknames(key, store, path, errs)
    end
    _checknames(getprop(spec, key), store, flatten({ path, key }), errs, lastkey == key)
  end
end

-- The name a whole-string reference gives, when it is a checker name in any case.
-- The reference is read as _injectstr reads a full injection.
_refname = function(val)
  local ref = type(val) == S_string and val:match("^`([^`]*)`$") or NONE
  if NONE ~= ref then
    ref = ref:match("^(%$[A-Z]+)%d+$") or ref
    if clocale.upper(ref):match("^%$[A-Z]+$") then
      return ref
    end
  end
  return NONE
end

-- Unknown: undefined and upper case, or a defined name in another case. Null
-- disables a name; this port's store spells that null `false`.
_unknownname = function(name, store)
  local function known(n)
    for _, vname in ipairs(VALIDATE_NAMES) do
      if vname == n then
        return true
      end
    end
    local found = getprop(store, n)
    return NONE ~= found and false ~= found
  end
  local upper = clocale.upper(name)
  return not known(name) and (upper == name or known(upper))
end

-- The data value at a list directive's slot. The directive's own dparent was
-- read with getprop, which reports a stored null as absent.
_slotval = function(inj)
  local prior = inj.prior
  if NONE == prior then
    return inj.dparent
  end
  return getprop(prior.dparent, prior.key)
end

-- JSON equality: numbers by value, lists in order, maps by key in any order.
_deepequal = function(a, b)
  if a == b then
    return true
  end

  local atype = typify(a)
  if atype ~= typify(b) or 0 == ((T_list | T_map) & atype) then
    return false
  end

  local akeys = keysof(a)
  local bkeys = keysof(b)
  if size(akeys) ~= size(bkeys) then
    return false
  end

  for kI = 1, #akeys do
    local k = akeys[kI]
    if k ~= bkeys[kI] or not _deepequal(getprop(a, k), getprop(b, k)) then
      return false
    end
  end

  return true
end

-- Every member val has is in out, unchanged. A member only out has is a
-- default the spec supplied, and is ignored. So is the tag of a tagged
-- record, which a closed spec passes over and does not give back.
_keeps = function(val, out, tagged)
  if NONE == val then
    return true
  end

  if 0 == ((T_list | T_map) & typify(val)) or islist(val) ~= islist(out) or not isnode(out) then
    return _deepequal(val, out)
  end

  for _, k in ipairs(keysof(val)) do
    if not (tagged and S_DKEY == k) and not _keeps(getprop(val, k), getprop(out, k)) then
      return false
    end
  end

  return true
end

-- A block, so that its locals stay within the main chunk's limit of 200.
do
  -- A value is the record select tagged when it equals the one meta holds.
  -- No part of a record equals the whole, so a map inside it never is.
  local function _tagged(meta, val)
    local record = getprop(meta, S_BKEY)
    return NONE ~= record and haskey(val, S_DKEY) and _deepequal(val, record)
  end

  -- The keys of a data map that are its own. The $KEY that select tags a
  -- record with is not one of the record's, though a query can still name it.
  _ownkeys = function(inj, val)
    local keys = keysof(val)
    if not _tagged(inj.meta, val) then
      return keys
    end
    return filter(keys, function(entry)
      return S_DKEY ~= entry[2]
    end)
  end

  -- The types each name takes that a trial can check by itself.
  local NAMEDTYPES = {
    ["`$STRING`"] = T_string,
    ["`$NUMBER`"] = T_number,
    ["`$INTEGER`"] = T_integer,
    ["`$DECIMAL`"] = T_decimal,
    ["`$BOOLEAN`"] = T_boolean,
    ["`$NIL`"] = T_noval | T_null,
    ["`$MAP`"] = T_map,
    ["`$LIST`"] = T_list,
    ["`$FUNCTION`"] = T_function,
    ["`$INSTANCE`"] = T_instance,
  }
  local PLAINTYPES = T_string | T_number | T_boolean | T_noval | T_null

  -- The types a spec takes when it is one type name, else 0, which is also the
  -- answer for a name the caller gave a checker.
  local function _nametype(spec, store)
    local namet = S_string == type(spec) and NAMEDTYPES[spec] or 0
    if 0 == namet then
      return 0
    end

    local own = "`$STRING`" == spec and validate_STRING or validate_TYPE
    return own == store[string.sub(spec, 2, -2)] and namet or 0
  end

  -- A spec admits a value when validating the value against it finds no error
  -- and gives back the value as it is.
  _admits = function(val, spec, inj, store, meta)
    -- A Lua node holds no null, so a nil slot below the root is a missing value,
    -- which the nested validation must see as no value: NOVAL.
    if nil == val and NONE ~= inj.prior and NONE ~= inj.prior.prior then
      val = NOVAL
    end

    -- A type name needs no validation, but for a node, a function and NaN.
    local namet = _nametype(spec, store)
    if 0 < namet then
      local valt = typify(val)
      if 0 == namet & valt then
        return false
      end
      if 0 < PLAINTYPES & valt and val == val then
        return S_MT ~= val
      end
    end

    local terrs = setmetatable({}, { __jsontype = "array" })

    local vstore = merge({ {}, store }, 1)
    vstore["$TOP"] = val

    local vmeta = getdef(meta, inj.meta)
    local out = validate(val, spec, {
      extra = vstore,
      errs = terrs,
      meta = vmeta,
    })

    return 0 == size(terrs) and _keeps(denoval(val), out, _tagged(vmeta, denoval(val)))
  end
end

-- The bounds of a $NOF count, and the words for it, which are absent when
-- the count is invalid. Without a max, the bound is the number of specs.
_nofcount = function(count, numtvals)
  local function isnat(n)
    return 0 < (T_integer & typify(n)) and 0 <= n
  end

  if isnat(count) then
    return count, count, 0 == count and "none" or ("exactly " .. stringify(count))
  end

  local min = getprop(count, "min")
  local max = getprop(count, "max")

  local valid = ismap(count)
    and 0 < size(count)
    and size(count) == (NONE == min and 0 or 1) + (NONE == max and 0 or 1)
    and (NONE == min or isnat(min))
    and (NONE == max or isnat(max))
    and (NONE == min or NONE == max or min <= max)

  if not valid then
    return 0, 0, NONE
  end

  local lo = NONE == min and 0 or min
  local hi = NONE == max and numtvals or max

  local desc
  if NONE == max then
    desc = "at least " .. stringify(lo)
  elseif 0 == hi then
    desc = "none"
  elseif NONE == min then
    desc = "at most " .. stringify(hi)
  elseif lo == hi then
    desc = "exactly " .. stringify(lo)
  else
    desc = stringify(lo) .. " to " .. stringify(hi)
  end

  return lo, hi, desc
end

-- Default inject handler for transforms.
_injecthandler = function(inj, val, ref, store)
  local out = val
  local iscmd = isfunc(val) and (NONE == ref or (type(ref) == S_string and ref:sub(1, 1) == S_DS))

  -- Only call val function if it is a special command ($NAME format).
  if iscmd then
    out = val(inj, val, ref, store)

  -- Update parent with value. Ensures references remain in node tree.
  elseif M_VAL == inj.mode and inj.full then
    inj:setval(val)
  end

  return out
end

-- Validate handler - intercepts meta paths for validation.
_validatehandler = function(inj, val, ref, store)
  local out

  -- Meta path syntax: field$=value or field$~value. Only a value's reference in
  -- backticks leads to metadata: a plain text is its own ref.
  local isref = M_VAL == inj.mode and ref ~= inj.val
  local ismetapath = isref and nil ~= ref:match("^([^$]+)%$([=~])(.+)$")

  if ismetapath then
    local eq = ref:match("^[^$]+%$(.)") -- '=' or '~'
    if "=" == eq then
      inj:setval({ S_BEXACT, val })
    else
      inj:setval(val)
    end
    inj.keyI = -1

    out = SKIP
  else
    out = _injecthandler(inj, val, ref, store)
  end

  return out
end

-- Inject store values into a string.
_injectstr = function(val, store, inj)
  -- Can't inject into non-strings
  if type(val) ~= S_string or val == S_MT then
    return S_MT
  end

  local out

  -- Full value wrapped in backticks
  -- R_INJECTION_FULL: /^`(\$[A-Z]+|[^`]*)[0-9]*`$/
  -- Matches full backtick injection, including empty `` and optional trailing digits
  local full_match = val:match("^`([^`]*)`$")
  if full_match then
    -- Strip optional trailing digits from $NAME patterns
    local name_part = full_match:match("^(%$[A-Z]+)%d+$")
    if name_part then
      full_match = name_part
    end
  end

  if full_match then
    if inj then
      inj.full = true
    end

    local pathref = full_match

    if #pathref > 3 then
      pathref = pathref:gsub("%$BT", S_BT):gsub("%$DS", S_DS)
    end

    out = getpath(store, pathref, inj)
  else
    -- Check for partial injections within the string.
    out = val:gsub("`([^`]+)`", function(ref)
      if #ref > 3 then
        ref = ref:gsub("%$BT", S_BT):gsub("%$DS", S_DS)
      end

      if inj then
        inj.full = false
      end

      local found = getpath(store, ref, inj)

      if found == NONE then
        return S_MT
      elseif type(found) == S_string then
        return found
      elseif type(found) == "table" then
        -- Use the in-tree jsonify (compact form) so the library proper has
        -- no third-party JSON dependency.
        local ok, result = pcall(jsonify, found, { indent = 0 })
        if ok and result then
          return result
        end
        return islist(found) and "[...]" or "{...}"
      else
        return numstr(found, true)
      end
    end)

    -- Also call the inj handler on the entire string.
    if nil ~= inj and isfunc(inj.handler) then
      inj.full = true
      out = inj.handler(inj, out, val, store)
    end
  end

  return out
end

----------------------------------------------------------
-- Condense: a JSON-shaped node as a symbol table and a list of shared nodes.
----------------------------------------------------------

iscondensed = function(val)
  -- The version must MATCH, not merely be numeric: a future profile would
  -- otherwise be decoded under this one's schema.
  return type(val) == "table"
    and CONDENSE_VERSION == val[S_condense]
    and ismap(val)
    and islist(val[S_condsym])
    and islist(val[S_condnode])
    and type(val[S_condroot]) == S_number
end

-- Condense any JSON-shaped node. Pure: the same input always produces a
-- byte-identical result, on every port.
local function condense(val)
  val = denoval(val)

  local symset = {}

  local function collect(n)
    if ismap(n) then
      for k, v in pairs(n) do
        symset[k] = true
        collect(v)
      end
    elseif islist(n) then
      for i = 1, #n do
        collect(n[i])
      end
    elseif type(n) == S_string then
      symset[n] = true
    end
  end
  collect(val)

  local sym = setmetatable({}, { __jsontype = "array" })
  for s in pairs(symset) do
    table.insert(sym, s)
  end
  clocale.sort(sym)
  local symid = {}
  for i, s in ipairs(sym) do
    symid[s] = i - 1
  end

  local node = setmetatable({}, { __jsontype = "array" })
  local seen = {}

  local function intern(enc)
    local enckey
    if CONDENSE_NUM == enc[1] then
      -- Numbers key by value, as a JS join spells them: 1 and 1.0 share a node.
      enckey = CONDENSE_NUM .. "," .. numstr(enc[2])
    else
      enckey = table.concat(enc, ",")
    end
    local hit = seen[enckey]
    if nil ~= hit then
      return hit
    end
    local idx = #node
    table.insert(node, enc)
    seen[enckey] = idx
    return idx
  end

  -- Post-order, so identical subtrees are interned before a parent refers to them.
  local function build(n)
    local enc
    if ismap(n) then
      enc = { CONDENSE_MAP }
      -- keysof sorts bytewise, which is code-point order, so the key ids ascend for bisection.
      for _, k in ipairs(keysof(n)) do
        table.insert(enc, symid[k])
        table.insert(enc, build(n[k]))
      end
    elseif islist(n) then
      enc = { CONDENSE_LIST }
      for i = 1, #n do
        table.insert(enc, build(n[i]))
      end
    elseif type(n) == S_string then
      enc = { CONDENSE_STR, symid[n] }
    elseif type(n) == S_number then
      enc = { CONDENSE_NUM, n }
    elseif true == n then
      enc = { CONDENSE_TRUE }
    elseif false == n then
      enc = { CONDENSE_FALSE }
    else
      enc = { CONDENSE_NULL }
    end
    return intern(setmetatable(enc, { __jsontype = "array" }))
  end

  local root = build(val)

  local out = setmetatable({}, { __jsontype = "object" })
  out[S_condense] = CONDENSE_VERSION
  out[S_condsym] = sym
  out[S_condnode] = node
  out[S_condroot] = root
  return out
end

-- A path part as JavaScript's String() spells it.
local function condenseStr(val)
  if type(val) == S_string then
    return val
  elseif type(val) == S_number then
    return numstr(val)
  elseif type(val) == S_boolean then
    return tostring(val)
  end
  return stringify(val)
end

-- The encoding of node idx, or nil when there is none.
local function condenseEnc(cond, idx)
  local node = type(cond) == "table" and cond[S_condnode] or nil
  if type(idx) ~= S_number or not islist(node) then
    return nil
  end
  local enc = node[idx + 1]
  if islist(enc) then
    return enc
  end
  return nil
end

-- Bisect the sorted symbol table: -1 when the string occurs nowhere.
local function condenseSymId(cond, key)
  local sym = cond[S_condsym]
  local lo, hi = 0, #sym - 1
  while lo <= hi do
    local mid = (lo + hi) // 2
    local s = condenseStr(sym[mid + 1])
    if s == key then
      return mid
    elseif clocale.lt(s, key) then
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  return -1
end

-- The node index of key inside node idx, or -1. Touches only this node.
local function condenseChild(cond, idx, key)
  local enc = condenseEnc(cond, idx)
  if nil == enc or (type(key) ~= S_string and type(key) ~= S_number) then
    return -1
  end

  local k = condenseStr(key)

  if CONDENSE_MAP == enc[1] then
    local symid = condenseSymId(cond, k)
    if 0 > symid then
      return -1
    end
    -- Pairs live at [2,3], [4,5], ... with keys ascending: bisect the pairs.
    local lo, hi = 0, (#enc - 1) // 2 - 1
    while lo <= hi do
      local mid = (lo + hi) // 2
      local pk = enc[2 + mid * 2] or -1
      if pk == symid then
        return enc[3 + mid * 2] or -1
      elseif pk < symid then
        lo = mid + 1
      else
        hi = mid - 1
      end
    end
    return -1
  end

  if CONDENSE_LIST == enc[1] then
    local i = listindex(k)
    if nil == i or i >= #enc - 1 then
      return -1
    end
    return enc[2 + i]
  end

  return -1
end

-- Walk a path from node idx, returning the node index or -1.
condenseResolve = function(cond, idx, path)
  local parts
  if islist(path) then
    parts = path
  elseif type(path) == S_string then
    -- As JavaScript's split('.'), except that "" is no parts.
    parts = {}
    if S_MT ~= path then
      for part in (path .. S_DT):gmatch("(.-)%.") do
        table.insert(parts, part)
      end
    end
  elseif nil == denoval(path) then
    parts = {}
  else
    parts = { condenseStr(path) }
  end

  local at = idx
  for i = 1, #parts do
    if 0 > at then
      return -1
    end
    if S_MT ~= parts[i] then
      at = condenseChild(cond, at, parts[i])
    end
  end
  return at
end

-- Node idx as a fresh, independent tree; nil when there is no such node.
condenseMaterialise = function(cond, idx)
  if type(idx) ~= S_number or 0 > idx then
    return nil
  end

  local sym = cond[S_condsym]

  local function rebuild(i)
    local enc = condenseEnc(cond, i)
    if nil == enc then
      return nil
    end
    local kind = enc[1]
    if CONDENSE_MAP == kind then
      local out = setmetatable({}, { __jsontype = "object" })
      for j = 2, #enc, 2 do
        local key = type(enc[j]) == S_number and sym[enc[j] + 1] or nil
        if nil ~= key then
          out[condenseStr(key)] = rebuild(enc[j + 1])
        end
      end
      return out
    end
    if CONDENSE_LIST == kind then
      local out = setmetatable({}, { __jsontype = "array" })
      for j = 2, #enc do
        local child = rebuild(enc[j])
        -- A Lua list cannot hold nil, so a null element is NULLMARK.
        if nil == child then
          child = NULLMARK
        end
        table.insert(out, child)
      end
      return out
    end
    if CONDENSE_STR == kind then
      return type(enc[2]) == S_number and sym[enc[2] + 1] or nil
    end
    if CONDENSE_NUM == kind then
      return enc[2]
    end
    if CONDENSE_TRUE == kind then
      return true
    end
    if CONDENSE_FALSE == kind then
      return false
    end
    return nil
  end

  return rebuild(idx)
end

-- Fully materialise a condensed structure. A value that is not condensed comes
-- back unchanged.
expand = function(cond)
  if not iscondensed(cond) then
    return cond
  end
  return condenseMaterialise(cond, cond[S_condroot])
end

-- The keys of node idx, without materialising any of its values.
local function condenseKeys(cond, idx)
  local out = setmetatable({}, { __jsontype = "array" })
  local enc = condenseEnc(cond, idx)
  if nil == enc then
    return out
  end
  if CONDENSE_MAP == enc[1] then
    local sym = cond[S_condsym]
    for j = 2, #enc, 2 do
      local key = type(enc[j]) == S_number and sym[enc[j] + 1] or nil
      if nil ~= key then
        table.insert(out, condenseStr(key))
      end
    end
  elseif CONDENSE_LIST == enc[1] then
    for j = 2, #enc do
      table.insert(out, tostring(j - 2))
    end
  end
  return out
end

-- A cursor into a condensed structure. Reads resolve by node index and touch
-- only the nodes on the path, so a lookup costs path depth, not total size.
local function condenseview(cond, idx, memo)
  local start = denoval(idx)
  if nil == start then
    start = iscondensed(cond) and cond[S_condroot] or -1
  elseif type(start) ~= S_number or start ~= start then
    start = -1
  end

  -- Shared through at(), so that every view into the structure shares one
  -- memo: otherwise ref() would hand out a different node per view.
  local refmemo = type(memo) == "table" and memo or {}

  local view = {}

  -- The value at path, materialised: a container comes back as a fresh copy.
  view.get = function(path)
    return condenseMaterialise(cond, condenseResolve(cond, start, path))
  end

  -- Key names at path, with no value decoding at all.
  view.keys = function(path)
    return condenseKeys(cond, condenseResolve(cond, start, path))
  end

  view.has = function(path)
    return 0 <= condenseResolve(cond, start, path)
  end

  -- Chainable cursor. Cheap: no decoding happens here.
  view.at = function(path)
    return condenseview(cond, condenseResolve(cond, start, path), refmemo)
  end

  view.value = function()
    return condenseMaterialise(cond, start)
  end

  view.size = function()
    local enc = condenseEnc(cond, start)
    if nil == enc then
      return 0
    elseif CONDENSE_MAP == enc[1] then
      return (#enc - 1) // 2
    elseif CONDENSE_LIST == enc[1] then
      return #enc - 1
    end
    return 0
  end

  view.exists = function()
    return 0 <= start
  end

  -- DANGER, and named to say so: the SAME node for the same index, every time.
  -- Mutating it corrupts every other reader of that node, however reached.
  view.ref = function()
    if nil == refmemo[start] then
      refmemo[start] = condenseMaterialise(cond, start)
    end
    return refmemo[start]
  end

  return view
end

-- Define the StructUtility "class"
local StructUtility = {
  NOVAL = NOVAL,
  clone = clone,
  condense = condense,
  condenseview = condenseview,
  expand = expand,
  iscondensed = iscondensed,
  delprop = delprop,
  escre = escre,
  escurl = escurl,
  filter = filter,
  flatten = flatten,
  getdef = getdef,
  getelem = getelem,
  getpath = getpath,
  getprop = getprop,
  haskey = haskey,
  inject = inject,
  isempty = isempty,
  isfunc = isfunc,
  iskey = iskey,
  islist = islist,
  ismap = ismap,
  isnode = isnode,
  items = items,
  join = join,
  jsonify = jsonify,
  keysof = keysof,
  merge = merge,
  pad = pad,
  pathify = pathify,
  replace = replace,
  select = select_fn,
  setpath = setpath,
  setprop = setprop,
  size = size,
  slice = slice,
  strkey = strkey,
  stringify = stringify,
  transform = transform,
  typify = typify,
  typename = typename,
  validate = validate,
  walk = walk,

  re_compile = _regex and _regex.compile or nil,
  re_find = re_find,
  re_find_all = re_find_all,
  re_replace = re_replace,
  re_test = re_test,
  re_escape = re_escape,

  SKIP = SKIP,
  DELETE = DELETE,

  jm = jm,
  jt = jt,
  tn = typename,

  T_any = T_any,
  T_noval = T_noval,
  T_boolean = T_boolean,
  T_decimal = T_decimal,
  T_integer = T_integer,
  T_number = T_number,
  T_string = T_string,
  T_function = T_function,
  T_symbol = T_symbol,
  T_null = T_null,
  T_list = T_list,
  T_map = T_map,
  T_instance = T_instance,
  T_scalar = T_scalar,
  T_node = T_node,

  checkPlacement = checkPlacement,
  injectorArgs = injectorArgs,
  injectChild = injectChild,

  M_KEYPRE = M_KEYPRE,
  M_KEYPOST = M_KEYPOST,
  M_VAL = M_VAL,
  MODENAME = MODENAME,
}
StructUtility.__index = StructUtility

-- Constructor for StructUtility
function StructUtility:new(o)
  o = o or {}
  setmetatable(o, self)
  return o
end

return {
  StructUtility = StructUtility,
  NOVAL = NOVAL,
  clone = clone,
  condense = condense,
  condenseview = condenseview,
  expand = expand,
  iscondensed = iscondensed,
  delprop = delprop,
  escre = escre,
  escurl = escurl,
  filter = filter,
  flatten = flatten,
  getdef = getdef,
  getelem = getelem,
  getpath = getpath,
  getprop = getprop,
  haskey = haskey,
  inject = inject,
  isempty = isempty,
  isfunc = isfunc,
  iskey = iskey,
  islist = islist,
  ismap = ismap,
  isnode = isnode,
  items = items,
  join = join,
  jsonify = jsonify,
  keysof = keysof,
  merge = merge,
  pad = pad,
  pathify = pathify,
  replace = replace,
  select = select_fn,
  setpath = setpath,
  setprop = setprop,
  size = size,
  slice = slice,
  strkey = strkey,
  stringify = stringify,
  transform = transform,
  typify = typify,
  typename = typename,
  validate = validate,
  walk = walk,

  SKIP = SKIP,
  DELETE = DELETE,

  jm = jm,
  jt = jt,

  T_any = T_any,
  T_noval = T_noval,
  T_boolean = T_boolean,
  T_decimal = T_decimal,
  T_integer = T_integer,
  T_number = T_number,
  T_string = T_string,
  T_function = T_function,
  T_symbol = T_symbol,
  T_null = T_null,
  T_list = T_list,
  T_map = T_map,
  T_instance = T_instance,
  T_scalar = T_scalar,
  T_node = T_node,

  M_KEYPRE = M_KEYPRE,
  M_KEYPOST = M_KEYPOST,
  M_VAL = M_VAL,

  MODENAME = MODENAME,

  checkPlacement = checkPlacement,
  injectorArgs = injectorArgs,
  injectChild = injectChild,
}
