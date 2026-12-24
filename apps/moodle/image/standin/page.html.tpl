<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<meta name="robots" content="noindex">
<meta name="referrer" content="no-referrer">
<meta http-equiv="refresh" content="@REFRESH@">
<title>@TITLE@</title>
<style>
  :root {
    --paper: #f5f6fa;
    --ink: #22262d;
    --muted: #59606c;
    --setup: #1c71e6;
    --stopped: #b25e09;
    color-scheme: light dark;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --paper: #15181d;
      --ink: #e9ebef;
      --muted: #a4abb6;
      --setup: #5c9cf0;
      --stopped: #e39a45;
    }
  }
  * { box-sizing: border-box; }
  html { -webkit-text-size-adjust: 100%; }
  body {
    margin: 0;
    min-height: 100vh;
    background: var(--paper);
    color: var(--ink);
    font: 400 1rem/1.6 "Poppins", system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
  }
  main {
    max-width: 34rem;
    margin: 0 auto;
    padding: 16vh 16px 3rem;
  }
  main::before {
    content: "";
    display: block;
    width: 3rem;
    height: 4px;
    margin-bottom: 1.5rem;
    border-radius: 2px;
    background: var(--setup);
  }
  main.stopped::before { background: var(--stopped); }
  h1 {
    margin: 0 0 1rem;
    font-size: clamp(1.5rem, 1.2rem + 1.5vw, 2rem);
    line-height: 1.2;
    font-weight: 600;
    letter-spacing: -0.015em;
  }
  p { margin: 0; color: var(--muted); }
</style>
</head>
<body>
<main class="@KIND@">
  <h1>@TITLE@</h1>
  <p>@TEXT@</p>
</main>
</body>
</html>
