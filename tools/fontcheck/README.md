# fontcheck — system-font pipeline regression gate

Runs the real on-device code (`FacetFontOverlayGlyphs` + `fontpatch_adapt`) over a
base system font + imported fonts, then uses CoreText to catch the class of bug
where a UI OpenType feature (notably `case`) re-picks an imported glyph for a
base-designed variant (e.g. `colon` → `colon.uc`), which renders mangled for any
font whose glyph is a different shape — the "字体应用后冒号错乱" family.

## Run

```sh
# Get a base system font (Apple's; not committed) from a device/VM:
iphone-cli guest pull /System/Library/Fonts/Core/SFUI.ttf /tmp/SFUI.ttf \
  --vm facetjp --library-root /Volumes/DATA/iphone-cli/machines

tools/fontcheck/run.sh /tmp/SFUI.ttf path/to/font1.ttf path/to/font2.ttf
```

Exit 0 = pass. Each font must: carry no `GSUB`/`GPOS`/`GDEF`, draw every glyph
straight from cmap (no feature substitution), and keep SFUI's own symbols
(①②③ Ⅶ ★ → ℃ № …) non-blank. **Run before shipping any font-pipeline change.**
