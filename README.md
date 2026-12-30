# Wig

**A small, Zig-like language for wex carts.**

Wig compiles `.wig` source directly to WebAssembly. It is intentionally
minimal: i32 values, functions, globals, locals, control flow, fixed-size global
arrays and structs, and the built-in wex host API. There are no pointers,
slices or first-class aggregate values.

> [!NOTE]
> Wig emits WebAssembly itself. `wat2wasm` is not required; 
>   WAT output is available with `--wat` for inspection or debugging.

## Requirements

- Zig 0.17.1 or compatible
- `make` (optional, for the convenience targets)
- Vim or Neovim (optional, for editor support)
- Node.js and npm (for the web playground)

## Build

```sh
zig build
```

The compiler is written to `zig-out/bin/wig`.

Install it into `~/.local/bin`:

```sh
make install
```

> [!TIP]
> Override the install location with `make install PREFIX=/usr/local` or
> `make install BINDIR=$HOME/bin`.

## Quick start

Create a starter cart:

```sh
wig init mygame
```

This writes `mygame.wig` with a small, working wex cart. The name may include
directories, and missing ones are created: `wig init examples/mygame` writes
`examples/mygame.wig`.

Compile it:

```sh
wig mygame.wig -o mygame.wasm
```

> [!TIP]
> The output flag is optional: `wig mygame.wig` writes
> `mygame.wasm` next to the source.

Check it without writing output:

```sh
wig check mygame.wig
```

List the built-in APIs:

```sh
wig builtins
```

## CLI

| Command | Purpose |
| --- | --- |
| `wig cart.wig -o cart.wasm` | Compile a cart |
| `wig cart.wig` | Compile to `cart.wasm` |
| `wig cart.wig -o cart.wasm --wat cart.wat` | Also write WAT |
| `wig cart.wig -o cart.wasm --print-wat` | Print WAT to stderr |
| `wig check cart.wig` | Parse and compile without writing output |
| `wig run cart.wig` | Compile and run the cart |
| `wig cart.wasm` | Run a compiled cart |
| `wig builtins` | Print wex and std functions and constants |
| `wig init mygame` | Create `mygame.wig` from the starter cart |

`wig init` refuses to overwrite an existing file. A name ending in `.wig` is
used as-is; other names get the extension appended. Missing parent directories
are created.

`wig run` executes the runner named by `WIG_RUN`, or the first of `wex`, `nex`
and `vex` found in `PATH`.

## Language

A small cart:

```zig
var x: i32 = 160;
var dx: i32 = 2;

export fn boot() void {
    wex.pal(0, 0x101820);
    wex.pal(10, 0x5FC9F8);
}

export fn update() void {
    wex.cls(0);

    x += dx;
    if (x < 8 or x > wex.WIDTH - 8) {
        dx = 0 - dx;
    }

    wex.circ(x, 90, 6, 10);
    wex.text("WIG", 4, 4, 12);

    if (wex.btnp(wex.Z) != 0) {
        dx = 0 - dx;
    }
}
```

Supported features include:

- i32 values, `void` function results
- global and local variables
- functions, parameters, recursion
- `if`/`else`, `while`, `break`, `continue`, `return`
- arithmetic, comparisons, short-circuiting `and`/`or`
- string and byte literals (`"..."` and `.{ ... }`) stored in linear memory
- fixed-size global arrays (`[N]i32`) and `i32`-field structs
- host function imports with `extern fn` (default module `env`, or a custom
  module name such as `extern "console" fn ...`)
- the `wex` namespace for the host API and `std` math helpers

> [!NOTE]
> Aggregate support is limited: fixed-size `i32` arrays and `i32`-field structs
> as globals only. There are no pointers, slices, array locals, or struct values
> in parameters or returns. Every runtime value is an `i32`, or `void` for a
> function result.

### wex API

Drawing:

- `wex.cls`, `wex.pset`, `wex.rect`, `wex.circ`, `wex.line`
- `wex.tri`, `wex.blit`, `wex.pal`, `wex.text`

Input:

- `wex.btn`, `wex.btnp`
- `wex.mx`, `wex.my`, `wex.mbtn`

Constants:

- `wex.WIDTH`, `wex.HEIGHT`
- `wex.LEFT`, `wex.RIGHT`, `wex.UP`, `wex.DOWN`, `wex.Z`, `wex.X`

See [`docs/WIG.md`](docs/WIG.md) for the full language specification.

## Examples

- [`examples/bounce.wig`](examples/bounce.wig) - a small bouncing-orb cart
- [`examples/ember_moth.wig`](examples/ember_moth.wig) - a cozy campfire game
- [`examples/tour.wig`](examples/tour.wig) - uses every wex builtin
- [`examples/extern.wig`](examples/extern.wig) - declares its own host API with extern functions
- [`examples/smoke.wig`](examples/smoke.wig) - a pure-Wig smoke test

Compile the examples:

```sh
wig examples/bounce.wig -o examples/bounce.wasm
```

## Editor support

[`editors/`](editors/) is a Vim/Neovim runtime directory providing filetype
detection, syntax highlighting, `wex.*` completion, signature help,
buffer-local insert mappings and `zig fmt` formatting when Zig is installed.

Add it to `runtimepath`. From Vim:

```vim
set runtimepath+=/path/to/wig/editors
```

From Neovim's `init.lua`:

```lua
vim.opt.runtimepath:append("/path/to/wig/editors")
```

Restart the editor, then open a `.wig` file. For the Wii's Vim, add the same
`runtimepath` line to `.vimrc` or copy the subdirectories under `~/.vim`.

> [!TIP]
> The editor files map `§` to signature help and buffer-local
> `<Tab>`/`<S-Tab>`/`<CR>` completion keys; these only apply in `.wig` buffers.

## Web playground

The `web/` directory builds a static documentation and playground site. It
generates HTML from `docs/WIG.md` and boots a small Linux shell in the browser
with [unkernel](https://github.com/pithings/unkernel). Wig is mounted at
`/home/user/wig`, and the guest's `run` command executes compiled carts in the
page with [vex.js](https://github.com/peterhellberg/vex).

```sh
make web
```

The first build installs the npm dependencies, downloads the Alpine guest
image, cross-builds Wig for `aarch64-linux-musl`, and writes the site to
`web/dist/`.

Files you create under `/home/user/wig` are saved in the browser's
IndexedDB, so they survive a reload. The bundled compiler, examples and docs
always come from the current deployment. The trash button in the terminal
header clears the saved files. In the guest, `download <file>` saves a file
under `/home/user/wig` to the browser's downloads.

- `make web-deps` installs the npm dependencies
- `make web-dev` runs the playground locally with Vite
- `make web` builds the complete static site

The site is deployed to
[peterhellberg.github.io/wig](https://peterhellberg.github.io/wig/) by
`.github/workflows/pages.yml`.

## Cross-compiling for the Wii

Wig can be cross-compiled for NetBSD on the Wii:

```sh
zig build -Dtarget=powerpc-netbsd.11.0 -Dcpu=750 -Doptimize=ReleaseFast
```

Or:

```sh
make wii
```

The result is written to `zig-out/wii/bin/wig`.

> [!IMPORTANT]
> This cross-compiles the Wig compiler itself for NetBSD/powerpc. The carts it
> produces are ordinary `.wasm` files and are independent of the host target.

## Make targets

| Target | Purpose |
| --- | --- |
| `make` | Native build |
| `make install` | Install to `$(HOME)/.local/bin/wig` |
| `make wii` | Cross-build for `powerpc-netbsd`, CPU 750 |
| `make test` | Run unit tests and check the examples |
| `make fmt` | Run `wzl -w`, then `zig fmt` |
| `make web` | Build the static docs and browser playground |
| `make web-dev` | Run the browser playground locally with Vite |
| `make web-deps` | Install the web dependencies |
| `make release` | Build Linux, Wii, Windows and macOS release archives |
| `make release-linux` | Build the Linux archive |
| `make release-wii` | Build the NetBSD/powerpc archive |
| `make release-windows` | Build the Windows archive |
| `make release-macos` | Build the macOS archive |
| `make clean` | Remove build, release and generated web artifacts |

> [!TIP]
> `make test` is the quickest pre-commit check: it compiles the examples and
> runs the pure-Wig smoke test.

## Project layout

```
.
├── .github/workflows/
│   ├── ci.yml
│   └── pages.yml
├── .gitignore
├── LICENSE
├── README.md
├── build.zig
├── Makefile
├── docs/
│   └── WIG.md
├── editors/
│   ├── autoload/wig.vim
│   ├── ftdetect/wig.vim
│   ├── ftplugin/wig.vim
│   └── syntax/wig.vim
├── examples/
│   ├── bounce.wig
│   ├── ember_moth.wig
│   ├── tour.wig
│   └── smoke.wig
├── web/
│   ├── index.html
│   ├── package.json
│   ├── src/main.ts
│   ├── src/style.css
│   ├── tsconfig.json
│   └── vite.config.ts
└── src/
    ├── main.zig       CLI driver
    ├── common.zig     Shared context and tokens
    ├── lexer.zig      Lexer
    ├── ast.zig        AST types
    ├── parser.zig     Parser
    ├── wex_api.zig    wex builtin definitions
    ├── wasm.zig       Binary encoding helpers
    └── compiler.zig   WAT generation and WASM encoding
```
