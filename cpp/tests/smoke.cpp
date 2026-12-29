// Smoke test for the new Value-based implementation.
// Verifies the foundation compiles and basic primitives work before
// the full corpus runner lands.

#include <iostream>
#include <cassert>
#include <chrono>
#include <clocale>
#include <cstdlib>
#include <cstring>
#include <unistd.h>

#include "value_io.hpp"
#include "voxgig_struct.hpp"

using namespace voxgig::structlib;

#define CHECK(expr)                                                                                \
  do {                                                                                             \
    if (!(expr)) {                                                                                 \
      std::cerr << "FAIL: " << #expr << " at " << __LINE__ << "\n";                                \
      ok = false;                                                                                  \
    }                                                                                              \
  } while (0)

// A locale, the system's or one built by localedef from glibc's locale sources into a
// temporary folder, named in dir for removal.
static bool use_locale(const std::string& name, const std::string& source,
                       const std::string& charmap, std::string& dir) {
  dir.clear();
  if (std::setlocale(LC_ALL, name.c_str()))
    return true;
  if (0 != access(("/usr/share/i18n/locales/" + source).c_str(), R_OK))
    return false;
  char tmp[] = "/tmp/voxgig-locale-XXXXXX";
  if (!mkdtemp(tmp))
    return false;
  dir = tmp;
  // localedef exits 1 when it has only warned, so setlocale decides.
  if (std::system(("localedef -i " + source + " -f " + charmap + " " + dir + "/" + name +
                   " >/dev/null 2>&1")
                      .c_str())) {
  }
  setenv("LOCPATH", dir.c_str(), 1);
  return nullptr != std::setlocale(LC_ALL, name.c_str());
}

static void drop_locale(const std::string& dir) {
  std::setlocale(LC_ALL, "C");
  unsetenv("LOCPATH");
  if (!dir.empty() && std::system(("rm -rf " + dir).c_str())) {
  }
}

// A locale whose decimal point is a comma.
static bool comma_locale(std::string& dir) {
  return use_locale("de_DE.UTF-8", "de_DE", "UTF-8", dir) &&
         0 == std::strcmp(",", std::localeconv()->decimal_point);
}

// $FORMAT name applied to one value.
static Value format_one(const char* name, const Value& v) {
  return transform(Value::undef(), jt({Value("`$FORMAT`"), Value(name), v}));
}

int main() {
  bool ok = true;

  // JSON numbers are read and written the same under a decimal comma, and $FORMAT reads
  // text as it does in the "C" locale.
  const Value format = parse_json("[\"`$FORMAT`\",\"number\",[\"1.5\",\"1,5\",\"-2.25e1\"]]");
  const std::string formatted = jsonify(transform(Value::undef(), format), 0);
  std::string locdir;
  if (!comma_locale(locdir)) {
    std::cout << "SKIP: locale checks: no de_DE.UTF-8 locale, and localedef could not build one\n";
  } else {
    CHECK(jsonify(parse_json("[53.3498053,0.5,-1999.995,1.5e-7,1e+21,2.5e3]"), 0) ==
          "[53.3498053,0.5,-1999.995,1.5e-7,1e+21,2500]");
    CHECK(jsonify(transform(Value::undef(), format), 0) == formatted);
    CHECK(0 == formatted.find("[1.5,"));
    CHECK(jsonify(transform(Value::undef(),
                            parse_json("[\"`$FORMAT`\",\"string\",[0.5,53.3498053,1.5e-7]]")),
                  0) == "[\"0.5\",\"53.3498053\",\"1.5e-7\"]");
  }
  drop_locale(locdir);

  // Case changes and escurl read ASCII only, whatever LC_CTYPE says of a byte above 0x7F.
  if (!use_locale("de_DE.ISO-8859-1", "de_DE", "ISO-8859-1", locdir)) {
    std::cout << "SKIP: ctype checks: no de_DE.ISO-8859-1 locale, and localedef could not build "
                 "one\n";
  } else {
    CHECK(format_one("lower", Value("\303\204B")).as_string() == "\303\204b");
    CHECK(format_one("upper", Value("\342\202\254b")).as_string() == "\342\202\254B");
    CHECK(escurl(Value("\303\252")) == "%C3%AA");
  }
  drop_locale(locdir);

  // Text is read as Number() reads it, and an integer past int64 as the double JSON.parse gives.
  struct Reading {
    const char* text;
    double number;
    double integer;
  };
  const Reading readings[] = {
      {"1,5", 0, 0},
      {"7 ", 7, 7},
      {"\t-2.5e1\n", -25, -25},
      {"-1.9", -1.9, -1},
      {"inf", 0, 0},
      {"nan", 0, 0},
      {"infinity", 0, 0},
      {"Infinity", HUGE_VAL, 0},
      {" -Infinity", -HUGE_VAL, 0},
      {"1e400", HUGE_VAL, 0},
      {"0x1F", 31, 31},
      {"0o17", 15, 15},
      {"0b101", 5, 5},
      {"-0x10", 0, 0},
      {"0x", 0, 0},
      {"0b2", 0, 0},
      {"0x1p3", 0, 0},
      {"1e", 0, 0},
      {"1_0", 0, 0},
      {"", 0, 0},
      {" ", 0, 0},
      {".5", 0.5, 0},
      {"5.", 5, 5},
      {".", 0, 0},
      {"2147483648", 2147483648.0, 2147483648.0},
      {"1e19", 1e19, 1e19},
      {"-1e19", -1e19, -1e19},
  };
  for (const auto& row : readings) {
    const Value num = format_one("number", Value(row.text));
    const Value whole = format_one("integer", Value(row.text));
    if (!num.is_number() || row.number != num.as_double() || !whole.is_number() ||
        row.integer != whole.as_double()) {
      std::cerr << "FAIL: $FORMAT of \"" << row.text << "\": " << jsonify(num, 0) << ", "
                << jsonify(whole, 0) << "\n";
      ok = false;
    }
  }
  CHECK(0 == format_one("integer", Value(HUGE_VAL)).as_int());
  CHECK(0 == format_one("integer", Value(std::nan(""))).as_int());
  CHECK(format_one("number", Value(std::nan(""))).is_int());
  CHECK(jsonify(parse_json("[9223372036854775807,-9223372036854775808]"), 0) ==
        "[9223372036854775807,-9223372036854775808]");
  CHECK(jsonify(parse_json("[12345678901234567890,-9223372036854775809]"), 0) ==
        "[12345678901234567000,-9223372036854776000]");

  // Sentinels.
  CHECK(SKIP() == SKIP());
  CHECK(DELETE_V() == DELETE_V());
  CHECK(SKIP() != DELETE_V());
  CHECK(is_skip(SKIP()));
  CHECK(is_delete(DELETE_V()));

  // Predicates.
  CHECK(isnode(jm({"a", 1})));
  CHECK(isnode(jt({1, 2, 3})));
  CHECK(!isnode(Value(1)));
  CHECK(ismap(jm({})));
  CHECK(islist(jt({})));
  CHECK(iskey(Value("a")));
  CHECK(iskey(Value(0)));
  CHECK(!iskey(Value("")));
  CHECK(isempty(Value::undef()));
  CHECK(isempty(Value(nullptr)));
  CHECK(isempty(Value("")));
  CHECK(isempty(jm({})));
  CHECK(isempty(jt({})));
  CHECK(!isempty(Value("a")));

  // typify.
  CHECK(typify(Value::undef()) == T_noval);
  CHECK(typify(Value(nullptr)) == (T_scalar | T_null));
  CHECK(typify(Value(true)) == (T_scalar | T_boolean));
  CHECK(typify(Value(int64_t(1))) == (T_scalar | T_number | T_integer));
  CHECK(typify(Value(1.5)) == (T_scalar | T_number | T_decimal));
  CHECK(typify(Value("a")) == (T_scalar | T_string));
  CHECK(typify(jt({})) == (T_node | T_list));
  CHECK(typify(jm({})) == (T_node | T_map));

  // typename.
  CHECK(typename_str(typify(Value("a"))) == "string");
  CHECK(typename_str(typify(jm({}))) == "map");
  CHECK(typename_str(typify(jt({}))) == "list");

  // getprop / setprop.
  Value m = jm({"a", 1, "b", 2});
  CHECK(getprop(m, Value("a")) == Value(int64_t(1)));
  CHECK(getprop(m, Value("missing")) == Value::undef());
  CHECK(getprop(m, Value("missing"), Value("alt")) == Value("alt"));
  setprop(m, Value("c"), Value(3));
  CHECK(getprop(m, Value("c")) == Value(int64_t(3)));

  // Reference stability: copy of m sees the mutation.
  Value m2 = m;
  setprop(m2, Value("d"), Value(4));
  CHECK(getprop(m, Value("d")) == Value(int64_t(4)));

  // Clone breaks the reference.
  Value m3 = clone(m);
  setprop(m3, Value("e"), Value(5));
  CHECK(getprop(m, Value("e")) == Value::undef());

  // keysof returns alphabetically sorted keys (matches TS canonical
  // Object.keys(val).sort()).
  Value ord = jm({"z", 1, "a", 2, "m", 3});
  auto ks = keysof(ord);
  CHECK(ks.size() == 3);
  CHECK(ks[0] == "a");
  CHECK(ks[1] == "m");
  CHECK(ks[2] == "z");

  // Sentinel survives clone.
  Value sk = SKIP();
  Value sk_clone = clone(sk);
  CHECK(is_skip(sk_clone));
  CHECK(sk == sk_clone);

  // pad / stringify / pathify smoke.
  CHECK(pad(Value("a"), 3, "_") == "a__");
  CHECK(pad(Value("abc"), -5, "_") == "__abc");
  CHECK(stringify(Value(int64_t(1))) == "1");
  CHECK(stringify(Value("hi")) == "hi");
  CHECK(pathify(jt({"a", "b"}), 0, 0) == "a.b");
  CHECK(pathify(jt({}), 0, 0) == "<root>");

  // walk identity.
  Value tree = jm({"a", jm({"b", "B"})});
  Value walked = walk_v(tree, [](const Value&, const Value& v, const Value&,
                                 const std::vector<std::string>&) { return v; });
  CHECK(walked == tree);

  // merge.
  Value merged = merge_v(jt({jm({"a", 1, "b", 2}), jm({"b", 3, "c", 4})}));
  CHECK(getprop(merged, Value("a")) == Value(int64_t(1)));
  CHECK(getprop(merged, Value("b")) == Value(int64_t(3)));
  CHECK(getprop(merged, Value("c")) == Value(int64_t(4)));

  // parse_json: malformed input, or anything after the value, gives undef.
  for (const char* bad : {"{\"id\": \"x01\", \"title\": ", "[1, 2] trailing", "{} {}", "[1, 2",
                          "[1 2]", "[1,]", "{\"a\" 1}", "{\"a\": 1,}", "{1: 2}", "nul", "01", "1.",
                          "-", "1e+", "\"open", "\"a\\x\"", "\"tab\there\""}) {
    if (!parse_json(bad).is_undef()) {
      std::cerr << "FAIL: parse_json accepted " << bad << "\n";
      ok = false;
    }
  }
  Value whole = parse_json(" {\"a\": [0, -2.5e3, true, null, \"\\u00e9\"]}\n");
  Value items = getprop(whole, Value("a"));
  CHECK(getprop(items, Value(1)) == Value(-2500.0));
  CHECK(getprop(items, Value(4)) == Value("\xc3\xa9"));

  // Condense: what the corpus cannot express - identity, sharing and immutability.
  const char* csrc = "{\"b\":{\"m\":\"GET\"},\"a\":{\"m\":\"GET\"},\"l\":[1,\"x\",true]}";
  CHECK(jsonify(condense(parse_json(csrc)), 0) == jsonify(condense(parse_json(csrc)), 0));
  CHECK(jsonify(condense(parse_json(csrc)), 0) ==
        jsonify(condense(parse_json(
                    "{\"l\":[1,\"x\",true],\"a\":{\"m\":\"GET\"},\"b\":{\"m\":\"GET\"}}")),
                0));

  auto nodes = [](const char* s) { return size(getprop(condense(parse_json(s)), Value("node"))); };
  int64_t one = nodes("{\"x\":{\"m\":\"GET\",\"p\":\"/1\"}}");
  int64_t two = nodes("{\"x\":{\"m\":\"GET\",\"p\":\"/1\"},\"y\":{\"m\":\"GET\",\"p\":\"/1\"}}");
  CHECK(two == one);
  CHECK(nodes("{\"x\":{\"m\":\"GET\"},\"y\":{\"m\":\"PUT\"},\"z\":{\"m\":\"POST\"}}") > two);

  Value rt = parse_json("{\"a\":{\"b\":[1,\"x\",true,null,{}]},\"c\":\"z\"}");
  CHECK(expand(condense(rt)) == rt);

  Value deep = parse_json("{\"entity\":{\"p\":{\"op\":{\"list\":{\"method\":\"GET\"}}}}}");
  Value cdeep = condense(deep);
  CHECK(getpath_v(cdeep, jt({"entity", "p", "op", "list"})) ==
        getpath_v(deep, jt({"entity", "p", "op", "list"})));
  CHECK(getpath_v(cdeep, jt({"entity", "p", "op", "list", "method"})) == Value("GET"));
  CHECK(getpath_v(cdeep, jt({"entity", "nope"})).is_undef());

  CondenseView v = condenseview(
      condense(parse_json("{\"entity\":{\"a\":{\"v\":1},\"b\":{\"v\":2}},\"other\":9}")));
  CHECK(v.keys(Value("entity")) == std::vector<std::string>({"a", "b"}));
  CHECK(v.at(Value("entity")).at(Value("b")).get(Value("v")) == Value(2));
  CHECK(v.has(Value("entity.a")));
  CHECK(!v.has(Value("entity.zz")));
  CHECK(v.size() == 2);
  CondenseView vz = v.at(Value("entity.zz"));
  CHECK(!vz.exists() && 0 == vz.size() && vz.keys().empty() && vz.value().is_undef() &&
        vz.ref().is_undef());

  CondenseView vs =
      condenseview(condense(parse_json("{\"a\":{\"m\":\"GET\"},\"b\":{\"m\":\"GET\"}}")));
  Value x = vs.get(Value("a"));
  Value y = vs.get(Value("b"));
  CHECK(x == y && x.as_map() != y.as_map());
  setprop(x, Value("m"), Value("MUTATED"));
  CHECK(vs.get(Value("b.m")) == Value("GET"));
  CHECK(vs.at(Value("a")).ref().as_map() == vs.at(Value("a")).ref().as_map());

  Value pv = parse_json("{\"x\":\"__proto__\"}");
  CHECK(expand(condense(pv)) == pv);
  CHECK(jsonify(expand(condense(parse_json("{\"__proto__\":1}"))), 0) == "{\"__proto__\":1}");

  CHECK(getpath_v(condense(parse_json("{\"a\":null}")), Value("a")).is_undef());
  CHECK(getpath_v(parse_json("{\"a\":null}"), Value("a")).is_undef());
  Value bstore = parse_json("{\"base\":{\"x\":1}}");
  Injection binj(Value::undef(), Value::undef());
  binj.base = "base";
  CHECK(getpath_v(condense(bstore), Value("x"), &binj) == Value(1));
  CHECK(getpath_v(bstore, Value("x"), &binj) == Value(1));

  // Unary + would accept these; a plain list read does not, so condensing must not change
  // which value a path selects.
  Value pl = parse_json("{\"l\":[10,20]}");
  Value cl = condense(pl);
  for (const char* k : {"01", "1e0", " 1", "+1", "1.0", "-0"})
    CHECK(getpath_v(cl, jt({"l", k})) == getpath_v(pl, jt({"l", k})));
  CHECK(getpath_v(cl, jt({"l", "1"})) == Value(20));

  Value sym = getprop(condense(parse_json("{\"a\":\"\xF0\x90\x80\x80\",\"b\":\"\xEF\xBF\xBF\"}")),
                      Value("sym"));
  CHECK(getprop(sym, Value(2)) == Value("\xEF\xBF\xBF"));
  CHECK(getprop(sym, Value(3)) == Value("\xF0\x90\x80\x80"));

  Value astral = condense(parse_json("{\"\xEF\xBC\xA1\":1,\"\xF0\x9F\x98\x80\":2}"));
  CHECK(getpath_v(astral, jt({"\xF0\x9F\x98\x80"})) == Value(2));
  CHECK(getpath_v(astral, jt({"\xEF\xBC\xA1"})) == Value(1));
  CHECK(condenseview(astral).get(Value("\xF0\x9F\x98\x80")) == Value(2));

  auto immutable = [](const std::function<void()>& fn) {
    try {
      fn();
    } catch (const std::runtime_error& err) {
      return std::string(err.what()).find("immutable") != std::string::npos;
    }
    return false;
  };
  Value cond = condense(parse_json("{\"a\":1}"));
  CHECK(delprop(cond, Value::undef()).as_map() == cond.as_map());
  CHECK(setprop(cond, Value::undef(), Value(1)).as_map() == cond.as_map());
  CHECK(immutable([&] { delprop(cond, Value("sym")); }));
  CHECK(immutable([&] { setpath_v(cond, Value("a"), Value(2)); }));
  CHECK(immutable([&] { setprop(cond, Value("a"), Value(2)); }));
  Value expanded = expand(cond);
  setpath_v(expanded, Value("a"), Value(2));
  CHECK(getprop(expanded, Value("a")) == Value(2));

  // A checker that throws inside a $NOF or $ALL trial is not a refusal: the error propagates.
  auto boomextra = std::shared_ptr<Map>(new Map());
  boomextra->set("$BOOM",
                 Value(Injector([](Injection&, const Value&, const std::string&,
                                   const Value&) -> Value { throw std::runtime_error("boom"); })));
  auto boomopts = std::shared_ptr<Map>(new Map());
  boomopts->set("extra", Value(boomextra));
  for (const Value& trial : {jt({"`$NOF`", 1, "`$BOOM`"}), jt({"`$ALL`", "`$BOOM`"})}) {
    std::string thrown;
    try {
      validate(jm({"a", 1}), jm({"a", trial}), Value(boomopts));
    } catch (const std::runtime_error& err) {
      thrown = err.what();
    }
    CHECK(thrown == "boom");
  }

  // A caller's own checker for a type name counts in a trial too.
  auto evenextra = std::shared_ptr<Map>(new Map());
  evenextra->set("$NUMBER", Value(Injector([](Injection& inj, const Value&, const std::string&,
                                              const Value& store) {
                   const Value n = getprop(store, Value("$TOP"));
                   if (0 != n.as_int() % 2)
                     inj.errs->push_back(Value("odd"));
                   return n;
                 })));
  for (int n = 2; n <= 3; n++) {
    auto errs = std::make_shared<List>();
    auto opts = std::shared_ptr<Map>(new Map());
    opts->set("extra", Value(evenextra));
    opts->set("errs", Value(errs));
    validate(Value(n), jt({"`$NOF`", 1, "`$NUMBER`"}), Value(opts));
    CHECK(2 == n ? errs->empty()
                 : 1 == errs->size() &&
                       (*errs)[0] == Value("Expected exactly 1 of number, but found integer: 3."));
  }

  auto verrs = [](const Value& data, const Value& spec) {
    auto errs = std::make_shared<List>();
    auto opts = std::shared_ptr<Map>(new Map());
    opts->set("errs", Value(errs));
    validate(data, spec, Value(opts));
    return errs;
  };

  // $CHILD over the wrong type is one error, in either form and at the root.
  for (const Value& spec :
       {jm({"x", jm({"`$CHILD`", "`$NUMBER`"})}), jm({"x", jt({"`$CHILD`", "`$NUMBER`"})})})
    CHECK(1 == verrs(jm({"x", 1}), spec)->size());
  CHECK(1 == verrs(Value(1), jm({"`$CHILD`", "`$NUMBER`"}))->size());
  CHECK(1 == verrs(Value(1), jt({"`$CHILD`", "`$NUMBER`"}))->size());

  // A $NOF count of 2.0 is 2. The corpus cannot carry one: its compiler writes 2.
  CHECK(verrs(Value("x"), jt({"`$NOF`", 2.0, "`$STRING`", "`$STRING`"}))->empty());
  auto nof2 = verrs(Value("x"), jt({"`$NOF`", 2.0, "`$STRING`", "`$NUMBER`"}));
  CHECK(1 == nof2->size() &&
        (*nof2)[0] == Value("Expected exactly 2 of string, number, but found string: x."));
  CHECK(verrs(Value("x"), jt({"`$NOF`", jm({"min", 1.0, "max", 2.0}), "`$STRING`", "`$NUMBER`"}))
            ->empty());

  // An alternative that takes a function admits it, though no two cpp functions compare equal.
  Value fn(
      Injector([](Injection&, const Value& v, const std::string&, const Value&) { return v; }));
  Value fnspec = jm({"f", jt({"`$NOF`", jm({"min", 1.0}), "`$FUNCTION`", "`$MAP`"})});
  CHECK(verrs(jm({"f", fn}), fnspec)->empty());
  CHECK(1 == verrs(jm({"f", Value(1)}), fnspec)->size());

  // Function values are outside the JSON corpus: stringify names them.
  CHECK(stringify(fn) == "<function>");
  CHECK(stringify(jm({"b", 1, "a", fn})) == "{a:<function>,b:1}");
  CHECK(stringify(jt({fn, jm({"c", fn})})) == "[<function>,{c:<function>}]");
  auto named =
      verrs(jm({"a", jm({"snk", fn})}),
            jm({"a", jt({"`$NOF`", jm({"min", 1}),
                         jm({"sink", jt({"`$NOF`", jm({"min", 1}), "`$FUNCTION`", "`$NIL`"})}),
                         "`$NIL`"})}));
  CHECK(1 == named->size() && (*named)[0].is_string() &&
        std::string::npos != (*named)[0].as_string().find("found map: {snk:<function>}"));

  // A double is written as JSON.stringify writes it, in jsonify and in stringify.
  const std::pair<double, const char*> numbers[] = {
      {53.3498053, "53.3498053"},
      {-53.3498053, "-53.3498053"},
      {1234567.89, "1234567.89"},
      {1999.995, "1999.995"},
      {0.000123456789, "0.000123456789"},
      {1765432109876.5, "1765432109876.5"},
      {0.1234567890123456, "0.1234567890123456"},
      {0.30000000000000004, "0.30000000000000004"},
      {1e15, "1000000000000000"},
      {1e21, "1e+21"},
      {1.5e-7, "1.5e-7"},
      {0.000001, "0.000001"},
      {123e-20, "1.23e-18"},
      {4503599627370495.5, "4503599627370495.5"},
      {9007199254740993.0, "9007199254740992"},
      {1152921504606846976.0, "1152921504606847000"},
      {5e-324, "5e-324"},
      {2.2250738585072014e-308, "2.2250738585072014e-308"},
      {1.7976931348623157e308, "1.7976931348623157e+308"},
      {-1.7976931348623157e308, "-1.7976931348623157e+308"},
      // The nearest sixteen digits do not read back; the sixteen above do.
      {std::ldexp(1.0, -1017), "7.120236347223045e-307"},
      {-0.0, "0"},
      {std::nan(""), "null"},
      {HUGE_VAL, "null"},
      {-HUGE_VAL, "null"},
  };
  for (const auto& [num, text] : numbers) {
    if (jsonify(Value(num), 0) != text || stringify(Value(num)) != text) {
      std::cerr << "FAIL: " << text << " written " << jsonify(Value(num), 0) << "\n";
      ok = false;
    }
  }

  // A key and a path part are the whole part, whose value they keep.
  const std::pair<Value, const char*> keys[] = {
      {Value(static_cast<int64_t>(9007199254740993LL)), "9007199254740993"},
      {Value(1e19), "10000000000000000000"},
      {Value(-1e19), "-10000000000000000000"},
      {Value(1e21), "1e+21"},
      {Value(-2.5), "-3"},
      {Value(-0.0), "0"},
      {Value(HUGE_VAL), "Infinity"},
      {Value(std::nan("")), ""},
  };
  for (const auto& [num, text] : keys)
    CHECK(strkey(num) == text);
  CHECK(pathify(jt({"a", Value(1e19), Value(-2.5)})) == "a.10000000000000000000.-3");
  const Value ids = jt({keys[0].first, Value(static_cast<int64_t>(9007199254740992LL))});
  CHECK(jsonify(expand(condense(ids)), 0) == "[9007199254740993,9007199254740992]");

  const Value low = getprop(ids, 1), high = getprop(ids, 0);
  for (const Value& query : {high, jm({"`$GT`", low}), jt({"`$RANGE`", jm({"gt", low})})}) {
    const auto found = select(jt({jm({"id", low}), jm({"id", high})}), jm({"id", query}));
    CHECK(1 == found.size() && getprop(found[0], "id") == high);
  }
  CHECK(slice(high) == high);
  const Value least(static_cast<int64_t>(INT64_MIN));
  CHECK(slice(low, Value::undef(), least) == least);
  CHECK(slice(high, Value(0), Value(1e19)) == high);
  CHECK(size(validate(ids, jt({"`$UNIQUE`"}))) == 2);

  // A backtick and 8,000 digits is no injection, and is read in one pass. Other
  // ports take 64,000: std::regex recurses once per character, and at that
  // length overflows the stack in R_INJECTION_PARTIAL and R_META_PATH.
  {
    const std::string big = "`" + std::string(8000, '1');
    const auto start = std::chrono::steady_clock::now();
    CHECK(getprop(inject(jm({"a", big}), jm({})), Value("a")) == Value(big));
    CHECK(getprop(validate(jm({"a", big}), jm({"a", big})), Value("a")) == Value(big));
    CHECK(getprop(inject(jm({"a", big + "``"}), jm({})), Value("a")) == Value("`"));
    CHECK(std::chrono::steady_clock::now() - start < std::chrono::seconds(1));
  }

  std::cout << (ok ? "smoke OK" : "smoke FAILED") << "\n";
  return ok ? 0 : 1;
}
