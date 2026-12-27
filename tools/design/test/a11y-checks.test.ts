// Pass/fail paired tests for ship-certified accessibility checks:
// 1. WCAG 2.2 luminance contrast + APCA-W3 0.0.98G-4g Lc (separate metrics)
// 2. WCAG 2.2 2.4.11/2.4.13 focus-ring 3:1 contrast & visibility
// 3. WCAG 2.2 2.3.1 General & Red Flash with exact observed window
// 4. Deterministic semantic a11y checks (labels, heading order, main landmark)
// 5. Unmeasurable values and check errors are never reported as pass.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import {
  A11Y_HEADING_RULE, A11Y_LABEL_RULE, A11Y_LANDMARK_RULE, auditSemanticHtml, evaluateApca,
  evaluateSemanticA11y, evaluateWcagContrast, isA11yPass, WCAG_CONTRAST_RULE,
} from '../src/a11y.ts'
import { APCA_VERSION, apcaHex } from '../src/colour.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { evaluateFlash, flashing, SMALL, WCAG_FLASH_RULE } from '../src/flashes.ts'
import { evaluateFocusIndicator, FOCUS_CONTRAST_RULE, FOCUS_CONTRAST_THRESHOLD, focusRingContrast } from '../src/states.ts'
import { verdictOf } from '../src/verdict.ts'

type Colour = readonly [r: number, g: number, b: number]

function solidPixels(width: number, height: number, colour: (x: number, y: number) => Colour): Pixels {
  const data = new Uint8Array(width * height * 3)
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const [r, g, b] = colour(x, y), i = (y * width + x) * 3
      data[i] = r; data[i + 1] = g; data[i + 2] = b
    }
  }
  return { width, height, channels: 3, data }
}

test('APCA-W3 0.0.98G-4g matches reference polarity values and stays separate from WCAG 2.2 contrast', () => {
  // Reference values for APCA-W3 0.0.98G-4g: #000 on #fff ≈ +106.04, #fff on #000 ≈ -107.88.
  const bow = apcaHex('#000000', '#ffffff')!
  const wob = apcaHex('#ffffff', '#000000')!
  assert.ok(Math.abs(bow - 106.04) < 0.2, `expected BoW ~106.04, got ${bow}`)
  assert.ok(Math.abs(wob - (-107.88)) < 0.2, `expected WoB ~-107.88, got ${wob}`)

  // Fixed font (16px, weight 400): vary ONLY foreground colour for pass vs fail.
  const passApca = evaluateApca({ textHex: '#1f2328', backgroundHex: '#ffffff', sizePx: 16, weight: 400, at: 'e1' })
  const failApca = evaluateApca({ textHex: '#9a9a9a', backgroundHex: '#ffffff', sizePx: 16, weight: 400, at: 'e1' })
  assert.equal(passApca.rule, APCA_VERSION)
  assert.equal(passApca.status, 'pass')
  assert.equal(isA11yPass(passApca), true)
  assert.ok((passApca.measured ?? 0) > 100)
  assert.equal(failApca.status, 'fail')
  assert.equal(isA11yPass(failApca), false)
  assert.ok(Math.abs(failApca.measured ?? 0) < (failApca.threshold ?? 0))

  // Polarity asymmetry: #888888 on #ffffff vs #ffffff on #888888 share identical WCAG 2.2 ratio (~3.54, fail 4.5),
  // while APCA reports opposite polarity and distinct Lc magnitudes as a separate metric.
  const wcagNormal = evaluateWcagContrast({ textHex: '#888888', backgroundHex: '#ffffff', sizePx: 16, weight: 400, at: 'e2' })
  const wcagReverse = evaluateWcagContrast({ textHex: '#ffffff', backgroundHex: '#888888', sizePx: 16, weight: 400, at: 'e2' })
  const apcaNormal = evaluateApca({ textHex: '#888888', backgroundHex: '#ffffff', sizePx: 16, weight: 400, at: 'e2' })
  const apcaReverse = evaluateApca({ textHex: '#ffffff', backgroundHex: '#888888', sizePx: 16, weight: 400, at: 'e2' })
  assert.equal(wcagNormal.rule, WCAG_CONTRAST_RULE)
  assert.equal(wcagNormal.status, 'fail')
  assert.equal(wcagReverse.status, 'fail')
  assert.equal(wcagNormal.measured, wcagReverse.measured)
  assert.ok((apcaNormal.measured ?? 0) > 60 && apcaNormal.status === 'pass')
  assert.ok((apcaReverse.measured ?? 0) < -65 && apcaReverse.status === 'pass')
  assert.notEqual(Math.abs(apcaNormal.measured!), Math.abs(apcaReverse.measured!))
})

test('unmeasurable contrast values and check errors are never reported as pass', () => {
  const cases = [
    evaluateApca({ textHex: 'not-a-hex', backgroundHex: '#ffffff', sizePx: 16, at: 'e3' }),
    evaluateApca({ textHex: undefined, backgroundHex: '#ffffff', sizePx: 16, at: 'e3' }),
    evaluateApca({ textHex: '#000000', backgroundHex: '#ffffff', sizePx: Number.NaN, at: 'e3' }),
    evaluateApca({ textHex: '#000000', backgroundHex: '#ffffff', sizePx: 16, at: 'e3', error: 'pixel capture failed' }),
    evaluateWcagContrast({ textHex: 'bad', backgroundHex: '#ffffff', sizePx: 16, at: 'e3' }),
    evaluateWcagContrast({ textHex: '#000000', backgroundHex: '#ffffff', sizePx: 16, at: 'e3', error: 'renderer crashed' }),
  ]
  for (const result of cases) {
    assert.ok(result.status === 'unmeasurable' || result.status === 'error', `${result.say} had status ${result.status}`)
    assert.equal(isA11yPass(result), false)
  }
  // Unmeasurable contrast reading ([0, 1], valid for Rocq whole >= 1) and defensive zero-denominator ([0, 0]) both fail verdictOf.
  assert.equal(verdictOf({ low: [45, 10] }, [{ value: [0, 1], say: 'contrast unmeasurable' }]).kind, 'broken')
  assert.equal(verdictOf({ low: [3, 1] }, [{ value: [0, 1], say: 'contrast unmeasurable' }]).kind, 'broken')
  assert.equal(verdictOf({ low: [45, 10] }, [{ value: [0, 0], say: 'contrast unmeasurable' }]).kind, 'broken')
})

test('focus-ring 3:1 check passes strong ring and fails faint, missing, obscured or unmeasurable indicators', () => {
  const W = 100, H = 60, PAPER: Colour = [255, 255, 255], STRONG: Colour = [0, 85, 204], FAINT: Colour = [215, 215, 215]
  const rest = solidPixels(W, H, () => PAPER)
  const inset = (x: number, y: number) => Math.min(x, y, W - 1 - x, H - 1 - y)
  const withRing = (ring: Colour) => solidPixels(W, H, (x, y) => (inset(x, y) >= 4 && inset(x, y) <= 6 ? ring : PAPER))

  // Varying ONLY ring colour on fixed geometry/font: strong passes (>= 3.0), faint fails (< 3.0).
  const pass = focusRingContrast(rest, withRing(STRONG), W / 2, 'e12')
  assert.equal(pass.status, 'pass')
  assert.equal(isA11yPass(pass), true)
  assert.equal(pass.rule, FOCUS_CONTRAST_RULE)
  assert.equal(pass.threshold, FOCUS_CONTRAST_THRESHOLD)
  assert.equal(pass.at, 'e12')
  assert.ok((pass.measured ?? 0) >= 3.0)

  const failLow = focusRingContrast(rest, withRing(FAINT), W / 2, 'e12')
  assert.equal(failLow.status, 'fail')
  assert.equal(isA11yPass(failLow), false)
  assert.equal(failLow.rule, FOCUS_CONTRAST_RULE)
  assert.equal(failLow.threshold, FOCUS_CONTRAST_THRESHOLD)
  assert.equal(failLow.at, 'e12')
  assert.ok((failLow.measured ?? 99) < 3.0)

  // Invisible focus indicator (no pixel change) fails.
  const failNone = focusRingContrast(rest, rest, W / 2, 'e12')
  assert.equal(failNone.status, 'fail')
  assert.equal(failNone.measured, 1)

  // Obscured focus indicator fails WCAG 2.4.11 even if ring pixels exist.
  const failObscured = focusRingContrast(rest, withRing(STRONG), W / 2, 'e12', { obscured: true })
  assert.equal(failObscured.status, 'fail')

  // Unmeasurable inputs (mismatched frame sizes or NaN contrast) are never pass.
  const mismatch = focusRingContrast(rest, solidPixels(50, 30, () => PAPER), W / 2, 'e12')
  assert.equal(mismatch.status, 'unmeasurable')
  assert.equal(isA11yPass(mismatch), false)
  const nanFocus = evaluateFocusIndicator({ mark: 'e12', noticed: { points: 10, contrast: Number.NaN } })
  assert.equal(nanFocus.status, 'unmeasurable')
  assert.equal(isA11yPass(nanFocus), false)
})

test('WCAG 2.3.1 red flash detects equiluminant saturated red transitions with exact window and excludes unmeasurable', () => {
  const W = 100, H = 60, CELL = 8, PICTURES = 61
  const RED: Colour = [255, 0, 0]       // L ≈ 0.2126, R/(R+G+B) = 1.0 >= 0.8, (R-G-B)*320 = 320
  const EQUILUM_GREEN: Colour = [0, 149, 0] // L ≈ 0.2149 (ΔL = 0.0023 < 0.10, so 0 general flashes)
  const PINK: Colour = [255, 204, 204]  // R/(R+G+B) ≈ 0.45 < 0.8 (not saturated red)
  const GREY: Colour = [204, 204, 204]
  const DARK_RED_A: Colour = [102, 0, 0] // (R-G-B)*320 ≈ 42.5
  const DARK_RED_B: Colour = [85, 0, 0]  // (R-G-B)*320 ≈ 29.1 (Δ ≈ 13.4 <= 20)

  const sequence = (at: (share: number, x: number, y: number) => Colour): Pixels[] =>
    Array.from({ length: PICTURES }, (_, i) => solidPixels(W, H, (x, y) => at(i / (PICTURES - 1), x, y)))
  const toggle = (times: number, share: number, a: Colour, b: Colour): Colour =>
    (Math.floor(share * times * 2) % 2 ? b : a)

  // FAIL: Equiluminant saturated red <-> green at 5x/s in window 250..1250ms.
  const redFailFrames = sequence(share => toggle(5, share, RED, EQUILUM_GREEN))
  const redFlash = flashing(redFailFrames, CELL, 250)
  assert.ok(redFlash, 'equiluminant saturated red 5x/s must trigger red flash')
  assert.equal(redFlash.kind, 'red')
  assert.equal(redFlash.generalTimes, 0, 'general luminance flash must be 0 for equiluminant red/green')
  assert.equal(redFlash.redTimes, 5)
  assert.equal(redFlash.times, 5)
  assert.ok(redFlash.area > SMALL)
  assert.deepEqual(redFlash.window, { from_ms: 250, to_ms: 1250 })
  assert.match(redFlash.rule, /WCAG 2\.2 2\.3\.1/)

  const failCheck = evaluateFlash(redFailFrames, CELL, 250, 'e7')
  assert.equal(failCheck.status, 'fail')
  assert.equal(isA11yPass(failCheck), false)
  assert.equal(failCheck.threshold, 3)
  assert.equal(failCheck.measured, 5)
  assert.deepEqual(failCheck.window, { from_ms: 250, to_ms: 1250 })
  assert.equal(failCheck.at, 'e7')

  // Paired PASS: vary ONLY frequency (3x/s <= threshold).
  const freqPass = evaluateFlash(sequence(share => toggle(3, share, RED, EQUILUM_GREEN)), CELL, 250, 'e7')
  assert.equal(freqPass.status, 'pass')

  // Paired PASS: vary ONLY saturation (pink is below R/(R+G+B) >= 0.8).
  const unsatPass = evaluateFlash(sequence(share => toggle(5, share, PINK, GREY)), CELL, 0)
  assert.equal(unsatPass.status, 'pass')

  // Paired PASS: vary ONLY Δ(R-G-B) magnitude (delta <= 20).
  const smallDeltaPass = evaluateFlash(sequence(share => toggle(5, share, DARK_RED_A, DARK_RED_B)), CELL, 0)
  assert.equal(smallDeltaPass.status, 'pass')

  // Paired PASS: vary ONLY area (12x12 cells * 8px = 9216px² <= SMALL).
  const smallAreaFrames = sequence((share, x, y) => (x < 12 && y < 12 ? toggle(5, share, RED, EQUILUM_GREEN) : EQUILUM_GREEN))
  assert.equal(evaluateFlash(smallAreaFrames, CELL, 0).status, 'pass')

  // Unmeasurable flash inputs are never pass.
  for (const bad of [
    evaluateFlash([], CELL, 0),
    evaluateFlash([redFailFrames[0]!], CELL, 0),
    evaluateFlash(redFailFrames, 0, 0),
    evaluateFlash(redFailFrames, CELL, Number.NaN),
  ]) {
    assert.equal(bad.status, 'unmeasurable')
    assert.equal(bad.rule, WCAG_FLASH_RULE)
    assert.equal(isA11yPass(bad), false)
  }
})

test('deterministic semantic a11y checks catch missing labels, skipped headings, and missing main landmark', () => {
  const validHtml = `
    <main>
      <h1 data-design-mark="e1">느린빵</h1>
      <h2 data-design-mark="e2">예약</h2>
      <form>
        <label for="buyer">이름</label>
        <input id="buyer" data-design-mark="e3" type="text">
        <label>전화 <input data-design-mark="e4" type="tel"></label>
        <select data-design-mark="e5" aria-label="요일"><option>목요일</option></select>
        <p id="memo-lbl">요청사항</p>
        <textarea data-design-mark="e6" aria-labelledby="memo-lbl"></textarea>
        <input type="hidden" name="csrf" value="1">
        <input type="submit" value="보내기">
      </form>
    </main>`
  const passing = auditSemanticHtml(validHtml)
  assert.ok(passing.length === 3 && passing.every(isA11yPass), passing.map(c => `${c.id}:${c.status}`).join(', '))

  // Vary ONLY form control label (placeholder alone is not an accessible label).
  const missingLabel = auditSemanticHtml('<main><h1>느린빵</h1><input data-design-mark="e9" placeholder="이름"></main>')
  const labelFail = missingLabel.find(c => c.id === 'a11y.label')!
  assert.equal(labelFail.status, 'fail')
  assert.equal(labelFail.rule, A11Y_LABEL_RULE)
  assert.equal(labelFail.at, 'e9')
  assert.equal(missingLabel.find(c => c.id === 'a11y.heading-order')?.status, 'pass')
  assert.equal(missingLabel.find(c => c.id === 'a11y.landmark-main')?.status, 'pass')

  // Vary ONLY heading hierarchy (h1 -> h3 skip).
  const skippedHeading = auditSemanticHtml('<main><h1 data-design-mark="e1">느린빵</h1><h3 data-design-mark="e4">메뉴</h3></main>')
  const headingFail = skippedHeading.find(c => c.id === 'a11y.heading-order')!
  assert.equal(headingFail.status, 'fail')
  assert.equal(headingFail.rule, A11Y_HEADING_RULE)
  assert.equal(headingFail.at, 'e4')
  assert.equal(headingFail.threshold, 2)
  assert.equal(headingFail.measured, 3)

  // Stepping back up (h1 -> h2 -> h3 -> h2) is valid.
  const nestedHeadings = auditSemanticHtml('<main><h1>A</h1><h2>B</h2><h3>C</h3><h2>D</h2></main>')
  assert.equal(nestedHeadings.find(c => c.id === 'a11y.heading-order')?.status, 'pass')

  // Vary ONLY main landmark (replace <main> with <div>).
  const noMain = auditSemanticHtml('<div><h1>느린빵</h1></div>')
  const landmarkFail = noMain.find(c => c.id === 'a11y.landmark-main')!
  assert.equal(landmarkFail.status, 'fail')
  assert.equal(landmarkFail.rule, A11Y_LANDMARK_RULE)
  assert.equal(landmarkFail.at, 'body')

  // role="main" satisfies the landmark requirement.
  assert.equal(auditSemanticHtml('<div role="main"><h1>느린빵</h1></div>').find(c => c.id === 'a11y.landmark-main')?.status, 'pass')

  // Undefined semantic facts must report unmeasurable, never pass.
  const missingFacts = evaluateSemanticA11y(undefined)
  assert.equal(missingFacts[0]?.status, 'unmeasurable')
  assert.equal(isA11yPass(missingFacts[0]!), false)
})
