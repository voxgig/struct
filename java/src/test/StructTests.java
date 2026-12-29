package voxgig.struct;

import com.google.gson.Gson;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

import java.io.IOException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.function.Supplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotSame;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

@SuppressWarnings({"unchecked", "rawtypes"})
class StructTests {
  private static final Gson GSON = new Gson();
  private static final Pattern CMD_REF = Pattern.compile("`(\\$[A-Z]+[0-9]*)`");
  private static Map<String, Object> walkSpec;
  private static Map<String, Object> mergeSpec;
  private static Map<String, Object> getpathSpec;
  private static Map<String, Object> injectSpec;
  private static Map<String, Object> transformSpec;
  private static Map<String, Object> eachSpec;
  private static Map<String, Object> packSpec;
  private static Map<String, Object> formatSpec;
  private static Map<String, Object> refSpec;
  private static Map<String, Object> validateSpec;
  private static Map<String, Object> validateExactSpec;
  private static Map<String, Object> validateInvalidSpec;
  private static Map<String, Object> validateSpecialSpec;
  private static Map<String, Object> selectSpec;
  private static Map<String, Object> sentinelsSpec;
  private static Map<String, Object> regexSpec;
  private static Map<String, Object> condenseSpec;

  private static Omni.Run run;

  @BeforeAll
  static void init() throws IOException {
    // The spec comes off the runner, not from a second loader.
    run = Omni.Run.of("struct");
    Map<String, Object> struct = (Map<String, Object>) run.spec;
    walkSpec = (Map<String, Object>) struct.get("walk");
    mergeSpec = (Map<String, Object>) struct.get("merge");
    getpathSpec = (Map<String, Object>) struct.get("getpath");
    injectSpec = (Map<String, Object>) struct.get("inject");
    transformSpec = (Map<String, Object>) struct.get("transform");
    eachSpec = (Map<String, Object>) transformSpec.get("each");
    packSpec = (Map<String, Object>) transformSpec.get("pack");
    formatSpec = (Map<String, Object>) transformSpec.get("format");
    refSpec = (Map<String, Object>) transformSpec.get("ref");
    validateSpec = (Map<String, Object>) struct.get("validate");
    validateExactSpec = (Map<String, Object>) validateSpec.get("exact");
    validateInvalidSpec = (Map<String, Object>) validateSpec.get("invalid");
    validateSpecialSpec = (Map<String, Object>) validateSpec.get("special");
    selectSpec = (Map<String, Object>) struct.get("select");
    sentinelsSpec = (Map<String, Object>) struct.get("sentinels");
    regexSpec = (Map<String, Object>) struct.get("regex");
    condenseSpec = (Map<String, Object>) struct.get("condense");
  }

  private static String slog(Object v) {
    if (v == null) {
      return "";
    }
    return Struct.stringify(v);
  }

  private static Object normalize(Object v) {
    // Treat the "no value" sentinel (UNDEF) and JSON null as equal, mirroring
    // canonical JS where `undefined == null`. The shared corpus uses null to
    // denote a "no value" result (e.g. getpath/inject of a null-valued slot,
    // which the Group A null-unification rule resolves to "no value").
    if (v == Struct.UNDEF || v == null) {
      return null;
    }
    if (v instanceof Number n) {
      double d = n.doubleValue();
      if (Math.floor(d) == d) {
        return (long) d;
      }
      return d;
    }
    if (v instanceof List<?> l) {
      List<Object> out = new ArrayList<>();
      for (Object n : l) {
        out.add(normalize(n));
      }
      return out;
    }
    if (v instanceof Map<?, ?> m) {
      Map<String, Object> out = new LinkedHashMap<>();
      for (Map.Entry<?, ?> e : m.entrySet()) {
        out.put(Objects.toString(e.getKey()), normalize(e.getValue()));
      }
      return out;
    }
    return v;
  }

  private static boolean equalNorm(Object a, Object b) {
    return Objects.equals(normalize(a), normalize(b));
  }

  // ---------------------------------------------------------------------------
  // NULLMARK convention (mirrors js/test/runner.js fixJSON + nullModifier).
  //
  // The shared corpus encodes "value is JSON null" by relying on the runner to
  // replace every JSON null with the sentinel string "__NULL__" before running
  // (flags.null=true), then a nullModifier callback swaps it back: a bare
  // "__NULL__" becomes a real null, and "__NULL__" embedded in a larger string
  // is rewritten to the literal text "null". This preserves the null-vs-absent
  // distinction across the cross-port fixJSON round-trip (e.g. injecting a
  // null-valued ref into a partial string renders "null", and exact-mode select
  // has a concrete value to compare instead of a "key missing" state).
  // ---------------------------------------------------------------------------
  private static final String NULLMARK = "__NULL__";

  /** Replace every JSON null in a cloned structure with the NULLMARK sentinel. */
  private static Object fixJSON(Object v) {
    if (v == null || v == Struct.UNDEF) {
      return NULLMARK;
    }
    if (v instanceof Map<?, ?> m) {
      Map<String, Object> out = new LinkedHashMap<>();
      for (Map.Entry<?, ?> e : m.entrySet()) {
        out.put(Objects.toString(e.getKey()), fixJSON(e.getValue()));
      }
      return out;
    }
    if (v instanceof List<?> l) {
      List<Object> out = new ArrayList<>(l.size());
      for (Object x : l) {
        out.add(fixJSON(x));
      }
      return out;
    }
    return v;
  }

  /** Modify callback: swap NULLMARK back to real null / literal "null" text. */
  private static final Struct.Modify NULL_MODIFIER =
      (val, key, parent, inj, store) -> {
        if (!(val instanceof String s)) {
          return;
        }
        Object repl;
        if (NULLMARK.equals(s)) {
          repl = null;
        } else if (s.contains(NULLMARK)) {
          repl = s.replace(NULLMARK, "null");
        } else {
          return;
        }
        if (parent instanceof Map<?, ?> m) {
          ((Map<String, Object>) m).put(Objects.toString(key), repl);
        } else if (parent instanceof List<?> l && key instanceof Number n) {
          ((List<Object>) l).set(n.intValue(), repl);
        }
      };

  private static String json(Object v) {
    try {
      return GSON.toJson(v == Struct.UNDEF ? "__UNDEF__" : v);
    } catch (Exception e) {
      return Objects.toString(v);
    }
  }

  private static void runSet(Map<String, Object> testspec, RunnerFn fn) {
    runSet(testspec, fn, (EntryFilter) null);
  }

  /** Run a group with an explicit `null` flag, as canonical does. */
  private static void runSet(Map<String, Object> testspec, RunnerFn fn, boolean nullFlag) {
    run.runsetnull(testspec, nullFlag, fn::apply);
  }

  private static void runSet(Map<String, Object> testspec, RunnerFn fn, EntryFilter filter) {
    // Delegates to omni. The loop that stood here dropped an entry four ways:
    // a per-call `filter`, a missing `in` OR `out`, and any `err` at all -
    // "these hand-rolled tests are happy-path only", it said, pointing at the
    // corpus scoreboard for the rest. That scoreboard had no assertion.
    //
    // 650 of 784 declared entries reached a subject through here.
    if (null != filter) {
      throw new IllegalArgumentException(
          "struct: entry filters are gone - omni runs every entry in a group");
    }
    run.runset(testspec, fn::apply);
  }

  private interface RunnerFn {
    Object apply(Object in);
  }

  private interface EntryFilter {
    boolean allow(Map<String, Object> entry);
  }

  /**
   * The validate groups, on the runner. The loop that stood here compared
   * entries itself, and its `err` branch string-matched messages through a
   * `canonicalErr` normaliser that quietly stripped trailing periods and
   * rewrote separators - so an error message could drift and still pass. omni
   * matches the corpus's `err` text as authored.
   */
  private static void runValidateSet(Map<String, Object> testspec, boolean useInj) {
    run.runsetnull(
        testspec,
        false,
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Map<String, Object> inj =
              useInj && m.get("inj") instanceof Map<?, ?> injm ? toStringObjectMap(injm) : null;
          return Struct.validate(m.get("data"), m.get("spec"), inj);
        });
  }

  private static Map<String, Object> toStringObjectMap(Map<?, ?> in) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<?, ?> e : in.entrySet()) {
      out.put(Objects.toString(e.getKey(), ""), e.getValue());
    }
    return out;
  }

  private static String canonicalErr(String err) {
    if (err == null) {
      return "";
    }
    String out = err;
    out = out.replaceAll("\\.$", "");
    out = out.replaceAll("\\. \\|", " |");
    return out.trim();
  }

  private static void collectCommands(Object node, Set<String> out) {
    if (node instanceof String s) {
      Matcher m = CMD_REF.matcher(s);
      while (m.find()) {
        out.add(m.group(1));
      }
      return;
    }
    if (node instanceof Map<?, ?> map) {
      for (Map.Entry<?, ?> e : map.entrySet()) {
        collectCommands(Objects.toString(e.getKey(), ""), out);
        collectCommands(e.getValue(), out);
      }
      return;
    }
    if (node instanceof List<?> list) {
      for (Object child : list) {
        collectCommands(child, out);
      }
    }
  }

  private static boolean isCopyEscapeOnlyCmdCase(Map<String, Object> entry) {
    Object inObj = entry.get("in");
    if (!(inObj instanceof Map<?, ?> inMap)) {
      return false;
    }
    Set<String> cmds = new LinkedHashSet<>();
    collectCommands(inMap.get("spec"), cmds);
    if (cmds.isEmpty()) {
      return false;
    }
    for (String c : cmds) {
      if (!"$BT".equals(c) && !"$DS".equals(c) && !"$COPY".equals(c) && !"$DELETE".equals(c)) {
        if (!c.startsWith("$MERGE")) {
          return false;
        }
      }
    }
    return true;
  }

  private static boolean isEachCopyKeyOnlyCase(Map<String, Object> entry) {
    Object inObj = entry.get("in");
    if (!(inObj instanceof Map<?, ?> inMap)) {
      return false;
    }
    Set<String> cmds = new LinkedHashSet<>();
    collectCommands(inMap.get("spec"), cmds);
    if (cmds.isEmpty()) {
      return false;
    }
    for (String c : cmds) {
      if (!"$COPY".equals(c) && !"$KEY".equals(c)) {
        return false;
      }
    }
    return true;
  }



  private static boolean containsDotAscend(Object node) {
    if (node instanceof String s) {
      return false;
    }
    if (node instanceof Map<?, ?> map) {
      for (Map.Entry<?, ?> e : map.entrySet()) {
        if (containsDotAscend(Objects.toString(e.getKey(), "")) || containsDotAscend(e.getValue())) {
          return true;
        }
      }
      return false;
    }
    if (node instanceof List<?> list) {
      for (Object item : list) {
        if (containsDotAscend(item)) {
          return true;
        }
      }
    }
    return false;
  }

  private static int intish(Object o) {
    if (o instanceof Number n) {
      return n.intValue();
    }
    throw new IllegalArgumentException("expected number, got " + o);
  }

  @Test
  void walkExists() {
    assertTrue(Struct.walk(Map.of(), (k, v, p, t) -> v) instanceof Map);
  }

  @Test
  void walkLog() {
    Map<String, Object> test = (Map<String, Object>) Struct.clone(walkSpec.get("log"));
    Map<String, Object> outMap = (Map<String, Object>) test.get("out");

    List<Object> logAfter = new ArrayList<>();
    Struct.WalkApply walklogAfter =
        (key, val, parent, path) -> {
          String ks = key == null ? "" : key;
          String entry =
              "k="
                  + Struct.stringify(ks)
                  + ", v="
                  + Struct.stringify(val)
                  + ", p="
                  + slog(parent)
                  + ", t="
                  + Struct.pathify(path);
          logAfter.add(entry);
          return val;
        };
    Struct.walk(test.get("in"), null, walklogAfter);
    assertEquals(outMap.get("after"), logAfter);

    List<Object> logBefore = new ArrayList<>();
    Struct.WalkApply walklogBefore =
        (key, val, parent, path) -> {
          String ks = key == null ? "" : key;
          String entry =
              "k="
                  + Struct.stringify(ks)
                  + ", v="
                  + Struct.stringify(val)
                  + ", p="
                  + slog(parent)
                  + ", t="
                  + Struct.pathify(path);
          logBefore.add(entry);
          return val;
        };
    Struct.walk(test.get("in"), walklogBefore);
    assertEquals(outMap.get("before"), logBefore);

    List<Object> logBoth = new ArrayList<>();
    Struct.WalkApply walklogBoth =
        (key, val, parent, path) -> {
          String ks = key == null ? "" : key;
          String entry =
              "k="
                  + Struct.stringify(ks)
                  + ", v="
                  + Struct.stringify(val)
                  + ", p="
                  + slog(parent)
                  + ", t="
                  + Struct.pathify(path);
          logBoth.add(entry);
          return val;
        };
    Struct.walk(test.get("in"), walklogBoth, walklogBoth);
    assertEquals(outMap.get("both"), logBoth);
  }

  @Test
  void walkBasic() {
    Struct.WalkApply walkpath =
        (key, val, parent, path) -> {
          if (val instanceof String s) {
            return s + "~" + String.join(".", path);
          }
          return val;
        };
    runSet((Map<String, Object>) walkSpec.get("basic"), in -> Struct.walk(in, walkpath));
  }

  @Test
  void walkDepth() {
    runSet(
        (Map<String, Object>) walkSpec.get("depth"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Object src = m.get("src");
          Object maxdepth = m.get("maxdepth");
          Object[] top = new Object[1];
          Object[] cur = new Object[1];
          Struct.WalkApply copy =
              (key, val, parent, path) -> {
                if (Struct.isnode(val)) {
                  Object child;
                  if (Struct.islist(val)) {
                    child = new ArrayList<Object>();
                  } else {
                    child = new LinkedHashMap<String, Object>();
                  }
                  if (key == null) {
                    top[0] = child;
                    cur[0] = child;
                  } else {
                    cur[0] = Struct.setprop(cur[0], key, child);
                    cur[0] = child;
                  }
                } else if (key != null) {
                  cur[0] = Struct.setprop(cur[0], key, val);
                }
                return val;
              };
          if (maxdepth == null) {
            Struct.walk(src, copy);
          } else {
            Struct.walk(src, copy, null, intish(maxdepth));
          }
          return top[0];
        },
        false);
  }

  @Test
  void walkCopy() {
    runSet(
        (Map<String, Object>) walkSpec.get("copy"),
        v -> {
          Object[] cur = new Object[33];
          String[] keys = new String[33];
          Struct.WalkApply walkcopy =
              (key, val, parent, path) -> {
                if (key == null) {
                  Arrays.fill(cur, null);
                  Arrays.fill(keys, null);
                  if (Struct.ismap(val)) {
                    cur[0] = new LinkedHashMap<String, Object>();
                  } else if (Struct.islist(val)) {
                    cur[0] = new ArrayList<Object>();
                  } else {
                    cur[0] = val;
                  }
                  return val;
                }
                Object node = val;
                int i = path.size();
                keys[i] = key;
                if (Struct.isnode(node)) {
                  if (Struct.ismap(node)) {
                    cur[i] = new LinkedHashMap<String, Object>();
                  } else {
                    cur[i] = new ArrayList<Object>();
                  }
                  node = cur[i];
                }
                cur[i - 1] = Struct.setprop(cur[i - 1], key, node);
                for (int j = i - 1; j > 0; j--) {
                  cur[j - 1] = Struct.setprop(cur[j - 1], keys[j], cur[j]);
                }
                return val;
              };
          Struct.walk(v, walkcopy);
          return cur[0];
        });
  }

  @Test
  void walkNull() {
    // The corpus runner turns nulls into markers, so it cannot see a list
    // slot that walk's write-back removes.
    List<Object> list = Struct.jt(null, 2, 3);
    Object out = Struct.walk(list, (k, v, p, t) -> v);
    assertEquals(Struct.jt(null, 2, 3), out);
    assertEquals(Struct.jt(null, 2, 3), list);
  }

  @Test
  void mergeExists() {
    assertTrue(Struct.merge(List.of()) == null);
  }

  @Test
  void mergeBasic() {
    Map<String, Object> test = (Map<String, Object>) mergeSpec.get("basic");
    Object got = Struct.merge(test.get("in"));
    assertEquals(normalize(test.get("out")), normalize(got));
  }

  @Test
  void mergeCases() {
    runSet((Map<String, Object>) mergeSpec.get("cases"), Struct::merge);
  }

  @Test
  void mergeArray() {
    runSet((Map<String, Object>) mergeSpec.get("array"), Struct::merge);
  }

  @Test
  void mergeIntegrity() {
    runSet((Map<String, Object>) mergeSpec.get("integrity"), Struct::merge);
  }

  @Test
  void mergeDepth() {
    runSet(
        (Map<String, Object>) mergeSpec.get("depth"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Object val = m.get("val");
          Object depth = m.get("depth");
          if (depth == null) {
            return Struct.merge(val);
          }
          return Struct.merge(val, intish(depth));
        });
  }

  @Test
  void mergeSpecial() {
    Supplier<Integer> f0 = () -> 11;
    Object result0 = Struct.merge(List.of(f0));
    assertEquals(11, ((Supplier<Integer>) result0).get());

    List<Object> withNull = new ArrayList<>();
    withNull.add(null);
    withNull.add(f0);
    Object result1 = Struct.merge(withNull);
    assertEquals(11, ((Supplier<Integer>) result1).get());

    Map<String, Object> m2 = new LinkedHashMap<>();
    m2.put("a", f0);
    Map<String, Object> result2 = (Map<String, Object>) Struct.merge(List.of(m2));
    assertEquals(11, ((Supplier<Integer>) result2.get("a")).get());

    List<Object> result3 = (List<Object>) Struct.merge(List.of(List.of(f0)));
    assertEquals(11, ((Supplier<Integer>) result3.get(0)).get());

    Map<String, Object> inner = new LinkedHashMap<>();
    inner.put("b", f0);
    Map<String, Object> outer = new LinkedHashMap<>();
    outer.put("a", inner);
    Map<String, Object> result4 = (Map<String, Object>) Struct.merge(List.of(outer));
    assertEquals(11, ((Supplier<Integer>) ((Map<?, ?>) result4.get("a")).get("b")).get());

    // A later element keeps its nulls: the corpus runner turns them into
    // markers, so it cannot see a list slot removed.
    List<Object> e0 = Struct.jt((Object) null);
    Map<String, Object> n0 = Struct.jm("a", Struct.jm("c", null), "d", null, "e", e0);
    Object out = Struct.merge(List.of(Struct.jm("a", Struct.jm("b", 1), "e", Struct.jt(2, 3)), n0));
    assertEquals(
        Struct.jm("a", Struct.jm("b", 1, "c", null), "e", Struct.jt(null, 3), "d", null), out);
    assertEquals(
        Struct.jm("a", Struct.jm("c", null), "d", null, "e", Struct.jt((Object) null)), n0);

    List<Object> l0 = Struct.jt(1, null, 3);
    out = Struct.merge(List.of(Struct.jt(7, 8, 9, 10), l0));
    assertEquals(Struct.jt(1, null, 3, 10), out);
    assertEquals(Struct.jt(1, null, 3), l0);

    List<Object> l1 = Struct.jt(null, 5);
    out = Struct.merge(List.of(Struct.jt(7, 8, 9), l1), 1);
    assertEquals(Struct.jt(null, 5, 9), out);
    assertEquals(Struct.jt(null, 5), l1);

    // At the depth limit a longer override still grows the output.
    Map<String, Object> g0 = Struct.jm("a", Struct.jt(7, 8));
    out = Struct.merge(List.of(Struct.jm("a", Struct.jt(1)), g0), 2);
    assertEquals(Struct.jm("a", Struct.jt(7, 8)), out);
    assertEquals(Struct.jm("a", Struct.jt(7, 8)), g0);

    List<Object> g1 = Struct.jt(6, 5);
    out = Struct.merge(List.of(Struct.jt(7), g1), 1);
    assertEquals(Struct.jt(6, 5), out);
    assertEquals(Struct.jt(6, 5), g1);

    List<Object> g2 = Struct.jt(null, null, null);
    out = Struct.merge(List.of(Struct.jt(1, 2), g2), 1);
    assertEquals(Struct.jt(null, null, null), out);
    assertEquals(Struct.jt(null, null, null), g2);
  }

  @Test
  void getpathExists() {
    assertEquals(1, Struct.getpath(Map.of("a", 1), "a"));
  }

  @Test
  void getpathBasic() {
    runSet(
        (Map<String, Object>) getpathSpec.get("basic"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.getpath(m.get("store"), m.get("path"));
        });
  }

  @Test
  void getpathRelative() {
    runSet(
        (Map<String, Object>) getpathSpec.get("relative"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Map<String, Object> inj = new LinkedHashMap<>();
          inj.put("dparent", m.get("dparent"));
          Object dpath = m.get("dpath");
          if (dpath instanceof String s && !s.isEmpty()) {
            inj.put("dpath", Arrays.asList(s.split("\\.", -1)));
          }
          return Struct.getpath(m.get("store"), m.get("path"), inj);
        });
  }

  @Test
  void getpathSpecial() {
    runSet(
        (Map<String, Object>) getpathSpec.get("special"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Object injObj = m.get("inj");
          if (injObj instanceof Map<?, ?> injMap) {
            Map<String, Object> inj = new LinkedHashMap<>();
            for (Map.Entry<?, ?> e : injMap.entrySet()) {
              inj.put(Objects.toString(e.getKey()), e.getValue());
            }
            return Struct.getpath(m.get("store"), m.get("path"), inj);
          }
          return Struct.getpath(m.get("store"), m.get("path"));
        });
  }

  @Test
  void getpathHandler() {
    runSet(
        (Map<String, Object>) getpathSpec.get("handler"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Map<String, Object> store = new LinkedHashMap<>();
          store.put(Struct.S_DTOP, m.get("store"));
          store.put("$FOO", (Supplier<String>) () -> "foo");
          Map<String, Object> inj = new LinkedHashMap<>();
          inj.put(
              "handler",
              (Struct.Injector)
                  (_inj, val, _ref, _store) -> {
                    if (val instanceof Supplier<?> s) {
                      return s.get();
                    }
                    return val;
                  });
          return Struct.getpath(store, m.get("path"), inj);
        });
  }

  @Test
  void condenseCondense() {
    runSet((Map<String, Object>) condenseSpec.get("condense"), Struct::condense, false);
  }

  @Test
  void condenseExpand() {
    runSet((Map<String, Object>) condenseSpec.get("expand"), Struct::expand, false);
  }

  @Test
  void condenseIscondensed() {
    runSet((Map<String, Object>) condenseSpec.get("iscondensed"), Struct::iscondensed, false);
  }

  // Properties the corpus shape cannot express: identity, sharing, laziness
  // and the immutability contract.

  @Test
  void condenseDeterministic() {
    Map<String, Object> src =
        Struct.jm("b", Struct.jm("m", "GET"), "a", Struct.jm("m", "GET"), "l", Struct.jt(1, "x", true));
    assertEquals(Struct.jsonify(Struct.condense(src)), Struct.jsonify(Struct.condense(src)));
    // Insertion order must not change the bytes: keys are stored by symbol id.
    Map<String, Object> reordered =
        Struct.jm("l", Struct.jt(1, "x", true), "a", Struct.jm("m", "GET"), "b", Struct.jm("m", "GET"));
    assertEquals(Struct.jsonify(Struct.condense(src)), Struct.jsonify(Struct.condense(reordered)));
  }

  @Test
  void condenseSharesIdenticalSubtrees() {
    Map<String, Object> one = Struct.condense(Struct.jm("x", Struct.jm("m", "GET", "p", "/1")));
    Map<String, Object> two = Struct.condense(
        Struct.jm("x", Struct.jm("m", "GET", "p", "/1"), "y", Struct.jm("m", "GET", "p", "/1")));
    // A second reference to an identical subtree adds no node.
    assertEquals(Struct.size(one.get("node")), Struct.size(two.get("node")));
    Map<String, Object> three = Struct.condense(
        Struct.jm("x", Struct.jm("m", "GET"), "y", Struct.jm("m", "PUT"), "z", Struct.jm("m", "POST")));
    assertTrue(Struct.size(three.get("node")) > Struct.size(two.get("node")));
  }

  @Test
  void condenseRoundTripsByValue() {
    Map<String, Object> src =
        Struct.jm("a", Struct.jm("b", Struct.jt(1, "x", true, null, Struct.jm())), "c", "z");
    assertEquals(src, Struct.expand(Struct.condense(src)));
  }

  @Test
  void condenseGetpathIsTransparent() {
    Map<String, Object> src = Struct.jm(
        "entity", Struct.jm("p", Struct.jm("op", Struct.jm("list", Struct.jm("method", "GET")))));
    Map<String, Object> c = Struct.condense(src);
    assertEquals(
        Struct.getpath(src, List.of("entity", "p", "op", "list")),
        Struct.getpath(c, List.of("entity", "p", "op", "list")));
    assertEquals("GET", Struct.getpath(c, List.of("entity", "p", "op", "list", "method")));
    assertSame(Struct.UNDEF, Struct.getpath(c, List.of("entity", "nope")));
  }

  @Test
  void condenseViewReadsWithoutMaterialising() {
    Map<String, Object> c = Struct.condense(
        Struct.jm("entity", Struct.jm("a", Struct.jm("v", 1), "b", Struct.jm("v", 2)), "other", 9));
    Struct.CondenseView v = Struct.condenseview(c);
    // keys() answers from the node and symbol tables alone.
    assertEquals(List.of("a", "b"), v.keys("entity"));
    assertEquals(2, v.at("entity").at("b").get("v"));
    assertTrue(v.has("entity.a"));
    assertFalse(v.has("entity.zz"));
    assertEquals(2, v.size());
  }

  @Test
  void condenseValueCopiesAndRefShares() {
    Map<String, Object> c = Struct.condense(Struct.jm("a", Struct.jm("m", "GET"), "b", Struct.jm("m", "GET")));
    Struct.CondenseView v = Struct.condenseview(c);
    // a and b share one node; get() must not let that be observable.
    Map<String, Object> x = (Map<String, Object>) v.get("a");
    Map<String, Object> y = (Map<String, Object>) v.get("b");
    assertEquals(x, y);
    assertNotSame(x, y);
    x.put("m", "MUTATED");
    assertEquals("GET", Struct.getprop(v.get("b"), "m"));
    // ref() is the opt-in escape hatch and does share.
    assertSame(v.at("a").ref(), v.at("a").ref());
  }

  @Test
  void condensePreservesProtoNamedKeysAndValues() {
    Map<String, Object> asValue = Struct.jm("x", "__proto__");
    assertEquals(asValue, Struct.expand(Struct.condense(asValue)));
    Map<String, Object> asKey = Struct.jm("__proto__", 1);
    assertEquals(
        "{\"__proto__\":1}", Struct.jsonify(Struct.expand(Struct.condense(asKey)), Map.of("indent", 0)));
  }

  @Test
  void condenseGetpathMatchesPlainOnNullAndOptions() {
    // Group A: a stored null reads as absent either way.
    Map<String, Object> nullval = Struct.jm("a", null);
    assertEquals(Struct.getpath(nullval, "a"), Struct.getpath(Struct.condense(nullval), "a"));
    assertSame(Struct.UNDEF, Struct.getpath(Struct.condense(nullval), "a"));
    // A base must not be ignored by the condensed fast path.
    Map<String, Object> store = Struct.jm("base", Struct.jm("x", 1));
    Map<String, Object> inj = Struct.jm("base", "base");
    assertEquals(Struct.getpath(store, "x", inj), Struct.getpath(Struct.condense(store), "x", inj));
    assertEquals(1, Struct.getpath(Struct.condense(store), "x", inj));
  }

  @Test
  void condenseListKeysAreCanonicalIntegers() {
    Map<String, Object> plain = Struct.jm("l", Struct.jt(10, 20));
    Map<String, Object> c = Struct.condense(plain);
    // A plain list read misses each of these, and condensing must not change
    // which value a path selects.
    for (String k : List.of("01", "1e0", " 1", "+1", "1.0", "-0")) {
      assertEquals(Struct.getpath(plain, List.of("l", k)), Struct.getpath(c, List.of("l", k)), "list key " + k);
    }
    assertEquals(20, Struct.getpath(c, List.of("l", "1")));
  }

  @Test
  void condenseSymbolsSortByCodePoint() {
    List<Object> sym = (List<Object>) Struct.condense(Struct.jm("a", "\uD800\uDC00", "b", "\uFFFF")).get("sym");
    assertTrue(
        sym.indexOf("\uFFFF") < sym.indexOf("\uD800\uDC00"),
        "symbol table is not in code-point order: " + sym);
  }

  @Test
  void condenseInvalidKeyMutationsStayNoOps() {
    // An invalid key is ignored, so a call that cannot write must not raise.
    Map<String, Object> c = Struct.condense(Struct.jm("a", 1));
    assertSame(c, Struct.delprop(c, Struct.UNDEF));
    assertSame(c, Struct.setprop(c, Struct.UNDEF, 1));
    // A call that could write still raises.
    assertImmutable(() -> Struct.delprop(c, "sym"));
  }

  @Test
  void condenseIsImmutable() {
    Map<String, Object> c = Struct.condense(Struct.jm("a", 1));
    assertImmutable(() -> Struct.setpath(c, "a", 2));
    assertImmutable(() -> Struct.setprop(c, "a", 2));
    assertImmutable(() -> Struct.delprop(c, "sym"));
    // The expanded copy is ordinary and mutable.
    Map<String, Object> e = (Map<String, Object>) Struct.expand(c);
    Struct.setpath(e, "a", 2);
    assertEquals(2, e.get("a"));
  }

  private static void assertImmutable(Executable call) {
    IllegalArgumentException err = assertThrows(IllegalArgumentException.class, call);
    assertTrue(err.getMessage().contains("immutable"), err.getMessage());
  }

  @Test
  void injectExists() {
    assertEquals(1L, normalize(Struct.inject("`a`", Map.of("a", 1))));
  }

  @Test
  void injectBasic() {
    Map<String, Object> test = (Map<String, Object>) injectSpec.get("basic");
    Map<String, Object> in = (Map<String, Object>) test.get("in");
    Object got = Struct.inject(in.get("val"), in.get("store"));
    assertTrue(equalNorm(test.get("out"), got));
  }

  @Test
  void injectString() {
    // On the runner, with the modifier canonical passes
    // (`struct.inject(vin.val, vin.store, {modify: nullModifier})`). The loop
    // that stood here did its own NULLMARK round-trip by hand.
    runSet(
        (Map<String, Object>) injectSpec.get("string"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Map<String, Object> opts = new LinkedHashMap<>();
          opts.put("modify", NULL_MODIFIER);
          return Struct.inject(m.get("val"), m.get("store"), opts);
        });
  }

  @Test
  void injectDeep() {
    runSet(
        (Map<String, Object>) injectSpec.get("deep"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Object val = m.containsKey("val") ? m.get("val") : null;
          Object store = m.containsKey("store") ? m.get("store") : null;
          return Struct.inject(val, store);
        });
  }

  @Test
  void injectUnclosedBacktickIsLinear() {
    String s = "`" + "1".repeat(64000);
    long start = System.nanoTime();
    assertEquals(s, ((Map) Struct.inject(new LinkedHashMap<>(Map.of("a", s)), new LinkedHashMap<>())).get("a"));
    assertEquals(s, ((Map) Struct.validate(new LinkedHashMap<>(Map.of("a", s)), new LinkedHashMap<>(Map.of("a", s)))).get("a"));
    assertEquals("`", ((Map) Struct.inject(new LinkedHashMap<>(Map.of("a", s + "``")), new LinkedHashMap<>())).get("a"));
    long ms = (System.nanoTime() - start) / 1_000_000;
    assertTrue(ms < 1000, ms + "ms");
  }

  @Test
  void transformExists() {
    assertEquals("A", Struct.transform(Map.of(), "A"));
  }

  @Test
  void transformBasic() {
    Map<String, Object> test = (Map<String, Object>) transformSpec.get("basic");
    Map<String, Object> in = (Map<String, Object>) test.get("in");
    Object got = Struct.transform(in.get("data"), in.get("spec"));
    assertTrue(equalNorm(test.get("out"), got));
  }

  @Test
  void transformPaths() {
    runSet(
        (Map<String, Object>) transformSpec.get("paths"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Object data = m.get("data");
          Object spec = m.get("spec");
          return Struct.transform(data, spec);
        });
  }


  @Test
  void transformCmdsAll() {
    runSet(
        (Map<String, Object>) transformSpec.get("cmds"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.transform(m.get("data"), m.get("spec"));
        });
  }




  @Test
  void transformEachAll() {
    runSet(
        eachSpec,
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.transform(m.get("data"), m.get("spec"));
        });
  }

  @Test
  void transformPackAll() {
    runSet(
        packSpec,
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.transform(m.get("data"), m.get("spec"));
        });
  }

  @Test
  void transformFormat() {
    runSet(
        formatSpec,
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.transform(m.get("data"), m.get("spec"));
        },
        false);
  }

  @Test
  void transformRef() {
    runSet(
        refSpec,
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.transform(m.get("data"), m.get("spec"));
        });
  }

  @Test
  void validateBasic() {
    runSet(
        (Map<String, Object>) validateSpec.get("basic"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          // NO `errs` collector. Canonical calls `struct.validate(data, spec)`
          // with two arguments, so a failure THROWS - which is what the
          // corpus's `err` entries assert on. Passing a collector made
          // validate accumulate instead, and every one of those entries was
          // skipped by the old loop ("happy-path only"), so nothing noticed.
          return Struct.validate(m.get("data"), m.get("spec"));
        },
        false);
  }

  @Test
  void validateChild() {
    runSet(
        (Map<String, Object>) validateSpec.get("child"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          // NO `errs` collector. Canonical calls `struct.validate(data, spec)`
          // with two arguments, so a failure THROWS - which is what the
          // corpus's `err` entries assert on. Passing a collector made
          // validate accumulate instead, and every one of those entries was
          // skipped by the old loop ("happy-path only"), so nothing noticed.
          return Struct.validate(m.get("data"), m.get("spec"));
        });
  }

  @Test
  void validateExact() {
    runSet(
        validateExactSpec,
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          // NO `errs` collector. Canonical calls `struct.validate(data, spec)`
          // with two arguments, so a failure THROWS - which is what the
          // corpus's `err` entries assert on. Passing a collector made
          // validate accumulate instead, and every one of those entries was
          // skipped by the old loop ("happy-path only"), so nothing noticed.
          return Struct.validate(m.get("data"), m.get("spec"));
        });
  }

  @Test
  void validateInvalid() {
    runValidateSet(validateInvalidSpec, false);
  }

  @Test
  void validateSpecial() {
    runValidateSet(validateSpecialSpec, true);
  }

  @Test
  void validateDirective() {
    runValidateSet((Map<String, Object>) validateSpec.get("directive"), false);
  }

  @Test
  void validateNof() {
    runValidateSet((Map<String, Object>) validateSpec.get("nof"), false);
  }

  @Test
  void validateAll() {
    runValidateSet((Map<String, Object>) validateSpec.get("all"), false);
  }

  @Test
  void validateLen() {
    runValidateSet((Map<String, Object>) validateSpec.get("len"), false);
  }

  @Test
  void validateRange() {
    runValidateSet((Map<String, Object>) validateSpec.get("range"), false);
  }

  @Test
  void validateLike() {
    runValidateSet((Map<String, Object>) validateSpec.get("like"), false);
  }

  @Test
  void validateRest() {
    runValidateSet((Map<String, Object>) validateSpec.get("rest"), false);
  }

  @Test
  void validateKeys() {
    runValidateSet((Map<String, Object>) validateSpec.get("keys"), false);
  }

  @Test
  void validateMatch() {
    runValidateSet((Map<String, Object>) validateSpec.get("match"), false);
  }

  @Test
  void validateContains() {
    runValidateSet((Map<String, Object>) validateSpec.get("contains"), false);
  }

  @Test
  void validateUnique() {
    runValidateSet((Map<String, Object>) validateSpec.get("unique"), false);
  }

  @Test
  void validateIf() {
    runValidateSet((Map<String, Object>) validateSpec.get("if"), false);
  }

  @Test
  void validateDefs() {
    runValidateSet((Map<String, Object>) validateSpec.get("defs"), false);
  }

  @Test
  void validateUnknown() {
    runValidateSet((Map<String, Object>) validateSpec.get("unknown"), false);
  }

  @Test
  void validateUnknownEdge() {
    // Only the unknown name is reported, and the data comes back as it is.
    List<Object> errs = new ArrayList<>();
    Map<String, Object> data = Struct.jm("a", "x");
    Object out =
        Struct.validate(
            data,
            Struct.jm("a", Struct.jt("`$ONE`", "`$STRING`", "`$NIL`")),
            Struct.jm("errs", errs));
    assertEquals(List.of("Unknown validator $ONE at field a.0."), errs);
    assertTrue(equalNorm(data, out));

    // A checker supplied in extra is defined, in any case.
    Struct.Injector even =
        (injObj, val, ref, store) -> {
          Struct.Injection inj = (Struct.Injection) injObj;
          Object n = Struct.getprop(inj.dparent, inj.key);
          if (0 != ((Number) n).longValue() % 2) {
            inj.errs.add(
                "Odd at "
                    + String.join(".", inj.path.subList(1, inj.path.size()))
                    + ": "
                    + Struct.stringify(n));
          }
          return n;
        };

    errs.clear();
    out =
        Struct.validate(
            Struct.jm("n", 2),
            Struct.jm("n", "`$EVEN`"),
            Struct.jm("extra", Struct.jm("$EVEN", even), "errs", errs));
    assertTrue(equalNorm(Struct.jm("n", 2), out));
    out =
        Struct.validate(
            Struct.jm("n", 3),
            Struct.jm("n", "`$even`"),
            Struct.jm("extra", Struct.jm("$even", even), "errs", errs));
    assertTrue(equalNorm(Struct.jm("n", 3), out));
    assertEquals(List.of("Odd at n: 3"), errs);

    // A null in extra takes a checker away.
    errs.clear();
    Struct.validate("x", "`$STRING`", Struct.jm("extra", Struct.jm("$STRING", null), "errs", errs));
    assertEquals(List.of("Unknown validator $STRING at field <root>."), errs);

    // A caller's own checker for a type name counts in a trial too.
    errs.clear();
    for (Object n : List.of(2, 3)) {
      Struct.validate(
          Struct.jm("n", n),
          Struct.jm("n", Struct.jt("`$NOF`", 1, "`$NUMBER`")),
          Struct.jm("extra", Struct.jm("$NUMBER", even), "errs", errs));
    }
    assertEquals(
        List.of("Expected field n to be exactly 1 of number, but found integer: 3."), errs);
  }

  @Test
  void validateChildOneErrorPerFailure() {
    for (Object spec :
        List.of(
            Struct.jm("x", Struct.jm("`$CHILD`", "`$NUMBER`")),
            Struct.jm("x", Struct.jt("`$CHILD`", "`$NUMBER`")))) {
      List<Object> errs = new ArrayList<>();
      Struct.validate(Struct.jm("x", 1), spec, Struct.jm("errs", errs));
      assertEquals(1, errs.size(), errs.toString());
    }

    List<Object> errs = new ArrayList<>();
    Struct.validate(1, Struct.jm("`$CHILD`", "`$NUMBER`"), Struct.jm("errs", errs));
    assertEquals(List.of("Expected map, but found integer: 1."), errs);
    errs.clear();
    Struct.validate(1, Struct.jt("`$CHILD`", "`$NUMBER`"), Struct.jm("errs", errs));
    assertEquals(List.of("Expected list, but found integer: 1."), errs);
  }

  @Test
  void validateNofIntegralDecimalCount() {
    // A count is the integer it holds, whatever the host number type.
    for (Object two : List.of(2, 2L, 2.0)) {
      assertEquals(1, Struct.validate(1, Struct.jt("`$NOF`", two, "`$NUMBER`", "`$INTEGER`")));
      Throwable err =
          assertThrows(
              Exception.class,
              () -> Struct.validate(1.5, Struct.jt("`$NOF`", two, "`$NUMBER`", "`$INTEGER`")));
      assertEquals("Expected exactly 2 of number, integer, but found decimal: 1.5.", err.getMessage());
    }

    for (Object range : List.of(Struct.jm("min", 1, "max", 2), Struct.jm("min", 1.0, "max", 2.0))) {
      assertEquals(1, Struct.validate(1, Struct.jt("`$NOF`", range, "`$NUMBER`", "`$INTEGER`")));
      Throwable err =
          assertThrows(
              Exception.class,
              () -> Struct.validate("x", Struct.jt("`$NOF`", range, "`$NUMBER`", "`$INTEGER`")));
      assertEquals("Expected 1 to 2 of number, integer, but found string: x.", err.getMessage());
    }
  }

  @Test
  void validateEdge() {
    List<String> errs = new ArrayList<>();
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("errs", errs);

    Struct.validate(Map.of("x", 1), Map.of("x", "`$INSTANCE`"), opts);
    assertEquals("Expected field x to be instance, but found integer: 1.", errs.get(0));

    errs.clear();
    Struct.validate(Map.of("x", Map.of()), Map.of("x", "`$INSTANCE`"), opts);
    assertEquals("Expected field x to be instance, but found map: {}.", errs.get(0));

    errs.clear();
    Struct.validate(Map.of("x", List.of()), Map.of("x", "`$INSTANCE`"), opts);
    assertEquals("Expected field x to be instance, but found list: [].", errs.get(0));

    class C {}
    errs.clear();
    Struct.validate(Map.of("x", new C()), Map.of("x", "`$INSTANCE`"), opts);
    assertEquals(0, errs.size());
  }

  @Test
  void validateCustom() {
    List<String> errs = new ArrayList<>();
    Map<String, Object> extra = new LinkedHashMap<>();
    extra.put(
        "$INTEGER",
        (Struct.Injector)
            (injObj, val, ref, store) -> {
              if (injObj instanceof Struct.Injection inj) {
                Object out = Struct.getprop(inj.dparent, inj.key);
                if (!(out instanceof Number n)
                    || Math.floor(n.doubleValue()) != n.doubleValue()) {
                  // Skip the synthetic $TOP wrapper key when rendering the path.
                  List<String> displayPath =
                      inj.path != null && !inj.path.isEmpty() && "$TOP".equals(inj.path.get(0))
                          ? inj.path.subList(1, inj.path.size())
                          : inj.path;
                  inj.errs.add(
                      "Not an integer at "
                          + String.join(".", displayPath)
                          + ": "
                          + out);
                  // Return the raw data value so the spec key is filled with it
                  // (matches old hand-rolled-validate "preserve on error" behaviour).
                }
                return out;
              }
              return null;
            });

    Map<String, Object> shape = Map.of("a", "`$INTEGER`");
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("extra", extra);
    opts.put("errs", errs);

    Object out = Struct.validate(Map.of("a", 1), shape, opts);
    assertTrue(equalNorm(Map.of("a", 1), out));
    assertEquals(0, errs.size());

    errs.clear();
    out = Struct.validate(Map.of("a", "A"), shape, opts);
    assertTrue(equalNorm(Map.of("a", "A"), out));
    assertEquals(List.of("Not an integer at a: A"), errs);
  }

  // Select: apply the NULLMARK fixup to obj, query, and the expected out (the
  // canonical runner does this with flags.null=true so a stored null encodes as
  // "__NULL__" and exact-match has a value to compare). Mirrors perl t/struct.t.
  /**
   * The select groups, on the runner. The loop that stood here dropped any
   * entry missing `in` or `out`, and every `err` entry outright, then did its
   * own NULLMARK fixup.
   */
  private static void runSelectSet(String section) {
    runSet(
        (Map<String, Object>) selectSpec.get(section),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.select(m.get("obj"), m.get("query"));
        });
  }

  @Test
  void selectBasic() {
    runSelectSet("basic");
  }

  @Test
  void selectOperators() {
    runSelectSet("operators");
  }

  @Test
  void selectEdge() {
    runSelectSet("edge");
  }

  @Test
  void selectAlts() {
    runSelectSet("alts");
  }

  @Test
  void selectNullkey() {
    runSet(
        (Map<String, Object>) selectSpec.get("nullkey"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.select(m.get("obj"), m.get("query"));
        },
        false);
  }

  // regex (parity floor: Go stdlib regexp — see design/REGEX_API.md)

  @Test
  void regexTest() {
    runSet(
        (Map<String, Object>) regexSpec.get("test"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.reTest((String) m.get("pattern"), (String) m.get("input"));
        });
  }

  @Test
  void regexFind() {
    runSet(
        (Map<String, Object>) regexSpec.get("find"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          String[] found = Struct.reFind((String) m.get("pattern"), (String) m.get("input"));
          return found == null ? null : new ArrayList<Object>(java.util.Arrays.asList(found));
        });
  }

  @Test
  void regexFindAll() {
    runSet(
        (Map<String, Object>) regexSpec.get("find_all"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          List<Object> out = new ArrayList<>();
          for (String[] row : Struct.reFindAll((String) m.get("pattern"), (String) m.get("input"))) {
            out.add(new ArrayList<Object>(java.util.Arrays.asList(row)));
          }
          return out;
        });
  }

  @Test
  void regexReplace() {
    runSet(
        (Map<String, Object>) regexSpec.get("replace"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.reReplace(
              (String) m.get("pattern"), (String) m.get("input"), (String) m.get("replacement"));
        });
  }

  @Test
  void regexEscape() {
    runSet(
        (Map<String, Object>) regexSpec.get("escape"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.reEscape((String) m.get("val"));
        });
  }

  @Test
  void transformEdgeApply() {
    List<Object> spec = new ArrayList<>();
    spec.add("`$APPLY`");
    spec.add((java.util.function.Function<Object, Object>) v -> 1 + ((Number) v).intValue());
    spec.add(1);
    assertEquals(2L, normalize(Struct.transform(new LinkedHashMap<>(), spec)));
  }

  // Drives the corpus group, as canonical does (javascript/test/struct.test.js
  // `transform-modify`). It used to hard-code this group's single entry, so a
  // change to it - or a second entry - would never have run here.
  @Test
  void transformModify() {
    runSet(
        (Map<String, Object>) transformSpec.get("modify"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          Map<String, Object> opts = new LinkedHashMap<>();
          opts.put(
              "modify",
              (Struct.Modify)
                  (val, key, parent, inj, store) -> {
                    if (key != null && parent instanceof Map<?, ?> p && val instanceof String s) {
                      ((Map<String, Object>) p).put(Objects.toString(key), "@" + s);
                    }
                  });
          return Struct.transform(m.get("data"), m.get("spec"), opts);
        });
  }

  @Test
  void transformExtra() {
    Map<String, Object> data = new LinkedHashMap<>();
    data.put("a", 1);
    Map<String, Object> spec = new LinkedHashMap<>();
    spec.put("x", "`a`");
    spec.put("b", "`$COPY`");
    spec.put("c", "`$UPPER`");

    Map<String, Object> extra = new LinkedHashMap<>();
    extra.put("b", 2);
    extra.put(
        "$UPPER",
        (Struct.Injector)
            (injObj, val, ref, store) -> {
              if (injObj instanceof Struct.Injection inj) {
                String last =
                    inj.path != null && !inj.path.isEmpty()
                        ? inj.path.get(inj.path.size() - 1)
                        : "";
                return last.toUpperCase();
              }
              return "";
            });
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("extra", extra);

    Object got = Struct.transform(data, spec, opts);
    assertTrue(equalNorm(Map.of("x", 1, "b", 2, "c", "C"), got));
  }

  @Test
  void transformFuncval() {
    java.util.function.Supplier<Integer> f0 = () -> 99;
    assertTrue(equalNorm(Map.of("x", 1), Struct.transform(Map.of(), Map.of("x", 1))));
    assertTrue(equalNorm(Map.of("x", f0), Struct.transform(Map.of(), Map.of("x", f0))));
    assertTrue(equalNorm(Map.of("x", 1), Struct.transform(Map.of("a", 1), Map.of("x", "`a`"))));
    Object got = Struct.transform(Map.of("f0", f0), Map.of("x", "`f0`"));
    assertEquals(99, ((java.util.function.Supplier<Integer>) ((Map<?, ?>) got).get("x")).get().intValue());
  }

  // ------------------------------------------------------------------
  // Groups this port had never bound
  // ------------------------------------------------------------------
  //
  // The six `sentinels` groups and `transform.apply` are in canonical's list
  // (javascript/test/struct.test.js) and were simply absent here. sentinels is
  // the set that pins how a NULL/UNDEF mark behaves as DATA rather than as a
  // runner convention - exactly the distinction this port's old runner could
  // not express, which is presumably why it was never wired.

  @Test
  void transformApply() {
    runSet(
        (Map<String, Object>) transformSpec.get("apply"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.transform(m.get("data"), m.get("spec"));
        });
  }

  @Test
  void sentinelsGetpropUnify() {
    runSet(
        (Map<String, Object>) sentinelsSpec.get("getprop_unify"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.getprop(m.get("val"), m.get("key"), m.get("alt"));
        },
        false);
  }

  @Test
  void sentinelsGetelemAbsent() {
    runSet(
        (Map<String, Object>) sentinelsSpec.get("getelem_absent"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.getelem(m.get("val"), m.get("key"), m.get("alt"));
        },
        false);
  }

  @Test
  void sentinelsHaskeyUnify() {
    runSet(
        (Map<String, Object>) sentinelsSpec.get("haskey_unify"),
        v -> {
          Map<String, Object> m = (Map<String, Object>) v;
          return Struct.haskey(m.get("val"), m.get("key"));
        },
        false);
  }

  @Test
  void sentinelsIsemptyUnify() {
    runSet((Map<String, Object>) sentinelsSpec.get("isempty_unify"), Struct::isempty, false);
  }

  @Test
  void sentinelsIsnodeUnify() {
    runSet((Map<String, Object>) sentinelsSpec.get("isnode_unify"), Struct::isnode, false);
  }

  @Test
  void sentinelsStringifyNull() {
    runSet((Map<String, Object>) sentinelsSpec.get("stringify_null"), Struct::stringify, false);
  }
}
