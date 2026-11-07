// License: GNU AGPL, version 3 or later.
// Same delimiters as Anki: \( \) inline, \[ \] display. MathJax itself is
// fetched into web/mathjax/ by scripts/fetch-web-assets.sh.
window.MathJax = {
  tex: { inlineMath: [["\\(", "\\)"]], displayMath: [["\\[", "\\]"]], processEscapes: false },
  startup: { typeset: true },
  options: { renderActions: { addMenu: [] } },
  chtml: { fontURL: "anki-media://app/mathjax/output/chtml/fonts/woff-v2" },
};
