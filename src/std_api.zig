const std = @import("std");
const ast = @import("ast.zig");
const Type = ast.Type;

pub const Builtin = struct {
    name: []const u8,
    params: []const Type,
    ret: Type,
};

// Compiler-provided helpers. Unlike wex, these are not host imports: the
// compiler expands them into plain wasm instructions.
pub const builtins = [_]Builtin{
    .{ .name = "abs", .params = &.{.i32}, .ret = .i32 },
    .{ .name = "min", .params = &.{ .i32, .i32 }, .ret = .i32 },
    .{ .name = "max", .params = &.{ .i32, .i32 }, .ret = .i32 },
    .{ .name = "clamp", .params = &.{ .i32, .i32, .i32 }, .ret = .i32 },
    .{ .name = "mod", .params = &.{ .i32, .i32 }, .ret = .i32 },
    .{ .name = "digits", .params = &.{.i32}, .ret = .i32 },
    .{ .name = "digit", .params = &.{ .i32, .i32 }, .ret = .i32 },
};

pub fn builtin(name: []const u8) ?*const Builtin {
    for (&builtins) |*b| {
        if (std.mem.eql(u8, b.name, name)) return b;
    }

    return null;
}

pub fn stdMember(name: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, name, "std.")) return null;

    return name[4..];
}

test "std lookups" {
    try std.testing.expect(builtin("clamp") != null);
    try std.testing.expect(builtin("nope") == null);
    try std.testing.expectEqualStrings("min", stdMember("std.min").?);
    try std.testing.expect(stdMember("wex.min") == null);
}
