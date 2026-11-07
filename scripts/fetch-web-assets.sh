#!/usr/bin/env bash
# Optional: bundle MathJax 3 (Apache-2.0) so cards using \( \) / \[ \] render
# offline. Anki desktop and AnkiDroid ship the same library.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=3.2.2
DEST=App/Resources/web/mathjax
TMP=$(mktemp -d)
curl -sSfL "https://registry.npmjs.org/mathjax/-/mathjax-$VERSION.tgz" -o "$TMP/mathjax.tgz"
tar -xzf "$TMP/mathjax.tgz" -C "$TMP"
rm -rf "$DEST" && mkdir -p "$DEST/output/chtml"
cp "$TMP/package/es5/tex-chtml-full.js" "$DEST/"
cp -R "$TMP/package/es5/output/chtml/fonts" "$DEST/output/chtml/"
rm -rf "$TMP"
echo "MathJax $VERSION installed in $DEST"
