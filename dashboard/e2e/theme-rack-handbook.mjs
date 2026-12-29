// Walk the product from the rack as well as from a shared chapter address.
// The page is backed by the gallery's empty test workspace.
import assert from 'node:assert/strict'
import { resizeDashboard, setContrast } from './theme-inspection.mjs'
import { checkJudgeNames } from './theme-legibility.mjs'
import { THEME_PRESETS } from '../src/lib/appearance-names.ts'
import { patchbayManualPath, patchbayPracticePath } from '../src/routes/paths.ts'

export async function checkRackHandbook({ page, size, capture, choose, visit }) {
  const phone = size === 'phone'
  const book = page.getByTestId('pb-handbook')
  const chapter = id => book.locator('[data-reading="' + id + '"]')
  const opener = page.getByTestId('pb-open-manual')
  const go = async id => {
    const contents = book.getByRole('button', { name: '목차', exact: true })
    if (await contents.isVisible()) await contents.click()
    await book.locator('[data-chapter="' + id + '"]').click()
    await chapter(id).waitFor()
  }
  const shot = async (name, detail) => {
    if (detail) await detail.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
    await capture(page, size + '-rack-handbook-' + name)
    const overflow = await book.evaluate(el => [el, el.querySelector('.pb-book-grid'), el.querySelector('article')]
      .filter(part => part.clientWidth && part.scrollWidth > part.clientWidth + 1)
      .map(part => ({
        pane: part.className, total: part.scrollWidth, available: part.clientWidth,
        protruding: [...part.children].filter(child => child.getBoundingClientRect().right >
          part.getBoundingClientRect().left + part.clientLeft + part.clientWidth + 1).map(child => child.className),
      })))
    assert.deepEqual(overflow, [], 'A reader pane overflows in ' + name)
  }
  const press = name => book.getByRole('button', { name, exact: typeof name === 'string' }).click()
  const outcome = value => book.locator('p[role="status"][data-outcome="' + value + '"]').waitFor()
  await choose(phone ? 'ink' : 'glass')
  await page.getByTestId('lanes-view-patchbay').click()
  await page.getByTestId('patchbay-new-patch-btn').click()
  const name = page.getByTestId('patchbay-new-patch-input')
  await name.fill('keep-this-input')
  const before = page.url()
  await opener.click()
  await chapter('start').waitFor()
  await shot('start')
  if (phone) await resizeDashboard(page, { width: 320, height: 720 })
  await go('rack')
  await press(/작업 제출/)
  await press(/채널로 답장/)
  await outcome('armed')
  assert(await book.locator('.wiring .run').isDisabled())
  await press(/디자인 검수팀/)
  await book.locator('[data-pb-wire]').waitFor({ state: 'attached' })
  await press('제출 신호 보내기')
  await outcome('passed')
  await book.getByRole('checkbox').check()
  await press('제출 신호 보내기')
  await outcome('closed')
  assert(await book.locator('.wiring p[data-outcome]').evaluate(status => {
    const pane = status.closest('article').getBoundingClientRect()
    const answer = status.getBoundingClientRect()
    return pane.top <= answer.top && answer.bottom <= pane.bottom
  }), 'Sending a signal left its result outside the reading pane')
  await shot('gate', book.locator('.chassis'))

  const search = book.getByRole('searchbox')
  await search.fill('공용 승인과 규칙')
  await search.press('Enter')
  await chapter('approval').waitFor()
  await shot('approval')
  await book.getByRole('checkbox', { name: '다른 대화에 게시' }).uncheck()
  await press('신호 시험')
  await outcome('matched')
  await press(/승인 규칙 보기/)
  await press('예시 저장')
  await press('신호 시험')
  await outcome('unmatched')
  await press(/승인 기록 따라가기/)
  await chapter('trace').waitFor()
  await book.getByRole('combobox').selectOption('waiting')
  await press(/사람에게 확인/)
  await shot('trace', book.locator('.bench [aria-live]'))

  await go('judges')
  await press('초안에서 분리')
  await outcome('moved')
  await press('같은 대화에 게시')
  await outcome('original')
  await checkJudgeNames(book.getByRole('group', { name: '분리한 초안' }))
  await shot('judges', book.locator('.split-example'))
  await book.getByRole('link', { name: '겹치는 작업' }).click()
  await chapter('overlap').waitFor()
  assert.equal(page.url(), before, 'A chapter link navigated away from the draft')
  await page.keyboard.press('Escape')
  await book.waitFor({ state: 'detached' })
  assert.equal(await name.inputValue(), 'keep-this-input', 'Escape discarded the patch ID')
  const checkFocus = async action => {
    const status = await opener.evaluate(el => {
      const focused = el.ownerDocument.activeElement
      return focused === el ? 'opener' : focused?.getAttribute('data-testid') || focused?.tagName
    })
    assert.equal(status, 'opener', 'The manual did not return focus after ' + action)
  }
  await checkFocus('Escape')
  await name.press('Escape')
  await name.waitFor({ state: 'detached' })

  await visit(patchbayManualPath('toml'), '[data-reading="toml"]')
  assert.equal(await page.getByTestId('patchbay-rack-root').count(), 0)
  const example = book.locator('.pb-book-file').first()
  await example.locator('summary').click()
  await example.locator('pre').waitFor()
  await shot('toml', example.locator('summary'))
  await search.fill('RADAR-FEED')
  await search.press('Enter')
  const matchingFile = book.locator('details[open][data-match]')
  await matchingFile.waitFor()
  assert(await matchingFile.evaluate(node => {
    const pane = node.closest('article').getBoundingClientRect()
    const match = node.querySelector('summary').getBoundingClientRect()
    return pane.top <= match.top && match.bottom <= pane.bottom
  }), 'The search result stayed outside the reading pane')
  // A change of theme must preserve an exercise in progress and its usable controls.
  if (phone) await resizeDashboard(page, { width: 390, height: 844 })
  await go('judges')
  await press('초안에서 분리')
  const trial = book.locator('.split-example aside')
  for (const preset of THEME_PRESETS) {
    await choose(preset)
    await page.evaluate(() => document.fonts.ready)
    await press('다른 대화에 게시')
    await outcome('original')
    await press('코드 실행')
    await outcome('moved')
    const fits = await trial.evaluate(section => [...section.querySelectorAll('button')].every(button =>
      button.scrollWidth <= button.clientWidth + 1 && button.scrollHeight <= button.clientHeight + 1))
    assert(fits, 'The action label is clipped in ' + preset)
    if (preset === 'machine') await shot('machine', trial)
  }
  await setContrast(page, 'more')
  await page.locator('html[data-dashboard-look]').waitFor({ state: 'detached' })
  await outcome('moved')
  await shot('contrast', trial)
  await setContrast(page, 'no-preference')
  await go('tools')
  const course = chapter('tools').getByRole('link', { name: /코스 2/ })
  assert.equal(await course.getAttribute('target'), '_blank')
  const practice = patchbayPracticePath('course-2')
  assert.equal(await course.getAttribute('href'), '#' + practice)
  // Follow a body link on the standalone page as well as in the modal above.
  await chapter('tools').getByRole('link', { name: '파일 02' }).click()
  await chapter('toml').waitFor()
  assert.equal(new URL(page.url()).hash, '#' + patchbayManualPath('toml'))
  await page.goBack()
  await chapter('tools').waitFor()
  assert.equal(new URL(page.url()).hash, '#' + patchbayManualPath('tools'))
  await visit(practice, '[data-track-id="track-tools-tapout"]')
  for (let step = 1; step <= 4; step++) {
    await page.getByTestId('pb-walkthrough-autofill').click()
    assert.equal(await page.getByTestId('pb-wt-step-' + step).getAttribute('data-state'), 'done')
  }
  await page.getByTestId('pb-practice-pulse').click()
  assert.equal(await page.getByTestId('patchbay-save-btn').count(), 0)
  await opener.click()
  await chapter('tools').waitFor()
  await page.getByRole('dialog', { name: '패치베이 사용 매뉴얼' }).getByRole('button', { name: '닫기', exact: true }).click()
  await book.waitFor({ state: 'detached' })
  await checkFocus('the Close button')
  await page.getByTestId('pb-practice-pulse').waitFor()
  console.info('In-product Patchbay handbook', size, 'local wiring, gate, split, trace, draft, chapter, tools lesson, themes and high contrast', THEME_PRESETS.length)
}
