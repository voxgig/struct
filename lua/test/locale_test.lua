-- Number text, a name's case and a key's order are the same in every locale. The checks run in
-- the C locale, then under each of LOCALES: the system's, or one localedef builds into a
-- temporary folder, read by a second run of this script under LOCPATH. Without either, a locale
-- prints SKIP.
package.path = "../src/?.lua;" .. (package.path or "")
local S = require("struct")

local CHILD = "VOXGIG_STRUCT_LOCALE_DIR"

local function fmt(name, v)
  return S.transform(nil, { x = { "`$FORMAT`", name, v } }).x
end

local function failure(fn)
  local ok, err = pcall(fn)
  return ok and "" or tostring(err)
end

local function accepts(data, spec)
  return failure(function()
    S.validate(data, spec)
  end)
end

local function names(list, key)
  local out = {}
  for _, item in ipairs(list) do
    out[#out + 1] = item[key]
  end
  return table.concat(out, " ")
end

local function selected(op, term)
  local rows = { { n = "B" }, { n = "a" }, { n = "b" } }
  return names(S.select(rows, { n = { ["`" .. op .. "`"] = term } }), "n")
end

local function checks()
  return {
    { "stringify", "[0.5,53.3498053]", S.stringify({ 0.5, 53.3498053 }) },
    { "stringify past 2^63", "15000000000000000000", S.stringify(1.5e19) },
    { "stringify Infinity", "null", S.stringify(math.huge) },
    { "jsonify", "[0.5,53.3498053]", S.jsonify({ 0.5, 53.3498053 }, { indent = 0 }) },
    { "$FORMAT string", "2.5", fmt("string", 2.5) },
    { "$FORMAT string Infinity", "-Infinity", fmt("string", -math.huge) },
    { "$FORMAT upper", "1E+21", fmt("upper", 1e21) },
    { "$FORMAT concat", "a2.5b", fmt("concat", { "a", 2.5, "b" }) },
    { "$FORMAT number 1.5", 1.5, fmt("number", "1.5") },
    { "$FORMAT number 1,5", 0, fmt("number", "1,5") },
    { "$FORMAT number exponent", -2500.25, fmt("number", " -2.50025e3 ") },
    { "$FORMAT number Infinity", math.huge, fmt("number", "Infinity") },
    { "$FORMAT number hex", 16, fmt("number", "0x10") },
    { "$FORMAT number octal", 15, fmt("number", "0o17") },
    { "$FORMAT number binary", 5, fmt("number", "0b101") },
    { "$FORMAT number signed hex", 0, fmt("number", "-0x10") },
    { "$FORMAT number no exponent digits", 0, fmt("number", "1e") },
    { "$FORMAT integer 1.5", 1, fmt("integer", "1.5") },
    { "$FORMAT integer 1,5", 0, fmt("integer", "1,5") },
    { "$FORMAT integer Infinity", 0, fmt("integer", "Infinity") },
    { "strkey", "15000000000000000000", S.strkey(1.5e19) },
    { "strkey NaN", "", S.strkey(0 / 0) },
    { "pathify", "a.15000000000000000000", S.pathify({ "a", 1.5e19 }) },
    { "string injection", "v=2.5", S.inject("v=`a`", { a = 2.5 }) },
    { "getprop number key", "yes", S.getprop({ ["2.5"] = "yes" }, 2.5) },
    {
      "validate message",
      true,
      nil
        ~= failure(function()
          S.validate(1.5, 2.5, { meta = { ["`$EXACT`"] = true } })
        end):find("Value 1.5 should equal 2.5.", 1, true),
    },
    { "validate $LIST", "", accepts({ a = { 1, 2 } }, { a = "`$LIST`" }) },
    { "validate $INTEGER", "", accepts({ a = 1 }, { a = "`$INTEGER`" }) },
    { "validate $DECIMAL", "", accepts({ a = 1.5 }, { a = "`$DECIMAL`" }) },
    {
      "validate names the type",
      true,
      nil ~= accepts({ a = "x" }, { a = "`$LIST`" }):find("to be list, but found string", 1, true),
    },
    {
      "a checker in another case",
      true,
      nil ~= accepts({ a = 1 }, { a = "`$integer`" }):find("Unknown validator $integer", 1, true),
    },
    { "$FORMAT upper text", "II", fmt("upper", "ii") },
    { "$FORMAT lower text", "ii", fmt("lower", "II") },
    {
      "keysof order",
      "1 B Z _ a b",
      table.concat(S.keysof({ B = 1, a = 2, Z = 3, b = 4, _ = 5, ["1"] = 6 }), " "),
    },
    { "items order", "B Z a", names(S.items({ B = 1, a = 2, Z = 3 }), 1) },
    { "jsonify order", '{"B":1,"Z":3,"a":2}', S.jsonify({ B = 1, a = 2, Z = 3 }, { indent = 0 }) },
    { "stringify order", "{B:1,Z:3,a:2}", S.stringify({ B = 1, a = 2, Z = 3 }) },
    { "escurl", "a%E9%C3%A9%20b", S.escurl("a\xe9\xc3\xa9 b") },
    { "select $LT", "B", selected("$LT", "a") },
    { "select $GT", "a b", selected("$GT", "B") },
    { "select $GTE", "a b", selected("$GTE", "a") },
    { "select $LTE", "B a", selected("$LTE", "a") },
    {
      "condense symbols",
      '["B","Z","a","b","\xc3\xa9"]',
      S.jsonify(S.condense({ B = 1, a = 2, Z = { ["\xc3\xa9"] = 3, b = 4 } }).sym, { indent = 0 }),
    },
    {
      "condense lookup",
      4,
      S.getpath(S.condense({ B = 1, a = 2, Z = { ["\xc3\xa9"] = 3, b = 4 } }), "Z.b"),
    },
  }
end

local failed = 0
local function run(label)
  local list = checks()
  local bad = 0
  for _, c in ipairs(list) do
    if c[2] ~= c[3] then
      bad = bad + 1
      io.stderr:write(string.format("FAIL %s: %s: expected %s got %s\n", label, c[1], c[2], c[3]))
    end
  end
  print(string.format("locale checks: %s: %d of %d passed", label, #list - bad, #list))
  failed = failed + bad
end

-- Each locale with what shows it took hold: a decimal comma and a collation that puts a before
-- B, a lower case of I that is not i, and a byte past ASCII that counts as a letter.
local LOCALES = {
  {
    name = "de_DE.UTF-8",
    source = "de_DE",
    charmap = "UTF-8",
    holds = function()
      return "0,5" == string.format("%.1f", 0.5) and "a" < "B"
    end,
  },
  {
    name = "tr_TR.UTF-8",
    source = "tr_TR",
    charmap = "UTF-8",
    holds = function()
      return "i" ~= string.lower("I")
    end,
  },
  {
    name = "de_DE.ISO-8859-1",
    source = "de_DE",
    charmap = "ISO-8859-1",
    holds = function()
      return nil ~= ("\xe9"):match("%a")
    end,
  },
}

local function enter(locale)
  if os.setlocale(locale.name) and locale.holds() then
    return true
  end
  os.setlocale("C")
  return false
end

-- A folder holding the locales, built by localedef, or nil.
local function built_locales(locales)
  local tmp = io.popen("mktemp -d 2>/dev/null")
  local dir = tmp and tmp:read("l")
  if tmp then
    tmp:close()
  end
  if nil == dir or "" == dir then
    return nil
  end
  -- localedef exits 1 when it has only warned, so the second run's setlocale decides.
  for _, locale in ipairs(locales) do
    local target = dir .. "/" .. locale.name
    os.execute(
      "localedef -i "
        .. locale.source
        .. " -f "
        .. locale.charmap
        .. " '"
        .. target
        .. "' >/dev/null 2>&1"
    )
  end
  return dir
end

-- The second run is handed the names the first could not enter, and runs those alone.
local wanted = os.getenv(CHILD)
local child = nil ~= wanted
if not child then
  os.setlocale("C")
  run("C")
end

local missing = {}
for _, locale in ipairs(LOCALES) do
  local mine = not child or nil ~= wanted:find(" " .. locale.name .. " ", 1, true)
  if mine and enter(locale) then
    run(locale.name)
    os.setlocale("C")
  elseif mine and child then
    print("SKIP: locale checks: " .. locale.name .. ": localedef could not build it")
  elseif mine then
    missing[#missing + 1] = locale
  end
end

if 0 < #missing then
  local dir = nil ~= arg[-1] and built_locales(missing) or nil
  if nil == dir then
    for _, locale in ipairs(missing) do
      print(
        "SKIP: locale checks: " .. locale.name .. ": not on this system, and nowhere to build it"
      )
    end
  else
    local wanting = {}
    for _, locale in ipairs(missing) do
      wanting[#wanting + 1] = locale.name
    end
    local env = "LOCPATH='" .. dir .. "' " .. CHILD .. "=' " .. table.concat(wanting, " ") .. " ' "
    if not os.execute(env .. "'" .. arg[-1] .. "' '" .. arg[0] .. "'") then
      failed = failed + 1
    end
    os.execute("rm -rf '" .. dir .. "'")
  end
end

os.exit(0 == failed and 0 or 1)
