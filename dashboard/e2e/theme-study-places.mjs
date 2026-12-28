import assert from 'node:assert/strict'
import { isPictureTheme } from '../src/lib/appearance-names.ts'
import { keeperPath, ROUTE } from '../src/routes/paths.ts'
import { choosePicture } from './theme-chat-pictures.mjs'
import { checkGuidePrompt } from './theme-study-guide.mjs'

/** Remember the actual image from a preset, then compare it with the same
 * picture under another palette. An inherited CSS value can be the wrong one. */
export async function checkLandscape(panel, picture, images) {
  const scene = panel.locator('.study-landscape')
  if (!picture || !isPictureTheme(picture)) {
    await scene.waitFor({ state: 'detached' })
    return
  }
  const image = await scene.evaluate(el => {
    const art = el.getBoundingClientRect()
    const heading = el.previousElementSibling.getBoundingClientRect()
    const close = el.nextElementSibling.getBoundingClientRect()
    return {
      inside: art.width > 0 && art.height > 0 && heading.right <= art.left && art.right <= close.left,
      background: getComputedStyle(el).backgroundImage,
    }
  })
  assert(image.inside && image.background !== 'none', JSON.stringify({ picture, image }))
  assert.equal(await scene.getAttribute('data-illustration'), picture)
  if (images.has(picture)) assert.equal(image.background, images.get(picture))
  else images.set(picture, image.background)
}

export async function checkStudyPlaces({
  page, mobile, capture, size, bar, panel, reading, images, openRound, press, publish, base,
}) {
  const visit = async (path, selector) => {
    await page.evaluate(address => { location.hash = address }, path)
    await page.locator('.ap-main:not([aria-busy]) ' + selector).first().waitFor()
  }
  const close = async name => {
    await press(name)
    await panel.waitFor({ state: 'detached' })
  }
  const invite = picture => bar.locator(`.study-guide[data-pose=invite][data-picture="${picture}"]`).waitFor()
  const palette = () => page.locator('html').evaluate(root => [
    root.dataset.localPalette, root.dataset.dashboardLook, getComputedStyle(root).getPropertyValue('--cta-bg'),
  ])
  const original = await palette()
  assert(original[0] && original[1] === base)
  const chat = keeperPath('dawn', 'chat')
  const picker = page.locator('.kp-chat-main .kp-chat-picture')
  await visit(chat, '.kp-chat-feed .kp-msg')
  await choosePicture(page, picker, 'ink', mobile)

  publish('afternoon-ask', '오후 퀴즈')
  await invite('ink')
  await capture(page, size + '-study-chat-invite')
  await openRound()
  await checkGuidePrompt({ panel, picture: 'ink', prompt: reading.prompt, pose: 'ask' })
  await checkLandscape(panel, 'ink', images)
  await capture(page, size + '-study-chat')
  const picked = panel.getByRole('button', { name: reading.choices.at(-1).label })
  if (mobile) {
    // A tap through a locator would first scroll the button into view.
    const edges = await picked.evaluate(el => {
      const region = el.closest('.study-question-body').getBoundingClientRect()
      const button = el.getBoundingClientRect()
      return { top: button.top - region.top, bottom: region.bottom - button.bottom, height: button.height }
    })
    assert(edges.top >= 0 && edges.bottom >= 0 && edges.height >= 44, JSON.stringify(edges))
    console.info(size, 'study last choice', edges)
    await picked.tap()
  } else await picked.click()
  await close('나중에 계속')

  const resume = async (picture, name) => {
    await invite(picture)
    await openRound()
    await checkGuidePrompt({ panel, picture, prompt: reading.prompt, pose: 'answer' })
    await checkLandscape(panel, picture, images)
    assert.equal(await picked.getAttribute('aria-pressed'), 'true')
    assert.deepEqual(await palette(), original)
    await capture(page, size + '-study-' + name)
    await close('나중에 계속')
  }
  await visit(chat + '?scope=personal&chatPicture=metro', '[data-testid=ma-turn-failed]')
  await page.locator('.kp-chat-main[data-illustration=metro]').waitFor()
  await resume('metro', 'personal')
  await choosePicture(page, picker, '', mobile)
  await invite(base)

  // Leave a local picture in force when going back to the list.
  await choosePicture(page, picker, 'lodge', mobile)
  await invite('lodge')
  await visit(ROUTE.lanes, '[data-testid=lanes-filter-input]')
  await invite(base)
  if (!mobile) {
    await page.getByRole('button', { name: '그림 선택' }).click()
    await page.getByTestId('lanes-look-lodge').click()
    await page.getByTestId('lanes-look').locator('.lk-stage canvas').first().waitFor()
    await resume('lodge', 'workflow')
    await page.getByTestId('lanes-view-flows').click()
    await page.getByTestId('lanes-filter-input').waitFor()
    await invite(base)
  }
  await openRound()
  await checkGuidePrompt({ panel, picture: base, prompt: reading.prompt, pose: 'answer' })
  await checkLandscape(panel, base, images)
  assert.deepEqual(await palette(), original)
  await picked.click()
  assert.equal(await picked.getAttribute('aria-pressed'), 'false')
  await close('나중에 계속')
  const defer = async () => {
    await bar.getByRole('button', { name: '나중에', exact: true }).click()
    await bar.getByRole('button', { name: '풀이와 점수' }).waitFor()
  }
  await defer()
  if (mobile) {
    const title = '이번 주에 바꾼 작업과 Wiki에 남은 근거를 다시 읽는 저녁 퀴즈'
    publish('evening-ask', title)
    await invite(base)
    await openRound()
    const heading = panel.getByRole('heading', { name: title, exact: true })
    const geometry = await heading.evaluate(el => {
      const r = el.getBoundingClientRect()
      const close = el.parentElement.querySelector('button').getBoundingClientRect()
      return {
        viewport: innerWidth, lines: Math.round(r.height / parseFloat(getComputedStyle(el).lineHeight)),
        titleInside: r.left >= 0 && r.top >= 0 && r.bottom <= innerHeight && r.right <= close.left
          && el.scrollWidth <= el.clientWidth && el.scrollHeight <= el.clientHeight,
        closeInside: close.top >= 0 && close.right <= innerWidth && close.bottom <= innerHeight,
      }
    })
    assert(geometry.lines > 1 && geometry.titleInside && geometry.closeInside, JSON.stringify(geometry))
    const dismiss = panel.getByRole('button', { name: '닫기', exact: true })
    await capture(page, size + '-study-long-title')
    await dismiss.tap()
    await panel.waitFor({ state: 'detached' })
    await defer()
    console.info(size, 'study long title', geometry)
  }
  console.info(size, 'study pictures', { base, chat: 'ink', personal: 'metro', workflow: mobile ? null : 'lodge', palette: original[0] })
}
