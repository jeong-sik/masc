import assert from 'node:assert/strict'
import { isPictureTheme } from '../src/lib/appearance-names.ts'

// Check the real question, including its accessible name and the selected
// control. Artwork cannot replace the prompt or intercept a pointer event.
export async function checkGuidePrompt({ panel, picture, prompt, pose }) {
  const group = panel.getByRole('group', { name: prompt, exact: true })
  const drawing = group.locator('.study-guide')
  await group.waitFor()
  if (!isPictureTheme(picture)) {
    await drawing.waitFor({ state: 'detached' })
    return
  }
  await drawing.waitFor()
  assert.equal(await drawing.getAttribute('data-picture'), picture)
  assert.equal(await drawing.getAttribute('data-pose'), pose)
  const layout = await drawing.evaluate(async guide => {
    await document.fonts.ready
    const text = guide.nextElementSibling
    const bubble = text.getBoundingClientRect()
    const art = guide.getBoundingClientRect()
    const parent = guide.parentElement.getBoundingClientRect()
    const css = getComputedStyle(guide)
    const still = matchMedia('(prefers-reduced-motion: reduce)').matches
      || document.documentElement.dataset.reduceMotion === 'on' || guide.dataset.picture === 'quiet'
    const animations = [guide, ...guide.querySelectorAll('*')].map(el => getComputedStyle(el).animationName)
    return {
      hidden: guide.getAttribute('aria-hidden') === 'true' && guide.tabIndex < 0,
      passive: css.pointerEvents === 'none',
      beside: art.width > 0 && bubble.width > 0 && art.right <= bubble.left,
      inside: bubble.right <= parent.right + 1 && text.scrollWidth <= text.clientWidth,
      still, moves: animations.some(name => name !== 'none'),
    }
  })
  assert(layout.hidden && layout.passive && layout.beside && layout.inside, JSON.stringify({ picture, layout }))
  if (layout.still) assert(!layout.moves, 'Respect a quiet picture and reduced motion')
  else if (picture === 'cult') assert(layout.moves, 'The candle speaks when motion is enabled')
}

export async function askAgain({ page, panel, picked, reading, capture, size }) {
  // Reopen the saved choice, take it back, then choose a different answer.
  // Neither answer can tell the candle whether it is right.
  const check = pose => checkGuidePrompt({ panel, picture: 'cult', prompt: reading.prompt, pose })
  await picked.click()
  assert.equal(await picked.getAttribute('aria-pressed'), 'false')
  assert(await panel.getByRole('button', { name: /다음 문제/ }).isDisabled())
  await check('ask')
  await capture(page, size + '-study-ask')
  await panel.getByRole('button', { name: reading.choices[1].label }).click()
  await check('answer')
  await picked.click()
  assert.equal(await picked.getAttribute('aria-pressed'), 'true')
  await check('answer')
}
