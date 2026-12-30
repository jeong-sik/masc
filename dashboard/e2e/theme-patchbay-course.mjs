import assert from 'node:assert/strict'
import { parse } from 'smol-toml'
import { patchbayCoursePath, patchbayManualPath, patchbayPracticePath, patchbayRecipePath } from '../src/routes/paths.ts'

/** Navigate through the shell, including a same-tab history move and a full
 * reload. The exercise uses the bundled roster and needs no stubbed trial. */
export async function checkCourse({ page, size, capture }) {
  const phone = size === 'phone'
  if (phone) await page.setViewportSize({ width: 320, height: 720 })
  const course = page.getByTestId('patchbay-course')
  const button = name => course.getByRole('button', { name })
  const pick = item => phone ? item.tap() : item.click()
  const show = async name => {
    await capture(page, size + '-course-' + name)
    const wider = await course.evaluate(view => [
      document.documentElement, view,
      ...view.querySelectorAll('.pc-main,.pc-box,.pc-diagram,.pc-diagram-stage,.pc-diagram-bar,.pc-target-card,.pc-card-head,.pc-socket-copy,.pc-wire-head,.pc-wire-badges,.pc-flow-item,.pc-flow-node,.pc-flow-wire,.pc-actions,.pc-choice,.pc-list a,.pb-recipe-scroll,.pb-recipe-actions,.pb-trial-row'),
    ].filter(node => node.clientWidth && node.scrollWidth > node.clientWidth + 1).map(node => node.className))
    assert.deepEqual(wider, [], 'Some of the exercise is out of reach: ' + name)
  }
  const trialRequests = []
  page.on('request', request => {
    if (new URL(request.url()).pathname.includes('/patch-plans/')) trialRequests.push(request.method())
  })
  await pick(page.locator('a[data-subtab="course"]:visible'))
  const start = course.getByTestId('course-start')
  await start.waitFor()
  assert.equal(await start.getAttribute('href'), '#' + patchbayCoursePath('14'))
  await show('index')
  const tools = course.getByRole('link', { name: /도구 성공·실패 실습/ })
  assert.equal(await tools.getAttribute('href'), '#' + patchbayPracticePath('course-2'))
  const [guide] = await Promise.all([
    page.context().waitForEvent('page'), pick(course.getByRole('link', { name: /사용 매뉴얼/ })),
  ])
  try {
    const contents = guide.locator('[data-reading="resources"]')
    await contents.waitFor()
    assert.equal(new URL(guide.url()).hash, '#' + patchbayManualPath('resources'))
    await pick(contents.getByRole('link', { name: '계약 검토와 코드 검수' }))
    const examples = guide.locator('[data-reading="recipes"]')
    await examples.waitFor()
    for (const id of ['01', '55']) {
      const lesson = examples.getByRole('link', { name: new RegExp('^' + id + ' ') })
      assert.equal(await lesson.getAttribute('href'), '#' + patchbayCoursePath(id))
      assert.equal(await lesson.getAttribute('target'), '_blank')
    }
    assert.equal(await guide.getByTestId('patchbay-rack-root').count(), 0)
    await capture(guide, size + '-rack-handbook-recipes')
  } finally {
    await guide.close()
  }
  if (phone) await pick(start)
  else await start.press('Enter')
  const check = button('정답과 해설 확인')
  const diagram = course.getByTestId('course-diagram')
  await diagram.waitFor()
  assert.equal(await diagram.locator('[data-verdict]').count(), 0, 'Diagram must not spoil verdicts before submit')
  await pick(diagram.locator('.pc-wire-card').first())
  assert.equal(await course.getByRole('checkbox', { name: '다음 당직', exact: true }).isChecked(), true)
  assert(await check.isDisabled())
  await pick(course.getByRole('radio', { name: /사건을 인수/ }))
  await pick(check)
  await course.locator('[data-passed=false]').waitFor()
  assert(await diagram.locator('[data-verdict="open"]').count() > 0, 'Diagram must reveal open verdict after submit')
  await pick(course.getByRole('radio', { name: /보고서가 제출/ }))
  assert.equal(await course.locator('[data-passed]').count(), 0)
  assert.equal(await diagram.locator('[data-verdict]').count(), 0, 'Diagram must clear verdicts on retry')
  await pick(check)
  await course.locator('[data-passed=true]').waitFor()
  await pick(course.getByRole('link', { name: /다음 강의/ }))
  await course.getByRole('heading', { name: '대형 계약 동시 검토' }).waitFor()
  assert.equal(new URL(page.url()).hash, '#' + patchbayCoursePath('01'))
  assert.equal(await diagram.getByTestId('course-target-group:legal').locator('[data-status="busy"]').count(), 2)
  assert.equal(await diagram.locator('[data-verdict]').count(), 0)
  await show('contract')
  if (phone) {
    await pick(button('문제 보기 ↓'))
    const question = course.getByRole('form', { name: '경로 예측' })
    assert(await question.evaluate(node => document.activeElement === node))
    await show('question')
  }
  for (const name of ['법무 검토 · 대체', '재무 검토'])
    await pick(course.getByRole('checkbox', { name, exact: true }))
  await pick(course.getByRole('radio', { name: /모두 판정을 보류/ }))
  await pick(check)
  await course.locator('[data-passed=true]').waitFor()
  assert.equal(await diagram.locator('.pc-wire-card[data-verdict="closed"]').count(), 1)
  assert.equal(await diagram.locator('.pc-wire-card[data-verdict="open"]').count(), 2)
  const outcome = () => course.getByTestId('recipe-conditions').locator('[data-effect]').evaluateAll(rows => rows.map(row => row.dataset.effect))
  assert.deepEqual(await outcome(), ['closed', 'outside', 'open', 'outside', 'open', 'outside'])
  await course.getByTestId('recipe-trial-idle').selectOption('unknown')
  assert.deepEqual(await outcome(), ['dynamic', 'outside', 'dynamic', 'outside', 'open', 'outside'])
  await course.getByRole('region', { name: '조건 비교' }).evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  await show('unknown')
  if (phone) {
    await pick(button('배선 실습 ↓'))
    assert(await course.getByRole('heading', { name: '직접 배선 바꾸기' }).evaluate(node => document.activeElement === node))
  }
  await pick(button('이 배선으로 실습하기'))
  const lab = course.getByRole('region', { name: '배선 실습' })
  await lab.getByTestId('recipe-to-1').selectOption('keeper:desk-2')
  await lab.locator('.pb-recipe-compose').evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await show('editor')
  await pick(lab.getByTestId('recipe-switch'))
  await pick(lab.getByTestId('setup-next'))
  assert.equal(await lab.getByTestId('recipe-to-0').inputValue(), 'group:legal')
  await pick(lab.getByTestId('setup-next'))
  assert.equal(await lab.getByTestId('recipe-to-1').inputValue(), 'keeper:desk-2')
  await show('wizard')
  await pick(lab.getByTestId('setup-step-3'))
  await pick(lab.getByTestId('recipe-apply'))
  const draft = parse(await course.getByTestId('course-draft').innerText())
  assert.equal(draft.patch.enabled, false)
  assert(draft.cables.some(cable => cable.to === 'keeper:desk-2.in.inbox'))
  const [live] = await Promise.all([
    page.context().waitForEvent('page'),
    pick(course.getByRole('link', { name: /작업공간에서 조합 01 보기/ })),
  ])
  try {
    const sheet = live.getByRole('dialog', { name: '업무 조합', exact: true })
    await sheet.getByRole('heading', { name: '대형 계약 동시 검토' }).waitFor()
    assert.equal(new URL(live.url()).hash, '#' + patchbayRecipePath('01'))
    assert.equal(await sheet.getByRole('link', { name: /강좌로 열기/ }).getAttribute('href'), '#' + patchbayCoursePath('01'))
    await pick(sheet.getByTestId('recipe-configure'))
    const recipient = sheet.getByTestId('recipe-to-1')
    assert.equal(await recipient.inputValue(), '')
    assert.equal(await recipient.locator('option[value="keeper:desk-2"]').count(), 0)
    assert(await sheet.getByTestId('recipe-apply').isDisabled())
    await capture(live, size + '-course-live')
    await pick(sheet.getByTestId('recipe-switch'))
    await pick(sheet.getByTestId('setup-step-3'))
    assert(await sheet.getByTestId('recipe-apply').isDisabled())
    await pick(sheet.getByTestId('recipe-fix'))
    assert.equal(await sheet.getByTestId('recipe-to-0').inputValue(), '')
    assert(await sheet.getByTestId('recipe-from-0').isDisabled())
    await capture(live, size + '-course-wizard-missing')
    await pick(sheet.getByTestId('setup-omit'))
    assert.equal(await sheet.getByTestId('recipe-include-0').isChecked(), false)
    assert.equal(await sheet.getByTestId('recipe-include-1').isChecked(), true)
    await live.keyboard.press('Escape')
    await sheet.waitFor({ state: 'detached' })
    assert(!new URL(live.url()).hash.includes('recipe='))
  } finally {
    await live.close()
  }
  assert.deepEqual(parse(await course.getByTestId('course-draft').innerText()), draft)
  await page.goBack()
  await course.getByRole('heading', { name: '당직 교대' }).waitFor()
  assert.equal(await course.getByTestId('course-draft').count(), 0)
  await pick(course.getByRole('link', { name: '강좌 목록으로' }))
  await start.waitFor()
  await page.reload({ waitUntil: 'domcontentloaded' })
  await start.waitFor()
  assert.equal(await start.getAttribute('href'), '#' + patchbayCoursePath('55'))
  await pick(button(/업무별 실습/))
  await course.getByLabel('참고 자료').selectOption('research')
  await course.getByTestId('recipe-search').fill('패널')
  const panel = course.getByRole('link', { name: /한 질문에 독립 패널 구성/ })
  await panel.waitFor()
  await panel.evaluate(el => el.scrollIntoView({ block: 'nearest', behavior: 'instant' }))
  await show('library')
  await pick(panel)
  await course.getByRole('link', { name: /Mixture-of-Agents/ }).waitFor()
  await pick(course.getByRole('link', { name: '강좌 목록으로' }))
  await pick(button(/모듈 지도/))
  await pick(course.getByRole('checkbox', { name: '역할 분리 구현 가정' }))
  const tally = course.getByRole('status')
  assert(await tally.evaluate(node => {
    const { top, bottom } = node.getBoundingClientRect()
    const screen = node.closest('.ap-main').getBoundingClientRect()
    return top >= screen.top - 1 && bottom <= screen.bottom + 1
  }))
  await show('modules')
  assert.deepEqual(trialRequests, [])
  console.info('Patchbay course', size, 'graded a retry, preserved progress and kept example drafts local')
}
