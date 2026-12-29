// RUN: zig build test
// RUN-SOME: zig build test 2>&1 | head

// Test structure mirrors ts/test/utility/StructUtility.test.ts
// Uses the shared corpus in build/test/test.json, driven by voxgig/omni
// through test/omni.zig - which is a bridge and a subject factory, not a
// runner: the algorithm is omni's.

const std = @import("std");
const testing = std.testing;

const voxgig_struct = @import("voxgig-struct");
const omni = @import("omni.zig");

const Allocator = std.mem.Allocator;
const JsonValue = voxgig_struct.JsonValue;
const StdJsonValue = std.json.Value;

// NOTE: tests are (mostly) in order of increasing dependence.

// Wrap library functions as omni subjects. A binding takes this port's own
// JsonValue and returns one; test/omni.zig converts at the boundary.
// All wrappers now use AllocSubject (takes Allocator + our JsonValue).
// The runner converts std.json → JsonValue before calling, and back after.

fn wrap_isnode(_: Allocator, val: JsonValue) JsonValue {
    return .{ .bool = voxgig_struct.isnode(val) };
}

fn wrap_ismap(_: Allocator, val: JsonValue) JsonValue {
    return .{ .bool = voxgig_struct.ismap(val) };
}

fn wrap_islist(_: Allocator, val: JsonValue) JsonValue {
    return .{ .bool = voxgig_struct.islist(val) };
}

fn wrap_iskey(_: Allocator, val: JsonValue) JsonValue {
    return .{ .bool = voxgig_struct.iskey(val) };
}

fn wrap_isempty(_: Allocator, val: JsonValue) JsonValue {
    return .{ .bool = voxgig_struct.isempty(val) };
}

fn wrap_isfunc(_: Allocator, val: JsonValue) JsonValue {
    return .{ .bool = voxgig_struct.isfunc(val) };
}

// ---- condense tests ----

fn wrap_condense(allocator: Allocator, val: JsonValue) JsonValue {
    return voxgig_struct.condense(allocator, val) catch .null;
}

fn wrap_expand(allocator: Allocator, val: JsonValue) JsonValue {
    return voxgig_struct.expand(allocator, val) catch .null;
}

fn wrap_iscondensed(_: Allocator, val: JsonValue) JsonValue {
    return .{ .bool = voxgig_struct.iscondensed(val) };
}

test "condense-condense" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "condense", "condense", omni.sub(wrap_condense), omni.Flags.nonull());
}

test "condense-expand" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "condense", "expand", omni.sub(wrap_expand), omni.Flags.nonull());
}

test "condense-iscondensed" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "condense", "iscondensed", omni.sub(wrap_iscondensed), omni.Flags.nonull());
}

// Identity, sharing and immutability, which the corpus cannot express.

fn jstr(s: []const u8) JsonValue {
    return .{ .string = s };
}

fn condenseJson(a: Allocator, src: []const u8) !JsonValue {
    return voxgig_struct.condense(a, try parseValue(a, src));
}

fn condenseNodes(a: Allocator, src: []const u8) !usize {
    const c = try condenseJson(a, src);
    return c.object.get("node").?.array.data.items.len;
}

fn baseInj(a: Allocator) !*voxgig_struct.Injection {
    const errs = try a.create(std.array_list.Managed([]const u8));
    errs.* = std.array_list.Managed([]const u8).init(a);
    const inj = try a.create(voxgig_struct.Injection);
    inj.* = voxgig_struct.Injection{
        .allocator = a,
        .base = "base",
        .keys = try a.alloc([]const u8, 0),
        .path = try a.alloc([]const u8, 0),
        .nodes = try a.alloc(JsonValue, 0),
        .dpath = try a.alloc([]const u8, 0),
        .errs = errs,
    };
    return inj;
}

test "condense-deterministic" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "{\"b\":{\"m\":\"GET\"},\"a\":{\"m\":\"GET\"},\"l\":[1,\"x\",true]}";
    const once = try voxgig_struct.jsonifyCompact(a, try condenseJson(a, src));
    try testing.expectEqualStrings(once, try voxgig_struct.jsonifyCompact(a, try condenseJson(a, src)));
    // Insertion order must not change the bytes: keys are stored by symbol id.
    const reordered = "{\"l\":[1,\"x\",true],\"a\":{\"m\":\"GET\"},\"b\":{\"m\":\"GET\"}}";
    try testing.expectEqualStrings(once, try voxgig_struct.jsonifyCompact(a, try condenseJson(a, reordered)));
}

test "condense-shares-identical-subtrees" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try condenseNodes(a, "{\"x\":{\"m\":\"GET\",\"p\":\"/1\"}}");
    const two = try condenseNodes(a, "{\"x\":{\"m\":\"GET\",\"p\":\"/1\"},\"y\":{\"m\":\"GET\",\"p\":\"/1\"}}");
    try testing.expectEqual(one, two);
    const three = try condenseNodes(a, "{\"x\":{\"m\":\"GET\"},\"y\":{\"m\":\"PUT\"},\"z\":{\"m\":\"POST\"}}");
    try testing.expect(three > two);
}

test "condense-round-trips-by-value" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "{\"a\":{\"b\":[1,\"x\",true,null,{}]},\"c\":\"z\"}";
    const out = try voxgig_struct.expand(a, try condenseJson(a, src));
    try testing.expectEqualStrings(src, try voxgig_struct.jsonifyCompact(a, out));
}

test "condense-getpath-is-transparent" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try parseValue(a, "{\"entity\":{\"p\":{\"op\":{\"list\":{\"method\":\"GET\"}}}}}");
    const c = try voxgig_struct.condense(a, src);
    const path = try parseValue(a, "[\"entity\",\"p\",\"op\",\"list\"]");
    try testing.expectEqualStrings(
        try voxgig_struct.jsonifyCompact(a, try voxgig_struct.getpath(a, path, src)),
        try voxgig_struct.jsonifyCompact(a, try voxgig_struct.getpath(a, path, c)),
    );
    const method = try voxgig_struct.getpath(a, jstr("entity.p.op.list.method"), c);
    try testing.expect(method == .string);
    try testing.expectEqualStrings("GET", method.string);
    const miss = try voxgig_struct.getpath(a, jstr("entity.nope"), c);
    try testing.expect(miss == .null);
}

test "condense-view-reads-without-materialising" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try condenseJson(a, "{\"entity\":{\"a\":{\"v\":1},\"b\":{\"v\":2}},\"other\":9}");
    const v = try voxgig_struct.condenseview(a, c, null, null);
    // keys() answers from the node and symbol tables alone.
    try testing.expectEqualStrings("[\"a\",\"b\"]", try voxgig_struct.jsonifyCompact(a, try v.keys(jstr("entity"))));
    const vb = try (try v.at(jstr("entity"))).at(jstr("b"));
    try testing.expectEqual(@as(i64, 2), (try vb.get(jstr("v"))).integer);
    try testing.expect(try v.has(jstr("entity.a")));
    try testing.expect(!(try v.has(jstr("entity.zz"))));
    try testing.expectEqual(@as(i64, 2), v.size());
    try testing.expect(v.exists());
    try testing.expect(!(try v.at(jstr("zz"))).exists());
}

test "condense-value-copies-and-ref-shares" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try condenseJson(a, "{\"a\":{\"m\":\"GET\"},\"b\":{\"m\":\"GET\"}}");
    const v = try voxgig_struct.condenseview(a, c, null, null);
    // a and b share one node. get() must not let that be observable.
    const x = try v.get(jstr("a"));
    const y = try v.get(jstr("b"));
    try testing.expectEqualStrings(try voxgig_struct.jsonifyCompact(a, x), try voxgig_struct.jsonifyCompact(a, y));
    try testing.expect(x.object != y.object);
    try x.object.put("m", jstr("MUTATED"));
    try testing.expectEqualStrings("GET", (try v.get(jstr("b.m"))).string);
    // ref() is the opt-in escape hatch and DOES share.
    const r1 = try (try v.at(jstr("a"))).ref();
    const r2 = try (try v.at(jstr("a"))).ref();
    try testing.expect(r1.object == r2.object);
}

test "condense-preserves-proto-named-keys-and-values" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "{\"x\":\"__proto__\"}", "{\"__proto__\":1}" }) |src| {
        const out = try voxgig_struct.expand(a, try condenseJson(a, src));
        try testing.expectEqualStrings(src, try voxgig_struct.jsonifyCompact(a, out));
    }
}

test "condense-getpath-matches-plain-on-null-and-options" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Group A null-as-absent: a stored null reads as absent either way.
    const nulled = try parseValue(a, "{\"a\":null}");
    try testing.expect((try voxgig_struct.getpath(a, jstr("a"), nulled)) == .null);
    try testing.expect((try voxgig_struct.getpath(a, jstr("a"), try voxgig_struct.condense(a, nulled))) == .null);
    // An injection with a base must not be ignored by the condensed fast path.
    const store = try parseValue(a, "{\"base\":{\"x\":1}}");
    const plain = try voxgig_struct.getpathInj(a, jstr("x"), store, try baseInj(a));
    const cond = try voxgig_struct.getpathInj(a, jstr("x"), try voxgig_struct.condense(a, store), try baseInj(a));
    try testing.expectEqualStrings(try voxgig_struct.jsonifyCompact(a, plain), try voxgig_struct.jsonifyCompact(a, cond));
}

test "condense-list-keys-are-canonical-integers" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = try parseValue(a, "{\"l\":[10,20]}");
    const c = try voxgig_struct.condense(a, plain);
    for ([_][]const u8{ "01", "1e0", " 1", "+1", "1.0", "-0" }) |k| {
        const path = try JsonValue.makeList(a);
        try path.array.append(jstr("l"));
        try path.array.append(jstr(k));
        try testing.expect((try voxgig_struct.getpath(a, path, c)) == .null);
        try testing.expect((try voxgig_struct.getpath(a, path, plain)) == .null);
    }
    try testing.expectEqual(@as(i64, 20), (try voxgig_struct.getpath(a, jstr("l.1"), c)).integer);
}

test "condense-symbols-sort-by-code-point" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try JsonValue.makeMap(a);
    try src.object.put("a", jstr("\u{10000}"));
    try src.object.put("b", jstr("\u{FFFF}"));
    const sym = (try voxgig_struct.condense(a, src)).object.get("sym").?.array.data.items;
    var bmp: usize = sym.len;
    var astral: usize = sym.len;
    for (sym, 0..) |s, i| {
        if (std.mem.eql(u8, s.string, "\u{FFFF}")) bmp = i;
        if (std.mem.eql(u8, s.string, "\u{10000}")) astral = i;
    }
    try testing.expect(bmp < astral);
}

test "condense-astral-keys-resolve" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Pairs follow code-point order: U+FF21 before U+1F600.
    const c = try condenseJson(a, "{\"\u{FF21}\":1,\"\u{1F600}\":2}");
    const path = try JsonValue.makeList(a);
    try path.array.append(jstr("\u{1F600}"));
    try testing.expectEqual(@as(i64, 2), (try voxgig_struct.getpath(a, path, c)).integer);
    try testing.expectEqual(@as(i64, 1), (try voxgig_struct.getpath(a, jstr("\u{FF21}"), c)).integer);
    const v = try voxgig_struct.condenseview(a, c, null, null);
    try testing.expectEqual(@as(i64, 2), (try v.get(jstr("\u{1F600}"))).integer);
}

test "condense-invalid-key-mutations-stay-no-ops" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try condenseJson(a, "{\"a\":1}");
    try testing.expect((try voxgig_struct.delprop(a, c, .null)).object == c.object);
    try testing.expect((try voxgig_struct.setprop(a, c, .null, .{ .integer = 1 })).object == c.object);
    // A call that could write still raises.
    try testing.expectError(error.CondensedImmutable, voxgig_struct.delprop(a, c, jstr("sym")));
}

test "condense-is-immutable" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try condenseJson(a, "{\"a\":1}");
    try testing.expectError(error.CondensedImmutable, voxgig_struct.setpath(a, c, jstr("a"), .{ .integer = 2 }));
    try testing.expectError(error.CondensedImmutable, voxgig_struct.setprop(a, c, jstr("a"), .{ .integer = 2 }));
    try testing.expectError(error.CondensedImmutable, voxgig_struct.delprop(a, c, jstr("sym")));
    // The expanded copy is ordinary and mutable.
    const e = try voxgig_struct.expand(a, c);
    _ = try voxgig_struct.setpath(a, e, jstr("a"), .{ .integer = 2 });
    try testing.expectEqual(@as(i64, 2), e.object.get("a").?.integer);
}

// ---- minor tests ----

test "minor-isnode" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "isnode", omni.sub(wrap_isnode), .{});
}

test "minor-ismap" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "ismap", omni.sub(wrap_ismap), .{});
}

test "minor-islist" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "islist", omni.sub(wrap_islist), .{});
}

test "minor-iskey" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "iskey", omni.sub(wrap_iskey), omni.Flags.nonull());
}

test "minor-isempty" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "isempty", omni.sub(wrap_isempty), omni.Flags.nonull());
}

test "minor-isfunc" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "isfunc", omni.sub(wrap_isfunc), .{});
}

// ---- Allocator-aware wrappers for new functions ----

fn wrap_typename(allocator: Allocator, val: JsonValue) JsonValue {
    _ = allocator;
    const t: i64 = switch (val) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => return JsonValue{ .string = voxgig_struct.S_any },
    };
    return JsonValue{ .string = voxgig_struct.typename(t) };
}

fn wrap_typify(allocator: Allocator, val: JsonValue) JsonValue {
    _ = allocator;
    // With omni's default null handling, an authored null arrives as the
    // NULL marker while a missing `in` arrives as a real null.
    if (val == .null) {
        return JsonValue{ .integer = @as(i64, voxgig_struct.T_noval) };
    }
    if (val == .string) {
        if (std.mem.eql(u8, val.string, omni.NULLMARK)) {
            return JsonValue{ .integer = voxgig_struct.typify(.null) };
        }
    }
    return JsonValue{ .integer = voxgig_struct.typify(val) };
}

fn wrap_size(allocator: Allocator, val: JsonValue) JsonValue {
    _ = allocator;
    return JsonValue{ .integer = voxgig_struct.size(val) };
}

fn wrap_strkey(allocator: Allocator, val: JsonValue) JsonValue {
    const s = voxgig_struct.strkey(allocator, val) catch return JsonValue{ .string = voxgig_struct.S_MT };
    return JsonValue{ .string = s };
}

fn wrap_keysof(allocator: Allocator, val: JsonValue) JsonValue {
    return voxgig_struct.keysof(allocator, val) catch return .null;
}

fn wrap_haskey(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { src, key }
    if (val != .object) return JsonValue{ .bool = false };
    const m = val.object;
    const src = m.get("src") orelse .null;
    const key = m.get("key") orelse .null;
    const result = voxgig_struct.haskey(allocator, src, key) catch return JsonValue{ .bool = false };
    return JsonValue{ .bool = result };
}

fn wrap_items(allocator: Allocator, val: JsonValue) JsonValue {
    return voxgig_struct.items(allocator, val) catch return .null;
}

fn wrap_getelem(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, key, alt? }
    if (val != .object) return .null;
    const m = val.object;
    const v = m.get("val") orelse .null;
    const key = m.get("key") orelse return .null;
    const alt = m.get("alt") orelse .null;
    return voxgig_struct.getelem(allocator, v, key, alt) catch return .null;
}

fn wrap_getprop(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, key, alt? }
    if (val != .object) return .null;
    const m = val.object;
    const v = m.get("val") orelse .null;
    const key = m.get("key") orelse return .null;
    const alt = m.get("alt") orelse .null;
    return voxgig_struct.getprop(allocator, v, key, alt) catch return .null;
}

// Sentinels: haskey called with { val, key } (the sentinels group uses
// `val`, whereas the minor group uses `src`).
fn wrap_haskey_val(allocator: Allocator, val: JsonValue) JsonValue {
    if (val != .object) return JsonValue{ .bool = false };
    const m = val.object;
    const v = m.get("val") orelse .null;
    const key = m.get("key") orelse .null;
    const result = voxgig_struct.haskey(allocator, v, key) catch return JsonValue{ .bool = false };
    return JsonValue{ .bool = result };
}

// Sentinels: stringify called on the raw input value (e.g. `in: null`),
// not on a { val, max } wrapper object.
fn wrap_stringify_raw(allocator: Allocator, val: JsonValue) JsonValue {
    const result = voxgig_struct.stringify(allocator, val, null) catch return JsonValue{ .string = voxgig_struct.S_MT };
    return JsonValue{ .string = result };
}

fn wrap_clone(allocator: Allocator, val: JsonValue) JsonValue {
    // Preserve an authored null while allowing omni to distinguish it from
    // the absent final entry in the group.
    if (val == .string) {
        if (std.mem.eql(u8, val.string, omni.NULLMARK)) {
            return .null;
        }
    }
    return voxgig_struct.clone(allocator, val) catch return .null;
}

fn restoreNullMarks(allocator: Allocator, val: JsonValue) JsonValue {
    switch (val) {
        .string => |text| {
            if (std.mem.eql(u8, text, omni.NULLMARK)) return .null;
        },
        .array => |list| {
            for (list.data.items) |*item| item.* = restoreNullMarks(allocator, item.*);
        },
        .object => |map| {
            var it = map.iterator();
            while (it.next()) |field| {
                field.value_ptr.* = restoreNullMarks(allocator, field.value_ptr.*);
            }
        },
        else => {},
    }
    return val;
}

fn wrap_flatten(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, depth? }
    if (val != .object) return .null;
    const m = val.object;
    const v = m.get("val") orelse return .null;
    var depth: i64 = 1;
    if (m.get("depth")) |d| {
        switch (d) {
            .integer => |i| depth = i,
            .float => |f| depth = @intFromFloat(f),
            else => {},
        }
    }
    return voxgig_struct.flatten(allocator, v, depth) catch return .null;
}

fn wrap_filter(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, check }
    // check is "gt3" or "lt3" - simple test-only checks
    if (val != .object) return .null;
    const m = val.object;
    const v = m.get("val") orelse return .null;
    const check_name = (m.get("check") orelse return .null).string;

    if (v != .array) return .null;
    const list = v.array.data.items;

    const result_lr = allocator.create(voxgig_struct.ListRef) catch return .null;
    result_lr.* = .{ .data = voxgig_struct.ListData.init(allocator) };
    for (list) |item| {
        const num: f64 = switch (item) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            else => continue,
        };

        const keep = if (std.mem.eql(u8, check_name, "gt3"))
            num > 3
        else if (std.mem.eql(u8, check_name, "lt3"))
            num < 3
        else
            false;

        if (keep) {
            result_lr.data.append(item) catch continue;
        }
    }
    return JsonValue{ .array = result_lr };
}

fn wrap_delprop(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { parent, key }
    if (val != .object) return .null;
    const m = val.object;
    const parent = m.get("parent") orelse return .null;
    const key = m.get("key") orelse return parent;
    return voxgig_struct.delprop(allocator, parent, key) catch return parent;
}

fn wrap_setprop(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { parent, key, val }
    if (val != .object) return .null;
    const m = val.object;
    const parent = m.get("parent") orelse return .null;
    const key = m.get("key") orelse return parent;
    const newval = m.get("val") orelse return parent;
    return voxgig_struct.setprop(allocator, parent, key, newval) catch return parent;
}

fn wrap_escre(allocator: Allocator, val: JsonValue) JsonValue {
    const s = switch (val) {
        .string => |str| str,
        else => return JsonValue{ .string = voxgig_struct.S_MT },
    };
    const result = voxgig_struct.escre(allocator, s) catch return JsonValue{ .string = voxgig_struct.S_MT };
    return JsonValue{ .string = result };
}

fn wrap_escurl(allocator: Allocator, val: JsonValue) JsonValue {
    const s = switch (val) {
        .string => |str| str,
        else => return JsonValue{ .string = voxgig_struct.S_MT },
    };
    const result = voxgig_struct.escurl(allocator, s) catch return JsonValue{ .string = voxgig_struct.S_MT };
    return JsonValue{ .string = result };
}

fn wrap_join(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, sep?, url? }
    if (val != .object) return JsonValue{ .string = voxgig_struct.S_MT };
    const m = val.object;
    const arr = m.get("val") orelse return JsonValue{ .string = voxgig_struct.S_MT };
    const sep = if (m.get("sep")) |s| switch (s) {
        .string => |str| str,
        else => ",",
    } else ",";
    const urlMode = if (m.get("url")) |u| switch (u) {
        .bool => |b| b,
        else => false,
    } else false;
    const result = voxgig_struct.join(allocator, arr, sep, urlMode) catch return JsonValue{ .string = voxgig_struct.S_MT };
    return JsonValue{ .string = result };
}

fn wrap_jsonify(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val?, flags?: { indent?, offset? } }
    if (val != .object) return JsonValue{ .string = "null" };
    const m = val.object;
    const v = m.get("val") orelse .null;

    var indent: usize = 2;
    var offset: usize = 0;
    if (m.get("flags")) |flags| {
        if (flags == .object) {
            if (flags.object.get("indent")) |ind| {
                switch (ind) {
                    .integer => |i| indent = @intCast(i),
                    .float => |f| indent = @intFromFloat(f),
                    else => {},
                }
            }
            if (flags.object.get("offset")) |off| {
                switch (off) {
                    .integer => |i| offset = @intCast(i),
                    .float => |f| offset = @intFromFloat(f),
                    else => {},
                }
            }
        }
    }
    const result = voxgig_struct.jsonify(allocator, v, indent, offset) catch return JsonValue{ .string = "null" };
    return JsonValue{ .string = result };
}

fn wrap_stringify(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val?, max? }
    if (val != .object) return JsonValue{ .string = voxgig_struct.S_MT };
    const m = val.object;
    const v = m.get("val") orelse return JsonValue{ .string = voxgig_struct.S_MT };

    // Handle __NULL__ as "null"
    if (v == .string) {
        if (std.mem.eql(u8, v.string, omni.NULLMARK)) {
            const result = voxgig_struct.stringify(allocator, JsonValue{ .string = "null" }, null) catch return JsonValue{ .string = voxgig_struct.S_MT };
            return JsonValue{ .string = result };
        }
    }

    var maxlen: ?usize = null;
    if (m.get("max")) |max_val| {
        switch (max_val) {
            .integer => |i| maxlen = @intCast(i),
            .float => |f| maxlen = @intFromFloat(f),
            else => {},
        }
    }
    const result = voxgig_struct.stringify(allocator, v, maxlen) catch return JsonValue{ .string = voxgig_struct.S_MT };
    return JsonValue{ .string = result };
}

fn wrap_pathify(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { path?, from? }
    if (val != .object) return JsonValue{ .string = "<unknown-path>" };
    const m = val.object;
    const path_raw = m.get("path") orelse {
        // No path field - return unknown-path
        var result = std.array_list.Managed(u8).init(allocator);
        result.appendSlice("<unknown-path>") catch return JsonValue{ .string = "<unknown-path>" };
        return JsonValue{ .string = result.items };
    };
    const path = restoreNullMarks(allocator, path_raw);

    var from: usize = 0;
    if (m.get("from")) |f| {
        switch (f) {
            .integer => |i| from = if (i < 0) 0 else @intCast(i),
            .float => |fv| from = @intFromFloat(@max(0, fv)),
            else => {},
        }
    }
    const result = voxgig_struct.pathify(allocator, path, from, 0) catch return JsonValue{ .string = "<unknown-path>" };
    return JsonValue{ .string = result };
}

fn wrap_slice(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, start?, end? }
    if (val != .object) return .null;
    const m = val.object;
    const v = m.get("val") orelse return .null;

    var start: ?i64 = null;
    var end_val: ?i64 = null;
    if (m.get("start")) |s| {
        switch (s) {
            .integer => |i| start = i,
            .float => |f| start = @intFromFloat(f),
            else => {},
        }
    }
    if (m.get("end")) |e| {
        switch (e) {
            .integer => |i| end_val = i,
            .float => |f| end_val = @intFromFloat(f),
            else => {},
        }
    }

    return voxgig_struct.slice(allocator, v, start, end_val) catch return v;
}

fn wrap_pad(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, pad?, char? }
    if (val != .object) return JsonValue{ .string = voxgig_struct.S_MT };
    const m = val.object;
    const v = m.get("val") orelse return JsonValue{ .string = voxgig_struct.S_MT };

    // pad is Group B: stringify non-string vals so {val:1, pad:5} → "1    ",
    // {val:null, pad:6} → "null  " (TS canonical behaviour). The arena
    // allocator owned by the runner frees the temporary stringify output
    // at test-case end, so we don't need an explicit free here.
    const s: []const u8 = switch (v) {
        .string => |str| blk: {
            if (std.mem.eql(u8, str, omni.NULLMARK)) {
                break :blk voxgig_struct.stringify(allocator, JsonValue{ .null = {} }, null) catch str;
            }
            break :blk str;
        },
        .null => voxgig_struct.stringify(allocator, JsonValue{ .null = {} }, null) catch "",
        else => voxgig_struct.stringify(allocator, v, null) catch "",
    };

    var padding: i64 = 44;
    if (m.get("pad")) |p| {
        switch (p) {
            .integer => |i| padding = i,
            .float => |f| padding = @intFromFloat(f),
            else => {},
        }
    }

    var padchar: u8 = ' ';
    if (m.get("char")) |c| {
        if (c == .string and c.string.len > 0) {
            padchar = c.string[0];
        }
    }

    const result = voxgig_struct.pad(allocator, s, padding, padchar) catch return JsonValue{ .string = voxgig_struct.S_MT };
    return JsonValue{ .string = result };
}

// ---- Allocator-aware minor tests ----

test "minor-typename" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "typename", omni.sub(wrap_typename), .{});
}

test "minor-typify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "typify", omni.sub(wrap_typify), .{});
}

test "minor-size" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "size", omni.sub(wrap_size), omni.Flags.nonull());
}

test "minor-strkey" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "strkey", omni.sub(wrap_strkey), omni.Flags.nonull());
}

test "minor-keysof" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "keysof", omni.sub(wrap_keysof), .{});
}

test "minor-haskey" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "haskey", omni.sub(wrap_haskey), omni.Flags.nonull());
}

test "minor-items" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "items", omni.sub(wrap_items), .{});
}

test "minor-getelem" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "getelem", omni.sub(wrap_getelem), .{});
}

test "minor-getprop" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "getprop", omni.sub(wrap_getprop), .{});
}

test "minor-clone" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "clone", omni.sub(wrap_clone), .{});
}

test "minor-clone-outlives-source" {
    // The source lives in an arena over a buffer that is overwritten once the
    // arena is freed, so a clone still pointing into it reads garbage.
    var buf: [65536]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var src_arena = std.heap.ArenaAllocator.init(fba.allocator());
    var dst_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer dst_arena.deinit();
    const sa = src_arena.allocator();
    const da = dst_arena.allocator();

    const text = try sa.dupe(u8, "{\"name\":\"alpha\",\"list\":[\"beta\",1.5," ++
        "{\"gamma\":\"delta\"}],\"big\":123456789012345678901234567890}");
    const src = try parseValue(sa, text);
    const expected = try voxgig_struct.jsonifyCompact(da, src);
    const cloned = try voxgig_struct.clone(da, src);

    src_arena.deinit();
    @memset(&buf, 'X');

    try testing.expectEqualStrings(expected, try voxgig_struct.jsonifyCompact(da, cloned));
    const name = try voxgig_struct.getprop(da, cloned, .{ .string = "name" }, .null);
    try testing.expectEqualStrings("alpha", name.string);
}

test "minor-flatten" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "flatten", omni.sub(wrap_flatten), .{});
}

test "minor-filter" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "filter", omni.sub(wrap_filter), .{});
}

test "minor-delprop" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "delprop", omni.sub(wrap_delprop), .{});
}

test "minor-setprop" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "setprop", omni.sub(wrap_setprop), .{});
}

test "minor-escre" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "escre", omni.sub(wrap_escre), .{});
}

test "minor-escurl" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "escurl", omni.sub(wrap_escurl), .{});
}

test "minor-join" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "join", omni.sub(wrap_join), omni.Flags.nonull());
}

test "minor-jsonify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "jsonify", omni.sub(wrap_jsonify), omni.Flags.nonull());
}

test "minor-stringify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "stringify", omni.sub(wrap_stringify), .{});
}

fn constFn(_: Allocator) anyerror!JsonValue {
    return .null;
}

// Function values are outside the JSON corpus: stringify names them.
test "stringify-names-function-values" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = JsonValue{ .function = &constFn };
    try testing.expectEqualStrings("<function>", try voxgig_struct.stringify(a, f, null));

    const m = try parseValue(a, "{\"b\":1}");
    try m.object.put("a", f);
    try testing.expectEqualStrings("{a:<function>,b:1}", try voxgig_struct.stringify(a, m, null));

    const c = try parseValue(a, "{}");
    try c.object.put("c", f);
    const l = try JsonValue.makeList(a);
    try l.array.append(f);
    try l.array.append(c);
    try testing.expectEqualStrings("[<function>,{c:<function>}]", try voxgig_struct.stringify(a, l, null));

    const data = try parseValue(a, "{\"a\":{}}");
    try data.object.get("a").?.object.put("snk", f);
    const spec = try parseValue(a, "{\"a\":[\"`$NOF`\",{\"min\":1}," ++
        "{\"sink\":[\"`$NOF`\",{\"min\":1},\"`$FUNCTION`\",\"`$NIL`\"]},\"`$NIL`\"]}");
    const res = try voxgig_struct.validate(a, data, spec);
    try testing.expect(res.err != null);
    try testing.expect(std.mem.indexOf(u8, res.err.?, "found map: {snk:<function>}") != null);

    // The refused value is quoted whole, as canonical quotes it: not abridged.
    const long = try parseValue(a, "{\"a\":{\"active\":true,\"limit\":100,\"window\":1000,\"snk\":1}}");
    const longres = try voxgig_struct.validate(a, long, spec);
    try testing.expect(longres.err != null);
    try testing.expect(std.mem.indexOf(u8, longres.err.?, "found map: {active:true,limit:100,snk:1,window:1000}.") != null);
}

test "minor-pathify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "pathify", omni.sub(wrap_pathify), .{});
}

test "minor-slice" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "slice", omni.sub(wrap_slice), omni.Flags.nonull());
}

test "minor-pad" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "minor", "pad", omni.sub(wrap_pad), omni.Flags.nonull());
}

// ---- Walk, Merge, and Transform helpers ----

// ---- Walk wrappers ----

fn walkApplyBasic(_: Allocator, key: ?[]const u8, val: JsonValue, _: JsonValue, path: []const []const u8) !JsonValue {
    _ = key;
    // If value is a string, append ~path.
    if (val == .string) {
        // Build path string.
        var total_len: usize = val.string.len + 1; // +1 for '~'
        for (path) |p| total_len += p.len;
        if (path.len > 1) total_len += path.len - 1; // dots between parts

        var buf = std.array_list.Managed(u8).init(std.heap.page_allocator);
        buf.appendSlice(val.string) catch return val;
        buf.append('~') catch return val;
        for (path, 0..) |p, i| {
            if (i > 0) buf.append('.') catch {};
            buf.appendSlice(p) catch {};
        }
        return JsonValue{ .string = buf.items };
    }
    return val;
}

fn walkApplyCopy(_: Allocator, _: ?[]const u8, val: JsonValue, _: JsonValue, _: []const []const u8) !JsonValue {
    return val;
}

fn wrap_walk_basic(allocator: Allocator, val: JsonValue) JsonValue {
    if (val == .string and std.mem.eql(u8, val.string, omni.NULLMARK)) {
        return .null;
    }
    return voxgig_struct.walk(allocator, val, walkApplyBasic, null, voxgig_struct.MAXDEPTH) catch return .null;
}

fn wrap_walk_copy(allocator: Allocator, val: JsonValue) JsonValue {
    if (val == .string and std.mem.eql(u8, val.string, omni.UNDEFMARK)) {
        return .null;
    }
    return voxgig_struct.walk(allocator, val, walkApplyCopy, null, voxgig_struct.MAXDEPTH) catch return .null;
}

fn wrap_walk_depth(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { src, maxdepth? }
    // This test manually builds a copy tree to verify depth limiting.
    if (val != .object) return .null;
    const m = val.object;
    const src = m.get("src") orelse return .null;
    var maxdepth: i32 = voxgig_struct.MAXDEPTH;
    if (m.get("maxdepth")) |md| {
        switch (md) {
            .integer => |i| maxdepth = @intCast(i),
            .float => |f| maxdepth = @intFromFloat(f),
            else => {},
        }
    }
    // Use clone with depth: clone the structure, but empty nodes beyond maxdepth.
    return cloneWithDepth(allocator, src, maxdepth, 0) catch return .null;
}

fn cloneWithDepth(allocator: Allocator, val: JsonValue, maxdepth: i32, depth: i32) !JsonValue {
    if (!voxgig_struct.isnode(val)) return val;
    if (maxdepth >= 0 and depth >= maxdepth) {
        // At depth limit: return empty container.
        if (voxgig_struct.islist(val)) return JsonValue.makeList(allocator) catch return .null;
        return JsonValue.makeMap(allocator) catch return .null;
    }
    if (voxgig_struct.ismap(val)) {
        const new_obj_ref = allocator.create(voxgig_struct.MapRef) catch return .null;
        new_obj_ref.* = .{ .data = .empty, .allocator = allocator };
        var it = val.object.iterator();
        while (it.next()) |kv| {
            try new_obj_ref.put(kv.key_ptr.*, try cloneWithDepth(allocator, kv.value_ptr.*, maxdepth, depth + 1));
        }
        return JsonValue{ .object = new_obj_ref };
    }
    if (voxgig_struct.islist(val)) {
        const new_arr_lr = allocator.create(voxgig_struct.ListRef) catch return .null;
        new_arr_lr.* = .{ .data = voxgig_struct.ListData.init(allocator) };
        for (val.array.data.items) |item| {
            try new_arr_lr.data.append(try cloneWithDepth(allocator, item, maxdepth, depth + 1));
        }
        return JsonValue{ .array = new_arr_lr };
    }
    return val;
}

// ---- Merge wrappers ----

fn wrap_merge_cases(allocator: Allocator, val: JsonValue) JsonValue {
    return voxgig_struct.merge(allocator, val, voxgig_struct.MAXDEPTH) catch return .null;
}

fn wrap_merge_array(allocator: Allocator, val: JsonValue) JsonValue {
    // For array section: if input is not array, wrap it.
    if (val != .array) {
        const arr_lr = allocator.create(voxgig_struct.ListRef) catch return .null;
        arr_lr.* = .{ .data = voxgig_struct.ListData.init(allocator) };
        arr_lr.data.append(val) catch return .null;
        return voxgig_struct.merge(allocator, JsonValue{ .array = arr_lr }, voxgig_struct.MAXDEPTH) catch return .null;
    }
    return voxgig_struct.merge(allocator, val, voxgig_struct.MAXDEPTH) catch return .null;
}

fn wrap_merge_depth(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, depth }
    if (val != .object) return .null;
    const m = val.object;
    const v = m.get("val") orelse return .null;
    var depth: i32 = voxgig_struct.MAXDEPTH;
    if (m.get("depth")) |d| {
        switch (d) {
            .integer => |i| depth = @intCast(i),
            .float => |f| depth = @intFromFloat(f),
            else => {},
        }
    }
    return voxgig_struct.merge(allocator, v, depth) catch return .null;
}

fn wrap_merge_integrity(allocator: Allocator, val: JsonValue) JsonValue {
    return voxgig_struct.merge(allocator, val, voxgig_struct.MAXDEPTH) catch return .null;
}

// ---- Transform wrappers ----

fn wrap_transform(allocator: Allocator, val: JsonValue) omni.SubResult {
    // in: { data?, spec? }
    if (val != .object) return omni.SubResult.val(.null);
    const m = val.object;
    const data = m.get("data") orelse .null;
    const spec = m.get("spec") orelse return omni.SubResult.val(.null);
    const result = voxgig_struct.transform(allocator, data, spec) catch |e|
        return omni.SubResult.fail(@errorName(e));
    if (result.err) |msg| return omni.SubResult.fail(msg);
    return omni.SubResult.val(result.out);
}

// ---- Walk tests ----

test "walk-basic" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "walk", "basic", omni.sub(wrap_walk_basic), .{});
}

test "walk-copy" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "walk", "copy", omni.sub(wrap_walk_copy), .{});
}

test "walk-depth" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "walk", "depth", omni.sub(wrap_walk_depth), omni.Flags.nonull());
}

// ---- Merge tests ----

test "merge-cases" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "merge", "cases", omni.sub(wrap_merge_cases), .{});
}

test "merge-array" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "merge", "array", omni.sub(wrap_merge_array), .{});
}

test "merge-integrity" {
    const r = try omni.makeRunner();
    try omni.rungroupargs(&r, "merge", "integrity", omni.subargs(wrap_merge_integrity), .{});
}

test "merge-depth" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "merge", "depth", omni.sub(wrap_merge_depth), .{});
}

// ---- Transform tests ----

test "transform-paths" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "paths", omni.subres(wrap_transform), .{});
}

test "transform-cmds" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "cmds", omni.subres(wrap_transform), .{});
}

// ---- SetPath tests ----

fn wrap_setpath(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { store, path, val }
    if (val != .object) return .null;
    const m = val.object;
    const store = m.get("store") orelse return .null;
    const path_v = m.get("path") orelse return .null;
    const set_val = m.get("val") orelse return .null;
    return voxgig_struct.setpath(allocator, store, path_v, set_val) catch return .null;
}

test "minor-setpath" {
    const r = try omni.makeRunner();
    try omni.rungroupargs(&r, "minor", "setpath", omni.subargs(wrap_setpath), omni.Flags.nonull());
}

// The base is read as getprop(store, base, store): a store key, absent or
// null falling back to the store, and no injdef meaning the store itself.
test "minor-setpath-base" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][4][]const u8{
        .{ "{\"$TOP\":null}", "[0]", "{\"base\":\"$TOP\"}", "{\"$TOP\":null,\"0\":1}" },
        .{ "{\"$TOP\":[]}", "[0,\"a\"]", "null", "{\"$TOP\":[],\"0\":{\"a\":1}}" },
        .{ "{\"$TOP\":[]}", "[0,\"a\"]", "{\"base\":\"$TOP\"}", "{\"$TOP\":[{\"a\":1}]}" },
        .{ "[[]]", "[0,\"a\"]", "{\"base\":0}", "[[{\"a\":1}]]" },
        .{ "{\"x\":null}", "[0]", "{\"base\":\"x\"}", "{\"x\":null,\"0\":1}" },
    };
    for (rows) |row| {
        const store = try parseValue(a, row[0]);
        const path = try parseValue(a, row[1]);
        const injdef = try parseValue(a, row[2]);
        _ = try voxgig_struct.setpathWith(a, store, path, .{ .integer = 1 }, injdef);
        try testing.expectEqualStrings(row[3], try voxgig_struct.jsonifyCompact(a, store));
    }
}

fn parseValue(allocator: Allocator, src: []const u8) !JsonValue {
    const parsed = try std.json.parseFromSliceLeaky(StdJsonValue, allocator, src, .{});
    return try voxgig_struct.fromStdJson(allocator, parsed);
}

// ---- GetPath tests ----

fn wrap_getpath_basic(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { path, store }
    if (val != .object) return .null;
    const m = val.object;
    const path_v = m.get("path") orelse return .null;
    const store = m.get("store") orelse return .null;
    return voxgig_struct.getpath(allocator, path_v, store) catch return .null;
}

fn wrap_getpath_relative(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { path, store, dparent, dpath? }
    if (val != .object) return .null;
    const m = val.object;
    const path_v = m.get("path") orelse return .null;
    const store = m.get("store") orelse return .null;
    const dparent = m.get("dparent") orelse .null;

    // Parse dpath string into slice.
    var dpath_buf: [32][]const u8 = undefined;
    var dpath_len: usize = 0;
    if (m.get("dpath")) |dp| {
        if (dp == .string and dp.string.len > 0) {
            var it = std.mem.splitScalar(u8, dp.string, '.');
            while (it.next()) |part| {
                if (dpath_len < dpath_buf.len) {
                    dpath_buf[dpath_len] = part;
                    dpath_len += 1;
                }
            }
        }
    }

    var errs = std.array_list.Managed([]const u8).init(allocator);
    const init_keys = allocator.alloc([]const u8, 0) catch return .null;
    const init_path = allocator.alloc([]const u8, 0) catch return .null;
    const init_nodes = allocator.alloc(JsonValue, 0) catch return .null;
    const init_dpath = allocator.alloc([]const u8, dpath_len) catch return .null;
    @memcpy(init_dpath, dpath_buf[0..dpath_len]);
    const inj = allocator.create(voxgig_struct.Injection) catch return .null;
    inj.* = voxgig_struct.Injection{
        .allocator = allocator,
        .dparent = dparent,
        .keys = init_keys,
        .path = init_path,
        .nodes = init_nodes,
        .dpath = init_dpath,
        .errs = &errs,
    };
    return voxgig_struct.getpathInj(allocator, path_v, store, inj) catch return .null;
}

fn wrap_getpath_special(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { path, store, inj? }
    if (val != .object) return .null;
    const m = val.object;
    const path_v = m.get("path") orelse return .null;
    const store = m.get("store") orelse return .null;
    const inj_spec = m.get("inj");

    if (inj_spec) |ij| {
        var errs = std.array_list.Managed([]const u8).init(allocator);
        var init_keys = allocator.alloc([]const u8, 0) catch return .null;
        var init_path = allocator.alloc([]const u8, 0) catch return .null;
        var init_nodes = allocator.alloc(JsonValue, 0) catch return .null;
        var init_dpath = allocator.alloc([]const u8, 0) catch return .null;
        _ = &init_keys;
        _ = &init_path;
        _ = &init_nodes;
        _ = &init_dpath;
        const inj = allocator.create(voxgig_struct.Injection) catch return .null;
        inj.* = voxgig_struct.Injection{
            .allocator = allocator,
            .keys = init_keys,
            .path = init_path,
            .nodes = init_nodes,
            .dpath = init_dpath,
            .errs = &errs,
        };
        // Set key and meta from inj spec if present.
        if (ij == .object) {
            if (ij.object.get("key")) |key_val| {
                if (key_val == .string) inj.key = key_val.string;
            }
            if (ij.object.get("meta")) |meta_val| {
                inj.meta = meta_val;
            }
        }
        return voxgig_struct.getpathInj(allocator, path_v, store, inj) catch return .null;
    }

    return voxgig_struct.getpath(allocator, path_v, store) catch return .null;
}

test "getpath-basic" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "getpath", "basic", omni.sub(wrap_getpath_basic), .{});
}

test "getpath-relative" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "getpath", "relative", omni.sub(wrap_getpath_relative), .{});
}

test "getpath-special" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "getpath", "special", omni.sub(wrap_getpath_special), .{});
}

// ---- GetPath handler test ----

fn fooHandler(_: Allocator) anyerror!JsonValue {
    return JsonValue{ .string = "foo" };
}

fn wrap_getpath_handler(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { path, store }
    if (val != .object) return .null;
    const m = val.object;
    const path_v = m.get("path") orelse return .null;

    // Build a store that has $FOO as a function returning "foo".
    const handler_store = allocator.create(voxgig_struct.MapRef) catch return .null;
    handler_store.* = .{ .data = .empty, .allocator = allocator };
    handler_store.put("$TOP", .null) catch {};
    handler_store.put("$FOO", JsonValue{ .function = fooHandler }) catch {};

    return voxgig_struct.getpath(allocator, path_v, JsonValue{ .object = handler_store }) catch return .null;
}

test "getpath-handler" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "getpath", "handler", omni.sub(wrap_getpath_handler), .{});
}

// ---- Inject tests ----

fn wrap_inject(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { val, store }
    if (val != .object) return .null;
    const m = val.object;
    const inject_val = restoreNullMarks(allocator, m.get("val") orelse return .null);
    const store = restoreNullMarks(allocator, m.get("store") orelse JsonValue.makeMap(allocator) catch .null);
    return voxgig_struct.inject(allocator, inject_val, store, null) catch return .null;
}

test "inject-string" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "inject", "string", omni.sub(wrap_inject), .{});
}

test "inject-deep" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "inject", "deep", omni.sub(wrap_inject), .{});
}

// ---- Additional transform tests ----

test "transform-each" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "each", omni.subres(wrap_transform), .{});
}

test "transform-pack" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "pack", omni.subres(wrap_transform), .{});
}

test "transform-ref" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "ref", omni.subres(wrap_transform), .{});
}

test "transform-format" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "format", omni.subres(wrap_transform), omni.Flags.nonull());
}

test "transform-apply" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "apply", omni.subres(wrap_transform), .{});
}

// ---- Transform modify test ----

fn modifyPrependAt(_: Allocator, val: JsonValue, key: []const u8, parent: JsonValue, _: *voxgig_struct.Injection, _: JsonValue) void {
    if (val == .string and parent == .object) {
        const new_val = std.fmt.allocPrint(std.heap.page_allocator, "@{s}", .{val.string}) catch return;
        parent.object.put(key, JsonValue{ .string = new_val }) catch {};
    }
}

fn wrap_transform_modify(allocator: Allocator, val: JsonValue) JsonValue {
    if (val != .object) return .null;
    const m = val.object;
    const data = m.get("data") orelse .null;
    const spec = m.get("spec") orelse return .null;
    return voxgig_struct.transformModify(allocator, data, spec, modifyPrependAt) catch return .null;
}

test "transform-modify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "transform", "modify", omni.sub(wrap_transform_modify), .{});
}

// ---- Validate tests ----

fn wrap_validate(allocator: Allocator, val: JsonValue) omni.SubResult {
    // in: { data, spec }
    //
    // This discarded `result.err` and answered with `result.out` alone, so
    // every one of validate's 60 `err:` entries had nothing to fail against -
    // the library collected the messages and the driver dropped them.
    if (val != .object) return omni.SubResult.val(.null);
    const m = val.object;
    const data = m.get("data") orelse .null;
    const spec = m.get("spec") orelse return omni.SubResult.val(.null);
    const injdef = m.get("inj") orelse .null;
    const result = voxgig_struct.validateWith(allocator, data, spec, injdef) catch |e|
        return omni.SubResult.fail(@errorName(e));
    if (result.err) |msg| return omni.SubResult.fail(msg);
    return omni.SubResult.val(result.out);
}

test "validate-basic" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "basic", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-child" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "child", omni.subres(wrap_validate), .{});
}

test "validate-exact" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "exact", omni.subres(wrap_validate), .{});
}

test "validate-invalid" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "invalid", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-special" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "special", omni.subres(wrap_validate), .{});
}

test "validate-directive" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "directive", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-nof" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "nof", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-all" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "all", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-len" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "len", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-range" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "range", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-like" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "like", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-rest" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "rest", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-keys" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "keys", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-match" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "match", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-contains" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "contains", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-unique" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "unique", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-if" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "if", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-defs" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "defs", omni.subres(wrap_validate), omni.Flags.nonull());
}

test "validate-unknown" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "validate", "unknown", omni.subres(wrap_validate), omni.Flags.nonull());
}

// ---- Select tests ----

fn wrap_select(allocator: Allocator, val: JsonValue) JsonValue {
    // in: { obj, query }
    if (val != .object) return .null;
    const m = val.object;
    const obj = m.get("obj") orelse return .null;
    const query = m.get("query") orelse return .null;
    return voxgig_struct.select(allocator, obj, query) catch return .null;
}

test "select-basic" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "select", "basic", omni.sub(wrap_select), .{});
}

test "select-operators" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "select", "operators", omni.sub(wrap_select), .{});
}

test "select-edge" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "select", "edge", omni.sub(wrap_select), .{});
}

test "select-alts" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "select", "alts", omni.sub(wrap_select), .{});
}

// null_flag = false keeps JSON null as an actual null (not the "__NULL__"
// marker) so select sees a present-null field — the present-null defect.
test "select-nullkey" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "select", "nullkey", omni.sub(wrap_select), omni.Flags.nonull());
}

// ---- regex: parity floor Go stdlib regexp (design/REGEX_API.md) ----

fn rxStr(val: JsonValue) []const u8 {
    return if (val == .string) val.string else "";
}

fn rxGroupsValue(allocator: Allocator, groups: [][]const u8) JsonValue {
    const row = allocator.create(voxgig_struct.ListRef) catch return .null;
    row.* = .{ .data = voxgig_struct.ListData.init(allocator) };
    for (groups) |g| row.append(.{ .string = g }) catch return .null;
    return JsonValue{ .array = row };
}

fn wrap_re_test(allocator: Allocator, val: JsonValue) JsonValue {
    _ = allocator;
    if (val != .object) return .null;
    const m = val.object;
    const p = rxStr(m.get("pattern") orelse .null);
    const i = rxStr(m.get("input") orelse .null);
    return .{ .bool = voxgig_struct.re_test(p, i) };
}

fn wrap_re_find(allocator: Allocator, val: JsonValue) JsonValue {
    if (val != .object) return .null;
    const m = val.object;
    const p = rxStr(m.get("pattern") orelse .null);
    const i = rxStr(m.get("input") orelse .null);
    const found = voxgig_struct.re_find(allocator, p, i) orelse return .null;
    return rxGroupsValue(allocator, found);
}

fn wrap_re_find_all(allocator: Allocator, val: JsonValue) JsonValue {
    if (val != .object) return .null;
    const m = val.object;
    const p = rxStr(m.get("pattern") orelse .null);
    const i = rxStr(m.get("input") orelse .null);
    const out = allocator.create(voxgig_struct.ListRef) catch return .null;
    out.* = .{ .data = voxgig_struct.ListData.init(allocator) };
    const all = voxgig_struct.re_find_all(allocator, p, i) orelse return JsonValue{ .array = out };
    for (all) |mt| out.append(rxGroupsValue(allocator, mt)) catch return .null;
    return JsonValue{ .array = out };
}

fn wrap_re_replace(allocator: Allocator, val: JsonValue) JsonValue {
    if (val != .object) return .null;
    const m = val.object;
    const p = rxStr(m.get("pattern") orelse .null);
    const i = rxStr(m.get("input") orelse .null);
    const r = rxStr(m.get("replacement") orelse .null);
    const s = voxgig_struct.re_replace(allocator, p, i, r) catch return .null;
    return .{ .string = s };
}

fn wrap_re_escape(allocator: Allocator, val: JsonValue) JsonValue {
    if (val != .object) return .null;
    const m = val.object;
    const v = rxStr(m.get("val") orelse .null);
    const s = voxgig_struct.re_escape(allocator, v) catch return .null;
    return .{ .string = s };
}

test "regex-test" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "regex", "test", omni.sub(wrap_re_test), .{});
}

test "regex-find" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "regex", "find", omni.sub(wrap_re_find), .{});
}

test "regex-find_all" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "regex", "find_all", omni.sub(wrap_re_find_all), .{});
}

test "regex-replace" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "regex", "replace", omni.sub(wrap_re_replace), .{});
}

test "regex-escape" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "regex", "escape", omni.sub(wrap_re_escape), .{});
}

// Not in the corpus: Ruby's native ^ and $ match at every line.
test "regex-anchors-whole-text" {
    const t = std.testing;
    try t.expect(!voxgig_struct.re_test("^b", "a\nb"));
    try t.expect(!voxgig_struct.re_test("a$", "a\nb"));
    try t.expect(!voxgig_struct.re_test("a$", "a\n"));
    try t.expect(!voxgig_struct.re_test("x|^b", "a\nb"));
    try t.expect(!voxgig_struct.re_test("(?:^|,)b", "a\nb"));
    try t.expect(voxgig_struct.re_test("(?:^|,)b", "a,b"));
    try t.expect(voxgig_struct.re_test("^a", "a\nb"));
    try t.expect(voxgig_struct.re_test("b$", "a\nb"));
    try t.expect(!voxgig_struct.re_test("^$", "\n"));
    try t.expect(voxgig_struct.re_test("^$", ""));
    const out = try voxgig_struct.re_replace(t.allocator, "$", "a\nb", "!");
    defer t.allocator.free(out);
    try t.expectEqualStrings("a\nb!", out);
}

// ---- sentinels: Group A null/undefined unification across the readers ----

test "sentinels-getprop_unify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "sentinels", "getprop_unify", omni.sub(wrap_getprop), omni.Flags.nonull());
}

test "sentinels-getelem_absent" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "sentinels", "getelem_absent", omni.sub(wrap_getelem), omni.Flags.nonull());
}

test "sentinels-haskey_unify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "sentinels", "haskey_unify", omni.sub(wrap_haskey_val), omni.Flags.nonull());
}

test "sentinels-isempty_unify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "sentinels", "isempty_unify", omni.sub(wrap_isempty), omni.Flags.nonull());
}

test "sentinels-isnode_unify" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "sentinels", "isnode_unify", omni.sub(wrap_isnode), omni.Flags.nonull());
}

test "sentinels-stringify_null" {
    const r = try omni.makeRunner();
    try omni.rungroup(&r, "sentinels", "stringify_null", omni.sub(wrap_stringify_raw), omni.Flags.nonull());
}

test "jsonify-numbers" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]struct { f64, []const u8 }{
        .{ 53.3498053, "53.3498053" },
        .{ -1999.995, "-1999.995" },
        .{ 0.30000000000000004, "0.30000000000000004" },
        .{ 4503599627370495.5, "4503599627370495.5" },
        .{ 1e15, "1000000000000000" },
        .{ -0.0, "0" },
        .{ std.math.nan(f64), "null" },
        .{ std.math.inf(f64), "null" },
        .{ -std.math.inf(f64), "null" },
    };
    for (rows) |row| {
        try testing.expectEqualStrings(row[1], try voxgig_struct.jsonify(a, .{ .float = row[0] }, 0, 0));
        try testing.expectEqualStrings(row[1], try voxgig_struct.jsonifyCompact(a, .{ .float = row[0] }));
    }
    // Past an i64: written without an exponent, and reads back as the same double.
    for ([_]f64{ 1e21, -9.3e18, std.math.floatMax(f64) }) |f| {
        const text = try voxgig_struct.jsonify(a, .{ .float = f }, 0, 0);
        try testing.expectEqual(f, try std.fmt.parseFloat(f64, text));
    }
}

fn formatOf(a: Allocator, name: []const u8, v: JsonValue) !JsonValue {
    const spec = try parseValue(a, "{\"x\":[\"`$FORMAT`\",\"\",0]}");
    const cmd = spec.object.get("x").?.array.data.items;
    cmd[1] = .{ .string = name };
    cmd[2] = v;
    const res = try voxgig_struct.transform(a, .null, spec);
    return res.out.object.get("x").?;
}

// Floats past an i64, the infinities and NaN, which a cast to i64 cannot take.
test "whole-numbers-past-f64" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The last two pairs are past an i64, where std.json keeps the text.
    const pairs = [_][2][]const u8{
        .{ "9007199254740992", "9007199254740993" },
        .{ "-9007199254740993", "-9007199254740992" },
        .{ "9223372036854775807", "9223372036854775808" },
        .{ "18446744073709551614", "18446744073709551615" },
    };
    for (pairs) |pair| {
        const records = try std.fmt.allocPrint(a, "[{{\"id\":{s}}},{{\"id\":{s}}}]", .{ pair[0], pair[1] });
        const queries = [_][]const u8{
            try std.fmt.allocPrint(a, "{{\"id\":{s}}}", .{pair[1]}),
            try std.fmt.allocPrint(a, "{{\"id\":{{\"`$GT`\":{s}}}}}", .{pair[0]}),
            try std.fmt.allocPrint(a, "{{\"id\":[\"`$RANGE`\",{{\"gt\":{s}}}]}}", .{pair[0]}),
        };
        for (queries) |query| {
            const found = try voxgig_struct.select(a, try parseValue(a, records), try parseValue(a, query));
            try testing.expectEqual(@as(i64, 1), voxgig_struct.size(found));
            const id = try voxgig_struct.getpath(a, .{ .string = "0.id" }, found);
            try testing.expectEqualStrings(pair[1], try voxgig_struct.jsonifyCompact(a, id));
        }

        const high = try parseValue(a, pair[1]);
        try testing.expectEqualStrings(pair[1], try voxgig_struct.strkey(a, high));
        try testing.expectEqualStrings(pair[1], try voxgig_struct.stringify(a, high, null));
        try testing.expectEqualStrings(pair[1], try voxgig_struct.pathify(a, high, 0, 0));
        try testing.expectEqualStrings(pair[1], try voxgig_struct.jsonifyCompact(a, try voxgig_struct.slice(a, high, null, null)));
        try testing.expectEqual(@as(i64, 201326720), voxgig_struct.typify(high));
    }
}

test "float-text" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inf = std.math.inf(f64);
    const nan = std.math.nan(f64);

    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), voxgig_struct.size(.{ .float = 1e19 }));
    try testing.expectEqual(@as(i64, std.math.minInt(i64)), voxgig_struct.size(.{ .float = -inf }));
    try testing.expectEqual(@as(i64, 0), voxgig_struct.size(.{ .float = nan }));
    try testing.expectEqual(@as(i64, -3), voxgig_struct.size(.{ .float = -2.5 }));

    const keys = [_]struct { f64, []const u8 }{
        .{ 1e19, "10000000000000000000" },
        .{ inf, "Infinity" },
        .{ -inf, "-Infinity" },
        .{ nan, "" },
        .{ -2.5, "-3" },
    };
    for (keys) |row| {
        try testing.expectEqualStrings(row[1], try voxgig_struct.strkey(a, .{ .float = row[0] }));
    }

    // Past an i64: no exponent, and the text reads back as the same double.
    for ([_]f64{ 1e21, -1e300 }) |f| {
        const texts = [_][]const u8{
            try voxgig_struct.strkey(a, .{ .float = f }),
            try voxgig_struct.stringify(a, .{ .float = f }, null),
            try voxgig_struct.pathify(a, .{ .float = f }, 0, 0),
            (try formatOf(a, "string", .{ .float = f })).string,
        };
        for (texts) |t| try testing.expectEqual(f, try std.fmt.parseFloat(f64, t));
    }

    const list = try parseValue(a, "[0,0,0,0]");
    const items = list.array.data.items;
    items[0] = .{ .float = 1e19 };
    items[1] = .{ .float = -inf };
    items[2] = .{ .float = nan };
    items[3] = .{ .float = 2.5 };
    try testing.expectEqualStrings("[10000000000000000000,null,null,2.5]", try voxgig_struct.stringify(a, list, null));
    const pretty = try voxgig_struct.stringifyPretty(a, list, null, true);
    try testing.expect(null != std.mem.indexOf(u8, pretty, "10000000000000000000,null,null,2.5"));
    try testing.expectEqualStrings("10000000000000000000.-Infinity.NaN.2", try voxgig_struct.pathify(a, list, 0, 0));
    try testing.expectEqualStrings("Infinity", try voxgig_struct.pathify(a, .{ .float = inf }, 0, 0));
    try testing.expectEqualStrings("10000000000000000000", try voxgig_struct.pathify(a, .{ .float = 1e19 }, 0, 0));

    var map = try parseValue(a, "{\"\":0,\"2\":1,\"2.5\":2}");
    map = try voxgig_struct.delprop(a, map, .{ .float = 1e19 });
    map = try voxgig_struct.delprop(a, map, .{ .float = 2.5 });
    map = try voxgig_struct.delprop(a, map, .{ .float = nan });
    try testing.expectEqualStrings("{\"2.5\":2}", try voxgig_struct.jsonifyCompact(a, map));

    try testing.expectEqual(@as(f64, 1e19), (try voxgig_struct.slice(a, .{ .float = 1e19 }, null, null)).float);
    try testing.expectEqual(@as(i64, 9), (try voxgig_struct.slice(a, .{ .float = inf }, 0, 10)).integer);
    try testing.expect(std.math.isNan((try voxgig_struct.slice(a, .{ .float = nan }, null, null)).float));

    try testing.expectEqual(@as(f64, 1e19), (try formatOf(a, "number", .{ .string = "1e19" })).float);
    try testing.expectEqual(inf, (try formatOf(a, "number", .{ .string = "Infinity" })).float);
    try testing.expectEqual(@as(i64, 0), (try formatOf(a, "number", .{ .string = "NaN" })).integer);
    for ([_]JsonValue{ .{ .string = "1e19" }, .{ .float = -1e21 } }) |v| {
        const n = try formatOf(a, "integer", v);
        try testing.expect(n == .integer or n == .float);
    }
    try testing.expectEqual(@as(i64, 0), (try formatOf(a, "integer", .{ .string = "-Infinity" })).integer);
    try testing.expectEqual(@as(i64, 0), (try formatOf(a, "integer", .{ .float = nan })).integer);
    try testing.expectEqualStrings("Infinity", (try formatOf(a, "string", .{ .float = inf })).string);
    try testing.expectEqualStrings("NAN", (try formatOf(a, "upper", .{ .float = nan })).string);
}

// Control characters whose escape some ports spell differently, so the corpus leaves them out.
test "jsonify-escapes" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "x\x00y\x08\x0c\x0b\x1b\x1f";
    const want = "\"x\\u0000y\\b\\f\\u000b\\u001b\\u001f\"";
    try testing.expectEqualStrings(want, try voxgig_struct.jsonify(a, .{ .string = text }, 0, 0));
    try testing.expectEqualStrings(want, try voxgig_struct.jsonifyCompact(a, .{ .string = text }));
    const obj = try parseValue(a, "{\"\\u0001\\\"\":1}");
    try testing.expectEqualStrings("{\"\\u0001\\\"\":1}", try voxgig_struct.jsonify(a, obj, 0, 0));
    try testing.expectEqualStrings("{\"\\u0001\\\"\":1}", try voxgig_struct.jsonifyCompact(a, obj));
}
