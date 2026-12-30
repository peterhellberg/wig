import { FitAddon } from "@xterm/addon-fit";
import { Terminal } from "@xterm/xterm";
import { MemoryFs, createKernel, type HostCommandContext } from "unkernel/web";

import { resetFiles, restoreFiles, watchFiles } from "./storage";
import { startBytes } from "./vex";
import "@xterm/xterm/css/xterm.css";
import "./style.css";

const WIG_ROOT = "/home/user/wig";

// vi's `:!` runs a non-interactive shell, which does not see the interactive
// shell functions set up at boot. These scripts shadow the host commands
// instead ('.' is first on PATH) so `:!run %` also compiles .wig sources.
const runScript = `#!/bin/sh
case "$1" in
*.wig) f="\${1%.wig}.wasm"; ${WIG_ROOT}/wig "$1" -o "$f" && exec /run/kw/bin/run "$f" ;;
*) exec /run/kw/bin/run "$@" ;;
esac
`;

const callScript = `#!/bin/sh
case "$1" in
*.wig) f="\${1%.wig}.wasm"; ${WIG_ROOT}/wig "$1" -o "$f" && shift && exec /run/kw/bin/call "$f" "$@" ;;
*) exec /run/kw/bin/call "$@" ;;
esac
`;

const terminalElement = document.getElementById("terminal");
const statusElement = document.getElementById("status");
const cartStatusElement = document.getElementById("cart-status");
const screenElement = document.getElementById("screen");
const screenFullscreenButton = document.getElementById("screen-fullscreen");
const terminalFullscreenButton = document.getElementById("terminal-fullscreen");
const resetButton = document.getElementById("reset-files");
let stopSaving: (() => Promise<void>) | undefined;

function addFullscreenButton(
  button: HTMLElement | null,
  target: HTMLElement | null,
): void {
  if (!document.fullscreenEnabled) {
    button?.remove();
    return;
  }

  button?.addEventListener("click", () => {
    if (!target) return;

    if (document.fullscreenElement === target) {
      void document.exitFullscreen();
    } else {
      void target.requestFullscreen().catch(() => {});
    }
  });
}

addFullscreenButton(screenFullscreenButton, screenElement);
addFullscreenButton(terminalFullscreenButton, terminalElement);

// vex.js calls preventDefault() on pointerdown, which suppresses the
// browser's default focus-on-click, so focus the canvas explicitly.
screenElement?.addEventListener("pointerdown", (event) => {
  if (event.currentTarget instanceof HTMLElement) event.currentTarget.focus();
});

// Esc or Q hands the keyboard back to the terminal, so the cart output can be
// left without reaching for the mouse.
screenElement?.addEventListener("keydown", (event) => {
  if (event.key === "Escape" || event.key === "q" || event.key === "Q") {
    event.preventDefault();
    term.focus();
  }
});

if (!terminalElement) {
  throw new Error("missing #terminal element");
}

const term = new Terminal({
  cursorBlink: true,
  fontFamily:
    '"Source Code Pro", ui-monospace, SFMono-Regular, Menlo, Consolas, monospace',
  fontSize: 14,
  theme: {
    background: "#131313",
    foreground: "#ddddc5",
    cursor: "#ffb371",
    selectionBackground: "#353534",
    black: "#353534",
    red: "#d35737",
    green: "#97a950",
    yellow: "#f9cf75",
    blue: "#44677f",
    magenta: "#c5b5ec",
    cyan: "#88c5e8",
    white: "#fefefe",
    brightBlack: "#626566",
    brightRed: "#d35737",
    brightGreen: "#c1d64f",
    brightYellow: "#ffd366",
    brightBlue: "#7492cf",
    brightMagenta: "#cdc0ff",
    brightCyan: "#90d2f6",
    brightWhite: "#f9f9f4",
  },
});

const fit = new FitAddon();
term.loadAddon(fit);
term.open(terminalElement);
fit.fit();

const helperTextarea = terminalElement.querySelector<HTMLTextAreaElement>(
  "textarea.xterm-helper-textarea",
);
helperTextarea?.setAttribute("autocomplete", "off");

// Some mobile IMEs (WebKit on Sailfish, for example) hand xterm the whole
// composition buffer on every key, so the shell receives "a", "ab", "abc"
// instead of "a", "b", "c". When xterm emits exactly the textarea's buffer,
// forward only the part that has not been sent yet.
// shortcut: assumes edits happen at the end of the buffer; a mid-line IME
// edit would need the textarea's selection, upgrade if that matters.
let compositionUntil = 0;
let lastCompositionValue = "";

const noteComposition = (): void => {
  compositionUntil = performance.now() + 250;
};

helperTextarea?.addEventListener("compositionstart", noteComposition);
helperTextarea?.addEventListener("compositionupdate", noteComposition);
helperTextarea?.addEventListener("compositionend", noteComposition);
helperTextarea?.addEventListener("input", (event) => {
  if ((event as InputEvent).inputType === "insertCompositionText") {
    noteComposition();
  }
});

function reconcileComposition(data: string): string {
  const value = helperTextarea?.value;
  if (value === undefined) return data;

  const composing = performance.now() < compositionUntil;
  if (composing && data === value) {
    let common = 0;
    while (
      common < lastCompositionValue.length &&
      common < value.length &&
      lastCompositionValue[common] === value[common]
    ) {
      common += 1;
    }
    const delta =
      "\x7f".repeat(lastCompositionValue.length - common) + value.slice(common);
    lastCompositionValue = value;
    return delta;
  }

  if (composing) lastCompositionValue = value;
  if (/[\r\n\x03]/.test(data)) lastCompositionValue = "";
  return data;
}

window.addEventListener("resize", () => fit.fit());
document.addEventListener("fullscreenchange", () => {
  requestAnimationFrame(() => {
    fit.fit();
    if (document.fullscreenElement === terminalElement) term.focus();
  });
});

function setStatus(text: string): void {
  if (statusElement) statusElement.textContent = text;
}

function setCartStatus(text: string): void {
  if (cartStatusElement) cartStatusElement.textContent = text;
}

resetButton?.addEventListener("click", () => {
  if (!window.confirm("Delete the files saved in this browser?")) return;

  void (async () => {
    try {
      await stopSaving?.();
      stopSaving = undefined;
      await resetFiles();
      window.location.reload();
    } catch (error) {
      setStatus(`Could not reset saved files: ${String(error)}`);
    }
  })();
});

function hasJspi(): boolean {
  const wasm = WebAssembly as typeof WebAssembly & {
    Suspending?: unknown;
    promising?: unknown;
  };
  return (
    typeof wasm.Suspending === "function" &&
    typeof wasm.promising === "function"
  );
}

function showUnsupported(): void {
  setStatus("This browser can't run the playground");

  const host = document.getElementById("terminal");
  if (!host) return;

  host.classList.add("unsupported");
  const notice = document.createElement("div");
  notice.className = "terminal-notice";
  notice.setAttribute("role", "status");
  notice.innerHTML = `
    <svg viewBox="0 0 48 48" aria-hidden="true">
      <rect x="6" y="9" width="36" height="24" rx="3.5" />
      <path d="M19 40h10M24 33v7" />
      <path class="slash" d="M12 31 36 11" />
    </svg>
    <h2>This browser can't run the playground</h2>
    <p>The Linux guest needs WebAssembly JSPI, which this browser doesn't support yet.</p>
    <p>Try a recent desktop browser instead.</p>
  `;
  host.append(notice);
}

async function get(path: string): Promise<Response> {
  const response = await fetch(new URL(path, document.baseURI));
  if (!response.ok) {
    throw new Error(`${path}: ${response.status} ${response.statusText}`);
  }
  return response;
}

function resolveWorkPath(
  ctx: HostCommandContext,
  name: string,
  work: MemoryFs,
): { fsPath: string; target: string } {
  const cwd = ctx.cwd.endsWith("/") ? ctx.cwd : `${ctx.cwd}/`;
  const target = decodeURIComponent(new URL(name, `file://${cwd}`).pathname);

  if (!target.startsWith(`${WIG_ROOT}/`)) {
    throw new Error(`only files under ${WIG_ROOT} can be used`);
  }

  const fsPath = target.slice(WIG_ROOT.length);
  if (!work.exists(fsPath)) {
    throw new Error(`${target}: no such file`);
  }

  return { fsPath, target };
}

async function runCart(ctx: HostCommandContext, work: MemoryFs): Promise<string> {
  const name = ctx.args[0] ?? "bounce.wasm";
  const { fsPath, target } = resolveWorkPath(ctx, name, work);

  let loaded: boolean;
  try {
    loaded = await startBytes(work.readFile(fsPath));
  } catch (error) {
    if (String(error).includes("no update() export")) {
      throw new Error(
        `${target}: no update() export (not a cart); use \`call ${name} <function> [args...]\` instead`,
      );
    }
    throw error;
  }

  if (!loaded) {
    throw new Error(`${target}: the cart was replaced before it started`);
  }

  if (screenElement instanceof HTMLElement) screenElement.focus();
  setCartStatus(`running ${name}`);

  return `Running ${target} on the canvas.\n`;
}

async function writeError(
  ctx: HostCommandContext,
  message: string,
): Promise<number> {
  const writer = ctx.stderr.getWriter();
  try {
    await writer.write(new TextEncoder().encode(`${message}\n`));
  } finally {
    writer.releaseLock();
  }
  return 1;
}

async function downloadFile(
  ctx: HostCommandContext,
  work: MemoryFs,
): Promise<string> {
  const name = ctx.args[0];
  if (!name) throw new Error("usage: download <file>");

  const { fsPath, target } = resolveWorkPath(ctx, name, work);
  const data = new Uint8Array(work.readFile(fsPath));
  const url = URL.createObjectURL(
    new Blob([data], { type: "application/octet-stream" }),
  );
  const link = document.createElement("a");
  link.href = url;
  link.download = fsPath.split("/").pop() || "download";
  document.body.append(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 60_000);

  return `Downloading ${target}\n`;
}

async function callExport(
  ctx: HostCommandContext,
  work: MemoryFs,
): Promise<string | number> {
  const name = ctx.args[0] ?? "smoke.wasm";

  try {
    const { fsPath, target } = resolveWorkPath(ctx, name, work);
    const fn = ctx.args[1];

    let instance: WebAssembly.Instance;
    try {
      // The lib types this as Instance for byte input, but engines return
      // { module, instance } there.
      const result = (await WebAssembly.instantiate(
        work.readFile(fsPath),
      )) as WebAssembly.Instance | { instance: WebAssembly.Instance };
      instance =
        result instanceof WebAssembly.Instance ? result : result.instance;
    } catch (error) {
      throw new Error(`${String(error)} (wex carts need run instead)`, {
        cause: error,
      });
    }

    if (!fn) {
      return `Exports: ${Object.keys(instance.exports).join(" ")}\n`;
    }

    const exported = instance.exports[fn];
    if (typeof exported !== "function") {
      throw new Error(`${target}: no function export "${fn}"`);
    }

    const args = ctx.args.slice(2).map((arg) => {
      const value = Number(arg);
      if (!Number.isFinite(value)) {
        throw new Error(`${fn}: "${arg}" is not a number`);
      }
      return value;
    });

    if (args.length !== exported.length) {
      throw new Error(
        `${fn}: expects ${exported.length} argument(s), got ${args.length}`,
      );
    }

    const result = (exported as (...args: number[]) => unknown)(...args);
    return `${fn}${result === undefined ? "" : ` = ${String(result)}`}\n`;
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    return writeError(ctx, `Calling ${name} failed: ${message}`);
  }
}

async function boot(): Promise<void> {
  if (!hasJspi()) {
    showUnsupported();
    return;
  }

  setStatus("Downloading the Wig toolchain…");

  const wig = new Uint8Array(await (await get("tools/bin/wig")).arrayBuffer());
  const [bounce, tour, smoke, ember, language] = await Promise.all([
    get("examples/bounce.wig").then((response) => response.text()),
    get("examples/tour.wig").then((response) => response.text()),
    get("examples/smoke.wig").then((response) => response.text()),
    get("examples/ember_moth.wig").then((response) => response.text()),
    get("docs/WIG.md").then((response) => response.text()),
  ]);
  const work = new MemoryFs({
    wig,
    run: runScript,
    call: callScript,
    "bounce.wig": bounce,
    "tour.wig": tour,
    "smoke.wig": smoke,
    "ember_moth.wig": ember,
    "WIG.md": language,
  });

  setStatus("Restoring your files…");
  try {
    await restoreFiles(work);
  } catch (error) {
    console.warn("wig playground: saved files are unavailable:", error);
  }
  stopSaving = watchFiles(work);

  setStatus("Booting Linux…");

  const vm = await createKernel({
    distro: {
      kind: "http",
      url: new URL("distros/alpine.erofs", document.baseURI).href,
      // GitHub Pages edge nodes disagree on the image's ETag, which makes
      // the prefetch look like the image changed under us.
      ignoreValidator: true,
    },
    mounts: {
      [WIG_ROOT]: work,
    },
    commands: {
      run: (ctx) => runCart(ctx, work),
      call: (ctx) => callExport(ctx, work),
      download: (ctx) => downloadFile(ctx, work),
    },
  });

  setStatus("Starting a shell…");

  const pty = await vm.spawn(undefined, undefined, {
    cols: term.cols,
    rows: term.rows,
    term: "xterm-256color",
  });

  // Hide the shell's boot commands: they are typed into the pty, so they
  // would otherwise flash on screen before `clear`. The terminal is shown
  // again once the clear has run (the marker below), just before `ls`.
  terminalElement?.classList.add("booting");
  const bootMarker = "\x1e";
  const decoder = new TextDecoder();
  let booted = false;

  void pty.output
    .pipeTo(
      new WritableStream<Uint8Array>({
        write(chunk) {
          if (!booted) {
            const text = decoder.decode(chunk, { stream: true });
            const at = text.indexOf(bootMarker);
            if (at < 0) return;
            booted = true;
            terminalElement?.classList.remove("booting");
            term.write(text.slice(at + 1));
            term.focus();
            return;
          }
          term.write(chunk);
        },
      }),
    )
    .catch((error: unknown) => {
      terminalElement?.classList.remove("booting");
      term.writeln(`\r\n[output error] ${String(error)}`);
    });

  term.onData((data) => {
    void pty.write(reconcileComposition(data));
  });
  term.onResize(({ cols, rows }) => pty.resize(cols, rows));

  await pty.write(`cd ${WIG_ROOT}\n`);
  await pty.write("chmod +x wig run call 2>/dev/null || sudo chmod +x wig run call\n");
  await pty.write("export PATH=.:$PATH\n");
  await pty.write(
    "export LS_COLORS='di=01;34:ln=01;36:ex=01;32'\n",
  );
  await pty.write("alias ls='ls --color=auto'\n");
  // BusyBox vi only reads ~/.exrc if it is not group/world writable.
  await pty.write(`cat > ~/.exrc <<'EOF'
set tabstop=4
set expandtab
set autoindent
set showmatch
EOF
chmod 600 ~/.exrc
`);
  // The host runs carts here, so `wig run` is just `run`.
  await pty.write(
    'wig() { case "$1" in run) shift; run "$@" ;; *) command wig "$@" ;; esac; }\n',
  );
  await pty.write(
    "sudo rm -f /usr/lib/kw/bin/bun /usr/lib/kw/bin/bunx /usr/lib/kw/bin/claude /usr/lib/kw/bin/fx /usr/lib/kw/bin/node /usr/lib/kw/bin/npm /usr/lib/kw/bin/npx /usr/lib/kw/bin/opencode /usr/lib/kw/bin/uv /usr/lib/kw/bin/uvx\n",
  );
  await pty.write("clear\n");
  await pty.write(`printf '\\036'\n`);
  await pty.write("wig\n");
  await pty.write("ls\n");

  setStatus("Running");
}

boot().catch((error: unknown) => {
  setStatus("Failed to boot");
  terminalElement?.classList.remove("booting");
  term.writeln(`\r\n[boot error] ${String(error)}`);
});
