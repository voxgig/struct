/* Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE. */

// RUN: cd cs/tests && dotnet test
// RUN-SOME: cd cs/tests && dotnet test --filter "DisplayName~minor-isnode"

using Voxgig.Struct;
using Voxgig.Omni;
using Xunit;

namespace Voxgig.Struct.Tests;


public class StructTests
{
    private readonly Voxgig.Omni.Compat.Struct.StructRunPack _pack;
    private readonly Dictionary<string, object?> _spec;
    private readonly Dictionary<string, object?> _minor;

    public StructTests()
    {
        // One runner for the whole class. The spec comes back off it rather
        // than from a second loader, so the tests and the runner can never
        // disagree about what the corpus says.
        _pack  = Omni.MakeRunner(SDK.Test())("struct", null);
        _spec  = _pack.Spec as Dictionary<string, object?> ?? [];
        _minor = _spec["minor"] as Dictionary<string, object?> ?? [];
    }


    // ========================================================================
    // minor-exists: verify all expected functions exist
    // ========================================================================

    [Fact]
    public void MinorExists()
    {
        // Verify all expected functions resolve as delegates (callable).
        var checks = new (string name, Delegate fn)[]
        {
            ("isnode",    (Func<object?, bool>)   StructUtils.IsNode),
            ("ismap",     (Func<object?, bool>)   StructUtils.IsMap),
            ("islist",    (Func<object?, bool>)   StructUtils.IsList),
            ("iskey",     (Func<object?, bool>)   StructUtils.IsKey),
            ("isempty",   (Func<object?, bool>)   StructUtils.IsEmpty),
            ("isfunc",    (Func<object?, bool>)   StructUtils.IsFunc),
            ("size",      (Func<object?, int>)    StructUtils.Size),
            ("typify",    (Func<object?, int>)    StructUtils.Typify),
            ("typename",  (Func<int, string>)     StructUtils.TypeName),
            ("strkey",    (Func<object?, string?>) StructUtils.StrKey),
            ("keysof",    (Func<object?, List<string>>) StructUtils.KeysOf),
            ("haskey",    (Func<object?, object?, bool>) StructUtils.HasKey),
            ("getelem",   (Func<object?, object?, object?, object?>) StructUtils.GetElem),
            ("getprop",   (Func<object?, object?, object?, object?>) StructUtils.GetProp),
            ("setprop",   (Func<object?, object?, object?, object?>) StructUtils.SetProp),
            ("delprop",   (Func<object?, object?, object?>)          StructUtils.DelProp),
            ("clone",     (Func<object?, object?>)  StructUtils.Clone),
            ("escre",     (Func<string?, string>)   StructUtils.EscRe),
            ("escurl",    (Func<string?, string>)   StructUtils.EscUrl),
            ("stringify", (Func<object?, int?, string>) StructUtils.Stringify),
        };

        foreach (var (name, fn) in checks)
            Assert.True(fn != null, $"{name} should exist");
    }


    // ========================================================================
    // Minor utility tests (driven from test.json)
    // ========================================================================

    [Fact]
    public void MinorIsNode()
    {
        _pack.RunSet(_minor["isnode"], input =>
            StructUtils.IsNode(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorIsMap()
    {
        _pack.RunSet(_minor["ismap"], input =>
            StructUtils.IsMap(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorIsList()
    {
        _pack.RunSet(_minor["islist"], input =>
            StructUtils.IsList(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorIsKey()
    {
        _pack.RunSet(_minor["iskey"],
            input => StructUtils.IsKey(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorStrKey()
    {
        _pack.RunSet(_minor["strkey"],
            input => StructUtils.StrKey(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorIsEmpty()
    {
        _pack.RunSet(_minor["isempty"],
            input => StructUtils.IsEmpty(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorIsFunc()
    {
        _pack.RunSet(_minor["isfunc"],
            input => StructUtils.IsFunc(input), flags: Omni.Nulls);

        // Edge: actual delegates should be recognised.
        Func<object?> f0 = () => null;
        Assert.True(StructUtils.IsFunc(f0));
        Assert.True(StructUtils.IsFunc((Action)(() => { })));
    }

    [Fact]
    public void MinorClone()
    {
        _pack.RunSet(_minor["clone"],
            input => StructUtils.Clone(input), flags: Omni.NoNulls);

        // Edge: functions should be shallow-copied, not cloned.
        Func<object?> f0 = () => null;
        var src = new Dictionary<string, object?> { ["a"] = f0 };
        var cloned = StructUtils.Clone(src) as Dictionary<string, object?>;
        Assert.NotNull(cloned);
        Assert.Same(f0, cloned["a"]);
    }

    [Fact]
    public void MinorClonePlaceholder()
    {
        Func<object?> f0 = () => null;
        var src = new Dictionary<string, object?>
        {
            ["a"] = "`$REF:0`",
            ["b"] = "`$REF:9`",
            ["c"] = new List<object?> { "`$REF:0`", f0 },
            ["`$REF:0`"] = 1,
            ["f0"] = f0,
        };
        var cloned = StructUtils.Clone(src) as Dictionary<string, object?>;
        Assert.NotNull(cloned);
        Assert.Equal("`$REF:0`", cloned["a"]);
        Assert.Equal("`$REF:9`", cloned["b"]);
        Assert.Equal(1, cloned["`$REF:0`"]);
        Assert.Same(f0, cloned["f0"]);

        var list = cloned["c"] as List<object?>;
        Assert.NotNull(list);
        Assert.Equal("`$REF:0`", list[0]);
        Assert.Same(f0, list[1]);

        // No function beside it.
        var plain = StructUtils.Clone(new Dictionary<string, object?> { ["a"] = "`$REF:0`" });
        Assert.Equal("`$REF:0`", (plain as Dictionary<string, object?>)?["a"]);
    }

    [Fact]
    public void MinorEscRe()
    {
        _pack.RunSet(_minor["escre"],
            input => StructUtils.EscRe(input as string), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorEscUrl()
    {
        _pack.RunSet(_minor["escurl"],
            input => StructUtils.EscUrl(input as string), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorStringify()
    {
        _pack.RunSet(_minor["stringify"], input =>
        {
            var m = input as Dictionary<string, object?>;
            if (m == null) return StructUtils.Stringify(input);

            // Absent "val" key -> NONE (TS undefined) so Stringify returns "".
            // Present-but-null -> JSON null (Stringify returns "null").
            object? val = m.ContainsKey("val") ? m["val"] : StructUtils.NONE;
            if (val is string s && s == Omni.NULLMARK) val = null;

            if (m.TryGetValue("max", out object? maxObj) && maxObj != null)
                return StructUtils.Stringify(val, (int)Convert.ToInt64(maxObj));

            return StructUtils.Stringify(val);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void MinorPathify()
    {
        _pack.RunSet(_minor["pathify"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return StructUtils.Pathify(input);

                // Mirrors javascript/test/struct.test.js's minor-pathify, and
                // the two compensations there are not incidental.
                //
                // This group runs with null MARKED, and the runner marks nulls
                // inside `in` as well as inside `out` - so a real null authored
                // in a path arrives as the string "__NULL__", which `iskey`
                // accepts as an ordinary key (canonical's does too). Canonical
                // strips the resulting segment back out of the answer; so does
                // this. That is register 4.2's third channel defect showing
                // through, not a defect in this port.
                bool hasPath = m.ContainsKey("path");
                object? path = hasPath ? m["path"] : StructUtils.NONE;

                // A whole path that IS the mark means "no path" - canonical
                // passes undefined, which here is NONE.
                bool markedpath = path is string ps && ps == Omni.NULLMARK;
                if (markedpath) path = StructUtils.NONE;

                int from = 0;
                if (m.TryGetValue("from", out object? fv) && fv != null)
                    from = (int)Convert.ToInt64(fv);

                string pathstr = StructUtils.Pathify(path, from).Replace("__NULL__.", "");
                return markedpath ? pathstr.Replace(">", ":null>") : pathstr;
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void MinorItems()
    {
        _pack.RunSet(_minor["items"],
            input => StructUtils.Items(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorGetProp()
    {
        _pack.RunSet(_minor["getprop"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val = m.TryGetValue("val", out object? v) ? v : null;
                object? key = m.TryGetValue("key", out object? k) ? k : null;
                // Canonical's default alt is `undefined`, so the no-alt call
                // has to ask for NONE explicitly: `GetProp(val, key)` defaults
                // `alt` to null, which answers "null" where canonical answers
                // "undefined", and under `null: false` the corpus tells them
                // apart. It also omits `alt` only when the KEY is missing
                // (`undefined === vin.alt`), so an explicit `alt: null` is
                // passed through - unlike getelem below, which omits a null
                // alt too (`null == vin.alt`).
                if (m.TryGetValue("alt", out object? alt))
                    return StructUtils.GetProp(val, key, alt);
                return StructUtils.GetProp(val, key, StructUtils.NONE);
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorEdgeGetProp()
    {
        // String arrays.
        var strarr = new List<object?> { "a", "b", "c", "d", "e" };
        Assert.Equal("c", StructUtils.GetProp(strarr, 2));
        Assert.Equal("c", StructUtils.GetProp(strarr, "2"));
    }

    [Fact]
    public void MinorGetElem()
    {
        _pack.RunSet(_minor["getelem"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val = m.TryGetValue("val", out object? v) ? v : null;
                object? key = m.TryGetValue("key", out object? k) ? k : null;
                // Canonical's default alt is `undefined`; see MinorGetProp.
                if (m.TryGetValue("alt", out object? alt) && alt != null)
                    return StructUtils.GetElem(val, key, alt);
                return StructUtils.GetElem(val, key, StructUtils.NONE);
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorSetProp()
    {
        _pack.RunSet(_minor["setprop"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? parent = m.TryGetValue("parent", out object? pv) ? pv : null;
                object? key    = m.TryGetValue("key",    out object? kv) ? kv : null;
                object? val    = m.TryGetValue("val",    out object? vv) ? vv : null;
                return StructUtils.SetProp(parent, key, val);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void MinorEdgeSetProp()
    {
        var strarr0 = new List<object?> { "a", "b", "c", "d", "e" };
        var strarr1 = new List<object?> { "a", "b", "c", "d", "e" };
        Assert.True(Omni.DeepEqual(
            new List<object?> { "a", "b", "C", "d", "e" },
            StructUtils.SetProp(strarr0, 2, "C")));
        Assert.True(Omni.DeepEqual(
            new List<object?> { "a", "b", "CC", "d", "e" },
            StructUtils.SetProp(strarr1, "2", "CC")));
    }

    [Fact]
    public void MinorDelProp()
    {
        _pack.RunSet(_minor["delprop"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? parent = m.TryGetValue("parent", out object? pv) ? pv : null;
                object? key    = m.TryGetValue("key",    out object? kv) ? kv : null;
                return StructUtils.DelProp(parent, key);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void MinorKeysOf()
    {
        _pack.RunSet(_minor["keysof"],
            input => StructUtils.KeysOf(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorHasKey()
    {
        _pack.RunSet(_minor["haskey"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return false;
                object? val = m.TryGetValue("src", out object? v) ? v : null;
                object? key = m.TryGetValue("key", out object? k) ? k : null;
                return StructUtils.HasKey(val, key);
            }, flags: Omni.NoNulls);
    }


    // ========================================================================
    // Regex — parity floor: Go stdlib regexp (design/REGEX_API.md).

    private Dictionary<string, object?> RegexSpec =>
        _spec["regex"] as Dictionary<string, object?> ?? [];

    private static string RStr(object? input, string key)
    {
        var m = input as Dictionary<string, object?>;
        return m != null && m.TryGetValue(key, out object? v) && v is string s ? s : "";
    }

    [Fact]
    public void RegexTest()
    {
        _pack.RunSet(RegexSpec["test"],
            input => StructUtils.ReTest(RStr(input, "pattern"), RStr(input, "input")), flags: Omni.Nulls);
    }

    [Fact]
    public void RegexFind()
    {
        _pack.RunSet(RegexSpec["find"],
            input =>
            {
                var found = StructUtils.ReFind(RStr(input, "pattern"), RStr(input, "input"));
                return found == null ? null : new List<object?>(found);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void RegexFindAll()
    {
        _pack.RunSet(RegexSpec["find_all"],
            input =>
            {
                var outList = new List<object?>();
                foreach (var row in StructUtils.ReFindAll(RStr(input, "pattern"), RStr(input, "input")))
                {
                    outList.Add(new List<object?>(row));
                }
                return outList;
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void RegexReplace()
    {
        _pack.RunSet(RegexSpec["replace"],
            input => StructUtils.ReReplace(
                RStr(input, "pattern"), RStr(input, "input"), RStr(input, "replacement")), flags: Omni.Nulls);
    }

    [Fact]
    public void RegexEscape()
    {
        _pack.RunSet(RegexSpec["escape"],
            input => StructUtils.ReEscape(RStr(input, "val")), flags: Omni.Nulls);
    }

    // Sentinels — null / undefined unification across the readers.
    // (Group A: a stored JSON null counts as "no value".)
    // ========================================================================

    private Dictionary<string, object?> Sentinels =>
        _spec["sentinels"] as Dictionary<string, object?> ?? [];

    [Fact]
    public void SentinelsGetPropUnify()
    {
        _pack.RunSet(Sentinels["getprop_unify"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val = m.TryGetValue("val", out object? v) ? v : null;
                object? key = m.TryGetValue("key", out object? k) ? k : null;
                object? alt = m.TryGetValue("alt", out object? a) ? a : null;
                return StructUtils.GetProp(val, key, alt);
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void SentinelsGetElemAbsent()
    {
        _pack.RunSet(Sentinels["getelem_absent"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val = m.TryGetValue("val", out object? v) ? v : null;
                object? key = m.TryGetValue("key", out object? k) ? k : null;
                object? alt = m.TryGetValue("alt", out object? a) ? a : null;
                return StructUtils.GetElem(val, key, alt);
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void SentinelsHasKeyUnify()
    {
        _pack.RunSet(Sentinels["haskey_unify"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return false;
                object? val = m.TryGetValue("val", out object? v) ? v : null;
                object? key = m.TryGetValue("key", out object? k) ? k : null;
                return StructUtils.HasKey(val, key);
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void SentinelsIsEmptyUnify()
    {
        _pack.RunSet(Sentinels["isempty_unify"],
            input => StructUtils.IsEmpty(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void SentinelsIsNodeUnify()
    {
        _pack.RunSet(Sentinels["isnode_unify"],
            input => StructUtils.IsNode(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void SentinelsStringifyNull()
    {
        _pack.RunSet(Sentinels["stringify_null"],
            input => StructUtils.Stringify(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorStringifyEdge()
    {
        // Basic edge cases beyond what the JSON spec covers.
        Assert.Equal("1",      StructUtils.Stringify(1));
        Assert.Equal("true",   StructUtils.Stringify(true));
        Assert.Equal("hello",  StructUtils.Stringify("hello"));
        // Match TS: NONE (undefined) -> ""; JSON null -> "null".
        Assert.Equal(S_MT,     StructUtils.Stringify(StructUtils.NONE));
        Assert.Equal("null",   StructUtils.Stringify(null));

        Func<int> f = () => 1;
        Assert.Equal("<function>", StructUtils.Stringify(f));
        Assert.Equal("{a:<function>,b:1}",
            StructUtils.Stringify(new Dictionary<string, object?> { ["b"] = 1L, ["a"] = f }));
        Assert.Equal("[<function>,{c:<function>}]",
            StructUtils.Stringify(new List<object?> { f, new Dictionary<string, object?> { ["c"] = f } }));
        // jsonify does not print a function as data.
        Assert.DoesNotContain("<function>",
            StructUtils.Jsonify(new Dictionary<string, object?> { ["b"] = 1L, ["a"] = f }));
    }

    private const string S_MT = "";

    [Fact]
    public void MinorTypify()
    {
        _pack.RunSet(_minor["typify"],
            input => StructUtils.Typify(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorTypeName()
    {
        _pack.RunSet(_minor["typename"],
            input => StructUtils.TypeName((int)Convert.ToInt64(input)), flags: Omni.Nulls);
    }

    [Fact]
    public void MinorSize()
    {
        _pack.RunSet(_minor["size"],
            input => StructUtils.Size(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorSlice()
    {
        _pack.RunSet(_minor["slice"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return StructUtils.Slice(input);

                object? val   = m.TryGetValue("val",   out object? v) ? v : null;
                int? start = m.TryGetValue("start", out object? sv) && sv != null
                    ? (int?)Convert.ToInt32(sv) : null;
                int? end   = m.TryGetValue("end",   out object? ev) && ev != null
                    ? (int?)Convert.ToInt32(ev) : null;
                return StructUtils.Slice(val, start, end);
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorFlatten()
    {
        _pack.RunSet(_minor["flatten"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return StructUtils.Flatten(input as List<object?> ?? []);
                var val   = m.TryGetValue("val",   out object? v) ? v as List<object?> : null;
                int depth = m.TryGetValue("depth", out object? d) && d != null
                    ? (int)Convert.ToInt64(d) : 1;
                return StructUtils.Flatten(val ?? [], depth);
            }, flags: Omni.Nulls);
    }

    // Named filter predicates used in test.json.
    private static readonly Dictionary<string, Func<List<object?>, bool>> FilterChecks = new()
    {
        ["gt3"] = n => Omni.IsNum(n[1]) && Omni.ToNum(n[1]) > 3,
        ["lt3"] = n => Omni.IsNum(n[1]) && Omni.ToNum(n[1]) < 3,
    };

    [Fact]
    public void MinorFilter()
    {
        _pack.RunSet(_minor["filter"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val  = m.TryGetValue("val",   out object? v) ? v : null;
                string? chk  = m.TryGetValue("check", out object? c) ? c as string : null;
                if (chk != null && FilterChecks.TryGetValue(chk, out var check))
                    return StructUtils.Filter(val, check);
                return StructUtils.Filter(val, n => n[1] is string s && s.Length > 0);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void MinorPad()
    {
        _pack.RunSet(_minor["pad"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return StructUtils.Pad(input);
                object? str     = m.TryGetValue("val",    out object? sv) ? sv : null;
                object? padding = m.TryGetValue("pad",    out object? pv) ? pv : null;
                // spec uses "char" as key for the pad character
                object? padchar = m.TryGetValue("char",   out object? cv) ? cv
                    : m.TryGetValue("padchar", out object? cv2) ? cv2 : null;

                int pad = padding != null ? (int)Convert.ToInt64(padding) : 44;
                string? pc = padchar as string;
                return StructUtils.Pad(str, pad, pc);
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void MinorJoin()
    {
        _pack.RunSet(_minor["join"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return StructUtils.Join([input]);
                object? arr = m.TryGetValue("val", out object? av) ? av : null;
                object? sep = m.TryGetValue("sep", out object? sv) ? sv : null;
                bool url = m.TryGetValue("url", out object? uv) && uv is bool b && b;
                return StructUtils.Join(arr as List<object?> ?? [], sep as string, url);
            }, flags: Omni.NoNulls);
    }

    // ========================================================================
    // Walk tests
    // ========================================================================

    [Fact]
    public void WalkBasic()
    {
        // subject: Walk(val, walkpath) where walkpath appends "~path.join('.')"
        WalkApply walkpath = (key, val, parent, path) =>
        {
            if (val is string s)
                return s + "~" + string.Join(".", path.Cast<string>());
            return val;
        };

        _pack.RunSet(_spec["walk"] is Dictionary<string, object?> ws ? ws["basic"] : null,
            input => StructUtils.Walk(input, walkpath), flags: Omni.Nulls);
    }

    [Fact]
    public void WalkLog()
    {
        var walkSpec = _spec["walk"] as Dictionary<string, object?>;
        var logSpec  = walkSpec?["log"] as Dictionary<string, object?>;
        if (logSpec == null) return;

        var testIn  = StructUtils.Clone(logSpec["in"]);
        var outSpec = logSpec["out"] as Dictionary<string, object?>;

        WalkApply makeWalkLog(List<object?> log)
        {
            // TS Stringify(undefined)="" but Stringify(null)="null". The C#
            // walk passes null at root for both key and parent — render those
            // as empty string to match the corpus log format ("p=", "k=").
            string Render(object? v) =>
                v == null ? "" : StructUtils.Stringify(v);

            return (key, val, parent, path) =>
            {
                string ks = key is string sk ? sk : "";
                string entry =
                    "k=" + StructUtils.Stringify(ks) +
                    ", v=" + Render(val) +
                    ", p=" + Render(parent) +
                    ", t=" + StructUtils.Pathify(path);
                log.Add(entry);
                return val;
            };
        }

        // Test after (post-order).
        var logAfter = new List<object?>();
        StructUtils.Walk(testIn, null, makeWalkLog(logAfter));
        Assert.True(Omni.DeepEqual(outSpec?["after"], logAfter),
            $"walk-log after:\n  got:  {StructUtils.Stringify(logAfter)}\n  want: {StructUtils.Stringify(outSpec?["after"])}");

        // Test before (pre-order).
        var logBefore = new List<object?>();
        StructUtils.Walk(testIn, makeWalkLog(logBefore));
        Assert.True(Omni.DeepEqual(outSpec?["before"], logBefore),
            $"walk-log before:\n  got:  {StructUtils.Stringify(logBefore)}\n  want: {StructUtils.Stringify(outSpec?["before"])}");

        // Test both.
        var logBoth = new List<object?>();
        var bothCb = makeWalkLog(logBoth);
        StructUtils.Walk(testIn, bothCb, bothCb);
        Assert.True(Omni.DeepEqual(outSpec?["both"], logBoth),
            $"walk-log both:\n  got:  {StructUtils.Stringify(logBoth)}\n  want: {StructUtils.Stringify(outSpec?["both"])}");
    }

    [Fact]
    public void WalkDepth()
    {
        var walkSpec = _spec["walk"] as Dictionary<string, object?>;
        _pack.RunSet(walkSpec?["depth"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;

                object? src = m.TryGetValue("src", out object? sv) ? sv : null;
                int? md = m.TryGetValue("maxdepth", out object? dv) && dv != null
                    ? (int?)Convert.ToInt32(dv) : null;

                // Build a copy using a single current-node pointer (matches Go walk-depth test).
                object? top = null;
                object? cur = null;

                WalkApply copy = (key, val, parent, path) =>
                {
                    if (StructUtils.IsNode(val))
                    {
                        object? child = StructUtils.IsList(val)
                            ? (object?)new List<object?>()
                            : new Dictionary<string, object?>();
                        if (key == null) { top = child; cur = child; }
                        else { StructUtils.SetProp(cur, key, child); cur = child; }
                    }
                    else if (key != null)
                        StructUtils.SetProp(cur, key, val);
                    return val;
                };

                StructUtils.Walk(src, copy, null, md);
                return top;
            }, flags: Omni.NoNulls);
    }

    [Fact]
    public void WalkCopy()
    {
        var walkSpec = _spec["walk"] as Dictionary<string, object?>;
        _pack.RunSet(walkSpec?["copy"],
            input =>
            {
                var cur = new object?[MAXDEPTH + 1];

                WalkApply walkcopy = (key, val, parent, path) =>
                {
                    if (key == null) // root
                    {
                        cur[0] = StructUtils.IsMap(val)
                            ? (object?)new Dictionary<string, object?>()
                            : StructUtils.IsList(val)
                                ? new List<object?>()
                                : val;
                        return val;
                    }

                    int i = path.Count;
                    object? v = val;

                    if (StructUtils.IsNode(val))
                    {
                        cur[i] = StructUtils.IsMap(val)
                            ? (object?)new Dictionary<string, object?>()
                            : new List<object?>();
                        v = cur[i];
                    }

                    cur[i - 1] = StructUtils.SetProp(cur[i - 1], key, v) ?? cur[i - 1];
                    return val;
                };

                StructUtils.Walk(input, walkcopy);
                return cur[0];
            }, flags: Omni.Nulls);
    }

    private const int MAXDEPTH = StructUtils.MAXDEPTH;


    // ========================================================================
    // Merge tests
    // ========================================================================

    [Fact]
    public void MergeBasic()
    {
        var mergeSpec = _spec["merge"] as Dictionary<string, object?>;
        var basic = mergeSpec?["basic"] as Dictionary<string, object?>;
        if (basic == null) return;

        object? result = StructUtils.Merge(basic["in"]);
        Assert.True(Omni.DeepEqual(basic["out"], result),
            $"merge-basic: expected {StructUtils.Stringify(basic["out"])} but got {StructUtils.Stringify(result)}");
    }

    [Fact]
    public void MergeCases()
    {
        var mergeSpec = _spec["merge"] as Dictionary<string, object?>;
        _pack.RunSet(mergeSpec?["cases"],
            input => StructUtils.Merge(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MergeArray()
    {
        var mergeSpec = _spec["merge"] as Dictionary<string, object?>;
        _pack.RunSet(mergeSpec?["array"],
            input => StructUtils.Merge(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MergeIntegrity()
    {
        var mergeSpec = _spec["merge"] as Dictionary<string, object?>;
        _pack.RunSet(mergeSpec?["integrity"],
            input => StructUtils.Merge(input), flags: Omni.Nulls);
    }

    [Fact]
    public void MergeDepth()
    {
        var mergeSpec = _spec["merge"] as Dictionary<string, object?>;
        _pack.RunSet(mergeSpec?["depth"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return StructUtils.Merge(input);

                object? val = m.TryGetValue("val", out object? v) ? v : null;
                int? depth = m.TryGetValue("depth", out object? d) && d != null
                    ? (int?)Convert.ToInt32(d) : null;
                return StructUtils.Merge(val, depth);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void MergeSpecial()
    {
        // Functions should survive merge as shallow copies.
        Func<int> f0 = () => 11;

        var r0 = StructUtils.Merge(new List<object?> { f0 }) as Func<int>;
        Assert.NotNull(r0);
        Assert.Equal(f0(), r0!());

        var r1 = StructUtils.Merge(new List<object?> { null, f0 }) as Func<int>;
        Assert.NotNull(r1);
        Assert.Equal(f0(), r1!());

        var r2 = StructUtils.Merge(new List<object?> {
            new Dictionary<string, object?> { ["a"] = f0 }
        }) as Dictionary<string, object?>;
        Assert.NotNull(r2);
        var fr2 = r2!["a"] as Func<int>;
        Assert.NotNull(fr2);
        Assert.Equal(f0(), fr2!());
    }

    [Fact]
    public void MinorSetPath()
    {
        _pack.RunSet(_minor["setpath"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? store = m.TryGetValue("store", out object? sv) ? sv : null;
                object? path  = m.TryGetValue("path",  out object? pv) ? pv : null;
                object? val   = m.TryGetValue("val",   out object? vv) ? vv : null;
                return StructUtils.SetPath(store, path, val);
            }, flags: Omni.NoNulls);
    }


    // ========================================================================
    // GetPath tests
    // ========================================================================

    // ========================================================================
    // Inject tests
    // ========================================================================

    [Fact]
    public void InjectExists()
    {
        Delegate fn = (Func<object?, object?, InjectState?, object?>)StructUtils.Inject;
        Assert.NotNull(fn);
    }

    [Fact]
    public void InjectBasic()
    {
        var injectSpec = _spec["inject"] as Dictionary<string, object?>;
        var basic = injectSpec?["basic"] as Dictionary<string, object?>;
        if (basic == null) return;

        var inVal = basic["in"] as Dictionary<string, object?>;
        if (inVal == null) return;
        object? val   = inVal.TryGetValue("val",   out object? v) ? v : null;
        object? store = inVal.TryGetValue("store", out object? s) ? s : null;
        object? expected = basic["out"];

        object? result = StructUtils.Inject(val, store);
        Assert.True(Omni.DeepEqual(expected, result),
            $"inject-basic: expected {StructUtils.Stringify(expected)} but got {StructUtils.Stringify(result)}");
    }

    [Fact]
    public void InjectString()
    {
        var injectSpec = _spec["inject"] as Dictionary<string, object?>;
        _pack.RunSet(injectSpec?["string"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val   = m.TryGetValue("val",   out object? v) ? v : null;
                object? store = m.TryGetValue("store", out object? s) ? s : null;

                // WITH the modifier. Canonical passes `nullModifier` here and
                // this port passed nothing, so the modify hook had never once
                // run - the same gap php's swap found, where a no-op modifier
                // was passed instead of none at all.
                return StructUtils.Inject(val, store,
                    new InjectState { ModifyFn = Omni.NullModifier });
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void InjectDeep()
    {
        var injectSpec = _spec["inject"] as Dictionary<string, object?>;
        _pack.RunSet(injectSpec?["deep"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val   = m.TryGetValue("val",   out object? v) ? v : null;
                object? store = m.TryGetValue("store", out object? s) ? s : null;
                return StructUtils.Inject(val, store);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void InjectUnclosedBacktickIsLinear()
    {
        string s = "`" + new string('1', 64000);
        var watch = System.Diagnostics.Stopwatch.StartNew();
        var injected = StructUtils.Inject(new Dictionary<string, object?> { ["a"] = s }, new Dictionary<string, object?>());
        Assert.Equal(s, (injected as Dictionary<string, object?>)?["a"]);
        var valid = StructUtils.Validate(new Dictionary<string, object?> { ["a"] = s }, new Dictionary<string, object?> { ["a"] = s });
        Assert.Equal(s, (valid as Dictionary<string, object?>)?["a"]);
        var stray = StructUtils.Inject(new Dictionary<string, object?> { ["a"] = s + "``" }, new Dictionary<string, object?>());
        Assert.Equal("`", (stray as Dictionary<string, object?>)?["a"]);
        Assert.True(watch.ElapsedMilliseconds < 1000, watch.ElapsedMilliseconds + "ms");
    }

    [Fact]
    public void InjectFullExcludesFinalNewline()
    {
        var res = StructUtils.Inject(new Dictionary<string, object?> { ["x"] = "`a`\n" }, new Dictionary<string, object?> { ["a"] = 1L });
        Assert.Equal("1\n", (res as Dictionary<string, object?>)?["x"]);
    }


    // ========================================================================
    // Transform tests
    // ========================================================================

    [Fact]
    public void TransformExists()
    {
        Delegate fn = (Func<object?, object?, InjectState?, object?>)StructUtils.Transform;
        Assert.NotNull(fn);
    }

    [Fact]
    public void TransformBasic()
    {
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        var basic = tSpec?["basic"] as Dictionary<string, object?>;
        if (basic == null) return;

        var inVal    = basic["in"] as Dictionary<string, object?>;
        if (inVal == null) return;
        object? data = inVal.TryGetValue("data", out object? d) ? d : null;
        object? spec = inVal.TryGetValue("spec", out object? s) ? s : null;
        object? expected = basic["out"];

        object? result = StructUtils.Transform(data, spec);
        Assert.True(Omni.DeepEqual(expected, result),
            $"transform-basic: expected {StructUtils.Stringify(expected)} " +
            $"but got {StructUtils.Stringify(result)}");
    }

    [Fact]
    public void TransformPaths()
    {
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        _pack.RunSet(tSpec?["paths"], input =>
        {
            var m = input as Dictionary<string, object?>;
            if (m == null) return null;
            object? data = m.TryGetValue("data", out object? d) ? d : null;
            object? spec = m.TryGetValue("spec", out object? s) ? s : null;
            return StructUtils.Transform(data, spec);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void TransformCmds()
    {
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        _pack.RunSet(tSpec?["cmds"], input =>
        {
            var m = input as Dictionary<string, object?>;
            if (m == null) return null;
            object? data = m.TryGetValue("data", out object? d) ? d : null;
            object? spec = m.TryGetValue("spec", out object? s) ? s : null;
            return StructUtils.Transform(data, spec);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void TransformEach()
    {
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        _pack.RunSet(tSpec?["each"], input =>
        {
            var m = input as Dictionary<string, object?>;
            if (m == null) return null;
            object? data = m.TryGetValue("data", out object? d) ? d : null;
            object? spec = m.TryGetValue("spec", out object? s) ? s : null;
            return StructUtils.Transform(data, spec);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void TransformPack()
    {
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        _pack.RunSet(tSpec?["pack"], input =>
        {
            var m = input as Dictionary<string, object?>;
            if (m == null) return null;
            object? data = m.TryGetValue("data", out object? d) ? d : null;
            object? spec = m.TryGetValue("spec", out object? s) ? s : null;
            return StructUtils.Transform(data, spec);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void TransformRef()
    {
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        _pack.RunSet(tSpec?["ref"], input =>
        {
            var m = input as Dictionary<string, object?>;
            if (m == null) return null;
            object? data = m.TryGetValue("data", out object? d) ? d : null;
            object? spec = m.TryGetValue("spec", out object? s) ? s : null;
            return StructUtils.Transform(data, spec);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void TransformFormat()
    {
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        _pack.RunSet(tSpec?["format"], input =>
        {
            var m = input as Dictionary<string, object?>;
            if (m == null) return null;
            object? data = m.TryGetValue("data", out object? d) ? d : null;
            object? spec = m.TryGetValue("spec", out object? s) ? s : null;
            return StructUtils.Transform(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void TransformFormatNumberCulture()
    {
        static object? Fmt(string name, object? v) =>
            (StructUtils.Transform(null, new Dictionary<string, object?>
            {
                ["x"] = new List<object?> { "`$FORMAT`", name, v },
            }) as Dictionary<string, object?>)?["x"];

        var saved = System.Globalization.CultureInfo.CurrentCulture;
        try
        {
            foreach (var culture in new[] { "de-DE", "en-US" })
            {
                System.Globalization.CultureInfo.CurrentCulture =
                    new System.Globalization.CultureInfo(culture);
                Assert.Equal((object)1.5, Fmt("number", "1.5"));
                Assert.Equal((object)(-2500.25), Fmt("number", " -2.50025e3 "));
                Assert.Equal((object)1L, Fmt("integer", "1.5"));
                Assert.Equal((object)0, Fmt("number", "1,5"));
                Assert.Equal((object)0L, Fmt("integer", "1,5"));
            }
        }
        finally
        {
            System.Globalization.CultureInfo.CurrentCulture = saved;
        }
    }

    [Fact]
    public void NumberTextCulture()
    {
        static object? Fmt(string name, object? v) =>
            (StructUtils.Transform(null, StructUtils.Jm("x", StructUtils.Jt("`$FORMAT`", name, v)))
                as Dictionary<string, object?>)?["x"];

        static string Pack(string key) =>
            StructUtils.Jsonify(StructUtils.Transform(
                StructUtils.Jm("x", StructUtils.Jt(
                    StructUtils.Jm("k", 2.5, "y", 1L),
                    StructUtils.Jm("k", -3L, "y", 2L))),
                StructUtils.Jm("z", StructUtils.Jm("`$PACK`", StructUtils.Jt(
                    "x", StructUtils.Jm("`$KEY`", key, "y", "`$COPY`"))))), 0);

        static int Found(object? val, string op, object? term) =>
            StructUtils.Select(
                StructUtils.Jt(StructUtils.Jm("a", val)),
                StructUtils.Jm("a", StructUtils.Jm(op, term))).Count;

        var saved = System.Globalization.CultureInfo.CurrentCulture;
        try
        {
            // German and Swedish write 2,5, and Swedish a minus sign that is no hyphen.
            foreach (var culture in new[] { "de-DE", "sv-SE", "en-US" })
            {
                System.Globalization.CultureInfo.CurrentCulture =
                    new System.Globalization.CultureInfo(culture);
                Assert.Equal("en-US" == culture ? "2.5" : "2,5", 2.5.ToString());

                Assert.Equal((object)"2.5", Fmt("string", 2.5));
                Assert.Equal((object)"-2.5", Fmt("upper", -2.5));
                Assert.Equal((object)"1000000000000000", Fmt("lower", 1e15));
                Assert.Equal((object)"2.5/-3", Fmt("concat", StructUtils.Jt(2.5, "/", -3L)));

                const string packed = "{\"z\":{\"-3\":{\"y\":2},\"2.5\":{\"y\":1}}}";
                Assert.Equal(packed, Pack("k"));
                Assert.Equal(packed, Pack("`k`"));

                Assert.Equal(1, Found(2.5m, "`$LT`", 10L));
                Assert.Equal(1, Found(2.5, "`$LIKE`", 2.5));
            }
        }
        finally
        {
            System.Globalization.CultureInfo.CurrentCulture = saved;
        }
    }

    [Fact]
    public void TransformModify()
    {
        // Was hand-rolled: it reached into `set[0]` and returned early - silently
        // passing - on four separate conditions, so it tested one entry at best
        // and nothing at all if the corpus shifted. Now it drives the group,
        // with canonical's modifier (javascript/test/struct.test.js).
        var tSpec = _spec["transform"] as Dictionary<string, object?>;
        _pack.RunSet(tSpec?["modify"], input =>
        {
            var m = input as Dictionary<string, object?>;
            object? data = m?.GetValueOrDefault("data");
            object? spec = m?.GetValueOrDefault("spec");

            Modify prefix = (val, key, parent, inj, store) =>
            {
                if (null != key && null != parent && val is string text)
                {
                    StructUtils.SetProp(parent, key, "@" + text);
                }
                return val;
            };

            return StructUtils.Transform(data, spec, new InjectState { ModifyFn = prefix });
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void GetpathExists()
    {
        Delegate fn = (Func<object?, object?, object?, InjectState?, object?>)StructUtils.GetPath;
        Assert.NotNull(fn);
    }

    [Fact]
    public void GetpathBasic()
    {
        var getpathSpec = _spec["getpath"] as Dictionary<string, object?>;
        _pack.RunSet(getpathSpec?["basic"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? path  = m.TryGetValue("path",  out object? pv) ? pv : null;
                object? store = m.TryGetValue("store", out object? sv) ? sv : null;
                return StructUtils.GetPath(store, path);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void GetpathRelative()
    {
        var getpathSpec = _spec["getpath"] as Dictionary<string, object?>;
        _pack.RunSet(getpathSpec?["relative"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? path    = m.TryGetValue("path",    out object? pv) ? pv : null;
                object? store   = m.TryGetValue("store",   out object? sv) ? sv : null;
                object? dparent = m.TryGetValue("dparent", out object? dv) ? dv : null;

                var state = new InjectState { DParent = dparent };

                if (m.TryGetValue("dpath", out object? dpv) && dpv is string dpathStr && dpathStr.Length > 0)
                    state.DPath = dpathStr.Split('.').Cast<object?>().ToList();

                return StructUtils.GetPath(store, path, null, state);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void GetpathSpecial()
    {
        var getpathSpec = _spec["getpath"] as Dictionary<string, object?>;
        _pack.RunSet(getpathSpec?["special"],
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? path  = m.TryGetValue("path",  out object? pv) ? pv : null;
                object? store = m.TryGetValue("store", out object? sv) ? sv : null;

                InjectState? state = null;
                if (m.TryGetValue("inj", out object? injv) && injv is Dictionary<string, object?> injMap)
                {
                    state = new InjectState();
                    if (injMap.TryGetValue("key", out object? kv) && kv != null)
                        state.Key = StructUtils.Stringify(kv);
                    if (injMap.TryGetValue("meta", out object? mv) && mv is Dictionary<string, object?> metaMap)
                        state.Meta = metaMap;
                }

                return StructUtils.GetPath(store, path, null, state);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void GetpathHandler()
    {
        var getpathSpec = _spec["getpath"] as Dictionary<string, object?>;
        var handlerSpec = getpathSpec?["handler"] as Dictionary<string, object?>;
        if (handlerSpec == null) return;

        // Handler that turns any ref lookup into "<ref>" (e.g. "$FOO" → "foo").
        var refMap = new Dictionary<string, object?> { ["$FOO"] = "foo" };

        var state = new InjectState
        {
            Handler = (inj, val, refStr, st) =>
                refStr != null && refMap.TryGetValue(refStr, out object? mapped) ? mapped : val,
        };

        _pack.RunSet(handlerSpec,
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? path  = m.TryGetValue("path",  out object? pv) ? pv : null;
                object? store = m.TryGetValue("store", out object? sv) ? sv : null;
                return StructUtils.GetPath(store, path, null, state);
            }, flags: Omni.Nulls);
    }

    // ── minor.jsonify ────────────────────────────────────────────────────────

    [Fact]
    public void MinorJsonify()
    {
        var jsonifySpec = _minor["jsonify"] as Dictionary<string, object?>;
        _pack.RunSet(jsonifySpec,
            input =>
            {
                var m = input as Dictionary<string, object?>;
                if (m == null) return null;
                object? val = m.TryGetValue("val", out object? vv) ? vv : null;
                if (m.TryGetValue("flags", out object? fv) && fv is Dictionary<string, object?> flags)
                {
                    int indent = flags.TryGetValue("indent", out object? iv) && iv is long li ? (int)li : 2;
                    int offset = flags.TryGetValue("offset", out object? ov) && ov is long lo ? (int)lo : 0;
                    return StructUtils.Jsonify(val, indent, offset);
                }
                return StructUtils.Jsonify(val);
            }, flags: Omni.NoNulls);
    }

    // JSON cannot hold NaN or an infinity, so the corpus cannot either.
    [Fact]
    public void MinorJsonifyNonFinite()
    {
        Assert.Equal("null", StructUtils.Jsonify(double.NaN));
        Assert.Equal("null", StructUtils.Jsonify(double.PositiveInfinity));
        Assert.Equal("null", StructUtils.Jsonify(double.NegativeInfinity, 0));
        var list = new List<object?> { 1L, double.NegativeInfinity };
        Assert.Equal("[\n  1,\n  null\n]", StructUtils.Jsonify(list));
        Assert.Equal("[1,null]", StructUtils.Jsonify(list, 0));
        var map = new Dictionary<string, object?> { ["a"] = double.NaN };
        Assert.Equal("{\n  \"a\": null\n}", StructUtils.Jsonify(map));
        Assert.Equal("{\"a\":null}", StructUtils.Jsonify(map, 0));
    }

    // ── transform.apply ──────────────────────────────────────────────────────

    [Fact]
    public void TransformApply()
    {
        var applySpec = (_spec["transform"] as Dictionary<string,object?>)?["apply"] as Dictionary<string, object?>;
        _pack.RunSetMap(applySpec,
            input =>
            {
                object? data = input?.GetValueOrDefault("data");
                object? spec = input?.GetValueOrDefault("spec");
                return StructUtils.Transform(data, spec);
            }, flags: Omni.Nulls);
    }

    // ── validate ─────────────────────────────────────────────────────────────

    [Fact]
    public void ValidateExists()
    {
        Assert.NotNull((object)(StructUtils.Validate));
    }

    [Fact]
    public void ValidateBasic()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["basic"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateChild()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["child"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void ValidateNamesFunctionValuedKey()
    {
        var spec = new Dictionary<string, object?>
        {
            ["a"] = new List<object?>
            {
                "`$NOF`", new Dictionary<string, object?> { ["min"] = 1L },
                new Dictionary<string, object?>
                {
                    ["sink"] = new List<object?>
                    {
                        "`$NOF`", new Dictionary<string, object?> { ["min"] = 1L }, "`$FUNCTION`", "`$NIL`",
                    },
                },
                "`$NIL`",
            },
        };
        Func<int> f = () => 1;
        var data = new Dictionary<string, object?> { ["a"] = new Dictionary<string, object?> { ["snk"] = f } };
        var err = Assert.ThrowsAny<Exception>(() => StructUtils.Validate(data, spec));
        Assert.Contains("found map: {snk:<function>}", err.Message);
    }

    [Fact]
    public void ValidateChildOneErrorPerFailure()
    {
        // $CHILD over the wrong type is one error, in either form and at the root.
        var cases = new (object? data, object? spec)[]
        {
            (new Dictionary<string, object?> { ["x"] = 1L },
                new Dictionary<string, object?> { ["x"] = new Dictionary<string, object?> { ["`$CHILD`"] = "`$NUMBER`" } }),
            (new Dictionary<string, object?> { ["x"] = 1L },
                new Dictionary<string, object?> { ["x"] = new List<object?> { "`$CHILD`", "`$NUMBER`" } }),
            (1L, new Dictionary<string, object?> { ["`$CHILD`"] = "`$NUMBER`" }),
            (1L, new List<object?> { "`$CHILD`", "`$NUMBER`" }),
        };
        foreach (var (data, spec) in cases)
        {
            var errs = new List<object?>();
            StructUtils.Validate(data, spec, new InjectState { Errs = errs });
            Assert.Single(errs);
        }
    }

    [Fact]
    public void ValidateNofDecimalCount()
    {
        // A $NOF count of 2.0 is 2. The corpus cannot carry one: its compiler writes 2.
        var errs = new List<object?>();
        StructUtils.Validate("x", new List<object?> { "`$NOF`", 2.0, "`$STRING`", "`$STRING`" },
            new InjectState { Errs = errs });
        Assert.Empty(errs);
        StructUtils.Validate("x", new List<object?> { "`$NOF`", 2.0, "`$STRING`", "`$NUMBER`" },
            new InjectState { Errs = errs });
        Assert.Equal(new List<object?> { "Expected exactly 2 of string, number, but found string: x." }, errs);
        errs = [];
        StructUtils.Validate("x", new List<object?>
        {
            "`$NOF`", new Dictionary<string, object?> { ["min"] = 1.0, ["max"] = 2.0 }, "`$STRING`", "`$NUMBER`",
        }, new InjectState { Errs = errs });
        Assert.Empty(errs);
    }

    [Fact]
    public void ValidateExact()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["exact"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.Nulls);
    }

    // A null value keeps the spec default exactly as an absent key does, as
    // the typescript reference has it; required types and $EXACT refuse both.
    [Fact]
    public void ValidateNullScalarDefaults()
    {
        Dictionary<string, object?> Spec() => new()
        {
            ["apikey"] = "", ["secret"] = "", ["base"] = "http://localhost:8000",
            ["prefix"] = "", ["suffix"] = "", ["retries"] = 3L, ["enabled"] = true,
        };
        Dictionary<string, object?> With(params (string, object?)[] kv)
        {
            var m = Spec();
            foreach (var (k, v) in kv) m[k] = v;
            return m;
        }
        Dictionary<string, object?> AllNull() =>
            Spec().Keys.ToDictionary(k => k, k => (object?)null);
        object? NofSpec() => new Dictionary<string, object?>
        {
            ["a"] = new List<object?> {
                "`$NOF`", new Dictionary<string, object?> { ["min"] = 1L }, 5L, "`$STRING`" },
        };

        var valid = new (string name, Func<object?> data, Func<object?> spec, Func<object?> expected)[]
        {
            ("absent", () => new Dictionary<string, object?>(), Spec, Spec),
            ("partial", () => new Dictionary<string, object?> { ["base"] = "http://x" }, Spec,
                () => With(("base", "http://x"))),
            ("null", AllNull, Spec, Spec),
            ("overrides", () => new Dictionary<string, object?>
                { ["apikey"] = "key", ["base"] = "", ["retries"] = 0L, ["enabled"] = false }, Spec,
                () => With(("apikey", "key"), ("base", ""), ("retries", 0L), ("enabled", false))),
            ("nested", () => new Dictionary<string, object?>
                { ["options"] = new Dictionary<string, object?> { ["apikey"] = null } },
                () => new Dictionary<string, object?> { ["options"] = Spec() },
                () => new Dictionary<string, object?> { ["options"] = Spec() }),
            ("list", () => new List<object?> { null, null, null },
                () => new List<object?> { "default", 3L, true },
                () => new List<object?> { "default", 3L, true }),
            ("null-map", () => new Dictionary<string, object?> { ["options"] = null },
                () => new Dictionary<string, object?> { ["options"] = Spec() },
                () => new Dictionary<string, object?> { ["options"] = Spec() }),
            ("null-list", () => new Dictionary<string, object?> { ["tags"] = null },
                () => new Dictionary<string, object?> { ["tags"] = new List<object?> { "a", "b" } },
                () => new Dictionary<string, object?> { ["tags"] = new List<object?> { "a", "b" } }),
            ("nof-absent", () => new Dictionary<string, object?>(), NofSpec,
                () => new Dictionary<string, object?>()),
            ("nof-null-map", () => new Dictionary<string, object?> { ["m"] = null },
                () => new Dictionary<string, object?> { ["m"] = NofSpec() },
                () => new Dictionary<string, object?> { ["m"] = new Dictionary<string, object?>() }),
        };
        var wrong = new List<string>();
        foreach (var (name, data, spec, expected) in valid)
        {
            string got;
            try { got = Canon(StructUtils.Validate(data(), spec())); }
            catch (InvalidOperationException e) { got = "error: " + e.Message; }
            if (Canon(expected()) != got) wrong.Add(name + " -> " + got);
        }
        Assert.True(0 == wrong.Count, string.Join(" || ", wrong));

        var invalid = new List<(string name, object? data, object? spec)>();
        foreach (var key in new[] { "apikey", "retries", "enabled" })
            invalid.Add(("invalid-" + key, new Dictionary<string, object?> { [key] = new List<object?>() }, Spec()));
        foreach (var type in new[] { "STRING", "NUMBER", "BOOLEAN" })
        {
            invalid.Add(("required-absent-" + type, new Dictionary<string, object?>(),
                new Dictionary<string, object?> { ["value"] = "`$" + type + "`" }));
            invalid.Add(("required-null-" + type, new Dictionary<string, object?> { ["value"] = null },
                new Dictionary<string, object?> { ["value"] = "`$" + type + "`" }));
        }
        invalid.Add(("null-map-required", new Dictionary<string, object?> { ["options"] = null },
            new Dictionary<string, object?> { ["options"] = new Dictionary<string, object?> { ["apikey"] = "`$STRING`" } }));
        invalid.Add(("null-in-list-required", new List<object?> { null }, new List<object?> { "`$STRING`" }));
        invalid.Add(("exact-null", new Dictionary<string, object?> { ["value"] = null },
            new Dictionary<string, object?> { ["value"] = new List<object?> { "`$EXACT`", "yes" } }));
        invalid.Add(("exact-absent", new Dictionary<string, object?>(),
            new Dictionary<string, object?> { ["value"] = new List<object?> { "`$EXACT`", "yes" } }));

        // A $NOF spec admits a null only as it is, so a spec default for it does not.
        invalid.Add(("nof-null", new Dictionary<string, object?> { ["a"] = null }, NofSpec()));
        invalid.Add(("nof-list-null", new Dictionary<string, object?> { ["a"] = new List<object?> { null } },
            new Dictionary<string, object?> { ["a"] = new List<object?> { new List<object?> {
                "`$NOF`", new Dictionary<string, object?> { ["min"] = 1L }, "`$STRING`", 7L } } }));
        foreach (var (name, data, spec) in invalid)
        {
            Assert.True(Throws(() => StructUtils.Validate(data, spec)), name + " was accepted");
        }
    }

    // The typescript reference reads a null spec value and a null data value
    // through getprop, so each counts as no value. A list directive reads its
    // slot as it is, so there a null is a value.
    [Fact]
    public void ValidateNullReadsAsNoValue()
    {
        InjectState Exact() => new()
        {
            Meta = new Dictionary<string, object?> { ["`$EXACT`"] = true },
        };

        Assert.Equal("{\"a\":1}", Canon(StructUtils.Validate(
            new Dictionary<string, object?> { ["a"] = 1L },
            new Dictionary<string, object?> { ["a"] = null })));

        Assert.Equal("{\"a\":null}", Canon(StructUtils.Validate(
            new Dictionary<string, object?>(),
            new Dictionary<string, object?> { ["a"] = null }, Exact())));

        Assert.Equal("{\"a\":null}", Canon(StructUtils.Validate(
            new Dictionary<string, object?> { ["a"] = null },
            new Dictionary<string, object?> { ["a"] = null }, Exact())));

        Assert.Equal("{\"v\":null}", Canon(StructUtils.Validate(
            new Dictionary<string, object?> { ["v"] = null },
            new Dictionary<string, object?> { ["v"] = new List<object?> { "`$EXACT`", null } })));

        var err = Assert.Throws<InvalidOperationException>(() => StructUtils.Validate(
            new Dictionary<string, object?>(),
            new Dictionary<string, object?> { ["v"] = new List<object?> { "`$EXACT`", null } }));
        Assert.Contains("Expected field v to be exactly equal to null, but found no value.", err.Message);
    }

    private static bool Throws(Func<object?> run)
    {
        try { run(); return false; }
        catch (InvalidOperationException) { return true; }
    }

    private static string Canon(object? v) => v switch
    {
        null => "null",
        string s => System.Text.Json.JsonSerializer.Serialize(s),
        bool b => b ? "true" : "false",
        Dictionary<string, object?> m =>
            "{" + string.Join(",", m.OrderBy(e => e.Key, StringComparer.Ordinal)
                .Select(e => System.Text.Json.JsonSerializer.Serialize(e.Key) + ":" + Canon(e.Value))) + "}",
        IEnumerable<object?> l => "[" + string.Join(",", l.Select(Canon)) + "]",
        _ => Convert.ToString(v, System.Globalization.CultureInfo.InvariantCulture) ?? "?",
    };

    [Fact]
    public void ValidateInvalid()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["invalid"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateSpecial()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["special"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            var injEntry = input?.GetValueOrDefault("inj") as Dictionary<string, object?>;
            var injdef   = new InjectState();
            if (injEntry != null)
            {
                var meta = injEntry.GetValueOrDefault("meta") as Dictionary<string, object?>;
                if (meta != null) injdef.Meta = meta;
            }
            return StructUtils.Validate(data, spec, injdef);
        }, flags: Omni.Nulls);
    }

    [Fact]
    public void ValidateApplyPlainText()
    {
        foreach (string text in new[] { "a$~b", "a$=b" })
        {
            object? seen = null;
            Func<object?, object?> fn = v =>
            {
                seen = v;
                return "got " + v;
            };
            var spec = new Dictionary<string, object?>
            {
                ["d"] = new List<object?> { "`$APPLY`", fn, text },
            };
            var res = StructUtils.Validate(new Dictionary<string, object?>(), spec) as Dictionary<string, object?>;
            Assert.Equal(text, seen);
            Assert.NotNull(res);
            Assert.Equal("got " + text, res["d"]);
        }
    }

    [Fact]
    public void ValidateDirective()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["directive"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateNof()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["nof"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateAll()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["all"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateLen()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["len"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateRange()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["range"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateLike()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["like"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateRest()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["rest"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateKeys()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["keys"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateMatch()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["match"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateContains()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["contains"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateUnique()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["unique"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateIf()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["if"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateDefs()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["defs"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateUnknown()
    {
        var validateSpec = (_spec["validate"] as Dictionary<string,object?>)?["unknown"] as Dictionary<string, object?>;
        _pack.RunSetMap(validateSpec, input =>
        {
            object? data = input?.GetValueOrDefault("data");
            object? spec = input?.GetValueOrDefault("spec");
            return StructUtils.Validate(data, spec);
        }, flags: Omni.NoNulls);
    }

    [Fact]
    public void ValidateUnknownEdge()
    {
        // Only the unknown name is reported, and the data comes back as it is.
        var errs = new List<object?>();
        var data = new Dictionary<string, object?> { ["a"] = "x" };
        object? out_ = StructUtils.Validate(data, new Dictionary<string, object?>
        {
            ["a"] = new List<object?> { "`$ONE`", "`$STRING`", "`$NIL`" },
        }, new InjectState { Errs = errs });
        Assert.Equal(new List<object?> { "Unknown validator $ONE at field a.0." }, errs);
        Assert.True(Omni.DeepEqual(data, out_));

        // A checker supplied in extra is defined, in any case.
        Injector even = (inj, val, refStr, store) =>
        {
            object? n = StructUtils.GetProp(inj.DParent, inj.Key);
            if (0 != Convert.ToInt64(n) % 2)
            {
                inj.Errs!.Add("Odd at " + string.Join(".", inj.Path.Skip(1)) + ": " + n);
            }
            return n;
        };

        errs = [];
        Assert.Equal("{\"n\":2}", Canon(StructUtils.Validate(
            new Dictionary<string, object?> { ["n"] = 2L },
            new Dictionary<string, object?> { ["n"] = "`$EVEN`" },
            new InjectState { Extra = new Dictionary<string, object?> { ["$EVEN"] = even }, Errs = errs })));
        Assert.Equal("{\"n\":3}", Canon(StructUtils.Validate(
            new Dictionary<string, object?> { ["n"] = 3L },
            new Dictionary<string, object?> { ["n"] = "`$even`" },
            new InjectState { Extra = new Dictionary<string, object?> { ["$even"] = even }, Errs = errs })));
        Assert.Equal(new List<object?> { "Odd at n: 3" }, errs);

        // A null in extra takes a checker away.
        errs = [];
        StructUtils.Validate("x", "`$STRING`",
            new InjectState { Extra = new Dictionary<string, object?> { ["$STRING"] = null }, Errs = errs });
        Assert.Equal(new List<object?> { "Unknown validator $STRING at field <root>." }, errs);

        // A caller's own checker for a type name counts in a trial too.
        errs = [];
        foreach (long n in new[] { 2L, 3L })
        {
            StructUtils.Validate(
                new Dictionary<string, object?> { ["n"] = n },
                new Dictionary<string, object?> { ["n"] = new List<object?> { "`$NOF`", 1L, "`$NUMBER`" } },
                new InjectState { Extra = new Dictionary<string, object?> { ["$NUMBER"] = even }, Errs = errs });
        }
        Assert.Equal(new List<object?> { "Expected field n to be exactly 1 of number, but found integer: 3." }, errs);
    }

    // A null that $ANY, $NULL or $NIL accepts stays in place, beside other
    // keys and inside a list, as the typescript reference has it.
    [Fact]
    public void ValidateKeepsAcceptedNull()
    {
        foreach (var name in new[] { "`$ANY`", "`$NULL`", "`$NIL`" })
        {
            Assert.Equal("{\"a\":null,\"b\":\"x\"}", Canon(StructUtils.Validate(
                new Dictionary<string, object?> { ["a"] = null, ["b"] = "x" },
                new Dictionary<string, object?> { ["a"] = name, ["b"] = "`$STRING`" })));
            Assert.Equal("[null,\"x\"]", Canon(StructUtils.Validate(
                new List<object?> { null, "x" },
                new List<object?> { name, "`$STRING`" })));
        }
    }

    // ── select ───────────────────────────────────────────────────────────────

    [Fact]
    public void SelectExists()
    {
        Assert.NotNull((object)(StructUtils.Select));
    }

    [Fact]
    public void SelectBasic()
    {
        var selectSpec = (_spec["select"] as Dictionary<string,object?>)?["basic"] as Dictionary<string, object?>;
        _pack.RunSet(selectSpec,
            input =>
            {
                var m = input as Dictionary<string, object?>;
                object? query = m?.GetValueOrDefault("query");
                object? obj   = m?.GetValueOrDefault("obj");
                return (object?)StructUtils.Select(obj, query);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void SelectOperators()
    {
        var selectSpec = (_spec["select"] as Dictionary<string,object?>)?["operators"] as Dictionary<string, object?>;
        _pack.RunSet(selectSpec,
            input =>
            {
                var m = input as Dictionary<string, object?>;
                object? query = m?.GetValueOrDefault("query");
                object? obj   = m?.GetValueOrDefault("obj");
                return (object?)StructUtils.Select(obj, query);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void SelectEdge()
    {
        var selectSpec = (_spec["select"] as Dictionary<string,object?>)?["edge"] as Dictionary<string, object?>;
        _pack.RunSet(selectSpec,
            input =>
            {
                var m = input as Dictionary<string, object?>;
                object? query = m?.GetValueOrDefault("query");
                object? obj   = m?.GetValueOrDefault("obj");
                return (object?)StructUtils.Select(obj, query);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void SelectAlts()
    {
        var selectSpec = (_spec["select"] as Dictionary<string,object?>)?["alts"] as Dictionary<string, object?>;
        _pack.RunSet(selectSpec,
            input =>
            {
                var m = input as Dictionary<string, object?>;
                object? query = m?.GetValueOrDefault("query");
                object? obj   = m?.GetValueOrDefault("obj");
                return (object?)StructUtils.Select(obj, query);
            }, flags: Omni.Nulls);
    }

    [Fact]
    public void SelectNullkey()
    {
        var selectSpec = (_spec["select"] as Dictionary<string,object?>)?["nullkey"] as Dictionary<string, object?>;
        _pack.RunSet(selectSpec,
            input =>
            {
                var m = input as Dictionary<string, object?>;
                object? query = m?.GetValueOrDefault("query");
                object? obj   = m?.GetValueOrDefault("obj");
                return (object?)StructUtils.Select(obj, query);
            }, flags: Omni.NoNulls);
    }


    // ========================================================================
    // Condense
    // ========================================================================

    private Dictionary<string, object?> CondenseSpec =>
        _spec["condense"] as Dictionary<string, object?> ?? [];

    [Fact]
    public void CondenseCondense()
    {
        _pack.RunSet(CondenseSpec["condense"],
            input => StructUtils.Condense(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void CondenseExpand()
    {
        _pack.RunSet(CondenseSpec["expand"],
            input => StructUtils.Expand(input), flags: Omni.NoNulls);
    }

    [Fact]
    public void CondenseIsCondensed()
    {
        _pack.RunSet(CondenseSpec["iscondensed"],
            input => StructUtils.IsCondensed(input), flags: Omni.NoNulls);
    }

    // What the corpus shape cannot express: identity, sharing and the immutability contract.

    private static int CondensedNodes(object? val)
    {
        var cond = StructUtils.Condense(val) as Dictionary<string, object?>;
        return (cond!["node"] as List<object?>)!.Count;
    }

    [Fact]
    public void CondenseDeterministic()
    {
        var src = StructUtils.Jm("b", StructUtils.Jm("m", "GET"), "a", StructUtils.Jm("m", "GET"),
            "l", StructUtils.Jt(1, "x", true));
        var reordered = StructUtils.Jm("l", StructUtils.Jt(1, "x", true), "a", StructUtils.Jm("m", "GET"),
            "b", StructUtils.Jm("m", "GET"));
        string once = StructUtils.Jsonify(StructUtils.Condense(src), 0);
        Assert.Equal(once, StructUtils.Jsonify(StructUtils.Condense(src), 0));
        Assert.Equal(once, StructUtils.Jsonify(StructUtils.Condense(reordered), 0));
    }

    [Fact]
    public void CondenseSharesIdenticalSubtrees()
    {
        int one = CondensedNodes(StructUtils.Jm("x", StructUtils.Jm("m", "GET", "p", "/1")));
        int two = CondensedNodes(StructUtils.Jm("x", StructUtils.Jm("m", "GET", "p", "/1"),
            "y", StructUtils.Jm("m", "GET", "p", "/1")));
        Assert.Equal(one, two);
        Assert.True(CondensedNodes(StructUtils.Jm("x", StructUtils.Jm("m", "GET"),
            "y", StructUtils.Jm("m", "PUT"), "z", StructUtils.Jm("m", "POST"))) > two);
    }

    [Fact]
    public void CondenseRoundTripsByValue()
    {
        var src = StructUtils.Jm("a", StructUtils.Jm("b", StructUtils.Jt(1, "x", true, null, StructUtils.Jm())),
            "c", "z");
        Assert.True(Omni.DeepEqual(src, StructUtils.Expand(StructUtils.Condense(src))));
    }

    [Fact]
    public void CondenseGetPathIsTransparent()
    {
        var src = StructUtils.Jm("entity", StructUtils.Jm("p", StructUtils.Jm("op",
            StructUtils.Jm("list", StructUtils.Jm("method", "GET")))));
        var cond = StructUtils.Condense(src);
        Assert.True(Omni.DeepEqual(
            StructUtils.GetPath(src, StructUtils.Jt("entity", "p", "op", "list")),
            StructUtils.GetPath(cond, StructUtils.Jt("entity", "p", "op", "list"))));
        Assert.Equal("GET", StructUtils.GetPath(cond, StructUtils.Jt("entity", "p", "op", "list", "method")));
        Assert.Null(StructUtils.GetPath(cond, StructUtils.Jt("entity", "nope")));
    }

    [Fact]
    public void CondenseViewReadsWithoutMaterialising()
    {
        var view = StructUtils.CondenseView(StructUtils.Condense(StructUtils.Jm(
            "entity", StructUtils.Jm("a", StructUtils.Jm("v", 1), "b", StructUtils.Jm("v", 2)), "other", 9)));
        Assert.Equal(new List<string> { "a", "b" }, view.Keys("entity"));
        Assert.Equal(2.0, Omni.ToNum(view.At("entity").At("b").Get("v")));
        Assert.True(view.Has("entity.a"));
        Assert.False(view.Has("entity.zz"));
        Assert.Equal(2, view.Size());

        var miss = view.At("entity.zz");
        Assert.False(miss.Exists());
        Assert.Equal(0, miss.Size());
        Assert.Empty(miss.Keys());
        Assert.Null(miss.Value());
        Assert.Null(miss.Ref());
    }

    [Fact]
    public void CondenseValueCopiesAndRefShares()
    {
        var view = StructUtils.CondenseView(StructUtils.Condense(StructUtils.Jm(
            "a", StructUtils.Jm("m", "GET"), "b", StructUtils.Jm("m", "GET"))));
        var x = view.Get("a") as Dictionary<string, object?>;
        var y = view.Get("b") as Dictionary<string, object?>;
        Assert.True(Omni.DeepEqual(x, y));
        Assert.NotSame(x, y);
        x!["m"] = "MUTATED";
        Assert.Equal("GET", view.Get("b.m"));
        Assert.Same(view.At("a").Ref(), view.At("a").Ref());
    }

    [Fact]
    public void CondensePreservesProtoNamedKeysAndValues()
    {
        var asValue = StructUtils.Jm("x", "__proto__");
        Assert.True(Omni.DeepEqual(asValue, StructUtils.Expand(StructUtils.Condense(asValue))));
        Assert.Equal("{\"__proto__\":1}",
            StructUtils.Jsonify(StructUtils.Expand(StructUtils.Condense(StructUtils.Jm("__proto__", 1))), 0));
    }

    [Fact]
    public void CondenseGetPathMatchesPlainOnNullAndOptions()
    {
        var withNull = StructUtils.Jm("a", null);
        Assert.Null(StructUtils.GetPath(StructUtils.Condense(withNull), "a"));
        Assert.Null(StructUtils.GetPath(withNull, "a"));

        var store = StructUtils.Jm("base", StructUtils.Jm("x", 1));
        var state = new InjectState { Base = "base" };
        Assert.Equal(1.0, Omni.ToNum(StructUtils.GetPath(StructUtils.Condense(store), "x", null, state)));
        Assert.Equal(1.0, Omni.ToNum(StructUtils.GetPath(store, "x", null, state)));
    }

    [Fact]
    public void CondenseListKeysAreCanonicalIntegers()
    {
        // Unary + would accept these; a plain list read does not, so condensing must not change
        // which value a path selects.
        var plain = StructUtils.Jm("l", StructUtils.Jt(10, 20));
        var cond = StructUtils.Condense(plain);
        foreach (string key in new[] { "01", "1e0", " 1", "+1", "1.0", "-0" })
        {
            Assert.Equal(StructUtils.GetPath(plain, StructUtils.Jt("l", key)),
                StructUtils.GetPath(cond, StructUtils.Jt("l", key)));
        }
        Assert.Equal(20.0, Omni.ToNum(StructUtils.GetPath(cond, StructUtils.Jt("l", "1"))));
    }

    [Fact]
    public void CondenseSymbolsSortByCodePoint()
    {
        var cond = StructUtils.Condense(StructUtils.Jm("a", "\U00010000", "b", "￿")) as Dictionary<string, object?>;
        var sym = cond!["sym"] as List<object?>;
        Assert.True(sym!.IndexOf("￿") < sym.IndexOf("\U00010000"));
    }

    [Fact]
    public void CondenseAstralKeysResolve()
    {
        // Code-unit order puts the astral key first; the stored pairs must not.
        var cond = StructUtils.Condense(StructUtils.Jm("Ａ", 1, "\U0001F600", 2));
        Assert.Equal(2.0, Omni.ToNum(StructUtils.GetPath(cond, StructUtils.Jt("\U0001F600"))));
        Assert.Equal(1.0, Omni.ToNum(StructUtils.GetPath(cond, StructUtils.Jt("Ａ"))));
        Assert.Equal(2.0, Omni.ToNum(StructUtils.CondenseView(cond).Get("\U0001F600")));
    }

    [Fact]
    public void AKeyAndAPathPartKeepTheValue()
    {
        (object, string)[] rows =
        [
            (9007199254740993L, "9007199254740993"),
            (1e19, "10000000000000000000"),
            (-1e19, "-10000000000000000000"),
            (-2.5, "-3"),
            (-0.0, "0"),
            (double.PositiveInfinity, "Infinity"),
            (double.NaN, ""),
        ];
        foreach (var (num, key) in rows)
        {
            Assert.Equal(key, StructUtils.StrKey(num));
        }

        Assert.Equal("a.9007199254740993.10000000000000000000.-3",
            StructUtils.Pathify(StructUtils.Jt("a", 9007199254740993L, 1e19, -2.5)));

        var ids = StructUtils.Jt(9007199254740992L, 9007199254740993L);
        Assert.Equal(ids, StructUtils.Expand(StructUtils.Condense(ids)));
    }

    [Fact]
    public void NeighbouringIdsStayApart()
    {
        const long low = 9007199254740992L;
        const long high = 9007199254740993L;
        object[] queries =
        [
            high,
            StructUtils.Jm("`$GT`", low),
            StructUtils.Jt("`$RANGE`", StructUtils.Jm("gt", low)),
        ];
        foreach (var query in queries)
        {
            var records = StructUtils.Jt(StructUtils.Jm("id", low), StructUtils.Jm("id", high));
            var found = StructUtils.Select(records, StructUtils.Jm("id", query));
            Assert.Equal(high, StructUtils.GetProp(Assert.Single(found), "id"));
        }

        Assert.Null(Record.Exception(() => StructUtils.Validate(StructUtils.Jt(low, high), StructUtils.Jt("`$UNIQUE`"))));
        object[] threes = [3, 3L, 3.0, 3f];
        foreach (var data in threes)
        {
            foreach (var query in threes)
            {
                Assert.Single(StructUtils.Select(StructUtils.Jt(StructUtils.Jm("n", data)), StructUtils.Jm("n", query)));
            }
        }

        Assert.Equal(high, StructUtils.Slice(high));
        Assert.Equal(9L, StructUtils.Slice(high, 0, 10));
        Assert.Equal(5L, StructUtils.Slice(5.0));
        Assert.Equal(1e19, StructUtils.Slice(1e19, 0));
        Assert.Equal(int.MaxValue, StructUtils.Size(3000000000L));
        Assert.Equal(int.MinValue, StructUtils.Size(-1e19));
    }

    [Fact]
    public void CondenseInvalidKeyMutationsStayNoOps()
    {
        var cond = StructUtils.Condense(StructUtils.Jm("a", 1));
        Assert.Same(cond, StructUtils.DelProp(cond, null));
        Assert.Same(cond, StructUtils.SetProp(cond, null, 1));
        var err = Assert.Throws<InvalidOperationException>(() => StructUtils.DelProp(cond, "sym"));
        Assert.Contains("immutable", err.Message);
    }

    [Fact]
    public void CondenseIsImmutable()
    {
        var cond = StructUtils.Condense(StructUtils.Jm("a", 1));
        Assert.Contains("immutable",
            Assert.Throws<InvalidOperationException>(() => StructUtils.SetPath(cond, "a", 2)).Message);
        Assert.Contains("immutable",
            Assert.Throws<InvalidOperationException>(() => StructUtils.SetProp(cond, "a", 2)).Message);
        Assert.Contains("immutable",
            Assert.Throws<InvalidOperationException>(() => StructUtils.DelProp(cond, "sym")).Message);

        var copy = StructUtils.Expand(cond);
        StructUtils.SetPath(copy, "a", 2);
        Assert.Equal(2.0, Omni.ToNum(StructUtils.GetProp(copy, "a")));
    }
}
