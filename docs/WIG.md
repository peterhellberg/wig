# The Wig Language

Wig is a small, Zig-like language for writing carts for the `wex` fantasy
console. It is deliberately limited: every value is a 32-bit integer, structs
only describe global storage, and the wex host API is available without
declarations.

The reference implementation lives under `src/` (the CLI entry point is
`main.zig`). It lowers Wig to WAT
and also encodes the WebAssembly binary directly; `--wat` writes the
intermediate WAT when it is useful.

This document describes the language as implemented.

## 1. Source files

- Wig source files use the `.wig` extension.
- A source file is a sequence of top-level items.
- Source is read as UTF-8 bytes. Identifiers are ASCII only.
- Whitespace separates tokens.
- A line comment starts with `//` and runs to the end of the line. There are no
  block comments.

## 2. Lexical structure

### 2.1 Identifiers

```text
identifier = (ASCII letter | "_") , { ASCII letter | digit | "_" }
```

Identifiers are case-sensitive. The following words are reserved and cannot be
used as identifiers:

```text
const var fn export extern if else while return break continue
true false and or not wex std struct
```

Type names such as `i32` are contextual, not reserved.

### 2.2 Integer literals

Integer literals are written in decimal or hexadecimal:

```wig
0  42  1_000  0xFF  0xDEAD_BEEF
```

Underscores are ignored. Literals are stored internally as 64-bit values and
must fit in an `i32` when used in generated WebAssembly.

### 2.3 String literals

Strings are double-quoted byte sequences:

```wig
"HELLO"
"line one\nline two"
"\x01\x02\x03"
```

Supported escapes are `\n`, `\t`, `\r`, `\0`, `\\`, `\"` and `\xNN` with two
hexadecimal digits. A string may not contain a raw newline. Non-ASCII source
bytes are preserved.

Every string literal is stored in linear memory followed by a NUL byte, and the
expression evaluates to its `i32` memory address. Identical strings share one
data segment.

### 2.4 Operators and punctuation

```text
( ) { } [ ] : ; , . = + - * / % < > !
== != <= >= && || += -= *= /=
```

## 3. Types and values

The only runtime value type is `i32`, a signed 32-bit integer. The type names
`i32`, `u32` and `bool` are accepted in annotations and all map to the same
`i32` representation. `u32` does not currently enable unsigned operations.

`void` is meaningful only as a function result type. Parameter types may not be
void; a `void` annotation on a variable or constant is parsed but has no effect.

Type annotations on variables are optional and do not change representation.

## 4. Program structure

A program consists of top-level items:

```ebnf
program = { item } ;
item    = const_decl | struct_decl | global_var | function ;
```

At least one function is normally required for a useful cart.

### 4.1 Constants

```wig
const TILE = 16;
const MASK: i32 = 0xFF;
```

Constants are evaluated at compile time in source order. A constant
initializer may use integer literals, earlier constants, `wex` constants and
constant operators. It may also be a string or byte literal; such a constant
evaluates to its memory address when used. Forward references between
constants are not supported.

Top-level constants are compile-time values; they do not occupy WebAssembly
memory or globals.

### 4.2 Global variables

```wig
var score: i32 = 0;
var timer;
var embers: [5]i32;
```

Globals are mutable `i32` values. Their initializer must be a constant
expression. If omitted, the initial value is zero. Global variables live for the
whole lifetime of the cart.

A global may also be a fixed-size array of `i32`, written `[N]i32` where `N` is
a constant expression. Array elements are indexed with `a[i]` (also valid as an
assignment target). The index is checked at runtime: a negative index or one
past the end traps. Array globals live in the cart's linear memory, and the
array length must be between 1 and 16384.

An `i32` array can be initialized with a Zig-style list of exactly `N` constant
elements; without an initializer all elements start at zero:

```wig
var speeds: [4]i32 = .{ 1, 2, 3, 5 };
var grid: [64]i32;
```

Array locals and arrays in parameters or return values are not supported yet.

### 4.3 Structs

A struct is a named group of `i32` fields:

```wig
const Ember = struct {
    x: i32,
    y: i32,
    life: i32,
};

var embers: [5]Ember;
var solo: Ember;
```

Struct globals and arrays of structs live in linear memory and start at zero.
Fields are read and written with `.`:

```wig
embers[0].x = 40;
embers[0].life += 1;
solo.y = embers[0].x;
```

A struct global can be initialized with a named-field literal. Every field must
be listed exactly once, and the values are constant expressions:

```wig
var solo: Ember = .{ .x = 1, .y = 2, .life = 3, };
var embers: [2]Ember = .{
    .{ .x = 10, .y = 20, .life = 30, },
    .{ .x = 40, .y = 50, .life = 60, },
};
```

Structs are storage only for now: they cannot be locals, parameters or return
values, every field is `i32`, and struct initializers are only valid in global
declarations.

### 4.4 Functions

```wig
fn add(a: i32, b: i32) i32 {
    return a + b;
}

export fn update() void {
    // ...
}
```

- Parameters must have a type and are always `i32` values.
- The result type may be written after a colon (`: i32`) or directly after the
  parameter list (`i32`), matching Zig style. If omitted, the result is `void`.
- `export fn` exports the function under its source name. Ordinary functions
  are internal.
- Functions may be declared in any order and may call each other recursively.
- A non-exported function is not visible to the host.

For a wex cart, export the entry points the console expects:

```wig
export fn boot() void { }
export fn update() void { }
```

### 4.5 External functions

```wig
extern fn tone(freq: i32, duration: i32, volume: i32, flags: i32) void;
extern "console" fn clear(color: i32) void;
```

An `extern fn` declares a host import from WebAssembly module `"env"` with the
source name as the import field. It has no body and ends with `;`. The import is
only emitted if the function is actually called.

An optional module string before `fn` selects another WebAssembly import
module, as in `extern "console" fn clear(...)`. This lets a cart declare the host
API of a fantasy console other than wex and call those functions directly. The
import field is still the declared function name.

The standard wex API is already built in, so wex carts do not need to declare
it.

## 5. Statements

Statements appear inside blocks `{ ... }`.

```ebnf
statement =
      local_var
    | if_statement
    | while_statement
    | return_statement
    | break_statement
    | continue_statement
    | assignment
    | expression_statement
    | block
    | ";" ;
```

### 5.1 Local variables

```wig
var x: i32 = 10;
var y;
```

Local variables are scoped to the enclosing block. Without an initializer they
start at zero. A local may shadow a name from an outer scope; redeclaring the
same name in the same scope is an error.

### 5.2 Assignment

```wig
x = 10;
x += 2;
x -= 1;
x *= 3;
x /= 2;
```

The target may be a mutable local or global, an indexed array element or a
struct field (`a[i] = 1`, `solo.x += 2`). Assignment to a constant is an error.
There is no `%=` compound assignment and no assignment expression.

### 5.3 `if`

```wig
if (score > 100) {
    level = 2;
} else if (score > 50) {
    level = 1;
} else {
    level = 0;
}
```

The condition is any `i32`; zero is false and any non-zero value is true.
Parentheses around the condition are optional.

### 5.4 `while`

```wig
while (i < 10) {
    i += 1;
}
```

The condition is checked before every iteration. `break` exits the nearest
enclosing loop; `continue` jumps back to the loop's condition check.

### 5.5 `return`

```wig
return;
return value;
```

A `void` function may use `return;`. A non-void function must return a value.
Using the wrong form is a compile error.

The compiler does not prove that every path returns. If execution falls off the
end of a non-void function, the generated `unreachable` instruction traps.

### 5.6 Blocks and empty statements

A bare block introduces a scope:

```wig
{
    var temporary = 1;
}
```

A lone `;` is a no-op.

## 6. Expressions

Expressions produce `i32` values, except calls to `void` functions.

### 6.1 Primary expressions

```wig
42
0xFF
"hello"
.{ 0x01, 0xFF, }
true
false
name
foo(1, 2)
(1 + 2)
```

`true` is `1` and `false` is `0`.

`.{ ... }` is a static byte literal. Each item must be a constant expression
that evaluates to `0..255`; a trailing comma is allowed. Like a string literal,
it is stored in linear memory and evaluates to its `i32` address.

### 6.2 Unary operators

```wig
-x
!x
not x
```

`-` negates. `!` and `not` produce `1` when the operand is zero, otherwise `0`.

### 6.3 Binary operators

From lowest to highest precedence:

| Precedence | Operators |
| --- | --- |
| 1 | `or`, \|\| |
| 2 | `and`, && |
| 3 | `==`, `!=` |
| 4 | `<`, `<=`, `>`, `>=` |
| 5 | `+`, `-` |
| 6 | `*`, `/`, `%` |

All binary operators are left-associative.

`and`/`&&` and `or`/`||` short-circuit and always produce `0` or `1`.
Comparisons are signed and produce `0` or `1`.

Arithmetic uses WebAssembly `i32` semantics: operations wrap modulo 2^32.
Division truncates toward zero and remainder takes the sign of the dividend.
Division or remainder by zero traps at runtime.

### 6.4 Function calls

```wig
add(1, 2)
wex.cls(0)
update()
```

Arguments are evaluated left to right and are passed on the WebAssembly stack.
The number of arguments must match the function declaration.

A `void` call may be used as an expression statement. A `void` value may not be
used as an operand, argument, initializer or return value.

### 6.5 Standard math helpers

`std` provides a few integer helpers. They are expanded inline by the compiler,
not imported from the host:

```wig
std.abs(x)
std.min(a, b)
std.max(a, b)
std.clamp(v, lo, hi)
std.mod(v, n)
std.digits(n)
std.digit(n, place)
```

`std.clamp` returns `v` limited to the range `lo..hi` and requires `lo <= hi`.
`std.mod` is the mathematical modulo: the result has the sign of `n` (so it is
in `0..n-1` for `n > 0`), unlike `%` which takes the sign of the dividend. It
requires a nonzero `n`.
`std.abs` of the most negative `i32` returns that value unchanged, because its
true magnitude does not fit in `i32`.

`std.digits` counts the decimal digits of the magnitude, so zero has one digit
and the sign is never counted. `std.digit` returns the digit at `10^place` of the
magnitude, or `0` when `place` is negative or past the most significant digit.
For example, `std.digit(-1234, 1)` is `3`.

The helpers are listed by `wig builtins` together with the wex API.

## 7. Scopes and name resolution

- Function bodies, `if` branches, `while` bodies and bare blocks each introduce
  a scope.
- Parameters belong to the function body's outer scope.
- Lookup proceeds from the innermost scope outward, then globals and constants.
- Local variables may shadow parameters and globals in nested scopes.
- Functions have their own namespace: a function name does not conflict with a
  variable of the same name.
- The `wex` and `std` namespaces are reserved and are not normal variables.

## 8. Built-in wex API

The wex API is reached through the reserved `wex` namespace. There is no import
declaration. The current list is also available from `wig builtins`, together
with the std helpers.

For example:

```wig
wex.cls(0)
wex.pal(0, 0x0B1020)
if (wex.btn(wex.LEFT) != 0) { }
```

The following functions are imported from `"env"` when called:

```text
wex.cls(color: i32) void
wex.pset(x: i32, y: i32, color: i32) void
wex.rect(x: i32, y: i32, w: i32, h: i32, color: i32) void
wex.circ(x: i32, y: i32, r: i32, color: i32) void
wex.line(x0: i32, y0: i32, x1: i32, y1: i32, color: i32) void
wex.tri(x1: i32, y1: i32, x2: i32, y2: i32, x3: i32, y3: i32, color: i32) void
wex.blit(data: i32, x: i32, y: i32, w: i32, h: i32, key: i32) void
wex.pal(index: i32, rgb: i32) void
wex.text(s: i32, x: i32, y: i32, color: i32) void
wex.btn(button: i32) i32
wex.btnp(button: i32) i32
wex.mx() i32
wex.my() i32
wex.mbtn(button: i32) i32
```

The following constants are predefined:

```text
wex.WIDTH = 320    wex.HEIGHT = 180
wex.LEFT = 0       wex.RIGHT = 1
wex.UP = 2         wex.DOWN = 3
wex.Z = 4          wex.X = 5
```

A string literal can be passed wherever the host expects a pointer, including
`wex.text` and `wex.blit`. See `examples/tour.wig` for a cart that uses every
wex function and constant.

## 9. Memory and strings

A Wig module gets one 64 KiB WebAssembly memory page when it uses linear
memory: strings, byte literals, arrays or structs. Global array and struct
storage is reserved first, starting at offset `0`; string and byte-literal data
follows it, is NUL-terminated, and identical entries are deduplicated. The
total must fit within 64 KiB.

There are no slices, general pointers or array locals in the language itself.
String and byte literals are the only expressions that evaluate to a memory
address; arrays and structs are accessed by name and index.

## 10. Complete grammar

EBNF notation: `{ x }` means zero or more repetitions, `[ x ]` means optional,
`|` means choice, and adjacent items are concatenated.

```ebnf
program     = { item } EOF ;
item        = const_decl | struct_decl | global_var | function ;

const_decl  = "const" IDENT [ ":" type ] "=" expr ";" ;
struct_decl = "const" IDENT "=" "struct" "{" [ field { "," field } [ "," ] ] "}" ";" ;
field       = IDENT ":" type ;
global_var  = "var" IDENT [ ":" global_type ] [ "=" expr ] ";" ;
global_type = value_type | "[" expr "]" value_type ;
value_type  = type | IDENT ;

function    = [ "export" ] "fn" IDENT "(" [ params ] ")" [ result ] block
            | "extern" [ STRING ] "fn" IDENT "(" [ params ] ")" [ result ] ";" ;
params      = param { "," param } ;
param       = IDENT ":" type ;
result      = ":" type | type ;

type        = "i32" | "u32" | "bool" | "void" ;

block       = "{" { statement } "}" ;

statement   = local_var
            | if_statement
            | while_statement
            | return_statement
            | "break" ";"
            | "continue" ";"
            | assignment
            | expr_statement
            | block
            | ";" ;

local_var   = "var" IDENT [ ":" type ] [ "=" expr ] ";" ;

if_statement = "if" expr block [ "else" ( if_statement | block ) ] ;
while_statement = "while" expr block ;
return_statement = "return" [ expr ] ";" ;

assignment  = IDENT [ "[" expr "]" ] [ "." IDENT ] ( "=" | "+=" | "-=" | "*=" | "/=" ) expr ";" ;
expr_statement = expr ";" ;

expr        = or_expr ;
or_expr     = and_expr { ( "or" | "||" ) and_expr } ;
and_expr    = equality { ( "and" | "&&" ) equality } ;
equality    = comparison { ( "==" | "!=" ) comparison } ;
comparison  = additive { ( "<" | "<=" | ">" | ">=" ) additive } ;
additive    = multiplicative { ( "+" | "-" ) multiplicative } ;
multiplicative = unary { ( "*" | "/" | "%" ) unary } ;
unary       = ( "-" | "!" | "not" ) unary | primary ;

primary     = INT
            | STRING
            | bytes_literal
            | struct_literal
            | "true"
            | "false"
            | wex_access
            | std_access
            | IDENT [ "[" expr "]" ] [ "." IDENT ]
            | IDENT "(" [ expr { "," expr } ] ")"
            | "(" expr ")" ;

bytes_literal  = "." "{" [ expr { "," expr } [ "," ] ] "}" ;
struct_literal = "." "{" [ field_init { "," field_init } [ "," ] ] "}" ;
field_init     = "." IDENT "=" expr ;

wex_access  = "wex" "." IDENT [ "(" [ expr { "," expr } ] ")" ] ;
std_access  = "std" "." IDENT "(" [ expr { "," expr } ] ")" ;
```

A trailing comma is accepted in parameter lists, call arguments, struct fields
and initializer lists.

## 11. Examples

A small wex cart:

```wig
var x: i32 = 160;
var y: i32 = 90;
var dx: i32 = 2;
var dy: i32 = 1;

export fn boot() void {
    wex.pal(0, 0x0B1020);
    wex.pal(10, 0x5FC9F8);
    wex.pal(12, 0xF4F4F4);
}

export fn update() void {
    wex.cls(0);

    x += dx;
    y += dy;

    if (x < 8 or x > wex.WIDTH - 8) {
        dx = 0 - dx;
    }
    if (y < 24 or y > wex.HEIGHT - 8) {
        dy = 0 - dy;
    }

    wex.circ(x, y, 6, 10);
    wex.text("WIG ON WEX", 116, 4, 12);

    if (wex.btnp(wex.Z) != 0) {
        dx = 0 - dx;
        dy = 0 - dy;
    }
}
```

A pure function:

```wig
export fn fact(n: i32) i32 {
    var result: i32 = 1;
    while (n > 1) {
        result *= n;
        n -= 1;
    }
    return result;
}
```

## 12. Compiler

Build the compiler from the repository root. The `Makefile` wraps the common
tasks:

```sh
make          # native build
make install  # install to $(HOME)/.local/bin/wig
make wii      # cross-build to zig-out/wii/bin/wig
make test     # check examples and run the Wig smoke test
make clean
```

Or call Zig directly:

```sh
zig build
zig build test
```

Cross-compile the compiler for a Wii running NetBSD:

```sh
zig build -Dtarget=powerpc-netbsd.11.0 -Dcpu=750 -Doptimize=ReleaseFast
```

Compile a cart:

```sh
wig examples/bounce.wig -o examples/bounce.wasm
```

Write the intermediate WAT as well:

```sh
wig examples/bounce.wig -o examples/bounce.wasm --wat examples/bounce.wat
```

Print WAT to standard error:

```sh
wig examples/bounce.wig -o /tmp/bounce.wasm --print-wat
```

Check a source file without writing any output:

```sh
wig check examples/bounce.wig
```

Compile and run a cart:

```sh
wig run examples/bounce.wig
```

`wig run` uses the runner in `WIG_RUN`, or the first of `wex`, `nex` and `vex`
found in `PATH`. A `.wasm` input is already compiled, so it is run as-is:

```sh
wig run examples/bounce.wasm
```

Print the built-in APIs:

```sh
wig builtins
```

Create a starter cart:

```sh
wig init mygame
# writes mygame.wig

wig init examples/mygame
# creates examples/ and writes examples/mygame.wig
```

Vim/Neovim syntax highlighting and completion for `wex.*` and `std.*` are
provided by the runtime files under `editors/`. After `wex.` or `std.`, `<Tab>` opens completion,
`<Tab>`/`<S-Tab>` move through the list and `<CR>` accepts. The editor files
also map `§` to show the signature under the cursor.

## 13. Limits

Wig intentionally has no:

- floating-point values
- enums, unions or general user-defined types (structs are limited to `i32`-field globals)
- slices or general pointers; arrays are limited to fixed-size globals of `i32` or structs
- string variables or string operations beyond literals
- `for`, `switch`, `match`, `defer`, `comptime`, exceptions or generics
- bitwise operators or shifts
- unsigned arithmetic
- closures or function values
- modules or imports other than the built-in wex namespace and `extern fn`
- local constants

These limits keep both the language and the compiler small enough to run on
the Wii.
