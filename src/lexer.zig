const std = @import("std");
const common = @import("common.zig");
const Ctx = common.Ctx;
const Token = common.Token;

const symbols2 = [_][]const u8{ "==", "!=", "<=", ">=", "&&", "||", "+=", "-=", "*=", "/=" };
const symbols1 = "(){}[]:;,=+-*/%<>!.";

pub const Lexer = struct {
    ctx: *Ctx,
    src: []const u8,
    i: usize = 0,
    line: u32 = 1,
    col: u32 = 1,

    pub fn tokenize(self: *Lexer) ![]Token {
        var list: std.ArrayList(Token) = .empty;

        while (self.i < self.src.len) {
            if (try self.next()) |tok| {
                try list.append(self.ctx.alloc, tok);
            }
        }

        try list.append(self.ctx.alloc, .{
            .kind = .eof,
            .text = "",
            .line = self.line,
            .col = self.col,
        });

        return list.toOwnedSlice(self.ctx.alloc);
    }

    pub fn next(self: *Lexer) !?Token {
        while (self.i < self.src.len) {
            const c = self.src[self.i];

            if (c == ' ' or c == '\t' or c == '\r') {
                self.i += 1;
                self.col += 1;

                continue;
            }

            if (c == '\n') {
                self.i += 1;
                self.line += 1;
                self.col = 1;

                continue;
            }

            if (c == '/' and self.i + 1 < self.src.len and self.src[self.i + 1] == '/') {
                const start = self.i;

                while (self.i < self.src.len and self.src[self.i] != '\n') self.i += 1;

                self.col += @intCast(self.i - start);

                continue;
            }

            const start_line = self.line;
            const start_col = self.col;

            if (std.ascii.isDigit(c)) {
                var j = self.i;
                var base: u8 = 10;

                if (c == '0' and j + 1 < self.src.len and (self.src[j + 1] == 'x' or self.src[j + 1] == 'X')) {
                    base = 16;
                    j += 2;
                }

                var value: i64 = 0;
                var digits: usize = 0;

                while (j < self.src.len) {
                    const d = self.src[j];

                    if (d == '_') {
                        j += 1;

                        continue;
                    }

                    const digit: ?u8 = if (base == 16)
                        hexVal(d)
                    else if (d >= '0' and d <= '9')
                        d - '0'
                    else
                        null;

                    if (digit == null) break;

                    const mul, const mul_overflow = @mulWithOverflow(value, @as(i64, base));

                    if (mul_overflow != 0) {
                        return self.ctx.fail(.{ .kind = .int, .text = "", .line = start_line, .col = start_col }, "integer literal is too large", .{});
                    }

                    const sum, const add_overflow = @addWithOverflow(mul, @as(i64, digit.?));

                    if (add_overflow != 0) {
                        return self.ctx.fail(.{ .kind = .int, .text = "", .line = start_line, .col = start_col }, "integer literal is too large", .{});
                    }

                    value = sum;
                    digits += 1;
                    j += 1;
                }

                if (digits == 0) return self.ctx.fail(.{ .kind = .int, .text = "", .line = start_line, .col = start_col }, "bad integer literal", .{});

                const text = self.src[self.i..j];

                self.col += @intCast(j - self.i);
                self.i = j;

                return Token{ .kind = .int, .text = text, .value = value, .line = start_line, .col = start_col };
            }

            if (std.ascii.isAlphabetic(c) or c == '_') {
                var j = self.i + 1;

                while (j < self.src.len and (std.ascii.isAlphanumeric(self.src[j]) or self.src[j] == '_')) j += 1;

                const text = self.src[self.i..j];

                self.col += @intCast(j - self.i);
                self.i = j;

                return Token{ .kind = .ident, .text = text, .line = start_line, .col = start_col };
            }

            if (c == '"') {
                const data = try self.decodeString(start_line, start_col);

                return Token{ .kind = .string, .text = "", .str = data, .line = start_line, .col = start_col };
            }

            if (self.i + 1 < self.src.len) {
                const two = self.src[self.i .. self.i + 2];

                for (symbols2) |sym| {
                    if (std.mem.eql(u8, two, sym)) {
                        self.i += 2;
                        self.col += 2;

                        return Token{ .kind = .sym, .text = sym, .line = start_line, .col = start_col };
                    }
                }
            }

            if (std.mem.indexOfScalar(u8, symbols1, c) != null) {
                self.i += 1;
                self.col += 1;

                return Token{ .kind = .sym, .text = self.src[self.i - 1 .. self.i], .line = start_line, .col = start_col };
            }

            return self.ctx.fail(.{ .kind = .sym, .text = "", .line = start_line, .col = start_col }, "unexpected character {c}", .{c});
        }

        return null;
    }

    pub fn decodeString(self: *Lexer, start_line: u32, start_col: u32) ![]const u8 {
        var buf: std.ArrayList(u8) = .empty;

        self.i += 1;
        self.col += 1;

        while (self.i < self.src.len) {
            const c = self.src[self.i];

            if (c == '"') {
                self.i += 1;
                self.col += 1;

                return buf.toOwnedSlice(self.ctx.alloc);
            }

            if (c == '\n') break;

            if (c == '\\') {
                self.i += 1;
                self.col += 1;

                if (self.i >= self.src.len) break;

                const e = self.src[self.i];

                switch (e) {
                    'n' => try buf.append(self.ctx.alloc, 10),
                    't' => try buf.append(self.ctx.alloc, 9),
                    'r' => try buf.append(self.ctx.alloc, 13),
                    '0' => try buf.append(self.ctx.alloc, 0),
                    '\\' => try buf.append(self.ctx.alloc, 92),
                    '"' => try buf.append(self.ctx.alloc, 34),
                    'x' => {
                        if (self.i + 2 >= self.src.len) {
                            return self.ctx.fail(.{ .kind = .string, .text = "", .line = start_line, .col = start_col }, "expected two hex digits after \\x", .{});
                        }

                        const hi = hexVal(self.src[self.i + 1]) orelse
                            return self.ctx.fail(.{ .kind = .string, .text = "", .line = start_line, .col = start_col }, "expected two hex digits after \\x", .{});
                        const lo = hexVal(self.src[self.i + 2]) orelse
                            return self.ctx.fail(.{ .kind = .string, .text = "", .line = start_line, .col = start_col }, "expected two hex digits after \\x", .{});

                        try buf.append(self.ctx.alloc, hi * 16 + lo);

                        self.i += 3;
                        self.col += 3;

                        continue;
                    },
                    else => return self.ctx.fail(.{ .kind = .string, .text = "", .line = start_line, .col = start_col }, "unknown escape \\{c}", .{e}),
                }

                self.i += 1;
                self.col += 1;

                continue;
            }

            try buf.append(self.ctx.alloc, c);

            self.i += 1;
            self.col += 1;
        }

        return self.ctx.fail(.{ .kind = .string, .text = "", .line = start_line, .col = start_col }, "unterminated string", .{});
    }
};

fn hexVal(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

test "rejects invalid hex escapes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ctx = Ctx{ .alloc = arena.allocator(), .path = "test.wig", .quiet = true };
    var lex = Lexer{ .ctx = &ctx, .src = "\"\\x4Z\"" };

    try std.testing.expectError(error.Compile, lex.tokenize());
}

test "line comments advance the column" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ctx = Ctx{ .alloc = arena.allocator(), .path = "test.wig", .quiet = true };
    var lex = Lexer{ .ctx = &ctx, .src = "x // comment" };

    const toks = try lex.tokenize();

    try std.testing.expectEqual(@as(u32, 1), toks[0].line);
    try std.testing.expectEqual(@as(u32, 1), toks[0].col);
    try std.testing.expect(toks[1].kind == .eof);
    try std.testing.expectEqual(@as(u32, 13), toks[1].col);
}

test "tokenizes comments, numbers, symbols and strings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const alloc = arena.allocator();

    var ctx = Ctx{ .alloc = alloc, .path = "test.wig" };
    var lex = Lexer{
        .ctx = &ctx,
        .src = "// comment\n0xFF 1_000 wex.pal += != \"A\\nB\\x43\"",
    };

    const toks = try lex.tokenize();

    try std.testing.expectEqual(@as(i64, 255), toks[0].value);
    try std.testing.expectEqual(@as(i64, 1000), toks[1].value);
    try std.testing.expectEqualStrings("wex", toks[2].text);
    try std.testing.expectEqualStrings(".", toks[3].text);
    try std.testing.expectEqualStrings("pal", toks[4].text);
    try std.testing.expectEqualStrings("+=", toks[5].text);
    try std.testing.expectEqualStrings("!=", toks[6].text);
    try std.testing.expectEqualStrings("A\nBC", toks[7].str);
    try std.testing.expect(toks[8].kind == .eof);
}

test "decodes string escapes and integer bases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ctx = Ctx{ .alloc = arena.allocator(), .path = "test.wig" };
    var lex = Lexer{
        .ctx = &ctx,
        .src =
        \\"\t\r\0\\\"" 1_2 0xdead_BEEF 0XfF "é"
        ,
    };

    const toks = try lex.tokenize();

    try std.testing.expectEqualSlices(u8, &.{ '\t', '\r', 0, '\\', '"' }, toks[0].str);
    try std.testing.expectEqual(@as(i64, 12), toks[1].value);
    try std.testing.expectEqual(@as(i64, 0xdeadbeef), toks[2].value);
    try std.testing.expectEqual(@as(i64, 255), toks[3].value);
    try std.testing.expectEqualSlices(u8, &.{ 0xC3, 0xA9 }, toks[4].str);
    try std.testing.expect(toks[5].kind == .eof);
}

test "rejects malformed literals and strings" {
    const cases = [_][]const u8{
        "0x",
        "0x_",
        "0xG",
        "99999999999999999999",
        "0xFFFFFFFFFFFFFFFFF",
        "\"\\q\"",
        "\"\\x4\"",
        "\"unterminated",
        "\"a\nb\"",
        "é",
    };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    for (cases) |src| {
        var ctx = Ctx{ .alloc = arena.allocator(), .path = "test.wig", .quiet = true };
        var lex = Lexer{ .ctx = &ctx, .src = src };

        try std.testing.expectError(error.Compile, lex.tokenize());
    }
}
