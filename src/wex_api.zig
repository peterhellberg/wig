const std = @import("std");
const ast = @import("ast.zig");
const Type = ast.Type;

pub const Builtin = struct {
    name: []const u8,
    params: []const Type,
    ret: Type,
};

pub const builtins = [_]Builtin{
    .{ .name = "cls", .params = &.{.i32}, .ret = .void },
    .{ .name = "pset", .params = &.{ .i32, .i32, .i32 }, .ret = .void },
    .{ .name = "rect", .params = &.{ .i32, .i32, .i32, .i32, .i32 }, .ret = .void },
    .{ .name = "circ", .params = &.{ .i32, .i32, .i32, .i32 }, .ret = .void },
    .{ .name = "line", .params = &.{ .i32, .i32, .i32, .i32, .i32 }, .ret = .void },
    .{ .name = "tri", .params = &.{ .i32, .i32, .i32, .i32, .i32, .i32, .i32 }, .ret = .void },
    .{ .name = "blit", .params = &.{ .i32, .i32, .i32, .i32, .i32, .i32 }, .ret = .void },
    .{ .name = "pal", .params = &.{ .i32, .i32 }, .ret = .void },
    .{ .name = "text", .params = &.{ .i32, .i32, .i32, .i32 }, .ret = .void },
    .{ .name = "btn", .params = &.{.i32}, .ret = .i32 },
    .{ .name = "btnp", .params = &.{.i32}, .ret = .i32 },
    .{ .name = "mx", .params = &.{}, .ret = .i32 },
    .{ .name = "my", .params = &.{}, .ret = .i32 },
    .{ .name = "mbtn", .params = &.{.i32}, .ret = .i32 },
};

pub const builtin_consts = [_]struct { name: []const u8, value: i64 }{
    .{ .name = "WIDTH", .value = 320 },
    .{ .name = "HEIGHT", .value = 180 },
    .{ .name = "LEFT", .value = 0 },
    .{ .name = "RIGHT", .value = 1 },
    .{ .name = "UP", .value = 2 },
    .{ .name = "DOWN", .value = 3 },
    .{ .name = "Z", .value = 4 },
    .{ .name = "X", .value = 5 },
};

pub fn builtin(name: []const u8) ?*const Builtin {
    for (&builtins) |*b| {
        if (std.mem.eql(u8, b.name, name)) return b;
    }

    return null;
}

pub fn builtinConst(name: []const u8) ?i64 {
    for (builtin_consts) |c| {
        if (std.mem.eql(u8, c.name, name)) return c.value;
    }

    return null;
}

pub fn wexMember(name: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, name, "wex.")) return null;

    return name[4..];
}

test "wex lookups" {
    try std.testing.expect(builtin("pal") != null);
    try std.testing.expect(builtin("nope") == null);
    try std.testing.expectEqual(@as(?i64, 320), builtinConst("WIDTH"));
    try std.testing.expectEqualStrings("pal", wexMember("wex.pal").?);
    try std.testing.expect(wexMember("pal") == null);
}
