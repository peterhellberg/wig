// ---------------------------------------------------------------------------
// AST
// ---------------------------------------------------------------------------

pub const Type = enum { i32, void };

pub const UnOp = enum { neg, not };

pub const BinOp = enum { add, sub, mul, div, mod, eq, ne, lt, le, gt, ge, and_, or_ };

pub const AssignOp = enum { set, add, sub, mul, div };

pub const Expr = union(enum) {
    int: i64,
    str: []const u8,
    bytes: []*Expr,
    ident: []const u8,
    unary: struct { op: UnOp, expr: *Expr },
    binary: struct { op: BinOp, left: *Expr, right: *Expr },
    call: struct { name: []const u8, args: []*Expr },
};

pub const Block = []*Stmt;

pub const Stmt = union(enum) {
    var_decl: struct { name: []const u8, init: ?*Expr },
    assign: struct { target: []const u8, op: AssignOp, value: *Expr },
    expr: *Expr,
    if_: struct { cond: *Expr, then_block: Block, else_stmt: ?*Stmt },
    while_: struct { cond: *Expr, body: Block },
    return_: ?*Expr,
    break_,
    continue_,
    block: Block,
    nop,
};

pub const Param = struct { name: []const u8, typ: Type };

pub const FuncDecl = struct {
    name: []const u8,
    params: []Param,
    ret: Type,
    body: ?Block,
    exported: bool,
    extern_: bool,
};

pub const Item = union(enum) {
    const_decl: struct { name: []const u8, expr: *Expr },
    global: struct { name: []const u8, init: ?*Expr },
    func: FuncDecl,
};

pub const Program = []Item;
