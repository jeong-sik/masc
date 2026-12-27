import assert from 'node:assert/strict'
import { checkLargePreferences } from './theme-accent-previews.mjs'
import { keeperPath, ROUTE } from '../src/routes/paths.ts'
import { checkButton } from './theme-inspection.mjs'
import { checkPictureGallery, openPictureGallery } from './theme-chat-pictures.mjs'
import { checkNarrowComposer } from './keeper-chat-reading.mjs'
import { checkLargeMenu, checkPhoneTabs } from './theme-mobile-navigation.mjs'

// The button can fit while the last letter of a name wraps on its own.
// Measure words in the actual typeface, including the user's text scale.
async function checkNames(container, surface) {
  const report = await container.evaluate(async root => {
    await document.fonts.ready
    const words = new Intl.Segmenter(document.documentElement.lang, { granularity: 'word' })
    const range = document.createRange()
    const split = []
    const buttons = root.querySelectorAll('.dl-pictures button[data-theme-option]')
    for (const button of buttons) {
      const label = button.querySelector('.up-swatch-label')
      const nodes = document.createTreeWalker(label, NodeFilter.SHOW_TEXT)
      for (let text = nodes.nextNode(); text; text = nodes.nextNode()) {
        for (const { segment, index, isWordLike } of words.segment(text.data)) {
          if (!isWordLike) continue
          range.setStart(text, index)
          range.setEnd(text, index + segment.length)
          const rects = [...range.getClientRects()]
          if (rects.some(rect => rect.top !== rects[0].top)) split.push(button.dataset.themeOption)
        }
      }
    }
    return { count: buttons.length, split, overflow: root.scrollWidth - root.clientWidth,
      scale: document.documentElement.style.getPropertyValue('--ui-scale') }
  })
  console.info('Scaled pictures', surface, JSON.stringify(report))
  assert(report.count && !report.overflow)
  assert.deepEqual(report.split, [], 'Keep words together on ' + surface)
}

// Finish the phone conversation in its own context. Change scale and
// language with the same controls the reader uses, then revisit the chat.
export async function checkScaledPictures(page, visit, capture) {
  const account = page.getByTestId('account-appearance')
  const settings = () => visit(ROUTE.accountProfile, '[data-testid=account-appearance]')
  await settings()
  const scale = account.getByRole('slider', { name: '전체 크기' })
  await scale.press('End')
  const max = await scale.evaluate(node => node.max)
  await page.waitForFunction(value => document.documentElement.style.getPropertyValue('--ui-scale') === value, max)
  const open = () => visit(keeperPath('dawn', 'chat') + '?chatPicture=lodge', '.kp-chat-main[data-illustration=lodge] .kp-chat-jump')
  const opener = page.locator('.kp-chat-toolbar .kp-chat-picture')
  await open()
  for (const scheme of ['light', 'dark']) {
    await page.emulateMedia({ forcedColors: 'active', colorScheme: scheme })
    await page.locator('.kp-chat-main:not([data-illustration])').waitFor()
    await checkPictureGallery({ page, opener, mobile: true, contrast: true, name: 'large-forced-' + scheme, capture })
    await checkButton(opener)
    assert(await opener.evaluate(button => {
      const css = getComputedStyle(button)
      return button.matches(':focus-visible') && css.outlineStyle !== 'none'
        && css.color !== css.backgroundColor && css.outlineColor !== css.backgroundColor
    }), 'Keep the system focus ring after the dialog closes')
    await capture(page, 'large-return-' + scheme)
    await checkNarrowComposer(page, capture, 'large-' + scheme)
  }
  await page.emulateMedia({ forcedColors: 'none', colorScheme: 'light' })
  await settings()
  await checkPhoneTabs(page, 'large-ko')
  await account.getByRole('radio', { name: 'English' }).tap()
  await page.locator('html[lang=en]').waitFor()
  await checkLargePreferences(page, account, capture)
  const options = account.locator('.dl-options')
  await options.locator('.dl-pictures button').first().scrollIntoViewIfNeeded()
  await capture(page, 'large-account-pictures')
  await checkNames(options, 'account')
  await checkPhoneTabs(page, 'large-en')
  await checkLargeMenu(page, capture)
  await open()
  const dialog = await openPictureGallery(page, opener, true)
  const buttons = dialog.locator('.dl-pictures button')
  await page.keyboard.press('Home')
  await page.keyboard.press('ArrowRight')
  await buttons.first().and(page.locator(':focus')).waitFor()
  await capture(page, 'large-chat-pictures')
  await checkNames(dialog, 'chat')
  const next = await buttons.nth(1).getAttribute('data-theme-option')
  await page.keyboard.press('ArrowDown')
  await buttons.nth(1).and(page.locator(':focus')).waitFor()
  await page.keyboard.press('Enter')
  await dialog.waitFor({ state: 'detached' })
  await opener.and(page.locator(':focus')).waitFor()
  await page.locator(`.kp-chat-main[data-illustration="${next}"]`).waitFor()
}
