import { readFileSync } from "node:fs";
import { gzipSync } from "node:zlib";
import { defineConfig, type Plugin } from "vite";
import { marked } from "marked";

const WIG_KEYWORDS = new Set([
  "const",
  "var",
  "fn",
  "export",
  "extern",
  "if",
  "else",
  "while",
  "return",
  "break",
  "continue",
  "and",
  "or",
  "not",
  "true",
  "false",
]);
const WIG_TYPES = new Set(["i32", "u32", "bool", "void"]);

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function decodeHtml(text: string): string {
  return text
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&amp;/g, "&");
}

function span(kind: string, text: string): string {
  return `<span class="tok-${kind}">${escapeHtml(text)}</span>`;
}

const WIG_TOKENS =
  /(\/\/[^\n]*)|("(?:\\.|[^"\\])*")|('(?:\\.|[^'\\])*')|(\b0[xX][0-9a-fA-F_]+\b)|(\b\d[\d_]*\b)|([A-Za-z_]\w*)|([{}()\[\];:,.=+\-*/%<>!|&]+)/g;

function highlightWig(code: string): string {
  let out = "";
  let last = 0;

  for (const match of code.matchAll(WIG_TOKENS)) {
    const [text, comment, quoted, char, hex, number, ident, punct] = match;
    const index = match.index ?? 0;
    out += escapeHtml(code.slice(last, index));

    if (comment) out += span("comment", text);
    else if (quoted || char) out += span("string", text);
    else if (hex || number) out += span("number", text);
    else if (ident) {
      const before = code.slice(0, index);
      const after = code.slice(index + text.length);
      if (WIG_KEYWORDS.has(text)) out += span("keyword", text);
      else if (WIG_TYPES.has(text)) out += span("type", text);
      else if (text === "wex") out += span("wex", text);
      else if (/\.[ \t]*$/.test(before)) out += span("scoped", text);
      else if (/^\s*\(/.test(after)) out += span("function", text);
      else out += escapeHtml(text);
    } else if (punct) out += span("punct", text);

    last = index + text.length;
  }

  return out + escapeHtml(code.slice(last));
}

const EBNF_TOKENS =
  /(\(\*[\s\S]*?\*\))|("(?:\\.|[^"\\])*")|([=;|{}\[\]()])|([A-Za-z_]\w*)/g;

function highlightEbnf(code: string): string {
  let out = "";
  let last = 0;

  for (const match of code.matchAll(EBNF_TOKENS)) {
    const [text, comment, terminal, operator, ident] = match;
    const index = match.index ?? 0;
    out += escapeHtml(code.slice(last, index));

    if (comment) out += span("comment", text);
    else if (terminal) out += span("string", text);
    else if (operator) out += span("punct", text);
    else if (ident) out += span(/^[A-Z]/.test(ident) ? "type" : "function", text);

    last = index + text.length;
  }

  return out + escapeHtml(code.slice(last));
}

function highlightCode(language: string, code: string): string {
  const decoded = decodeHtml(code);
  if (language === "wig") return highlightWig(decoded);
  if (language === "ebnf") return highlightEbnf(decoded);
  return code;
}

function headingId(text: string, counts: Map<string, number>): string {
  const base = text
    .replace(/<[^>]+>/g, "")
    .replace(/^\s*\d+(?:\.\d+)*\.?\s+/, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
  const count = counts.get(base) ?? 0;
  counts.set(base, count + 1);
  return count === 0 ? base : `${base}-${count + 1}`;
}

type OutlineItem = { level: number; id: string; text: string };

function outlineHtml(items: OutlineItem[]): string {
  const links = items
    .map(
      ({ level, id, text }) =>
        `<li class="toc-level-${level}"><a href="#${id}">${text}</a></li>`,
    )
    .join("");
  return `<nav class="toc" aria-label="Language outline"><h3 class="toc-title">Outline</h3><ul>${links}</ul></nav>`;
}

// Firefox drops xterm's combined `overline double underline` declarations
// (two text-decoration styles in one shorthand), so rewrite them as valid
// longhands while the CSS is loaded.
function xtermCss(): Plugin {
  return {
    name: "xterm-css",
    enforce: "pre",
    load(id) {
      const file = id.split("?")[0];
      if (!file.endsWith("@xterm/xterm/css/xterm.css")) return;

      return readFileSync(file, "utf8").replace(
        /text-decoration:\s*overline\s+(double|wavy|dotted|dashed)\s+underline;/g,
        (_, style: string) =>
          `text-decoration: overline underline; text-decoration-style: ${style};`,
      );
    },
  };
}

// Replaces <!-- language --> in index.html with the rendered docs, so the
// playground and the language reference live on one page.
function languageDocs(): Plugin {
  return {
    name: "language-docs",
    transformIndexHtml(html) {
      if (!html.includes("<!-- language -->")) return html;

      const counts = new Map<string, number>();
      const outline: OutlineItem[] = [];
      const source = readFileSync(
        new URL("../docs/WIG.md", import.meta.url),
        "utf8",
      );
      const body = (marked.parse(source) as string)
        .replace("<h1>The Wig Language</h1>", "<h1>Language</h1>")
        .replace(
          /<(\/?)h([1-5])>/g,
          (_, close, level) => `<${close}h${Number(level) + 1}>`,
        )
        .replace(
          /<h([1-6])>(.*?)<\/h\1>/gs,
          (_, level, text) => {
            const id = headingId(text, counts);
            if (Number(level) >= 3) {
              outline.push({
                level: Number(level),
                id,
                text: text.replace(/<[^>]+>/g, ""),
              });
            }
            return `<h${level} id="${id}">${text}</h${level}>`;
          },
        )
        .replace(
          /<pre><code class="language-(wig|ebnf)">([\s\S]*?)<\/code><\/pre>/g,
          (_, language, code) =>
            `<pre><code class="language-${language}">${highlightCode(language, code)}</code></pre>`,
        )
        .replace(
          '<h2 id="language">Language</h2>',
          (heading) => heading + outlineHtml(outline),
        );

      return html.replace(
        "<!-- language -->",
        `<section class="language">${body}</section>`,
      );
    },
  };
}

// unkernel's loader gunzips the kernel when it sees gzip magic, and static
// hosts such as GitHub Pages serve .wasm uncompressed, so ship it gzipped.
function gzipKernel(): Plugin {
  return {
    name: "gzip-kernel",
    generateBundle(_options, bundle) {
      for (const file of Object.values(bundle)) {
        if (file.type !== "asset") continue;
        if (!/^assets\/unkernel-.*\.wasm$/.test(file.fileName)) continue;
        file.source = gzipSync(file.source, { level: 9 });
      }
    },
  };
}

export default defineConfig({
  base: "/wig/",
  plugins: [xtermCss(), languageDocs(), gzipKernel()],
  build: {
    outDir: "dist",
    emptyOutDir: true,
  },
});
