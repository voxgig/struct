// Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.

// Voxgig Struct
// =============
//
// Utility functions to manipulate in-memory JSON-like data structures.
// Zig port from the canonical TypeScript implementation.

const std = @import("std");
const Allocator = std.mem.Allocator;

// Keep std.json types for parsing at the boundary.
pub const StdJsonValue = std.json.Value;

// ============================================================================
// MapRef / ListRef — heap-allocated wrappers for pointer-stable mutations.
// All holders of the same *MapRef / *ListRef see mutations.
// ============================================================================

pub const MapData = std.array_hash_map.String(JsonValue);
pub const ListData = std.array_list.Managed(JsonValue);

pub const MapRef = struct {
    data: MapData,
    // 0.16 has no managed array hash map - only the unmanaged
    // std.array_hash_map.String - so the allocator that used to live inside
    // MapData lives here instead. Holding it on the ref rather than
    // threading it through every caller keeps this type's API, and so every
    // call site of it, exactly as it was.
    allocator: Allocator,

    pub fn get(self: *const MapRef, key: []const u8) ?JsonValue {
        return self.data.get(key);
    }

    pub fn put(self: *MapRef, key: []const u8, val: JsonValue) !void {
        try self.data.put(self.allocator, key, val);
    }

    pub fn count(self: *const MapRef) usize {
        return @intCast(self.data.count());
    }

    pub fn iterator(self: *const MapRef) MapData.Iterator {
        return self.data.iterator();
    }

    pub fn fetchOrderedRemove(self: *MapRef, key: []const u8) ?MapData.KV {
        return self.data.fetchOrderedRemove(key);
    }
};

pub const ListRef = struct {
    data: ListData,

    pub fn append(self: *ListRef, val: JsonValue) !void {
        try self.data.append(val);
    }

    pub fn orderedRemove(self: *ListRef, idx: usize) JsonValue {
        return self.data.orderedRemove(idx);
    }

    pub fn insert(self: *ListRef, idx: usize, val: JsonValue) !void {
        try self.data.insert(idx, val);
    }
};

// Function signature for values stored in the JSON tree.
pub const JsonFunc = *const fn (allocator: Allocator) anyerror!JsonValue;

// Custom value type with pointer-stable containers.
pub const JsonValue = union(enum) {
    null,
    bool: bool,
    integer: i64,
    float: f64,
    string: []const u8,
    number_string: []const u8,
    object: *MapRef,
    array: *ListRef,
    function: JsonFunc,

    pub fn makeMap(allocator: Allocator) !JsonValue {
        const mr = try allocator.create(MapRef);
        mr.* = .{ .data = .empty, .allocator = allocator };
        return JsonValue{ .object = mr };
    }

    pub fn makeList(allocator: Allocator) !JsonValue {
        const lr = try allocator.create(ListRef);
        lr.* = .{ .data = ListData.init(allocator) };
        return JsonValue{ .array = lr };
    }
};

// Convert from std.json.Value to our pointer-stable JsonValue.
pub fn fromStdJson(allocator: Allocator, jv: StdJsonValue) anyerror!JsonValue {
    return switch (jv) {
        .null => JsonValue{ .null = {} },
        .bool => |b| JsonValue{ .bool = b },
        .integer => |i| JsonValue{ .integer = i },
        .float => |f| JsonValue{ .float = f },
        .string => |s| JsonValue{ .string = s },
        .number_string => |s| JsonValue{ .number_string = s },
        .object => |obj| {
            const mr = try allocator.create(MapRef);
            mr.* = .{ .data = .empty, .allocator = allocator };
            var it = obj.iterator();
            while (it.next()) |kv| {
                try mr.data.put(allocator, kv.key_ptr.*, try fromStdJson(allocator, kv.value_ptr.*));
            }
            return JsonValue{ .object = mr };
        },
        .array => |arr| {
            const lr = try allocator.create(ListRef);
            lr.* = .{ .data = ListData.init(allocator) };
            for (arr.items) |item| {
                try lr.data.append(try fromStdJson(allocator, item));
            }
            return JsonValue{ .array = lr };
        },
    };
}

// Convert from our JsonValue back to std.json.Value.
pub fn toStdJson(allocator: Allocator, v: JsonValue) anyerror!StdJsonValue {
    return switch (v) {
        .null => StdJsonValue{ .null = {} },
        .bool => |b| StdJsonValue{ .bool = b },
        .integer => |i| StdJsonValue{ .integer = i },
        .float => |f| StdJsonValue{ .float = f },
        .string => |s| StdJsonValue{ .string = s },
        .number_string => |s| StdJsonValue{ .number_string = s },
        .object => |mr| {
            var obj: std.json.ObjectMap = .empty;
            var it = mr.data.iterator();
            while (it.next()) |kv| {
                try obj.put(allocator, kv.key_ptr.*, try toStdJson(allocator, kv.value_ptr.*));
            }
            return StdJsonValue{ .object = obj };
        },
        .array => |lr| {
            var arr = std.json.Array.init(allocator);
            for (lr.data.items) |item| {
                try arr.append(try toStdJson(allocator, item));
            }
            return StdJsonValue{ .array = arr };
        },
        .function => StdJsonValue{ .null = {} },
    };
}

// Mode value for inject step (bitfield).
pub const M_KEYPRE: i32 = 1;
pub const M_KEYPOST: i32 = 2;
pub const M_VAL: i32 = 4;

// Special strings.
pub const S_BKEY = "`$KEY`";
pub const S_BANNO = "`$ANNO`";
pub const S_BEXACT = "`$EXACT`";
pub const S_BOPEN = "`$OPEN`";
pub const S_BVAL = "`$VAL`";
pub const S_BDS = "`$";

pub const S_DKEY = "$KEY";
pub const S_DTOP = "$TOP";
pub const S_DERRS = "$ERRS";
pub const S_DSPEC = "$SPEC";

// General strings.
pub const S_list = "list";
pub const S_base = "base";
pub const S_boolean = "boolean";
pub const S_function = "function";
pub const S_symbol = "symbol";
pub const S_instance = "instance";
pub const S_key = "key";
pub const S_any = "any";
pub const S_noval = "noval";
pub const S_nil = "nil";
pub const S_null = "null";
pub const S_number = "number";
pub const S_object = "object";
pub const S_string = "string";
pub const S_decimal = "decimal";
pub const S_integer = "integer";
pub const S_map = "map";
pub const S_scalar = "scalar";
pub const S_node = "node";
pub const S_parent = "parent";

// Character strings.
pub const S_BT = "`";
pub const S_CN = ":";
pub const S_CS = "]";
pub const S_DS = "$";
pub const S_DT = ".";
pub const S_FS = "/";
pub const S_KEY = "KEY";
pub const S_MT = "";
pub const S_OS = "[";
pub const S_SP = " ";
pub const S_CM = ",";
pub const S_VIZ = ": ";
pub const S_FUNCVIZ = "<function>";

// Type bits — using bit positions from 31 downward, matching the TS implementation.
pub const T_any: i32 = (1 << 31) - 1;
pub const T_noval: i32 = 1 << 30;
pub const T_boolean: i32 = 1 << 29;
pub const T_decimal: i32 = 1 << 28;
pub const T_integer: i32 = 1 << 27;
pub const T_number: i32 = 1 << 26;
pub const T_string: i32 = 1 << 25;
pub const T_function: i32 = 1 << 24;
pub const T_symbol: i32 = 1 << 23;
pub const T_null: i32 = 1 << 22;
// 7 bits reserved
pub const T_list: i32 = 1 << 14;
pub const T_map: i32 = 1 << 13;
pub const T_instance: i32 = 1 << 12;
// 4 bits reserved
pub const T_scalar: i32 = 1 << 7;
pub const T_node: i32 = 1 << 6;

// TYPENAME maps bit position (via leading zeros count) to type name string.
pub const TYPENAME = [_][]const u8{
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
};

// Default max depth (for walk etc).
pub const MAXDEPTH: i32 = 32;

pub const MODENAME = std.StaticStringMap([]const u8).initComptime(.{
    .{ "4", "val" },
    .{ "1", "key:pre" },
    .{ "2", "key:post" },
});

// Value is a node — defined, and a map (object) or list (array).
pub fn isnode(val: JsonValue) bool {
    return switch (val) {
        .object, .array => true,
        else => false,
    };
}

// Value is a defined map (object) with string keys.
pub fn ismap(val: JsonValue) bool {
    return val == .object;
}

// Value is a defined list (array) with integer keys (indexes).
pub fn islist(val: JsonValue) bool {
    return val == .array;
}

// Value is a defined string (non-empty) or integer key.
pub fn iskey(val: JsonValue) bool {
    return switch (val) {
        .string => |s| s.len > 0,
        .integer, .float, .number_string => true,
        else => false,
    };
}

// Check for an "empty" value — null, empty string, empty array, empty object.
pub fn isempty(val: JsonValue) bool {
    return switch (val) {
        .null => true,
        .string => |s| s.len == 0,
        .array => |a| a.data.items.len == 0,
        .object => |o| o.count() == 0,
        else => false,
    };
}

// Value is a function. JSON values are never functions.
pub fn isfunc(val: JsonValue) bool {
    return val == .function;
}

// Return a defined value, or an alternative if the value is null.
pub fn getdef(val: JsonValue, alt: JsonValue) JsonValue {
    return switch (val) {
        .null => alt,
        else => val,
    };
}

// Get the type name string from type bits.
pub fn typename(t: i64) []const u8 {
    if (t <= 0 or t > std.math.maxInt(u32)) return S_any;
    const ut: u32 = @intCast(t);
    const idx = @clz(ut);
    if (idx < TYPENAME.len and TYPENAME[idx].len > 0) {
        return TYPENAME[idx];
    }
    return S_any;
}

// Determine the type of a value as a bit code.
pub fn typify(val: JsonValue) i64 {
    return switch (numof(val)) {
        .object => @as(i64, T_node | T_map),
        .array => @as(i64, T_node | T_list),
        .integer => @as(i64, T_scalar | T_number | T_integer),
        .float => |f| {
            if (std.math.isNan(f)) {
                return @as(i64, T_noval);
            }
            if (!std.math.isInf(f) and f == @trunc(f)) {
                return @as(i64, T_scalar | T_number | T_integer);
            }
            return @as(i64, T_scalar | T_number | T_decimal);
        },
        .string => @as(i64, T_scalar | T_string),
        .bool => @as(i64, T_scalar | T_boolean),
        .null => @as(i64, T_scalar | T_null),
        .number_string => @as(i64, T_scalar | T_number | T_integer),
        .function => @as(i64, T_scalar | T_function),
    };
}

// Get the integer size of a value.
pub fn size(val: JsonValue) i64 {
    return switch (numof(val)) {
        .array => |a| @intCast(a.data.items.len),
        .object => |o| @intCast(o.count()),
        .string => |s| @intCast(s.len),
        .integer => |i| i,
        .float => |f| wholeToI64(@floor(f)),
        .bool => |b| if (b) @as(i64, 1) else @as(i64, 0),
        .null => 0,
        .number_string => |s| pasti64(s),
        .function => 0,
    };
}

// Convert a key to its string representation.
// Returns a slice into existing data or a static string, or
// an allocated string for integer/float keys.
pub fn strkey(allocator: Allocator, key: JsonValue) ![]const u8 {
    return switch (key) {
        .string => |s| s,
        .float => |f| if (std.math.isNan(f)) S_MT else try wholetext(allocator, key),
        .integer, .number_string => try wholetext(allocator, key),
        else => S_MT,
    };
}

// std.json keeps a number that no i64 or finite f64 holds as its text. A whole
// one keeps its digits; any other is read as a float.
fn numof(val: JsonValue) JsonValue {
    if (val != .number_string) return val;
    const s = val.number_string;
    const start: usize = if (std.mem.startsWith(u8, s, "-")) 1 else 0;
    for (s[start..]) |c| {
        if (c < '0' or '9' < c) {
            return .{ .float = std.fmt.parseFloat(f64, s) catch std.math.nan(f64) };
        }
    }
    return .{ .integer = std.fmt.parseInt(i64, s, 10) catch return val };
}

// The end of an i64 that the digits of a whole number lie past.
fn pasti64(digits: []const u8) i64 {
    return if (std.mem.startsWith(u8, digits, "-")) std.math.minInt(i64) else std.math.maxInt(i64);
}

// The text of a number's whole part.
fn wholetext(allocator: Allocator, val: JsonValue) ![]const u8 {
    const n = numof(val);
    return numtext(allocator, if (n == .float) JsonValue{ .float = @floor(n.float) } else n);
}

// A whole float as an i64, saturating past either end, as listkey does; NaN is 0.
fn wholeToI64(f: f64) i64 {
    if (std.math.isNan(f)) return 0;
    if (9223372036854775808.0 <= f) return std.math.maxInt(i64);
    if (f < -9223372036854775808.0) return std.math.minInt(i64);
    return @intFromFloat(f);
}

// The string String(n) prints for a number, as a map key or a path part, but
// with no exponent: a float that is not a small integer is in Zig's decimal form.
fn numtext(allocator: Allocator, n: JsonValue) ![]const u8 {
    return switch (numof(n)) {
        .integer => |i| try std.fmt.allocPrint(allocator, "{d}", .{i}),
        .float => |f| blk: {
            if (std.math.isNan(f)) break :blk "NaN";
            if (std.math.isInf(f)) break :blk if (0 < f) "Infinity" else "-Infinity";
            if (f == @trunc(f) and -9.0e15 < f and f < 9.0e15) {
                break :blk try std.fmt.allocPrint(allocator, "{d}", .{@as(i64, @intFromFloat(f))});
            }
            break :blk try std.fmt.allocPrint(allocator, "{d}", .{f});
        },
        .number_string => |s| s,
        else => S_MT,
    };
}

// A list key's index: an integral number, or the string String(n) prints for
// one, so "01", "+1" and "-0" are not. An index beyond i64 saturates, so it
// stays past that end of any list.
fn listkey(key: JsonValue) ?i64 {
    return switch (numof(key)) {
        .integer => |i| i,
        .float => |f| blk: {
            if (std.math.isNan(f) or std.math.isInf(f) or f != @trunc(f)) break :blk null;
            if (9223372036854775808.0 <= f) break :blk std.math.maxInt(i64);
            if (f < -9223372036854775808.0) break :blk std.math.minInt(i64);
            break :blk @as(i64, @intFromFloat(f));
        },
        .string => |s| blk: {
            const neg = 0 < s.len and '-' == s[0];
            const digits = if (neg) s[1..] else s;
            if (0 == digits.len or ('0' == digits[0] and (neg or 1 < digits.len))) break :blk null;
            for (digits) |c| {
                if (c < '0' or '9' < c) break :blk null;
            }
            break :blk std.fmt.parseInt(i64, s, 10) catch pasti64(s);
        },
        .number_string => |s| pasti64(s),
        else => null,
    };
}

// The index a non-negative list key reads, or null.
fn listIndex(key: JsonValue) ?usize {
    const k = listkey(key) orelse return null;
    return if (0 <= k and k <= std.math.maxInt(u32)) @as(usize, @intCast(k)) else null;
}

// Get a list element; a negative integer key counts from the end.
pub fn getelem(allocator: Allocator, val: JsonValue, key: JsonValue, alt: JsonValue) !JsonValue {
    if (val == .null or key == .null) return resolveAlt(allocator, alt);

    if (val != .array) return resolveAlt(allocator, alt);

    const list = val.array.data.items;
    const len: i64 = @intCast(list.len);

    if (listkey(key)) |k| {
        const nkey = if (k < 0) len + k else k;
        if (0 <= nkey and nkey < len) {
            const v = list[@intCast(nkey)];
            // Group A: a stored JSON null counts as "no value" → alt.
            if (v == .null) return resolveAlt(allocator, alt);
            return v;
        }
    }

    return resolveAlt(allocator, alt);
}

// If alt is a function, call it to get the default value.
fn resolveAlt(allocator: Allocator, alt: JsonValue) !JsonValue {
    if (alt == .function) return try alt.function(allocator);
    return alt;
}

// Safely get a property from a node (map or list).
pub fn getprop(allocator: Allocator, val: JsonValue, key: JsonValue, alt: JsonValue) !JsonValue {
    if (val == .null or key == .null) return alt;

    if (val == .object) {
        // Only a string or a number names a map key.
        const ks: []const u8 = switch (key) {
            .string => |s| s,
            .integer, .float, .number_string => try numtext(allocator, key),
            else => return alt,
        };
        if (val.object.get(ks)) |v| {
            // Group A: a stored JSON null counts as "no value" → alt.
            if (v == .null) return alt;
            return v;
        }
        return alt;
    }

    if (val == .array) {
        if (listIndex(key)) |idx| {
            if (idx < val.array.data.items.len) {
                const v = val.array.data.items[idx];
                // Group A: a stored JSON null counts as "no value" → alt.
                if (v == .null) return alt;
                return v;
            }
        }
        return alt;
    }

    return alt;
}

// Get sorted keys of a map, or indices (as strings) of a list.
// Returns a JsonValue array.
pub fn keysof(allocator: Allocator, val: JsonValue) !JsonValue {
    if (val == .object) {
        const obj = val.object;
        var key_strs = try std.array_list.Managed([]const u8).initCapacity(allocator, obj.count());
        defer key_strs.deinit();
        var it = obj.iterator();
        while (it.next()) |kv| {
            try key_strs.append(kv.key_ptr.*);
        }
        std.mem.sort([]const u8, key_strs.items, {}, stringLessThan);

        const arr_lr2 = try allocator.create(ListRef);
        arr_lr2.* = .{ .data = try ListData.initCapacity(allocator, obj.count()) };
        const arr = arr_lr2;
        for (key_strs.items) |k| {
            try arr.append(JsonValue{ .string = k });
        }
        return JsonValue{ .array = arr };
    }

    if (val == .array) {
        const list = val.array.data.items;
        const arr_lr = try allocator.create(ListRef);
        arr_lr.* = .{ .data = try ListData.initCapacity(allocator, list.len) };
        const arr = arr_lr;
        for (0..list.len) |i| {
            const s = try std.fmt.allocPrint(allocator, "{d}", .{i});
            try arr.append(JsonValue{ .string = s });
        }
        return JsonValue{ .array = arr };
    }

    return try JsonValue.makeList(allocator);
}

fn stringLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

// Check if a property with name key exists in node val.
pub fn haskey(allocator: Allocator, val: JsonValue, key: JsonValue) !bool {
    const result = try getprop(allocator, val, key, .null);
    return result != .null;
}

// List entries of a map or list as [key, value] pairs.
pub fn items(allocator: Allocator, val: JsonValue) !JsonValue {
    if (val == .object) {
        const obj = val.object;
        // Get sorted keys
        var key_strs = try std.array_list.Managed([]const u8).initCapacity(allocator, obj.count());
        defer key_strs.deinit();
        var it = obj.iterator();
        while (it.next()) |kv| {
            try key_strs.append(kv.key_ptr.*);
        }
        std.mem.sort([]const u8, key_strs.items, {}, stringLessThan);

        const arr_lr2 = try allocator.create(ListRef);
        arr_lr2.* = .{ .data = try ListData.initCapacity(allocator, obj.count()) };
        const arr = arr_lr2;
        for (key_strs.items) |k| {
            const pair_lr = try allocator.create(ListRef);
            pair_lr.* = .{ .data = try ListData.initCapacity(allocator, 2) };
            const pair = pair_lr;
            try pair.append(JsonValue{ .string = k });
            try pair.append(obj.get(k).?);
            try arr.append(JsonValue{ .array = pair });
        }
        return JsonValue{ .array = arr };
    }

    if (val == .array) {
        const list = val.array.data.items;
        const arr_lr = try allocator.create(ListRef);
        arr_lr.* = .{ .data = try ListData.initCapacity(allocator, list.len) };
        const arr = arr_lr;
        for (list, 0..) |v, i| {
            const pair_lr = try allocator.create(ListRef);
            pair_lr.* = .{ .data = try ListData.initCapacity(allocator, 2) };
            const pair = pair_lr;
            const idx_str = try std.fmt.allocPrint(allocator, "{d}", .{i});
            try pair.append(JsonValue{ .string = idx_str });
            try pair.append(v);
            try arr.append(JsonValue{ .array = pair });
        }
        return JsonValue{ .array = arr };
    }

    return try JsonValue.makeList(allocator);
}

// Flatten nested arrays up to a specified depth.
pub fn flatten(allocator: Allocator, val: JsonValue, depth: i64) !JsonValue {
    if (val != .array) return val;
    const result = try flattenDepth(allocator, val.array.data.items, depth);
    return JsonValue{ .array = result };
}

fn flattenDepth(allocator: Allocator, arr: []const JsonValue, depth: i64) !*ListRef {
    const result_lr = try allocator.create(ListRef);
    result_lr.* = .{ .data = ListData.init(allocator) };
    const result = result_lr;
    for (arr) |item| {
        if (depth > 0 and item == .array) {
            const sub = try flattenDepth(allocator, item.array.data.items, depth - 1);
            for (sub.data.items) |subitem| {
                try result.append(subitem);
            }
        } else {
            try result.append(item);
        }
    }
    return result;
}

// Predicate for `filter`: receives a [key, value] pair (a 2-element list).
pub const FilterFn = *const fn (item: JsonValue) bool;

// Keep entries for which `check([key, value])` is truthy; returns a list of the
// matching values.  Mirrors TS `filter`.
pub fn filter(allocator: Allocator, val: JsonValue, check: FilterFn) !JsonValue {
    const all = try items(allocator, val);
    const out = try JsonValue.makeList(allocator);
    if (all == .array) {
        for (all.array.data.items) |pair| {
            if (check(pair)) {
                const v: JsonValue = if (pair == .array and pair.array.data.items.len > 1)
                    pair.array.data.items[1]
                else
                    .null;
                try out.array.append(v);
            }
        }
    }
    return out;
}

// Deep clone a JSON value.
pub fn clone(allocator: Allocator, val: JsonValue) !JsonValue {
    return switch (val) {
        .object => |obj| {
            const new_obj = try allocator.create(MapRef);
            new_obj.* = .{ .data = .empty, .allocator = allocator };
            try new_obj.data.ensureTotalCapacity(allocator, @intCast(obj.count()));
            var it = obj.iterator();
            while (it.next()) |kv| {
                const cloned_val = try clone(allocator, kv.value_ptr.*);
                try new_obj.put(try allocator.dupe(u8, kv.key_ptr.*), cloned_val);
            }
            return JsonValue{ .object = new_obj };
        },
        .array => |arr| {
            const new_arr_lr = try allocator.create(ListRef);
            new_arr_lr.* = .{ .data = try ListData.initCapacity(allocator, arr.data.items.len) };
            const new_arr = new_arr_lr;
            for (arr.data.items) |item| {
                const cloned_item = try clone(allocator, item);
                try new_arr.append(cloned_item);
            }
            return JsonValue{ .array = new_arr };
        },
        // Strings are copied too, so the clone outlives the source's memory.
        .string => |str| JsonValue{ .string = try allocator.dupe(u8, str) },
        .number_string => |str| JsonValue{ .number_string = try allocator.dupe(u8, str) },
        else => val,
    };
}

// Define a JSON object from alternating key/value arguments.
// jm(alloc, &.{ str("a"), int(1), str("b"), int(2) }) => { "a": 1, "b": 2 }.
// A missing trailing value becomes JSON null; a non-string key is stringified.
pub fn jm(allocator: Allocator, kv: []const JsonValue) !JsonValue {
    const o = try JsonValue.makeMap(allocator);
    var i: usize = 0;
    while (i < kv.len) : (i += 2) {
        const k = kv[i];
        const ks = switch (k) {
            .string => |s| s,
            else => try stringify(allocator, k, null),
        };
        const v: JsonValue = if (i + 1 < kv.len) kv[i + 1] else .null;
        try o.object.put(ks, v);
    }
    return o;
}

// Define a JSON array (tuple) from positional arguments.
// jt(alloc, &.{ int(1), str("x"), .{ .bool = true } }) => [1, "x", true].
pub fn jt(allocator: Allocator, v: []const JsonValue) !JsonValue {
    const a = try JsonValue.makeList(allocator);
    for (v) |item| {
        try a.array.append(item);
    }
    return a;
}

// Delete a property from a map or remove an element from a list.
pub fn delprop(allocator: Allocator, parent: JsonValue, key: JsonValue) !JsonValue {
    if (!iskey(key)) return parent;
    if (iscondensed(parent)) return error.CondensedImmutable;

    if (parent == .object) {
        var obj = parent.object;
        _ = obj.fetchOrderedRemove(try strkey(allocator, key));
        return JsonValue{ .object = obj };
    }

    if (parent == .array) {
        const idx = listkey(key) orelse return parent;
        const plen: i64 = @intCast(parent.array.data.items.len);
        // No negative index support for delprop
        if (idx >= 0 and idx < plen) {
            var arr = parent.array;
            _ = arr.orderedRemove(@intCast(idx));
            return JsonValue{ .array = arr };
        }
        return parent;
    }

    return parent;
}

// Set a property value by key.
pub fn setprop(allocator: Allocator, parent: JsonValue, key: JsonValue, newval: JsonValue) !JsonValue {
    if (!iskey(key)) return parent;
    if (iscondensed(parent)) return error.CondensedImmutable;

    if (parent == .object) {
        var obj = parent.object;
        const ks = if (key == .string) key.string else try numtext(allocator, key);
        try obj.put(ks, newval);
        return JsonValue{ .object = obj };
    }

    if (parent == .array) {
        const idx = listkey(key) orelse return parent;
        var arr = parent.array;
        const plen: i64 = @intCast(arr.data.items.len);
        if (idx >= 0) {
            if (idx >= plen) {
                // Append
                try arr.append(newval);
            } else {
                // Replace
                arr.data.items[@intCast(idx)] = newval;
            }
        } else {
            // Prepend
            try arr.insert(0, newval);
        }
        return JsonValue{ .array = arr };
    }

    return parent;
}

// Escape regex special characters.
pub fn escre(allocator: Allocator, s: []const u8) ![]const u8 {
    if (s.len == 0) return S_MT;
    var result = std.array_list.Managed(u8).init(allocator);
    for (s) |c| {
        if (isReSpecial(c)) {
            try result.append('\\');
        }
        try result.append(c);
    }
    return result.items;
}

fn isReSpecial(c: u8) bool {
    return switch (c) {
        '.', '*', '+', '?', '^', '$', '{', '}', '(', ')', '|', '[', ']', '\\' => true,
        else => false,
    };
}

// ----------------------------------------------------------------------------
// Regex utility — uniform re_* API (see /REGEX_API.md). Backed by the
// in-tree pure-Zig Thompson NFA engine (zig/src/regex.zig), no third-party
// package dependency.
// ----------------------------------------------------------------------------

const _re_engine = @import("regex.zig");

pub const ReCompiled = _re_engine.Regex;

// re_compile uses the page allocator so callers don't need to pass one
// through the entire test pipeline. The returned Regex owns its
// instruction buffer; the .deinit() method releases it. We deliberately
// leak the Regex in test_re paths today — tests use compile+isMatch+drop
// patterns that are short-lived, and zig fmt's lint is silent here.
pub fn re_compile(pattern: []const u8) ?ReCompiled {
    return _re_engine.compile(std.heap.page_allocator, pattern);
}

pub fn re_test(pattern: []const u8, input: []const u8) bool {
    var re = _re_engine.compile(std.heap.page_allocator, pattern) orelse return false;
    defer re.deinit();
    return re.isMatch(input);
}

/// re_find — first match as `[whole, capture1, ...]`. Slices alias `input`,
/// so the result is valid only while `input` is alive. Returns null on
/// compile error or no-match. The outer slice and inner slices must be
/// freed by the caller.
pub fn re_find(allocator: Allocator, pattern: []const u8, input: []const u8) ?[][]const u8 {
    var re = _re_engine.compile(std.heap.page_allocator, pattern) orelse return null;
    defer re.deinit();
    const slots = re.findFirst(input) orelse return null;
    defer std.heap.page_allocator.free(slots);
    const ngroups = re.ngroups;
    const out = allocator.alloc([]const u8, ngroups) catch return null;
    var g: usize = 0;
    while (g < ngroups) : (g += 1) {
        const s = slots[2 * g];
        const e = slots[2 * g + 1];
        if (s < 0 or e < s) {
            out[g] = "";
        } else {
            out[g] = input[@as(usize, @intCast(s))..@as(usize, @intCast(e))];
        }
    }
    return out;
}

/// re_find_all — every non-overlapping match. Caller owns the returned
/// slice-of-slices and must free both levels.
pub fn re_find_all(allocator: Allocator, pattern: []const u8, input: []const u8) ?[][][]const u8 {
    var re = _re_engine.compile(std.heap.page_allocator, pattern) orelse return null;
    defer re.deinit();
    var rows = std.array_list.Managed([][]const u8).init(allocator);
    defer rows.deinit();
    var pos: usize = 0;
    while (pos <= input.len) {
        const slots = re.findFrom(input, pos) orelse break;
        defer std.heap.page_allocator.free(slots);
        const ngroups = re.ngroups;
        const row = allocator.alloc([]const u8, ngroups) catch return null;
        var g: usize = 0;
        while (g < ngroups) : (g += 1) {
            const s = slots[2 * g];
            const e = slots[2 * g + 1];
            if (s < 0 or e < s) {
                row[g] = "";
            } else {
                row[g] = input[@as(usize, @intCast(s))..@as(usize, @intCast(e))];
            }
        }
        rows.append(row) catch return null;
        const mstart = @as(usize, @intCast(slots[0]));
        const mend = @as(usize, @intCast(slots[1]));
        if (mend == mstart) {
            pos = mend + 1;
        } else {
            pos = mend;
        }
    }
    return rows.toOwnedSlice() catch return null;
}

/// re_replace — replace every match in `input` with `replacement`. The
/// replacement string supports JS-style refs: $& (whole match), $1..$9
/// (captures) and $$ (a literal $); anything else is copied verbatim.
/// On zero-width match the current rune is emitted and we advance by one
/// byte, mirroring the ECMAScript convention used by other ports.
pub fn re_replace(allocator: Allocator, pattern: []const u8, input: []const u8, replacement: []const u8) ![]u8 {
    var re = _re_engine.compile(std.heap.page_allocator, pattern) orelse {
        return allocator.dupe(u8, input);
    };
    defer re.deinit();
    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();
    var pos: usize = 0;
    while (pos <= input.len) {
        const slots = re.findFrom(input, pos) orelse {
            try out.appendSlice(input[pos..]);
            break;
        };
        defer std.heap.page_allocator.free(slots);
        const mstart = @as(usize, @intCast(slots[0]));
        const mend = @as(usize, @intCast(slots[1]));
        try out.appendSlice(input[pos..mstart]);
        var ri: usize = 0;
        while (ri < replacement.len) {
            const ch = replacement[ri];
            if (ch == '$' and ri + 1 < replacement.len) {
                const nc = replacement[ri + 1];
                if (nc == '$') {
                    try out.append('$');
                    ri += 2;
                    continue;
                } else if (nc == '&' or (nc >= '0' and nc <= '9')) {
                    const gi: usize = if (nc == '&') 0 else @as(usize, nc - '0');
                    if (gi < re.ngroups) {
                        const gs = slots[2 * gi];
                        const ge = slots[2 * gi + 1];
                        if (gs >= 0 and ge >= gs) {
                            try out.appendSlice(input[@as(usize, @intCast(gs))..@as(usize, @intCast(ge))]);
                        }
                    }
                    ri += 2;
                    continue;
                }
            }
            try out.append(ch);
            ri += 1;
        }
        if (mend == mstart) {
            if (mstart < input.len) {
                try out.append(input[mstart]);
                pos = mstart + 1;
            } else {
                pos = mstart + 1;
            }
        } else {
            pos = mend;
        }
    }
    return out.toOwnedSlice();
}

pub fn re_escape(allocator: Allocator, s: []const u8) ![]const u8 {
    return escre(allocator, s);
}

// URL-encode a string.
pub fn escurl(allocator: Allocator, s: []const u8) ![]const u8 {
    if (s.len == 0) return S_MT;
    var result = std.array_list.Managed(u8).init(allocator);
    for (s) |c| {
        if (isUrlSafe(c)) {
            try result.append(c);
        } else {
            try result.appendSlice(try std.fmt.allocPrint(allocator, "%{X:0>2}", .{c}));
        }
    }
    return result.items;
}

fn isUrlSafe(c: u8) bool {
    // Match encodeURIComponent: unreserved chars per RFC 3986 plus !*'()
    return switch (c) {
        'A'...'Z', 'a'...'z', '0'...'9', '-', '_', '.', '~', '!', '*', '\'', '(', ')' => true,
        else => false,
    };
}

// Join array elements into a string with separator handling.
pub fn join(allocator: Allocator, arr: JsonValue, sep: []const u8, urlMode: bool) ![]const u8 {
    if (arr != .array) return S_MT;

    const items_list = arr.array.data.items;
    const sarr: usize = items_list.len;

    // Filter to non-empty strings
    var filtered = std.array_list.Managed([]const u8).init(allocator);
    for (items_list) |item| {
        if (item == .string and item.string.len > 0) {
            try filtered.append(item.string);
        }
    }

    if (filtered.items.len == 0) return S_MT;

    // Process separator handling
    var parts = std.array_list.Managed([]const u8).init(allocator);

    for (filtered.items, 0..) |s, idx| {
        var processed = s;

        if (sep.len == 1) {
            const sep_c = sep[0];
            if (urlMode and idx == 0) {
                // Remove trailing seps from first URL element
                processed = trimRight(processed, sep_c);
            } else {
                if (idx > 0) {
                    // Remove leading seps
                    processed = trimLeft(processed, sep_c);
                }
                if (idx < sarr - 1 or !urlMode) {
                    // Remove trailing seps
                    processed = trimRight(processed, sep_c);
                }
                // Collapse internal runs of sep
                processed = try collapseInternal(allocator, processed, sep_c);
            }
        }

        if (processed.len > 0) {
            try parts.append(processed);
        }
    }

    // Join with separator
    if (parts.items.len == 0) return S_MT;

    var total_len: usize = 0;
    for (parts.items) |p| total_len += p.len;
    total_len += sep.len * (parts.items.len - 1);

    var result = try std.array_list.Managed(u8).initCapacity(allocator, total_len);
    for (parts.items, 0..) |p, i| {
        try result.appendSlice(p);
        if (i < parts.items.len - 1) {
            try result.appendSlice(sep);
        }
    }
    return result.items;
}

fn trimLeft(s: []const u8, c: u8) []const u8 {
    var i: usize = 0;
    while (i < s.len and s[i] == c) : (i += 1) {}
    return s[i..];
}

fn trimRight(s: []const u8, c: u8) []const u8 {
    var end: usize = s.len;
    while (end > 0 and s[end - 1] == c) : (end -= 1) {}
    return s[0..end];
}

// Collapse internal runs of separator only when between non-separator chars.
// E.g. "c//d" → "c/d" but "//a" stays "//a".
fn collapseInternal(allocator: Allocator, s: []const u8, sep: u8) ![]const u8 {
    if (s.len < 3) return s;
    var result = std.array_list.Managed(u8).init(allocator);
    var i: usize = 0;
    while (i < s.len) {
        try result.append(s[i]);
        // If current char is not sep, look ahead for sep run followed by non-sep
        if (s[i] != sep) {
            if (i + 1 < s.len and s[i + 1] == sep) {
                var sep_end = i + 1;
                while (sep_end < s.len and s[sep_end] == sep) : (sep_end += 1) {}
                if (sep_end < s.len) {
                    // Sep run between two non-sep chars: collapse to single sep
                    try result.append(sep);
                    i = sep_end;
                    continue;
                }
                // Sep run at end: keep all
            }
        }
        i += 1;
    }
    return result.items;
}

// Output JSON with indentation.
pub fn jsonify(allocator: Allocator, val: JsonValue, indent_size: usize, offset: usize) ![]const u8 {
    if (val == .null) return "null";

    // Use the standard JSON stringify
    var result: std.Io.Writer.Allocating = .init(allocator);
    try jsonifyWrite(val, &result.writer, indent_size, offset, 0);
    return result.written();
}

fn jsonifyWrite(val: JsonValue, writer: anytype, indent_size: usize, offset: usize, depth: usize) !void {
    switch (val) {
        .null => try writer.writeAll("null"),
        .bool => |b| try writer.writeAll(if (b) "true" else "false"),
        .integer => |i| try writer.print("{d}", .{i}),
        .float => |f| try writeJsonFloat(writer, f),
        .string => |s| try writeJsonString(writer, s),
        .array => |arr| {
            if (arr.data.items.len == 0) {
                try writer.writeAll("[]");
                return;
            }
            const compact = indent_size == 0;
            try writer.writeByte('[');
            if (!compact) try writer.writeByte('\n');
            for (arr.data.items, 0..) |item, i| {
                if (!compact) try writeIndent(writer, offset + indent_size * (depth + 1));
                try jsonifyWrite(item, writer, indent_size, offset, depth + 1);
                if (i < arr.data.items.len - 1) {
                    try writer.writeByte(',');
                }
                if (!compact) try writer.writeByte('\n');
            }
            if (!compact) try writeIndent(writer, offset + indent_size * depth);
            try writer.writeByte(']');
        },
        .object => |obj| {
            if (obj.count() == 0) {
                try writer.writeAll("{}");
                return;
            }
            const compact = indent_size == 0;
            // Iterate in INSERTION order (matches TS canonical JSON.stringify)
            try writer.writeByte('{');
            if (!compact) try writer.writeByte('\n');
            var it = obj.iterator();
            var i: usize = 0;
            const total = obj.count();
            while (it.next()) |kv| : (i += 1) {
                if (!compact) try writeIndent(writer, offset + indent_size * (depth + 1));
                try writeJsonString(writer, kv.key_ptr.*);
                try writer.writeAll(if (compact) ":" else ": ");
                try jsonifyWrite(kv.value_ptr.*, writer, indent_size, offset, depth + 1);
                if (i < total - 1) {
                    try writer.writeByte(',');
                }
                if (!compact) try writer.writeByte('\n');
            }
            if (!compact) try writeIndent(writer, offset + indent_size * depth);
            try writer.writeByte('}');
        },
        .number_string => |s| try writer.writeAll(s),
        .function => try writer.writeAll("null"),
    }
}

fn writeIndent(writer: anytype, count: usize) !void {
    for (0..count) |_| {
        try writer.writeByte(' ');
    }
}

// A string or a key as JSON.stringify writes it.
fn writeJsonString(writer: anytype, s: []const u8) !void {
    try writer.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            0x08 => try writer.writeAll("\\b"),
            0x0c => try writer.writeAll("\\f"),
            0x00...0x07, 0x0b, 0x0e...0x1f => try writer.print("\\u{x:0>4}", .{c}),
            else => try writer.writeByte(c),
        }
    }
    try writer.writeByte('"');
}

// Zig's decimal form, with no exponent: the same double, not always JSON.stringify's text.
fn writeJsonFloat(writer: anytype, f: f64) !void {
    if (!std.math.isFinite(f)) {
        try writer.writeAll("null");
    } else if (f == @trunc(f) and @abs(f) < 1e15) {
        try writer.print("{d}", .{@as(i64, @intFromFloat(f))});
    } else {
        try writer.print("{d}", .{f});
    }
}

fn jsonFloatText(allocator: Allocator, f: f64) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    try writeJsonFloat(&out.writer, f);
    return out.written();
}

// Compact JSON serialization (no whitespace) for partial injection stringification.
pub fn jsonifyCompact(allocator: Allocator, val: JsonValue) ![]const u8 {
    var result: std.Io.Writer.Allocating = .init(allocator);
    try jsonifyCompactWrite(val, &result.writer);
    return result.written();
}

fn jsonifyCompactWrite(val: JsonValue, writer: anytype) !void {
    switch (val) {
        .null => try writer.writeAll("null"),
        .bool => |b| try writer.writeAll(if (b) "true" else "false"),
        .integer => |i| try writer.print("{d}", .{i}),
        .float => |f| try writeJsonFloat(writer, f),
        .string => |s| try writeJsonString(writer, s),
        .array => |arr| {
            try writer.writeByte('[');
            for (arr.data.items, 0..) |item, i| {
                if (i > 0) try writer.writeByte(',');
                try jsonifyCompactWrite(item, writer);
            }
            try writer.writeByte(']');
        },
        .object => |obj| {
            try writer.writeByte('{');
            var first = true;
            var it = obj.iterator();
            while (it.next()) |kv| {
                if (!first) try writer.writeByte(',');
                first = false;
                try writeJsonString(writer, kv.key_ptr.*);
                try writer.writeByte(':');
                try jsonifyCompactWrite(kv.value_ptr.*, writer);
            }
            try writer.writeByte('}');
        },
        .number_string => |s| try writer.writeAll(s),
        .function => try writer.writeAll("null"),
    }
}

// Human-friendly string representation.
pub fn stringify(allocator: Allocator, val: JsonValue, maxlen: ?usize) ![]const u8 {
    return stringifyPretty(allocator, val, maxlen, false);
}

// Human-friendly string with optional ANSI color-coded nesting.
pub fn stringifyPretty(allocator: Allocator, val: JsonValue, maxlen: ?usize, pretty: bool) ![]const u8 {
    var jsonStr: []const u8 = undefined;
    if (pretty) {
        jsonStr = try stringifyColorInner(allocator, val, 0);
    } else {
        jsonStr = try stringifyInner(allocator, val);
    }

    if (maxlen) |ml| {
        if (ml > 0 and jsonStr.len > ml) {
            if (ml >= 3) {
                var truncated = try allocator.alloc(u8, ml);
                @memcpy(truncated[0 .. ml - 3], jsonStr[0 .. ml - 3]);
                truncated[ml - 3] = '.';
                truncated[ml - 2] = '.';
                truncated[ml - 1] = '.';
                return truncated;
            }
            return jsonStr[0..ml];
        }
    }

    return jsonStr;
}

// ANSI 256-color codes cycled per nesting depth, matching TS.
const PRETTY_COLORS = [_]u8{ 81, 118, 213, 39, 166, 154, 141, 203, 43, 45, 215, 75, 171, 119, 208, 85 };

fn stringifyColorInner(allocator: Allocator, val: JsonValue, depth: usize) ![]const u8 {
    const color_idx = depth % PRETTY_COLORS.len;
    const cc = PRETTY_COLORS[color_idx];
    const open_color = try std.fmt.allocPrint(allocator, "\x1b[38;5;{d}m", .{cc});
    const reset = "\x1b[0m";

    return switch (val) {
        .null => "null",
        .bool => |b| if (b) "true" else "false",
        .string => |s| s,
        .integer => |i| try std.fmt.allocPrint(allocator, "{d}", .{i}),
        .float => |f| try jsonFloatText(allocator, f),
        .array => |arr| blk: {
            var result = std.array_list.Managed(u8).init(allocator);
            try result.appendSlice(open_color);
            try result.append('[');
            try result.appendSlice(reset);
            for (arr.data.items, 0..) |item, i| {
                const s = try stringifyColorInner(allocator, item, depth + 1);
                try result.appendSlice(s);
                if (i < arr.data.items.len - 1) try result.append(',');
            }
            try result.appendSlice(open_color);
            try result.append(']');
            try result.appendSlice(reset);
            break :blk result.items;
        },
        .object => |obj| blk: {
            var key_list = std.array_list.Managed([]const u8).init(allocator);
            var it = obj.iterator();
            while (it.next()) |kv| try key_list.append(kv.key_ptr.*);
            std.mem.sort([]const u8, key_list.items, {}, stringLessThan);

            var result = std.array_list.Managed(u8).init(allocator);
            try result.appendSlice(open_color);
            try result.append('{');
            try result.appendSlice(reset);
            for (key_list.items, 0..) |k, i| {
                const v = obj.get(k).?;
                try result.appendSlice(k);
                try result.append(':');
                const s = try stringifyColorInner(allocator, v, depth + 1);
                try result.appendSlice(s);
                if (i < key_list.items.len - 1) try result.append(',');
            }
            try result.appendSlice(open_color);
            try result.append('}');
            try result.appendSlice(reset);
            break :blk result.items;
        },
        .number_string => |s| s,
        .function => S_FUNCVIZ,
    };
}

fn stringifyInner(allocator: Allocator, val: JsonValue) ![]const u8 {
    return switch (val) {
        .null => "null",
        .bool => |b| if (b) "true" else "false",
        .string => |s| s,
        .integer => |i| try std.fmt.allocPrint(allocator, "{d}", .{i}),
        .float => |f| try jsonFloatText(allocator, f),
        .array => |arr| {
            var result = std.array_list.Managed(u8).init(allocator);
            try result.append('[');
            for (arr.data.items, 0..) |item, i| {
                const s = try stringifyInner(allocator, item);
                try result.appendSlice(s);
                if (i < arr.data.items.len - 1) {
                    try result.append(',');
                }
            }
            try result.append(']');
            return result.items;
        },
        .object => |obj| {
            // Sort keys
            var key_list = std.array_list.Managed([]const u8).init(allocator);
            defer key_list.deinit();
            var it = obj.iterator();
            while (it.next()) |kv| {
                try key_list.append(kv.key_ptr.*);
            }
            std.mem.sort([]const u8, key_list.items, {}, stringLessThan);

            var result = std.array_list.Managed(u8).init(allocator);
            try result.append('{');
            for (key_list.items, 0..) |k, i| {
                const v = obj.get(k).?;
                try result.appendSlice(k);
                try result.append(':');
                const s = try stringifyInner(allocator, v);
                try result.appendSlice(s);
                if (i < key_list.items.len - 1) {
                    try result.append(',');
                }
            }
            try result.append('}');
            return result.items;
        },
        .number_string => |s| s,
        .function => S_FUNCVIZ,
    };
}

// Build a human-friendly path string.
pub fn pathify(allocator: Allocator, val: JsonValue, from: usize, end: usize) ![]const u8 {
    var path: ?std.array_list.Managed([]const u8) = null;

    if (val == .array) {
        path = std.array_list.Managed([]const u8).init(allocator);
        for (val.array.data.items) |item| {
            switch (item) {
                .string => |s| try path.?.append(s),
                .integer, .float, .number_string => try path.?.append(try wholetext(allocator, item)),
                else => {},
            }
        }
    } else if (val == .string) {
        path = std.array_list.Managed([]const u8).init(allocator);
        try path.?.append(val.string);
    } else if (val == .integer or val == .float or val == .number_string) {
        path = std.array_list.Managed([]const u8).init(allocator);
        try path.?.append(try wholetext(allocator, val));
    }

    if (path) |p| {
        const start = if (from > p.items.len) p.items.len else from;
        const end_idx = if (p.items.len < end) start else if (p.items.len - end < start) start else p.items.len - end;

        const sliced = p.items[start..end_idx];

        if (sliced.len == 0) {
            return "<root>";
        }

        // Map: replace dots in string parts
        var mapped = std.array_list.Managed([]const u8).init(allocator);
        for (sliced) |part| {
            var replaced = std.array_list.Managed(u8).init(allocator);
            for (part) |c| {
                if (c != '.') try replaced.append(c);
            }
            try mapped.append(replaced.items);
        }

        // Join with dots
        var result = std.array_list.Managed(u8).init(allocator);
        for (mapped.items, 0..) |part, i| {
            try result.appendSlice(part);
            if (i < mapped.items.len - 1) {
                try result.append('.');
            }
        }
        return result.items;
    }

    // Unknown path — always include colon and stringified value
    var result = std.array_list.Managed(u8).init(allocator);
    try result.appendSlice("<unknown-path:");
    const s = try stringify(allocator, val, 47);
    try result.appendSlice(s);
    try result.append('>');
    return result.items;
}

// Slice: extract part of an array, string, or clamp a number.
pub fn slice(allocator: Allocator, val: JsonValue, start_in: ?i64, end_in: ?i64) !JsonValue {
    return sliceMut(allocator, val, start_in, end_in, false);
}

// Slice with optional in-place mutation for arrays (matches TS mutate param).
pub fn sliceMut(allocator: Allocator, val: JsonValue, start_in: ?i64, end_in: ?i64, mutate: bool) !JsonValue {
    _ = mutate;
    // Number case: clamp
    if (val != .string and val != .array and val != .object) {
        if (numval(val)) |f| {
            if (std.math.isNan(f)) return val;
            const low = if (start_in) |s| @max(f, @as(f64, @floatFromInt(s))) else f;
            const clamped = if (end_in) |e| @min(low, @as(f64, @floatFromInt(e)) - 1) else low;
            if (clamped == f and val != .float) return val;
            if (clamped == @trunc(clamped) and -9.0e18 < clamped and clamped < 9.0e18) {
                return JsonValue{ .integer = @intFromFloat(clamped) };
            }
            return JsonValue{ .float = clamped };
        }
        // bool, null, object: return as-is
        return val;
    }

    const vlen: i64 = size(val);

    // If end is specified but start is not, default start to 0
    var eff_start = start_in;
    if (end_in != null and eff_start == null) {
        eff_start = 0;
    }

    if (eff_start == null) return val;

    var start = eff_start.?;
    var end_val = vlen;

    if (start < 0) {
        end_val = vlen + start;
        if (end_val < 0) end_val = 0;
        start = 0;
    } else if (end_in) |e| {
        end_val = e;
        if (end_val < 0) {
            end_val = vlen + end_val;
            if (end_val < 0) end_val = 0;
        } else if (vlen < end_val) {
            end_val = vlen;
        }
    }

    if (vlen < start) start = vlen;

    if (start >= 0 and start <= end_val and end_val <= vlen) {
        if (val == .array) {
            const s_usize: usize = @intCast(start);
            const e_usize: usize = @intCast(end_val);
            const src = val.array.data.items[s_usize..e_usize];
            const new_arr_lr = try allocator.create(ListRef);
            new_arr_lr.* = .{ .data = try ListData.initCapacity(allocator, src.len) };
            const new_arr = new_arr_lr;
            for (src) |item| {
                try new_arr.append(item);
            }
            return JsonValue{ .array = new_arr };
        }
        if (val == .string) {
            const s_usize: usize = @intCast(start);
            const e_usize: usize = @intCast(end_val);
            return JsonValue{ .string = val.string[s_usize..e_usize] };
        }
    } else {
        if (val == .array) {
            const empty_arr_lr = try allocator.create(ListRef);
            empty_arr_lr.* = .{ .data = ListData.init(allocator) };
            const empty_arr = empty_arr_lr;
            _ = &empty_arr;
            return JsonValue{ .array = empty_arr };
        }
        if (val == .string) {
            return JsonValue{ .string = S_MT };
        }
    }

    return val;
}

// Pad a string to a target length.
pub fn pad(allocator: Allocator, s: []const u8, padding: i64, padchar: u8) ![]const u8 {
    if (padding >= 0) {
        const target: usize = @intCast(padding);
        if (s.len >= target) return s;
        var result = try allocator.alloc(u8, target);
        @memcpy(result[0..s.len], s);
        @memset(result[s.len..], padchar);
        return result;
    } else {
        const target: usize = @intCast(-padding);
        if (s.len >= target) return s;
        const pad_len = target - s.len;
        var result = try allocator.alloc(u8, target);
        @memset(result[0..pad_len], padchar);
        @memcpy(result[pad_len..], s);
        return result;
    }
}

// ============================================================================
// Walk — depth-first tree traversal with before/after callbacks.
// ============================================================================

// Pool of path buffers — one std.array_list.Managed([]const u8) per depth. Allocated
// once per top-level walk() call, grown on demand, and mutated in place as
// siblings are visited. Avoids allocating a fresh path slice per recursive
// call. Buffers are heap-allocated so that growing the outer list (on
// deeper recursion) does not invalidate pointers held by shallower frames.
const WalkPool = struct {
    allocator: Allocator,
    buffers: std.array_list.Managed(*std.array_list.Managed([]const u8)),

    fn init(allocator: Allocator) WalkPool {
        return .{
            .allocator = allocator,
            .buffers = std.array_list.Managed(*std.array_list.Managed([]const u8)).init(allocator),
        };
    }

    fn deinit(self: *WalkPool) void {
        for (self.buffers.items) |buf| {
            buf.deinit();
            self.allocator.destroy(buf);
        }
        self.buffers.deinit();
    }

    // Return the path buffer for the given depth, growing the pool if needed.
    fn at(self: *WalkPool, depth: usize) !*std.array_list.Managed([]const u8) {
        while (self.buffers.items.len <= depth) {
            const buf = try self.allocator.create(std.array_list.Managed([]const u8));
            buf.* = std.array_list.Managed([]const u8).init(self.allocator);
            try self.buffers.append(buf);
        }
        return self.buffers.items[depth];
    }
};

// Depth-first walk callback. The `path` slice is a shared, mutable buffer
// reused across all callback invocations for the lifetime of this top-level
// walk() call. Callbacks that need to retain the path MUST copy it
// (e.g. `allocator.dupe([]const u8, path)`); otherwise its contents will be
// overwritten by subsequent visits.
pub const WalkApply = *const fn (
    allocator: Allocator,
    key: ?[]const u8,
    val: JsonValue,
    parent: JsonValue,
    path: []const []const u8,
) anyerror!JsonValue;

pub fn walk(
    allocator: Allocator,
    val: JsonValue,
    before: ?WalkApply,
    after: ?WalkApply,
    maxdepth: i32,
) !JsonValue {
    var pool = WalkPool.init(allocator);
    defer pool.deinit();

    // Depth 0 path buffer (empty) — the root has no path entries.
    const root_buf = try pool.at(0);
    root_buf.clearRetainingCapacity();

    return walkDescend(allocator, &pool, val, before, after, maxdepth, null, .null, root_buf.items);
}

fn walkDescend(
    allocator: Allocator,
    pool: *WalkPool,
    val_in: JsonValue,
    before: ?WalkApply,
    after: ?WalkApply,
    maxdepth: i32,
    key: ?[]const u8,
    parent: JsonValue,
    path: []const []const u8,
) !JsonValue {
    var out = val_in;

    // Apply before callback.
    if (before) |apply| {
        out = try apply(allocator, key, out, parent, path);
    }

    // Check depth limit.
    if (maxdepth == 0 or (path.len > 0 and maxdepth > 0 and maxdepth <= @as(i32, @intCast(path.len)))) {
        return out;
    }

    if (isnode(out)) {
        // Get items (sorted key-value pairs).
        const kv_pairs = try items(allocator, out);
        if (kv_pairs == .array) {
            const depth = path.len;
            const child_depth = depth + 1;

            // Get (or create) the shared path buffer for this child depth,
            // and sync the prefix [0..depth] from the current path. Only
            // needed once per parent: siblings share the same prefix and
            // each overwrites slot [depth] below.
            const child_buf = try pool.at(child_depth);
            try child_buf.resize(child_depth);
            var i: usize = 0;
            while (i < depth) : (i += 1) {
                child_buf.items[i] = path[i];
            }

            for (kv_pairs.array.data.items) |pair| {
                if (pair != .array or pair.array.data.items.len < 2) continue;
                const ckey_val = pair.array.data.items[0];
                const child = pair.array.data.items[1];
                const ckey = if (ckey_val == .string) ckey_val.string else "";

                // Overwrite the last path slot for this sibling. The buffer
                // is shared across siblings — callbacks must copy the path
                // if they want to retain it.
                child_buf.items[depth] = ckey;

                const new_child = try walkDescend(
                    allocator,
                    pool,
                    child,
                    before,
                    after,
                    maxdepth,
                    ckey,
                    out,
                    child_buf.items,
                );

                // Update the output with the new child value.
                out = try setprop(allocator, out, ckey_val, new_child);
            }
        }
    }

    // Apply after callback.
    if (after) |apply| {
        out = try apply(allocator, key, out, parent, path);
    }

    return out;
}

// ============================================================================
// Merge — deep-merge a list of values. Later values override.
// ============================================================================

pub fn merge(allocator: Allocator, val: JsonValue, maxdepth: i32) !JsonValue {
    if (val != .array) return val;

    const list = val.array.data.items;
    if (list.len == 0) return .null;
    if (list.len == 1) return list[0];

    const md: i32 = if (maxdepth < 0) 0 else maxdepth;

    // Special case: depth 0 returns empty container of last element's type.
    if (md == 0) {
        const last = list[list.len - 1];
        if (islist(last)) return try JsonValue.makeList(allocator);
        if (ismap(last)) {
            const obj = try allocator.create(MapRef);
            obj.* = .{ .data = .empty, .allocator = allocator };
            _ = &obj;
            return JsonValue{ .object = obj };
        }
        return last;
    }

    // Use first element directly (not cloned) — matches TS/Go in-place
    // mutation semantics. With *MapRef/*ListRef, callers holding list[0]
    // see the merged result.
    var out = list[0];

    for (list[1..]) |obj| {
        if (!isnode(obj)) {
            out = obj;
        } else {
            out = try mergeNodes(allocator, out, obj, md, 0);
        }
    }

    return out;
}

fn mergeNodes(
    allocator: Allocator,
    dst: JsonValue,
    src: JsonValue,
    maxdepth: i32,
    depth: i32,
) !JsonValue {
    // At depth limit: just replace.
    if (maxdepth > 0 and depth >= maxdepth) {
        return src;
    }

    if (!isnode(src)) return src;
    if (!isnode(dst)) return try clone(allocator, src);

    // Types differ: src wins.
    if ((ismap(src) and !ismap(dst)) or (islist(src) and !islist(dst))) {
        return try clone(allocator, src);
    }

    // Both maps: deep merge. Clone dst so the caller's existing reference
    // is unchanged; callers that want in-place semantics either take the
    // return value or use the dedicated mergeIntoMap below.
    if (ismap(src) and ismap(dst)) {
        var result = try clone(allocator, dst);
        var it = src.object.iterator();
        while (it.next()) |kv| {
            const key_str = kv.key_ptr.*;
            const src_val = kv.value_ptr.*;
            const key_json = JsonValue{ .string = key_str };

            if (result.object.get(key_str)) |dst_val| {
                if (isnode(src_val) and isnode(dst_val)) {
                    const merged = try mergeNodes(allocator, dst_val, src_val, maxdepth, depth + 1);
                    result = try setprop(allocator, result, key_json, merged);
                } else {
                    result = try setprop(allocator, result, key_json, src_val);
                }
            } else {
                result = try setprop(allocator, result, key_json, src_val);
            }
        }
        return result;
    }

    // Both lists: element-by-element overlay.
    if (islist(src) and islist(dst)) {
        var result = try clone(allocator, dst);
        for (src.array.data.items, 0..) |item, i| {
            const idx_json = JsonValue{ .integer = @intCast(i) };
            if (i < dst.array.data.items.len) {
                const dst_item = dst.array.data.items[i];
                if (isnode(item) and isnode(dst_item)) {
                    const merged = try mergeNodes(allocator, dst_item, item, maxdepth, depth + 1);
                    result = try setprop(allocator, result, idx_json, merged);
                } else {
                    result = try setprop(allocator, result, idx_json, item);
                }
            } else {
                result = try setprop(allocator, result, idx_json, item);
            }
        }
        return result;
    }

    return src;
}

// In-place map merge: copy every key/value from src into dst, replacing
// dst's entries. Used by validationModify's empty-spec branch where the
// caller needs the merged result visible through the original *MapRef.
fn mergeIntoMap(dst: JsonValue, src: JsonValue) !void {
    if (dst != .object or src != .object) return;
    var it = src.object.iterator();
    while (it.next()) |kv| {
        try dst.object.put(kv.key_ptr.*, kv.value_ptr.*);
    }
}

// ============================================================================
// GetPath — resolve a dotted path string against a store.
// ============================================================================

pub fn getpath(allocator: Allocator, path_val: JsonValue, store: JsonValue) anyerror!JsonValue {
    return getpathInj(allocator, path_val, store, null);
}

pub fn getpathInj(allocator: Allocator, path_val: JsonValue, store_in: JsonValue, inj: ?*Injection) anyerror!JsonValue {
    var store = store_in;
    var parts_buf: [64][]const u8 = undefined;
    var numparts: usize = 0;

    // Parse path into parts.
    switch (path_val) {
        .string => |s| {
            if (s.len == 0) {
                parts_buf[0] = S_MT;
                numparts = 1;
            } else {
                var it = std.mem.splitScalar(u8, s, '.');
                while (it.next()) |part| {
                    if (numparts < parts_buf.len) {
                        parts_buf[numparts] = part;
                        numparts += 1;
                    }
                }
            }
        },
        .array => |arr| {
            // A number part reads as String(n); any other part that is not a
            // string makes the whole path miss.
            for (arr.data.items) |item| {
                const part: []const u8 = switch (item) {
                    .string => |s| s,
                    .integer, .float, .number_string => try numtext(allocator, item),
                    else => return .null,
                };
                if (numparts < parts_buf.len) {
                    parts_buf[numparts] = part;
                    numparts += 1;
                }
            }
        },
        .integer, .float, .number_string => {
            parts_buf[0] = try numtext(allocator, path_val);
            numparts = 1;
        },
        .null => {
            // Null path without injection → return null.
            // With injection, null path returns the source.
            if (inj == null) return .null;
            return getpropFromStore(store);
        },
        else => return .null,
    }

    const parts = parts_buf[0..numparts];

    // A condensed store reads as the node it was built from, touching only the
    // nodes on the path. A base changes what the walk below starts from, so a
    // read with one expands the store instead.
    if (iscondensed(store)) {
        if (inj == null or 0 == inj.?.base.len) {
            return condenseMaterialise(allocator, store, condenseWalk(store, condenseRoot(store), parts));
        }
        store = try expand(allocator, store);
    }

    // An empty path finds the source, with an injection or without; "." is
    // the one that finds dparent.
    if (numparts == 1 and parts[0].len == 0) return getpropFromStore(store);
    // Single "." (splits to ["",""]) → return dparent.
    if (numparts == 2 and parts[0].len == 0 and parts[1].len == 0) {
        if (inj) |ij| return ij.dparent;
        return getpropFromStore(store);
    }

    // Single part: check store directly first (for $ commands etc).
    if (numparts == 1) {
        if (store == .object) {
            if (store.object.get(parts[0])) |v| {
                // If the value is a function, call it.
                if (v == .function) return try v.function(allocator);
                return v;
            }
        }
    }

    // Resolve through $TOP (or dparent for relative paths). However if the
    // path's first part already matches a key in store, start from store
    // directly — this lets absolute paths like "$TOP.z.p" walk without
    // double-traversing $TOP. Mirrors what the Rust port does (its
    // get_path_inj starts with src = store when there's no base).
    var val = if (numparts > 0 and parts[0].len > 0 and store == .object and store.object.get(parts[0]) != null)
        store
    else
        getpropFromStore(store);

    // Meta-path syntax: "name$~rest" or "name$=rest" on the first part.
    if (numparts > 0 and inj != null and inj.?.meta != .null) {
        const first = parts[0];
        // Find "$~" or "$=" in first part.
        if (std.mem.indexOf(u8, first, "$~") orelse std.mem.indexOf(u8, first, "$=")) |dpos| {
            const meta_key = first[0..dpos];
            const rest = first[dpos + 2 ..];
            val = try getprop(allocator, inj.?.meta, JsonValue{ .string = meta_key }, .null);
            parts_buf[0] = rest;
        }
    }

    var pI: usize = 0;
    while (pI < numparts) : (pI += 1) {
        if (val == .null) break;
        const part = parts[pI];

        // Handle $REF:subpath$ — resolve subpath in $SPEC, use result as part.
        if (inj != null and part.len > 5 and std.mem.startsWith(u8, part, "$REF:") and part[part.len - 1] == '$') {
            const subpath = part[5 .. part.len - 1];
            const spec_val = if (store == .object) store.object.get(S_DSPEC) orelse .null else .null;
            if (spec_val != .null) {
                const result = try getpath(allocator, JsonValue{ .string = subpath }, spec_val);
                const effective = try stringify(allocator, result, null);
                val = try resolvePart(allocator, val, effective, inj);
            }
            continue;
        }

        // Handle $GET:subpath$ — resolve subpath in store data, use result as part.
        if (inj != null and part.len > 5 and std.mem.startsWith(u8, part, "$GET:") and part[part.len - 1] == '$') {
            const subpath = part[5 .. part.len - 1];
            const result = try getpath(allocator, JsonValue{ .string = subpath }, store);
            const effective = try stringify(allocator, result, null);
            val = try resolvePart(allocator, val, effective, inj);
            continue;
        }

        // Handle $META:subpath$ — resolve subpath in injection metadata.
        if (inj != null and part.len > 6 and std.mem.startsWith(u8, part, "$META:") and part[part.len - 1] == '$') {
            const subpath = part[6 .. part.len - 1];
            const ij = inj.?;
            if (ij.meta != .null) {
                const result = try getpathInj(allocator, JsonValue{ .string = subpath }, ij.meta, null);
                const effective = try stringify(allocator, result, null);
                val = try resolvePart(allocator, val, effective, inj);
            }
            continue;
        }

        // Handle empty parts (from consecutive dots): ancestor traversal.
        if (part.len == 0) {
            // Count consecutive empty parts as ascend levels.
            var ascends: usize = 0;
            while (pI + 1 < numparts and parts[pI + 1].len == 0) {
                ascends += 1;
                pI += 1;
            }

            if (inj != null and ascends > 0) {
                const ij = inj.?;
                // Last group of dots with no trailing part: adjust.
                if (pI == numparts - 1) {
                    if (ascends > 0) ascends -= 1;
                }

                if (ascends == 0) {
                    val = ij.dparent;
                } else {
                    // Build full path from dpath minus ascends, plus remaining parts.
                    const dpath = ij.dpath;
                    const cutLen = if (ascends > dpath.len) 0 else dpath.len - ascends;
                    var fullpath = std.array_list.Managed([]const u8).init(allocator);
                    for (dpath[0..cutLen]) |dp| try fullpath.append(dp);
                    if (pI + 1 < numparts) {
                        for (parts[pI + 1 .. numparts]) |rp| try fullpath.append(rp);
                    }
                    if (ascends <= dpath.len) {
                        // Walk the fullpath array against the store directly.
                        var resolved = store;
                        var prev_fp: []const u8 = "";
                        for (fullpath.items) |fp| {
                            if (resolved == .null) break;
                            // Skip synthetic $: markers.
                            if (fp.len > 2 and std.mem.startsWith(u8, fp, "$:")) continue;
                            // Skip duplicate consecutive $TOP entries.
                            if (std.mem.eql(u8, fp, S_DTOP) and std.mem.eql(u8, prev_fp, S_DTOP)) continue;
                            prev_fp = fp;
                            if (resolved == .object) {
                                if (resolved.object.get(fp)) |v| {
                                    resolved = v;
                                } else {
                                    resolved = .null;
                                }
                            } else if (resolved == .array) {
                                const idx = listIndex(JsonValue{ .string = fp }) orelse {
                                    resolved = .null;
                                    break;
                                };
                                if (idx < resolved.array.data.items.len) {
                                    resolved = resolved.array.data.items[idx];
                                } else {
                                    resolved = .null;
                                }
                            } else {
                                resolved = .null;
                            }
                        }
                        val = resolved;
                    } else {
                        val = .null;
                    }
                    return val;
                }
            } else {
                val = if (inj) |ij| ij.dparent else val;
            }
            continue;
        }

        val = try resolvePart(allocator, val, part, inj);
    }

    return val;
}

fn resolvePart(allocator: Allocator, val: JsonValue, part_in: []const u8, inj: ?*const Injection) !JsonValue {
    // Handle $$ escape → $.
    var part = part_in;
    if (std.mem.indexOf(u8, part, "$$")) |_| {
        var buf = std.array_list.Managed(u8).init(allocator);
        var i: usize = 0;
        while (i < part.len) {
            if (i + 1 < part.len and part[i] == '$' and part[i + 1] == '$') {
                buf.append('$') catch {};
                i += 2;
            } else {
                buf.append(part[i]) catch {};
                i += 1;
            }
        }
        part = buf.items;
    }

    // Handle $KEY → replace with injection key.
    if (std.mem.eql(u8, part, "$KEY")) {
        if (inj) |ij| {
            part = ij.key;
        }
    }

    if (val == .object) {
        return val.object.get(part) orelse .null;
    } else if (val == .array) {
        const idx = listIndex(JsonValue{ .string = part }) orelse return .null;
        if (idx < val.array.data.items.len) {
            return val.array.data.items[idx];
        }
        return .null;
    }
    return .null;
}

fn getpropFromStore(store: JsonValue) JsonValue {
    if (store == .object) {
        return store.object.get(S_DTOP) orelse store;
    }
    return store;
}

// ============================================================================
// SetPath — set a value at a dotted path in a store.
// ============================================================================

pub fn setpath(allocator: Allocator, store: JsonValue, path_val: JsonValue, val: JsonValue) !JsonValue {
    return setpathWith(allocator, store, path_val, val, .null);
}

/// setpath with an injdef: its `base` names the store key the path starts
/// from, falling back to the store itself when that key is absent or null.
pub fn setpathWith(allocator: Allocator, store: JsonValue, path_val: JsonValue, val: JsonValue, injdef: JsonValue) !JsonValue {
    // Same contract as setprop and delprop: a condensed store is immutable.
    if (iscondensed(store)) return error.CondensedImmutable;

    var parts_buf: [64][]const u8 = undefined;
    var is_numeric: [64]bool = undefined;
    var numparts: usize = 0;

    switch (path_val) {
        .string => |s| {
            var it = std.mem.splitScalar(u8, s, '.');
            while (it.next()) |part| {
                if (numparts < parts_buf.len) {
                    parts_buf[numparts] = part;
                    is_numeric[numparts] = false;
                    numparts += 1;
                }
            }
        },
        .array => |arr| {
            for (arr.data.items) |item| {
                if (numparts < parts_buf.len) {
                    switch (item) {
                        .string => |s| {
                            parts_buf[numparts] = s;
                            is_numeric[numparts] = false;
                        },
                        .integer, .float, .number_string => {
                            parts_buf[numparts] = try numtext(allocator, item);
                            is_numeric[numparts] = true;
                        },
                        else => {
                            parts_buf[numparts] = "";
                            is_numeric[numparts] = false;
                        },
                    }
                    numparts += 1;
                }
            }
        },
        else => return store,
    }

    if (numparts == 0) return store;

    const parts = parts_buf[0..numparts];
    const base = try getprop(allocator, injdef, JsonValue{ .string = S_base }, .null);
    var parent = try getprop(allocator, store, base, store);

    // Navigate to the parent of the final key, creating nodes as needed.
    var i: usize = 0;
    while (i < numparts - 1) : (i += 1) {
        const part = parts[i];
        const key_json = JsonValue{ .string = part };
        var next = try getprop(allocator, parent, key_json, .null);
        if (!isnode(next)) {
            // Create array if the next part is a numeric from an array path, else object.
            if (i + 1 < numparts and is_numeric[i + 1]) {
                next = try JsonValue.makeList(allocator);
            } else {
                next = try JsonValue.makeMap(allocator);
            }
            parent = try setprop(allocator, parent, key_json, next);
        }
        parent = next;
    }

    // Set the final value. Return the modified parent node.
    const last_key = JsonValue{ .string = parts[numparts - 1] };
    return try setprop(allocator, parent, last_key, val);
}

// ============================================================================
// Injection — state carried through recursive spec injection.
// Mirrors the Go/TS Injection struct for three-phase key processing.
// ============================================================================

// Modify callback — called after each injection step to post-process values.
pub const ModifyFn = *const fn (
    allocator: Allocator,
    val: JsonValue,
    key: []const u8,
    parent: JsonValue,
    inj: *Injection,
    store: JsonValue,
) void;

pub const Injection = struct {
    allocator: Allocator,
    mode: i32 = M_VAL,
    full: bool = false,
    skip: bool = false, // Set by handlers to suppress setval.
    validate_mode: bool = false, // Enables $STRING/$NUMBER/etc validation commands.
    exact_mode: bool = false, // Exact matching mode for select.
    named: bool = false, // Current map node names keys of its own (not $ commands).
    key_i: usize = 0,
    key: []const u8 = S_DTOP,
    val: JsonValue = .null,
    parent: JsonValue = .null,
    base: []const u8 = S_DTOP,
    prior: ?*Injection = null,
    dparent: JsonValue = .null,

    // Heap-allocated slices from the arena.
    keys: [][]const u8,
    path: [][]const u8,
    nodes: []JsonValue,
    dpath: [][]const u8,

    // Metadata for injection context.
    meta: JsonValue = .null,

    // Optional modify callback — called after each injection step.
    modify: ?ModifyFn = null,

    // Shared error collector (pointer so all children share it).
    errs: *std.array_list.Managed([]const u8),

    // Create a child injection for processing key at keys[key_i].
    pub fn child(self: *Injection, key_i: usize, keys: []const []const u8) !*Injection {
        const a = self.allocator;
        const k = if (key_i < keys.len) keys[key_i] else S_MT;

        // Extend path: parent path + new key.
        var new_path = try a.alloc([]const u8, self.path.len + 1);
        @memcpy(new_path[0..self.path.len], self.path);
        new_path[self.path.len] = k;

        // Extend nodes: parent nodes + current val.
        var new_nodes = try a.alloc(JsonValue, self.nodes.len + 1);
        @memcpy(new_nodes[0..self.nodes.len], self.nodes);
        new_nodes[self.nodes.len] = self.val;

        // Copy dpath.
        const new_dpath = try a.alloc([]const u8, self.dpath.len);
        @memcpy(new_dpath, self.dpath);

        // Copy keys.
        const new_keys = try a.alloc([]const u8, keys.len);
        @memcpy(new_keys, keys);

        const c = try a.create(Injection);
        c.* = Injection{
            .allocator = a,
            .mode = self.mode,
            .full = false,
            .key_i = key_i,
            .key = k,
            .val = getprop(a, self.val, JsonValue{ .string = k }, .null) catch .null,
            .parent = self.val,
            .base = self.base,
            .prior = self,
            .dparent = self.dparent,
            .keys = new_keys,
            .path = new_path,
            .nodes = new_nodes,
            .dpath = new_dpath,
            .meta = self.meta,
            .modify = self.modify,
            .validate_mode = self.validate_mode,
            .exact_mode = self.exact_mode,
            .errs = self.errs,
        };
        return c;
    }

    // Set a value in the parent node (or an ancestor).
    pub fn setval(self: *Injection, val: JsonValue, ancestor: usize) !JsonValue {
        const a = self.allocator;
        if (ancestor < 2) {
            // A list keeps the removed slot as a hole until inject's loop ends.
            if (val == .null and self.parent == .array) {
                self.parent = setprop(a, self.parent, JsonValue{ .string = self.key }, HOLE) catch self.parent;
            } else if (val == .null) {
                self.parent = delprop(a, self.parent, JsonValue{ .string = self.key }) catch self.parent;
            } else {
                self.parent = setprop(a, self.parent, JsonValue{ .string = self.key }, val) catch self.parent;
            }
            return self.parent;
        } else {
            // Ancestor access via nodes/path.
            const nlen = self.nodes.len;
            const plen = self.path.len;
            if (ancestor > nlen or ancestor > plen) return self.parent;
            const aval = self.nodes[nlen - ancestor];
            const akey = self.path[plen - ancestor];
            if (val == .null) {
                _ = delprop(a, aval, JsonValue{ .string = akey }) catch {};
            } else {
                _ = setprop(a, aval, JsonValue{ .string = akey }, val) catch {};
            }
            return aval;
        }
    }

    // Advance dparent down the data tree based on the current path.
    pub fn descend(self: *Injection) void {
        const a = self.allocator;
        var parentkey: []const u8 = S_MT;
        if (self.path.len >= 2) {
            parentkey = self.path[self.path.len - 2];
        }

        if (self.dparent == .null) {
            if (self.dpath.len > 1) {
                self.dpath = appendSlice(a, []const u8, self.dpath, parentkey) catch self.dpath;
            }
        } else {
            if (parentkey.len > 0) {
                self.dparent = getprop(a, self.dparent, JsonValue{ .string = parentkey }, .null) catch .null;

                const lastpart: []const u8 = if (self.dpath.len > 0)
                    self.dpath[self.dpath.len - 1]
                else
                    S_MT;

                // Check for synthetic path marker "$:key".
                const marker = std.fmt.allocPrint(a, "$:{s}", .{parentkey}) catch S_MT;
                if (std.mem.eql(u8, lastpart, marker)) {
                    // Pop synthetic marker.
                    self.dpath = self.dpath[0 .. self.dpath.len - 1];
                } else {
                    self.dpath = appendSlice(a, []const u8, self.dpath, parentkey) catch self.dpath;
                }
            }
        }
    }
};

// The marker setval leaves in a list slot it removes, until inject's loop for
// the list ends: a function, so no data value can equal it.
fn holeFn(_: Allocator) anyerror!JsonValue {
    return .null;
}

const HOLE = JsonValue{ .function = &holeFn };

fn ishole(val: JsonValue) bool {
    return val == .function and val.function == &holeFn;
}

fn appendSlice(allocator: Allocator, comptime T: type, existing: []const T, item: T) ![]T {
    var new = try allocator.alloc(T, existing.len + 1);
    @memcpy(new[0..existing.len], existing);
    new[existing.len] = item;
    return new;
}

// ============================================================================
// Inject — core injection function with three-phase key processing.
// ============================================================================

pub fn inject(allocator: Allocator, val: JsonValue, store: JsonValue, inj_opt: ?*Injection) anyerror!JsonValue {
    var inj: *Injection = undefined;

    if (inj_opt == null or (inj_opt != null and inj_opt.?.mode == 0)) {
        // Root injection: wrap val in a virtual parent.
        const parent_obj = try allocator.create(MapRef);
        parent_obj.* = .{ .data = .empty, .allocator = allocator };
        try parent_obj.put(S_DTOP, val);
        const parent_val = JsonValue{ .object = parent_obj };

        var errs: *std.array_list.Managed([]const u8) = undefined;
        if (inj_opt) |existing| {
            errs = existing.errs;
        } else {
            errs = try allocator.create(std.array_list.Managed([]const u8));
            errs.* = std.array_list.Managed([]const u8).init(allocator);
        }

        var init_keys = try allocator.alloc([]const u8, 1);
        init_keys[0] = S_DTOP;
        var init_path = try allocator.alloc([]const u8, 1);
        init_path[0] = S_DTOP;
        var init_nodes = try allocator.alloc(JsonValue, 1);
        init_nodes[0] = parent_val;
        var init_dpath = try allocator.alloc([]const u8, 1);
        init_dpath[0] = S_DTOP;

        inj = try allocator.create(Injection);
        inj.* = Injection{
            .allocator = allocator,
            .mode = M_VAL,
            .key = S_DTOP,
            .val = val,
            .parent = parent_val,
            .base = S_DTOP,
            .dparent = store,
            .keys = init_keys,
            .path = init_path,
            .nodes = init_nodes,
            .dpath = init_dpath,
            .errs = errs,
        };

        // Merge in partial init if provided.
        if (inj_opt) |existing| {
            if (existing.dparent != .null) inj.dparent = existing.dparent;
            if (existing.dpath.len > 0) inj.dpath = existing.dpath;
            if (existing.modify != null) inj.modify = existing.modify;
            if (existing.meta != .null) inj.meta = existing.meta;
            if (existing.validate_mode) inj.validate_mode = true;
            if (existing.exact_mode) inj.exact_mode = true;
        }
    } else {
        inj = inj_opt.?;
    }

    inj.descend();
    var current = val;

    inj.named = false;

    if (isnode(val)) {
        // Get sorted keys: normal first, then command keys.
        var normal_keys = std.array_list.Managed([]const u8).init(allocator);
        var transform_keys = std.array_list.Managed([]const u8).init(allocator);

        const all_keys = try keysof(allocator, current);
        if (all_keys == .array) {
            for (all_keys.array.data.items) |k| {
                if (k != .string) continue;
                const ks = k.string;
                if (std.mem.indexOf(u8, ks, S_BDS) != null) {
                    try transform_keys.append(ks);
                } else {
                    try normal_keys.append(ks);
                }
            }
        }

        var node_keys = std.array_list.Managed([]const u8).init(allocator);
        for (normal_keys.items) |k| try node_keys.append(k);
        for (transform_keys.items) |k| try node_keys.append(k);
        inj.named = ismap(val) and 0 < normal_keys.items.len;

        // nkI is signed so cmdRef's `prior.key_i -%= 1` on a fresh 0 wraps to
        // max-usize and bit-casts back to -1 here — then `nkI += 1` lands on
        // the same index again, re-visiting the slot that cmdRef has just
        // filled, or that the parent list has just shifted into place.
        var nkI: isize = 0;
        while (nkI < @as(isize, @intCast(node_keys.items.len))) {
            const nodekey = node_keys.items[@as(usize, @intCast(nkI))];

            var childinj = try inj.child(@as(usize, @intCast(nkI)), node_keys.items);
            childinj.mode = M_KEYPRE;

            // Phase 1: KEYPRE — inject the key string.
            const pre_key = try injectStr(allocator, nodekey, store, childinj);

            // Injection may modify child processing state.
            nkI = @as(isize, @bitCast(childinj.key_i));
            node_keys = blk: {
                var nk = std.array_list.Managed([]const u8).init(allocator);
                for (childinj.keys) |k| try nk.append(k);
                break :blk nk;
            };
            current = childinj.parent;

            if (pre_key != .null) {
                const prekey_str = if (pre_key == .string) pre_key.string else nodekey;
                const childval = try getprop(allocator, current, JsonValue{ .string = prekey_str }, .null);
                childinj.val = childval;
                childinj.mode = M_VAL;

                // Phase 2: VAL — inject the child value.
                _ = try inject(allocator, childval, store, childinj);

                nkI = @as(isize, @bitCast(childinj.key_i));
                node_keys = blk: {
                    var nk = std.array_list.Managed([]const u8).init(allocator);
                    for (childinj.keys) |k| try nk.append(k);
                    break :blk nk;
                };
                current = childinj.parent;

                // Phase 3: KEYPOST — post-process the key.
                childinj.mode = M_KEYPOST;
                _ = try injectStr(allocator, nodekey, store, childinj);

                nkI = @as(isize, @bitCast(childinj.key_i));
                node_keys = blk: {
                    var nk = std.array_list.Managed([]const u8).init(allocator);
                    for (childinj.keys) |k| try nk.append(k);
                    break :blk nk;
                };
                current = childinj.parent;
            }

            nkI += 1;
        }

        if (current == .array) {
            const elems = current.array.data.items;
            var kept: usize = 0;
            for (elems) |elem| {
                if (ishole(elem)) continue;
                elems[kept] = elem;
                kept += 1;
            }
            current.array.data.items.len = kept;
        }
    } else if (val == .string) {
        // Inject paths into string scalars.
        inj.mode = M_VAL;
        const result = try injectStr(allocator, val.string, store, inj);
        if (!inj.skip and (result != .null or val != .null)) {
            _ = try inj.setval(result, 0);
        }
        current = result;
    }

    inj.val = current;

    // Call modify callback if set (skip suppresses modify too — the zig
    // spelling of the canonical `SKIP !== val` guard around both setval
    // and modify). Reset skip only after both checks have seen it.
    if (!inj.skip) {
        if (inj.modify) |modify_fn| {
            const stored: JsonValue = getprop(allocator, inj.parent, JsonValue{ .string = inj.key }, .null) catch .null;
            const mval: JsonValue = if (ishole(stored)) .null else stored;
            modify_fn(allocator, mval, inj.key, inj.parent, inj, store);
        }
    }
    inj.skip = false;

    // Return value is the top-level result.
    return try getprop(allocator, inj.parent, JsonValue{ .string = S_DTOP }, .null);
}

// ============================================================================
// injectStr — resolve backtick path references using the Injection context.
// ============================================================================

fn injectStr(allocator: Allocator, val: []const u8, store: JsonValue, inj: *Injection) !JsonValue {
    if (val.len == 0) return JsonValue{ .string = S_MT };

    // Full injection: entire string is `path` (possibly with trailing digits).
    if (val.len >= 2 and val[0] == '`' and val[val.len - 1] == '`') {
        var inner_bt: usize = 0;
        for (val[1 .. val.len - 1]) |c| {
            if (c == '`') inner_bt += 1;
        }
        if (inner_bt == 0) {
            inj.full = true;
            var pathref = val[1 .. val.len - 1];
            pathref = stripCmdDigits(pathref);
            pathref = resolveSpecialEscapes(allocator, pathref);
            return try resolvePathOrCmd(allocator, pathref, store, inj);
        }
    }

    // No backticks → return as-is.
    if (std.mem.indexOf(u8, val, "`") == null) {
        return JsonValue{ .string = val };
    }

    // Partial injection: replace each `ref` segment.
    inj.full = false;
    var result = std.array_list.Managed(u8).init(allocator);
    var i: usize = 0;
    while (i < val.len) {
        if (val[i] == '`') {
            const close = std.mem.indexOfScalarPos(u8, val, i + 1, '`');
            if (close) |end| {
                var ref = val[i + 1 .. end];
                ref = resolveSpecialEscapes(allocator, ref);
                const found = try resolvePathOnly(allocator, ref, store, inj);
                if (found == .string) {
                    try result.appendSlice(found.string);
                } else if (found == .null) {
                    // Check if the key actually exists in the store with a null value
                    // vs being absent. If present, stringify as "null".
                    const exists = blk: {
                        if (store == .object) {
                            if (store.object.get(ref) != null) break :blk true;
                            // Check in $TOP
                            if (store.object.get(S_DTOP)) |top| {
                                if (top == .object and top.object.get(ref) != null) break :blk true;
                            }
                        }
                        break :blk false;
                    };
                    if (exists) try result.appendSlice("null");
                } else if (isnode(found)) {
                    // Nodes use compact JSON format in partial injections.
                    try result.appendSlice(try jsonifyCompact(allocator, found));
                } else {
                    try result.appendSlice(try stringifyInner(allocator, found));
                }
                i = end + 1;
            } else {
                try result.append(val[i]);
                i += 1;
            }
        } else {
            try result.append(val[i]);
            i += 1;
        }
    }
    return JsonValue{ .string = result.items };
}

// Resolve a path reference that may be a command or a data path.
fn resolvePathOrCmd(allocator: Allocator, pathref: []const u8, store: JsonValue, inj: *Injection) !JsonValue {
    // Built-in escape commands (always resolve regardless of mode).
    if (std.mem.eql(u8, pathref, "$BT")) return JsonValue{ .string = S_BT };
    if (std.mem.eql(u8, pathref, "$DS")) return JsonValue{ .string = S_DS };

    // Command dispatch — mode-sensitive. A command is a single part: a
    // dotted reference such as `$KEY.name` is a path, as canonical getpath reads it.
    if (pathref.len > 0 and pathref[0] == '$') {
        if (std.mem.indexOfScalar(u8, pathref, '.') == null) {
            return try dispatchCmd(allocator, pathref, store, inj);
        }
        return try getpathInj(allocator, JsonValue{ .string = pathref }, store, inj);
    }

    // Relative path — use getpathInj so ancestor traversal uses dpath.
    if (pathref.len > 0 and pathref[0] == '.') {
        return try getpathInj(allocator, JsonValue{ .string = pathref }, store, inj);
    }

    // Validation metadata references carry an operator: `$~` injects the
    // resolved value, while `$=` rewrites the slot as an $EXACT validator
    // and revisits it. Other absolute paths retain ordinary getpath
    // semantics (notably the empty path resolves to $TOP, not the store).
    if (inj.validate_mode and
        (std.mem.indexOf(u8, pathref, "$~") != null or std.mem.indexOf(u8, pathref, "$=") != null))
    {
        const found = try getpathInj(allocator, JsonValue{ .string = pathref }, store, inj);
        // A key has no slot to rewrite.
        if (inj.mode == M_VAL and std.mem.indexOf(u8, pathref, "$=") != null) {
            const exact = try allocator.create(ListRef);
            exact.* = .{ .data = ListData.init(allocator) };
            try exact.append(JsonValue{ .string = S_BEXACT });
            try exact.append(found);
            _ = try inj.setval(JsonValue{ .array = exact }, 0);
            inj.key_i = std.math.maxInt(usize);
            inj.skip = true;
            return .null;
        }
        return found;
    }

    return try getpath(allocator, JsonValue{ .string = pathref }, store);
}

// Resolve a path reference (no command dispatch — used for partial injections).
fn resolvePathOnly(allocator: Allocator, pathref: []const u8, store: JsonValue, inj: *Injection) !JsonValue {
    if (std.mem.eql(u8, pathref, "$BT")) return JsonValue{ .string = S_BT };
    if (std.mem.eql(u8, pathref, "$DS")) return JsonValue{ .string = S_DS };

    if (pathref.len > 0 and pathref[0] == '.') {
        return try getpathInj(allocator, JsonValue{ .string = pathref }, store, inj);
    }

    return try getpath(allocator, JsonValue{ .string = pathref }, store);
}

fn resolveRelativePath(allocator: Allocator, pathref: []const u8, dparent: JsonValue) anyerror!JsonValue {
    var dots: usize = 0;
    while (dots < pathref.len and pathref[dots] == '.') dots += 1;

    const rest = pathref[dots..];
    if (rest.len == 0) return dparent;

    var val = dparent;
    var it = std.mem.splitScalar(u8, rest, '.');
    while (it.next()) |part| {
        if (val == .null) break;
        val = try getprop(allocator, val, JsonValue{ .string = part }, .null);
    }
    return val;
}

// ============================================================================
// Command dispatch — routes $ commands to handlers based on mode.
// ============================================================================

fn dispatchCmd(allocator: Allocator, cmd: []const u8, store: JsonValue, inj: *Injection) !JsonValue {
    if (std.mem.eql(u8, cmd, "$COPY")) return try cmdCopy(allocator, inj);
    if (std.mem.eql(u8, cmd, "$DELETE")) return cmdDelete(inj);
    if (std.mem.eql(u8, cmd, "$KEY")) return cmdKey(inj);
    if (std.mem.eql(u8, cmd, "$MERGE")) return try cmdMerge(allocator, inj, store);
    if (std.mem.eql(u8, cmd, "$ANNO")) return cmdAnno(inj);
    if (std.mem.eql(u8, cmd, "$FORMAT")) return try cmdFormat(allocator, inj, store);
    if (std.mem.eql(u8, cmd, "$EACH")) return try cmdEach(allocator, inj, store);
    if (std.mem.eql(u8, cmd, "$PACK")) return try cmdPack(allocator, inj, store);
    if (std.mem.eql(u8, cmd, "$REF")) return try cmdRef(allocator, inj, store);
    if (std.mem.eql(u8, cmd, "$APPLY")) return try cmdApply(allocator, inj);

    // Validation commands — only active when validate_mode is set.
    if (inj.validate_mode) {
        if (std.mem.eql(u8, cmd, "$STRING")) return try cmdValidateType(allocator, inj, S_string, T_string);
        if (std.mem.eql(u8, cmd, "$NUMBER")) return try cmdValidateType(allocator, inj, S_number, T_number);
        if (std.mem.eql(u8, cmd, "$INTEGER")) return try cmdValidateType(allocator, inj, S_integer, T_integer);
        if (std.mem.eql(u8, cmd, "$DECIMAL")) return try cmdValidateType(allocator, inj, S_decimal, T_decimal);
        if (std.mem.eql(u8, cmd, "$BOOLEAN")) return try cmdValidateType(allocator, inj, S_boolean, T_boolean);
        if (std.mem.eql(u8, cmd, "$NULL")) return try cmdValidateType(allocator, inj, S_null, T_null);
        if (std.mem.eql(u8, cmd, "$NIL")) return try cmdValidateNil(allocator, inj);
        if (std.mem.eql(u8, cmd, "$MAP")) return try cmdValidateType(allocator, inj, S_map, T_map);
        if (std.mem.eql(u8, cmd, "$LIST")) return try cmdValidateType(allocator, inj, S_list, T_list);
        if (std.mem.eql(u8, cmd, "$FUNCTION")) return try cmdValidateType(allocator, inj, S_function, T_function);
        if (std.mem.eql(u8, cmd, "$INSTANCE")) return try cmdValidateType(allocator, inj, S_instance, T_instance);
        if (std.mem.eql(u8, cmd, "$ANY")) return try cmdValidateAny(allocator, inj);
        if (std.mem.eql(u8, cmd, "$EXACT")) return try cmdValidateExactCmd(allocator, inj);
        if (std.mem.eql(u8, cmd, "$NOF")) return try validateCount(allocator, inj, "$NOF", true, store);
        if (std.mem.eql(u8, cmd, "$ALL")) return try validateCount(allocator, inj, "$ALL", false, store);
        if (std.mem.eql(u8, cmd, "$LEN")) return try validateBound(allocator, inj, "$LEN", store);
        if (std.mem.eql(u8, cmd, "$RANGE")) return try validateBound(allocator, inj, "$RANGE", store);
        if (std.mem.eql(u8, cmd, "$LIKE")) return try validateBound(allocator, inj, "$LIKE", store);
        if (std.mem.eql(u8, cmd, "$REST")) return try cmdValidateRest(allocator, inj);
        if (std.mem.eql(u8, cmd, "$KEYS")) return try cmdValidateKeys(allocator, inj, store);
        if (std.mem.eql(u8, cmd, "$MATCH")) return try cmdValidateMatch(allocator, inj);
        if (std.mem.eql(u8, cmd, "$CONTAINS")) return try validateItems(allocator, inj, "$CONTAINS", store);
        if (std.mem.eql(u8, cmd, "$UNIQUE")) return try validateItems(allocator, inj, "$UNIQUE", store);
        if (std.mem.eql(u8, cmd, "$IF")) return try cmdValidateIf(allocator, inj, store);
        if (std.mem.eql(u8, cmd, "$DEFS")) return try cmdValidateDefs(allocator, inj);
        if (std.mem.eql(u8, cmd, "$CHILD")) return try cmdValidateChildCmd(allocator, inj, store);
    }

    // Unknown $ key — check if the store has it as a function value.
    if (store == .object) {
        if (store.object.get(cmd)) |val| {
            if (val == .function) {
                return try val.function(allocator);
            }
            return val;
        }
    }

    // Otherwise a data path, as canonical getpath reads a $id reference.
    return try getpathInj(allocator, JsonValue{ .string = cmd }, store, inj);
}

fn cmdCopy(allocator: Allocator, inj: *Injection) !JsonValue {
    if (!try checkPlacement(allocator, M_VAL, "COPY", T_any, inj)) return .null;
    const out = getprop(allocator, inj.dparent, JsonValue{ .string = inj.key }, .null) catch .null;
    _ = inj.setval(out, 0) catch {};
    return out;
}

fn cmdDelete(inj: *Injection) JsonValue {
    _ = inj.setval(.null, 0) catch {};
    return .null;
}

fn cmdKey(inj: *Injection) JsonValue {
    if (inj.mode != M_VAL) return .null;
    if (inj.parent == .object) {
        if (inj.parent.object.get(S_BKEY)) |keyspec| {
            _ = inj.parent.object.fetchOrderedRemove(S_BKEY);
            return getprop(inj.allocator, inj.dparent, keyspec, .null) catch .null;
        }
        if (inj.parent.object.get(S_BANNO)) |anno| {
            if (anno == .object) {
                if (anno.object.get(S_KEY)) |pkey| return pkey;
            }
        }
    }
    if (inj.path.len >= 2) return JsonValue{ .string = inj.path[inj.path.len - 2] };
    return .null;
}

fn cmdMerge(allocator: Allocator, inj: *Injection, store: JsonValue) !JsonValue {
    if (inj.mode == M_KEYPRE) return JsonValue{ .string = inj.key };

    if (inj.mode == M_KEYPOST) {
        const args = try getprop(allocator, inj.parent, JsonValue{ .string = inj.key }, .null);

        // Remove $MERGE key from parent first.
        if (inj.parent == .object) _ = inj.parent.object.fetchOrderedRemove(inj.key);

        // Clone parent AFTER removing (Go does Clone(inj.Parent) post-remove).
        // With *MapRef, the clone reads from the same pointer data.
        const parent_clone = try clone(allocator, inj.parent);

        const merge_list_lr = try allocator.create(ListRef);
        merge_list_lr.* = .{ .data = ListData.init(allocator) };
        const merge_list = merge_list_lr;
        try merge_list.append(inj.parent);

        if (args == .string and args.string.len == 0) {
            const top = getpropFromStore(store);
            if (top != .null) try merge_list.append(try clone(allocator, top));
        } else if (args == .array) {
            for (args.array.data.items) |item| {
                if (item != .null) try merge_list.append(item);
            }
        } else if (args != .null) {
            try merge_list.append(args);
        }

        // Literals in parent have precedence.
        try merge_list.append(parent_clone);
        const merged = try merge(allocator, JsonValue{ .array = merge_list }, MAXDEPTH);

        // Copy merge result INTO the existing *MapRef to preserve pointer identity.
        // Go's Merge modifies the first element in place; outer references see changes.
        if (merged == .object and inj.parent == .object) {
            // Clear existing entries and copy from merged result.
            const parent_map = inj.parent.object;
            // Remove all existing keys.
            const existing_keys = try keysof(allocator, inj.parent);
            if (existing_keys == .array) {
                for (existing_keys.array.data.items) |k| {
                    if (k == .string) _ = parent_map.fetchOrderedRemove(k.string);
                }
            }
            // Copy in merged entries.
            var it = merged.object.iterator();
            while (it.next()) |kv| {
                try parent_map.put(kv.key_ptr.*, kv.value_ptr.*);
            }
        } else {
            inj.parent = merged;
        }
        return JsonValue{ .string = inj.key };
    }

    return .null;
}

fn cmdAnno(inj: *Injection) JsonValue {
    if (inj.parent == .object) _ = inj.parent.object.fetchOrderedRemove(S_BANNO);
    return .null;
}

// ============================================================================
// Validation commands — fire inside the injection pipeline when validate_mode.
// ============================================================================

fn cmdValidateType(allocator: Allocator, inj: *Injection, tname: []const u8, tbit: i32) anyerror!JsonValue {
    if (inj.mode != M_VAL) return .null;
    const out = getprop(allocator, inj.dparent, JsonValue{ .string = inj.key }, .null) catch .null;
    const t = typify(out);

    // A missing slot is no value, where getprop reads .null. A $NOF or $ALL
    // trial of a missing value leaves $TOP out of its store.
    if (tbit == T_null and null == lookupLiteral(inj.dparent, inj.key)) {
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, tname, .null));
        return .null;
    }

    // $STRING: also reject empty strings.
    if (tbit == T_string) {
        if (0 == (@as(i64, T_string) & t)) {
            try inj.errs.append(try invalidTypeMsg(allocator, inj.path, tname, out));
            return try setchecked(allocator, inj, out);
        }
        if (out == .string and out.string.len == 0) {
            try inj.errs.append(try std.fmt.allocPrint(allocator, "Empty string at {s}", .{try pathifySlice(allocator, inj.path[1..])}));
        }
        _ = try inj.setval(out, 0);
        return out;
    }

    if (0 == (@as(i64, tbit) & t)) {
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, tname, out));
    }
    return try setchecked(allocator, inj, out);
}

fn cmdValidateAny(allocator: Allocator, inj: *Injection) anyerror!JsonValue {
    if (inj.mode != M_VAL) return .null;
    const out = getprop(allocator, inj.dparent, JsonValue{ .string = inj.key }, .null) catch .null;
    return try setchecked(allocator, inj, out);
}

fn cmdValidateNil(allocator: Allocator, inj: *Injection) anyerror!JsonValue {
    if (inj.mode != M_VAL) return .null;
    const out = getprop(allocator, inj.dparent, JsonValue{ .string = inj.key }, .null) catch .null;
    if (out != .null) {
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, S_nil, out));
    }
    return try setchecked(allocator, inj, out);
}

// Write a checker's result to its slot. setval deletes on .null, so a JSON
// null the data holds is set directly, and skip keeps inject from deleting it.
fn setchecked(allocator: Allocator, inj: *Injection, out: JsonValue) anyerror!JsonValue {
    if (out == .null) {
        if (lookupLiteral(inj.dparent, inj.key)) |lit| {
            if (lit == .null) {
                _ = try setprop(allocator, inj.parent, JsonValue{ .string = inj.key }, .null);
                inj.skip = true;
                return .null;
            }
        }
    }
    _ = try inj.setval(out, 0);
    return out;
}

/// Canonical renders a validator description through R_TRANSFORM_NAME
/// (/`\$([A-Z]+)`/g), lowercasing the captured name: the specs of
/// `["`$NOF`",1,"`$STRING`","`$NUMBER`"]` read back as "string, number", not
/// as the spec literals. Applied to the joined description, so every
/// command name inside it is rewritten.
fn transformNames(allocator: Allocator, src: []const u8) ![]const u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    var i: usize = 0;
    while (i < src.len) {
        // `$NAME` - backtick, dollar, one or more A-Z, backtick.
        if (src[i] == '`' and i + 2 < src.len and src[i + 1] == '$') {
            var j = i + 2;
            while (j < src.len and src[j] >= 'A' and src[j] <= 'Z') : (j += 1) {}
            if (j > i + 2 and j < src.len and src[j] == '`') {
                for (src[i + 2 .. j]) |c| try out.append(c - 'A' + 'a');
                i = j + 1;
                continue;
            }
        }
        try out.append(src[i]);
        i += 1;
    }
    return out.items;
}

fn cmdValidateExactCmd(allocator: Allocator, inj: *Injection) anyerror!JsonValue {
    if (inj.mode != M_VAL) {
        _ = try delprop(allocator, inj.parent, JsonValue{ .string = inj.key });
        return .null;
    }

    if (inj.parent != .array or inj.key_i != 0) {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "The $EXACT validator at field {s} must be the first element of an array.",
            .{try pathifySlice(allocator, pathrange(inj.path, 1, 1))},
        ));
        return .null;
    }

    const cval = slotval(inj);

    inj.key_i = inj.keys.len;

    // Replace [$EXACT, ...] with the data value; skip keeps inject off the detached list.
    try setslot(allocator, inj, cval);
    inj.skip = true;

    inj.path = inj.path[0 .. inj.path.len - 1];

    const tvals = inj.parent.array.data.items[1..];
    if (0 == tvals.len) {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "The $EXACT validator at field {s} must have at least one argument.",
            .{try pathifySlice(allocator, pathrange(inj.path, 1, 1))},
        ));
        return .null;
    }

    if (cval) |v| {
        for (tvals) |tval| {
            if (deepequal(tval, v)) return .null;
        }
    }

    const root_prefix: []const u8 = if (1 < inj.path.len) "" else "value ";
    const prefix: []const u8 = if (1 == tvals.len) "" else "one of ";
    const need = try std.fmt.allocPrint(allocator, "{s}exactly equal to {s}{s}", .{ root_prefix, prefix, try valdesc(allocator, tvals) });
    try inj.errs.append(try invalidTypeMsg(allocator, inj.path, need, cval orelse .null));
    return .null;
}

// The counting list directives, $NOF and $ALL. Without a count, every spec
// has to admit.
fn validateCount(allocator: Allocator, inj: *Injection, name: []const u8, counted: bool, store: JsonValue) anyerror!JsonValue {
    if (inj.mode != M_VAL) return .null;

    if (inj.parent != .array or inj.key_i != 0) {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "The {s} validator at field {s} must be the first element of an array.",
            .{ name, try pathifySlice(allocator, pathrange(inj.path, 1, 1)) },
        ));
        return .null;
    }

    const cval = slotval(inj);

    inj.key_i = inj.keys.len;

    // Replace the directive's list with the data value. Every later return
    // skips, so that inject leaves the detached list alone.
    try setslot(allocator, inj, cval);
    inj.skip = true;

    inj.path = inj.path[0 .. inj.path.len - 1];

    const elems = inj.parent.array.data.items;
    const count: ?JsonValue = if (counted and 1 < elems.len) elems[1] else null;
    const argsfrom: usize = if (counted) 2 else 1;
    const tvals = elems[@min(argsfrom, elems.len)..];
    const numtvals: i64 = @intCast(tvals.len);
    const field = try std.fmt.allocPrint(
        allocator,
        "The {s} validator at field {s}",
        .{ name, try pathifySlice(allocator, pathrange(inj.path, 1, 0)) },
    );

    if (0 == numtvals) {
        const need: []const u8 = if (counted) " must have a count and" else " must have";
        try inj.errs.append(try std.fmt.allocPrint(allocator, "{s}{s} at least one argument.", .{ field, need }));
        return .null;
    }

    const bounds: NofCount = if (counted) try nofcount(allocator, count, numtvals) else .{ .lo = numtvals, .hi = numtvals, .desc = "all" };

    const countdesc = bounds.desc orelse {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "{s} has an invalid count: {s}.",
            .{ field, try stringify(allocator, count orelse .null, null) },
        ));
        return .null;
    };

    var admitted: i64 = 0;
    for (tvals, 0..) |tval, tI| {
        const left = numtvals - @as(i64, @intCast(tI));

        if (decided(bounds, admitted, left)) break;

        if (try admits(allocator, cval, tval, inj, store, null)) admitted += 1;
    }

    if (admitted < bounds.lo or bounds.hi < admitted) {
        const need = try std.fmt.allocPrint(allocator, "{s} of {s}", .{ countdesc, try valdesc(allocator, tvals) });
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, need, cval orelse .null));
    }

    return .null;
}

// The bounding list directives, $LEN, $RANGE and $LIKE: a bound or pattern,
// then at most one spec that also admits.
fn validateBound(allocator: Allocator, inj: *Injection, name: []const u8, store: JsonValue) anyerror!JsonValue {
    if (inj.mode != M_VAL) return .null;

    if (inj.parent != .array or inj.key_i != 0) {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "The {s} validator at field {s} must be the first element of an array.",
            .{ name, try pathifySlice(allocator, pathrange(inj.path, 1, 1)) },
        ));
        return .null;
    }

    const cval = slotval(inj);

    inj.key_i = inj.keys.len;

    // As for the counting directives: skip keeps inject off the detached list.
    try setslot(allocator, inj, cval);
    inj.skip = true;

    inj.path = inj.path[0 .. inj.path.len - 1];

    const elems = inj.parent.array.data.items;
    const field = try std.fmt.allocPrint(
        allocator,
        "The {s} validator at field {s}",
        .{ name, try pathifySlice(allocator, pathrange(inj.path, 1, 0)) },
    );

    const islen = std.mem.eql(u8, name, "$LEN");
    const islike = std.mem.eql(u8, name, "$LIKE");
    const argname: []const u8 = if (islike) "pattern" else "bound";

    if (elems.len < 2 or 3 < elems.len) {
        try inj.errs.append(try std.fmt.allocPrint(allocator, "{s} must have a {s} and at most one spec.", .{ field, argname }));
        return .null;
    }

    const bound = elems[1];
    const like: ?[]const u8 = if (islike) likere(bound) else null;
    const likedesc: ?[]const u8 = if (like) |p| try std.fmt.allocPrint(allocator, "like /{s}/", .{p}) else null;
    const bounds: NofCount = if (islen) try lenbound(allocator, bound) else .{ .lo = 0, .hi = 0, .desc = if (islike) likedesc else try rangedesc(allocator, bound) };

    const desc = bounds.desc orelse {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "{s} has an invalid {s}: {s}.",
            .{ field, argname, try stringify(allocator, bound, null) },
        ));
        return .null;
    };

    const val: JsonValue = cval orelse .null;

    if (3 == elems.len and !(try admits(allocator, cval, elems[2], inj, store, null))) {
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, try valdesc(allocator, elems[2..]), val));
        return .null;
    }

    const tbits: i64 = if (islen) T_string | T_list | T_map else if (islike) T_string else T_number;
    if (0 == (tbits & typify(val))) {
        const tname: []const u8 = if (islen) "string, list or map" else if (islike) S_string else S_number;
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, tname, val));
        return .null;
    }

    const len = lenof(val, tagged(inj.meta, val));
    const inbound = if (islen) bounds.lo <= len and (-1 == bounds.hi or len <= bounds.hi) else if (islike) re_test(like.?, val.string) else inrange(bound, val);

    if (!inbound) {
        const root_prefix: []const u8 = if (1 < inj.path.len) "" else "value ";
        const need = try std.fmt.allocPrint(allocator, "{s}{s}", .{ root_prefix, desc });
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, need, val));
    }

    return .null;
}

// The length $LEN bounds: a list's elements, a map's own keys, and a string's
// code points, one for each byte that is not a UTF-8 continuation byte.
fn lenof(val: JsonValue, istagged: bool) i64 {
    return switch (val) {
        .string => |s| blk: {
            var n: i64 = 0;
            for (s) |b| {
                if ((b & 0xC0) != 0x80) n += 1;
            }
            break :blk n;
        },
        .array => |a| @intCast(a.data.items.len),
        .object => |o| @as(i64, @intCast(o.count())) - @intFromBool(istagged),
        else => 0,
    };
}

// The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
// which are null when the bound is invalid.
fn lenbound(allocator: Allocator, bound: JsonValue) anyerror!NofCount {
    const b = try nofcount(allocator, bound, -1);
    if (null == b.desc) return b;

    var desc: []const u8 = undefined;
    if (b.lo == b.hi) {
        desc = try std.fmt.allocPrint(allocator, "of length {d}", .{b.lo});
    } else if (-1 == b.hi) {
        desc = try std.fmt.allocPrint(allocator, "of length at least {d}", .{b.lo});
    } else if (0 == b.lo) {
        desc = try std.fmt.allocPrint(allocator, "of length at most {d}", .{b.hi});
    } else {
        desc = try std.fmt.allocPrint(allocator, "of length {d} to {d}", .{ b.lo, b.hi });
    }

    return .{ .lo = b.lo, .hi = b.hi, .desc = desc };
}

// A $LIKE pattern, null unless the port's own regex engine compiles it.
fn likere(pattern: JsonValue) ?[]const u8 {
    if (pattern != .string) return null;
    var re = re_compile(pattern.string) orelse return null;
    re.deinit();
    return pattern.string;
}

// A $RANGE bound's number, or null when it is absent or not a number.
fn rangenum(n: ?JsonValue) ?f64 {
    const v = n orelse return null;
    if (0 == (@as(i64, T_number) & typify(v))) return null;
    return numval(v);
}

// The words for a $RANGE bound, which are null when the bound is invalid.
fn rangedesc(allocator: Allocator, bound: JsonValue) anyerror!?[]const u8 {
    if (bound != .object) return null;

    const min = bound.object.get("min");
    const max = bound.object.get("max");
    const gt = bound.object.get("gt");
    const lt = bound.object.get("lt");

    var numkeys: usize = 0;
    for ([_]?JsonValue{ min, max, gt, lt }) |n| {
        if (n == null) continue;
        if (null == rangenum(n)) return null;
        numkeys += 1;
    }

    if (0 == numkeys or bound.object.count() != numkeys) return null;
    if ((min != null and gt != null) or (max != null and lt != null)) return null;

    const lower = rangenum(min) orelse rangenum(gt);
    const upper = rangenum(max) orelse rangenum(lt);
    if (lower != null and upper != null and upper.? < lower.?) return null;

    var desc = std.array_list.Managed(u8).init(allocator);
    if (min orelse gt) |n| {
        const words: []const u8 = if (min != null) "at least " else "greater than ";
        try desc.appendSlice(words);
        try desc.appendSlice(try stringify(allocator, n, null));
    }
    if (max orelse lt) |n| {
        const words: []const u8 = if (max != null) "at most " else "less than ";
        if (0 < desc.items.len) try desc.appendSlice(" and ");
        try desc.appendSlice(words);
        try desc.appendSlice(try stringify(allocator, n, null));
    }
    return desc.items;
}

// A number within a valid $RANGE bound.
fn inrange(bound: JsonValue, val: JsonValue) bool {
    if (0 == (@as(i64, T_number) & typify(val))) return false;
    return limitorder(bound, "min", val, .eq) != .lt and
        limitorder(bound, "max", val, .eq) != .gt and
        limitorder(bound, "gt", val, .gt) == .gt and
        limitorder(bound, "lt", val, .lt) == .lt;
}

fn limitorder(bound: JsonValue, name: []const u8, val: JsonValue, absent: std.math.Order) std.math.Order {
    const limit = bound.object.get(name) orelse return absent;
    return numorder(val, limit) orelse absent;
}

// The data value at a list directive's slot: .null for a JSON null, and null
// when absent. The directive's own dparent was read with getprop.
fn slotval(inj: *Injection) ?JsonValue {
    if (inj.prior) |prior| return lookupLiteral(prior.dparent, prior.key);
    return inj.dparent;
}

// Replace a list directive's list with its slot value. setval deletes on
// .null, so a JSON null is set directly, and an absent value deletes.
fn setslot(allocator: Allocator, inj: *Injection, cval: ?JsonValue) anyerror!void {
    const v = cval orelse {
        _ = try inj.setval(.null, 2);
        return;
    };
    if (v == .null and 2 <= inj.nodes.len and 2 <= inj.path.len) {
        const akey = JsonValue{ .string = inj.path[inj.path.len - 2] };
        _ = try setprop(allocator, inj.nodes[inj.nodes.len - 2], akey, .null);
        return;
    }
    _ = try inj.setval(v, 2);
}

// The value stored at key, a JSON null included, or null when val holds no
// such key. getprop reads both as .null.
fn lookupLiteral(val: JsonValue, key: []const u8) ?JsonValue {
    return switch (val) {
        .object => |obj| obj.get(key),
        .array => |arr| blk: {
            const idx = listIndex(JsonValue{ .string = key }) orelse break :blk null;
            break :blk if (idx < arr.data.items.len) arr.data.items[idx] else null;
        },
        else => null,
    };
}

// The part of a path that canonical pathify(path, from, end) renders.
fn pathrange(path: []const []const u8, from: usize, end: usize) []const []const u8 {
    const start = @min(from, path.len);
    const stop = if (path.len < start + end) start else path.len - end;
    return path[start..stop];
}

// Directive arguments for a message: stringified, with checker names
// lower-cased.
fn valdesc(allocator: Allocator, tvals: []const JsonValue) anyerror![]const u8 {
    var desc = std.array_list.Managed(u8).init(allocator);
    for (tvals, 0..) |tval, i| {
        if (i > 0) try desc.appendSlice(", ");
        try desc.appendSlice(try stringify(allocator, tval, null));
    }
    return try transformNames(allocator, desc.items);
}

// JSON equality: numbers by value, lists in order, maps by key in any order.
fn deepequal(a: JsonValue, b: JsonValue) bool {
    if (numval(a) != null or numval(b) != null) {
        const order = numorder(a, b) orelse return false;
        return order == .eq;
    }

    return switch (a) {
        .null => b == .null,
        .bool => |ab| b == .bool and ab == b.bool,
        .string => |astr| b == .string and std.mem.eql(u8, astr, b.string),
        .function => |af| b == .function and af == b.function,
        .array => |aa| blk: {
            if (b != .array or aa.data.items.len != b.array.data.items.len) break :blk false;
            for (aa.data.items, b.array.data.items) |x, y| {
                if (!deepequal(x, y)) break :blk false;
            }
            break :blk true;
        },
        .object => |ao| blk: {
            if (b != .object or ao.count() != b.object.count()) break :blk false;
            var it = ao.iterator();
            while (it.next()) |kv| {
                const bv = b.object.get(kv.key_ptr.*) orelse break :blk false;
                if (!deepequal(kv.value_ptr.*, bv)) break :blk false;
            }
            break :blk true;
        },
        .integer, .float, .number_string => false,
    };
}

// The order of two numbers, null where one is none. An f64 may hold two whole
// numbers as one, so they compare as whole numbers.
fn numorder(a: JsonValue, b: JsonValue) ?std.math.Order {
    const x = numof(a);
    const y = numof(b);
    if (x == .integer and y == .integer) return std.math.order(x.integer, y.integer);
    // Digits lie past every i64.
    if (x == .number_string and y == .integer) return std.math.order(pasti64(x.number_string), 0);
    if (x == .integer and y == .number_string) return std.math.order(0, pasti64(y.number_string));
    if (x == .number_string and y == .number_string) return digitsorder(x.number_string, y.number_string);

    const fx = numval(x) orelse return null;
    const fy = numval(y) orelse return null;
    if (std.math.isNan(fx) or std.math.isNan(fy)) return null;
    return std.math.order(fx, fy);
}

fn digitsorder(a: []const u8, b: []const u8) std.math.Order {
    const below = '-' == a[0];
    if (below != ('-' == b[0])) return if (below) .lt else .gt;
    const order = if (a.len == b.len) std.mem.order(u8, a, b) else std.math.order(a.len, b.len);
    return if (below) order.invert() else order;
}

fn numval(v: JsonValue) ?f64 {
    return switch (v) {
        .integer => |i| @as(f64, @floatFromInt(i)),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

// Every member val has is in out, unchanged. A member only out has is a
// default the spec supplied, and is ignored. So is the tag of a tagged
// record, which a closed spec passes over and does not give back.
fn keeps(val: ?JsonValue, out: ?JsonValue, istagged: bool) bool {
    const v = val orelse return true;
    const o = out orelse return false;
    if (!isnode(v) or islist(v) != islist(o) or !isnode(o)) return deepequal(v, o);

    switch (v) {
        .object => |vo| {
            var it = vo.iterator();
            while (it.next()) |kv| {
                if (istagged and std.mem.eql(u8, kv.key_ptr.*, S_DKEY)) continue;
                if (!keeps(kv.value_ptr.*, o.object.get(kv.key_ptr.*), false)) return false;
            }
        },
        .array => |va| {
            const oitems = o.array.data.items;
            for (va.data.items, 0..) |item, i| {
                const oitem: ?JsonValue = if (i < oitems.len) oitems[i] else null;
                if (!keeps(item, oitem, false)) return false;
            }
        },
        else => {},
    }
    return true;
}

// The types each name takes that a trial can check by itself.
const NAMEDTYPES = [_]struct { name: []const u8, types: i64 }{
    .{ .name = "`$STRING`", .types = T_string },
    .{ .name = "`$NUMBER`", .types = T_number },
    .{ .name = "`$INTEGER`", .types = T_integer },
    .{ .name = "`$DECIMAL`", .types = T_decimal },
    .{ .name = "`$BOOLEAN`", .types = T_boolean },
    .{ .name = "`$NIL`", .types = T_noval | T_null },
    .{ .name = "`$MAP`", .types = T_map },
    .{ .name = "`$LIST`", .types = T_list },
    .{ .name = "`$FUNCTION`", .types = T_function },
    .{ .name = "`$INSTANCE`", .types = T_instance },
};

// The types a spec takes when it is one type name, else 0.
fn nametype(spec: JsonValue) i64 {
    if (spec != .string) return 0;
    for (NAMEDTYPES) |named| {
        if (std.mem.eql(u8, named.name, spec.string)) return named.types;
    }
    return 0;
}

// A spec admits a value when validating the value against it finds no error
// and gives back the value as it is.
fn admits(allocator: Allocator, val: ?JsonValue, spec: JsonValue, inj: *Injection, store: JsonValue, meta: ?JsonValue) anyerror!bool {
    // A type name needs no validation, but for a node, a function and NaN.
    const namet = nametype(spec);
    if (0 < namet) {
        const held = val orelse return 0 < (@as(i64, T_noval) & namet);
        if (0 == (namet & typify(held))) return false;
        switch (held) {
            .string => |s| return 0 < s.len,
            .integer, .bool, .null => return true,
            .float => |f| if (!std.math.isNan(f)) return true,
            else => {},
        }
    }

    var terrs = std.array_list.Managed([]const u8).init(allocator);
    const vmeta = meta orelse inj.meta;
    const out = try validateInto(allocator, val, spec, vmeta, &terrs, store);
    return 0 == terrs.items.len and keeps(val, out, if (val) |v| tagged(vmeta, v) else false);
}

// A condition admits a value as a select query would: its maps are open and
// its literals are what the value has to equal.
fn admitsquery(allocator: Allocator, val: ?JsonValue, cond: JsonValue, inj: *Injection, store: JsonValue) anyerror!bool {
    const query = try clone(allocator, cond);
    try openquery(query);

    const meta = try JsonValue.makeMap(allocator);
    try mergeIntoMap(meta, inj.meta);
    try meta.object.put(S_BEXACT, JsonValue{ .bool = true });

    return try admits(allocator, val, query, inj, store, meta);
}

// The specs or items left cannot change a count's verdict.
fn decided(bounds: NofCount, admitted: i64, left: i64) bool {
    return bounds.hi < admitted or admitted + left < bounds.lo or (bounds.lo <= admitted and admitted + left <= bounds.hi);
}

// A $NOF count's bounds, and the words for it, which are null when the count
// is invalid.
const NofCount = struct { lo: i64, hi: i64, desc: ?[]const u8 };

fn natval(v: ?JsonValue) ?i64 {
    const n = v orelse return null;
    if (0 == (@as(i64, T_integer) & typify(n))) return null;
    return switch (numof(n)) {
        .integer => |i| if (0 <= i) i else null,
        .float => |f| if (0 <= f and f < 9.0e15) @as(i64, @intFromFloat(f)) else null,
        else => null,
    };
}

// The count is a non-negative integer, or a map holding min, max or both.
// Without a max, the bound is the number of specs.
fn nofcount(allocator: Allocator, count: ?JsonValue, numtvals: i64) anyerror!NofCount {
    const invalid = NofCount{ .lo = 0, .hi = 0, .desc = null };

    if (natval(count)) |n| {
        const words: []const u8 = if (0 == n) "none" else try std.fmt.allocPrint(allocator, "exactly {d}", .{n});
        return .{ .lo = n, .hi = n, .desc = words };
    }

    const c = count orelse return invalid;
    if (c != .object) return invalid;

    const cmin = c.object.get("min");
    const cmax = c.object.get("max");
    const nmin = natval(cmin);
    const nmax = natval(cmax);

    var numkeys: usize = 0;
    if (cmin != null) numkeys += 1;
    if (cmax != null) numkeys += 1;

    if (0 == numkeys or c.object.count() != numkeys) return invalid;
    if (cmin != null and nmin == null) return invalid;
    if (cmax != null and nmax == null) return invalid;
    if (nmin != null and nmax != null and nmax.? < nmin.?) return invalid;

    const lo: i64 = nmin orelse 0;
    const hi: i64 = nmax orelse numtvals;

    var desc: []const u8 = "none";
    if (cmax == null) {
        desc = try std.fmt.allocPrint(allocator, "at least {d}", .{lo});
    } else if (0 == hi) {
        desc = "none";
    } else if (cmin == null) {
        desc = try std.fmt.allocPrint(allocator, "at most {d}", .{hi});
    } else if (lo == hi) {
        desc = try std.fmt.allocPrint(allocator, "exactly {d}", .{lo});
    } else {
        desc = try std.fmt.allocPrint(allocator, "{d} to {d}", .{ lo, hi });
    }

    return .{ .lo = lo, .hi = hi, .desc = desc };
}

// Names a validate spec may use besides its checkers: transform's that it
// keeps, and $OPEN.
const VALIDATE_NAMES = [_][]const u8{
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
};

// The checkers dispatchCmd runs in validate mode, and the error list.
const VALIDATE_CHECKERS = [_][]const u8{
    "$STRING",
    "$NUMBER",
    "$INTEGER",
    "$DECIMAL",
    "$BOOLEAN",
    "$NULL",
    "$NIL",
    "$MAP",
    "$LIST",
    "$FUNCTION",
    "$INSTANCE",
    "$ANY",
    "$CHILD",
    "$EXACT",
    "$NOF",
    "$ALL",
    "$LEN",
    "$RANGE",
    "$LIKE",
    "$REST",
    "$KEYS",
    "$MATCH",
    "$CONTAINS",
    "$UNIQUE",
    "$IF",
    "$DEFS",
    S_DERRS,
};

// The query operators select adds to the checkers.
const SELECT_NAMES = [_][]const u8{
    "$AND",
    "$OR",
    "$NOT",
    "$GT",
    "$LT",
    "$GTE",
    "$LTE",
    "$LIKE",
};

// Report each checker the spec names that validate lacks, and each misplaced
// $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
fn checknames(
    allocator: Allocator,
    spec: JsonValue,
    path: []const []const u8,
    errs: *std.array_list.Managed([]const u8),
    extra: []const []const u8,
    last: bool,
) anyerror!void {
    if (refname(spec)) |name| {
        if (try unknownname(allocator, name, extra)) {
            try errs.append(try std.fmt.allocPrint(
                allocator,
                "Unknown validator {s} at field {s}.",
                .{ name, try pathifySlice(allocator, path) },
            ));
        } else if (std.mem.eql(u8, name, "$REST")) {
            try errs.append(try restmsg(allocator, path, " must be the last element of an array."));
        }
        return;
    }

    const restkey = "`$REST`";
    switch (spec) {
        .array => |arr| {
            const elems = arr.data.items;
            if (0 < elems.len) {
                if (refname(elems[0])) |first| {
                    if (std.mem.eql(u8, first, "$EXACT")) return;
                    if (std.mem.eql(u8, first, "$REST")) {
                        if (!last) {
                            try errs.append(try restmsg(allocator, path, " must be the last element of an array."));
                        } else if (2 != elems.len) {
                            try errs.append(try restmsg(allocator, path, " must have exactly one spec."));
                        }
                        const rest: JsonValue = if (1 < elems.len) elems[1] else .null;
                        try checknames(allocator, rest, try appendSlice(allocator, []const u8, path, "1"), errs, extra, false);
                        return;
                    }
                }
            }
            for (elems, 0..) |elem, i| {
                const key = try std.fmt.allocPrint(allocator, "{d}", .{i});
                try checknames(allocator, elem, try appendSlice(allocator, []const u8, path, key), errs, extra, i + 1 == elems.len);
            }
        },
        .object => |obj| {
            if (obj.get("`$CHILD`") != null) {
                if (obj.get(restkey) != null) {
                    try errs.append(try restmsg(allocator, path, " cannot be used with $CHILD."));
                }
                if (obj.get("`$MATCH`") != null) {
                    try errs.append(try std.fmt.allocPrint(allocator, "The $MATCH validator at field {s} cannot be used with $CHILD.", .{try pathifySlice(allocator, path)}));
                }
            }
            const keys = try keysof(allocator, spec);
            for (keys.array.data.items) |k| {
                if (!std.mem.eql(u8, k.string, restkey)) try checknames(allocator, k, path, errs, extra, false);
                const child = obj.get(k.string) orelse .null;
                try checknames(allocator, child, try appendSlice(allocator, []const u8, path, k.string), errs, extra, false);
            }
        },
        else => {},
    }
}

fn restmsg(allocator: Allocator, path: []const []const u8, problem: []const u8) anyerror![]const u8 {
    return try std.fmt.allocPrint(allocator, "The $REST validator at field {s}{s}", .{ try pathifySlice(allocator, path), problem });
}

// The name a whole-string reference gives, when it is a checker name in any case.
fn refname(val: JsonValue) ?[]const u8 {
    if (val != .string) return null;
    const s = val.string;
    if (s.len < 2 or s[0] != '`' or s[s.len - 1] != '`') return null;
    const inner = s[1 .. s.len - 1];
    if (std.mem.indexOfScalar(u8, inner, '`') != null) return null;

    // As R_INJECTION_FULL captures it: a $ and capitals before any digits,
    // else the whole reference.
    var name = inner;
    if (1 < inner.len and inner[0] == '$') {
        var j: usize = 1;
        while (j < inner.len and 'A' <= inner[j] and inner[j] <= 'Z') : (j += 1) {}
        var k = j;
        while (k < inner.len and '0' <= inner[k] and inner[k] <= '9') : (k += 1) {}
        if (1 < j and k == inner.len) name = inner[0..j];
    }

    // R_CHECKER_NAME, upper-cased.
    if (name.len < 2 or name[0] != '$') return null;
    for (name[1..]) |c| {
        const up = std.ascii.toUpper(c);
        if (up < 'A' or 'Z' < up) return null;
    }
    return name;
}

// One whole command, such as `$STRING` or `$MERGE1`.
fn iscommand(s: []const u8) bool {
    if (!std.mem.startsWith(u8, s, "`$")) return false;
    var i: usize = 2;
    while (i < s.len and 'A' <= s[i] and s[i] <= 'Z') : (i += 1) {}
    if (2 == i) return false;
    while (i < s.len and '0' <= s[i] and s[i] <= '9') : (i += 1) {}
    return i + 1 == s.len and '`' == s[i];
}

// Unknown: undefined and upper case, or a defined name in another case.
fn unknownname(allocator: Allocator, name: []const u8, extra: []const []const u8) anyerror!bool {
    const upper = try allocator.alloc(u8, name.len);
    for (name, 0..) |c, i| upper[i] = std.ascii.toUpper(c);
    return !isknown(name, extra) and (std.mem.eql(u8, upper, name) or isknown(upper, extra));
}

fn isknown(name: []const u8, extra: []const []const u8) bool {
    for (VALIDATE_NAMES) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    for (VALIDATE_CHECKERS) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    for (extra) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}

fn cmdValidateChildCmd(allocator: Allocator, inj: *Injection, store: JsonValue) anyerror!JsonValue {
    _ = store;
    if (inj.mode == M_KEYPRE and inj.parent == .object) {
        // Map mode: expand $CHILD for each key in the data.
        const child = getprop(allocator, inj.parent, JsonValue{ .string = inj.key }, .null) catch .null;
        const pkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
        const tval = getprop(allocator, inj.dparent, JsonValue{ .string = pkey }, .null) catch .null;

        // validationModify reports a mismatch, once.
        if (tval != .null and tval != .object) return .null;

        if (tval == .object) {
            // For each key in data, clone the child spec into the parent.
            for (try ownkeys(allocator, tagged(inj.meta, tval), tval)) |ck| {
                try inj.parent.object.put(ck, try clone(allocator, child));
                // Append to keys for further processing.
                inj.keys = appendSlice(allocator, []const u8, inj.keys, ck) catch inj.keys;
            }
        }

        // Remove the $CHILD key.
        _ = inj.parent.object.fetchOrderedRemove(inj.key);
        return .null;
    }

    if (inj.mode == M_VAL and inj.parent == .array) {
        // List mode: [$CHILD, template] — expand for each element.
        if (inj.parent.array.data.items.len < 2) return .null;
        const child = inj.parent.array.data.items[1];
        const dparent_val = inj.dparent;

        if (dparent_val == .null) {
            inj.parent.array.data.items.len = 0;
            return .null;
        }

        // validationModify reports the mismatch; the loop stops past the list.
        if (dparent_val != .array) {
            inj.key_i = inj.parent.array.data.items.len;
            return dparent_val;
        }

        const dlen = dparent_val.array.data.items.len;
        inj.parent.array.data.items.len = 0;
        var li: usize = 0;
        while (li < dlen) : (li += 1) {
            try inj.parent.array.append(try clone(allocator, child));
        }

        // NOTE: modifying inj! This extends the child value loop in inject
        // to cover every cloned child.
        var ckey_i: usize = inj.keys.len;
        while (ckey_i < inj.parent.array.data.items.len) : (ckey_i += 1) {
            const ckey = try strkey(allocator, JsonValue{ .integer = @intCast(ckey_i) });
            inj.keys = appendSlice(allocator, []const u8, inj.keys, ckey) catch inj.keys;
        }

        // Restart the child value loop at the first element (the loop
        // increments its signed nkI counter on resume) so that the first
        // element is also validated against the child template. key_i is
        // usize: max-usize bit-casts to -1 in inject's nkI — the same wrap
        // idiom cmdRef already relies on.
        inj.key_i = std.math.maxInt(usize);

        // Suppress setval (and modify) so the cloned child template stays
        // in place at the first element for the resumed loop to validate.
        // This is the zig spelling of the canonical `return SKIP`.
        inj.skip = true;
        return .null;
    }

    return .null;
}

// The members a spec does not name: the map form is a key, the list form a
// tuple's last item. Each places clones of its spec for the loop to check.
fn cmdValidateRest(allocator: Allocator, inj: *Injection) anyerror!JsonValue {
    if (inj.mode == M_KEYPRE) {
        const resttm = lookupLiteral(inj.parent, inj.key) orelse .null;
        const pkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
        const tval = getprop(allocator, inj.dparent, JsonValue{ .string = pkey }, .null) catch .null;

        if (tval == .object) {
            for (try ownkeys(allocator, tagged(inj.meta, tval), tval)) |ck| {
                if (!keyin(inj.keys, ck)) {
                    _ = try setprop(allocator, inj.parent, JsonValue{ .string = ck }, try clone(allocator, resttm));
                    inj.keys = try appendSlice(allocator, []const u8, inj.keys, ck);
                }
            }
        }

        _ = try inj.setval(.null, 0);
        return .null;
    }

    const prior = inj.prior;
    if (inj.mode != M_VAL or prior == null or prior.?.parent != .array or inj.key_i != 0) {
        try inj.errs.append(try restmsg(allocator, pathrange(inj.path, 1, 0), " must be the last element of an array."));
        return .null;
    }
    const p = prior.?;

    inj.key_i = inj.keys.len;
    p.modify = null;

    const tuple = p.parent;
    const slot = listIndex(JsonValue{ .string = p.key }) orelse 0;
    const numitems: usize = if (p.dparent == .array) p.dparent.array.data.items.len else 0;

    // The zig spelling of the canonical `return SKIP`, on both paths below.
    inj.skip = true;
    if (numitems <= slot) {
        _ = try inj.setval(.null, 2);
        return .null;
    }

    const restlist = inj.parent;
    const resttm: JsonValue = if (restlist == .array and 1 < restlist.array.data.items.len) restlist.array.data.items[1] else .null;
    var i = slot;
    while (i < numitems) : (i += 1) {
        _ = try setprop(allocator, tuple, JsonValue{ .integer = @intCast(i) }, try clone(allocator, resttm));
    }
    i = p.keys.len;
    while (i < numitems) : (i += 1) {
        p.keys = try appendSlice(allocator, []const u8, p.keys, try strkey(allocator, JsonValue{ .integer = @intCast(i) }));
    }

    p.key_i = p.key_i -% 1;
    return .null;
}

// Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
fn cmdValidateKeys(allocator: Allocator, inj: *Injection, store: JsonValue) anyerror!JsonValue {
    if (inj.mode != M_KEYPRE) {
        try inj.errs.append(try keyonlymsg(allocator, "$KEYS", inj.path));
        return .null;
    }

    const keyspec = lookupLiteral(inj.parent, inj.key) orelse .null;
    const pkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
    const tval = getprop(allocator, inj.dparent, JsonValue{ .string = pkey }, .null) catch .null;

    if (tval == .object) {
        for (try ownkeys(allocator, tagged(inj.meta, tval), tval)) |ckey| {
            if (!(try admits(allocator, JsonValue{ .string = ckey }, keyspec, inj, store, null))) {
                try inj.errs.append(try std.fmt.allocPrint(
                    allocator,
                    "Expected key {s} at field {s} to match {s}.",
                    .{ ckey, try pathifySlice(allocator, pathrange(inj.path, 1, 1)), try specdesc(allocator, keyspec) },
                ));
            }
        }
    }

    _ = try inj.setval(.null, 0);
    return .null;
}

// The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
// Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
fn cmdValidateMatch(allocator: Allocator, inj: *Injection) anyerror!JsonValue {
    if (inj.mode != M_KEYPRE) {
        try inj.errs.append(try keyonlymsg(allocator, "$MATCH", inj.path));
        return .null;
    }

    const matchtm = lookupLiteral(inj.parent, inj.key) orelse .null;
    const pkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
    const tval = getprop(allocator, inj.dparent, JsonValue{ .string = pkey }, .null) catch .null;
    const field = try std.fmt.allocPrint(
        allocator,
        "The $MATCH validator at field {s}",
        .{try pathifySlice(allocator, pathrange(inj.path, 1, 1))},
    );

    _ = try inj.setval(.null, 0);

    // Patterns name keys, so the map is closed even when they find none.
    if (inj.prior) |prior| prior.named = true;

    if (matchtm != .object) {
        try inj.errs.append(try std.fmt.allocPrint(allocator, "{s} must be a map of patterns.", .{field}));
        return .null;
    }

    const pats = (try keysof(allocator, matchtm)).array.data.items;
    for (pats) |pat| {
        if (null == likere(pat)) {
            try inj.errs.append(try std.fmt.allocPrint(allocator, "{s} has an invalid pattern: {s}.", .{ field, pat.string }));
            return .null;
        }
    }

    if (tval == .object) {
        for (try ownkeys(allocator, tagged(inj.meta, tval), tval)) |ckey| {
            if (keyin(inj.keys, ckey)) continue;
            if (try matchspec(allocator, matchtm, pats, ckey)) |found| {
                _ = try setprop(allocator, inj.parent, JsonValue{ .string = ckey }, found);
                inj.keys = try appendSlice(allocator, []const u8, inj.keys, ckey);
            }
        }
    }

    return .null;
}

// The spec a key gets from the patterns that find it: a clone of the one
// spec, or of each under $ALL. Null when no pattern finds the key.
fn matchspec(allocator: Allocator, matchtm: JsonValue, pats: []const JsonValue, ckey: []const u8) anyerror!?JsonValue {
    const found = try JsonValue.makeList(allocator);
    for (pats) |pat| {
        if (re_test(pat.string, ckey)) {
            try found.array.append(try clone(allocator, matchtm.object.get(pat.string) orelse .null));
        }
    }

    const items_ = found.array.data.items;
    if (0 == items_.len) return null;
    if (1 == items_.len) return items_[0];
    try found.array.data.insert(0, JsonValue{ .string = "`$ALL`" });
    return found;
}

// Definitions a $REF can name, which the data is never matched against:
// { '`$DEFS`': { name: spec, ... } }.
fn cmdValidateDefs(allocator: Allocator, inj: *Injection) anyerror!JsonValue {
    if (inj.mode != M_KEYPRE) {
        try inj.errs.append(try keyonlymsg(allocator, "$DEFS", inj.path));
        return .null;
    }

    _ = try inj.setval(.null, 0);
    return .null;
}

fn keyonlymsg(allocator: Allocator, name: []const u8, path: []const []const u8) anyerror![]const u8 {
    return try std.fmt.allocPrint(
        allocator,
        "The {s} validator at field {s} must be a key of a map.",
        .{ name, try pathifySlice(allocator, pathrange(path, 1, 0)) },
    );
}

// A spec as an error message shows it.
fn specdesc(allocator: Allocator, spec: JsonValue) anyerror![]const u8 {
    return try transformNames(allocator, try stringify(allocator, spec, null));
}

// The list directives that read a list's items: ['`$CONTAINS`', count, spec],
// where the count is as for $NOF, and ['`$UNIQUE`'] or ['`$UNIQUE`', key].
fn validateItems(allocator: Allocator, inj: *Injection, name: []const u8, store: JsonValue) anyerror!JsonValue {
    if (inj.mode != M_VAL) return .null;

    if (inj.parent != .array or inj.key_i != 0) {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "The {s} validator at field {s} must be the first element of an array.",
            .{ name, try pathifySlice(allocator, pathrange(inj.path, 1, 1)) },
        ));
        return .null;
    }

    const cval = slotval(inj);

    inj.key_i = inj.keys.len;

    // As for the counting directives: skip keeps inject off the detached list.
    try setslot(allocator, inj, cval);
    inj.skip = true;

    inj.path = inj.path[0 .. inj.path.len - 1];

    const field = try std.fmt.allocPrint(
        allocator,
        "The {s} validator at field {s}",
        .{ name, try pathifySlice(allocator, pathrange(inj.path, 1, 0)) },
    );
    const elems = inj.parent.array.data.items;
    const nargs = elems.len - 1;
    const contains = std.mem.eql(u8, name, "$CONTAINS");

    if (if (contains) 2 != nargs else 1 < nargs) {
        const need: []const u8 = if (contains) " must have a count and one spec." else " must have at most one key.";
        try inj.errs.append(try std.fmt.allocPrint(allocator, "{s}{s}", .{ field, need }));
        return .null;
    }

    const arg: JsonValue = if (0 < nargs) elems[1] else .null;
    const val: JsonValue = cval orelse .null;
    const items_: []const JsonValue = if (val == .array) val.array.data.items else &[_]JsonValue{};
    const numitems: i64 = @intCast(items_.len);
    const bounds: NofCount = if (contains) try nofcount(allocator, arg, numitems) else .{ .lo = 0, .hi = 0, .desc = S_MT };
    const validarg = if (contains) null != bounds.desc else 0 == nargs or (arg == .string and 0 < arg.string.len);

    if (!validarg) {
        const argname: []const u8 = if (contains) "count" else "key";
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "{s} has an invalid {s}: {s}.",
            .{ field, argname, try stringify(allocator, arg, null) },
        ));
        return .null;
    }

    if (val != .array) {
        try inj.errs.append(try invalidTypeMsg(allocator, inj.path, S_list, val));
        return .null;
    }

    if (contains) {
        const tval = elems[2];

        var admitted: i64 = 0;
        for (items_, 0..) |item, iI| {
            if (decided(bounds, admitted, numitems - @as(i64, @intCast(iI)))) break;
            if (try admits(allocator, item, tval, inj, store, null)) admitted += 1;
        }

        if (admitted < bounds.lo or bounds.hi < admitted) {
            const need = try std.fmt.allocPrint(allocator, "a list containing {s} of {s}", .{ bounds.desc.?, try specdesc(allocator, tval) });
            try inj.errs.append(try invalidTypeMsg(allocator, inj.path, need, val));
        }

        return .null;
    }

    // The values to compare, and the item each came from. With a key, an item
    // that lacks it is not compared.
    const ukey: ?[]const u8 = if (0 == nargs) null else arg.string;
    var uvals = std.array_list.Managed(JsonValue).init(allocator);
    var uitems = std.array_list.Managed(usize).init(allocator);
    for (items_, 0..) |item, iI| {
        if (ukey) |k| {
            if (item != .object) {
                const ipath = try appendSlice(allocator, []const u8, inj.path, try strkey(allocator, JsonValue{ .integer = @intCast(iI) }));
                try inj.errs.append(try invalidTypeMsg(allocator, ipath, S_map, item));
            } else if (lookupLiteral(item, k)) |v| {
                try uvals.append(v);
                try uitems.append(iI);
            }
        } else {
            try uvals.append(item);
            try uitems.append(iI);
        }
    }

    if (firstdup(uvals.items)) |pair| {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "Expected unique {s} at field {s}, but {d} and {d} are both: {s}.",
            .{
                ukey orelse "items",
                try pathifySlice(allocator, pathrange(inj.path, 1, 0)),
                uitems.items[pair[0]],
                uitems.items[pair[1]],
                try stringify(allocator, uvals.items[pair[1]], null),
            },
        ));
    }

    return .null;
}

// The first pair of equal values: b from 1 up, and a from 0 below it.
fn firstdup(vals: []const JsonValue) ?[2]usize {
    var b: usize = 1;
    while (b < vals.len) : (b += 1) {
        for (vals[0..b], 0..) |aval, a| {
            if (deepequal(aval, vals[b])) return .{ a, b };
        }
    }
    return null;
}

// The spec a condition picks: ['`$IF`', cond, then, else?], then when the
// condition admits the value. The condition is read as a select query is.
fn cmdValidateIf(allocator: Allocator, inj: *Injection, store: JsonValue) anyerror!JsonValue {
    if (inj.mode != M_VAL) return .null;

    const prior = inj.prior orelse return .null;
    if (inj.parent != .array or inj.key_i != 0) {
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "The $IF validator at field {s} must be the first element of an array.",
            .{try pathifySlice(allocator, pathrange(inj.path, 1, 1))},
        ));
        return .null;
    }

    const cval = slotval(inj);
    const elems = inj.parent.array.data.items;
    const nargs = elems.len - 1;

    inj.key_i = inj.keys.len;

    // The zig spelling of the canonical `return SKIP`, on every path below.
    inj.skip = true;

    if (nargs < 2 or 3 < nargs) {
        try setslot(allocator, inj, cval);
        try inj.errs.append(try std.fmt.allocPrint(
            allocator,
            "The $IF validator at field {s} must have a condition, a spec, and at most one other spec.",
            .{try pathifySlice(allocator, pathrange(inj.path, 1, 1))},
        ));
        return .null;
    }

    const admitted = try admitsquery(allocator, cval, elems[1], inj, store);

    // Without an else, a value the condition refuses stands as it is.
    if (!admitted and 2 == nargs) {
        try setslot(allocator, inj, cval);
        return .null;
    }

    const branch = try clone(allocator, elems[if (admitted) 2 else 3]);

    // The branch takes this list's place and is validated there. Neither this
    // pass nor this element leaves a value for modify to check.
    prior.modify = null;

    if (null == prior.prior) {
        // A root has no enclosing loop to inject the branch, so validate it here.
        try setslot(allocator, inj, try validateInto(allocator, cval, branch, inj.meta, inj.errs, store));
    } else {
        _ = try inj.setval(branch, 2);
        prior.key_i = prior.key_i -% 1;
    }

    return .null;
}

// The keys of a data map that are its own. The $KEY that select tags a
// record with is not one of the record's, though a query can still name it.
fn ownkeys(allocator: Allocator, istagged: bool, val: JsonValue) anyerror![]const []const u8 {
    var own = std.array_list.Managed([]const u8).init(allocator);
    for ((try keysof(allocator, val)).array.data.items) |k| {
        if (!(istagged and std.mem.eql(u8, k.string, S_DKEY))) try own.append(k.string);
    }
    return own.items;
}

// A value is the record select tagged when it equals the one meta holds.
// No part of a record equals the whole, so a map inside it never is.
fn tagged(meta: JsonValue, val: JsonValue) bool {
    if (meta != .object or val != .object) return false;
    const record = meta.object.get(S_BKEY) orelse return false;
    if (record == .null or val.object.get(S_DKEY) == null) return false;
    return (record == .object and record.object == val.object) or deepequal(val, record);
}

fn keyin(keys: []const []const u8, key: []const u8) bool {
    for (keys) |k| {
        if (std.mem.eql(u8, k, key)) return true;
    }
    return false;
}

// ============================================================================
// $FORMAT — apply a named formatter to a child value.
// Format: ["`$FORMAT`", "name", child]
// ============================================================================

fn cmdFormat(allocator: Allocator, inj: *Injection, store: JsonValue) !JsonValue {
    if (inj.mode != M_VAL) return .null;
    if (inj.keys.len > 1) inj.keys = inj.keys[0..1];

    const given: []const JsonValue = if (inj.parent == .array) inj.parent.array.data.items else &.{};
    const name_val: JsonValue = if (1 < given.len) given[1] else .null;
    const child_raw: JsonValue = if (2 < given.len) given[2] else .null;

    const name = if (name_val == .string) name_val.string else try stringify(allocator, name_val, null);

    // Inject the child value first (resolve $COPY etc).
    const child = try injectChild(allocator, child_raw, store, inj);

    // Find target node and key.
    const tkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
    const target = if (inj.nodes.len >= 2)
        inj.nodes[inj.nodes.len - 2]
    else if (inj.nodes.len > 0)
        inj.nodes[inj.nodes.len - 1]
    else
        JsonValue{ .null = {} };

    const out = try applyFormat(allocator, name, child, inj.errs);
    if (out == .null and !std.mem.eql(u8, name, "identity")) {
        // Unknown format or error → delete from target.
        if (target != .null) _ = delprop(allocator, target, JsonValue{ .string = tkey }) catch {};
        return .null;
    }

    if (target != .null) _ = setprop(allocator, target, JsonValue{ .string = tkey }, out) catch {};
    return out;
}

fn applyFormat(allocator: Allocator, name: []const u8, val: JsonValue, errs: *std.array_list.Managed([]const u8)) !JsonValue {
    if (std.mem.eql(u8, name, "upper")) return try walkFormat(allocator, val, fmtUpper);
    if (std.mem.eql(u8, name, "lower")) return try walkFormat(allocator, val, fmtLower);
    if (std.mem.eql(u8, name, "string")) return try walkFormat(allocator, val, fmtString);
    if (std.mem.eql(u8, name, "number")) return try walkFormat(allocator, val, fmtNumber);
    if (std.mem.eql(u8, name, "integer")) return try walkFormat(allocator, val, fmtInteger);
    if (std.mem.eql(u8, name, "identity")) return val;
    if (std.mem.eql(u8, name, "concat")) {
        if (val == .array) {
            var buf = std.array_list.Managed(u8).init(allocator);
            for (val.array.data.items) |item| {
                if (isnode(item)) continue;
                try buf.appendSlice(try fmtStr(allocator, item));
            }
            return JsonValue{ .string = buf.items };
        }
        return val;
    }
    const msg = try std.fmt.allocPrint(allocator, "$FORMAT: unknown format: {s}.", .{name});
    try errs.append(msg);
    return .null;
}

const FormatFn = *const fn (Allocator, JsonValue) anyerror!JsonValue;

fn walkFormat(allocator: Allocator, val: JsonValue, fmt_fn: FormatFn) !JsonValue {
    if (val == .object) {
        const new_obj = try allocator.create(MapRef);
        new_obj.* = .{ .data = .empty, .allocator = allocator };
        var it = val.object.iterator();
        while (it.next()) |kv| {
            try new_obj.put(kv.key_ptr.*, try walkFormat(allocator, kv.value_ptr.*, fmt_fn));
        }
        return JsonValue{ .object = new_obj };
    }
    if (val == .array) {
        const new_arr_lr = try allocator.create(ListRef);
        new_arr_lr.* = .{ .data = try ListData.initCapacity(allocator, val.array.data.items.len) };
        const new_arr = new_arr_lr;
        for (val.array.data.items) |item| {
            try new_arr.append(try walkFormat(allocator, item, fmt_fn));
        }
        return JsonValue{ .array = new_arr };
    }
    return try fmt_fn(allocator, val);
}

fn fmtStr(allocator: Allocator, val: JsonValue) ![]const u8 {
    return switch (val) {
        .null => "null",
        .bool => |b| if (b) "true" else "false",
        .string => |s| s,
        .integer, .float, .number_string => try numtext(allocator, val),
        else => "",
    };
}

fn fmtUpper(allocator: Allocator, val: JsonValue) !JsonValue {
    const s = try fmtStr(allocator, val);
    var buf = try allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| buf[i] = std.ascii.toUpper(c);
    return JsonValue{ .string = buf };
}

fn fmtLower(allocator: Allocator, val: JsonValue) !JsonValue {
    const s = try fmtStr(allocator, val);
    var buf = try allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| buf[i] = std.ascii.toLower(c);
    return JsonValue{ .string = buf };
}

fn fmtString(allocator: Allocator, val: JsonValue) !JsonValue {
    return JsonValue{ .string = try fmtStr(allocator, val) };
}

// JavaScript's Number(v) over a scalar: NaN where it holds no number.
fn jsNumber(val: JsonValue) f64 {
    return switch (val) {
        .bool => |b| if (b) 1 else 0,
        .string => |s| textNumber(std.mem.trim(u8, s, " \t\n\r\x0b\x0c")),
        else => numval(val) orelse std.math.nan(f64),
    };
}

fn textNumber(text: []const u8) f64 {
    if (0 == text.len) return 0;
    if (2 < text.len and '0' == text[0]) {
        switch (text[1]) {
            'x', 'X' => return radixNumber(text[2..], 4),
            'o', 'O' => return radixNumber(text[2..], 3),
            'b', 'B' => return radixNumber(text[2..], 1),
            else => {},
        }
    }

    // parseFloat also reads digit separators, hex floats, inf and nan.
    const start: usize = if ('+' == text[0] or '-' == text[0]) 1 else 0;
    if (!std.mem.eql(u8, text[start..], "Infinity")) {
        for (text) |c| {
            if (null == std.mem.indexOfScalar(u8, "0123456789.eE+-", c)) return std.math.nan(f64);
        }
    }
    return std.fmt.parseFloat(f64, text) catch std.math.nan(f64);
}

// Rounded once, however many digits there are.
fn radixNumber(digits: []const u8, bits: u3) f64 {
    const base = @as(u8, 1) << bits;
    const step: f64 = @floatFromInt(base);
    var n: u64 = 0;
    var scale: f64 = 1;
    for (digits) |c| {
        const digit = std.fmt.charToDigit(c, base) catch return std.math.nan(f64);
        if (n < (1 << 56)) {
            n = (n << bits) | digit;
        } else {
            if (0 != digit) n |= 1;
            scale *= step;
        }
    }
    return @as(f64, @floatFromInt(n)) * scale;
}

fn fmtNumber(allocator: Allocator, val: JsonValue) !JsonValue {
    _ = allocator;
    const num = numof(val);
    return switch (num) {
        .integer, .number_string => num,
        .float => |f| if (std.math.isNan(f)) JsonValue{ .integer = 0 } else num,
        else => {
            const f = jsNumber(val);
            if (std.math.isNan(f)) return JsonValue{ .integer = 0 };
            if (f == @trunc(f) and -9.0e18 < f and f < 9.0e18) return JsonValue{ .integer = @intFromFloat(f) };
            return JsonValue{ .float = f };
        },
    };
}

// `n | 0` is 0 for NaN and the infinities. This port truncates to an i64
// rather than wrapping to 32 bits, and past an i64 keeps the whole float.
fn fmtTrunc(f: f64) JsonValue {
    if (!std.math.isFinite(f)) return .{ .integer = 0 };
    const t = @trunc(f);
    if (-9.0e18 < t and t < 9.0e18) return .{ .integer = @intFromFloat(t) };
    return .{ .float = t };
}

fn fmtInteger(allocator: Allocator, val: JsonValue) !JsonValue {
    _ = allocator;
    const num = numof(val);
    return switch (num) {
        .integer, .number_string => num,
        else => fmtTrunc(jsNumber(num)),
    };
}

// ============================================================================
// $EACH — iterate source data, apply child template per item.
// Format: ["`$EACH`", "source-path", child-template]
// ============================================================================

fn cmdEach(allocator: Allocator, inj: *Injection, store: JsonValue) !JsonValue {
    if (!try checkPlacement(allocator, M_VAL, "EACH", T_list, inj)) return .null;
    if (inj.keys.len > 1) inj.keys = inj.keys[0..1];

    const found = try injectorArgs(allocator, &.{ T_string, T_any }, inj.parent.array.data.items[1..]);
    const args = found.array.data.items;
    if (args[0] == .string) {
        try inj.errs.append(try std.fmt.allocPrint(allocator, "$EACH: {s}", .{args[0].string}));
        return .null;
    }
    const srcpath = args[1].string;
    const child_tmpl = args[2];

    // Resolve source data. Pass the injection so a srcpath of "." (or any
    // other dparent-relative reference) resolves against inj.dparent — TS /
    // Rust / Go pass the inj through here too, otherwise "." reads as the
    // root store and $EACH iterates the wrong node.
    const src = if (srcpath.len == 0)
        getpropFromStore(store)
    else
        try getpathInj(allocator, JsonValue{ .string = srcpath }, store, inj);

    // Find target node and key.
    const tkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
    const target = if (inj.nodes.len >= 2)
        inj.nodes[inj.nodes.len - 2]
    else if (inj.nodes.len > 0)
        inj.nodes[inj.nodes.len - 1]
    else
        JsonValue{ .null = {} };

    // Parallel lists: the source values and a child template clone for each.
    const tcur_list = try JsonValue.makeList(allocator);
    const tval = try JsonValue.makeList(allocator);

    if (islist(src)) {
        for (src.array.data.items) |src_item| {
            try tcur_list.array.append(src_item);
            try tval.array.append(try clone(allocator, child_tmpl));
        }
    } else if (ismap(src)) {
        const src_items = try items(allocator, src);
        if (src_items == .array) {
            for (src_items.array.data.items) |pair| {
                if (pair != .array or pair.array.data.items.len < 2) continue;
                try tcur_list.array.append(pair.array.data.items[1]);
                const cclone = try clone(allocator, child_tmpl);
                // Note the key for $KEY transforms.
                if (cclone == .object) {
                    const anno = try JsonValue.makeMap(allocator);
                    try anno.object.put(S_KEY, pair.array.data.items[0]);
                    _ = try setprop(allocator, cclone, JsonValue{ .string = S_BANNO }, anno);
                }
                try tval.array.append(cclone);
            }
        }
    }

    var rval = try JsonValue.makeList(allocator);

    if (0 < tval.array.data.items.len) {
        // One child injection over the original store, as canonical does: the
        // clones are injected as a list, so $KEY is the index and $TOP the source.
        const ckey = tkey;
        const tpath = inj.path[0..inj.path.len -| 1];

        var dpath = std.array_list.Managed([]const u8).init(allocator);
        try dpath.append(S_DTOP);
        var sit = std.mem.splitScalar(u8, srcpath, '.');
        while (sit.next()) |part| try dpath.append(part);
        try dpath.append(try std.fmt.allocPrint(allocator, "$:{s}", .{ckey}));

        var tcur = try JsonValue.makeMap(allocator);
        try tcur.object.put(ckey, tcur_list);

        if (1 < tpath.len) {
            const pkey = if (3 <= inj.path.len) inj.path[inj.path.len - 3] else S_DTOP;
            const outer = try JsonValue.makeMap(allocator);
            try outer.object.put(pkey, tcur);
            tcur = outer;
            try dpath.append(try std.fmt.allocPrint(allocator, "$:{s}", .{pkey}));
        }

        const tinj = try inj.child(0, &.{ckey});
        tinj.path = try allocator.dupe([]const u8, tpath);
        tinj.nodes = try allocator.dupe(JsonValue, inj.nodes[0..inj.nodes.len -| 1]);
        tinj.parent = if (0 < tinj.nodes.len) tinj.nodes[tinj.nodes.len - 1] else .null;
        _ = try setprop(allocator, tinj.parent, JsonValue{ .string = ckey }, tval);
        tinj.val = tval;
        tinj.dpath = dpath.items;
        tinj.dparent = tcur;

        _ = try inject(allocator, tval, store, tinj);
        rval = tinj.val;
    }

    if (target != .null) _ = setprop(allocator, target, JsonValue{ .string = tkey }, rval) catch {};

    if (rval == .array and 0 < rval.array.data.items.len) return rval.array.data.items[0];
    return .null;
}

// ============================================================================
// $PACK — convert source list/map to keyed map.
// Format: map key `$PACK` with value ["source-path", child-spec]
// ============================================================================

fn cmdPack(allocator: Allocator, inj: *Injection, store: JsonValue) !JsonValue {
    if (!try checkPlacement(allocator, M_KEYPRE, "PACK", T_map, inj)) return .null;

    const args_val = try getprop(allocator, inj.parent, JsonValue{ .string = inj.key }, .null);
    const given: []const JsonValue = if (args_val == .array) args_val.array.data.items else &.{};
    const found = try injectorArgs(allocator, &.{ T_string, T_any }, given);
    const args = found.array.data.items;
    if (args[0] == .string) {
        try inj.errs.append(try std.fmt.allocPrint(allocator, "$PACK: {s}", .{args[0].string}));
        return .null;
    }
    const srcpath = args[1].string;
    const childspec_raw = args[2];

    // Resolve source data.
    const src_raw = if (srcpath.len == 0)
        getpropFromStore(store)
    else
        try getpath(allocator, JsonValue{ .string = srcpath }, store);

    // Normalize source to list.
    var src_list = std.array_list.Managed(JsonValue).init(allocator);
    var src_keys = std.array_list.Managed([]const u8).init(allocator);
    var src_is_map = false;

    if (islist(src_raw)) {
        for (src_raw.array.data.items, 0..) |item, idx| {
            try src_list.append(item);
            try src_keys.append(try std.fmt.allocPrint(allocator, "{d}", .{idx}));
        }
    } else if (ismap(src_raw)) {
        src_is_map = true;
        const src_items = try items(allocator, src_raw);
        if (src_items == .array) {
            for (src_items.array.data.items) |pair| {
                if (pair != .array or pair.array.data.items.len < 2) continue;
                const k = if (pair.array.data.items[0] == .string) pair.array.data.items[0].string else "";
                try src_list.append(pair.array.data.items[1]);
                try src_keys.append(k);
            }
        }
    } else return .null;

    // Extract $KEY path and $VAL from child spec.
    var childspec = try clone(allocator, childspec_raw);
    var keypath: ?[]const u8 = null;
    var child_val_spec = childspec;

    if (childspec == .object) {
        if (childspec.object.get(S_BKEY)) |kp| {
            if (kp == .string) keypath = kp.string;
            _ = childspec.object.fetchOrderedRemove(S_BKEY);
        }
        if (childspec.object.get(S_BVAL)) |vspec| {
            child_val_spec = vspec;
            _ = childspec.object.fetchOrderedRemove(S_BVAL);
        }
    }

    // Find target.
    const tkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
    const target = if (inj.nodes.len >= 2)
        inj.nodes[inj.nodes.len - 2]
    else if (inj.nodes.len > 0)
        inj.nodes[inj.nodes.len - 1]
    else
        JsonValue{ .null = {} };

    // Build the output map.
    const result_obj = try allocator.create(MapRef);
    result_obj.* = .{ .data = .empty, .allocator = allocator };
    for (src_list.items, 0..) |src_item, idx| {
        // Resolve the key for this item.
        var item_key: []const u8 = "";
        if (keypath) |kp| {
            // Key from source item field or injection.
            if (std.mem.startsWith(u8, kp, "`")) {
                // Backtick path: inject to resolve.
                const key_store = try allocator.create(MapRef);
                key_store.* = .{ .data = .empty, .allocator = allocator };
                if (store == .object) {
                    var sit = store.object.iterator();
                    while (sit.next()) |kv| try key_store.put(kv.key_ptr.*, kv.value_ptr.*);
                }
                try key_store.put(S_DTOP, src_item);
                const key_result = try inject(allocator, JsonValue{ .string = kp }, JsonValue{ .object = key_store }, null);
                if (iskey(key_result)) item_key = try stringify(allocator, key_result, null);
            } else {
                // Direct property path.
                const kval = try getpath(allocator, JsonValue{ .string = kp }, src_item);
                if (iskey(kval)) item_key = try stringify(allocator, kval, null);
            }
        } else {
            item_key = try std.fmt.allocPrint(allocator, "{d}", .{idx});
        }
        if (item_key.len == 0) continue;

        // Clone the child template for this item.
        const child_clone = try clone(allocator, child_val_spec);

        // Build per-item store.
        const item_store = try allocator.create(MapRef);
        item_store.* = .{ .data = .empty, .allocator = allocator };
        if (store == .object) {
            var sit = store.object.iterator();
            while (sit.next()) |kv| try item_store.put(kv.key_ptr.*, kv.value_ptr.*);
        }
        try item_store.put(S_DTOP, src_item);

        // Add $ANNO with $KEY. For map sources, use the source map key
        // so `$KEY` in the template returns "a"/"b". For array sources,
        // use the resolved item_key (supports $KEY=$COPY → "a" not "0").
        if (child_clone == .object) {
            const anno = try allocator.create(MapRef);
            anno.* = .{ .data = .empty, .allocator = allocator };
            const anno_val = if (src_is_map)
                JsonValue{ .string = src_keys.items[idx] }
            else
                JsonValue{ .string = item_key };
            try anno.put(S_KEY, anno_val);
            _ = try setprop(allocator, child_clone, JsonValue{ .string = S_BANNO }, JsonValue{ .object = anno });
        }

        // Build dpath for ancestor path resolution using the ORIGINAL store,
        // so `...v100` can resolve back to the root data.
        var dpath_list = std.array_list.Managed([]const u8).init(allocator);
        try dpath_list.append(S_DTOP);
        if (srcpath.len > 0) {
            var spit = std.mem.splitScalar(u8, srcpath, '.');
            while (spit.next()) |sp| try dpath_list.append(sp);
        }
        try dpath_list.append(try std.fmt.allocPrint(allocator, "$:{s}", .{tkey}));
        if (inj.path.len > 3) {
            const pkey = if (inj.path.len >= 3) inj.path[inj.path.len - 3] else S_DTOP;
            try dpath_list.append(try std.fmt.allocPrint(allocator, "$:{s}", .{pkey}));
        }

        // Wrap: {tkey: {src_key: src_item}} so dparent descent works.
        const inner_wrap = try allocator.create(MapRef);
        inner_wrap.* = .{ .data = .empty, .allocator = allocator };
        try inner_wrap.put(src_keys.items[idx], src_item);
        const outer_wrap = try allocator.create(MapRef);
        outer_wrap.* = .{ .data = .empty, .allocator = allocator };
        try outer_wrap.put(tkey, JsonValue{ .object = inner_wrap });

        // Build per-item store: merge original root data keys into the
        // store alongside $TOP = src_item. This way `$COPY` gets the item
        // (via $TOP) and `...v100` can find v100 as a direct store key.
        const pack_store = try allocator.create(MapRef);
        pack_store.* = .{ .data = .empty, .allocator = allocator };
        if (store == .object) {
            var sit = store.object.iterator();
            while (sit.next()) |kv| try pack_store.put(kv.key_ptr.*, kv.value_ptr.*);
        }
        // Merge root data keys directly into store for ancestor access.
        const root_data = getpropFromStore(store);
        if (root_data == .object) {
            var rit = root_data.object.iterator();
            while (rit.next()) |rkv| {
                // Don't override existing store keys.
                if (pack_store.get(rkv.key_ptr.*) == null) {
                    try pack_store.put(rkv.key_ptr.*, rkv.value_ptr.*);
                }
            }
        }
        try pack_store.put(S_DTOP, src_item);

        const injected = try inject(allocator, child_clone, JsonValue{ .object = pack_store }, null);
        try result_obj.put(item_key, injected);
    }

    const result = JsonValue{ .object = result_obj };

    // Remove the $PACK key from parent and set result on target.
    if (inj.parent == .object) _ = inj.parent.object.fetchOrderedRemove(inj.key);
    if (target != .null) _ = setprop(allocator, target, JsonValue{ .string = tkey }, result) catch {};

    return .null; // Drop the transform key.
}

// ============================================================================
// $REF — reference another spec path (enables recursive templates).
// Format: ["`$REF`", "spec-path"]
// ============================================================================

// Recursively scan a node tree for the literal "`$REF`" string. Used by
// cmdRef to detect self-recursive references and break the cycle before
// the inject loop stack-overflows.
fn scanForRef(val: JsonValue, found: *bool) void {
    if (found.*) return;
    switch (val) {
        .string => |s| {
            if (std.mem.eql(u8, s, "`$REF`")) found.* = true;
        },
        .array => |arr| {
            for (arr.data.items) |item| {
                scanForRef(item, found);
                if (found.*) return;
            }
        },
        .object => |obj| {
            var it = obj.iterator();
            while (it.next()) |kv| {
                scanForRef(kv.value_ptr.*, found);
                if (found.*) return;
            }
        },
        else => {},
    }
}

// Element 1 of a list whose element 0 is head, when val is one: the path of
// a $REF list, the spec of a $REST list.
fn headarg(val: JsonValue, head: []const u8) ?JsonValue {
    if (val != .array) return null;
    const elems = val.array.data.items;
    if (0 == elems.len or elems[0] != .string or !std.mem.eql(u8, elems[0].string, head)) return null;
    return if (1 < elems.len) elems[1] else JsonValue{ .null = {} };
}

fn cmdRef(allocator: Allocator, inj: *Injection, store: JsonValue) !JsonValue {
    if (inj.mode != M_VAL) return .null;

    if (inj.parent != .array or inj.parent.array.data.items.len < 2) return .null;
    const refpath_val = inj.parent.array.data.items[1];
    if (refpath_val != .string) return .null;
    const refpath = refpath_val.string;

    // Skip remaining keys.
    inj.key_i = inj.keys.len;

    // Get the original spec from the store.
    const spec_val = if (store == .object) store.object.get(S_DSPEC) orelse .null else .null;
    if (spec_val == .null) return .null;

    // A relative path starts at the node holding this slot, so .x is a sibling.
    const dpath = try allocator.dupe([]const u8, pathrange(inj.path, 1, 2));
    const dpath_val = try JsonValue.makeList(allocator);
    for (dpath) |part| try dpath_val.array.append(JsonValue{ .string = part });
    const ref_inj = try allocator.create(Injection);
    ref_inj.* = Injection{
        .allocator = allocator,
        .base = S_MT,
        .dparent = try getpath(allocator, dpath_val, spec_val),
        .keys = try allocator.alloc([]const u8, 0),
        .path = try allocator.alloc([]const u8, 0),
        .nodes = try allocator.alloc(JsonValue, 0),
        .dpath = dpath,
        .errs = inj.errs,
    };

    // Resolve the ref path within the spec.
    var ref_result = try getpathInj(allocator, JsonValue{ .string = refpath }, spec_val, ref_inj);

    // A chain of references that comes back to a path it has named names nothing.
    var seen = std.array_list.Managed(JsonValue).init(allocator);
    try seen.append(refpath_val);
    var next = ref_result;
    while (headarg(next, "`$REF`")) |nextpath| {
        const looped = for (seen.items) |p| {
            if (deepequal(p, nextpath)) break true;
        } else false;
        if (looped) {
            ref_result = .null;
            break;
        }
        try seen.append(nextpath);
        next = try getpathInj(allocator, nextpath, spec_val, ref_inj);
    }

    var has_sub_ref = false;
    if (isnode(ref_result)) scanForRef(ref_result, &has_sub_ref);

    // A recursive reference stops where the data does. getpath reads $TOP
    // itself, so the slot's path drops its leading "$TOP".
    const tpath = if (inj.path.len > 0) inj.path[0 .. inj.path.len - 1] else inj.path;
    const tpath_strip: []const []const u8 = if (tpath.len > 0 and std.mem.eql(u8, tpath[0], S_DTOP))
        tpath[1..]
    else
        tpath;
    const tval: JsonValue = blk: {
        if (tpath_strip.len == 0) break :blk store;
        var joined = std.array_list.Managed(u8).init(allocator);
        for (tpath_strip, 0..) |p, pi| {
            if (pi > 0) joined.append('.') catch break :blk .null;
            joined.appendSlice(p) catch break :blk .null;
        }
        break :blk getpath(allocator, JsonValue{ .string = joined.items }, store) catch .null;
    };
    const rval: JsonValue = if (!has_sub_ref or tval != .null) try clone(allocator, ref_result) else .null;

    // The enclosing loop injects the referenced spec in this list's place, so
    // neither this pass nor this element leaves a value for modify to check.
    const grandparent = try inj.setval(rval, 2);

    if (inj.prior) |prior| {
        prior.modify = null;
        if (islist(grandparent) or rval != .null) {
            prior.key_i = prior.key_i -% 1;
        }
    }

    inj.skip = true;
    return .null;
}

// ============================================================================
// $APPLY — apply a custom function (all tests are error cases).
// Format: ["`$APPLY`", function, child]
// ============================================================================

fn cmdApply(allocator: Allocator, inj: *Injection) !JsonValue {
    const ijname = "APPLY";

    if (inj.mode == M_KEYPRE) {
        const msg = try std.fmt.allocPrint(allocator, "${s}: invalid placement as key, expected: value.", .{ijname});
        try inj.errs.append(msg);
        return .null;
    }

    if (inj.mode == M_VAL) {
        // Check parent type — must be list.
        if (inj.parent != .array) {
            const msg = try std.fmt.allocPrint(allocator, "${s}: invalid placement in parent map, expected: list.", .{ijname});
            try inj.errs.append(msg);
            return .null;
        }

        // Check arguments.
        if (inj.parent.array.data.items.len >= 2) {
            const arg = inj.parent.array.data.items[1];
            // In Zig JSON, functions don't exist, so any non-function argument is an error.
            const arg_type = typify(arg);
            const arg_type_name = typename(arg_type);
            const arg_str = try stringify(allocator, arg, 22);
            const msg = try std.fmt.allocPrint(allocator, "${s}: invalid argument: {s} ({s} at position 1) is not of type: function.", .{ ijname, arg_str, arg_type_name });
            try inj.errs.append(msg);
        }

        // Delete from target.
        const tkey = if (inj.path.len >= 2) inj.path[inj.path.len - 2] else S_DTOP;
        const target = if (inj.nodes.len >= 2) inj.nodes[inj.nodes.len - 2] else .null;
        if (target != .null) _ = delprop(allocator, target, JsonValue{ .string = tkey }) catch {};
    }

    return .null;
}

// ============================================================================
// Injection helpers — exposed for callers writing custom injectors.
// ============================================================================

// Human placement name for an injection mode (mirrors TS PLACEMENT).
fn placementName(mode: i32) []const u8 {
    return if (mode == M_VAL) "value" else "key";
}

// Validate where an injection result may be placed: the current mode must be
// one of `modes`, and (if `parent_types` is non-zero) the parent's type must
// match it.  Pushes a message to `inj.errs` and returns false on a violation.
// Mirrors TS `checkPlacement`.
pub fn checkPlacement(
    allocator: Allocator,
    modes: i32,
    ijname: []const u8,
    parent_types: i64,
    inj: *Injection,
) !bool {
    if ((modes & inj.mode) == 0) {
        var expected = std.array_list.Managed(u8).init(allocator);
        var first = true;
        for ([_]i32{ M_KEYPRE, M_KEYPOST, M_VAL }) |m| {
            if ((modes & m) != 0) {
                if (!first) try expected.append(',');
                try expected.appendSlice(placementName(m));
                first = false;
            }
        }
        const msg = try std.fmt.allocPrint(allocator, "${s}: invalid placement as {s}, expected: {s}.", .{ ijname, placementName(inj.mode), expected.items });
        try inj.errs.append(msg);
        return false;
    }
    if (parent_types != 0) {
        const ptype = typify(inj.parent);
        if ((parent_types & ptype) == 0) {
            const msg = try std.fmt.allocPrint(allocator, "${s}: invalid placement in parent {s}, expected: {s}.", .{ ijname, typename(ptype), typename(parent_types) });
            try inj.errs.append(msg);
            return false;
        }
    }
    return true;
}

// Type-check the argument list passed to a transform-command injector.
// Returns a list whose element 0 is either JSON null (all args OK) or an error
// string, followed by the args that passed (up to the first mismatch).
// Mirrors TS `injectorArgs`.
pub fn injectorArgs(allocator: Allocator, arg_types: []const i64, args: []const JsonValue) !JsonValue {
    const found = try JsonValue.makeList(allocator);
    try found.array.append(.null);
    for (arg_types, 0..) |at, arg_i| {
        const arg: JsonValue = if (arg_i < args.len) args[arg_i] else .null;
        const arg_type = typify(arg);
        if ((at & arg_type) == 0) {
            const arg_str = try stringify(allocator, arg, 22);
            const msg = try std.fmt.allocPrint(allocator, "invalid argument: {s} ({s} at position {d}) is not of type: {s}.", .{ arg_str, typename(arg_type), 1 + arg_i, typename(at) });
            found.array.data.items[0] = JsonValue{ .string = msg };
            break;
        }
        try found.array.append(arg);
    }
    return found;
}

// ============================================================================
// injectChild — inject a child value using the parent injection context.
// ============================================================================

fn injectChild(allocator: Allocator, child_raw: JsonValue, store: JsonValue, inj: *Injection) !JsonValue {
    // For simple cases: inject using the current context.
    var child_clone = try clone(allocator, child_raw);

    // Build store with correct data context.
    const child_store = try allocator.create(MapRef);
    child_store.* = .{ .data = .empty, .allocator = allocator };
    if (store == .object) {
        var sit = store.object.iterator();
        while (sit.next()) |kv| try child_store.put(kv.key_ptr.*, kv.value_ptr.*);
    }
    // Set $TOP to the data parent so $COPY works.
    child_store.put(S_DTOP, inj.dparent) catch {};

    child_clone = try inject(allocator, child_clone, JsonValue{ .object = child_store }, null);
    return child_clone;
}

// ============================================================================
// Transform — public API. Builds store and calls Inject.
// ============================================================================

/// Canonical `transform` collects injection errors and throws
/// `join(errs, ' | ')` when any were collected. This port passed `null` for
/// the injection, so no `errs` list existed, nothing was ever collected and
/// nothing could be reported - `transform/apply` and `transform/format` had
/// no way to produce the messages the corpus asserts. The error channel is
/// the same one `validate` already uses: a message beside the value, since
/// a Zig error carries no payload.
pub fn transform(allocator: Allocator, data: JsonValue, spec: JsonValue) anyerror!struct { out: JsonValue, err: ?[]const u8 } {
    if (spec == .null) return .{ .out = spec, .err = null };

    const spec_clone = try clone(allocator, spec);
    const data_clone = if (data == .null) JsonValue{ .null = {} } else try clone(allocator, data);

    // Store the original spec for $REF.
    const orig_spec = try clone(allocator, spec);

    const store = try allocator.create(MapRef);
    store.* = .{ .data = .empty, .allocator = allocator };
    try store.put(S_DTOP, data_clone);
    try store.put(S_DSPEC, orig_spec);

    const errs = try allocator.create(std.array_list.Managed([]const u8));
    errs.* = std.array_list.Managed([]const u8).init(allocator);
    try store.put(S_DERRS, JsonValue{ .null = {} });

    const store_val = JsonValue{ .object = store };

    const inj_init = try allocator.create(Injection);
    inj_init.* = Injection{
        .allocator = allocator,
        .mode = 0, // triggers root init
        .keys = try allocator.alloc([]const u8, 0),
        .path = try allocator.alloc([]const u8, 0),
        .nodes = try allocator.alloc(JsonValue, 0),
        .dpath = try allocator.alloc([]const u8, 0),
        .errs = errs,
    };

    const result = try inject(allocator, spec_clone, store_val, inj_init);

    if (0 < errs.items.len) {
        var msg = std.array_list.Managed(u8).init(allocator);
        for (errs.items, 0..) |e, i| {
            if (0 < i) try msg.appendSlice(" | ");
            try msg.appendSlice(e);
        }
        return .{ .out = result, .err = msg.items };
    }
    return .{ .out = result, .err = null };
}

// Transform with a modify callback applied after each injection step.
pub fn transformModify(allocator: Allocator, data: JsonValue, spec: JsonValue, modify: ?ModifyFn) !JsonValue {
    if (spec == .null) return spec;

    const spec_clone = try clone(allocator, spec);
    const data_clone = if (data == .null) JsonValue{ .null = {} } else try clone(allocator, data);
    const orig_spec = try clone(allocator, spec);

    const store = try allocator.create(MapRef);
    store.* = .{ .data = .empty, .allocator = allocator };
    try store.put(S_DTOP, data_clone);
    try store.put(S_DSPEC, orig_spec);
    const store_val = JsonValue{ .object = store };

    // Create a partial injection with modify set.
    const inj_init = try allocator.create(Injection);
    const empty_keys = try allocator.alloc([]const u8, 0);
    const empty_path = try allocator.alloc([]const u8, 0);
    const empty_nodes = try allocator.alloc(JsonValue, 0);
    const empty_dpath = try allocator.alloc([]const u8, 0);
    const errs = try allocator.create(std.array_list.Managed([]const u8));
    errs.* = std.array_list.Managed([]const u8).init(allocator);
    inj_init.* = Injection{
        .allocator = allocator,
        .mode = 0, // triggers root initialization in inject
        .modify = modify,
        .keys = empty_keys,
        .path = empty_path,
        .nodes = empty_nodes,
        .dpath = empty_dpath,
        .errs = errs,
    };

    return try inject(allocator, spec_clone, store_val, inj_init);
}

// ============================================================================
// Helpers retained from previous implementation.
// ============================================================================

fn stripCmdDigits(pathref: []const u8) []const u8 {
    if (pathref.len == 0 or pathref[0] != '$') return pathref;
    var end: usize = pathref.len;
    while (end > 1 and pathref[end - 1] >= '0' and pathref[end - 1] <= '9') end -= 1;
    return pathref[0..end];
}

fn resolveSpecialEscapes(allocator: Allocator, pathref: []const u8) []const u8 {
    if (pathref.len <= 3) return pathref;
    if (std.mem.indexOf(u8, pathref, "$BT") == null and
        std.mem.indexOf(u8, pathref, "$DS") == null) return pathref;
    var result = std.array_list.Managed(u8).init(allocator);
    var i: usize = 0;
    while (i < pathref.len) {
        if (i + 3 <= pathref.len and std.mem.eql(u8, pathref[i .. i + 3], "$BT")) {
            result.append('`') catch {};
            i += 3;
        } else if (i + 3 <= pathref.len and std.mem.eql(u8, pathref[i .. i + 3], "$DS")) {
            result.append('$') catch {};
            i += 3;
        } else {
            result.append(pathref[i]) catch {};
            i += 1;
        }
    }
    return result.items;
}

// (resolveRelativePath defined above near resolvePathOnly)

// ============================================================================
// Validate — check data against a spec, collecting type errors.
// Uses the transform/inject infrastructure with type-checking commands.
// ============================================================================

// NAMED, not anonymous. Two `struct { ... }` written out separately are two
// DISTINCT types in Zig even when their fields match, so while `validate` and
// `validateWith` each declared their own, `validate`'s one-line delegation
// could not compile: "error union payload cannot cast into error union
// payload". Zig analyses lazily, so nothing noticed until a caller appeared -
// the SDK's zig target was the first. Fails identically on 0.13 and 0.16.
pub const ValidateResult = struct { out: JsonValue, err: ?[]const u8 };

pub fn validate(allocator: Allocator, data: JsonValue, spec: JsonValue) anyerror!ValidateResult {
    return validateWith(allocator, data, spec, .null);
}

pub fn validateWith(allocator: Allocator, data: JsonValue, spec: JsonValue, injdef: JsonValue) anyerror!ValidateResult {
    return validateValue(allocator, data, spec, injdef);
}

// validateWith over a value that may be absent. A missing value leaves $TOP
// out of the store, so the checkers at the root find no value.
fn validateValue(allocator: Allocator, data: ?JsonValue, spec: JsonValue, injdef: JsonValue) anyerror!ValidateResult {
    const meta: JsonValue = if (injdef == .object) injdef.object.get("meta") orelse .null else .null;

    const errs = try allocator.create(std.array_list.Managed([]const u8));
    errs.* = std.array_list.Managed([]const u8).init(allocator);

    const result = try validateInto(allocator, data, spec, meta, errs, .null);

    if (errs.items.len > 0) {
        // Canonical is `throw new Error(join(errs, ' | '))` - the collected
        // messages and nothing else. This port prefixed "Invalid data: ",
        // which no other port emits and which the corpus's validate/invalid
        // entries do not expect.
        var msg = std.array_list.Managed(u8).init(allocator);
        for (errs.items, 0..) |e, i| {
            if (i > 0) try msg.appendSlice(" | ");
            try msg.appendSlice(e);
        }
        return .{ .out = result, .err = msg.items };
    }
    return .{ .out = result, .err = null };
}

// Validate into an error list the caller holds, as canonical validate does
// when it is given errs. A nested call passes its enclosing store, so that a
// $REF still names the spec the outermost call was given.
fn validateInto(
    allocator: Allocator,
    data: ?JsonValue,
    spec: JsonValue,
    meta: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    outer: JsonValue,
) anyerror!JsonValue {
    const spec_clone = try clone(allocator, spec);
    const data_clone: ?JsonValue = if (data) |d| try clone(allocator, d) else null;
    const outer_spec: ?JsonValue = if (outer == .object) outer.object.get(S_DSPEC) else null;
    const orig_spec = outer_spec orelse try clone(allocator, spec);

    // Build store with data and spec.
    const store = try allocator.create(MapRef);
    store.* = .{ .data = .empty, .allocator = allocator };
    if (data_clone) |d| try store.put(S_DTOP, d);
    try store.put(S_DSPEC, orig_spec);
    const store_val = JsonValue{ .object = store };

    // Create root injection with validate_mode enabled.
    // This causes dispatchCmd to handle $STRING, $NUMBER, etc.
    const inj_init = try allocator.create(Injection);
    inj_init.* = Injection{
        .allocator = allocator,
        .mode = 0, // triggers root init
        .validate_mode = true,
        .modify = validationModify,
        .keys = try allocator.alloc([]const u8, 0),
        .path = try allocator.alloc([]const u8, 0),
        .nodes = try allocator.alloc(JsonValue, 0),
        .dpath = try allocator.alloc([]const u8, 0),
        .errs = errs,
        .meta = meta,
    };
    if (meta == .object) {
        if (meta.object.get(S_BEXACT)) |exact| {
            inj_init.exact_mode = exact == .bool and exact.bool;
        }
    }

    // A spec that names an unknown checker validates nothing.
    const numerrs = errs.items.len;
    try checknames(allocator, spec, &[_][]const u8{}, errs, &[_][]const u8{}, false);
    if (numerrs < errs.items.len) return try clone(allocator, data orelse .null);
    return try inject(allocator, spec_clone, store_val, inj_init);
}

// Validation modify callback — runs after each injection step.
// Matches TS's makeValidation(false) behavior.
fn validationModify(allocator: Allocator, pval: JsonValue, key: []const u8, parent: JsonValue, inj: *Injection, _: JsonValue) void {
    // Get the actual data value at this path.
    const cval = getprop(allocator, inj.dparent, JsonValue{ .string = key }, .null) catch .null;
    if (cval == .null and !inj.exact_mode) return;

    const ptype = typify(pval);

    // Skip only a whole command: any other text that holds a $ is compared.
    if (pval == .string and iscommand(pval.string)) return;

    const ctype = typify(cval);

    // Type mismatch between spec and data.
    if (ptype != ctype and pval != .null) {
        inj.errs.append(invalidTypeMsg(allocator, inj.path, typename(ptype), cval) catch "type error") catch {};
        return;
    }

    if (ismap(cval)) {
        if (!ismap(pval)) return;

        // Only a spec written as {} is open, even if named keys resolved away.
        const pkeys = keysof(allocator, pval) catch return;
        if (inj.named or (pkeys == .array and pkeys.array.data.items.len > 0)) {
            // Check for $OPEN flag.
            if (pval == .object) {
                if (pval.object.get(S_BOPEN)) |ov| {
                    if (ov == .bool and ov.bool) {
                        // Open mode: copy data keys into pval so they appear
                        // in the result. Drop the $OPEN marker afterwards.
                        mergeIntoMap(pval, cval) catch {};
                        _ = pval.object.fetchOrderedRemove(S_BOPEN);
                        return;
                    }
                }
            }

            // Closed: report unexpected keys.
            const ckeys = ownkeys(allocator, tagged(inj.meta, cval), cval) catch return;
            {
                var bad = std.array_list.Managed([]const u8).init(allocator);
                for (ckeys) |ck| {
                    // Literal presence: the shape DECLARES ck even when its value
                    // is JSON null. Canonical uses `NONE === _lookup`; haskey is
                    // Group A (value-based) and would drop records with a null
                    // field from an open ($AND) select. Test object key presence.
                    const present = (pval == .object) and (pval.object.get(ck) != null);
                    if (!present) {
                        bad.append(ck) catch {};
                    }
                }
                if (bad.items.len > 0) {
                    var badmsg = std.array_list.Managed(u8).init(allocator);
                    badmsg.appendSlice("Unexpected keys at field ") catch {};
                    badmsg.appendSlice(pathifySlice(allocator, inj.path[1..]) catch "<root>") catch {};
                    badmsg.appendSlice(": ") catch {};
                    for (bad.items, 0..) |bk, bi| {
                        if (bi > 0) badmsg.appendSlice(", ") catch {};
                        badmsg.appendSlice(bk) catch {};
                    }
                    inj.errs.append(badmsg.items) catch {};
                }
            }
        } else {
            // Empty spec object {} = open. Copy data keys into pval so the
            // result map (which IS pval, since spec_clone is what inject
            // returns) sees the data.
            mergeIntoMap(pval, cval) catch {};
        }
    } else if (islist(cval)) {
        if (!islist(pval)) return;

        const plen = pval.array.data.items.len;
        if (0 < plen) {
            // Closed list, so reject items past the end of the shape.
            var bad = std.array_list.Managed([]const u8).init(allocator);
            var i = plen;
            while (i < cval.array.data.items.len) : (i += 1) {
                const bk = strkey(allocator, JsonValue{ .integer = @intCast(i) }) catch continue;
                bad.append(bk) catch {};
            }
            if (bad.items.len > 0) {
                var badmsg = std.array_list.Managed(u8).init(allocator);
                badmsg.appendSlice("Unexpected keys at field ") catch {};
                badmsg.appendSlice(pathifySlice(allocator, inj.path[1..]) catch "<root>") catch {};
                badmsg.appendSlice(": ") catch {};
                for (bad.items, 0..) |bk, bi| {
                    if (bi > 0) badmsg.appendSlice(", ") catch {};
                    badmsg.appendSlice(bk) catch {};
                }
                inj.errs.append(badmsg.items) catch {};
            }
        } else {
            // Empty spec list [] means list can be open (any items).
            for (cval.array.data.items) |item| pval.array.append(item) catch {};
        }
    } else if (!isnode(cval)) {
        if (inj.exact_mode) {
            // Exact matching for select.
            if (!deepequal(cval, pval)) {
                const pathmsg = if (1 < inj.path.len)
                    std.fmt.allocPrint(allocator, "at field {s}: ", .{pathifySlice(allocator, inj.path[1..]) catch "<root>"}) catch ""
                else
                    "";
                inj.errs.append(std.fmt.allocPrint(allocator, "Value {s}{s} should equal {s}.", .{ pathmsg, stringify(allocator, cval, null) catch "?", stringify(allocator, pval, null) catch "?" }) catch "exact match error") catch {};
            }
        } else {
            // Non-exact: copy data value into spec result.
            _ = setprop(allocator, parent, JsonValue{ .string = key }, cval) catch {};
        }
    }
}

fn validateTypeCheck(
    allocator: Allocator,
    cmd: []const u8,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
) anyerror!JsonValue {
    const t = typify(data_val);

    if (std.mem.eql(u8, cmd, "$STRING")) {
        if (0 == (@as(i64, T_string) & t)) {
            try errs.append(try invalidTypeMsg(allocator, path, S_string, data_val));
            return .null;
        }
        if (data_val == .string and data_val.string.len == 0) {
            const p = try pathifySlice(allocator, path);
            try errs.append(try std.fmt.allocPrint(allocator, "Empty string at {s}", .{p}));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$NUMBER")) {
        if (0 == (@as(i64, T_number) & t)) {
            try errs.append(try invalidTypeMsg(allocator, path, S_number, data_val));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$INTEGER")) {
        if (0 == (@as(i64, T_integer) & t)) {
            try errs.append(try invalidTypeMsg(allocator, path, S_integer, data_val));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$DECIMAL")) {
        if (0 == (@as(i64, T_decimal) & t)) {
            try errs.append(try invalidTypeMsg(allocator, path, S_decimal, data_val));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$BOOLEAN")) {
        if (0 == (@as(i64, T_boolean) & t)) {
            try errs.append(try invalidTypeMsg(allocator, path, S_boolean, data_val));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$MAP")) {
        if (0 == (@as(i64, T_map) & t)) {
            try errs.append(try invalidTypeMsg(allocator, path, S_map, data_val));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$LIST")) {
        if (0 == (@as(i64, T_list) & t)) {
            try errs.append(try invalidTypeMsg(allocator, path, S_list, data_val));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$ANY")) {
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$NULL")) {
        if (data_val != .null) {
            try errs.append(try invalidTypeMsg(allocator, path, S_null, data_val));
            return .null;
        }
        return data_val;
    }
    if (std.mem.eql(u8, cmd, "$NIL")) {
        if (data_val != .null) {
            try errs.append(try invalidTypeMsg(allocator, path, S_nil, data_val));
            return .null;
        }
        return data_val;
    }
    // Unknown command: pass through.
    return data_val;
}

fn validateExact(
    allocator: Allocator,
    spec_val: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
) anyerror!JsonValue {
    const alts = spec_val.array.data.items[1..];
    for (alts) |alt| {
        if (deepequal(alt, data_val)) return data_val;
    }
    const p = try pathifySlice(allocator, path);
    try errs.append(try std.fmt.allocPrint(allocator, "Expected exactly equal at {s}, but found {s}.", .{ p, typename(typify(data_val)) }));
    return data_val;
}

// $NOF and $ALL in a query: count the terms that match the value.
fn selectCount(
    allocator: Allocator,
    spec_val: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    counted: bool,
    meta: JsonValue,
) anyerror!JsonValue {
    const elems = spec_val.array.data.items;
    const count: ?JsonValue = if (counted and 1 < elems.len) elems[1] else null;
    const argsfrom: usize = if (counted) 2 else 1;
    const terms = elems[@min(argsfrom, elems.len)..];
    const numterms: i64 = @intCast(terms.len);

    const bounds: NofCount = if (counted) try nofcount(allocator, count, numterms) else .{ .lo = numterms, .hi = numterms, .desc = "all" };
    if (0 == numterms or null == bounds.desc) {
        try errs.append("Invalid count.");
        return data_val;
    }

    var matched: i64 = 0;
    for (terms) |term| {
        var terrs = std.array_list.Managed([]const u8).init(allocator);
        _ = try validateExactMatch(allocator, term, data_val, &terrs, path, meta);
        if (0 == terrs.items.len) matched += 1;
    }

    if (matched < bounds.lo or bounds.hi < matched) {
        try errs.append(try std.fmt.allocPrint(
            allocator,
            "Count at {s}: {d} should be {s}.",
            .{ try pathifySlice(allocator, path), matched, bounds.desc.? },
        ));
    }
    return data_val;
}

// $LEN, $RANGE and $LIKE in a query: the value matches the spec, if there is
// one, and has a length or is a number within the bound, or is a string the
// pattern finds.
fn selectBound(
    allocator: Allocator,
    spec_val: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    name: []const u8,
    meta: JsonValue,
) anyerror!JsonValue {
    const elems = spec_val.array.data.items;
    const bound: JsonValue = if (1 < elems.len) elems[1] else .null;
    const islen = std.mem.eql(u8, name, "$LEN");
    const islike = std.mem.eql(u8, name, "$LIKE");
    const like: ?[]const u8 = if (islike) likere(bound) else null;
    const likedesc: ?[]const u8 = if (like) |p| try std.fmt.allocPrint(allocator, "like /{s}/", .{p}) else null;

    const bounds: NofCount = if (islen) try lenbound(allocator, bound) else .{ .lo = 0, .hi = 0, .desc = if (islike) likedesc else try rangedesc(allocator, bound) };
    if (elems.len < 2 or 3 < elems.len or null == bounds.desc) {
        try errs.append("Invalid bound.");
        return data_val;
    }

    if (3 == elems.len) {
        var terrs = std.array_list.Managed([]const u8).init(allocator);
        _ = try validateExactMatch(allocator, elems[2], data_val, &terrs, path, meta);
        if (0 < terrs.items.len) {
            try errs.append("Spec not matched.");
            return data_val;
        }
    }

    const tbits: i64 = if (islen) T_string | T_list | T_map else if (islike) T_string else T_number;
    const len = lenof(data_val, tagged(meta, data_val));
    const inbound = if (islen) bounds.lo <= len and (-1 == bounds.hi or len <= bounds.hi) else if (islike) data_val == .string and re_test(like.?, data_val.string) else inrange(bound, data_val);

    if (0 == (tbits & typify(data_val)) or !inbound) {
        try errs.append(try std.fmt.allocPrint(
            allocator,
            "Bound at {s}: {s} should be {s}.",
            .{ try pathifySlice(allocator, path), try stringify(allocator, data_val, null), bounds.desc.? },
        ));
    }
    return data_val;
}

// $CONTAINS in a query: the number of the list's items the spec matches is
// within the count.
fn selectContains(
    allocator: Allocator,
    spec_val: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    meta: JsonValue,
) anyerror!JsonValue {
    const elems = spec_val.array.data.items;
    const items_: []const JsonValue = if (data_val == .array) data_val.array.data.items else &[_]JsonValue{};
    const numitems: i64 = @intCast(items_.len);
    const bounds: NofCount = if (3 == elems.len) try nofcount(allocator, elems[1], numitems) else .{ .lo = 0, .hi = 0, .desc = null };
    if (null == bounds.desc or data_val != .array) {
        try errs.append("Invalid count or not a list.");
        return data_val;
    }

    var matched: i64 = 0;
    for (items_, 0..) |item, iI| {
        if (decided(bounds, matched, numitems - @as(i64, @intCast(iI)))) break;
        var terrs = std.array_list.Managed([]const u8).init(allocator);
        _ = try validateExactMatch(allocator, elems[2], item, &terrs, path, meta);
        if (0 == terrs.items.len) matched += 1;
    }

    if (matched < bounds.lo or bounds.hi < matched) {
        try errs.append(try std.fmt.allocPrint(
            allocator,
            "Count at {s}: {d} should be {s}.",
            .{ try pathifySlice(allocator, path), matched, bounds.desc.? },
        ));
    }
    return data_val;
}

// $UNIQUE in a query: no two of the list's items, or of the values its map
// items hold at the key, are equal.
fn selectUnique(
    allocator: Allocator,
    spec_val: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
) anyerror!JsonValue {
    const elems = spec_val.array.data.items;
    const nargs = elems.len - 1;
    const ukey: ?[]const u8 = if (1 == nargs and elems[1] == .string and 0 < elems[1].string.len) elems[1].string else null;
    if (1 < nargs or (1 == nargs and null == ukey) or data_val != .array) {
        try errs.append("Invalid key or not a list.");
        return data_val;
    }

    var uvals = std.array_list.Managed(JsonValue).init(allocator);
    for (data_val.array.data.items) |item| {
        if (ukey) |k| {
            if (item != .object) {
                try errs.append(try std.fmt.allocPrint(allocator, "Item at {s} should be a map.", .{try pathifySlice(allocator, path)}));
                return data_val;
            }
            if (lookupLiteral(item, k)) |v| try uvals.append(v);
        } else {
            try uvals.append(item);
        }
    }

    if (null != firstdup(uvals.items)) {
        try errs.append(try std.fmt.allocPrint(allocator, "Items at {s} should be unique.", .{try pathifySlice(allocator, path)}));
    }
    return data_val;
}

// $IF in a query: the value matches then when it matches the condition, and
// else, if there is one, when it does not.
fn selectIf(
    allocator: Allocator,
    spec_val: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    meta: JsonValue,
) anyerror!JsonValue {
    const elems = spec_val.array.data.items;
    if (elems.len < 3 or 4 < elems.len) {
        try errs.append("Invalid condition.");
        return data_val;
    }

    var cerrs = std.array_list.Managed([]const u8).init(allocator);
    _ = try validateExactMatch(allocator, elems[1], data_val, &cerrs, path, meta);
    if (0 == cerrs.items.len) return try validateExactMatch(allocator, elems[2], data_val, errs, path, meta);
    if (4 == elems.len) return try validateExactMatch(allocator, elems[3], data_val, errs, path, meta);
    return data_val;
}

/// Canonical `_invalidTypeMsg`:
///
///   'Expected ' +
///   (1 < size(path) ? 'field ' + pathify(path, 1) + ' to be ' : '') +
///   needtype + ', but found ' +
///   (null != v ? typename(vt) + S_VIZ : '') + vs + '.'
///
/// Three things this port had wrong, all of them invisible while the driver
/// discarded validate's message: the needtype was emitted TWICE (once before
/// the field clause and once inside it); the path was rendered whole, so
/// every message carried the `$TOP` root element canonical drops with
/// `pathify(path, 1)`; and a null value was reported as `null: null` rather
/// than `no value`, and only at the root.
fn invalidTypeMsg(allocator: Allocator, path: []const []const u8, expected: []const u8, val: JsonValue) anyerror![]const u8 {
    var buf = std.array_list.Managed(u8).init(allocator);
    try buf.appendSlice("Expected ");
    if (1 < path.len) {
        try buf.appendSlice("field ");
        try buf.appendSlice(try pathifySlice(allocator, path[1..]));
        try buf.appendSlice(" to be ");
    }
    try buf.appendSlice(expected);
    try buf.appendSlice(", but found ");
    if (val == .null) {
        try buf.appendSlice("no value");
    } else {
        try buf.appendSlice(typename(typify(val)));
        try buf.appendSlice(S_VIZ);
        try buf.appendSlice(try stringify(allocator, val, null));
    }
    try buf.append('.');
    return buf.items;
}

fn pathifySlice(allocator: Allocator, path: []const []const u8) anyerror![]const u8 {
    if (path.len == 0) return "<root>";
    var buf = std.array_list.Managed(u8).init(allocator);
    for (path, 0..) |p, i| {
        if (i > 0) try buf.append('.');
        try buf.appendSlice(p);
    }
    return buf.items;
}

// ============================================================================
// Select — filter children matching a query.
// ============================================================================

pub fn select(allocator: Allocator, children: JsonValue, query: JsonValue) anyerror!JsonValue {
    if (!isnode(children)) return try JsonValue.makeList(allocator);

    // Normalize children: add $KEY for map/list items.
    var child_list = std.array_list.Managed(JsonValue).init(allocator);

    if (ismap(children)) {
        const pairs = try items(allocator, children);
        if (pairs == .array) {
            for (pairs.array.data.items) |pair| {
                if (pair != .array or pair.array.data.items.len < 2) continue;
                const k = pair.array.data.items[0];
                var child = pair.array.data.items[1];
                if (ismap(child)) {
                    try child.object.put("$KEY", k);
                }
                try child_list.append(child);
            }
        }
    } else if (islist(children)) {
        for (children.array.data.items, 0..) |child_raw, idx| {
            var child = child_raw;
            if (ismap(child)) {
                try child.object.put("$KEY", JsonValue{ .integer = @intCast(idx) });
            }
            try child_list.append(child);
        }
    }

    // For each child, try validating with exact matching against the query.
    const result_lr = try allocator.create(ListRef);
    result_lr.* = .{ .data = ListData.init(allocator) };

    // A query that names an unknown checker selects nothing.
    var qerrs = std.array_list.Managed([]const u8).init(allocator);
    try checknames(allocator, query, &[_][]const u8{}, &qerrs, &SELECT_NAMES, false);
    if (0 < qerrs.items.len) return JsonValue{ .array = result_lr };

    const meta = try JsonValue.makeMap(allocator);
    for (child_list.items) |child| {
        var terrs = std.array_list.Managed([]const u8).init(allocator);
        const q = try clone(allocator, query);
        try openquery(q);

        // The record whose $KEY is the tag, and no key of its own.
        try meta.object.put(S_BKEY, child);

        // Validate with exact matching.
        _ = try validateExactMatch(allocator, q, child, &terrs, &[_][]const u8{}, meta);

        if (terrs.items.len == 0) {
            try result_lr.append(child);
        }
    }

    return JsonValue{ .array = result_lr };
}

// Open every map in a select query, so a child may hold keys the query does
// not name, but leave a directive's literals as written: what $EXACT
// compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
// maps $MATCH and $DEFS hold are not specs, though their members are.
fn openquery(q: JsonValue) anyerror!void {
    switch (q) {
        .object => |obj| {
            const open: JsonValue = obj.get(S_BOPEN) orelse .null;
            if (open == .null) try obj.put(S_BOPEN, JsonValue{ .bool = true });
            var it = obj.iterator();
            while (it.next()) |kv| {
                const key = kv.key_ptr.*;
                const val = kv.value_ptr.*;
                const holder = (std.mem.eql(u8, key, "`$MATCH`") or std.mem.eql(u8, key, "`$DEFS`")) and val == .object;
                if (holder) {
                    var hit = val.object.iterator();
                    while (hit.next()) |hkv| try openquery(hkv.value_ptr.*);
                } else {
                    try openquery(val);
                }
            }
        },
        .array => |arr| {
            const elems = arr.data.items;
            const head: []const u8 = if (0 < elems.len and elems[0] == .string) elems[0].string else "";
            const exact = std.mem.eql(u8, head, S_BEXACT);
            const bounded = std.mem.eql(u8, head, "`$NOF`") or std.mem.eql(u8, head, "`$LEN`") or
                std.mem.eql(u8, head, "`$RANGE`") or std.mem.eql(u8, head, "`$CONTAINS`");
            for (elems, 0..) |elem, i| {
                if (0 == i or !(exact or (bounded and 1 == i))) try openquery(elem);
            }
        },
        else => {},
    }
}

fn validateExactMatch(
    allocator: Allocator,
    spec_val: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    meta: JsonValue,
) anyerror!JsonValue {
    // Operator handling for select queries. Operators ($AND/$OR/$NOT/$CMP)
    // are combined AND-style with the rest of the spec keys at the same
    // level — every operator must pass AND every regular key must match
    // (open-world for the non-operator slots).
    if (spec_val == .object) {
        // Run each operator that appears, accumulating errors. Count whether
        // there are any non-operator keys; if none, skip the key-by-key
        // match step (which would otherwise require data to be an object).
        var has_plain_key = false;
        var it = spec_val.object.iterator();
        while (it.next()) |kv| {
            const k = kv.key_ptr.*;
            if (std.mem.eql(u8, k, S_BOPEN)) continue;
            if (k.len > 0 and k[0] == '`') continue;
            has_plain_key = true;
            break;
        }

        if (spec_val.object.get("`$AND`")) |terms| {
            _ = try selectAnd(allocator, terms, data_val, errs, path, meta);
        }
        if (spec_val.object.get("`$OR`")) |terms| {
            _ = try selectOr(allocator, terms, data_val, errs, path, meta);
        }
        if (spec_val.object.get("`$NOT`")) |term| {
            _ = try selectNot(allocator, term, data_val, errs, path, meta);
        }
        if (spec_val.object.get("`$GT`")) |term| {
            _ = try selectCmp(allocator, "$GT", term, data_val, errs, path);
        }
        if (spec_val.object.get("`$LT`")) |term| {
            _ = try selectCmp(allocator, "$LT", term, data_val, errs, path);
        }
        if (spec_val.object.get("`$GTE`")) |term| {
            _ = try selectCmp(allocator, "$GTE", term, data_val, errs, path);
        }
        if (spec_val.object.get("`$LTE`")) |term| {
            _ = try selectCmp(allocator, "$LTE", term, data_val, errs, path);
        }
        if (spec_val.object.get("`$LIKE`")) |term| {
            _ = try selectCmp(allocator, "$LIKE", term, data_val, errs, path);
        }

        const rest = spec_val.object.get("`$REST`");
        const keyspec = spec_val.object.get("`$KEYS`");
        const matchtm = spec_val.object.get("`$MATCH`");
        const childtm = spec_val.object.get("`$CHILD`");
        const open = spec_val.object.get(S_BOPEN);
        const closed = if (open) |o| !(o == .bool and o.bool) else false;
        const keyed = keyspec != null or matchtm != null or childtm != null or closed or spec_val.object.get("`$DEFS`") != null;
        if (!has_plain_key and rest == null and !keyed) return data_val;

        if (data_val != .object) {
            try errs.append("type mismatch: expected object");
            return data_val;
        }

        // Match each non-operator spec key against data (open: extra data
        // keys are OK). Group A/B-aware: a missing key in data fails the
        // match unconditionally, even if the spec slot is null. Otherwise
        // a query like {value:null} would spuriously match objects that
        // don't have a "value" key.
        var it2 = spec_val.object.iterator();
        while (it2.next()) |kv| {
            const k = kv.key_ptr.*;
            if (std.mem.eql(u8, k, S_BOPEN)) continue;
            if (k.len > 0 and k[0] == '`') continue;

            var new_path = try allocator.alloc([]const u8, path.len + 1);
            @memcpy(new_path[0..path.len], path);
            new_path[path.len] = k;

            if (data_val.object.get(k)) |child_data| {
                _ = try validateExactMatch(allocator, kv.value_ptr.*, child_data, errs, new_path, meta);
            } else {
                const p = try pathifySlice(allocator, new_path);
                try errs.append(try std.fmt.allocPrint(
                    allocator,
                    "Missing key at {s}.",
                    .{p},
                ));
            }
        }

        const own = try ownkeys(allocator, tagged(meta, data_val), data_val);

        if (childtm) |ctm| {
            for (own) |k| {
                _ = try validateExactMatch(allocator, ctm, data_val.object.get(k).?, errs, try appendSlice(allocator, []const u8, path, k), meta);
            }
        }

        if (keyspec) |kspec| {
            for (own) |k| {
                var terrs = std.array_list.Managed([]const u8).init(allocator);
                _ = try validateExactMatch(allocator, kspec, JsonValue{ .string = k }, &terrs, path, meta);
                if (0 < terrs.items.len) {
                    try errs.append(try std.fmt.allocPrint(allocator, "Key {s} at {s} not matched.", .{ k, try pathifySlice(allocator, path) }));
                }
            }
        }

        // $MATCH checks each key the query does not name that a pattern finds.
        var found = std.array_list.Managed([]const u8).init(allocator);
        if (matchtm) |mtm| {
            if (mtm != .object) {
                try errs.append("Invalid $MATCH.");
                return data_val;
            }
            const pats = (try keysof(allocator, mtm)).array.data.items;
            for (pats) |pat| {
                if (null == likere(pat)) {
                    try errs.append("Invalid $MATCH pattern.");
                    return data_val;
                }
            }
            for (own) |k| {
                if (spec_val.object.get(k) != null) continue;
                if (try matchspec(allocator, mtm, pats, k)) |mspec| {
                    try found.append(k);
                    _ = try validateExactMatch(allocator, mspec, data_val.object.get(k).?, errs, try appendSlice(allocator, []const u8, path, k), meta);
                }
            }
        }

        // $REST checks each data key neither named nor found, and a closed
        // query refuses one.
        for (own) |k| {
            if (spec_val.object.get(k) != null or keyin(found.items, k)) continue;
            if (rest) |rspec| {
                _ = try validateExactMatch(allocator, rspec, data_val.object.get(k).?, errs, try appendSlice(allocator, []const u8, path, k), meta);
            } else if (closed) {
                try errs.append(try std.fmt.allocPrint(allocator, "Unexpected key at {s}: {s}.", .{ try pathifySlice(allocator, path), k }));
            }
        }
        return data_val;
    }

    if (spec_val == .array) {
        if (spec_val.array.data.items.len > 0) {
            const first = spec_val.array.data.items[0];
            if (first == .string) {
                if (std.mem.eql(u8, first.string, "`$EXACT`"))
                    return try validateExact(allocator, spec_val, data_val, errs, path);
                if (std.mem.eql(u8, first.string, "`$NOF`"))
                    return try selectCount(allocator, spec_val, data_val, errs, path, true, meta);
                if (std.mem.eql(u8, first.string, "`$ALL`"))
                    return try selectCount(allocator, spec_val, data_val, errs, path, false, meta);
                if (std.mem.eql(u8, first.string, "`$LEN`"))
                    return try selectBound(allocator, spec_val, data_val, errs, path, "$LEN", meta);
                if (std.mem.eql(u8, first.string, "`$RANGE`"))
                    return try selectBound(allocator, spec_val, data_val, errs, path, "$RANGE", meta);
                if (std.mem.eql(u8, first.string, "`$LIKE`"))
                    return try selectBound(allocator, spec_val, data_val, errs, path, "$LIKE", meta);
                if (std.mem.eql(u8, first.string, "`$CONTAINS`"))
                    return try selectContains(allocator, spec_val, data_val, errs, path, meta);
                if (std.mem.eql(u8, first.string, "`$UNIQUE`"))
                    return try selectUnique(allocator, spec_val, data_val, errs, path);
                if (std.mem.eql(u8, first.string, "`$IF`"))
                    return try selectIf(allocator, spec_val, data_val, errs, path, meta);
            }
        }
        // Plain array spec: compare to data element-by-element. Length and
        // every element must match (recurse via validateExactMatch). A non-
        // array data fails immediately.
        if (data_val != .array) {
            const p = try pathifySlice(allocator, path);
            try errs.append(try std.fmt.allocPrint(
                allocator,
                "Value at {s}: {s} should be a list.",
                .{ p, try stringify(allocator, data_val, null) },
            ));
            return data_val;
        }
        // Empty spec list [] means list can be open (any items).
        if (0 == spec_val.array.data.items.len) return data_val;

        // A trailing ['$REST', spec] checks each item after the named ones.
        const sitems = spec_val.array.data.items;
        if (headarg(sitems[sitems.len - 1], "`$REST`")) |rspec| {
            const ditems = data_val.array.data.items;
            const named = sitems.len - 1;
            for (0..@max(named, ditems.len)) |i| {
                const sv = if (i < named) sitems[i] else rspec;
                const dv: JsonValue = if (i < ditems.len) ditems[i] else .null;
                const key = try std.fmt.allocPrint(allocator, "{d}", .{i});
                _ = try validateExactMatch(allocator, sv, dv, errs, try appendSlice(allocator, []const u8, path, key), meta);
            }
            return data_val;
        }

        if (spec_val.array.data.items.len != data_val.array.data.items.len) {
            const p = try pathifySlice(allocator, path);
            try errs.append(try std.fmt.allocPrint(
                allocator,
                "Value at {s}: list length {d} should equal {d}.",
                .{ p, data_val.array.data.items.len, spec_val.array.data.items.len },
            ));
            return data_val;
        }
        for (spec_val.array.data.items, data_val.array.data.items, 0..) |sv, dv, i| {
            const idx_buf = try std.fmt.allocPrint(allocator, "{d}", .{i});
            var new_path = try allocator.alloc([]const u8, path.len + 1);
            @memcpy(new_path[0..path.len], path);
            new_path[path.len] = idx_buf;
            _ = try validateExactMatch(allocator, sv, dv, errs, new_path, meta);
        }
        return data_val;
    }

    if (spec_val == .string) {
        const s = spec_val.string;
        if (s.len > 2 and s[0] == '`' and s[s.len - 1] == '`') {
            const cmd = s[1 .. s.len - 1];
            if (std.mem.startsWith(u8, cmd, "$")) {
                return try validateTypeCheck(allocator, cmd, data_val, errs, path);
            }
        }
    }

    // Exact scalar match.
    if (!deepequal(spec_val, data_val)) {
        const p = try pathifySlice(allocator, path);
        try errs.append(try std.fmt.allocPrint(
            allocator,
            "Value at {s}: {s} should equal {s}.",
            .{ p, try stringify(allocator, data_val, null), try stringify(allocator, spec_val, null) },
        ));
    }
    return data_val;
}

fn selectAnd(
    allocator: Allocator,
    terms: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    meta: JsonValue,
) anyerror!JsonValue {
    if (terms != .array) return data_val;
    for (terms.array.data.items) |term| {
        var terrs = std.array_list.Managed([]const u8).init(allocator);
        _ = try validateExactMatch(allocator, term, data_val, &terrs, path, meta);
        if (terrs.items.len > 0) {
            try errs.append("AND condition failed");
            return data_val;
        }
    }
    return data_val;
}

fn selectOr(
    allocator: Allocator,
    terms: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    meta: JsonValue,
) anyerror!JsonValue {
    if (terms != .array) return data_val;
    for (terms.array.data.items) |term| {
        var terrs = std.array_list.Managed([]const u8).init(allocator);
        _ = try validateExactMatch(allocator, term, data_val, &terrs, path, meta);
        if (terrs.items.len == 0) return data_val;
    }
    try errs.append("OR: no condition matched");
    return data_val;
}

fn selectNot(
    allocator: Allocator,
    term: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
    meta: JsonValue,
) anyerror!JsonValue {
    var terrs = std.array_list.Managed([]const u8).init(allocator);
    _ = try validateExactMatch(allocator, term, data_val, &terrs, path, meta);
    if (terrs.items.len == 0) {
        try errs.append("NOT: condition should not have matched");
    }
    return data_val;
}

// std.mem.order in the order of UTF-16 code units, as JavaScript compares text:
// U+E000 to U+FFFF, which 0xEE or 0xEF leads in UTF-8, come after every other
// character.
fn jsOrder(a: []const u8, b: []const u8) std.math.Order {
    const both = @min(a.len, b.len);
    for (a[0..both], b[0..both]) |x, y| {
        if (x == y) continue;
        const left = if (0xEE == x & 0xFE) x + 0x10 else x;
        const right = if (0xEE == y & 0xFE) y + 0x10 else y;
        return std.math.order(left, right);
    }
    return std.math.order(a.len, b.len);
}

fn ordernum(order: std.math.Order) f64 {
    return switch (order) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

fn selectCmp(
    allocator: Allocator,
    op: []const u8,
    term: JsonValue,
    data_val: JsonValue,
    errs: *std.array_list.Managed([]const u8),
    path: []const []const u8,
) anyerror!JsonValue {
    _ = path;

    // Text beside text compares as text, anything else as numbers. A null bound is 0.
    var left: f64 = 0;
    var right: f64 = 0;
    if (data_val == .string and term == .string) {
        left = ordernum(jsOrder(data_val.string, term.string));
    } else if (0 != (@as(i64, T_number) & typify(data_val) & typify(term))) {
        left = ordernum(numorder(data_val, term) orelse .eq);
    } else {
        left = jsNumber(data_val);
        if (term != .null) right = jsNumber(term);
    }

    var pass = false;
    if (std.mem.eql(u8, op, "$GT")) {
        pass = left > right;
    } else if (std.mem.eql(u8, op, "$LT")) {
        pass = left < right;
    } else if (std.mem.eql(u8, op, "$GTE")) {
        pass = left >= right;
    } else if (std.mem.eql(u8, op, "$LTE")) {
        pass = left <= right;
    } else if (std.mem.eql(u8, op, "$LIKE")) {
        if (term == .string) {
            const subject = try stringify(allocator, data_val, null);
            pass = regexMatch(term.string, subject);
        }
    }

    if (!pass) {
        try errs.append(try std.fmt.allocPrint(allocator, "CMP {s} failed", .{op}));
    }
    return data_val;
}

// Regex matching via the in-tree pure-Zig Thompson NFA engine.
fn regexMatch(pattern: []const u8, subject: []const u8) bool {
    var regex = _re_engine.compile(std.heap.page_allocator, pattern) orelse return false;
    defer regex.deinit();
    return regex.isMatch(subject);
}

// ============================================================================
// Condense — a structure as a sorted symbol table and a table of shared
// nodes, each node an encoding list led by its kind.
// ============================================================================

const CONDENSE_VERSION = 1;

const CONDENSE_MAP = 0;
const CONDENSE_LIST = 1;
const CONDENSE_STR = 2;
const CONDENSE_NUM = 3;
const CONDENSE_TRUE = 4;
const CONDENSE_FALSE = 5;
const CONDENSE_NULL = 6;

pub const S_condense = "$condense";
pub const S_condsym = "sym";
pub const S_condnode = "node";
pub const S_condroot = "root";

/// The message for error.CondensedImmutable, which setprop, delprop and
/// setpath return for a condensed structure.
pub const CONDENSED_IMMUTABLE = "struct: condensed structures are immutable - expand() first, then modify the copy";

// The version must match, not merely be numeric: a future profile would
// otherwise be decoded under this one's schema.
pub fn iscondensed(val: JsonValue) bool {
    if (val != .object) return false;
    const m = val.object;
    const version = numval(m.get(S_condense) orelse .null) orelse return false;
    return CONDENSE_VERSION == version and
        islist(m.get(S_condsym) orelse .null) and
        islist(m.get(S_condnode) orelse .null) and
        null != numval(m.get(S_condroot) orelse .null);
}

// Condense any JSON-shaped node. Pure: the same input always produces a
// byte-identical result, on every port.
pub fn condense(allocator: Allocator, val: JsonValue) !JsonValue {
    // Pass one: every distinct map key and string value, once, sorted. Byte
    // order is code-point order in UTF-8.
    var all = std.array_list.Managed([]const u8).init(allocator);
    defer all.deinit();
    try condenseCollect(&all, val);
    std.mem.sort([]const u8, all.items, {}, stringLessThan);

    const sym = try JsonValue.makeList(allocator);
    for (all.items, 0..) |s, i| {
        if (0 == i or !std.mem.eql(u8, all.items[i - 1], s)) try sym.array.append(JsonValue{ .string = s });
    }

    var condenser = Condenser{
        .allocator = allocator,
        .sym = sym.array.data.items,
        .node = (try JsonValue.makeList(allocator)).array,
        .seen = (try JsonValue.makeMap(allocator)).object,
    };
    const root = try condenser.build(val);

    const out = try JsonValue.makeMap(allocator);
    try out.object.put(S_condense, JsonValue{ .integer = CONDENSE_VERSION });
    try out.object.put(S_condsym, sym);
    try out.object.put(S_condnode, JsonValue{ .array = condenser.node });
    try out.object.put(S_condroot, JsonValue{ .integer = root });
    return out;
}

fn condenseCollect(all: *std.array_list.Managed([]const u8), n: JsonValue) anyerror!void {
    switch (n) {
        .object => |m| {
            var it = m.iterator();
            while (it.next()) |kv| {
                try all.append(kv.key_ptr.*);
                try condenseCollect(all, kv.value_ptr.*);
            }
        },
        .array => |l| {
            for (l.data.items) |item| try condenseCollect(all, item);
        },
        .string => |s| try all.append(s),
        else => {},
    }
}

const Condenser = struct {
    allocator: Allocator,
    sym: []const JsonValue,
    node: *ListRef,
    seen: *MapRef,

    // Build post-order, interning on the encoding. Children are built first,
    // so identical subtrees are one node by the time a parent refers to them.
    fn build(self: *Condenser, n: JsonValue) anyerror!i64 {
        const enc = (try JsonValue.makeList(self.allocator)).array;
        switch (n) {
            .object => |m| {
                try enc.append(JsonValue{ .integer = CONDENSE_MAP });
                // keysof sorts by byte, which is code-point order in UTF-8, so the
                // key ids ascend and lookup can bisect.
                const names = try keysof(self.allocator, n);
                for (names.array.data.items) |k| {
                    try enc.append(JsonValue{ .integer = condenseBisect(self.sym, k.string) });
                    try enc.append(JsonValue{ .integer = try self.build(m.get(k.string) orelse .null) });
                }
            },
            .array => |l| {
                try enc.append(JsonValue{ .integer = CONDENSE_LIST });
                for (l.data.items) |item| {
                    try enc.append(JsonValue{ .integer = try self.build(item) });
                }
            },
            .string => |s| {
                try enc.append(JsonValue{ .integer = CONDENSE_STR });
                try enc.append(JsonValue{ .integer = condenseBisect(self.sym, s) });
            },
            .integer, .float, .number_string => {
                try enc.append(JsonValue{ .integer = CONDENSE_NUM });
                try enc.append(n);
            },
            .bool => |b| {
                const kind: i64 = if (b) CONDENSE_TRUE else CONDENSE_FALSE;
                try enc.append(JsonValue{ .integer = kind });
            },
            .null, .function => {
                try enc.append(JsonValue{ .integer = CONDENSE_NULL });
            },
        }
        return self.intern(enc);
    }

    // The kind leads every encoding, so nodes of different kinds never share
    // a key.
    fn intern(self: *Condenser, enc: *ListRef) anyerror!i64 {
        var enckey = std.array_list.Managed(u8).init(self.allocator);
        for (enc.data.items) |e| {
            var buf: [32]u8 = undefined;
            try enckey.appendSlice(condenseNumText(&buf, e));
            try enckey.append(',');
        }
        if (self.seen.get(enckey.items)) |hit| return hit.integer;
        const idx: i64 = @intCast(self.node.data.items.len);
        try self.node.append(JsonValue{ .array = enc });
        try self.seen.put(enckey.items, JsonValue{ .integer = idx });
        return idx;
    }
};

// An encoding element as interning text. A number is keyed by value, so an
// integer and a decimal with the same value share a node.
fn condenseNumText(buf: *[32]u8, e: JsonValue) []const u8 {
    return switch (e) {
        .integer => |i| std.fmt.bufPrint(buf, "{d}", .{i}) catch S_MT,
        .float => |f| blk: {
            if (f == @trunc(f) and -9.0e18 < f and f < 9.0e18) {
                break :blk std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(f))}) catch S_MT;
            }
            break :blk std.fmt.bufPrint(buf, "f{d}", .{@as(u64, @bitCast(f))}) catch S_MT;
        },
        .number_string => |s| s,
        else => S_MT,
    };
}

// Bisect the sorted symbol table for key: its id, or -1 when the string
// occurs nowhere in the structure, a fast negative answer for a key lookup.
fn condenseBisect(sym: []const JsonValue, key: []const u8) i64 {
    var lo: usize = 0;
    var hi: usize = sym.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const s = if (sym[mid] == .string) sym[mid].string else return -1;
        switch (std.mem.order(u8, s, key)) {
            .eq => return @intCast(mid),
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return -1;
}

// A kind, symbol id or node index read from an encoding, or -1 for anything
// but a non-negative integer.
fn condenseInt(v: JsonValue) i64 {
    return switch (numof(v)) {
        .integer => |i| if (0 <= i) i else -1,
        .float => |f| if (f == @trunc(f) and 0 <= f and f < 9.0e15) @as(i64, @intFromFloat(f)) else -1,
        else => -1,
    };
}

fn condenseTable(cond: JsonValue, name: []const u8) ?[]const JsonValue {
    if (cond != .object) return null;
    const t = cond.object.get(name) orelse return null;
    return if (t == .array) t.array.data.items else null;
}

fn condenseRoot(cond: JsonValue) i64 {
    if (cond != .object) return -1;
    return condenseInt(cond.object.get(S_condroot) orelse .null);
}

// The encoding of node idx, or null when there is no such node.
fn condenseEnc(cond: JsonValue, idx: i64) ?[]const JsonValue {
    const node = condenseTable(cond, S_condnode) orelse return null;
    if (0 > idx or idx >= @as(i64, @intCast(node.len))) return null;
    const enc = node[@intCast(idx)];
    return if (enc == .array) enc.array.data.items else null;
}

fn condenseKind(enc: []const JsonValue) i64 {
    return if (0 < enc.len) condenseInt(enc[0]) else -1;
}

fn condenseSymAt(sym: []const JsonValue, v: JsonValue) ?[]const u8 {
    const i = condenseInt(v);
    if (0 > i or i >= @as(i64, @intCast(sym.len))) return null;
    const s = sym[@intCast(i)];
    return if (s == .string) s.string else null;
}

// The node index of key inside node idx, or -1. Touches only this node.
fn condenseChild(cond: JsonValue, idx: i64, key: []const u8) i64 {
    const enc = condenseEnc(cond, idx) orelse return -1;
    switch (condenseKind(enc)) {
        CONDENSE_MAP => {
            const symid = condenseBisect(condenseTable(cond, S_condsym) orelse return -1, key);
            if (0 > symid) return -1;
            // Pairs live at [1,2], [3,4], ... with keys ascending: bisect the pairs.
            var lo: usize = 0;
            var hi: usize = (enc.len - 1) / 2;
            while (lo < hi) {
                const mid = lo + (hi - lo) / 2;
                const k = condenseInt(enc[1 + mid * 2]);
                if (k == symid) return condenseInt(enc[2 + mid * 2]);
                if (k < symid) lo = mid + 1 else hi = mid;
            }
            return -1;
        },
        CONDENSE_LIST => {
            const i = listIndex(JsonValue{ .string = key }) orelse return -1;
            return if (i < enc.len - 1) condenseInt(enc[1 + i]) else -1;
        },
        else => return -1,
    }
}

// Walk path parts from a starting node, returning the node index or -1.
fn condenseWalk(cond: JsonValue, idx: i64, parts: []const []const u8) i64 {
    var at = idx;
    for (parts) |part| {
        if (0 > at) return -1;
        if (0 == part.len) continue;
        at = condenseChild(cond, at, part);
    }
    return at;
}

// A path as parts: a list is its parts, a string splits on dots, and any
// other value is one part, its string form. No path is no parts. Null when a
// list part is neither a string nor a number, which names no child.
fn condenseParts(allocator: Allocator, path: JsonValue) !?[]const []const u8 {
    var parts = std.array_list.Managed([]const u8).init(allocator);
    switch (path) {
        .null => {},
        .array => |l| {
            for (l.data.items) |p| {
                const part: []const u8 = switch (p) {
                    .string => |s| s,
                    .integer, .float, .number_string => try numtext(allocator, p),
                    else => return null,
                };
                try parts.append(part);
            }
        },
        .string => |s| {
            if (0 < s.len) {
                var it = std.mem.splitScalar(u8, s, '.');
                while (it.next()) |p| try parts.append(p);
            }
        },
        else => try parts.append(try stringify(allocator, path, null)),
    }
    return parts.items;
}

// Node idx as a fresh tree, .null when there is no such node. Every
// materialisation is independent, even where the condensed form shares a node.
fn condenseMaterialise(allocator: Allocator, cond: JsonValue, idx: i64) anyerror!JsonValue {
    const node = condenseTable(cond, S_condnode) orelse return .null;
    const sym = condenseTable(cond, S_condsym) orelse &[_]JsonValue{};
    return condenseRebuild(allocator, sym, node, idx);
}

fn condenseRebuild(allocator: Allocator, sym: []const JsonValue, node: []const JsonValue, i: i64) anyerror!JsonValue {
    if (0 > i or i >= @as(i64, @intCast(node.len))) return .null;
    const encv = node[@intCast(i)];
    if (encv != .array) return .null;
    const enc = encv.array.data.items;
    switch (condenseKind(enc)) {
        CONDENSE_MAP => {
            const out = try JsonValue.makeMap(allocator);
            var j: usize = 1;
            while (j + 1 < enc.len) : (j += 2) {
                const key = condenseSymAt(sym, enc[j]) orelse continue;
                try out.object.put(key, try condenseRebuild(allocator, sym, node, condenseInt(enc[j + 1])));
            }
            return out;
        },
        CONDENSE_LIST => {
            const out = try JsonValue.makeList(allocator);
            for (enc[1..]) |e| try out.array.append(try condenseRebuild(allocator, sym, node, condenseInt(e)));
            return out;
        },
        CONDENSE_STR => {
            const s = condenseSymAt(sym, if (1 < enc.len) enc[1] else .null) orelse return .null;
            return JsonValue{ .string = s };
        },
        CONDENSE_NUM => return if (1 < enc.len) enc[1] else .null,
        CONDENSE_TRUE => return JsonValue{ .bool = true },
        CONDENSE_FALSE => return JsonValue{ .bool = false },
        else => return .null,
    }
}

// The value a condensed structure stands for. Any other value comes back as
// it is, so a caller holding either shape can call expand.
pub fn expand(allocator: Allocator, cond: JsonValue) !JsonValue {
    if (!iscondensed(cond)) return cond;
    return condenseMaterialise(allocator, cond, condenseRoot(cond));
}

// The keys of node idx, without materialising any of its values.
fn condenseKeys(allocator: Allocator, cond: JsonValue, idx: i64) !JsonValue {
    const out = try JsonValue.makeList(allocator);
    const enc = condenseEnc(cond, idx) orelse return out;
    switch (condenseKind(enc)) {
        CONDENSE_MAP => {
            const sym = condenseTable(cond, S_condsym) orelse return out;
            var j: usize = 1;
            while (j < enc.len) : (j += 2) {
                if (condenseSymAt(sym, enc[j])) |k| try out.array.append(JsonValue{ .string = k });
            }
        },
        CONDENSE_LIST => {
            for (1..enc.len) |j| {
                try out.array.append(JsonValue{ .string = try std.fmt.allocPrint(allocator, "{d}", .{j - 1}) });
            }
        },
        else => {},
    }
    return out;
}

// A cursor into a condensed structure. Reads resolve by integer index and
// touch only the nodes on the path, so the cost of a lookup follows path
// depth and result size, never total structure size.
pub const CondenseView = struct {
    allocator: Allocator,
    cond: JsonValue,
    start: i64,
    memo: *MapRef,

    // The value at path, materialised: a container comes back as an
    // independent copy.
    pub fn get(self: CondenseView, path: JsonValue) !JsonValue {
        return condenseMaterialise(self.allocator, self.cond, try self.resolve(path));
    }

    // The key names at path, with no value decoded.
    pub fn keys(self: CondenseView, path: JsonValue) !JsonValue {
        const found = try self.resolve(path);
        if (0 > found) return JsonValue.makeList(self.allocator);
        return condenseKeys(self.allocator, self.cond, found);
    }

    pub fn has(self: CondenseView, path: JsonValue) !bool {
        return 0 <= try self.resolve(path);
    }

    // A cursor at path, sharing this view's memo. Nothing is decoded.
    pub fn at(self: CondenseView, path: JsonValue) !CondenseView {
        return condenseview(self.allocator, self.cond, try self.resolve(path), self.memo);
    }

    pub fn value(self: CondenseView) !JsonValue {
        return condenseMaterialise(self.allocator, self.cond, self.start);
    }

    pub fn size(self: CondenseView) i64 {
        const enc = condenseEnc(self.cond, self.start) orelse return 0;
        return switch (condenseKind(enc)) {
            CONDENSE_MAP => @intCast((enc.len - 1) / 2),
            CONDENSE_LIST => @intCast(enc.len - 1),
            else => 0,
        };
    }

    pub fn exists(self: CondenseView) bool {
        return 0 <= self.start;
    }

    // Unlike value and get, a shared materialisation: the same container for
    // the same node from every view on the memo, so a change to it reaches
    // them all.
    pub fn ref(self: CondenseView) !JsonValue {
        const k = try std.fmt.allocPrint(self.allocator, "{d}", .{self.start});
        if (self.memo.get(k)) |hit| return hit;
        const out = try condenseMaterialise(self.allocator, self.cond, self.start);
        try self.memo.put(k, out);
        return out;
    }

    fn resolve(self: CondenseView, path: JsonValue) !i64 {
        const parts = try condenseParts(self.allocator, path) orelse return -1;
        return condenseWalk(self.cond, self.start, parts);
    }
};

// A cursor at node idx when given, else at the root of cond. Views made by at
// share memo, the cache that ref reads.
pub fn condenseview(allocator: Allocator, cond: JsonValue, idx: ?i64, memo: ?*MapRef) !CondenseView {
    const start: i64 = idx orelse (if (iscondensed(cond)) condenseRoot(cond) else -1);
    const refmemo = memo orelse (try JsonValue.makeMap(allocator)).object;
    return .{ .allocator = allocator, .cond = cond, .start = start, .memo = refmemo };
}
