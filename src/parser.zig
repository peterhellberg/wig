const std = @import("std");
const common = @import("common.zig");
const ast = @import("ast.zig");
const Ctx = common.Ctx;
const Token = common.Token;

const Type = ast.Type;
const UnOp = ast.UnOp;
const BinOp = ast.BinOp;
const AssignOp = ast.AssignOp;
const Expr = ast.Expr;
const Block = ast.Block;
const Stmt = ast.Stmt;
const Param = ast.Param;
const FuncDecl = ast.FuncDecl;
const Item = ast.Item;
const Program = ast.Program;

// ---------------------------------------------------------------------------
// Parser
// ---------------------------------------------------------------------------

const reserved = [_][]const u8{
    "const",  "var",   "fn",       "export", "extern", "if",  "else", "while",
    "return", "break", "continue", "true",   "false",  "and", "or",   "not",
    "wex",    "std",   "struct",
};

fn isReserved(text: []const u8) bool {
    for (reserved) |word| {
        if (std.mem.eql(u8, text, word)) return true;
    }

    return false;
}

fn isTypeName(text: []const u8) bool {
    return std.mem.eql(u8, text, "i32") or std.mem.eql(u8, text, "u32") or
        std.mem.eql(u8, text, "bool") or std.mem.eql(u8, text, "void");
}

const Error = error{ Compile, OutOfMemory };

pub const Parser = struct {
    ctx: *Ctx,
    toks: []Token,
    i: usize = 0,

    pub fn peek(self: *Parser, n: usize) Token {
        const idx = self.i + n;

        return if (idx < self.toks.len) self.toks[idx] else self.toks[self.toks.len - 1];
    }

    pub fn at(self: *Parser, text: []const u8) bool {
        return std.mem.eql(u8, self.peek(0).text, text);
    }

    pub fn accept(self: *Parser, text: []const u8) bool {
        if (self.at(text)) {
            self.i += 1;

            return true;
        }

        return false;
    }

    pub fn expect(self: *Parser, text: []const u8) !Token {
        const tok = self.peek(0);

        if (!std.mem.eql(u8, tok.text, text)) {
            return self.ctx.fail(tok, "expected '{s}', got '{s}'", .{ text, tok.text });
        }

        self.i += 1;

        return tok;
    }

    pub fn expectIdent(self: *Parser) ![]const u8 {
        const tok = self.peek(0);

        if (tok.kind != .ident or isReserved(tok.text)) {
            return self.ctx.fail(tok, "expected an identifier", .{});
        }

        self.i += 1;

        return tok.text;
    }

    pub fn parseType(self: *Parser) !Type {
        const tok = self.peek(0);

        if (tok.kind != .ident or !isTypeName(tok.text)) {
            return self.ctx.fail(tok, "expected a type (i32, u32, bool or void)", .{});
        }

        self.i += 1;

        return if (std.mem.eql(u8, tok.text, "void")) .void else .i32;
    }

    pub fn mkExpr(self: *Parser, expr: Expr) !*Expr {
        const p = try self.ctx.alloc.create(Expr);

        p.* = expr;

        return p;
    }

    pub fn mkStmt(self: *Parser, stmt: Stmt) !*Stmt {
        const p = try self.ctx.alloc.create(Stmt);

        p.* = stmt;

        return p;
    }

    pub fn parseProgram(self: *Parser) !Program {
        var items: std.ArrayList(Item) = .empty;

        while (self.peek(0).kind != .eof) {
            if (self.accept("const")) {
                const name = try self.expectIdent();

                var typed = false;

                if (self.accept(":")) {
                    _ = try self.parseType();
                    typed = true;
                }

                _ = try self.expect("=");

                if (!typed and self.accept("struct")) {
                    _ = try self.expect("{");

                    var fields: std.ArrayList(ast.StructField) = .empty;

                    while (!self.at("}")) {
                        const fname = try self.expectIdent();

                        _ = try self.expect(":");

                        const ftype = try self.parseType();

                        if (ftype == .void) {
                            return self.ctx.fail(self.peek(0), "struct field cannot be void", .{});
                        }

                        try fields.append(self.ctx.alloc, .{ .name = fname, .typ = ftype });

                        if (!self.accept(",")) break;
                    }

                    _ = try self.expect("}");
                    _ = try self.expect(";");
                    try items.append(self.ctx.alloc, .{ .struct_decl = .{ .name = name, .fields = try fields.toOwnedSlice(self.ctx.alloc) } });
                } else {
                    const expr = try self.parseExpr();

                    _ = try self.expect(";");
                    try items.append(self.ctx.alloc, .{ .const_decl = .{ .name = name, .expr = expr } });
                }
            } else if (self.accept("var")) {
                const name = try self.expectIdent();

                var array_len: ?*Expr = null;
                var elem: []const u8 = "i32";

                if (self.accept(":")) {
                    if (self.accept("[")) {
                        array_len = try self.parseExpr();

                        _ = try self.expect("]");
                    }

                    const tok = self.peek(0);

                    if (tok.kind != .ident) {
                        return self.ctx.fail(tok, "expected a type", .{});
                    }

                    if (isTypeName(tok.text)) {
                        const typ = try self.parseType();

                        if (typ == .void and array_len != null) {
                            return self.ctx.fail(tok, "array element type cannot be void", .{});
                        }
                    } else if (isReserved(tok.text)) {
                        return self.ctx.fail(tok, "expected a type", .{});
                    } else {
                        elem = try self.expectIdent();
                    }
                }

                var init: ?*Expr = null;

                if (self.accept("=")) init = try self.parseExpr();

                _ = try self.expect(";");
                try items.append(self.ctx.alloc, .{ .global = .{ .name = name, .init = init, .array_len = array_len, .elem = elem } });
            } else if (self.accept("export")) {
                _ = try self.expect("fn");
                try items.append(self.ctx.alloc, .{ .func = try self.parseFn(true, false, "env") });
            } else if (self.accept("extern")) {
                var import_module: []const u8 = "env";

                if (self.peek(0).kind == .string) {
                    import_module = self.peek(0).str;
                    self.i += 1;
                }

                _ = try self.expect("fn");
                try items.append(self.ctx.alloc, .{ .func = try self.parseFn(false, true, import_module) });
            } else if (self.accept("fn")) {
                try items.append(self.ctx.alloc, .{ .func = try self.parseFn(false, false, "env") });
            } else {
                const tok = self.peek(0);

                return self.ctx.fail(tok, "unexpected top-level token '{s}'", .{tok.text});
            }
        }

        return items.toOwnedSlice(self.ctx.alloc);
    }

    pub fn parseFn(self: *Parser, export_: bool, extern_: bool, import_module: []const u8) !FuncDecl {
        const name = try self.expectIdent();

        _ = try self.expect("(");

        var params: std.ArrayList(Param) = .empty;

        while (!self.at(")")) {
            const pname = try self.expectIdent();

            _ = try self.expect(":");

            const ptype = try self.parseType();

            if (ptype == .void) return self.ctx.fail(self.peek(0), "parameter cannot be void", .{});

            try params.append(self.ctx.alloc, .{ .name = pname, .typ = ptype });

            if (!self.accept(",")) break;
        }

        _ = try self.expect(")");

        var ret: Type = .void;

        if (self.accept(":")) {
            ret = try self.parseType();
        } else if (self.peek(0).kind == .ident and isTypeName(self.peek(0).text)) {
            ret = try self.parseType();
        }

        if (extern_) {
            _ = try self.expect(";");

            return .{ .name = name, .params = try params.toOwnedSlice(self.ctx.alloc), .ret = ret, .body = null, .exported = export_, .extern_ = true, .import_module = import_module };
        }

        const body = try self.parseBlock();

        return .{ .name = name, .params = try params.toOwnedSlice(self.ctx.alloc), .ret = ret, .body = body, .exported = export_, .extern_ = false };
    }

    pub fn parseBlock(self: *Parser) !Block {
        _ = try self.expect("{");

        var stmts: std.ArrayList(*Stmt) = .empty;

        while (!self.at("}")) {
            if (self.peek(0).kind == .eof) return self.ctx.fail(self.peek(0), "unterminated block", .{});

            try stmts.append(self.ctx.alloc, try self.parseStmt());
        }

        _ = try self.expect("}");

        return stmts.toOwnedSlice(self.ctx.alloc);
    }

    pub fn parseStmt(self: *Parser) Error!*Stmt {
        if (self.accept("var")) {
            const name = try self.expectIdent();

            if (self.accept(":")) {
                if (self.at("[")) {
                    return self.ctx.fail(self.peek(0), "array locals are not supported yet", .{});
                }

                _ = try self.parseType();
            }

            var init: ?*Expr = null;

            if (self.accept("=")) init = try self.parseExpr();

            _ = try self.expect(";");

            return self.mkStmt(.{ .var_decl = .{ .name = name, .init = init } });
        }

        if (self.accept("if")) {
            const cond = try self.parseExpr();
            const then_block = try self.parseBlock();

            var else_stmt: ?*Stmt = null;

            if (self.accept("else")) {
                if (self.at("if")) {
                    else_stmt = try self.parseStmt();
                } else {
                    else_stmt = try self.mkStmt(.{ .block = try self.parseBlock() });
                }
            }

            return self.mkStmt(.{ .if_ = .{ .cond = cond, .then_block = then_block, .else_stmt = else_stmt } });
        }

        if (self.accept("while")) {
            const cond = try self.parseExpr();

            return self.mkStmt(.{ .while_ = .{ .cond = cond, .body = try self.parseBlock() } });
        }

        if (self.accept("return")) {
            var value: ?*Expr = null;

            if (!self.at(";")) value = try self.parseExpr();

            _ = try self.expect(";");

            return self.mkStmt(.{ .return_ = value });
        }

        if (self.accept("break")) {
            _ = try self.expect(";");

            return self.mkStmt(.break_);
        }

        if (self.accept("continue")) {
            _ = try self.expect(";");

            return self.mkStmt(.continue_);
        }

        if (self.at("{")) {
            return self.mkStmt(.{ .block = try self.parseBlock() });
        }

        if (self.accept(";")) {
            return self.mkStmt(.nop);
        }

        if (self.accessAssignAhead()) {
            const base = try self.expectIdent();

            var index: ?*Expr = null;
            var field: ?[]const u8 = null;

            if (self.accept("[")) {
                index = try self.parseExpr();

                _ = try self.expect("]");
            }

            if (self.accept(".")) field = try self.expectIdent();

            const op = assignOp(self.peek(0).text).?;

            self.i += 1;

            const value = try self.parseExpr();

            _ = try self.expect(";");

            return self.mkStmt(.{ .assign = .{ .target = .{ .base = base, .index = index, .field = field }, .op = op, .value = value } });
        }

        const expr = try self.parseExpr();

        _ = try self.expect(";");

        return self.mkStmt(.{ .expr = expr });
    }

    // Distinguish `a[i].x = v` from an expression statement like `a[i] + 1;`
    // without consuming the access chain.
    fn accessAssignAhead(self: *Parser) bool {
        if (self.peek(0).kind != .ident or isReserved(self.peek(0).text)) return false;

        var j: usize = 1;

        if (std.mem.eql(u8, self.peek(j).text, "[")) {
            var depth: i32 = 0;

            while (true) : (j += 1) {
                const tok = self.peek(j);

                if (tok.kind == .eof) return false;

                if (std.mem.eql(u8, tok.text, "[")) depth += 1;

                if (std.mem.eql(u8, tok.text, "]")) {
                    depth -= 1;

                    if (depth == 0) {
                        j += 1;

                        break;
                    }
                }
            }
        }

        if (std.mem.eql(u8, self.peek(j).text, ".")) {
            if (self.peek(j + 1).kind != .ident) return false;

            j += 2;
        }

        return assignOp(self.peek(j).text) != null;
    }

    pub fn parseExpr(self: *Parser) Error!*Expr {
        return self.parseOr();
    }

    pub fn parseOr(self: *Parser) !*Expr {
        var left = try self.parseAnd();

        while (self.at("or") or self.at("||")) {
            self.i += 1;
            left = try self.mkExpr(.{ .binary = .{ .op = .or_, .left = left, .right = try self.parseAnd() } });
        }

        return left;
    }

    pub fn parseAnd(self: *Parser) !*Expr {
        var left = try self.parseEquality();

        while (self.at("and") or self.at("&&")) {
            self.i += 1;
            left = try self.mkExpr(.{ .binary = .{ .op = .and_, .left = left, .right = try self.parseEquality() } });
        }

        return left;
    }

    pub fn parseEquality(self: *Parser) !*Expr {
        var left = try self.parseComparison();

        while (self.at("==") or self.at("!=")) {
            const op: BinOp = if (self.at("==")) .eq else .ne;

            self.i += 1;
            left = try self.mkExpr(.{ .binary = .{ .op = op, .left = left, .right = try self.parseComparison() } });
        }

        return left;
    }

    pub fn parseComparison(self: *Parser) !*Expr {
        var left = try self.parseAdditive();

        while (self.at("<") or self.at("<=") or self.at(">") or self.at(">=")) {
            const op: BinOp = if (self.at("<")) .lt else if (self.at("<=")) .le else if (self.at(">")) .gt else .ge;

            self.i += 1;
            left = try self.mkExpr(.{ .binary = .{ .op = op, .left = left, .right = try self.parseAdditive() } });
        }

        return left;
    }

    pub fn parseAdditive(self: *Parser) !*Expr {
        var left = try self.parseMultiplicative();

        while (self.at("+") or self.at("-")) {
            const op: BinOp = if (self.at("+")) .add else .sub;

            self.i += 1;
            left = try self.mkExpr(.{ .binary = .{ .op = op, .left = left, .right = try self.parseMultiplicative() } });
        }

        return left;
    }

    pub fn parseMultiplicative(self: *Parser) !*Expr {
        var left = try self.parseUnary();

        while (self.at("*") or self.at("/") or self.at("%")) {
            const op: BinOp = if (self.at("*")) .mul else if (self.at("/")) .div else .mod;

            self.i += 1;
            left = try self.mkExpr(.{ .binary = .{ .op = op, .left = left, .right = try self.parseUnary() } });
        }

        return left;
    }

    pub fn parseUnary(self: *Parser) !*Expr {
        if (self.at("-") or self.at("!") or self.at("not")) {
            const op: UnOp = if (self.at("-")) .neg else .not;

            self.i += 1;

            return self.mkExpr(.{ .unary = .{ .op = op, .expr = try self.parseUnary() } });
        }

        return self.parsePrimary();
    }

    pub fn parsePrimary(self: *Parser) !*Expr {
        const tok = self.peek(0);

        if (tok.kind == .int) {
            self.i += 1;

            return self.mkExpr(.{ .int = tok.value });
        }

        if (tok.kind == .string) {
            self.i += 1;

            return self.mkExpr(.{ .str = tok.str });
        }

        if (self.at(".") and std.mem.eql(u8, self.peek(1).text, "{")) {
            self.i += 2;

            if (self.at(".") and self.peek(1).kind == .ident and std.mem.eql(u8, self.peek(2).text, "=")) {
                var fields: std.ArrayList(ast.FieldInit) = .empty;

                while (!self.at("}")) {
                    _ = try self.expect(".");

                    const fname = try self.expectIdent();

                    _ = try self.expect("=");

                    const value = try self.parseExpr();

                    try fields.append(self.ctx.alloc, .{ .name = fname, .value = value });

                    if (!self.accept(",")) break;
                }

                _ = try self.expect("}");

                return self.mkExpr(.{ .struct_init = try fields.toOwnedSlice(self.ctx.alloc) });
            }

            var items: std.ArrayList(*Expr) = .empty;

            if (!self.at("}")) {
                while (true) {
                    try items.append(self.ctx.alloc, try self.parseExpr());

                    if (!self.accept(",")) break;

                    if (self.at("}")) break;
                }
            }

            _ = try self.expect("}");

            return self.mkExpr(.{ .bytes = try items.toOwnedSlice(self.ctx.alloc) });
        }

        if (std.mem.eql(u8, tok.text, "true")) {
            self.i += 1;

            return self.mkExpr(.{ .int = 1 });
        }

        if (std.mem.eql(u8, tok.text, "false")) {
            self.i += 1;

            return self.mkExpr(.{ .int = 0 });
        }

        if (tok.kind == .ident and (std.mem.eql(u8, tok.text, "wex") or std.mem.eql(u8, tok.text, "std"))) {
            const namespace = tok.text;

            self.i += 1;
            _ = try self.expect(".");

            const member = try self.expectIdent();
            const name = try std.fmt.allocPrint(self.ctx.alloc, "{s}.{s}", .{ namespace, member });

            if (self.accept("(")) {
                var args: std.ArrayList(*Expr) = .empty;

                while (!self.at(")")) {
                    try args.append(self.ctx.alloc, try self.parseExpr());

                    if (!self.accept(",")) break;
                }

                _ = try self.expect(")");

                return self.mkExpr(.{ .call = .{ .name = name, .args = try args.toOwnedSlice(self.ctx.alloc) } });
            }

            return self.mkExpr(.{ .ident = name });
        }

        if (tok.kind == .ident and !isReserved(tok.text)) {
            const name = try self.expectIdent();

            if (self.accept("(")) {
                var args: std.ArrayList(*Expr) = .empty;

                while (!self.at(")")) {
                    try args.append(self.ctx.alloc, try self.parseExpr());

                    if (!self.accept(",")) break;
                }

                _ = try self.expect(")");

                return self.mkExpr(.{ .call = .{ .name = name, .args = try args.toOwnedSlice(self.ctx.alloc) } });
            }

            var expr = try self.mkExpr(.{ .ident = name });

            if (self.accept("[")) {
                const index = try self.parseExpr();

                _ = try self.expect("]");

                expr = try self.mkExpr(.{ .index = .{ .base = name, .index = index } });
            }

            if (self.accept(".")) {
                const field = try self.expectIdent();

                expr = try self.mkExpr(.{ .field = .{ .base = expr, .name = field } });
            }

            return expr;
        }

        if (self.accept("(")) {
            const expr = try self.parseExpr();

            _ = try self.expect(")");

            return expr;
        }

        return self.ctx.fail(tok, "expected an expression, got '{s}'", .{tok.text});
    }
};

pub fn assignOp(text: []const u8) ?AssignOp {
    if (std.mem.eql(u8, text, "=")) return .set;

    if (std.mem.eql(u8, text, "+=")) return .add;

    if (std.mem.eql(u8, text, "-=")) return .sub;

    if (std.mem.eql(u8, text, "*=")) return .mul;

    if (std.mem.eql(u8, text, "/=")) return .div;

    return null;
}

test "parses precedence and trailing commas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const alloc = arena.allocator();

    var ctx = Ctx{ .alloc = alloc, .path = "test.wig" };

    const lexer = @import("lexer.zig");

    var lex = lexer.Lexer{
        .ctx = &ctx,
        .src =
        \\fn f() i32 { return 1 + 2 * 3; }
        \\export fn g() void { wex.blit(.{ 1, 2, }, 0, 0, 1, 1, 0); }
        ,
    };

    const toks = try lex.tokenize();

    var parser = Parser{ .ctx = &ctx, .toks = toks };

    const program = try parser.parseProgram();

    try std.testing.expectEqual(@as(usize, 2), program.len);

    const body = program[0].func.body.?;
    const ret = body[0].return_.?;

    switch (ret.*) {
        .binary => |b| {
            try std.testing.expectEqual(BinOp.add, b.op);

            switch (b.right.*) {
                .binary => |r| try std.testing.expectEqual(BinOp.mul, r.op),
                else => return error.TestUnexpectedResult,
            }
        },
        else => return error.TestUnexpectedResult,
    }
}

test "accepts trailing commas in declarations and literals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ctx = Ctx{ .alloc = arena.allocator(), .path = "test.wig" };

    const lexer = @import("lexer.zig");

    var lex = lexer.Lexer{
        .ctx = &ctx,
        .src =
        \\const S = struct { x: i32, y: i32, };
        \\var p: S = .{ .x = 1, .y = 2, };
        \\extern fn e(a: i32,);
        \\fn f(a: i32,) i32 { return a; }
        \\export fn g() i32 { return f(1,); }
        \\var b: i32 = .{ 1, 2, };
        ,
    };

    const toks = try lex.tokenize();

    var parser = Parser{ .ctx = &ctx, .toks = toks };

    const program = try parser.parseProgram();

    try std.testing.expectEqual(@as(usize, 6), program.len);
}
