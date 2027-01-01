import assert from 'node:assert/strict'
import { contrastRatio } from '../src/lib/srgb-contrast.ts'

// Set both faces, the light and the cast shadow to the same instant.
async function seek(reader, fraction, side) {
  return reader.locator('.cb-spread').evaluate((spread, { fraction, side }) => {
    const motions = spread.getAnimations({ subtree: true }).filter(a =>
      a instanceof CSSAnimation && ['cb-turn', 'cb-open', 'cb-paper-light', 'cb-page-shadow', 'cb-settle'].includes(a.animationName))
    if (!motions.length) return null
    if (fraction === 1) {
      for (const motion of motions) motion.finish()
      return null
    }
    function move(progress) {
      for (const motion of motions) {
        motion.pause()
        motion.currentTime = motion.effect.getComputedTiming().endTime * progress
      }
    }
    if (!side) {
      move(fraction)
      return null
    }
    const leaf = spread.querySelector('.cb-outgoing > ' + side) ?? spread.querySelector('.cb-leaf')
    move(0)
    const page = spread.querySelector(':scope > ' + side).getBoundingClientRect()
    const start = leaf.getBoundingClientRect()
    for (const edge of ['left', 'right', 'top', 'bottom']) {
      if (Math.abs(start[edge] - page[edge]) > 1) throw new Error('Turning paper misses the ' + edge + ' edge')
    }
    move(fraction)
    return new DOMMatrixReadOnly(getComputedStyle(leaf).transform).m13
  }, { fraction, side })
}

export const pauseTurn = (reader, side) => seek(reader, .25, side)

export async function finishTurn(reader) {
  await seek(reader, 1)
  await reader.locator('.cb-outgoing > .cb-paper').first().waitFor({ state: 'detached' })
}

// Read the ink on the moving plane, not the ink on a stationary page
// underneath. The rect is the transformed first line, including perspective.
async function inkContrast(line, frame) {
  const pixels = await line.evaluate(async (element, png) => {
    const range = document.createRange()
    range.selectNodeContents(element)
    const rect = range.getClientRects()[0]
    const image = new Image()
    image.src = 'data:image/png;base64,' + png
    await image.decode()
    const scale = image.naturalWidth / innerWidth
    const canvas = document.createElement('canvas')
    canvas.width = rect.width * scale
    canvas.height = rect.height * scale
    const ctx = canvas.getContext('2d')
    ctx.drawImage(image, -rect.left * scale, -rect.top * scale)
    return Array.from(ctx.getImageData(0, 0, canvas.width, canvas.height).data)
  }, frame.toString('base64'))
  let lightest = 0, darkest = Infinity
  for (let i = 0; i < pixels.length; i += 4) {
    const light = contrastRatio([0, 0, 0], [pixels[i] / 255, pixels[i + 1] / 255, pixels[i + 2] / 255])
    lightest = Math.max(lightest, light)
    darkest = Math.min(darkest, light)
  }
  return lightest / darkest
}

function averageShift(before, after) {
  const sums = [0, 0, 0]
  for (let i = 0; i < before.length; i++) if (i % 4 < 3) sums[i % 4] += after[i] - before[i]
  return Math.max(...sums.map(sum => Math.abs(sum) / (before.length / 4)))
}

// Switch the spread under the visible face from black to white. The
// exposed edge should change, but neither the ink nor the open page
// across the spine may be covered by the other face. WebKit rounds shaded
// pixels up or down differently when it repaints, even over the same colour.
// A page showing through moves every pixel the same way, so read the average
// over a short strip, in 8-bit steps.
async function checkOpacity(page, face, below, left) {
  const sheet = await face.boundingBox()
  const flat = await below.boundingBox()
  const tip = left ? sheet.x : sheet.x + sheet.width
  const edge = left ? flat.x : flat.x + flat.width
  const covered = Math.round(sheet.x + sheet.width / 2)
  const exposed = Math.round((edge + tip) / 2)
  const margin = await below.evaluate(paper => parseFloat(getComputedStyle(paper).paddingInlineStart))
  const across = Math.round(left ? flat.x + flat.width + margin : flat.x - margin)
  const clip = { x: 0, y: Math.round(flat.y + flat.height / 2), width: page.viewportSize().width, height: 1 }
  const recolor = filter => below.evaluate((under, value) => {
    for (const paper of under.parentElement.querySelectorAll(':scope > .cb-paper')) paper.style.filter = value
  }, filter)
  async function probe(filter) {
    await recolor(filter)
    const line = await page.screenshot({ clip, animations: 'allow', scale: 'css' })
    return page.evaluate(async ({ png, covered, exposed, across }) => {
      const img = new Image()
      img.src = 'data:image/png;base64,' + png
      await img.decode()
      const canvas = document.createElement('canvas')
      canvas.width = img.naturalWidth
      canvas.height = 1
      const ctx = canvas.getContext('2d')
      ctx.drawImage(img, 0, 0)
      const strip = x => Array.from(ctx.getImageData(x - 20, 0, 41, 1).data)
      const at = x => Array.from(ctx.getImageData(x, 0, 1, 1).data.slice(0, 3), c => c / 255)
      return { covered: strip(covered), exposed: at(exposed), across: strip(across) }
    }, { png: line.toString('base64'), covered, exposed, across })
  }
  try {
    const black = await probe('brightness(0)')
    const white = await probe('brightness(0) invert(1)')
    const outside = contrastRatio(black.exposed, white.exposed)
    const inside = averageShift(black.covered, white.covered)
    const opposite = averageShift(black.across, white.across)
    console.info('Constitution under-page change', { outside, inside, opposite })
    assert(outside >= 4.5, 'The experiment must visibly change the uncovered paper')
    assert(inside < .5, 'Another page is showing through or covering the visible ink')
    assert(opposite < .5, 'An edge-on face is still hanging over the opposite page')
  } finally {
    await recolor('')
  }
}

export async function checkPaper({ page, reader, capture, direction }) {
  const live = '.cb-spread > '
  const prior = '.cb-outgoing > '
  for (const [index, progress] of [.12, .36, .64, .88].entries()) {
    const front = progress < .5
    const left = front === (direction === 'back')
    const side = left ? '.cb-left' : '.cb-right'
    const face = reader.locator((front ? prior : live) + side)
    const below = reader.locator((front ? live : prior) + side)
    await seek(reader, progress)
    assert(await face.evaluate(el => new DOMMatrixReadOnly(getComputedStyle(el).transform).m11 > 0),
      'The printed face is reversed')
    const frame = await capture(page, `desktop-constitution-${direction}-${index}`, { keepMotion: true })
    const ratio = await inkContrast(face.locator(left ? '.cb-article' : 'h2'), frame)
    console.info('Constitution text contrast during turn', direction, progress, ratio)
    assert(ratio >= 4.5, 'Missing ink on the turning page')
    if (progress === .36 || progress === .64) await checkOpacity(page, face, below, left)
  }
}
