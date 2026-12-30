const std = @import("std");
const Allocator = std.mem.Allocator;
const common = @import("common.zig");
const lexer_mod = @import("lexer.zig");
const parser = @import("parser.zig");
const compiler = @import("compiler.zig");
const wex_api = @import("wex_api.zig");

const Ctx = common.Ctx;
const Lexer = lexer_mod.Lexer;
const Parser = parser.Parser;
const Compiler = compiler.Compiler;
const Compiled = compiler.Compiled;
const builtins = wex_api.builtins;
const std_api = @import("std_api.zig");
const builtin_consts = wex_api.builtin_consts;

// ---------------------------------------------------------------------------
// Driver
// ---------------------------------------------------------------------------

const Command = enum { compile, check, run, builtins, init, help };

const Options = struct {
    command: Command = .compile,
    input: []const u8 = "",
    output: ?[]const u8 = null,
    wat: ?[]const u8 = null,
    print_wat: bool = false,
};

const starter_cart =
    \\// A basic wex cart.
    \\
    \\var x: i32 = wex.WIDTH / 2;
    \\var y: i32 = wex.HEIGHT / 2;
    \\
    \\export fn boot() void {
    \\    wex.pal(0, 0x101820);
    \\    wex.pal(10, 0x5FC9F8);
    \\    wex.pal(12, 0xF4F4F4);
    \\}
    \\
    \\export fn update() void {
    \\    wex.cls(0);
    \\
    \\    if (wex.btn(wex.LEFT) != 0) { x -= 2; }
    \\    if (wex.btn(wex.RIGHT) != 0) { x += 2; }
    \\    if (wex.btn(wex.UP) != 0) { y -= 2; }
    \\    if (wex.btn(wex.DOWN) != 0) { y += 2; }
    \\
    \\    if (x < 6) { x = 6; }
    \\    if (x > wex.WIDTH - 6) { x = wex.WIDTH - 6; }
    \\    if (y < 22) { y = 22; }
    \\    if (y > wex.HEIGHT - 6) { y = wex.HEIGHT - 6; }
    \\
    \\    wex.circ(x, y, 5, 10);
    \\    wex.text("HELLO WEX", 4, 4, 12);
    \\}
    \\
;

fn usage(ctx: *Ctx) void {
    if (ctx.quiet) return;

    std.debug.print(
        \\usage: wig cart.wig [-o cart.wasm] [--wat cart.wat] [--print-wat]
        \\       wig check cart.wig
        \\       wig run cart.wig
        \\       wig builtins
        \\       wig init path
        \\
        \\Compile a Wig source file to WebAssembly.
        \\
        \\  check     parse and compile without writing a file
        \\  run       compile and run the cart
        \\  builtins  print the built-in APIs
        \\  init      create path.wig with a starter cart, making directories as needed
        \\
    , .{});
}

fn parseArgs(ctx: *Ctx, args: []const [:0]const u8) !Options {
    if (args.len < 2) {
        usage(ctx);

        return error.Usage;
    }

    if (std.mem.eql(u8, args[1], "builtins")) {
        if (args.len != 2) return ctx.fail(null, "builtins takes no arguments", .{});

        return .{ .command = .builtins };
    }

    if (std.mem.eql(u8, args[1], "init")) {
        if (args.len < 3) return ctx.fail(null, "init expects a name", .{});

        if (args.len > 3) return ctx.fail(null, "init takes one name", .{});

        return .{ .command = .init, .input = args[2] };
    }

    if (std.mem.eql(u8, args[1], "check")) {
        if (args.len < 3) return ctx.fail(null, "check expects an input file", .{});

        if (args.len > 3) return ctx.fail(null, "check takes one input file", .{});

        return .{ .command = .check, .input = args[2] };
    }

    if (std.mem.eql(u8, args[1], "run")) {
        if (args.len < 3) return ctx.fail(null, "run expects an input file", .{});

        if (args.len > 3) return ctx.fail(null, "run takes one input file", .{});

        return .{ .command = .run, .input = args[2] };
    }

    if (std.mem.eql(u8, args[1], "-h") or std.mem.eql(u8, args[1], "--help")) {
        usage(ctx);

        return .{ .command = .help };
    }

    var opts: Options = .{ .input = args[1] };
    var i: usize = 2;

    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            i += 1;

            if (i >= args.len) return ctx.fail(null, "missing value for {s}", .{arg});

            opts.output = args[i];
        } else if (std.mem.eql(u8, arg, "--wat")) {
            i += 1;

            if (i >= args.len) return ctx.fail(null, "missing value for --wat", .{});

            opts.wat = args[i];
        } else if (std.mem.eql(u8, arg, "--print-wat")) {
            opts.print_wat = true;
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            usage(ctx);

            return .{ .command = .help };
        } else {
            return ctx.fail(null, "unknown argument '{s}'", .{arg});
        }
    }

    return opts;
}

fn compileSource(ctx: *Ctx, src: []const u8) !Compiled {
    var lex = Lexer{ .ctx = ctx, .src = src };

    const tokens = try lex.tokenize();

    var prs = Parser{ .ctx = ctx, .toks = tokens };

    const program = try prs.parseProgram();

    var comp = Compiler.init(ctx);

    const wat = try comp.compile(program);
    const wasm = try comp.encodeWasm(program);

    return .{ .wat = wat, .wasm = wasm };
}

fn appendFmt(list: *std.ArrayList(u8), alloc: Allocator, comptime fmt: []const u8, args: anytype) !void {
    const text = try std.fmt.allocPrint(alloc, fmt, args);

    try list.appendSlice(alloc, text);
}

fn printBuiltins(alloc: Allocator, io: std.Io) !void {
    var out: std.ArrayList(u8) = .empty;

    for (builtin_consts) |c| {
        try appendFmt(&out, alloc, "wex.{s} = {d}\n", .{ c.name, c.value });
    }

    for (builtins) |b| {
        try appendFmt(&out, alloc, "wex.{s}(", .{b.name});

        for (b.params, 0..) |_, idx| {
            if (idx > 0) try out.appendSlice(alloc, ", ");

            try out.appendSlice(alloc, "i32");
        }

        try out.appendSlice(alloc, if (b.ret == .void) ") void\n" else ") i32\n");
    }

    for (std_api.builtins) |b| {
        try appendFmt(&out, alloc, "std.{s}(", .{b.name});

        for (b.params, 0..) |_, idx| {
            if (idx > 0) try out.appendSlice(alloc, ", ");

            try out.appendSlice(alloc, "i32");
        }

        try out.appendSlice(alloc, if (b.ret == .void) ") void\n" else ") i32\n");
    }

    try std.Io.File.stdout().writeStreamingAll(io, out.items);
}

fn runWasm(io: std.Io, environ_map: *const std.process.Environ.Map, wasm: []const u8) !void {
    const fallbacks = [_][]const u8{ "wex", "nex", "vex" };

    var child: std.process.Child = undefined;

    if (environ_map.get("WIG_RUN")) |exe| {
        child = std.process.spawn(io, .{
            .exe = .detect,
            .argv = &.{ exe, wasm },
        }) catch |err| {
            std.debug.print("wig: WIG_RUN={s}: {s}\n", .{ exe, @errorName(err) });

            return error.RunnerNotFound;
        };
    } else {
        var found = false;

        for (fallbacks) |exe| {
            child = std.process.spawn(io, .{
                .exe = .search,
                .argv = &.{ exe, wasm },
            }) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            found = true;

            break;
        }

        if (!found) {
            std.debug.print("wig: no wex, nex or vex in PATH (set WIG_RUN)\n", .{});

            return error.RunnerNotFound;
        }
    }

    const term = try child.wait(io);

    switch (term) {
        .exited => |code| if (code != 0) std.process.exit(code),
        else => return error.RunnerFailed,
    }
}

fn run(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);

    var ctx = Ctx{ .alloc = alloc, .path = "wig" };

    const opts = try parseArgs(&ctx, args);

    if (opts.command == .help) return;

    if (opts.command == .init) {
        const path = if (std.mem.endsWith(u8, opts.input, ".wig"))
            opts.input
        else
            try std.fmt.allocPrint(alloc, "{s}.wig", .{opts.input});

        const base = std.fs.path.basename(path);

        if (base.len == 0 or std.mem.eql(u8, base, ".wig")) {
            std.debug.print("wig: init expects a file name\n", .{});

            return error.InitFailed;
        }

        if (std.fs.path.dirname(path)) |dir| {
            if (dir.len > 0 and !std.mem.eql(u8, dir, ".")) {
                std.Io.Dir.cwd().createDirPath(io, dir) catch |err| {
                    std.debug.print("wig: {s}: {s}\n", .{ dir, @errorName(err) });

                    return error.InitFailed;
                };
            }
        }

        const file = std.Io.Dir.cwd().createFile(io, path, .{ .exclusive = true }) catch |err| {
            std.debug.print("wig: {s}: {s}\n", .{ path, @errorName(err) });

            return error.InitFailed;
        };
        defer file.close(io);

        try file.writeStreamingAll(io, starter_cart);
        std.debug.print("created {s}\n", .{path});

        return;
    }

    if (opts.command == .builtins) {
        try printBuiltins(alloc, io);

        return;
    }

    if (opts.input.len != 0) ctx.path = opts.input;

    // A .wasm input is already compiled: run it instead of parsing it.
    if (std.mem.endsWith(u8, opts.input, ".wasm")) {
        if (opts.command == .check) return ctx.fail(null, "{s} is already compiled", .{opts.input});

        return runWasm(io, init.environ_map, opts.input);
    }

    const src = std.Io.Dir.cwd().readFileAlloc(io, opts.input, alloc, .limited(8 * 1024 * 1024)) catch |err| {
        std.debug.print("wig: {s}: {s}\n", .{
            opts.input,
            switch (err) {
                error.FileNotFound => "no such file",
                else => @errorName(err),
            },
        });

        return error.InputFailed;
    };

    const compiled = try compileSource(&ctx, src);

    if (opts.command == .check) return;

    const output: []const u8 = opts.output orelse blk: {
        const stem = if (std.mem.endsWith(u8, opts.input, ".wig")) opts.input[0 .. opts.input.len - 4] else opts.input;

        break :blk try std.fmt.allocPrint(alloc, "{s}.wasm", .{stem});
    };

    if (opts.wat) |wat_path| {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = wat_path, .data = compiled.wat });
    }

    if (opts.print_wat) std.debug.print("{s}", .{compiled.wat});

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = compiled.wasm });

    if (opts.command == .run) try runWasm(io, init.environ_map, output);
}

pub fn main(init: std.process.Init) void {
    run(init) catch |err| switch (err) {
        error.Usage => std.process.exit(1),
        error.Compile => std.process.exit(1),
        error.InitFailed => std.process.exit(1),
        error.InputFailed => std.process.exit(1),
        error.RunnerNotFound => std.process.exit(1),
        else => {
            std.debug.print("wig: {s}\n", .{@errorName(err)});
            std.process.exit(1);
        },
    };
}

fn compileForTest(alloc: Allocator, src: []const u8) !Compiled {
    var ctx = Ctx{ .alloc = alloc, .path = "test.wig" };

    return compileSource(&ctx, src);
}

fn compileForTestQuiet(alloc: Allocator, src: []const u8) !Compiled {
    var ctx = Ctx{ .alloc = alloc, .path = "test.wig", .quiet = true };

    return compileSource(&ctx, src);
}

test "cli separates help from missing input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ctx = Ctx{ .alloc = arena.allocator(), .path = "wig", .quiet = true };

    const no_args = [_][:0]const u8{"wig"};
    try std.testing.expectError(error.Usage, parseArgs(&ctx, &no_args));

    const help_args = [_][:0]const u8{ "wig", "--help" };
    const help = try parseArgs(&ctx, &help_args);
    try std.testing.expectEqual(Command.help, help.command);
}

test "global initializers can use string and byte data constants" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const LABEL = "HI";
        \\const TILE = .{ 1, 2, };
        \\const Pair = struct {
        \\    first: i32,
        \\    second: i32,
        \\};
        \\var label = LABEL;
        \\var tile: i32 = TILE;
        \\var labels: [2]i32 = .{ LABEL, TILE };
        \\var pair: Pair = .{ .first = LABEL, .second = 3, };
        \\var pairs: [2]Pair = .{
        \\    .{ .first = "A", .second = 1, },
        \\    .{ .first = LABEL, .second = 2, },
        \\};
        \\export fn f() i32 {
        \\    return labels[0] + labels[1] + pair.first + pairs[0].first + pairs[1].first;
        \\}
    );

    // Arrays and structs reserve memory before string and byte data is added.
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(global $gl_label (mut i32) (i32.const 32))") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(global $gl_tile (mut i32) (i32.const 35))") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 32) \"HI\\00\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 35) \"\\01\\02\\00\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 38) \"A\\00\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 0) \" \\00\\00\\00#\\00\\00\\00\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 8) \" \\00\\00\\00\\03\\00\\00\\00\")") != null);
}

test "compiles control flow and signed division" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn f(a: i32, b: i32) i32 {
        \\    var x: i32 = a / b;
        \\    while (x > 0) {
        \\        if (x == 3) { break; }
        \\        x -= 1;
        \\    }
        \\    return x % b;
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.div_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.rem_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "br $brk") != null);
}

test "and and or short circuit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn f(a: i32, b: i32) i32 {
        \\    if (a != 0 and 10 / b > 1) { return 1; }
        \\    if (a == 0 or 10 / b > 1) { return 2; }
        \\    return 0;
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "if (result i32)") != null);
}

test "identical strings share one data segment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn f() void {
        \\    wex.text("A\nB", 0, 0, 1);
        \\    wex.text("A\nB", 0, 0, 2);
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 0)") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, out.wat, "(data "));
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(memory (export \"memory\") 1)") != null);
}

test "global initializers use constants and wex values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const N = wex.WIDTH / 2;
        \\var x: i32 = N + 1;
        \\export fn f() i32 { return x + wex.LEFT; }
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(global $gl_x (mut i32) (i32.const 161))") != null);
}

test "array globals use linear memory and bounds checks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\var a: [4]i32;
        \\export fn f(i: i32) i32 {
        \\    a[i] = i;
        \\    wex.text("HI", 0, 0, 1);
        \\    return a[i];
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(memory (export \"memory\") 1)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.load") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.store") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.lt_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.ge_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "$gl_a") == null);
    // The 16-byte array reserves the start of memory, so string data follows it.
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 16) \"HI\\00\"") != null);
}

test "array initializers write i32 data" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\var a: [3]i32 = .{ 1, 2, 3 };
        \\export fn f() i32 {
        \\    wex.text("HI", 0, 0, 1);
        \\    return a[0];
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 0) \"\\01\\00\\00\\00\\02\\00\\00\\00\\03\\00\\00\\00\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 12) \"HI\\00\"") != null);
}

test "struct globals use field offsets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const Ember = struct {
        \\    x: i32,
        \\    y: i32,
        \\};
        \\var embers: [2]Ember;
        \\var solo: Ember;
        \\export fn f(i: i32) i32 {
        \\    embers[i].x = i;
        \\    solo.y += 3;
        \\    return embers[i].x + solo.y;
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(memory (export \"memory\") 1)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.load") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.store") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "$gl_embers") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "$gl_solo") == null);
}

test "i32 literal and constant edge cases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\var x: void = 3;
        \\const A = 0 and (1 / 0);
        \\const B = 1 or (1 / 0);
        \\export fn f() i32 {
        \\    return x + A + B + -2147483648;
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.const -2147483648") != null);
}

test "constant arithmetic wraps like i32" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const A = 2147483647 + 1;
        \\const B = A < 0;
        \\export fn f() i32 { return A + B; }
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.const -2147483648") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.const 1") != null);
}

test "constant division overflow is a compile error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectError(error.Compile, compileForTestQuiet(arena.allocator(),
        \\const A = (-2147483648) / -1;
        \\export fn f() i32 { return A; }
    ));
}

test "local initializer sees the shadowed outer name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\var x: i32 = 5;
        \\export fn f() i32 {
        \\    var x: i32 = x * 2;
        \\    return x;
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "global.get $gl_x") != null);
}

test "indexed assignment accepts string tokens in the index" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\var a: [400]i32;
        \\export fn f() void { a["x"] = 1; }
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.store") != null);
}

test "std math helpers compile inline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn f(a: i32, b: i32) i32 {
        \\    return std.abs(a) + std.min(a, b) + std.max(a, b) + std.clamp(a, 0, b) + std.mod(a, b) + std.digits(a) + std.digit(a, b);
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "$imp_") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "if (result i32)") != null);
}

test "struct initializers write field data" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const Ember = struct {
        \\    x: i32,
        \\    y: i32,
        \\};
        \\var solo: Ember = .{ .x = 1, .y = 2, };
        \\var pool: [2]Ember = .{
        \\    .{ .x = 3, .y = 4, },
        \\    .{ .x = 5, .y = 6, },
        \\};
        \\export fn f(i: i32) i32 {
        \\    return solo.x + solo.y + pool[i].x + pool[i].y;
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 0) \"\\01\\00\\00\\00\\02\\00\\00\\00\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 8) \"\\03\\00\\00\\00\\04\\00\\00\\00\\05\\00\\00\\00\\06\\00\\00\\00\")") != null);
}

test "editor completions match the built-in APIs" {
    const alloc = std.testing.allocator;
    const vim_src = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "editors/autoload/wig.vim",
        alloc,
        .limited(1 << 20),
    );
    defer alloc.free(vim_src);

    for (builtins) |b| {
        const needle = try std.fmt.allocPrint(alloc, "'wex.{s}", .{b.name});
        defer alloc.free(needle);

        try std.testing.expect(std.mem.indexOf(u8, vim_src, needle) != null);
    }

    for (builtin_consts) |c| {
        const needle = try std.fmt.allocPrint(alloc, "'wex.{s}", .{c.name});
        defer alloc.free(needle);

        try std.testing.expect(std.mem.indexOf(u8, vim_src, needle) != null);
    }

    for (std_api.builtins) |b| {
        const needle = try std.fmt.allocPrint(alloc, "'std.{s}", .{b.name});
        defer alloc.free(needle);

        try std.testing.expect(std.mem.indexOf(u8, vim_src, needle) != null);
    }
}

test "byte literals share data with strings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn f() void {
        \\    wex.blit(.{ 0x41, 0x0A, }, 0, 0, 2, 1, 0);
        \\    wex.text("A\n", 0, 0, 1);
        \\}
    );

    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, out.wat, "(data "));
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 0) \"A\\0a\\00\"") != null);
}

test "byte literal constants can be passed to blit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const SPRITE = .{ 0x41, 0x42, };
        \\const LABEL = "HI";
        \\export fn f() void {
        \\    wex.blit(SPRITE, 0, 0, 2, 1, 0);
        \\    wex.text(LABEL, 0, 0, 1);
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 0) \"AB\\00\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 3) \"HI\\00\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $imp_blit") != null);
}

test "nested loops branch to the nearest labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn f() void {
        \\    var i: i32 = 0;
        \\    while (i < 2) {
        \\        var j: i32 = 0;
        \\        while (j < 2) {
        \\            if (j == 1) { break; }
        \\            j += 1;
        \\        }
        \\        i += 1;
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "br $brk2") != null);
}

test "extern functions are imported when called" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\extern fn tone(freq: i32) void;
        \\extern "console" fn clear(color: i32) void;
        \\extern "audio" fn level(channel: i32) i32;
        \\extern fn unused() void;
        \\extern "audio" fn unused_custom() void;
        \\export fn f() i32 {
        \\    tone(440);
        \\    clear(7);
        \\    return level(1);
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(import \"env\" \"tone\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(import \"console\" \"clear\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(import \"audio\" \"level\" (func $ext_level (param i32) (result i32)))") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "unused") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $ext_tone") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $ext_clear") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $ext_level") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wasm, "console") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wasm, "audio") != null);
}

test "operators, compound assignments and annotations compile" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const N = 3;
        \\const Ember = struct {
        \\    x: i32,
        \\    y: i32,
        \\};
        \\var arr: [N]i32 = .{ 1, 2, 3, };
        \\var embers: [2]Ember = .{
        \\    .{ .x = 4, .y = 5, },
        \\    .{ .x = 6, .y = 7, },
        \\};
        \\var total: i32 = 0;
        \\fn helper(a: i32, b: i32,) : i32 {
        \\    return a / b + a % b;
        \\}
        \\const helper_value = 1;
        \\fn helper_value() i32 { return 2; }
        \\export fn f(a: u32, b: bool,) : u32 {
        \\    var x: i32 = helper(a, b,);
        \\    var zero;
        \\    x += 3;
        \\    x -= 1;
        \\    x *= 2;
        \\    x /= 2;
        \\    arr[1] += 4;
        \\    embers[1].x -= 2;
        \\    total = x;
        \\    if a == b { x = 1; } else if (a != b && a <= b) { x = 2; } else if (a > b || a >= b) { x = 3; } else { x = not !false; }
        \\    while x > 0 {
        \\        x -= 1;
        \\        if (x == 2) { continue; }
        \\        if (x == 1) { break; }
        \\        { var x: i32 = 9; total += x; }
        \\        ;
        \\    }
        \\    return -x + total + arr[0] + embers[0].y + zero + helper_value() + helper_value;
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.div_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.rem_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.mul") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.le_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.gt_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.ge_s") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.eq") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.ne") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "i32.eqz") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $fn_helper") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $fn_helper_value") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(func $fn_f (export \"f\") (param $p0 i32) (param $p1 i32) (result i32)") != null);
    try std.testing.expect(std.mem.startsWith(u8, out.wasm, "\x00asm\x01\x00\x00\x00"));
}

test "constant evaluation covers logical, comparison and remainder operators" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\const A = not 0;
        \\const B = !5;
        \\const C = 1 and 2;
        \\const D = 0 or 7;
        \\const E = -7 / 2;
        \\const F = -7 % 2;
        \\const G = (-2147483648) % -1;
        \\const H = 3 <= 3;
        \\const I = 3 >= 4;
        \\const J = 3 != 4;
        \\const K = 3 == 4;
        \\var a: i32 = A;
        \\var b: i32 = B;
        \\var c: i32 = C;
        \\var d: i32 = D;
        \\var e: i32 = E;
        \\var f: i32 = F;
        \\var g: i32 = G;
        \\var h: i32 = H;
        \\var i: i32 = I;
        \\var j: i32 = J;
        \\var k: i32 = K;
        \\export fn f() i32 { return a + b + c + d + e + f + g + h + i + j + k; }
    );

    const expected = [_]struct { name: []const u8, value: i64 }{
        .{ .name = "a", .value = 1 },
        .{ .name = "b", .value = 0 },
        .{ .name = "c", .value = 1 },
        .{ .name = "d", .value = 1 },
        .{ .name = "e", .value = -3 },
        .{ .name = "f", .value = -1 },
        .{ .name = "g", .value = 0 },
        .{ .name = "h", .value = 1 },
        .{ .name = "i", .value = 0 },
        .{ .name = "j", .value = 1 },
        .{ .name = "k", .value = 0 },
    };

    const alloc = arena.allocator();

    for (expected) |item| {
        const needle = try std.fmt.allocPrint(alloc, "(global $gl_{s} (mut i32) (i32.const {d}))", .{ item.name, item.value });

        try std.testing.expect(std.mem.indexOf(u8, out.wat, needle) != null);
    }
}

test "string escapes and non-ASCII bytes are encoded safely" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn f() void {
        \\    wex.text("A\t\r\0\\\"\x41é", 0, 0, 1);
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(data (i32.const 0) \"A\\09\\0d\\00\\5c\\22A\\c3\\a9\\00\")") != null);

    const raw = [_]u8{ 'A', 9, 13, 0, '\\', '"', 'A', 0xC3, 0xA9, 0 };

    try std.testing.expect(std.mem.indexOf(u8, out.wasm, &raw) != null);
}

test "wat escapes custom import module strings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\extern "a\"b\\c" fn q() void;
        \\export fn f() void { q(); }
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(import \"a\\22b\\5cc\" \"q\" (func $ext_q))") != null);
}

test "forward calls, recursion, void returns and fallthrough" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const out = try compileForTest(arena.allocator(),
        \\export fn even(n: i32) i32 {
        \\    if (n == 0) { return 1; }
        \\    return odd(n - 1);
        \\}
        \\fn odd(n: i32) i32 {
        \\    if (n == 0) { return 0; }
        \\    return even(n - 1);
        \\}
        \\export fn stop(flag: i32) void {
        \\    if (flag != 0) { return; }
        \\}
        \\export fn fallthrough() i32 { }
    );

    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $fn_odd") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "call $fn_even") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(func $fn_stop (export \"stop\") (param $p0 i32)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.wat, "(func $fn_fallthrough (export \"fallthrough\") (result i32)\n    unreachable\n  )") != null);
}

test "cli parses commands, options and rejects bad usage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ctx = Ctx{ .alloc = arena.allocator(), .path = "wig", .quiet = true };

    const check_args = [_][:0]const u8{ "wig", "check", "cart.wig" };
    const check = try parseArgs(&ctx, &check_args);

    try std.testing.expectEqual(Command.check, check.command);
    try std.testing.expectEqualStrings("cart.wig", check.input);

    const run_args = [_][:0]const u8{ "wig", "run", "cart.wasm" };
    const run_opts = try parseArgs(&ctx, &run_args);

    try std.testing.expectEqual(Command.run, run_opts.command);
    try std.testing.expectEqualStrings("cart.wasm", run_opts.input);

    const init_args = [_][:0]const u8{ "wig", "init", "carts/demo" };
    const init_opts = try parseArgs(&ctx, &init_args);

    try std.testing.expectEqual(Command.init, init_opts.command);
    try std.testing.expectEqualStrings("carts/demo", init_opts.input);

    const builtins_args = [_][:0]const u8{ "wig", "builtins" };
    const builtins_opts = try parseArgs(&ctx, &builtins_args);

    try std.testing.expectEqual(Command.builtins, builtins_opts.command);

    const option_args = [_][:0]const u8{ "wig", "cart.wig", "-o", "out.wasm", "--wat", "out.wat", "--print-wat" };
    const opts = try parseArgs(&ctx, &option_args);

    try std.testing.expectEqual(Command.compile, opts.command);
    try std.testing.expectEqualStrings("cart.wig", opts.input);
    try std.testing.expectEqualStrings("out.wasm", opts.output.?);
    try std.testing.expectEqualStrings("out.wat", opts.wat.?);
    try std.testing.expect(opts.print_wat);

    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "check" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "run" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "init" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "builtins", "extra" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "check", "a", "b" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "run", "a", "b" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "init", "a", "b" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "cart.wig", "-o" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "cart.wig", "--wat" }));
    try std.testing.expectError(error.Compile, parseArgs(&ctx, &[_][:0]const u8{ "wig", "cart.wig", "--nope" }));
}

test "invalid programs are rejected" {
    const cases = [_][]const u8{
        "wat",
        "export fn f() void {",
        "export fn f() void { var x = 1 }",
        "fn f(a: void) void {}",
        "const S = struct { x: void, };",
        "export fn f() void { var a: [2]i32; }",
        "const S = struct { x: i32, }; export fn f() void { var s: S; }",
        "export fn f() nope {}",
        "export fn f() i32 { return nope; }",
        "export fn f() i32 { return nope(); }",
        "export fn f() i32 { return std.nope(1); }",
        "export fn f() i32 { return std.abs; }",
        "export fn f() i32 { return std.abs(1, 2); }",
        "export fn f() void { wex.nope(); }",
        "export fn f() i32 { return wex.NOPE; }",
        "export fn f() void { wex.cls(); }",
        "fn g(a: i32) void {} export fn f() void { g(); }",
        "extern fn e(a: i32) void; export fn f() void { e(); }",
        "fn f(a: i32, a: i32) void {}",
        "export fn f() void { var x: i32 = 1; var x: i32 = 2; }",
        "const A = 1; const A = 2;",
        "const S = struct { x: i32, }; const S = struct { y: i32, };",
        "const A = 1; const A = struct { x: i32, };",
        "const A = struct { x: i32, }; const A = 1;",
        "var x: i32 = 0; var x: i32 = 0;",
        "const x = 1; var x: i32 = 0;",
        "const S = struct { x: i32, }; var S: i32 = 0;",
        "fn f() void {} fn f() void {}",
        "extern fn f() void; extern fn f() void;",
        "extern fn f() void; fn f() void {}",
        "const S = struct { x: i32, x: i32, };",
        "const S = struct { };",
        "const C = 1; export fn f() void { C = 2; }",
        "var a: [2]i32; export fn f() void { a = 1; }",
        "const S = struct { x: i32, }; var s: S; export fn f() void { s = 1; }",
        "var x: i32; export fn f() i32 { return x[0]; }",
        "var x: i32; export fn f() i32 { return x.y; }",
        "const S = struct { x: i32, }; var s: S; export fn f() i32 { return s.y; }",
        "const S = struct { x: i32, }; var a: [2]S; export fn f() i32 { return a[0]; }",
        "const S = struct { x: i32, }; var a: [2]S; export fn f() void { a[0] = 1; }",
        "var a: [2]i32; export fn f() i32 { return a[0].x; }",
        "export fn f() i32 { return v(); } extern fn v() void;",
        "extern fn v() void; export fn f() void { var x = v(); }",
        "extern fn v() void; export fn f() void { if (v()) {} }",
        "extern fn v() void; export fn f() void { wex.cls(v()); }",
        "export fn f() void { return 1; }",
        "export fn f() i32 { return; }",
        "export fn f() void { break; }",
        "export fn f() void { continue; }",
        "const A = B; const B = 1;",
        "const S = \"x\"; const A = S + 1;",
        "const A = 1 / 0;",
        "const A = 1 % 0;",
        "const A = 2147483648 + 0;",
        "var x: i32 = 2147483648;",
        "var x: i32 = f(); fn f() i32 { return 1; }",
        "var x: i32 = y; var y: i32 = 1;",
        "const A = .{ 256 };",
        "const A = .{ -1 };",
        "const S = \"x\"; const A = .{ S };",
        "var a: [2]i32 = .{ 1 };",
        "var a: [2]i32 = .{ 1, 2, 3 };",
        "var a: [2]i32 = 1;",
        "var a: [0]i32;",
        "var a: [-1]i32;",
        "var a: [16385]i32;",
        "var a: [16384]i32; var b: [1]i32;",
        "var a: [2]i32 = .{ 1, 2147483648 };",
        "var a: [16384]i32; export fn f() void { wex.text(\"x\", 0, 0, 1); }",
        "var s: S;",
        "const S = struct { x: i32, y: i32, }; var s: S = .{ .x = 1 };",
        "const S = struct { x: i32, }; var s: S = .{ .x = 1, .x = 2 };",
        "const S = struct { x: i32, }; var s: S = .{ .x = 1, .z = 2 };",
        "const S = struct { x: i32, }; var s: S = 1;",
        "const S = struct { x: i32, }; var a: [1]S = .{ 1 };",
        "const S = struct { x: i32, }; var a: [2]S = .{ .{ .x = 1 }, };",
        "export fn memory() void { wex.text(\"x\", 0, 0, 1); }",
    };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    for (cases, 0..) |src, idx| {
        const result = compileForTestQuiet(arena.allocator(), src);

        if (result) |_| {
            std.debug.print("case {d} unexpectedly compiled: {s}\n", .{ idx, src });

            return error.TestUnexpectedResult;
        } else |err| {
            try std.testing.expectEqual(error.Compile, err);
        }
    }
}
