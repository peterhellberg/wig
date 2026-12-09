const std = @import("std");
const Allocator = std.mem.Allocator;

const SimpleOp = struct { name: []const u8, code: u8 };

const simple_ops = [_]SimpleOp{
    .{ .name = "unreachable", .code = 0x00 },
    .{ .name = "return", .code = 0x0F },
    .{ .name = "drop", .code = 0x1A },
    .{ .name = "i32.eqz", .code = 0x45 },
    .{ .name = "i32.eq", .code = 0x46 },
    .{ .name = "i32.ne", .code = 0x47 },
    .{ .name = "i32.lt_s", .code = 0x48 },
    .{ .name = "i32.gt_s", .code = 0x4A },
    .{ .name = "i32.le_s", .code = 0x4C },
    .{ .name = "i32.ge_s", .code = 0x4E },
    .{ .name = "i32.add", .code = 0x6A },
    .{ .name = "i32.sub", .code = 0x6B },
    .{ .name = "i32.mul", .code = 0x6C },
    .{ .name = "i32.div_s", .code = 0x6D },
    .{ .name = "i32.rem_s", .code = 0x6F },
};

pub fn simpleOp(name: []const u8) ?u8 {
    for (simple_ops) |op| {
        if (std.mem.eql(u8, op.name, name)) return op.code;
    }

    return null;
}

pub fn labelDepth(labels: []const ?[]const u8, name: []const u8) ?u32 {
    var depth: u32 = 0;
    var i = labels.len;

    while (i > 0) {
        i -= 1;

        if (labels[i]) |label| {
            if (std.mem.eql(u8, label, name)) return depth;
        }

        depth += 1;
    }

    return null;
}

pub fn appendU32Leb(list: *std.ArrayList(u8), alloc: Allocator, value: u32) !void {
    var v = value;

    while (true) {
        var byte: u8 = @intCast(v & 0x7F);

        v >>= 7;

        if (v != 0) byte |= 0x80;

        try list.append(alloc, byte);

        if (v == 0) break;
    }
}

pub fn appendI32Leb(list: *std.ArrayList(u8), alloc: Allocator, value: i32) !void {
    var v = value;

    while (true) {
        const byte: u8 = @intCast(@as(u32, @bitCast(v)) & 0x7F);

        v >>= 7;

        const done = (v == 0 and (byte & 0x40) == 0) or (v == -1 and (byte & 0x40) != 0);

        try list.append(alloc, if (done) byte else byte | 0x80);

        if (done) break;
    }
}

pub fn appendName(list: *std.ArrayList(u8), alloc: Allocator, name: []const u8) !void {
    try appendU32Leb(list, alloc, @intCast(name.len));
    try list.appendSlice(alloc, name);
}

pub fn appendSection(module: *std.ArrayList(u8), alloc: Allocator, id: u8, payload: []const u8) !void {
    try module.append(alloc, id);
    try appendU32Leb(module, alloc, @intCast(payload.len));
    try module.appendSlice(alloc, payload);
}

test "unsigned LEB128" {
    const alloc = std.testing.allocator;

    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(alloc);

    try appendU32Leb(&bytes, alloc, 624485);
    try std.testing.expectEqualSlices(u8, &.{ 0xE5, 0x8E, 0x26 }, bytes.items);
}

test "signed LEB128" {
    const alloc = std.testing.allocator;

    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(alloc);

    try appendI32Leb(&bytes, alloc, 64);
    try std.testing.expectEqualSlices(u8, &.{ 0xC0, 0x00 }, bytes.items);

    bytes.clearRetainingCapacity();

    try appendI32Leb(&bytes, alloc, -64);
    try std.testing.expectEqualSlices(u8, &.{0x40}, bytes.items);

    bytes.clearRetainingCapacity();

    try appendI32Leb(&bytes, alloc, -1);
    try std.testing.expectEqualSlices(u8, &.{0x7F}, bytes.items);
}

test "label depth" {
    const labels = [_]?[]const u8{ "outer", null, "inner" };

    try std.testing.expectEqual(@as(?u32, 0), labelDepth(&labels, "inner"));
    try std.testing.expectEqual(@as(?u32, 2), labelDepth(&labels, "outer"));
    try std.testing.expectEqual(@as(?u32, null), labelDepth(&labels, "missing"));
}
