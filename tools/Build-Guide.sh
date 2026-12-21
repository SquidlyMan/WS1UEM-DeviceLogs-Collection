#!/bin/bash
# Render docs/WS1UEM-DeviceLogs_Guide.md to PDF. Needs pandoc and WeasyPrint.
#   tools/Build-Guide.sh ["December 21, 2026"]
set -euo pipefail
cd "$(dirname "$0")/.."
DATE="${1:-$(date '+%B %d, %Y')}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
sed '/^% /d' docs/WS1UEM-DeviceLogs_Guide.md > "$TMP/body.md"      # drop the title block
sed "s/@@DATE@@/$DATE/" tools/guide/pdf-cover.html > "$TMP/cover.html"
pandoc "$TMP/body.md" -f markdown -t html5 --standalone --toc --toc-depth=2 --number-sections \
  --metadata title="WS1UEM-DeviceLogs — Administrator Guide" --metadata author="Dean Flaming" \
  -H tools/guide/pdf-style.html -B "$TMP/cover.html" -o "$TMP/guide.html"
weasyprint -q "$TMP/guide.html" docs/WS1UEM-DeviceLogs_Guide.pdf
echo "Rendered docs/WS1UEM-DeviceLogs_Guide.pdf ($DATE)"
