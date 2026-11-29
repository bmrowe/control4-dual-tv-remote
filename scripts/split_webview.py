#!/usr/bin/env python3
"""Split a single-file webview page into a fixed shell plus app.css and app.js.

    python3 scripts/split_webview.py <dir with index.html>

The Control4 app caches a driver's webview page by its URL, and changing the URL
(it lives in driver.xml's capabilities) makes Director restart when the driver
is updated. So the page keeps one URL, index.html, which becomes a small shell
that never changes. Each time it opens, the shell loads app.css and app.js with a
timestamp in their URL, so the app always fetches the current ones.

The source stays one file (index.html with a <style>, the markup, and one final
<script>) so it can be previewed in a browser as is; only the build is split.

The shell also checks the page started: when app.css or app.js does not load, a
script error stops it, or it has not drawn within 15 s, the shell says so on
screen and sends DTV_BOOT to the driver, which logs it.
"""

import json
import re
import sys
from pathlib import Path

SHELL = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">
<meta name="color-scheme" content="dark">
<title>__TITLE__</title>
<!-- A fixed shell: see scripts/split_webview.py. It never changes, so the page
     keeps one URL; app.css and app.js are fetched fresh on every open. -->
<style>
html, body { margin: 0; height: 100%; background: #0e0e0f; color: #f2f2f3;
  font: 15px/1.4 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
#boot { position: fixed; inset: 0; display: flex; flex-direction: column; align-items: center;
  justify-content: center; gap: 14px; padding: 24px; text-align: center; color: #a6a6ad; }
#boot button { font: inherit; color: #f2f2f3; background: #242427; border: 0.5px solid #3a3a3f;
  border-radius: 22px; min-height: 44px; padding: 0 22px; }
</style>
<script>
(function () {
  var t = Date.now();
  var reported = false;
  // Tell the driver once (its log), and say why on screen.
  window.DTV_BOOT_FAIL = function (problem) {
    if (window.DTV_READY || reported) return;
    reported = true;
    try {
      if (window.C4 && typeof window.C4.sendCommand === 'function') {
        var data = btoa(JSON.stringify({ problem: String(problem).slice(0, 300), screen: window.innerWidth + 'x' + window.innerHeight }));
        window.C4.sendCommand('DTV_BOOT', JSON.stringify({ DATA: data }), false, false);
      }
    } catch (e) {}
    var boot = document.getElementById('boot');
    if (boot) {
      boot.innerHTML = '';
      var p = document.createElement('div');
      p.textContent = 'This page did not start: ' + problem;
      var b = document.createElement('button');
      b.textContent = 'Reload';
      b.onclick = function () { location.reload(); };
      boot.appendChild(p);
      boot.appendChild(b);
    }
  };
  window.addEventListener('error', function (e) {
    if (e && e.target && e.target !== window && (e.target.src || e.target.href)) {
      window.DTV_BOOT_FAIL("part of the page didn't load from the controller (" + String(e.target.src || e.target.href).split('/').pop().split('?')[0] + ')');
    } else if (e && e.message) {
      window.DTV_BOOT_FAIL('script error: ' + e.message + (e.lineno ? ' (line ' + e.lineno + ')' : ''));
    }
  }, true);
  setTimeout(function () { window.DTV_BOOT_FAIL("it didn't open within 15 seconds"); }, 15000);
  document.write('<link rel="stylesheet" href="app.css?t=' + t + '">');
  window.DTV_APP_URL = 'app.js?t=' + t;
})();
</script>
</head>
<body>
<div id="boot">Loading…</div>
<script>document.write('<script src="' + window.DTV_APP_URL + '"><\\/script>');</script>
</body>
</html>
"""


def split(source: str) -> tuple[str, str, str]:
    """Return (shell html, app.css, app.js) for a single-file page."""
    title = re.search(r"<title>(.*?)</title>", source, re.S)
    style = re.search(r"<style>(.*?)</style>", source, re.S)
    body = re.search(r"<body>(.*)</body>", source, re.S)
    if not (title and style and body):
        raise ValueError("expected <title>, <style> and <body> in the page")
    inner = body.group(1)
    scripts = list(re.finditer(r"<script>(.*?)</script>", inner, re.S))
    if len(scripts) != 1:
        raise ValueError(f"expected exactly one <script> in <body>, found {len(scripts)}")
    script = scripts[0]
    markup = (inner[: script.start()] + inner[script.end() :]).strip()

    js = (
        "/* Built from index.html by scripts/split_webview.py; edit the source page. */\n"
        "(function () {\n"
        "  var boot = document.getElementById('boot');\n"
        "  if (boot) boot.parentNode.removeChild(boot);\n"
        f"  document.body.insertAdjacentHTML('afterbegin', {json.dumps(markup)});\n"
        "})();\n" + script.group(1).strip() + "\nwindow.DTV_READY = true;\n"
    )
    css = "/* Built from index.html by scripts/split_webview.py; edit the source page. */\n" + style.group(1).strip() + "\n"
    shell = SHELL.replace("__TITLE__", title.group(1).strip())
    return shell, css, js


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    folder = Path(sys.argv[1])
    page = folder / "index.html"
    shell, css, js = split(page.read_text(encoding="utf-8"))
    (folder / "app.css").write_text(css, encoding="utf-8")
    (folder / "app.js").write_text(js, encoding="utf-8")
    page.write_text(shell, encoding="utf-8")
    print(f"Split {page}: index.html {len(shell)} B, app.css {len(css)} B, app.js {len(js)} B")
    return 0


if __name__ == "__main__":
    sys.exit(main())
