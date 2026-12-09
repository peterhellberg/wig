import { mkdir, readFile, writeFile } from "node:fs/promises";
import { marked } from "marked";

const source = await readFile(new URL("../../docs/WIG.md", import.meta.url), "utf8");

const headingCounts = new Map();

function headingId(text) {
  const base = text
    .replace(/<[^>]+>/g, "")
    .replace(/^\s*\d+(?:\.\d+)*\.?\s+/, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
  const count = headingCounts.get(base) ?? 0;
  headingCounts.set(base, count + 1);
  return count === 0 ? base : `${base}-${count + 1}`;
}

const body = marked
  .parse(source)
  .replace(
    /<h([1-6])>(.*?)<\/h\1>/gs,
    (_, level, text) => `<h${level} id="${headingId(text)}">${text}</h${level}>`,
  );

const page = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Wig language documentation</title>
<style>
  :root { color-scheme: dark; --bg:#161616; --surface:#202020; --surface-2:#1b1b1b; --text:#e6e6e4; --muted:#a0a09c; --border:#3a3a38; --link:#a8d46a; --green:#83ad50; --blue:#4d9bc8; --tint-green:#25331f; --code:#e6e6e4; }
  * { box-sizing: border-box; }
  html { background: var(--bg); }
  body { margin:0; background:var(--bg); color:var(--text); font:17px/1.6 Georgia,Cambria,"Times New Roman",serif; }
  a { color:var(--link); }
  a:hover { color:#fff; }
  header { display:flex; align-items:baseline; justify-content:space-between; gap:18px; width:min(1070px,calc(100% - 32px)); margin:10px auto 0; padding:10px 18px; border:1px solid var(--border); border-radius:12px; background:var(--surface); line-height:1.5; }
  header a { color:var(--muted); text-decoration:none; font-size:14px; }
  header a:hover { color:var(--link); }
  header .brand { color:var(--text); font:700 22px/1 "Source Code Pro",ui-monospace,monospace; }
  main { width:min(1070px,calc(100% - 32px)); margin:10px auto 18px; padding:clamp(18px,3vw,32px); border:1px solid var(--border); border-radius:16px; background:var(--surface); }
  h1,h2,h3,h4 { color:var(--text); line-height:1.2; margin-top:1.6em; }
  h1 { margin:0 0 8px; font-size:clamp(28px,4vw,44px); line-height:1.05; letter-spacing:-.02em; }
  h2 { padding-bottom:.25em; border-bottom:1px solid var(--border); }
  code { color:var(--code); background:var(--surface-2); padding:.1em .3em; border-radius:.25em; font-family:"Source Code Pro",ui-monospace,SFMono-Regular,Menlo,Consolas,monospace; font-size:.92em; }
  pre { overflow:auto; padding:16px; border:1px solid var(--border); border-radius:10px; background:var(--surface-2); }
  pre code { padding:0; background:none; }
  blockquote { margin:1.2em 0; padding:.6em 1em; border-left:4px solid var(--green); background:var(--tint-green); color:var(--muted); }
  table { width:100%; border-collapse:collapse; margin:1em 0; }
  th,td { padding:8px 10px; border:1px solid var(--border); text-align:left; }
  th { background:var(--surface-2); }
  hr { border:0; border-top:1px solid var(--border); }
  @media (max-width:600px) {
    header { width:calc(100% - 16px); margin-top:8px; padding:12px 14px; }
  }
</style>
</head>
<body>
<header>
  <a class="brand" href="./">wig</a>
  <nav><a href="./">Playground</a> <a href="https://github.com/peterhellberg/wig">Code</a></nav>
</header>
<main>
${body}
</main>
</body>
</html>
`;

await mkdir(new URL("../public/", import.meta.url), { recursive: true });
await writeFile(new URL("../public/language.html", import.meta.url), page);
