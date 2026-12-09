import { FitAddon } from "@xterm/addon-fit";
import { Terminal } from "@xterm/xterm";
import { MemoryFs, createKernel, type HostCommandContext } from "unkernel/web";

import { startBytes } from "./vex";
import "@xterm/xterm/css/xterm.css";
import "./style.css";

const WIG_ROOT = "/home/user/wig";

const terminalElement = document.getElementById("terminal");
const statusElement = document.getElementById("status");
const cartStatusElement = document.getElementById("cart-status");
const screenElement = document.getElementById("screen");

if (!terminalElement) {
  throw new Error("missing #terminal element");
}

const term = new Terminal({
  cursorBlink: true,
  fontFamily:
    '"Source Code Pro", ui-monospace, SFMono-Regular, Menlo, Consolas, monospace',
  fontSize: 14,
  theme: {
    background: "#1b1b1b",
    foreground: "#e6e6e4",
    cursor: "#a8d46a",
    selectionBackground: "#3a3a38",
  },
});

const fit = new FitAddon();
term.loadAddon(fit);
term.open(terminalElement);
fit.fit();

window.addEventListener("resize", () => fit.fit());

function setStatus(text: string): void {
  if (statusElement) statusElement.textContent = text;
}

function setCartStatus(text: string): void {
  if (cartStatusElement) cartStatusElement.textContent = text;
}

async function get(path: string): Promise<Response> {
  const response = await fetch(new URL(path, document.baseURI));
  if (!response.ok) {
    throw new Error(`${path}: ${response.status} ${response.statusText}`);
  }
  return response;
}

async function runCart(ctx: HostCommandContext, work: MemoryFs): Promise<string> {
  const name = ctx.args[0] ?? "bounce.wasm";
  const cwd = ctx.cwd.endsWith("/") ? ctx.cwd : `${ctx.cwd}/`;
  const target = decodeURIComponent(new URL(name, `file://${cwd}`).pathname);

  if (!target.startsWith(`${WIG_ROOT}/`)) {
    throw new Error(`run: only files under ${WIG_ROOT} can be run`);
  }

  const fsPath = target.slice(WIG_ROOT.length);
  if (!work.exists(fsPath)) {
    throw new Error(`run: ${target}: no such file`);
  }

  const loaded = await startBytes(work.readFile(fsPath));
  if (!loaded) {
    throw new Error(`run: ${target}: could not start cart`);
  }

  if (screenElement instanceof HTMLElement) screenElement.focus();
  setCartStatus(`running ${name}`);

  return `Running ${target} on the canvas.\n`;
}

async function boot(): Promise<void> {
  setStatus("Downloading the Wig toolchain…");

  const wig = new Uint8Array(await (await get("tools/bin/wig")).arrayBuffer());
  const example = await (await get("examples/bounce.wig")).text();
  const work = new MemoryFs({
    wig,
    "bounce.wig": example,
  });

  setStatus("Booting Linux…");

  const vm = await createKernel({
    distro: new URL("distros/alpine.erofs", document.baseURI).href,
    mounts: {
      [WIG_ROOT]: work,
    },
    commands: {
      run: (ctx) => runCart(ctx, work),
    },
  });

  setStatus("Starting a shell…");

  const pty = await vm.spawn(undefined, undefined, {
    cols: term.cols,
    rows: term.rows,
    term: "xterm-256color",
  });

  void pty.output
    .pipeTo(
      new WritableStream<Uint8Array>({
        write(chunk) {
          term.write(chunk);
        },
      }),
    )
    .catch((error: unknown) => {
      term.writeln(`\r\n[output error] ${String(error)}`);
    });

  term.onData((data) => {
    void pty.write(data);
  });
  term.onResize(({ cols, rows }) => pty.resize(cols, rows));

  await pty.write(`cd ${WIG_ROOT}\n`);
  await pty.write("chmod +x wig 2>/dev/null || sudo chmod +x wig\n");
  await pty.write("export PATH=.:$PATH\n");
  await pty.write("clear\n");
  await pty.write("printf '\\033[1;33mWig playground\\033[0m\\nTry: wig builtins\\n\\n'\n");

  setStatus("Running");
}

boot().catch((error: unknown) => {
  setStatus("Failed to boot");
  term.writeln(`\r\n[boot error] ${String(error)}`);
});
