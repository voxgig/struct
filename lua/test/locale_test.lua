-- Numbers read and written as text are the same in a decimal-comma locale. The checks run in the
-- C locale, then under de_DE.UTF-8: the system's, or one localedef builds into a temporary
-- folder, read by a second run of this script under LOCPATH. Without either, they print SKIP.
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

local function comma_locale()
  for _, name in ipairs({ "de_DE.UTF-8", "de_DE.utf8" }) do
    if os.setlocale(name, "numeric") and "0,5" == string.format("%.1f", 0.5) then
      return true
    end
  end
  os.setlocale("C", "numeric")
  return false
end

-- A folder holding de_DE.UTF-8, built by localedef, or nil.
local function built_locale()
  local tmp = io.popen("mktemp -d 2>/dev/null")
  local dir = tmp and tmp:read("l")
  if tmp then
    tmp:close()
  end
  if nil == dir or "" == dir then
    return nil
  end
  -- localedef exits 1 when it has only warned, so the second run's setlocale decides.
  os.execute("localedef -i de_DE -f UTF-8 '" .. dir .. "/de_DE.UTF-8' >/dev/null 2>&1")
  return dir
end

local child = nil ~= os.getenv(CHILD)
if not child then
  os.setlocale("C", "numeric")
  run("C")
end

if comma_locale() then
  run("de_DE.UTF-8")
  os.setlocale("C", "numeric")
else
  local dir = not child and nil ~= arg[-1] and built_locale() or nil
  if nil == dir then
    print("SKIP: locale checks: no de_DE.UTF-8 locale, and localedef could not build one")
  else
    local env = "LOCPATH='" .. dir .. "' " .. CHILD .. "=1 "
    if not os.execute(env .. "'" .. arg[-1] .. "' '" .. arg[0] .. "'") then
      failed = failed + 1
    end
    os.execute("rm -rf '" .. dir .. "'")
  end
end

os.exit(0 == failed and 0 or 1)
