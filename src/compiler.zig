const std = @import("std");
const Allocator = std.mem.Allocator;
const common = @import("common.zig");
const ast = @import("ast.zig");
const wex_api = @import("wex_api.zig");
const std_api = @import("std_api.zig");
const wasm = @import("wasm.zig");

const Ctx = common.Ctx;

const Error = error{ Compile, OutOfMemory };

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

const Builtin = wex_api.Builtin;
const builtins = wex_api.builtins;
const builtin_consts = wex_api.builtin_consts;
const builtin = wex_api.builtin;
const builtinConst = wex_api.builtinConst;
const wexMember = wex_api.wexMember;
const stdBuiltin = std_api.builtin;
const stdMember = std_api.stdMember;

const simpleOp = wasm.simpleOp;
const labelDepth = wasm.labelDepth;
const appendU32Leb = wasm.appendU32Leb;
const appendI32Leb = wasm.appendI32Leb;
const appendName = wasm.appendName;
const appendSection = wasm.appendSection;

const SymbolKind = enum { constant, local, global, array };

const ConstValue = union(enum) { int: i64, data: []const u8 };

const Symbol = struct {
    kind: SymbolKind,
    wat: []const u8 = "",
    typ: Type = .i32,
    value: i64 = 0,
    data: ?[]const u8 = null,
    offset: u32 = 0,
    len: u32 = 0,
    elem_size: u32 = 4,
    struct_name: ?[]const u8 = null,
    is_array: bool = false,
};

const StructField = struct { name: []const u8, offset: u32 };

const StructInfo = struct { fields: []const StructField, size: u32 };

pub const Data = struct { offset: u32, bytes: []const u8, terminated: bool = true };

pub const GlobalDef = struct { name: []const u8, value: i64 };

pub const FuncCode = struct {
    decl: FuncDecl,
    locals: []const []const u8,
    instructions: []const []const u8,
};

pub const Compiled = struct { wat: []const u8, wasm: []const u8 };

pub const LoopLabels = struct { brk: []const u8, cont: []const u8 };

const FuncSig = struct { params: u32, ret: Type };

fn funcSigIndex(sigs: []const FuncSig, sig: FuncSig) ?u32 {
    for (sigs, 0..) |existing, idx| {
        if (existing.params == sig.params and existing.ret == sig.ret) return @intCast(idx);
    }

    return null;
}

pub const Compiler = struct {
    ctx: *Ctx,
    consts: std.StringHashMap(ConstValue),
    structs: std.StringHashMap(StructInfo),
    globals: std.StringHashMap(Symbol),
    funcs: std.StringHashMap(FuncDecl),
    externs: std.StringHashMap(FuncDecl),
    used_imports: std.StringHashMap(void),
    used_externs: std.StringHashMap(void),
    strings: std.StringHashMap(u32),
    data: std.ArrayList(Data) = .empty,
    next_data: u32 = 0,
    global_defs: std.ArrayList(GlobalDef) = .empty,
    func_blocks: std.ArrayList([]const u8) = .empty,
    func_codes: std.ArrayList(FuncCode) = .empty,
    scopes: std.ArrayList(std.StringHashMap(Symbol)) = .empty,
    locals: std.ArrayList([]const u8) = .empty,
    local_counter: u32 = 0,
    loops: std.ArrayList(LoopLabels) = .empty,
    label_counter: u32 = 0,
    current_ret: Type = .void,
    out: std.ArrayList([]const u8) = .empty,

    pub fn init(ctx: *Ctx) Compiler {
        const alloc = ctx.alloc;

        return .{
            .ctx = ctx,
            .consts = std.StringHashMap(ConstValue).init(alloc),
            .structs = std.StringHashMap(StructInfo).init(alloc),
            .globals = std.StringHashMap(Symbol).init(alloc),
            .funcs = std.StringHashMap(FuncDecl).init(alloc),
            .externs = std.StringHashMap(FuncDecl).init(alloc),
            .used_imports = std.StringHashMap(void).init(alloc),
            .used_externs = std.StringHashMap(void).init(alloc),
            .strings = std.StringHashMap(u32).init(alloc),
        };
    }

    pub fn fail(self: *Compiler, comptime fmt: []const u8, args: anytype) error{Compile} {
        return self.ctx.fail(null, fmt, args);
    }

    pub fn line(self: *Compiler, comptime fmt: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(self.ctx.alloc, fmt, args);

        try self.out.append(self.ctx.alloc, text);
    }

    pub fn resolve(self: *Compiler, name: []const u8) !Symbol {
        if (stdMember(name)) |member| {
            if (stdBuiltin(member) != null) return self.fail("std.{s} is a function; call it", .{member});

            return self.fail("unknown std member '{s}'", .{name});
        }

        if (wexMember(name)) |member| {
            if (builtinConst(member)) |value| return .{ .kind = .constant, .typ = .i32, .value = value };

            return self.fail("unknown wex constant '{s}'", .{name});
        }

        var k = self.scopes.items.len;

        while (k > 0) {
            k -= 1;

            if (self.scopes.items[k].get(name)) |sym| return sym;
        }

        if (self.globals.get(name)) |sym| return sym;

        if (self.consts.get(name)) |value| {
            return switch (value) {
                .int => |v| .{ .kind = .constant, .typ = .i32, .value = v },
                .data => |d| .{ .kind = .constant, .typ = .i32, .data = d },
            };
        }

        return self.fail("unknown name '{s}'", .{name});
    }

    pub fn declare(self: *Compiler, name: []const u8, sym: Symbol) !void {
        const scope = &self.scopes.items[self.scopes.items.len - 1];

        if (scope.contains(name)) return self.fail("'{s}' is already declared in this scope", .{name});

        try scope.put(name, sym);
    }

    pub fn pushScope(self: *Compiler) !void {
        try self.scopes.append(self.ctx.alloc, std.StringHashMap(Symbol).init(self.ctx.alloc));
    }

    pub fn popScope(self: *Compiler) void {
        _ = self.scopes.pop();
    }

    fn constI32(self: *Compiler, value: i64) !i32 {
        return std.math.cast(i32, value) orelse self.fail("integer {d} does not fit in i32", .{value});
    }

    pub fn constEval(self: *Compiler, expr: *Expr) !i64 {
        return switch (expr.*) {
            .int => |v| v,
            .ident => |name| blk: {
                if (wexMember(name)) |member| {
                    if (builtinConst(member)) |v| break :blk v;

                    return self.fail("constant expression cannot use '{s}'", .{name});
                }

                if (self.consts.get(name)) |value| {
                    switch (value) {
                        .int => |v| break :blk v,
                        .data => return self.fail("constant expression cannot use data constant '{s}'", .{name}),
                    }
                }

                return self.fail("constant expression cannot use '{s}'", .{name});
            },
            .unary => |u| blk: {
                if (u.op == .neg) {
                    switch (u.expr.*) {
                        .int => |literal| {
                            const negated, const overflow = @subWithOverflow(@as(i64, 0), literal);

                            if (overflow != 0) return self.fail("integer literal is too large", .{});

                            break :blk @as(i64, try self.constI32(negated));
                        },
                        else => {},
                    }
                }

                const v = try self.constI32(try self.constEval(u.expr));

                break :blk @as(i64, switch (u.op) {
                    .neg => 0 -% v,
                    .not => if (v != 0) 0 else 1,
                });
            },
            .binary => |b| blk: {
                // Match runtime i32 arithmetic and short-circuiting.
                const a = try self.constI32(try self.constEval(b.left));

                if (b.op == .and_) {
                    if (a == 0) break :blk 0;

                    break :blk if ((try self.constI32(try self.constEval(b.right))) != 0) 1 else 0;
                }

                if (b.op == .or_) {
                    if (a != 0) break :blk 1;

                    break :blk if ((try self.constI32(try self.constEval(b.right))) != 0) 1 else 0;
                }

                const c = try self.constI32(try self.constEval(b.right));

                break :blk @as(i64, switch (b.op) {
                    .add => a +% c,
                    .sub => a -% c,
                    .mul => a *% c,
                    .div => if (c == 0)
                        return self.fail("division by zero in constant expression", .{})
                    else if (a == std.math.minInt(i32) and c == -1)
                        return self.fail("division overflow in constant expression", .{})
                    else
                        @divTrunc(a, c),
                    .mod => if (c == 0)
                        return self.fail("division by zero in constant expression", .{})
                    else if (a == std.math.minInt(i32) and c == -1)
                        0
                    else
                        @rem(a, c),
                    .eq => if (a == c) 1 else 0,
                    .ne => if (a != c) 1 else 0,
                    .lt => if (a < c) 1 else 0,
                    .le => if (a <= c) 1 else 0,
                    .gt => if (a > c) 1 else 0,
                    .ge => if (a >= c) 1 else 0,
                    .and_, .or_ => unreachable,
                });
            },
            else => self.fail("expected a constant expression", .{}),
        };
    }

    pub fn evalConstValue(self: *Compiler, expr: *Expr) !ConstValue {
        return switch (expr.*) {
            .str => |s| .{ .data = s },
            .bytes => |items| blk: {
                const data = try self.ctx.alloc.alloc(u8, items.len);

                for (items, 0..) |item, idx| {
                    const value = try self.constEval(item);

                    if (value < 0 or value > 255) {
                        return self.fail("byte value {d} is outside 0..255", .{value});
                    }

                    data[idx] = @intCast(value);
                }

                break :blk .{ .data = data };
            },
            .ident => |name| blk: {
                if (self.consts.get(name)) |value| {
                    switch (value) {
                        .data => break :blk value,
                        .int => {},
                    }
                }

                break :blk .{ .int = try self.constEval(expr) };
            },
            else => .{ .int = try self.constEval(expr) },
        };
    }

    fn constValueI64(self: *Compiler, expr: *Expr) !i64 {
        const value = try self.evalConstValue(expr);

        return switch (value) {
            .int => |v| v,
            .data => |bytes| @intCast(try self.internString(bytes)),
        };
    }

    pub fn internString(self: *Compiler, bytes: []const u8) !u32 {
        if (self.strings.get(bytes)) |offset| return offset;

        const offset = self.next_data;

        try self.strings.put(bytes, offset);

        try self.data.append(self.ctx.alloc, .{ .offset = offset, .bytes = bytes });
        self.next_data += @intCast(bytes.len + 1);

        if (self.next_data > 65536) return self.fail("string data does not fit in the cart's 64 KiB memory", .{});

        return offset;
    }

    pub fn exprType(self: *Compiler, expr: *Expr) !Type {
        return switch (expr.*) {
            .struct_init => return self.fail("struct initializers are not supported yet", .{}),
            .int, .str, .bytes, .index, .field, .unary, .binary => .i32,
            .ident => |name| blk: {
                const sym = try self.resolve(name);

                if (sym.kind == .array) {
                    if (sym.is_array) return self.fail("array '{s}' needs an index", .{name});

                    return self.fail("struct '{s}' needs a field", .{name});
                }

                break :blk sym.typ;
            },
            .call => |call| blk: {
                if (stdMember(call.name)) |member| {
                    if (stdBuiltin(member)) |b| break :blk b.ret;

                    return self.fail("unknown std function '{s}'", .{call.name});
                }

                if (wexMember(call.name)) |member| {
                    if (builtin(member)) |b| break :blk b.ret;

                    return self.fail("unknown wex function '{s}'", .{call.name});
                }

                if (self.funcs.get(call.name)) |decl| break :blk decl.ret;

                if (self.externs.get(call.name)) |decl| break :blk decl.ret;

                return self.fail("unknown function '{s}'", .{call.name});
            },
        };
    }

    pub fn requireI32(self: *Compiler, expr: *Expr, what: []const u8) !void {
        if (try self.exprType(expr) == .void) {
            return self.fail("{s} cannot be void", .{what});
        }
    }

    pub fn checkCall(self: *Compiler, call: anytype) !void {
        if (stdMember(call.name)) |member| {
            if (stdBuiltin(member)) |b| {
                if (b.params.len != call.args.len) {
                    return self.fail("{s} expects {d} argument(s), got {d}", .{ call.name, b.params.len, call.args.len });
                }

                return;
            }

            return self.fail("unknown std function '{s}'", .{call.name});
        }

        if (wexMember(call.name)) |member| {
            if (builtin(member)) |b| {
                if (b.params.len != call.args.len) {
                    return self.fail("{s} expects {d} argument(s), got {d}", .{ call.name, b.params.len, call.args.len });
                }

                try self.used_imports.put(member, {});

                return;
            }

            return self.fail("unknown wex function '{s}'", .{call.name});
        }

        if (self.funcs.get(call.name)) |decl| {
            if (decl.params.len != call.args.len) {
                return self.fail("{s} expects {d} argument(s), got {d}", .{ call.name, decl.params.len, call.args.len });
            }

            return;
        }

        if (self.externs.get(call.name)) |decl| {
            if (decl.params.len != call.args.len) {
                return self.fail("{s} expects {d} argument(s), got {d}", .{ call.name, decl.params.len, call.args.len });
            }

            try self.used_externs.put(call.name, {});

            return;
        }

        return self.fail("unknown function '{s}'", .{call.name});
    }

    pub fn emitGet(self: *Compiler, sym: Symbol) !void {
        switch (sym.kind) {
            .constant => {
                if (sym.data) |bytes| {
                    try self.line("i32.const {d}", .{try self.internString(bytes)});
                } else {
                    try self.line("i32.const {d}", .{sym.value});
                }
            },
            .local => try self.line("local.get {s}", .{sym.wat}),
            .global => try self.line("global.get {s}", .{sym.wat}),
            .array => return self.fail("array needs an index", .{}),
        }
    }

    pub fn emitSet(self: *Compiler, sym: Symbol) !void {
        switch (sym.kind) {
            .local => try self.line("local.set {s}", .{sym.wat}),
            .global => try self.line("global.set {s}", .{sym.wat}),
            .array => return self.fail("array needs an index", .{}),
            .constant => unreachable,
        }
    }

    fn newTemp(self: *Compiler) ![]const u8 {
        const wat = try std.fmt.allocPrint(self.ctx.alloc, "$tmp{d}", .{self.local_counter});

        self.local_counter += 1;

        try self.locals.append(self.ctx.alloc, wat);

        return wat;
    }

    // Leaves the element address on the stack and returns the index temp,
    // so compound assignments can read and write the same element.
    fn emitIndexAddress(self: *Compiler, base: Symbol, index: *Expr) Error![]const u8 {
        if (!base.is_array) return self.fail("cannot index a non-array value", .{});

        const idx = try self.newTemp();

        try self.requireI32(index, "array index");
        try self.emitExpr(index);
        try self.line("local.set {s}", .{idx});

        try self.line("local.get {s}", .{idx});
        try self.line("i32.const 0", .{});
        try self.line("i32.lt_s", .{});
        try self.line("if", .{});
        try self.line("unreachable", .{});
        try self.line("end", .{});

        try self.line("local.get {s}", .{idx});
        try self.line("i32.const {d}", .{base.len});
        try self.line("i32.ge_s", .{});
        try self.line("if", .{});
        try self.line("unreachable", .{});
        try self.line("end", .{});

        try self.line("i32.const {d}", .{base.offset});
        try self.line("local.get {s}", .{idx});
        try self.line("i32.const {d}", .{base.elem_size});
        try self.line("i32.mul", .{});
        try self.line("i32.add", .{});

        return idx;
    }

    fn fieldOffset(self: *Compiler, struct_name: []const u8, field: []const u8) !u32 {
        const info = self.structs.get(struct_name) orelse return self.fail("unknown struct '{s}'", .{struct_name});

        for (info.fields) |f| {
            if (std.mem.eql(u8, f.name, field)) return f.offset;
        }

        return self.fail("struct '{s}' has no field '{s}'", .{ struct_name, field });
    }

    fn writeStruct(self: *Compiler, data: []u8, at: usize, info: StructInfo, expr: *Expr) Error!void {
        const fields = switch (expr.*) {
            .struct_init => |fields| fields,
            else => return self.fail("expected a struct initializer .{{ .field = value }}", .{}),
        };

        for (info.fields) |f| {
            var found = false;

            for (fields) |fi| {
                if (!std.mem.eql(u8, fi.name, f.name)) continue;

                if (found) return self.fail("duplicate field '{s}'", .{f.name});

                found = true;

                const value = try self.constValueI64(fi.value);
                const v32 = std.math.cast(i32, value) orelse return self.fail("field '{s}' does not fit in i32", .{f.name});

                writeI32(data, at + @as(usize, f.offset), v32);
            }

            if (!found) return self.fail("missing field '{s}'", .{f.name});
        }

        for (fields) |fi| {
            var known = false;

            for (info.fields) |f| {
                if (std.mem.eql(u8, f.name, fi.name)) {
                    known = true;

                    break;
                }
            }

            if (!known) return self.fail("unknown field '{s}'", .{fi.name});
        }
    }

    // Leaves the address of `base.field` on the stack. `base` is either a
    // struct global or an indexed element of an array of structs.
    fn emitFieldAddress(self: *Compiler, base: *Expr, field: []const u8) Error!void {
        switch (base.*) {
            .ident => |name| {
                const sym = try self.resolve(name);

                if (sym.kind != .array or sym.struct_name == null) return self.fail("'{s}' is not a struct", .{name});

                if (sym.is_array) return self.fail("array '{s}' needs an index", .{name});

                try self.line("i32.const {d}", .{sym.offset});
                try self.line("i32.const {d}", .{try self.fieldOffset(sym.struct_name.?, field)});
                try self.line("i32.add", .{});
            },
            .index => |ix| {
                const sym = try self.resolve(ix.base);

                if (sym.kind != .array or sym.struct_name == null) return self.fail("'{s}' is not an array of structs", .{ix.base});

                _ = try self.emitIndexAddress(sym, ix.index);

                try self.line("i32.const {d}", .{try self.fieldOffset(sym.struct_name.?, field)});
                try self.line("i32.add", .{});
            },
            else => return self.fail("field access needs a global or an array element", .{}),
        }
    }

    pub fn emitExpr(self: *Compiler, expr: *Expr) !void {
        switch (expr.*) {
            .int => |v| try self.line("i32.const {d}", .{v}),
            .str => |bytes| try self.line("i32.const {d}", .{try self.internString(bytes)}),
            .bytes => |items| {
                const data = try self.ctx.alloc.alloc(u8, items.len);

                for (items, 0..) |item, idx| {
                    const value = try self.constEval(item);

                    if (value < 0 or value > 255) {
                        return self.fail("byte value {d} is outside 0..255", .{value});
                    }

                    data[idx] = @intCast(value);
                }

                try self.line("i32.const {d}", .{try self.internString(data)});
            },
            .ident => |name| try self.emitGet(try self.resolve(name)),
            .index => |ix| {
                const base = try self.resolve(ix.base);

                if (base.kind != .array or !base.is_array) return self.fail("'{s}' is not an array", .{ix.base});

                if (base.struct_name != null) return self.fail("'{s}' is an array of structs; use a field", .{ix.base});

                _ = try self.emitIndexAddress(base, ix.index);

                try self.line("i32.load", .{});
            },
            .field => |f| {
                try self.emitFieldAddress(f.base, f.name);
                try self.line("i32.load", .{});
            },
            .struct_init => return self.fail("struct initializers are not supported yet", .{}),
            .unary => |u| {
                switch (u.op) {
                    .neg => {
                        try self.requireI32(u.expr, "unary '-' operand");

                        // Fold integer literals so -2147483648 can be written
                        // even though 2147483648 alone does not fit in i32.
                        switch (u.expr.*) {
                            .int => |v| {
                                const value = std.math.cast(i32, -v) orelse return self.fail("integer {d} does not fit in i32", .{-v});

                                try self.line("i32.const {d}", .{value});
                            },
                            else => {
                                try self.line("i32.const 0", .{});
                                try self.emitExpr(u.expr);
                                try self.line("i32.sub", .{});
                            },
                        }
                    },
                    .not => {
                        try self.requireI32(u.expr, "unary '!' operand");
                        try self.emitExpr(u.expr);
                        try self.line("i32.eqz", .{});
                    },
                }
            },
            .binary => |b| {
                try self.requireI32(b.left, "left operand");
                try self.requireI32(b.right, "right operand");

                if (b.op == .and_ or b.op == .or_) {
                    try self.emitExpr(b.left);
                    try self.line("if (result i32)", .{});

                    if (b.op == .and_) {
                        try self.emitExpr(b.right);
                        try self.line("i32.eqz", .{});
                        try self.line("i32.eqz", .{});
                    } else {
                        try self.line("i32.const 1", .{});
                    }

                    try self.line("else", .{});

                    if (b.op == .and_) {
                        try self.line("i32.const 0", .{});
                    } else {
                        try self.emitExpr(b.right);
                        try self.line("i32.eqz", .{});
                        try self.line("i32.eqz", .{});
                    }

                    try self.line("end", .{});

                    return;
                }

                try self.emitExpr(b.left);
                try self.emitExpr(b.right);
                try self.line("{s}", .{binOpWat(b.op)});
            },
            .call => |call| {
                if (stdMember(call.name)) |member| {
                    try self.checkCall(call);

                    for (call.args) |arg| {
                        try self.requireI32(arg, "std argument");
                    }

                    try self.emitStd(member, call.args);

                    return;
                }

                try self.checkCall(call);

                for (call.args) |arg| {
                    try self.requireI32(arg, "call argument");
                    try self.emitExpr(arg);
                }

                if (wexMember(call.name)) |member| {
                    try self.line("call $imp_{s}", .{member});
                } else if (self.externs.contains(call.name)) {
                    try self.line("call $ext_{s}", .{call.name});
                } else {
                    try self.line("call $fn_{s}", .{call.name});
                }
            },
        }
    }

    fn emitStd(self: *Compiler, member: []const u8, args: []*Expr) Error!void {
        if (std.mem.eql(u8, member, "abs")) {
            const v = try self.newTemp();

            try self.emitExpr(args[0]);
            try self.line("local.set {s}", .{v});

            try self.line("local.get {s}", .{v});
            try self.line("i32.const 0", .{});
            try self.line("i32.lt_s", .{});
            try self.line("if (result i32)", .{});
            try self.line("i32.const 0", .{});
            try self.line("local.get {s}", .{v});
            try self.line("i32.sub", .{});
            try self.line("else", .{});
            try self.line("local.get {s}", .{v});
            try self.line("end", .{});

            return;
        }

        if (std.mem.eql(u8, member, "min") or std.mem.eql(u8, member, "max")) {
            const a = try self.newTemp();
            const b = try self.newTemp();

            try self.emitExpr(args[0]);
            try self.line("local.set {s}", .{a});
            try self.emitExpr(args[1]);
            try self.line("local.set {s}", .{b});

            try self.line("local.get {s}", .{a});
            try self.line("local.get {s}", .{b});

            if (std.mem.eql(u8, member, "min")) {
                try self.line("i32.lt_s", .{});
            } else {
                try self.line("i32.gt_s", .{});
            }

            try self.line("if (result i32)", .{});
            try self.line("local.get {s}", .{a});
            try self.line("else", .{});
            try self.line("local.get {s}", .{b});
            try self.line("end", .{});

            return;
        }

        if (std.mem.eql(u8, member, "mod")) {
            const v = try self.newTemp();
            const n = try self.newTemp();
            const r = try self.newTemp();

            try self.emitExpr(args[0]);
            try self.line("local.set {s}", .{v});
            try self.emitExpr(args[1]);
            try self.line("local.set {s}", .{n});

            try self.line("local.get {s}", .{v});
            try self.line("local.get {s}", .{n});
            try self.line("i32.rem_s", .{});
            try self.line("local.set {s}", .{r});

            // If the remainder is nonzero and its sign differs from n, add n.
            try self.line("local.get {s}", .{r});
            try self.line("if", .{});
            try self.line("local.get {s}", .{r});
            try self.line("i32.const 0", .{});
            try self.line("i32.lt_s", .{});
            try self.line("local.get {s}", .{n});
            try self.line("i32.const 0", .{});
            try self.line("i32.lt_s", .{});
            try self.line("i32.ne", .{});
            try self.line("if", .{});
            try self.line("local.get {s}", .{r});
            try self.line("local.get {s}", .{n});
            try self.line("i32.add", .{});
            try self.line("local.set {s}", .{r});
            try self.line("end", .{});
            try self.line("end", .{});

            try self.line("local.get {s}", .{r});

            return;
        }

        if (std.mem.eql(u8, member, "digits")) {
            const v = try self.newTemp();
            const d = try self.newTemp();

            try self.emitExpr(args[0]);
            try self.line("local.set {s}", .{v});

            try self.line("i32.const 1", .{});
            try self.line("local.set {s}", .{d});

            self.label_counter += 1;

            const tag = self.label_counter;
            const brk = try std.fmt.allocPrint(self.ctx.alloc, "$sbrk{d}", .{tag});
            const cont = try std.fmt.allocPrint(self.ctx.alloc, "$slp{d}", .{tag});

            try self.line("block {s}", .{brk});
            try self.line("loop {s}", .{cont});

            // Stop once -9 <= v <= 9.
            try self.line("local.get {s}", .{v});
            try self.line("i32.const 10", .{});
            try self.line("i32.lt_s", .{});
            try self.line("if", .{});
            try self.line("local.get {s}", .{v});
            try self.line("i32.const -10", .{});
            try self.line("i32.gt_s", .{});
            try self.line("if", .{});
            try self.line("br {s}", .{brk});
            try self.line("end", .{});
            try self.line("end", .{});

            try self.line("local.get {s}", .{v});
            try self.line("i32.const 10", .{});
            try self.line("i32.div_s", .{});
            try self.line("local.set {s}", .{v});

            try self.line("local.get {s}", .{d});
            try self.line("i32.const 1", .{});
            try self.line("i32.add", .{});
            try self.line("local.set {s}", .{d});

            try self.line("br {s}", .{cont});
            try self.line("end", .{});
            try self.line("end", .{});

            try self.line("local.get {s}", .{d});

            return;
        }

        if (std.mem.eql(u8, member, "digit")) {
            const v = try self.newTemp();
            const p = try self.newTemp();
            const r = try self.newTemp();

            try self.emitExpr(args[0]);
            try self.line("local.set {s}", .{v});
            try self.emitExpr(args[1]);
            try self.line("local.set {s}", .{p});

            // A negative place has no digit; make the result zero.
            try self.line("local.get {s}", .{p});
            try self.line("i32.const 0", .{});
            try self.line("i32.lt_s", .{});
            try self.line("if", .{});
            try self.line("i32.const 0", .{});
            try self.line("local.set {s}", .{v});
            try self.line("i32.const 0", .{});
            try self.line("local.set {s}", .{p});
            try self.line("end", .{});

            self.label_counter += 1;

            const tag = self.label_counter;
            const brk = try std.fmt.allocPrint(self.ctx.alloc, "$sbrk{d}", .{tag});
            const cont = try std.fmt.allocPrint(self.ctx.alloc, "$slp{d}", .{tag});

            try self.line("block {s}", .{brk});
            try self.line("loop {s}", .{cont});
            try self.line("local.get {s}", .{p});
            try self.line("i32.const 0", .{});
            try self.line("i32.le_s", .{});
            try self.line("br_if {s}", .{brk});

            // Once the value is zero, every higher place is zero too.
            try self.line("local.get {s}", .{v});
            try self.line("i32.eqz", .{});
            try self.line("br_if {s}", .{brk});

            try self.line("local.get {s}", .{v});
            try self.line("i32.const 10", .{});
            try self.line("i32.div_s", .{});
            try self.line("local.set {s}", .{v});

            try self.line("local.get {s}", .{p});
            try self.line("i32.const 1", .{});
            try self.line("i32.sub", .{});
            try self.line("local.set {s}", .{p});

            try self.line("br {s}", .{cont});
            try self.line("end", .{});
            try self.line("end", .{});

            try self.line("local.get {s}", .{v});
            try self.line("i32.const 10", .{});
            try self.line("i32.rem_s", .{});
            try self.line("local.set {s}", .{r});

            try self.line("local.get {s}", .{r});
            try self.line("i32.const 0", .{});
            try self.line("i32.lt_s", .{});
            try self.line("if", .{});
            try self.line("i32.const 0", .{});
            try self.line("local.get {s}", .{r});
            try self.line("i32.sub", .{});
            try self.line("local.set {s}", .{r});
            try self.line("end", .{});

            try self.line("local.get {s}", .{r});

            return;
        }

        // clamp(v, lo, hi)
        const v = try self.newTemp();
        const lo = try self.newTemp();
        const hi = try self.newTemp();

        try self.emitExpr(args[0]);
        try self.line("local.set {s}", .{v});
        try self.emitExpr(args[1]);
        try self.line("local.set {s}", .{lo});
        try self.emitExpr(args[2]);
        try self.line("local.set {s}", .{hi});

        try self.line("local.get {s}", .{v});
        try self.line("local.get {s}", .{lo});
        try self.line("i32.lt_s", .{});
        try self.line("if (result i32)", .{});
        try self.line("local.get {s}", .{lo});
        try self.line("else", .{});
        try self.line("local.get {s}", .{v});
        try self.line("end", .{});
        try self.line("local.set {s}", .{v});

        try self.line("local.get {s}", .{v});
        try self.line("local.get {s}", .{hi});
        try self.line("i32.gt_s", .{});
        try self.line("if (result i32)", .{});
        try self.line("local.get {s}", .{hi});
        try self.line("else", .{});
        try self.line("local.get {s}", .{v});
        try self.line("end", .{});
    }

    pub fn emitBlock(self: *Compiler, block: Block, scoped: bool) !void {
        if (scoped) try self.pushScope();

        for (block) |stmt| try self.emitStmt(stmt);

        if (scoped) self.popScope();
    }

    pub fn emitStmt(self: *Compiler, stmt: *Stmt) Error!void {
        switch (stmt.*) {
            .var_decl => |v| {
                const wat = try std.fmt.allocPrint(self.ctx.alloc, "$loc{d}", .{self.local_counter});

                self.local_counter += 1;

                try self.locals.append(self.ctx.alloc, wat);

                const scope = &self.scopes.items[self.scopes.items.len - 1];

                if (scope.contains(v.name)) return self.fail("'{s}' is already declared in this scope", .{v.name});

                if (v.init) |initializer| {
                    if (try self.exprType(initializer) == .void) return self.fail("cannot assign void to '{s}'", .{v.name});

                    try self.emitExpr(initializer);
                } else {
                    try self.line("i32.const 0", .{});
                }

                // Declare after the initializer so it resolves any shadowed name.
                try self.declare(v.name, .{ .kind = .local, .wat = wat, .typ = .i32 });
                try self.line("local.set {s}", .{wat});
            },
            .assign => |a| {
                if (try self.exprType(a.value) == .void) return self.fail("cannot assign void", .{});

                if (a.target.index == null and a.target.field == null) {
                    const name = a.target.base;
                    const sym = try self.resolve(name);

                    if (sym.kind == .constant) return self.fail("cannot assign to constant '{s}'", .{name});

                    if (sym.kind == .array) {
                        if (sym.is_array) return self.fail("array '{s}' needs an index", .{name});

                        return self.fail("struct '{s}' needs a field", .{name});
                    }

                    if (a.op == .set) {
                        try self.emitExpr(a.value);
                    } else {
                        try self.emitGet(sym);
                        try self.emitExpr(a.value);
                        try self.line("{s}", .{assignOpWat(a.op)});
                    }

                    try self.emitSet(sym);

                    return;
                }

                if (a.target.field) |field| {
                    const base_expr = try self.ctx.alloc.create(Expr);

                    if (a.target.index) |idx| {
                        base_expr.* = .{ .index = .{ .base = a.target.base, .index = idx } };
                    } else {
                        base_expr.* = .{ .ident = a.target.base };
                    }

                    try self.emitFieldAddress(base_expr, field);
                } else {
                    const sym = try self.resolve(a.target.base);

                    if (sym.kind != .array or !sym.is_array) return self.fail("'{s}' is not an array", .{a.target.base});

                    if (sym.struct_name != null) return self.fail("'{s}' is an array of structs; assign a field", .{a.target.base});

                    _ = try self.emitIndexAddress(sym, a.target.index.?);
                }

                if (a.op == .set) {
                    try self.emitExpr(a.value);
                } else {
                    const addr = try self.newTemp();

                    try self.line("local.set {s}", .{addr});
                    try self.line("local.get {s}", .{addr});
                    try self.line("local.get {s}", .{addr});
                    try self.line("i32.load", .{});
                    try self.emitExpr(a.value);
                    try self.line("{s}", .{assignOpWat(a.op)});
                }

                try self.line("i32.store", .{});
            },
            .expr => |expr| {
                const typ = try self.exprType(expr);

                try self.emitExpr(expr);

                if (typ != .void) try self.line("drop", .{});
            },
            .if_ => |v| {
                try self.requireI32(v.cond, "if condition");
                try self.emitExpr(v.cond);
                try self.line("if", .{});
                try self.emitBlock(v.then_block, true);

                if (v.else_stmt) |else_stmt| {
                    try self.line("else", .{});
                    try self.emitStmt(else_stmt);
                }

                try self.line("end", .{});
            },
            .while_ => |v| {
                self.label_counter += 1;

                const n = self.label_counter;
                const brk = try std.fmt.allocPrint(self.ctx.alloc, "$brk{d}", .{n});
                const cont = try std.fmt.allocPrint(self.ctx.alloc, "$lp{d}", .{n});

                try self.requireI32(v.cond, "while condition");
                try self.line("block {s}", .{brk});
                try self.line("loop {s}", .{cont});
                try self.emitExpr(v.cond);
                try self.line("i32.eqz", .{});
                try self.line("br_if {s}", .{brk});

                try self.loops.append(self.ctx.alloc, .{ .brk = brk, .cont = cont });

                try self.emitBlock(v.body, true);

                _ = self.loops.pop();

                try self.line("br {s}", .{cont});
                try self.line("end", .{});
                try self.line("end", .{});
            },
            .return_ => |value| {
                if (self.current_ret == .void) {
                    if (value != null) return self.fail("void function cannot return a value", .{});
                } else {
                    const v = value orelse return self.fail("function must return a value", .{});

                    try self.requireI32(v, "return value");
                    try self.emitExpr(v);
                }

                try self.line("return", .{});
            },
            .break_ => {
                if (self.loops.items.len == 0) return self.fail("break outside a loop", .{});

                try self.line("br {s}", .{self.loops.items[self.loops.items.len - 1].brk});
            },
            .continue_ => {
                if (self.loops.items.len == 0) return self.fail("continue outside a loop", .{});

                try self.line("br {s}", .{self.loops.items[self.loops.items.len - 1].cont});
            },
            .block => |block| try self.emitBlock(block, true),
            .nop => {},
        }
    }

    pub fn emitFunction(self: *Compiler, decl: FuncDecl) !void {
        self.current_ret = decl.ret;

        self.locals.clearRetainingCapacity();

        self.local_counter = 0;

        self.loops.clearRetainingCapacity();
        self.scopes.clearRetainingCapacity();
        self.out.clearRetainingCapacity();

        try self.pushScope();

        for (decl.params, 0..) |param, idx| {
            const wat = try std.fmt.allocPrint(self.ctx.alloc, "$p{d}", .{idx});

            try self.declare(param.name, .{ .kind = .local, .wat = wat, .typ = .i32 });
        }

        try self.emitBlock(decl.body.?, true);

        if (decl.ret != .void) try self.line("unreachable", .{});

        var text: std.ArrayList(u8) = .empty;

        try appendFmt(&text, self.ctx.alloc, "  (func $fn_{s}", .{decl.name});

        if (decl.exported) try appendFmt(&text, self.ctx.alloc, " (export \"{s}\")", .{decl.name});

        for (decl.params, 0..) |_, idx| try appendFmt(&text, self.ctx.alloc, " (param $p{d} i32)", .{idx});

        if (decl.ret != .void) try text.appendSlice(self.ctx.alloc, " (result i32)");

        for (self.locals.items) |wat| try appendFmt(&text, self.ctx.alloc, " (local {s} i32)", .{wat});

        try text.append(self.ctx.alloc, '\n');

        for (self.out.items) |instruction| {
            try text.appendSlice(self.ctx.alloc, "    ");
            try text.appendSlice(self.ctx.alloc, instruction);
            try text.append(self.ctx.alloc, '\n');
        }

        try text.appendSlice(self.ctx.alloc, "  )\n");
        try self.func_blocks.append(self.ctx.alloc, try text.toOwnedSlice(self.ctx.alloc));
        try self.func_codes.append(self.ctx.alloc, .{
            .decl = decl,
            .locals = try self.ctx.alloc.dupe([]const u8, self.locals.items),
            .instructions = try self.ctx.alloc.dupe([]const u8, self.out.items),
        });
    }

    pub fn compile(self: *Compiler, program: Program) ![]const u8 {
        // Constants first, in source order.
        for (program) |*item| {
            switch (item.*) {
                .const_decl => |c| {
                    if (self.consts.contains(c.name)) return self.fail("constant '{s}' is already declared", .{c.name});

                    try self.consts.put(c.name, try self.evalConstValue(c.expr));
                },
                else => {},
            }
        }

        // Struct layouts.
        for (program) |*item| {
            switch (item.*) {
                .struct_decl => |s| {
                    if (self.structs.contains(s.name) or self.consts.contains(s.name)) return self.fail("struct '{s}' is already declared", .{s.name});

                    const fields = try self.ctx.alloc.alloc(StructField, s.fields.len);

                    var seen = std.StringHashMap(void).init(self.ctx.alloc);
                    var offset: u32 = 0;

                    for (s.fields, 0..) |f, idx| {
                        if (seen.contains(f.name)) return self.fail("struct '{s}' has duplicate field '{s}'", .{ s.name, f.name });

                        try seen.put(f.name, {});

                        fields[idx] = .{ .name = f.name, .offset = offset };
                        offset += 4;
                    }

                    if (offset == 0) return self.fail("struct '{s}' must have at least one field", .{s.name});

                    try self.structs.put(s.name, .{ .fields = fields, .size = offset });
                },
                else => {},
            }
        }

        // Register functions and externs before generating bodies.
        for (program) |*item| {
            switch (item.*) {
                .func => |f| {
                    if (self.funcs.contains(f.name) or self.externs.contains(f.name)) return self.fail("function '{s}' is already declared", .{f.name});

                    if (f.extern_) {
                        try self.externs.put(f.name, f);
                    } else {
                        try self.funcs.put(f.name, f);
                    }
                },
                else => {},
            }
        }

        // Reserve all array/struct storage before initializers may intern
        // string or byte-literal data.
        for (program) |*item| {
            switch (item.*) {
                .global => |g| {
                    if (self.globals.contains(g.name) or self.consts.contains(g.name) or self.structs.contains(g.name)) return self.fail("global '{s}' is already declared", .{g.name});

                    var elem_size: u32 = 4;
                    var struct_name: ?[]const u8 = null;

                    if (!std.mem.eql(u8, g.elem, "i32")) {
                        const info = self.structs.get(g.elem) orelse return self.fail("unknown type '{s}'", .{g.elem});

                        elem_size = info.size;
                        struct_name = g.elem;
                    }

                    if (g.array_len != null or struct_name != null) {
                        const len_value: i64 = if (g.array_len) |len_expr| try self.constEval(len_expr) else 1;

                        if (len_value <= 0 or len_value > 16384) {
                            return self.fail("array length must be between 1 and 16384", .{});
                        }

                        const len: u32 = @intCast(len_value);

                        self.next_data = (self.next_data + 3) / 4 * 4;

                        const offset = self.next_data;
                        const bytes64 = @as(u64, len) * @as(u64, elem_size);

                        if (@as(u64, offset) + bytes64 > 65536) {
                            return self.fail("array data does not fit in the cart's 64 KiB memory", .{});
                        }

                        const bytes: u32 = @intCast(bytes64);

                        self.next_data += bytes;

                        try self.globals.put(g.name, .{ .kind = .array, .offset = offset, .len = len, .elem_size = elem_size, .struct_name = struct_name, .is_array = g.array_len != null });
                    } else {
                        const wat = try std.fmt.allocPrint(self.ctx.alloc, "$gl_{s}", .{g.name});

                        try self.globals.put(g.name, .{ .kind = .global, .wat = wat, .typ = .i32 });
                    }
                },
                else => {},
            }
        }

        // Global initializers.
        for (program) |*item| {
            switch (item.*) {
                .global => |g| {
                    const sym = self.globals.get(g.name).?;

                    if (sym.kind == .array) {
                        if (g.init) |initializer| {
                            const bytes = @as(usize, sym.len) * @as(usize, sym.elem_size);
                            const data = try self.ctx.alloc.alloc(u8, bytes);

                            @memset(data, 0);

                            if (sym.struct_name) |sname| {
                                const info = self.structs.get(sname).?;

                                if (!sym.is_array) {
                                    try self.writeStruct(data, 0, info, initializer);
                                } else {
                                    switch (initializer.*) {
                                        .bytes => |items| {
                                            if (items.len != @as(usize, sym.len)) {
                                                return self.fail("array initializer needs {d} element(s), got {d}", .{ sym.len, items.len });
                                            }

                                            for (items, 0..) |element, idx| {
                                                try self.writeStruct(data, idx * @as(usize, sym.elem_size), info, element);
                                            }
                                        },
                                        else => return self.fail("array of structs needs .{{ .{{ ... }}, ... }}", .{}),
                                    }
                                }
                            } else {
                                switch (initializer.*) {
                                    .bytes => |items| {
                                        if (items.len != @as(usize, sym.len)) {
                                            return self.fail("array initializer needs {d} element(s), got {d}", .{ sym.len, items.len });
                                        }

                                        for (items, 0..) |element, idx| {
                                            const value = try self.constValueI64(element);
                                            const v32 = std.math.cast(i32, value) orelse return self.fail("array element {d} does not fit in i32", .{value});

                                            writeI32(data, idx * 4, v32);
                                        }
                                    },
                                    else => return self.fail("array initializer must be .{{ ... }}", .{}),
                                }
                            }

                            try self.data.append(self.ctx.alloc, .{ .offset = sym.offset, .bytes = data, .terminated = false });
                        }
                    } else {
                        const value: i64 = if (g.init) |initializer| blk: {
                            const raw = try self.constValueI64(initializer);
                            const v32 = std.math.cast(i32, raw) orelse return self.fail("global '{s}' does not fit in i32", .{g.name});

                            break :blk @as(i64, v32);
                        } else 0;

                        try self.global_defs.append(self.ctx.alloc, .{ .name = g.name, .value = value });
                    }
                },
                else => {},
            }
        }

        // Function bodies; this also collects data and used imports.
        for (program) |*item| {
            switch (item.*) {
                .func => |f| if (!f.extern_) try self.emitFunction(f),
                else => {},
            }
        }

        if (self.next_data > 0) {
            for (self.func_codes.items) |fc| {
                if (fc.decl.exported and std.mem.eql(u8, fc.decl.name, "memory")) {
                    return self.fail("function 'memory' conflicts with the exported memory", .{});
                }
            }
        }

        var module: std.ArrayList(u8) = .empty;

        try module.appendSlice(self.ctx.alloc, "(module\n");

        for (builtins) |b| {
            if (!self.used_imports.contains(b.name)) continue;

            try appendFmt(&module, self.ctx.alloc, "  (import \"env\" \"{s}\" (func $imp_{s}", .{ b.name, b.name });

            for (b.params) |_| try module.appendSlice(self.ctx.alloc, " (param i32)");

            if (b.ret != .void) try module.appendSlice(self.ctx.alloc, " (result i32)");

            try module.appendSlice(self.ctx.alloc, "))\n");
        }

        for (program) |*item| {
            switch (item.*) {
                .func => |f| {
                    if (!f.extern_ or !self.used_externs.contains(f.name)) continue;

                    try module.appendSlice(self.ctx.alloc, "  (import ");
                    try appendWatString(&module, self.ctx.alloc, f.import_module, false);
                    try appendFmt(&module, self.ctx.alloc, " \"{s}\" (func $ext_{s}", .{ f.name, f.name });

                    for (f.params) |_| try module.appendSlice(self.ctx.alloc, " (param i32)");

                    if (f.ret != .void) try module.appendSlice(self.ctx.alloc, " (result i32)");

                    try module.appendSlice(self.ctx.alloc, "))\n");
                },
                else => {},
            }
        }

        if (self.next_data > 0) try module.appendSlice(self.ctx.alloc, "  (memory (export \"memory\") 1)\n");

        for (self.global_defs.items) |g| try appendFmt(&module, self.ctx.alloc, "  (global $gl_{s} (mut i32) (i32.const {d}))\n", .{ g.name, g.value });

        for (self.data.items) |d| {
            try appendFmt(&module, self.ctx.alloc, "  (data (i32.const {d}) ", .{d.offset});
            try appendWatString(&module, self.ctx.alloc, d.bytes, d.terminated);
            try module.appendSlice(self.ctx.alloc, ")\n");
        }

        for (self.func_blocks.items) |block| try module.appendSlice(self.ctx.alloc, block);

        try module.appendSlice(self.ctx.alloc, ")\n");

        return module.toOwnedSlice(self.ctx.alloc);
    }

    pub fn encodeInstr(
        self: *Compiler,
        out: *std.ArrayList(u8),
        line_text: []const u8,
        labels: *std.ArrayList(?[]const u8),
        locals: *std.StringHashMap(u32),
        funcs: *std.StringHashMap(u32),
        globals: *std.StringHashMap(u32),
    ) !void {
        const alloc = self.ctx.alloc;

        var it = std.mem.tokenizeScalar(u8, line_text, ' ');

        const op = it.next() orelse return;

        if (std.mem.eql(u8, op, "i32.const")) {
            const arg = it.next() orelse return self.fail("missing i32.const value", .{});
            const value = std.fmt.parseInt(i64, arg, 0) catch return self.fail("bad integer '{s}'", .{arg});
            const value32 = std.math.cast(i32, value) orelse return self.fail("integer '{s}' does not fit in i32", .{arg});

            try out.append(alloc, 0x41);
            try appendI32Leb(out, alloc, value32);

            return;
        }

        if (std.mem.eql(u8, op, "local.get") or std.mem.eql(u8, op, "local.set")) {
            const name = it.next() orelse return self.fail("missing local name", .{});
            const idx = locals.get(name) orelse return self.fail("unknown local '{s}'", .{name});

            try out.append(alloc, if (std.mem.eql(u8, op, "local.get")) 0x20 else 0x21);
            try appendU32Leb(out, alloc, idx);

            return;
        }

        if (std.mem.eql(u8, op, "global.get") or std.mem.eql(u8, op, "global.set")) {
            const name = it.next() orelse return self.fail("missing global name", .{});
            const idx = globals.get(name) orelse return self.fail("unknown global '{s}'", .{name});

            try out.append(alloc, if (std.mem.eql(u8, op, "global.get")) 0x23 else 0x24);
            try appendU32Leb(out, alloc, idx);

            return;
        }

        if (std.mem.eql(u8, op, "call")) {
            const name = it.next() orelse return self.fail("missing function name", .{});
            const idx = funcs.get(name) orelse return self.fail("unknown function '{s}'", .{name});

            try out.append(alloc, 0x10);
            try appendU32Leb(out, alloc, idx);

            return;
        }

        if (std.mem.eql(u8, op, "block") or std.mem.eql(u8, op, "loop")) {
            const name = it.next() orelse return self.fail("missing label name", .{});

            try out.append(alloc, if (std.mem.eql(u8, op, "block")) 0x02 else 0x03);
            try out.append(alloc, 0x40);
            try labels.append(alloc, name);

            return;
        }

        if (std.mem.eql(u8, op, "if")) {
            var block_type: u8 = 0x40;

            if (it.next()) |tok| {
                if (std.mem.startsWith(u8, tok, "(result")) block_type = 0x7F;
            }

            try out.append(alloc, 0x04);
            try out.append(alloc, block_type);
            try labels.append(alloc, null);

            return;
        }

        if (std.mem.eql(u8, op, "else")) {
            try out.append(alloc, 0x05);

            return;
        }

        if (std.mem.eql(u8, op, "end")) {
            try out.append(alloc, 0x0B);

            _ = labels.pop();

            return;
        }

        if (std.mem.eql(u8, op, "br") or std.mem.eql(u8, op, "br_if")) {
            const name = it.next() orelse return self.fail("missing branch label", .{});
            const depth = labelDepth(labels.items, name) orelse return self.fail("unknown label '{s}'", .{name});

            try out.append(alloc, if (std.mem.eql(u8, op, "br")) 0x0C else 0x0D);
            try appendU32Leb(out, alloc, depth);

            return;
        }

        if (std.mem.eql(u8, op, "i32.load") or std.mem.eql(u8, op, "i32.store")) {
            try out.append(alloc, if (std.mem.eql(u8, op, "i32.load")) 0x28 else 0x36);
            try appendU32Leb(out, alloc, 2); // alignment
            try appendU32Leb(out, alloc, 0); // offset

            return;
        }

        if (simpleOp(op)) |code| {
            try out.append(alloc, code);

            return;
        }

        return self.fail("cannot encode WAT instruction '{s}'", .{op});
    }

    pub fn encodeWasm(self: *Compiler, program: Program) ![]const u8 {
        const alloc = self.ctx.alloc;

        const ImportFunc = struct {
            module: []const u8,
            name: []const u8,
            params: u32,
            ret: Type,
            wat: []const u8,
        };

        var imports: std.ArrayList(ImportFunc) = .empty;

        for (builtins) |b| {
            if (!self.used_imports.contains(b.name)) continue;

            try imports.append(alloc, .{
                .module = "env",
                .name = b.name,
                .params = @intCast(b.params.len),
                .ret = b.ret,
                .wat = try std.fmt.allocPrint(alloc, "$imp_{s}", .{b.name}),
            });
        }

        for (program) |*item| {
            switch (item.*) {
                .func => |f| {
                    if (!f.extern_ or !self.used_externs.contains(f.name)) continue;

                    try imports.append(alloc, .{
                        .module = f.import_module,
                        .name = f.name,
                        .params = @intCast(f.params.len),
                        .ret = f.ret,
                        .wat = try std.fmt.allocPrint(alloc, "$ext_{s}", .{f.name}),
                    });
                },
                else => {},
            }
        }

        const defined = self.func_codes.items;

        var func_index = std.StringHashMap(u32).init(alloc);

        for (imports.items, 0..) |imp, idx| try func_index.put(imp.wat, @intCast(idx));

        for (defined, 0..) |fc, idx| {
            const wat = try std.fmt.allocPrint(alloc, "$fn_{s}", .{fc.decl.name});

            try func_index.put(wat, @intCast(imports.items.len + idx));
        }

        var global_index = std.StringHashMap(u32).init(alloc);

        for (self.global_defs.items, 0..) |g, idx| {
            const wat = try std.fmt.allocPrint(alloc, "$gl_{s}", .{g.name});

            try global_index.put(wat, @intCast(idx));
        }

        var sigs: std.ArrayList(FuncSig) = .empty;
        var type_of: std.ArrayList(u32) = .empty;

        for (imports.items) |imp| {
            const sig = FuncSig{ .params = imp.params, .ret = imp.ret };
            const type_index = funcSigIndex(sigs.items, sig) orelse blk: {
                const idx: u32 = @intCast(sigs.items.len);

                try sigs.append(alloc, sig);

                break :blk idx;
            };

            try type_of.append(alloc, type_index);
        }

        for (defined) |fc| {
            const sig = FuncSig{ .params = @intCast(fc.decl.params.len), .ret = fc.decl.ret };
            const type_index = funcSigIndex(sigs.items, sig) orelse blk: {
                const idx: u32 = @intCast(sigs.items.len);

                try sigs.append(alloc, sig);

                break :blk idx;
            };

            try type_of.append(alloc, type_index);
        }

        var module: std.ArrayList(u8) = .empty;

        try module.appendSlice(alloc, "\x00asm\x01\x00\x00\x00");

        // Type section.
        if (sigs.items.len > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, @intCast(sigs.items.len));

            for (sigs.items) |sig| {
                try payload.append(alloc, 0x60);
                try appendU32Leb(&payload, alloc, sig.params);

                var i: u32 = 0;

                while (i < sig.params) : (i += 1) try payload.append(alloc, 0x7F);

                if (sig.ret == .void) {
                    try appendU32Leb(&payload, alloc, 0);
                } else {
                    try appendU32Leb(&payload, alloc, 1);
                    try payload.append(alloc, 0x7F);
                }
            }

            try appendSection(&module, alloc, 1, payload.items);
        }

        // Import section.
        if (imports.items.len > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, @intCast(imports.items.len));

            for (imports.items, 0..) |imp, idx| {
                try appendName(&payload, alloc, imp.module);
                try appendName(&payload, alloc, imp.name);
                try payload.append(alloc, 0x00); // function
                try appendU32Leb(&payload, alloc, type_of.items[idx]);
            }

            try appendSection(&module, alloc, 2, payload.items);
        }

        // Function section.
        if (defined.len > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, @intCast(defined.len));

            for (defined, 0..) |_, idx| {
                try appendU32Leb(&payload, alloc, type_of.items[imports.items.len + idx]);
            }

            try appendSection(&module, alloc, 3, payload.items);
        }

        // Memory section.
        if (self.next_data > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, 1);
            try payload.append(alloc, 0x00); // min only
            try appendU32Leb(&payload, alloc, 1);
            try appendSection(&module, alloc, 5, payload.items);
        }

        // Global section.
        if (self.global_defs.items.len > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, @intCast(self.global_defs.items.len));

            for (self.global_defs.items) |g| {
                try payload.append(alloc, 0x7F); // i32
                try payload.append(alloc, 0x01); // mutable
                try payload.append(alloc, 0x41); // i32.const

                const value32 = std.math.cast(i32, g.value) orelse return self.fail("global '{s}' does not fit in i32", .{g.name});

                try appendI32Leb(&payload, alloc, value32);
                try payload.append(alloc, 0x0B);
            }

            try appendSection(&module, alloc, 6, payload.items);
        }

        // Export section.
        var export_count: u32 = 0;

        for (defined) |fc| {
            if (fc.decl.exported) export_count += 1;
        }

        if (self.next_data > 0) export_count += 1;

        if (export_count > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, export_count);

            for (defined, 0..) |fc, idx| {
                if (!fc.decl.exported) continue;

                try appendName(&payload, alloc, fc.decl.name);
                try payload.append(alloc, 0x00); // function
                try appendU32Leb(&payload, alloc, @intCast(imports.items.len + idx));
            }

            if (self.next_data > 0) {
                try appendName(&payload, alloc, "memory");
                try payload.append(alloc, 0x02); // memory
                try appendU32Leb(&payload, alloc, 0);
            }

            try appendSection(&module, alloc, 7, payload.items);
        }

        // Code section.
        if (defined.len > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, @intCast(defined.len));

            for (defined) |fc| {
                var body: std.ArrayList(u8) = .empty;

                if (fc.locals.len > 0) {
                    try appendU32Leb(&body, alloc, 1); // one local group
                    try appendU32Leb(&body, alloc, @intCast(fc.locals.len));
                    try body.append(alloc, 0x7F);
                } else {
                    try appendU32Leb(&body, alloc, 0);
                }

                var locals = std.StringHashMap(u32).init(alloc);

                for (fc.decl.params, 0..) |_, idx| {
                    const wat = try std.fmt.allocPrint(alloc, "$p{d}", .{idx});

                    try locals.put(wat, @intCast(idx));
                }

                for (fc.locals, 0..) |wat, idx| {
                    try locals.put(wat, @intCast(fc.decl.params.len + idx));
                }

                var labels: std.ArrayList(?[]const u8) = .empty;

                for (fc.instructions) |instruction| {
                    try self.encodeInstr(&body, instruction, &labels, &locals, &func_index, &global_index);
                }

                try body.append(alloc, 0x0B); // end

                try appendU32Leb(&payload, alloc, @intCast(body.items.len));
                try payload.appendSlice(alloc, body.items);
            }

            try appendSection(&module, alloc, 10, payload.items);
        }

        // Data section.
        if (self.data.items.len > 0) {
            var payload: std.ArrayList(u8) = .empty;

            try appendU32Leb(&payload, alloc, @intCast(self.data.items.len));

            for (self.data.items) |d| {
                try payload.append(alloc, 0x00); // active, memory 0
                try payload.append(alloc, 0x41); // i32.const
                try appendI32Leb(&payload, alloc, @intCast(d.offset));
                try payload.append(alloc, 0x0B);
                try appendU32Leb(&payload, alloc, @intCast(d.bytes.len + @intFromBool(d.terminated)));
                try payload.appendSlice(alloc, d.bytes);

                if (d.terminated) try payload.append(alloc, 0);
            }

            try appendSection(&module, alloc, 11, payload.items);
        }

        return module.toOwnedSlice(alloc);
    }
};

fn writeI32(data: []u8, at: usize, value: i32) void {
    const u: u32 = @bitCast(value);

    data[at] = @intCast(u & 0xFF);
    data[at + 1] = @intCast((u >> 8) & 0xFF);
    data[at + 2] = @intCast((u >> 16) & 0xFF);
    data[at + 3] = @intCast((u >> 24) & 0xFF);
}

fn assignOpWat(op: AssignOp) []const u8 {
    return switch (op) {
        .add => "i32.add",
        .sub => "i32.sub",
        .mul => "i32.mul",
        .div => "i32.div_s",
        .set => unreachable,
    };
}

pub fn binOpWat(op: BinOp) []const u8 {
    return switch (op) {
        .add => "i32.add",
        .sub => "i32.sub",
        .mul => "i32.mul",
        .div => "i32.div_s",
        .mod => "i32.rem_s",
        .eq => "i32.eq",
        .ne => "i32.ne",
        .lt => "i32.lt_s",
        .le => "i32.le_s",
        .gt => "i32.gt_s",
        .ge => "i32.ge_s",
        .and_, .or_ => unreachable,
    };
}

fn appendFmt(list: *std.ArrayList(u8), alloc: Allocator, comptime fmt: []const u8, args: anytype) !void {
    const text = try std.fmt.allocPrint(alloc, fmt, args);

    try list.appendSlice(alloc, text);
}

pub fn appendWatString(list: *std.ArrayList(u8), alloc: Allocator, data: []const u8, terminated: bool) !void {
    const hex = "0123456789abcdef";

    try list.append(alloc, '"');

    for (data) |b| {
        if (b >= 32 and b < 127 and b != '"' and b != '\\') {
            try list.append(alloc, b);
        } else {
            try list.append(alloc, '\\');
            try list.append(alloc, hex[b >> 4]);
            try list.append(alloc, hex[b & 15]);
        }
    }

    if (terminated) try list.appendSlice(alloc, "\\00");

    try list.append(alloc, '"');
}

test "function signature deduplication" {
    const sigs = [_]FuncSig{
        .{ .params = 1, .ret = .i32 },
        .{ .params = 0, .ret = .void },
    };

    try std.testing.expectEqual(@as(?u32, 0), funcSigIndex(&sigs, .{ .params = 1, .ret = .i32 }));
    try std.testing.expectEqual(@as(?u32, 1), funcSigIndex(&sigs, .{ .params = 0, .ret = .void }));
    try std.testing.expectEqual(@as(?u32, null), funcSigIndex(&sigs, .{ .params = 2, .ret = .i32 }));
}
