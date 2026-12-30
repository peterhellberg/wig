const std = @import("std");
const Allocator = std.mem.Allocator;

pub const TokenKind = enum { ident, int, string, sym, eof };

pub const Token = struct {
    kind: TokenKind,
    text: []const u8,
    value: i64 = 0,
    str: []const u8 = "",
    line: u32,
    col: u32,
};

pub const Ctx = struct {
    alloc: Allocator,
    path: []const u8,
    quiet: bool = false,

    pub fn fail(self: *Ctx, tok: ?Token, comptime fmt: []const u8, args: anytype) error{Compile} {
        const msg: []const u8 = std.fmt.allocPrint(self.alloc, fmt, args) catch "out of memory";

        if (!self.quiet) {
            if (tok) |t| {
                std.debug.print("{s}:{d}:{d}: error: {s}\n", .{ self.path, t.line, t.col, msg });
            } else {
                std.debug.print("{s}: error: {s}\n", .{ self.path, msg });
            }
        }

        return error.Compile;
    }
};
