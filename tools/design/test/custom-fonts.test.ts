import assert from 'node:assert/strict'
import { test } from 'node:test'
import { face } from '../src/compose.ts'
import { toWoff2 } from '../src/cut.ts'
import { classifyCustomFontUsage } from '../src/drawn-fonts.ts'
import { type CustomFontAsset, type FontStore, mergeCustomReport, withCustomFonts, withCustomWhole } from '../src/fonts.ts'
import { readLine } from '../src/serve/questions.ts'
import { customFontOf, glyphOf, weightRangeOf, woff2FontOf } from '../src/sfnt.ts'

/** Builds a minimal valid SFNT (TTF or OTF) buffer with a Format 12 cmap covering `codePoints`. */
function buildSfnt(
  codePoints: readonly number[],
  options: { readonly flavor?: 'ttf' | 'otf'; readonly weight?: number; readonly variableWeight?: readonly [number, number] } = {},
): Buffer {
  const sorted = [...new Set(codePoints)].sort((a, b) => a - b)
  const groups: { start: number; end: number; glyph: number }[] = []
  let nextGlyph = 1
  for (const cp of sorted) {
    const prev = groups.at(-1)
    if (prev && cp === prev.end + 1) { prev.end = cp; nextGlyph++ }
    else { groups.push({ start: cp, end: cp, glyph: nextGlyph }); nextGlyph++ }
  }

  // cmap table: 4-byte header + 8-byte encoding record (platform 3, encoding 10) + Format 12 subtable.
  const subLen = 16 + groups.length * 12
  const cmap = Buffer.alloc(12 + subLen)
  cmap.writeUInt16BE(0, 0)
  cmap.writeUInt16BE(1, 2)
  cmap.writeUInt16BE(3, 4)
  cmap.writeUInt16BE(10, 6)
  cmap.writeUInt32BE(12, 8)
  cmap.writeUInt16BE(12, 12)
  cmap.writeUInt16BE(0, 14)
  cmap.writeUInt32BE(subLen, 16)
  cmap.writeUInt32BE(0, 20)
  cmap.writeUInt32BE(groups.length, 24)
  for (const [i, g] of groups.entries()) {
    const off = 28 + i * 12
    cmap.writeUInt32BE(g.start, off)
    cmap.writeUInt32BE(g.end, off + 4)
    cmap.writeUInt32BE(g.glyph, off + 8)
  }

  const tables: { tag: string; data: Buffer }[] = [{ tag: 'cmap', data: cmap }]
  if (options.weight !== undefined) {
    const os2 = Buffer.alloc(8)
    os2.writeUInt16BE(options.weight, 4)
    tables.push({ tag: 'OS/2', data: os2 })
  }
  if (options.variableWeight !== undefined) {
    const [low, high] = options.variableWeight
    const fvar = Buffer.alloc(36)
    fvar.writeUInt16BE(1, 0)
    fvar.writeUInt16BE(0, 2)
    fvar.writeUInt16BE(16, 4)
    fvar.writeUInt16BE(2, 6)
    fvar.writeUInt16BE(1, 8)
    fvar.writeUInt16BE(20, 10)
    fvar.write('wght', 16, 'latin1')
    fvar.writeInt32BE(low << 16, 20)
    fvar.writeInt32BE(400 << 16, 24)
    fvar.writeInt32BE(high << 16, 28)
    tables.push({ tag: 'fvar', data: fvar })
  }
  tables.sort((a, b) => (a.tag < b.tag ? -1 : 1))

  const headSize = 12 + tables.length * 16
  const pad4 = (n: number) => (n + 3) & ~3
  let offset = headSize
  const placed = tables.map(t => {
    const entry = { ...t, offset }
    offset += pad4(t.data.length)
    return entry
  })

  const out = Buffer.alloc(offset)
  if (options.flavor === 'otf') out.write('OTTO', 0, 'latin1')
  else out.writeUInt32BE(0x00010000, 0)
  out.writeUInt16BE(placed.length, 4)
  for (const [i, t] of placed.entries()) {
    const row = 12 + i * 16
    out.write(t.tag, row, 'latin1')
    out.writeUInt32BE(t.offset, row + 8)
    out.writeUInt32BE(t.data.length, row + 12)
    t.data.copy(out, t.offset)
  }
  return out
}

const codesOf = (text: string): number[] => [...text].map(ch => ch.codePointAt(0)!)
const LATIN = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
const HANGUL = '느린빵가나다라마바사'
const MIXED_SAMPLE = 'Hello 느린빵 2026'

test('valid custom WOFF2 font with Hangul+Latin resolves ahead of Google Fonts and preserves WOFF2', async () => {
  const sfnt = buildSfnt(codesOf(LATIN + HANGUL), { variableWeight: [45, 920] })
  const woff2 = toWoff2(sfnt)
  const parsed = woff2FontOf(woff2)
  assert.ok(parsed, 'valid WOFF2 should parse cleanly')
  assert.equal(weightRangeOf(parsed), '45 920')
  assert.ok(glyphOf(parsed, 'A') > 0 && glyphOf(parsed, '빵') > 0)

  let fallbackCalls = 0
  const base: FontStore = {
    async wear() { fallbackCalls++; return { cuts: [], unfetched: [], lacking: [], unheld: [] } },
  }
  const assets: CustomFontAsset[] = [{ family: 'Pretendard', type: 'font/woff2', data: woff2 }]
  const store = withCustomFonts(base, assets)
  const letters = new Set([...MIXED_SAMPLE].filter(c => c > ' '))
  const worn = await store.wear({ stack: ['Pretendard', 'Noto Sans KR', 'sans-serif'], weight: 700, italic: false, letters: [...letters].join('') }, letters, [])

  assert.equal(fallbackCalls, 0, 'Google Fonts store must not be queried when custom font covers all letters')
  assert.equal(worn.cuts.length, 1)
  assert.equal(worn.cuts[0]!.family, 'Pretendard')
  assert.equal(worn.cuts[0]!.weight, '45 920')
  assert.equal(worn.cuts[0]!.format, 'woff2')
  assert.ok(worn.cuts[0]!.data.equals(woff2), 'valid WOFF2 bytes are preserved untouched')
  assert.match(face(worn.cuts[0]!), /format\("woff2"\)/)
  assert.deepEqual(worn.lacking, [])
  assert.deepEqual(worn.custom, [{ family: 'Pretendard', status: 'loaded', covered: true }])

  const usage = classifyCustomFontUsage('Pretendard', ['Pretendard'], worn.custom![0]!)
  assert.deepEqual(usage, { status: 'loaded', drew: 'Pretendard', used: ['Pretendard'] })
})

test('custom font overrides a Google Fonts family of the same name first', async () => {
  const woff2 = toWoff2(buildSfnt(codesOf(LATIN + HANGUL), { weight: 500 }))
  let googleCalls = 0
  const base: FontStore = {
    async wear() { googleCalls++; return { cuts: [], unfetched: [{ family: 'Noto Sans KR', why: 'should not be called' }], lacking: [], unheld: [] } },
  }
  const store = withCustomFonts(base, [{ family: 'Noto Sans KR', type: 'font/woff2', data: woff2 }])
  const letters = new Set([...'Hello빵'])
  const worn = await store.wear({ stack: ['Noto Sans KR'], weight: 400, italic: false, letters: 'Hello빵' }, letters, [])

  assert.equal(googleCalls, 0)
  assert.equal(worn.unfetched.length, 0)
  assert.equal(worn.cuts[0]!.weight, '500')
  assert.deepEqual(worn.custom, [{ family: 'Noto Sans KR', status: 'loaded', covered: true }])
})

test('valid TTF and OTF custom fonts run subsetting and expose release whole fonts', async () => {
  const ttf = buildSfnt(codesOf(LATIN + HANGUL), { flavor: 'ttf', weight: 400 })
  const otf = buildSfnt(codesOf(LATIN + HANGUL), { flavor: 'otf', weight: 700 })
  assert.ok(customFontOf(ttf, 'font/ttf'))
  assert.ok(customFontOf(otf, 'font/otf'))
  assert.equal(customFontOf(ttf, 'font/otf'), undefined, 'TTF bytes must not pass OTF magic check')
  assert.equal(customFontOf(otf, 'font/ttf'), undefined, 'OTF bytes must not pass TTF magic check')

  let cutCalls = 0
  const base: FontStore = { async wear() { return { cuts: [], unfetched: [], lacking: [], unheld: [] } } }
  const assets: CustomFontAsset[] = [
    { family: 'SUIT', type: 'font/ttf', data: ttf, weight: '400' },
    { family: 'SUIT', type: 'font/otf', data: otf, weight: '700' },
  ]
  const store = withCustomFonts(base, assets, {
    cut: async whole => { cutCalls++; return whole },
  })
  const letters = new Set([...'SUIT빵'])
  const wornBold = await store.wear({ stack: ['SUIT'], weight: 700, italic: false, letters: 'SUIT빵' }, letters, [])
  assert.equal(cutCalls, 1)
  assert.equal(wornBold.cuts[0]!.format, 'otf')
  assert.equal(wornBold.cuts[0]!.weight, '700')
  assert.match(face(wornBold.cuts[0]!), /format\("opentype"\)/)
  assert.deepEqual(wornBold.custom, [{ family: 'SUIT', status: 'loaded', covered: true }])

  const wholeFonts = withCustomWhole({ whole: async () => undefined }, assets)
  const packed = await wholeFonts.whole('SUIT', { weight: '700', italic: false })
  assert.ok(packed)
  assert.equal(packed.data.toString('latin1', 0, 4), 'wOF2')
})

test('missing Hangul glyphs report partial_hangul_fallback and delegate remaining Hangul to fallback family', async () => {
  const latinOnlyWoff2 = toWoff2(buildSfnt(codesOf(LATIN), { weight: 400 }))
  const koreanFallbackTtf = buildSfnt(codesOf(HANGUL), { weight: 400 })
  const delegatedLetters: string[] = []
  const base: FontStore = {
    async wear(used) {
      delegatedLetters.push(used.letters)
      return {
        cuts: [{ family: 'Noto Sans KR', weight: '400', italic: false, stretch: undefined, level: undefined, data: koreanFallbackTtf }],
        unfetched: [],
        lacking: [],
        unheld: [],
      }
    },
  }
  const store = withCustomFonts(base, [{ family: 'BrandLatin', type: 'font/woff2', data: latinOnlyWoff2 }])
  const letters = new Set([...'Hello느린빵'])
  const worn = await store.wear({ stack: ['BrandLatin', 'Noto Sans KR'], weight: 400, italic: false, letters: 'Hello느린빵' }, letters, [])

  assert.equal(worn.cuts.length, 2, 'custom font serves Latin and fallback font serves Hangul')
  assert.deepEqual(delegatedLetters, ['느린빵'], 'only uncovered Hangul letters are passed to the fallback family')
  assert.deepEqual(worn.lacking, [{ family: 'BrandLatin', letters: '느린빵' }])
  assert.equal(worn.custom?.length, 1)
  assert.equal(worn.custom![0]!.family, 'BrandLatin')
  assert.equal(worn.custom![0]!.status, 'partial_hangul_fallback')
  assert.equal(worn.custom![0]!.missingHangul, '느린빵')

  const usage = classifyCustomFontUsage('BrandLatin', ['BrandLatin', 'Noto Sans KR'], worn.custom![0]!)
  assert.equal(usage.status, 'partial_hangul_fallback')
  assert.equal(usage.drew, 'BrandLatin')
  assert.deepEqual(usage.used, ['BrandLatin', 'Noto Sans KR'])

  // Hangul-only text styled with a valid Latin-only custom font covers 0 letters,
  // so Chromium reports only the fallback family. Must remain partial_hangul_fallback, not corrupt.
  const hangulOnly = await store.wear({ stack: ['BrandLatin', 'Noto Sans KR'], weight: 400, italic: false, letters: '느린빵' }, new Set([...'느린빵']), [])
  assert.equal(hangulOnly.custom?.[0]?.status, 'partial_hangul_fallback')
  assert.equal(hangulOnly.custom?.[0]?.covered, false)
  const hangulOnlyUsage = classifyCustomFontUsage('BrandLatin', ['Noto Sans KR'], hangulOnly.custom![0]!)
  assert.equal(hangulOnlyUsage.status, 'partial_hangul_fallback')
  assert.equal(hangulOnlyUsage.drew, 'Noto Sans KR')
  assert.deepEqual(hangulOnlyUsage.used, ['Noto Sans KR'])

  // By contrast, when the custom font DID cover Latin letters (covered: true) yet the browser
  // drew everything in a fallback family, classify as corrupt load failure.
  const rejectedMixed = classifyCustomFontUsage('BrandLatin', ['DejaVu Sans'], worn.custom![0]!)
  assert.equal(rejectedMixed.status, 'corrupt')
  assert.equal(rejectedMixed.drew, 'DejaVu Sans')
  assert.deepEqual(rejectedMixed.used, ['DejaVu Sans'])
})

test('missing non-Hangul glyphs report partial_fallback (distinct from partial_hangul_fallback and loaded)', async () => {
  const hangulOnlyWoff2 = toWoff2(buildSfnt(codesOf(HANGUL), { weight: 400 }))
  const latinFallbackTtf = buildSfnt(codesOf(LATIN), { weight: 400 })
  const delegatedLetters: string[] = []
  const base: FontStore = {
    async wear(used) {
      delegatedLetters.push(used.letters)
      return {
        cuts: [{ family: 'Inter', weight: '400', italic: false, stretch: undefined, level: undefined, data: latinFallbackTtf }],
        unfetched: [],
        lacking: [],
        unheld: [{ first: 'Inter', last: 'Inter', letters: used.letters }],
      }
    },
  }
  const store = withCustomFonts(base, [{ family: 'HangulBrand', type: 'font/woff2', data: hangulOnlyWoff2 }])

  // Hangul-only sample where every glyph is covered -> loaded.
  const hangulCovered = await store.wear({ stack: ['HangulBrand', 'Inter'], weight: 400, italic: false, letters: '가나다' }, new Set([...'가나다']), [])
  assert.deepEqual(hangulCovered.custom, [{ family: 'HangulBrand', status: 'loaded', covered: true }])

  // Mixed sample where all Hangul is covered and only Latin 'A' is missing.
  const mixed = await store.wear({ stack: ['HangulBrand', 'Inter'], weight: 400, italic: false, letters: 'A가나다' }, new Set([...'A가나다']), [])
  assert.equal(mixed.cuts.length, 2)
  assert.deepEqual(delegatedLetters, ['A'])
  assert.deepEqual(mixed.lacking, [], 'missing Latin must not be reported as lacking Hangul')
  assert.deepEqual(mixed.unheld, [], 'the report of the custom font names its missing letters already')
  assert.equal(mixed.custom?.length, 1)
  assert.equal(mixed.custom![0]!.status, 'partial_fallback')
  assert.equal(mixed.custom![0]!.covered, true)
  assert.equal(mixed.custom![0]!.missingHangul, undefined)
  assert.equal(mixed.custom![0]!.missingOther, 'A')
  assert.match(mixed.custom![0]!.detail ?? '', /non-Hangul/)

  const mixedUsage = classifyCustomFontUsage('HangulBrand', ['HangulBrand', 'Inter'], mixed.custom![0]!)
  assert.equal(mixedUsage.status, 'partial_fallback')
  assert.equal(mixedUsage.drew, 'HangulBrand')
  assert.deepEqual(mixedUsage.used, ['HangulBrand', 'Inter'])

  // Latin-only text styled with a valid Hangul-only custom font covers 0 letters -> partial_fallback, not corrupt.
  const latinOnly = await store.wear({ stack: ['HangulBrand', 'Inter'], weight: 400, italic: false, letters: 'ABC' }, new Set([...'ABC']), [])
  assert.equal(latinOnly.custom?.[0]?.status, 'partial_fallback')
  assert.equal(latinOnly.custom?.[0]?.covered, false)
  const latinOnlyUsage = classifyCustomFontUsage('HangulBrand', ['Inter'], latinOnly.custom![0]!)
  assert.equal(latinOnlyUsage.status, 'partial_fallback')
  assert.equal(latinOnlyUsage.drew, 'Inter')
  assert.deepEqual(latinOnlyUsage.used, ['Inter'])

  // Browser runtime fallback for uncovered non-Hangul glyphs (e.g. emoji) on a statically loaded font reports partial_fallback.
  const runtimeFallback = classifyCustomFontUsage('Pretendard', ['Pretendard', 'Noto Color Emoji'], {
    family: 'Pretendard', status: 'loaded', covered: true,
  })
  assert.equal(runtimeFallback.status, 'partial_fallback')
  assert.equal(runtimeFallback.drew, 'Pretendard')
  assert.deepEqual(runtimeFallback.used, ['Pretendard', 'Noto Color Emoji'])
  assert.doesNotMatch(runtimeFallback.detail ?? '', /Hangul/)

  // Merging non-Hangul fallback and Hangul fallback preserves both missing sets under partial_hangul_fallback.
  const merged = mergeCustomReport(mixed.custom![0]!, {
    family: 'HangulBrand', status: 'partial_hangul_fallback', covered: true, missingHangul: '힣',
  })
  assert.equal(merged.status, 'partial_hangul_fallback')
  assert.equal(merged.missingHangul, '힣')
  assert.equal(merged.missingOther, 'A')
  assert.match(merged.detail ?? '', /Hangul.*non-Hangul/)
})

test('corrupt font bytes report corrupt status (distinct from partial_hangul_fallback) and fall back completely', async () => {
  const validWoff2 = toWoff2(buildSfnt(codesOf(LATIN + HANGUL)))
  // Corrupt the Brotli payload inside an otherwise valid WOFF2 header.
  const corruptBrotliWoff2 = Buffer.from(validWoff2)
  const compressedSize = validWoff2.readUInt32BE(20)
  corruptBrotliWoff2.fill(0xff, 51, Math.min(corruptBrotliWoff2.length, 51 + compressedSize))
  // Valid SFNT magic with truncated cmap subtable offset.
  const truncatedCmapTtf = Buffer.alloc(36)
  truncatedCmapTtf.writeUInt32BE(0x00010000, 0)
  truncatedCmapTtf.writeUInt16BE(1, 4)
  truncatedCmapTtf.write('cmap', 12, 'latin1')
  truncatedCmapTtf.writeUInt32BE(28, 20)
  truncatedCmapTtf.writeUInt32BE(8, 24)
  truncatedCmapTtf.writeUInt16BE(9, 30) // claims 9 subtables in 8 bytes

  const corruptCases: readonly CustomFontAsset[] = [
    { family: 'BrokenHtml', type: 'font/woff2', data: Buffer.from('<!doctype html><title>404</title>') },
    { family: 'BrokenBrotli', type: 'font/woff2', data: corruptBrotliWoff2 },
    { family: 'BrokenCmap', type: 'font/ttf', data: truncatedCmapTtf },
  ]

  for (const asset of corruptCases) {
    const delegated: string[] = []
    const base: FontStore = {
      async wear(used) { delegated.push(used.letters); return { cuts: [], unfetched: [], lacking: [], unheld: [] } },
    }
    const store = withCustomFonts(base, [asset])
    const letters = new Set([...'Hello빵'])
    const worn = await store.wear({ stack: [asset.family, 'Noto Sans KR'], weight: 400, italic: false, letters: 'Hello빵' }, letters, [])

    assert.equal(worn.cuts.length, 0, `${asset.family} must emit no @font-face cut`)
    assert.deepEqual(delegated, ['Hello빵'], `${asset.family} must pass ALL letters to fallback`)
    assert.equal(worn.custom?.length, 1)
    assert.equal(worn.custom![0]!.status, 'corrupt', `${asset.family} must be marked corrupt`)

    const usage = classifyCustomFontUsage(asset.family, ['Apple SD Gothic Neo'], worn.custom![0]!)
    assert.equal(usage.status, 'corrupt')
    assert.equal(usage.drew, 'Apple SD Gothic Neo')
    assert.deepEqual(usage.used, ['Apple SD Gothic Neo'])
  }

  // Subsetter failure on a syntactically valid TTF header is also recorded as corrupt, not crash.
  const validTtf = buildSfnt(codesOf(LATIN + HANGUL))
  const store = withCustomFonts(
    { async wear() { return { cuts: [], unfetched: [], lacking: [], unheld: [] } } },
    [{ family: 'BrokenGlyphs', type: 'font/ttf', data: validTtf }],
    { cut: async () => { throw new Error('the font could not be cut') } },
  )
  const worn = await store.wear({ stack: ['BrokenGlyphs'], weight: 400, italic: false, letters: 'A빵' }, new Set(['A', '빵']), [])
  assert.equal(worn.cuts.length, 0)
  assert.equal(worn.custom?.[0]?.status, 'corrupt')

  // Browser failing to use a statically valid font escalates to corrupt with browser-used family.
  const browserRejected = classifyCustomFontUsage('Pretendard', ['DejaVu Sans'], { family: 'Pretendard', status: 'loaded' })
  assert.equal(browserRejected.status, 'corrupt')
  assert.equal(browserRejected.drew, 'DejaVu Sans')
  assert.deepEqual(browserRejected.used, ['DejaVu Sans'])
})

test('protocol draft.fonts validates family names, MIME types, weights and duplicates', () => {
  const sha = 'a'.repeat(64)
  const ask = (fonts: unknown) => {
    const line = JSON.stringify({
      id: 1, ask: 'draw', frames: ['390'], brief: '',
      draft: { lang: 'ko', order: [], sheet: sha, parts: [], pictures: [], fonts },
    })
    return readLine(line).question()
  }
  const ok = ask([
    { family: 'Pretendard Variable', type: 'font/woff2', bytes: sha, weight: '45 920' },
    { family: 'Pretendard Variable', type: 'font/ttf', bytes: sha, weight: '700', italic: true },
  ])
  assert.equal(ok.ask, 'draw')

  for (const [why, bad] of [
    ['reserved generic family', [{ family: 'sans-serif', type: 'font/woff2', bytes: sha }]],
    ['CSS injection family', [{ family: 'Bad"; }', type: 'font/woff2', bytes: sha }]],
    ['descending weight range', [{ family: 'SUIT', type: 'font/woff2', bytes: sha, weight: '700 400' }]],
    ['unsupported font type', [{ family: 'SUIT', type: 'font/woff', bytes: sha }]],
    ['duplicate face', [{ family: 'SUIT', type: 'font/woff2', bytes: sha }, { family: 'suit', type: 'font/ttf', bytes: sha }]],
  ] as const) {
    assert.throws(() => ask(bad), /./, why)
  }
})
