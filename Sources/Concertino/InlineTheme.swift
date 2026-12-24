/// Shared by equations, local figures and HTML examples. These defaults
/// supply the colors and control classes that Codex fragments inherit.
enum InlineTheme {
    static let css = """
    :root {
      color-scheme:light dark; font:13px/1.55 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;
      --background:#fff; --foreground:#202124; --card:#fff; --border:#e6e6e6;
      --primary:#007aff; --primary-foreground:white; --secondary:#f3f3f5;
      --muted:#f4f4f5; --muted-foreground:#858589; --accent:#e8f2ff;
      --blue:#4286ff; --orange:#f68124; --green:#1caa72; --red:#e34e52; --purple:#9565dd; --yellow:#e9b436;
      --card-foreground:var(--foreground); --secondary-foreground:var(--foreground);
      --popover:var(--background); --popover-foreground:var(--foreground);
      --accent-foreground:var(--foreground); --destructive:var(--red); --ring:var(--primary); --input:var(--border);
      --viz-series-1:var(--blue); --viz-series-2:var(--orange); --viz-series-3:var(--green);
      --viz-series-4:var(--purple); --viz-series-5:var(--red); --viz-series-6:var(--yellow);
    }
    @media(prefers-color-scheme:dark) {
      :root { --background:#131417; --foreground:#ededf0; --card:#202023; --border:#39393d;
        --secondary:#28282b; --muted:#26262a; --muted-foreground:#a5a5ac; --accent:#20344c;
        --blue:#559dff; --orange:#f99d46; --green:#39bd83; --red:#ff646a; --purple:#bc8cff; --yellow:#eebd4f }
    }
    html,body { margin:0; color:var(--foreground); background:var(--background); overflow-wrap:anywhere }
    body { display:flow-root }
    :where(*, *:before,*:after) { box-sizing:border-box }
    :where(h1,h2,h3,h4,h5,h6,p,figure,pre,blockquote) { margin:0 0 10px }
    :where(h1,h2,h3,h4,h5,h6,p,figure,pre,blockquote):last-child { margin-bottom:0 }
    :where(h1,h2,h3,h4,h5,h6) { font-weight:600; line-height:1.4 }
    h1{font-size:19px} h2{font-size:16px} h3{font-size:14px;margin-bottom:5px}
    h4,h5,h6{font-size:13px} strong,b{font-weight:600}
    :where(button,input,select,textarea){font:inherit;color:inherit;accent-color:var(--primary)}
    :where(img,svg,canvas,video){max-width:100%}
    :where(pre,code){font:12px/1.5 ui-monospace,Menlo,monospace;white-space:pre-wrap}
    .text-small,small{font-size:11.5px} .text-muted{color:var(--muted-foreground)}
    .text-center{text-align:center} .text-right{text-align:right} .text-bold{font-weight:600}
    .viz-controls,.nav-pills{display:flex;align-items:center;flex-wrap:wrap;gap:8px}
    :where(button:not([class])), .btn,.nav-pills button {
      appearance:none; border:1px solid var(--border); border-radius:999px; background:transparent;
      font-size:12px; line-height:16px; min-height:28px; padding:5px 10px; cursor:pointer
    }
    .btn:hover,.nav-pills button:hover { background:var(--muted) }
    .btn[aria-pressed=true],.btn[aria-selected=true],.btn.is-selected,.btn-primary {
      color:var(--primary-foreground); background:var(--primary); border-color:var(--primary)
    }
    .nav-pills [aria-selected=true],.nav-pills [aria-pressed=true]{color:var(--foreground); background:var(--secondary)}
    button:disabled{opacity:.5;cursor:default}
    input[type=range]{max-width:100%;margin:0;vertical-align:middle}
    .card{border-radius:12px;padding:12px;background:var(--card);border:1px solid var(--border)}
    blockquote{padding-left:11px;border-left:3px solid var(--border)}
    .scroll-table{overflow-x:auto} table{border-collapse:collapse;text-align:left}
    td,th{padding:6px 14px 6px 0} th{border-bottom:1px solid var(--border);font-weight:600}
    [data-tex=display]{display:block;overflow-x:auto;overflow-y:hidden;white-space:nowrap;padding:5px 0}
    [data-tex=inline]{white-space:nowrap} [data-tex] .katex-display{margin:0} p{white-space:pre-wrap}
    """
}
