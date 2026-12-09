import { mkdir, readFile, writeFile } from "node:fs/promises";
import { marked } from "marked";

const source = await readFile(new URL("../../docs/WIG.md", import.meta.url), "utf8");
const body = marked.parse(source);

const page = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Wig language documentation</title>
<style>
  :root { color-scheme: dark; --bg:#070d12; --panel:#101820; --border:#24304a; --fg:#f4f4f4; --muted:#a8b3c5; --accent:#ffe66d; --accent2:#5fc9f8; --code:#b9f6ff; }
  * { box-sizing: border-box; }
  body { margin:0; background:var(--bg); color:var(--fg); font:16px/1.6 system-ui,-apple-system,"Segoe UI",sans-serif; }
  a { color:var(--accent2); }
  header { display:flex; justify-content:space-between; gap:16px; padding:18px clamp(18px,5vw,56px); border-bottom:1px solid var(--border); }
  header a { color:var(--muted); text-decoration:none; }
  header .brand { color:var(--accent); font:700 22px/1 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace; }
  main { width:min(900px,100%); margin:0 auto; padding:clamp(24px,5vw,56px) clamp(18px,5vw,56px); }
  h1,h2,h3,h4 { line-height:1.2; margin-top:1.6em; }
  h1 { margin-top:0; font-size:clamp(30px,5vw,48px); letter-spacing:-.03em; }
  h2 { padding-bottom:.25em; border-bottom:1px solid var(--border); }
  code { color:var(--code); background:var(--panel); padding:.1em .35em; border-radius:4px; font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace; }
  pre { overflow:auto; padding:16px; border:1px solid var(--border); border-radius:12px; background:var(--panel); }
  pre code { padding:0; background:none; }
  blockquote { margin:1.2em 0; padding:.6em 1em; border-left:4px solid var(--accent); background:var(--panel); color:var(--muted); }
  table { width:100%; border-collapse:collapse; margin:1em 0; }
  th,td { padding:8px 10px; border:1px solid var(--border); text-align:left; }
  th { background:var(--panel); }
  hr { border:0; border-top:1px solid var(--border); }
</style>
</head>
<body>
<header>
  <a class="brand" href="./">wig</a>
  <nav><a href="./">Playground</a> <a href="https://github.com/peterhellberg/wig">GitHub</a></nav>
</header>
<main>
${body}
</main>
</body>
</html>
`;

await mkdir(new URL("../public/", import.meta.url), { recursive: true });
await writeFile(new URL("../public/docs.html", import.meta.url), page);
