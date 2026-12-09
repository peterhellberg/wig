import { FitAddon } from "@xterm/addon-fit";
import { Terminal } from "@xterm/xterm";
import { createKernel } from "unkernel/web";

import "@xterm/xterm/css/xterm.css";
import "./style.css";

const terminalElement = document.getElementById("terminal");
const statusElement = document.getElementById("status");

if (!terminalElement) {
  throw new Error("missing #terminal element");
}

const term = new Terminal({
  cursorBlink: true,
  fontFamily:
    'ui-monospace, SFMono-Regular, Menlo, Consolas, "Liberation Mono", monospace',
  fontSize: 14,
  theme: {
    background: "#0b1020",
    foreground: "#f4f4f4",
    cursor: "#ffe66d",
    selectionBackground: "#3b5dc9",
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

async function get(path: string): Promise<Response> {
  const response = await fetch(new URL(path, document.baseURI));
  if (!response.ok) {
    throw new Error(`${path}: ${response.status} ${response.statusText}`);
  }
  return response;
}

async function boot(): Promise<void> {
  setStatus("Downloading the Wig toolchain…");

  const wig = new Uint8Array(await (await get("tools/bin/wig")).arrayBuffer());
  const example = await (await get("examples/bounce.wig")).text();

  setStatus("Booting Linux…");

  const vm = await createKernel({
    distro: new URL("distros/alpine.erofs", document.baseURI).href,
    mounts: {
      "/work": {
        wig,
        "bounce.wig": example,
      },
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

  await pty.write("cd /work\n");
  await pty.write("chmod +x wig 2>/dev/null || sudo chmod +x wig\n");
  await pty.write("export PATH=/work:$PATH\n");
  await pty.write("clear\n");
  await pty.write("printf '\\033[1;33mWig playground\\033[0m\\nTry: wig builtins\\n\\n'\n");

  setStatus("Running");
}

boot().catch((error: unknown) => {
  setStatus("Failed to boot");
  term.writeln(`\r\n[boot error] ${String(error)}`);
});
