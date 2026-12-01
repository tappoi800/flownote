#!/bin/bash
# Compares a note's PDF as Goodnotes exported it with the same note's PDF as FlowNote exports it
# after importing it, page by page. Run on your own computer (needs pdftoppm from Poppler, which
# reads PDFs with broken references, and ImageMagick); the two PDFs are only read, and the
# pictures go to the output folder you give. Nothing here is ever committed.
#
#   scripts/compare_goodnotes_pdf.sh goodnotes.pdf flownote.pdf out-folder [dpi]
#
# For each page: page-N-goodnotes.png, page-N-flownote.png and page-N-diff.png (the pixels that
# differ by more than 20% marked in red), and a line with the share of pixels that differ.
# Export from FlowNote at the original page sizes (「元のページサイズのまま」) to compare like for like.
set -euo pipefail
gn="$1"; fn="$2"; out="$3"; dpi="${4:-100}"
mkdir -p "$out"
pdftoppm -r "$dpi" -png "$gn" "$out/gn" 2>/dev/null || true
pdftoppm -r "$dpi" -png "$fn" "$out/fn" 2>/dev/null || true
n=0
for a in "$out"/gn-*.png; do
  [ -f "$a" ] || continue
  n=$((n + 1))
  page="${a##*-}"; page="${page%.png}"
  b="$out/fn-$page.png"
  if [ ! -f "$b" ]; then echo "page $page: not in FlowNote's PDF"; continue; fi
  mv "$a" "$out/page-$page-goodnotes.png"
  mv "$b" "$out/page-$page-flownote.png"
  # The same pixel size (rounding of page sizes may differ by a pixel).
  size=$(magick identify -format "%wx%h" "$out/page-$page-goodnotes.png")
  magick "$out/page-$page-flownote.png" -resize "$size!" "$out/page-$page-flownote.png"
  differ=$(magick compare -metric AE -fuzz 20% "$out/page-$page-goodnotes.png" "$out/page-$page-flownote.png" \
           "$out/page-$page-diff.png" 2>&1 || true)
  total=$(magick identify -format "%[fx:w*h]" "$out/page-$page-goodnotes.png")
  awk -v d="${differ%% *}" -v t="$total" -v p="$page" 'BEGIN { printf "page %s: %.2f%% of pixels differ (by more than 20%%)\n", p, d / t * 100 }'
done
[ "$n" -gt 0 ] || echo "no pages read from $gn"
echo "pictures in $out"
