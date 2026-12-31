// SPDX-License-Identifier: GPL-3.0-only
//
// fontcheck — host-side regression gate for the system-font pipeline.
//
// Runs the REAL on-device code (FacetFontOverlayGlyphs + fontpatch_adapt) over a
// base system font + an imported font, then uses CoreText to render a handful of
// strings and reports, per glyph, which glyph id CoreText actually draws and
// whether that id is the one the font's cmap maps the character to.
//
// Why: the clock and other UI turn on OpenType features (notably 'case') by
// default. If the adapted font still carries the base font's GSUB, those
// features swap an imported glyph for a base-designed variant (e.g. colon ->
// colon.uc), which renders mangled for any font whose glyph is a different
// shape. The gate below asserts the adapted font carries no GSUB/GPOS/GDEF and
// that every rendered glyph equals the plain cmap lookup, so this whole class of
// bug fails the build instead of a user's lock screen.
//
// Usage: fontcheck <baseSystemFont> <importedFont>
//   exit 0 = pass, 2 = a feature substituted a glyph / layout table present.

#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
#import "FacetFontSubset.h"
#import "FontPatcher.h"

static uint16_t r16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static uint32_t r32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

// Is a 4-byte table tag present in a single-face sfnt?
static BOOL hasTable(NSData *font, const char *want) {
    const uint8_t *b = font.bytes; size_t n = font.length;
    if (n < 12) return NO;
    uint16_t num = r16(b + 4);
    for (uint16_t i = 0; i < num; i++) {
        size_t rec = 12 + (size_t)i * 16;
        if (rec + 16 > n) break;
        if (!memcmp(b + rec, want, 4)) return YES;
    }
    return NO;
}

// The glyph id the font's character map assigns to a code point (CoreText-side,
// so it matches what the renderer starts from before any feature runs).
static CGGlyph cmapGID(CTFontRef ct, UniChar u) {
    CGGlyph g = 0; UniChar s[1] = { u };
    CTFontGetGlyphsForCharacters(ct, s, &g, 1);
    return g;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "usage: fontcheck <baseSystemFont> <importedFont>\n"); return 64; }
        NSData *base = [NSData dataWithContentsOfFile:@(argv[1])];
        NSData *imp  = [NSData dataWithContentsOfFile:@(argv[2])];
        if (!base || !imp) { fprintf(stderr, "read fail\n"); return 64; }

        NSError *e = nil;
        NSData *overlaid = FacetFontOverlayGlyphs(base, imp, &e);
        if (!overlaid) { fprintf(stderr, "FAIL overlay nil: %s\n", e.localizedDescription.UTF8String); return 2; }
        NSString *perr = nil, *pnote = nil;
        NSData *adapted = fontpatch_adapt(base, overlaid, &perr, &pnote);
        if (!adapted) { fprintf(stderr, "FAIL adapt nil: %s\n", perr.UTF8String); return 2; }

        int fails = 0;

        // 1) No OpenType layout tables survive — nothing can re-pick a glyph.
        const char *layout[] = { "GSUB", "GPOS", "GDEF" };
        for (int i = 0; i < 3; i++) {
            if (hasTable(adapted, layout[i])) {
                fprintf(stderr, "FAIL %s present in adapted font — features can remap imported glyphs\n", layout[i]);
                fails++;
            }
        }

        // 2) For strings the UI renders with default features on (all-figure runs
        //    like the clock trigger 'case'), every drawn glyph must equal the
        //    plain cmap glyph: no substitution to a base-designed variant.
        CGDataProviderRef dp = CGDataProviderCreateWithCFData((CFDataRef)adapted);
        CGFontRef cg = CGFontCreateWithDataProvider(dp);
        if (!cg) { fprintf(stderr, "FAIL cannot load adapted font into CoreText\n"); return 2; }
        CTFontRef ct = CTFontCreateWithGraphicsFont(cg, 100.0, NULL, NULL);

        NSArray<NSString *> *samples = @[ @"14:21", @"23:40:18", @"12:00 AM", @"100%" ];
        for (NSString *text in samples) {
            NSAttributedString *as = [[NSAttributedString alloc]
                initWithString:text attributes:@{(id)kCTFontAttributeName: (__bridge id)ct}];
            CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)as);
            CFArrayRef runs = CTLineGetGlyphRuns(line);
            NSUInteger ci = 0;
            NSString *str = text;
            for (CFIndex r = 0; r < CFArrayGetCount(runs); r++) {
                CTRunRef run = CFArrayGetValueAtIndex(runs, r);
                CFIndex gc = CTRunGetGlyphCount(run);
                CGGlyph gs[128]; if (gc > 128) gc = 128;
                CTRunGetGlyphs(run, CFRangeMake(0, gc), gs);
                for (CFIndex j = 0; j < gc; j++, ci++) {
                    if (ci >= str.length) break;
                    UniChar u = [str characterAtIndex:ci];
                    if (u == ' ') continue;                 // spacing, skip
                    CGGlyph plain = cmapGID(ct, u);
                    if (gs[j] != plain) {
                        fprintf(stderr, "FAIL \"%s\": U+%04X drew glyph %u but cmap says %u "
                                        "(a feature substituted a variant glyph)\n",
                                text.UTF8String, u, gs[j], plain);
                        fails++;
                    }
                }
            }
            CFRelease(line);
        }

        // 3) Themed glyphs sit where the imported font puts them: same left edge
        //    and advance (a stale base bearing drags them sideways).
        CGDataProviderRef ip = CGDataProviderCreateWithCFData((CFDataRef)imp);
        CGFontRef ig = CGFontCreateWithDataProvider(ip);
        CTFontRef it = ig ? CTFontCreateWithGraphicsFont(ig, 100.0, NULL, NULL) : NULL;
        NSString *placed = @":;,.!?0123456789ABCXYZabcxyz\u3042\u306E\u30A2\u30F3";
        for (NSUInteger i = 0; it && i < placed.length; i++) {
            UniChar u = [placed characterAtIndex:i];
            CGGlyph a = cmapGID(ct, u), b = cmapGID(it, u);
            if (!a || !b) continue;
            CGRect ra = CTFontGetBoundingRectsForGlyphs(ct, kCTFontOrientationHorizontal, &a, NULL, 1);
            CGRect rb = CTFontGetBoundingRectsForGlyphs(it, kCTFontOrientationHorizontal, &b, NULL, 1);
            double wa = CTFontGetAdvancesForGlyphs(ct, kCTFontOrientationHorizontal, &a, NULL, 1);
            double wb = CTFontGetAdvancesForGlyphs(it, kCTFontOrientationHorizontal, &b, NULL, 1);
            if (fabs(ra.origin.x - rb.origin.x) > 0.3 || fabs(wa - wb) > 0.3) {
                fprintf(stderr, "FAIL U+%04X placed at %.2f width %.2f, font says %.2f / %.2f (per 100)\n",
                        u, ra.origin.x, wa, rb.origin.x, wb);
                fails++;
            }
        }

        // 4) Symbols only the base font carries must stay non-blank (.notdef == 0).
        UniChar symbols[] = { 0x2460, 0x2461, 0x2462, 0x2167, 0x2605, 0x2192, 0x2103, 0x2116 }; // ①②③Ⅶ★→℃№
        for (size_t i = 0; i < sizeof(symbols)/sizeof(symbols[0]); i++) {
            if (cmapGID(ct, symbols[i]) == 0) {
                fprintf(stderr, "FAIL preserved symbol U+%04X went blank (.notdef)\n", symbols[i]);
                fails++;
            }
        }

        if (fails == 0) {
            fprintf(stderr, "PASS %s: no layout tables, no feature substitutions, placement matches, symbols preserved\n",
                    [[@(argv[2]) lastPathComponent] UTF8String]);
            return 0;
        }
        fprintf(stderr, "== %d check(s) failed ==\n", fails);
        return 2;
    }
}
