import { readFileSync } from "node:fs";
import { defineConfig, type Plugin } from "vite";
import { marked } from "marked";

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

// Replaces <!-- language --> in index.html with the rendered docs, so the
// playground and the language reference live on one page.
function languageDocs(): Plugin {
  return {
    name: "language-docs",
    transformIndexHtml(html) {
      if (!html.includes("<!-- language -->")) return html;

      const counts = new Map<string, number>();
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
          (_, level, text) =>
            `<h${level} id="${headingId(text, counts)}">${text}</h${level}>`,
        );

      return html.replace(
        "<!-- language -->",
        `<section class="language">${body}</section>`,
      );
    },
  };
}

export default defineConfig({
  base: "/wig/",
  plugins: [languageDocs()],
  build: {
    outDir: "dist",
    emptyOutDir: true,
  },
});
