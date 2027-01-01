import assert from 'node:assert/strict'
import { parse } from 'smol-toml'
import { inJack, outJack } from '../src/lib/patchbay-address.ts'
import { openOfflineExample } from './offline-example.mjs'

export async function checkRecipeExample({ page, example, size, capture }) {
  if (size === 'phone') await page.setViewportSize({ width: 320, height: 720 })
  const unexpected = await openOfflineExample(page, example)
  await page.getByRole('link', { name: '업무 조합' }).click()
  const library = page.locator('.pb-recipes')
  const control = id => library.getByTestId('recipe-' + id)
  const activate = id => size === 'phone' ? control(id).tap() : control(id).click()
  const choose = (id, value) => control(id).selectOption(value)
  const show = async name => {
    await library.evaluate(root => root.scrollIntoView({ block: 'center', behavior: 'instant' }))
    const overflow = await library.evaluate(root => [document.documentElement, root,
      ...root.querySelectorAll('.pb-recipe-scroll,.pb-recipe-results,.pb-recipe-actions,.pb-recipe-controls'),
    ].filter(node => node.clientWidth && node.scrollWidth > node.clientWidth + 1).map(node => node.className))
    await capture(library, size + '-recipes-' + name)
    assert.deepEqual(overflow, [], 'Horizontal scrolling would hide controls in ' + name)
  }
  await control('search').waitFor()
  if (size === 'desktop') {
    await control('01').press('End')
    const last = library.getByRole('group', { name: '업무 조합 목록' }).getByRole('button').last()
    assert(await last.evaluate(el => document.activeElement === el))
    await last.press('Home')
    assert(await control('01').evaluate(el => document.activeElement === el))
  }
  await show('filters')
  await activate('more-filters')
  const reference = library.getByLabel('참고 자료', { exact: true })
  await reference.selectOption({ label: '제품 예제' })
  await control('37').waitFor()
  await reference.selectOption({ label: '기업 공개 자료' })
  const included = library.getByLabel('확장 제안 없음')
  await included.check()
  await control('55').waitFor()
  for (const id of ['01', '37', '64']) assert.equal(await control(id).count(), 0)
  await included.uncheck()
  await library.getByLabel('추천 출력 모두 있음').check()
  await library.getByLabel('모듈 분야와 기능').selectOption('합의 대조')
  await activate('more-filters')
  await show('library')
  await control('search').fill('계약 법무')
  await activate('01')
  const legalGuide = library.getByRole('link', { name: /GitLab/ })
  assert.equal(await legalGuide.getAttribute('href'), 'https://handbook.gitlab.com/handbook/legal/customer-negotiations/')
  await show('contract')
  await activate('wizard')
  await choose('goal', 'rollout')
  await library.getByTestId('setup-next').click()
  const firstSource = control('from-0')
  assert.equal(await firstSource.inputValue(), '')
  await library.getByTestId('setup-source-keeper').click()
  assert.equal(await firstSource.locator('option[value^="group:"]').count(), 0)
  await choose('from-0', outJack('keeper:coordinator', 'task_submitted'))
  await library.getByTestId('setup-source-workspace').click()
  assert.equal(await firstSource.inputValue(), outJack('keeper:coordinator', 'task_submitted'))
  await choose('from-0', outJack('domain:tasks', 'task_submitted'))
  await library.getByRole('button', { name: '같은 사건의 비어 있는 출력 채우기' }).click()
  await library.getByTestId('setup-filter-goal').click()
  assert.equal(await control('to-0').locator('option[value^="group:"]').count(), 2)
  await library.getByTestId('setup-filter-available').click()
  const groups = control('to-0').locator('option[value^="group:"]')
  assert.equal(await groups.count(), 4)
  assert.equal(await control('to-0').locator('option[value^="keeper:"]').count(), 0)
  await choose('to-0', 'group:legal')
  await show('wizard-group')
  await library.getByTestId('setup-filter-keeper').click()
  assert.equal(await control('to-0').inputValue(), 'group:legal')
  await choose('to-0', '')
  await activate('switch')
  assert(await control('apply').isDisabled())
  assert.equal(await control('from-1').inputValue(), outJack('domain:tasks', 'task_submitted'))
  await activate('fix')
  assert(await control('to-0').evaluate(el => document.activeElement === el))
  await choose('to-0', 'group:legal')
  await choose('to-1', 'group:finance')
  await choose('to-2', 'keeper:coordinator')
  await activate('trial')
  await activate('trial')
  // A previously repaired field must not take focus a second time.
  assert(await library.locator('.pb-recipe-column').evaluate(column => document.activeElement === column))
  await activate('back')
  await activate('configure')
  await show('recipients')
  const legal = library.getByRole('region', { name: '법무 검토', exact: true })
  await legal.locator('summary').click()
  const hasIdle = legal.getByLabel('쉬는 멤버가 있을 때만')
  await hasIdle.check()
  await choose('otherwise-0', 'keeper:auditor')
  const authors = legal.getByRole('combobox', { name: '두 경로의 사건 작성자' })
  assert.equal(await authors.inputValue(), 'default')
  await authors.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await show('author-defaults')
  if (size === 'phone') {
    // A title squeezed to two characters beside the buttons still passes
    // horizontal overflow checks. It needs its own row below the controls.
    const below = await library.locator('.pb-recipe-nav h3').evaluate(title => {
      const box = title.getBoundingClientRect()
      const header = title.parentElement
      return box.bottom <= header.getBoundingClientRect().bottom
        && [...header.children].every(el => el === title || el.getBoundingClientRect().bottom <= box.top)
    })
    assert.ok(below, 'The recipe title should have its own row on the narrow editor')
  }
  await activate('trial')
  const state = () => control('conditions').locator('[data-effect]').evaluateAll(items => items.map(el => el.dataset.effect))
  assert.deepEqual(await state(), ['open', 'outside', 'closed', 'outside', 'open', 'outside'])
  await choose('trial-idle', 'busy')
  assert.deepEqual(await state(), ['closed', 'outside', 'open', 'outside', 'open', 'outside'])
  await show('alternate')
  await choose('trial-idle', 'unknown')
  assert.deepEqual(await state(), ['dynamic', 'outside', 'dynamic', 'outside', 'open', 'outside'])
  await activate('trial')
  await legal.locator('summary').click()
  // Keeping the author on both paths must still apply to the primary
  // receiver when disabling the idle gate removes the alternative.
  await authors.selectOption('include')
  await hasIdle.uncheck()
  assert.equal(await legal.getByLabel('사건 작성자 제외', { exact: true }).isChecked(), false)
  await activate('apply')
  const result = page.locator('pre.recipe-example-toml')
  const first = parse(await result.innerText())
  assert.equal(first.patch.enabled, false)
  assert.deepEqual(first.cables.map(c => c.exclude_actor), [false, true, false])
  assert.deepEqual(first.cables.map(c => [c.when, c.to]), [
    ['goal:rollout', inJack('group:legal', 'dispatch_one')],
    ['goal:rollout', inJack('group:finance', 'dispatch_one')],
    ['any', inJack('keeper:coordinator', 'inbox')],
  ])
  await page.getByRole('button', { name: '다른 조합 이어 붙이기' }).click()
  await control('search').fill('공유 Mac')
  await activate('73')
  await activate('configure')
  await choose('mode', 'append')
  await choose('to-0', 'group:ops')
  await choose('to-1', 'group:qa')
  // A second recipe cannot silently inherit the first one's workspace scope.
  const assignment = outJack('group:qa', 'task_submitted')
  assert.equal(await control('from-0').inputValue(), '')
  assert(await control('apply').isDisabled())
  await activate('fix')
  assert(await control('from-0').evaluate(el => document.activeElement === el))
  await choose('from-0', assignment)
  assert(await control('apply').isEnabled())
  await activate('apply')
  const next = parse(await result.innerText())
  assert.deepEqual(next.patch, first.patch)
  assert.deepEqual(next.cables.slice(0, first.cables.length), first.cables)
  assert.deepEqual(next.cables.slice(first.cables.length).map(c => [c.from, c.to]), [
    [assignment, inJack('group:ops', 'dispatch_one')],
    [outJack('group:qa', 'check_invalid'), inJack('group:qa', 'dispatch_one')],
  ])
  assert.deepEqual(unexpected, [])
  console.info('Offline Patchbay recipes', size, 'kept both reviews and appended two notification routes')
}

// The browser checks the submitted graph and the paired response. The
// HTTP suite routes these same events in a disposable server installation.
export async function checkRecipeTrial({ page, origin, sheet, size, capture }) {
  const topic = outJack('domain:verifier', 'verdict_stopped')
  const received = []
  const audits = []
  const request = outJack('keeper:dawn', 'approval_requested')
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/auth/patch-plans/rehearse', async route => {
    const req = route.request()
    const body = req.postDataJSON()
    const patch = parse(body.draft_toml)
    if (body.sample.from === request) {
      const [routeToAudit] = patch.cables
      audits.push({ body, patch })
      return route.fulfill({ json: {
        kind: 'rehearsed', sample: { ...body.sample, effects: [{ kind: 'wake', cables: [routeToAudit.id] }] },
        without_goal: { ...body.sample, goal_id: null, effects: [],
          skipped: [{ cable: routeToAudit.id, reason: 'goal_mismatch' }] },
      } })
    }
    const input = patch.cables.find(c => c.from === outJack('domain:verifier', 'all'))
    const revise = patch.cables.find(c => c.from === outJack('utility:' + patch.utilities[0].id, 'branch:fix'))
    const integrate = patch.cables.find(c => c.from === outJack('utility:' + patch.utilities[0].id, 'branch:ok'))
    const alert = patch.cables.find(c => c.from === topic)
    received.push({ req, body, patch, input, revise, alert })
    return route.fulfill({ json: {
      kind: 'rehearsed',
      sample: { ...body.sample, effects: [{ kind: 'forward', cables: [input.id] }, { kind: 'wake', cables: [revise.id, alert.id] }],
        skipped: [{ cable: integrate.id, reason: 'branch_mismatch' }] },
      without_goal: { ...body.sample, goal_id: null, effects: [],
        skipped: [input, alert].map(c => ({ cable: c.id, reason: 'goal_mismatch' })) },
    } })
  })
  const control = id => sheet.getByTestId('recipe-' + id)
  await page.getByTestId('pb-recipes-open').click()
  await control('source-filter').selectOption('reject')
  await control('search').fill('독립 검수')
  await control('55').click()
  await control('wizard').click()
  const next = sheet.getByTestId('setup-next')
  const shot = async stage => {
    await capture(page, size + '-wizard-' + stage)
    const overflow = await sheet.evaluate(panel => [panel,
      ...panel.querySelectorAll('.pb-recipes,.pb-recipe-scroll,.pb-recipe-actions,.pb-setup-wire,.pb-setup-steps,.pb-setup-filters'),
    ].filter(node => node.clientWidth && node.scrollWidth > node.clientWidth + 1).map(node => node.className))
    assert.deepEqual(overflow, [], 'Setup controls overflow on ' + stage)
  }
  await control('goal').selectOption('review-chain')
  await shot('plan')
  await next.click()
  for (const [i, keeper] of ['dawn', 'mist', 'moon', 'mist'].entries()) {
    const field = control('to-' + i)
    assert.equal(await field.inputValue(), '')
    if (i === 0) {
      assert.equal(await sheet.getByTestId('setup-filter-keeper').count(), 0)
      assert.equal(await control('from-0').inputValue(), '')
      await sheet.getByTestId('setup-source-workspace').click()
      await control('from-0').selectOption(outJack('domain:tasks', 'task_submitted'))
    }
    if (i === 2) {
      // The workspace and the previous reviewer both publish approvals.
      // Only the workspace stream can join the two verdict branches.
      assert.equal(await control('from-2').inputValue(), '')
      await sheet.getByTestId('setup-source-workspace').click()
      await control('from-2').selectOption(outJack('domain:verifier', 'verdict_approved'))
    }
    await field.selectOption('keeper:' + keeper)
    if (i === 0) {
      await shot('recipient')
      await control('switch').click()
      assert.equal(await field.inputValue(), 'keeper:' + keeper)
      await control('switch').click()
      await next.click()
      assert.equal(await field.inputValue(), 'keeper:' + keeper)
    }
    await next.click()
  }
  await control('split').check()
  await sheet.locator('.pb-recipe-compose .pb-recipe-scroll').evaluate(node => { node.scrollTop = 0 })
  await shot('review')
  await control('trial').click()
  await control('trial-from').selectOption(topic)
  assert.equal(await control('trial-actor').count(), 0)
  await control('trial-producer').selectOption('mist')
  await control('trial-run').click()
  const results = control('trial-results')
  await results.waitFor()
  assert.equal(received.length, 1)
  const [{ req, body, patch, input, revise, alert }] = received
  assert.equal(req.headers()['x-masc-expected-user-id'], 'example')
  assert.equal(body.patch_id, 'recipe-55')
  assert.equal(body.expected_revision, null)
  assert.equal(patch.patch.enabled, false)
  assert.deepEqual(body.sample, { from: topic, actor: null, producer: 'mist', goal_id: 'review-chain' })
  assert.equal(input.when, 'goal:review-chain')
  assert.equal(revise.to, alert.to)
  assert.equal(revise.to, inJack('keeper:mist', 'inbox'))
  for (const cable of [alert, revise]) {
    await results.locator(`[data-cable="${cable.id}"] [data-effect="wake"]`).waitFor()
    await results.locator(`[data-cable="${cable.id}"] [data-skip="goal_mismatch"]`).waitFor()
  }
  const approval = patch.cables.find(c => c.from === outJack('utility:' + patch.utilities[0].id, 'branch:ok'))
  await results.locator(`[data-cable="${approval.id}"] [data-skip="branch_mismatch"]`).waitFor()
  assert.equal(await results.locator('[data-skip="branch_mismatch"]').count(), 1, 'Only the linked input ran the Switch')
  assert.match(await results.locator(`[data-cable="${approval.id}"] [data-skip="goal_mismatch"]`).innerText(), /입력 연결에서/)
  await results.evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
  assert(await sheet.evaluate(root => [root, ...root.querySelectorAll('.pb-recipe-scroll,.pb-trial-row,.pb-recipe-actions')]
    .every(node => node.scrollWidth <= node.clientWidth + 1)), 'The comparison hides part of a route')
  await capture(page, size + '-recipes-trial')
  await control('trial-from').selectOption(outJack('domain:verifier', 'verdict_approved'))
  await results.waitFor({ state: 'detached' })
  await page.keyboard.press('Escape')
  await sheet.waitFor({ state: 'detached' })
  console.info('Recipe wizard', size, 'kept choices across editing modes and rehearsed both scoped verdicts')

  await page.getByTestId('pb-recipes-open').click()
  await control('search').fill('공용 도구 승인 감사')
  await control('21').click()
  await control('configure').click()
  await control('include-1').uncheck()
  await control('include-2').uncheck()
  await control('to-0').selectOption('keeper:mist')
  await control('goal').selectOption('review-chain')
  await control('trial').click()
  assert.equal(await control('trial-from').inputValue(), request)
  assert.equal(await control('trial-actor').count(), 0)
  assert.equal(await control('trial-tool').inputValue(), '')
  await control('trial-tool').selectOption('masc_transition')
  assert.equal(await control('trial-goal').inputValue(), 'review-chain')
  await control('trial-run').click()
  await results.locator('[data-skip="goal_mismatch"]').waitFor()
  await results.locator('[data-effect="wake"]').waitFor()
  assert.equal(audits.length, 1)
  assert.deepEqual(audits[0].body.sample, { from: request, actor: null, tool_name: 'masc_transition', goal_id: 'review-chain' })
  assert.equal(audits[0].patch.cables.length, 1)
  assert.equal(audits[0].patch.cables[0].when, 'goal:review-chain')
  assert.equal(audits[0].patch.cables[0].to, inJack('keeper:mist', 'inbox'))
  await results.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await sheet.evaluate(root => [root, ...root.querySelectorAll('.pb-recipe-scroll,.pb-recipe-field,.pb-trial-row,.pb-recipe-actions')]
    .every(node => node.scrollWidth <= node.clientWidth + 1)), 'Approval trial overflows its controls')
  await capture(page, size + '-recipes-approval')
  await control('trial-tool').selectOption('')
  await results.waitFor({ state: 'detached' })
  assert.equal(audits.length, 1)
  await page.keyboard.press('Escape')
  await sheet.waitFor({ state: 'detached' })
}
