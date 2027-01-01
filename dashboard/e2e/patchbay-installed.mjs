// Original A12 installed-product browser journey, with no mocked API responses.
import { chromium } from 'playwright'
import { readFileSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { strict as assert } from 'node:assert'
import { parse } from 'smol-toml'
let input = ''
for await (const chunk of process.stdin) input += chunk
const { origin, workspace, run, output, phase, sourceSha, controls, invalidSources, cable } = JSON.parse(input)
const url = new URL(origin)
assert.equal(url.hostname, '127.0.0.1')
assert.equal(url.protocol, 'http:')
assert.ok(['preset', 'refusals'].includes(phase))
assert.ok(Number.isSafeInteger(run) && run > 0)
assert.ok(cable.id && cable.to && Object.keys(controls).length && Object.keys(invalidSources).length)
// Playwright owns Chromium's process group, including when it is detached from Node.
const browser = await chromium.launch({ headless: true, handleSIGTERM: true, handleSIGINT: true })
const context = await browser.newContext({ viewport: { width: 1600, height: 1050 } })
// Browser assets may only come from this owned product server, never a provider.
await context.route('**/*', route => new URL(route.request().url()).origin === origin
  ? route.continue() : route.abort('blockedbyclient'))
const page = await context.newPage()
const receipt = { run, phase, sourceSha, passed: false, checks: [], httpReadbacks: [], screenshots: {}, menus: {} }
const digest = bytes => createHash('sha256').update(bytes).digest('hex')
function writeReadback(name, value) {
  const bytes = Buffer.from(JSON.stringify(value, null, 2))
  writeFileSync(`${output}/${name}-readback.json`, bytes)
  receipt.readbackSha256 = digest(bytes)
}
const presetId = 'preset-it-studio'
let stage = 'local-login'
let check = 'local-login-status'
function verify(id, assertion) {
  check = id
  assertion()
  receipt.checks.push(id)
}
async function capture(name, fullPage = false) {
  // On failure identify the capture. On success the next assertion still
  // belongs to the surrounding interaction, not its screenshot.
  const interaction = check
  check = `${name}-screenshot`
  const bytes = await page.screenshot({ path: `${output}/${name}.png`, fullPage })
  receipt.screenshots[name] = digest(bytes)
  check = interaction
}
const query = `query A12Readback { patchbay {
  outJacks { jack produced exampleInput }
  templates { templateId card { order } patch {
    id enabled cables { id fromJack toJack }
    utilities { id kind panelPreset minAnswered modelSeat { order } }
  } }
  refusedTemplates { reason }
  patches { id revision enabled outsideText { keeper writers ask } cables { id fromJack toJack } }
  refusedPatches { idOrFile reason }
} }`
async function checkDrawing(id, cables) {
  check = id
  await page.getByTestId('patchbay-cable-task-to-review').waitFor()
  const ids = await page.locator('[data-cable-id]').evaluateAll(nodes => nodes.map(n => n.dataset.cableId))
  verify(id, () => assert.deepEqual([...ids].sort(), cables.map(cable => cable.id).sort()))
  return ids
}

// A control can fit the editor while its caption wraps one character at a
// time or the native select hides the end of the chosen option. Measure
// both with the installed fonts and the browser's own select decorations.
async function measureFields(editor, phase, width) {
  check = phase
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  const layout = await editor.evaluate(root => {
    const bounds = root.getBoundingClientRect()
    const fields = []
    for (const input of root.querySelectorAll('input[type=text], input[type=number], select')) {
      const box = input.getBoundingClientRect()
      const label = input.labels[0]
      // The caption may be plain text or wrapped in an element. Stop
      // before the control so its options cannot stand in for a caption.
      const range = document.createRange()
      range.selectNodeContents(label)
      if (label.contains(input)) range.setEndBefore(input)
      const intrinsicWidth = probe => {
        probe.style.cssText = 'position:absolute;visibility:hidden;white-space:nowrap;width:max-content;max-width:none'
        label.append(probe)
        const width = probe.getBoundingClientRect().width
        probe.remove()
        return width
      }
      const text = document.createElement('span')
      text.textContent = range.toString().trim()
      const field = { type: input.type, left: box.left, right: box.right, width: box.width,
        caption: range.getBoundingClientRect().width, textWidth: intrinsicWidth(text) }
      if (input instanceof HTMLSelectElement) {
        const choice = input.cloneNode(false)
        choice.append(input.selectedOptions[0].cloneNode(true))
        field.choiceWidth = intrinsicWidth(choice)
      }
      fields.push(field)
    }
    return { viewport: innerWidth, left: bounds.left, right: bounds.right, fields,
      overflow: root.scrollWidth - root.clientWidth, pageOverflow: document.documentElement.scrollWidth - innerWidth }
  })
  receipt.panelLayouts[phase] = layout
  verify(phase, () => {
    assert.equal(layout.viewport, width)
    assert.ok(layout.fields.length > 0 && layout.left >= 0 && layout.right <= layout.viewport)
    assert.equal(layout.overflow, 0)
    assert.equal(layout.pageOverflow, 0)
    for (const field of layout.fields) {
      assert.ok(field.width > 0 && field.left >= layout.left && field.right <= layout.right)
      assert.ok(field.textWidth > 0 && field.caption >= field.textWidth)
      if (field.choiceWidth !== undefined) assert.ok(field.width >= field.choiceWidth)
    }
  })
}

function panelChoices(catalog) {
  return catalog.templates.flatMap(template => {
    const { utilities, cables } = template.patch
    return utilities.filter(u => u.kind === 'PANEL_INPUT').flatMap(({ panelPreset: preset }) => {
      const steps = utilities.filter(u => u.panelPreset === preset)
      if (!steps.some(u => u.kind === 'PANEL_OUTPUT')) return []
      const models = steps.filter(u => u.kind === 'MODEL' || u.kind === 'COMPARE')
      const collections = steps.filter(u => u.kind === 'COLLECT').map(step => {
        const sources = new Set(cables.filter(c => c.toJack === `utility:${step.id}.in.trigger`).map(c => c.fromJack))
        const connected = models.filter(u => sources.has(`utility:${u.id}.out.fire`)).length
        return { step, connected }
      })
      return [{ template, preset, models, collections }]
    })
  })
}

async function rehearse(key, source) {
  check = key
  const [response] = await Promise.all([
    page.waitForResponse(row => row.url() === origin + '/api/v1/auth/patch-plans/rehearse'
      && row.request().method() === 'POST'),
    page.getByTestId('recipe-trial-run').click(),
  ])
  receipt.httpReadbacks.push({ stage: key, status: response.status() })
  assert.equal(response.status(), 200)
  const body = response.request().postDataJSON()
  const patch = parse(body.draft_toml)
  const reply = await response.json()
  assert.equal(reply.kind, 'rehearsed')
  assert.equal(reply.sample.from, source)
  assert.equal(patch.patch.enabled, false)
  return { body, patch, reply }
}

async function checkRecipePanels(baseline, source) {
  check = 'recipe-panels'
  const picker = page.getByTestId('recipe-panel')
  const preview = page.getByRole('region', { name: '선택한 패널 배선' })
  const available = await picker.locator('option[data-template]').evaluateAll(items =>
    items.map(({ dataset, value }) => ({ ...dataset, value })))
  const choices = panelChoices(baseline)
  assert.ok(choices.length > 0)
  assert.equal(available.length, choices.length)
  receipt.recipePanels = []
  for (const { template, preset, models, collections } of choices) {
    check = 'recipe-panels'
    const option = available.find(o => o.template === template.templateId && o.preset === preset)
    assert.ok(option, 'Missing panel in ' + template.templateId)
    await picker.selectOption(option.value)
    const path = page.getByTestId('recipe-panel-route')
    const selected = await path.evaluate((select, from) =>
      [...select.options].find(item => item.dataset.source === from)?.value, source)
    assert.ok(selected)
    await path.selectOption(selected)
    await preview.waitFor()
    assert.equal(await preview.getAttribute('data-template'), template.templateId)
    assert.equal(await preview.getAttribute('data-preset'), preset)
    assert.equal(await preview.getAttribute('data-total'), String(models.length))
    const actual = await preview.locator('[data-collector]').evaluateAll(rows => rows.map(row => ({
      id: row.dataset.collector, connected: Number(row.dataset.connected), minimum: Number(row.dataset.minimum),
    })))
    assert.deepEqual(actual, collections.map(({ step, connected }) => ({ id: step.id, connected, minimum: step.minAnswered })))
    const toml = await page.locator('.pb-recipe-section').filter({ has: page.locator('.pb-recipe-wires') })
      .locator('pre').textContent()
    const draft = parse(toml)
    assert.equal(draft.patch.enabled, false)
    assert.equal(draft.patch.operator_authority, true)
    const declared = template.patch.utilities.filter(u => u.panelPreset === preset).map(u => u.id)
    const copied = draft.utilities.filter(u => u.preset != null)
    assert.ok(copied.every(u => u.preset === preset))
    assert.deepEqual(copied.map(u => u.id).sort(), declared.sort())
    const dock = copied.find(u => u.kind === 'panel_output')
    assert.ok(dock)
    const feed = draft.cables.filter(c => c.to === `utility:${dock.id}.in.trigger`)
    assert.equal(feed.length, 1)
    assert.ok(template.patch.cables.some(c => c.fromJack === feed[0].from && c.toJack === feed[0].to))
    const terminal = copied.find(u => feed[0].from === `utility:${u.id}.out.fire`)
    assert.ok(terminal)
    const displayed = preview.locator('[data-output]')
    assert.equal(await displayed.getAttribute('data-output'), terminal.id)
    assert.equal(await displayed.getAttribute('data-kind'), terminal.kind.toUpperCase())
    const request = draft.cables.find(c => c.from === source && c.to === `panel:${preset}.in.deliberate`)
    assert.ok(request)
    // Submit the preview through the installed UI. A dry run must stop at
    // the request, with no manufactured completion or failure to deliver.
    const trial = page.getByTestId('recipe-trial')
    await trial.click()
    await page.getByTestId('recipe-trial-from').selectOption(source)
    const { body, reply } = await rehearse('recipe-panel-request', source)
    assert.equal(body.draft_toml, toml)
    assert.deepEqual(reply.sample.effects.map(e => [e.kind, e.cables]), [['panel', [request.id]]])
    const result = page.getByTestId('recipe-trial-results')
    await result.locator(`[data-cable="${request.id}"] [data-effect="panel"]`).waitFor()
    receipt.recipePanels.push({ templateId: template.templateId, preset, seats: copied.length, request: request.id })
    await trial.click()
  }
  verify('recipe-panel-request', () => assert.equal(receipt.recipePanels.length, choices.length))
  await preview.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture('recipe-panels')
  await picker.selectOption('')
  const remaining = await preview.count()
  verify('recipe-panels', () => assert.equal(remaining, 0))
}

// Reuse the groups that applying the IT studio actually created. They have
// no members in this workspace, so a chosen branch must report a shortage.
async function checkRecipeRoutes(baseline, readback) {
  stage = 'recipe-rehearsal'
  check = 'recipe-open'
  const id = name => page.getByTestId('recipe-' + name)
  await page.getByTestId('pb-recipes-open').click()
  await id('search').fill('독립 검수')
  await id('55').click()
  await id('configure').click()
  const review = 'group:code-review', fix = 'group:app-builders', release = 'group:sre-release'
  const offered = new Map(baseline.outJacks.filter(j => j.produced).map(j => [j.jack, j.exampleInput]))
  const sources = []
  const inputs = [[review, 'TASK'], [review, 'VERDICT'], [release, 'VERDICT'], [fix, 'VERDICT']]
  for (const [index, [to, kind]] of inputs.entries()) {
    check = 'recipe-bind-' + index
    const from = id('from-' + index)
    const options = await from.evaluate(select => [...select.options].map(option => option.value))
    const matching = options.filter(jack => offered.get(jack) === kind)
    assert.equal(matching.length, 1)
    const [domain] = matching
    sources.push(domain)
    await from.selectOption(domain)
    await id('to-' + index).selectOption(to)
  }
  await checkRecipePanels(baseline, sources[0])
  check = 'recipe-switch'
  await id('split').check()
  const first = page.getByRole('region', { name: '동료 검토', exact: true })
  await first.locator('summary').click()
  await first.getByLabel('쉬는 멤버가 있을 때만').check()
  await id('otherwise-0').selectOption(release)
  // An empty group has no one to receive an event, even with a smaller count.
  check = 'recipe-set-quorum'
  const lead = page.getByRole('region', { name: '기술 책임', exact: true })
  await lead.locator('summary').click()
  await lead.getByLabel('수신 방식').selectOption('quorum')
  await lead.getByLabel('받을 인원').fill('3')
  // The same authored cables must be used in guided mode and in the real server trial.
  const reviewStep = page.getByTestId('setup-step-3')
  await id('switch').click()
  await reviewStep.click()
  await id('trial').click()
  async function exercise(key, source, expected, skippedTarget = null) {
    check = key
    await id('trial-from').selectOption(source)
    const verdict = offered.get(source) === 'VERDICT'
    if (verdict) {
      await id('trial-producer').waitFor()
      assert.equal(await id('trial-actor').count(), 0)
    }
    const { body, patch, reply } = await rehearse(key, source)
    if (source === sources[1]) {
      const route = patch.cables.find(c => c.from === source)
      verify('recipe-empty-quorum', () => {
        assert.equal(route?.to, review + '.in.quorum:3')
        assert.ok(reply.sample.effects.some(e => e.kind === 'no_member' && e.cables.includes(route.id)))
      })
      check = key
    }
    if (verdict) {
      assert.equal(body.sample.actor, null)
      assert.equal(reply.sample.actor, null)
      assert.equal(reply.sample.producer, undefined)
      // Identify the other output by its configured destination. An empty
      // recipient group on the chosen branch is still a delivery decision.
      assert.ok(skippedTarget)
      const split = patch.utilities.find(u => u.kind === 'switch')
      assert.ok(split)
      const other = patch.cables.filter(c => c.from.startsWith(`utility:${split.id}.out.branch:`)
        && c.to.startsWith(skippedTarget + '.in.'))
      assert.equal(other.length, 1)
      assert.deepEqual(reply.sample.skipped, [{ cable: other[0].id, reason: 'branch_mismatch' }])
      await id('trial-results').locator(`[data-cable="${other[0].id}"] [data-skip="branch_mismatch"]`).waitFor()
    } else {
      assert.deepEqual(reply.sample.skipped ?? [], [])
    }
    const got = []
    for (const { kind, cables } of reply.sample.effects) {
      for (const cableId of cables) {
        const cable = patch.cables.find(row => row.id === cableId)
        const target = [review, release, fix, 'utility:' + patch.utilities[0].id].find(name => cable.to.startsWith(name + '.'))
        got.push([kind, target?.startsWith('utility:') ? 'switch' : target])
        await id('trial-results').locator(`[data-cable="${cableId}"] [data-effect="${kind}"]`).waitFor()
      }
    }
    verify(key, () => assert.deepEqual(got.sort(), expected.sort()))
  }
  await exercise('recipe-closed', sources[0], [['gate_shut', review], ['no_member', release]])
  check = 'recipe-repair-fallback'
  await id('trial-results').getByRole('button', { name: '동료 검토 · 대체 받는 곳 변경', exact: true }).click()
  const fallback = await id('otherwise-0').evaluate(node => document.activeElement === node && node.closest('details')?.open)
  verify(check, () => assert.ok(fallback))
  await reviewStep.click()
  await id('trial').click()
  await exercise('recipe-approved', sources[2], [['forward', 'switch'], ['no_member', release]], fix)
  await exercise('recipe-rejected', sources[3], [['forward', 'switch'], ['no_member', fix]], release)
  await exercise('recipe-stopped', sources[1], [['forward', 'switch'], ['no_member', fix], ['no_member', review]], release)
  await id('trial-results').evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture('recipe-verdict')
  check = 'recipe-repair-target'
  await id('trial-results').getByRole('button', { name: '기술 책임 받는 곳 변경', exact: true }).click()
  const focused = await id('to-1').evaluate(node => document.activeElement === node)
  await reviewStep.click()
  await id('trial').click()
  const retry = await id('trial-from').inputValue()
  const stale = await id('trial-results').count()
  verify(check, () => {
    assert.ok(focused)
    assert.equal(retry, sources[1])
    assert.equal(stale, 0)
  })
  await page.keyboard.press('Escape')
  await id('trial-from').waitFor({ state: 'detached' })
  const after = await readback()
  verify('recipe-no-save', () => assert.deepEqual(after.patches, baseline.patches))
  const mode = await page.getByTestId('pb-mode-toggle').getAttribute('data-mode')
  verify('recipe-kept-view', () => assert.equal(mode, 'view'))
}

// An example save must affect the lesson but leave the installed patch intact.
async function checkHandbook(baseline, readback) {
  stage = 'patchbay-handbook'
  check = 'handbook-open'
  await page.getByTestId('pb-open-manual').click()
  const book = page.getByTestId('pb-handbook')
  const search = book.getByRole('searchbox')
  await search.fill('공용 승인과 규칙')
  await search.press('Enter')
  const lesson = book.locator('[data-reading="approval"]')
  const run = lesson.getByRole('button', { name: '신호 시험' })
  check = 'handbook-example-save'
  await lesson.getByRole('checkbox', { name: '다른 대화에 게시' }).uncheck()
  await lesson.getByRole('button', { name: '예시 저장' }).click()
  await run.click()
  await lesson.locator('p[data-outcome="unmatched"]').waitFor()
  await lesson.getByRole('combobox').selectOption('answers_here')
  await run.click()
  await lesson.locator('p[data-outcome="matched"]').waitFor()
  const selected = await lesson.getByRole('combobox').inputValue()
  verify(check, () => assert.equal(selected, 'answers_here'))
  await lesson.locator('.bench').evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture('handbook-approval')

  check = 'handbook-documents'
  await search.fill('radar-feed')
  await search.press('Enter')
  await book.locator('.pb-book-file[open][data-match] pre').waitFor()
  const sources = await book.locator('.pb-book-file pre').allTextContents()
  verify(check, () => {
    const parsed = sources.map(text => parse(text))
    assert.equal(parsed.length, 7)
    assert.equal(new Set(parsed.map(example => example.patch.name)).size, parsed.length)
    for (const example of parsed) {
      assert.equal(example.patch.enabled, false)
      assert.ok(example.cables.length > 0)
    }
  })
  await page.keyboard.press('Escape')
  await book.waitFor({ state: 'detached' })
  const after = await readback()
  verify('handbook-no-save', () => assert.deepEqual(after.patches, baseline.patches))
}

async function checkCourse(baseline, readback) {
  stage = 'patchbay-course'
  check = 'course-open'
  await page.setViewportSize({ width: 1440, height: 1210 })
  await page.locator('a[data-subtab="course"]:visible').click()
  const course = page.getByTestId('patchbay-course')
  await course.getByRole('link', { name: /겹치는 판정 분기/ }).click()
  check = 'course-branches'
  await course.getByRole('checkbox', { name: '기술 책임', exact: true }).check()
  await course.getByRole('checkbox', { name: '수정 조정', exact: true }).check()
  await course.getByRole('radio', { name: /이전 커밋/ }).check()
  await course.getByRole('button', { name: '정답과 해설 확인' }).click()
  await course.locator('[data-passed=true]').waitFor()
  const count = await course.locator('form [data-effect=open]').count()
  verify(check, () => assert.equal(count, 2))
  // Allow the preceding template editor's transient notification to clear.
  await page.locator('.ap-toast--info').first().waitFor({ state: 'hidden' })
  await course.locator('form').evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture('course-branches')
  check = 'course-comparison'
  await course.getByRole('button', { name: /배선도에서 조건 비교/ }).click()
  const preview = course.getByRole('region', { name: '조건 비교' })
  await preview.getByTestId('course-goal').selectOption('unread')
  const entry = await preview.getByTestId('course-diagram-switch').getAttribute('data-verdict')
  const held = await preview.locator('.pc-wire-card[data-verdict=upstream]').count()
  const opens = await preview.locator('.pc-wire-card[data-verdict=open]').count()
  await preview.evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  await capture('course-comparison')
  await preview.getByRole('button', { name: /내 답으로 돌아가기/ }).click()
  const restored = await course.locator('.pc-wire-card[data-verdict=open]').count()
  verify(check, () => {
    assert.equal(entry, 'links-unread')
    assert.equal(held, 1)
    assert.equal(opens, 0)
    assert.equal(restored, count)
  })
  check = 'course-draft'
  await course.getByRole('button', { name: '이 배선으로 실습하기' }).click()
  await course.getByTestId('recipe-apply').click()
  const sample = parse(await course.getByTestId('course-draft').innerText())
  verify(check, () => {
    assert.equal(sample.patch.enabled, false)
    assert.equal(sample.utilities.length, 1)
  })
  check = 'course-modules'
  await course.getByRole('link', { name: '강좌 목록으로' }).click()
  await course.getByRole('button', { name: /업무별 실습/ }).click()
  for (const id of ['01', '47']) {
    await course.getByTestId('recipe-search').fill(id)
    await course.getByRole('checkbox', { name: new RegExp('^' + id + ' .* 비교$') }).check()
  }
  await course.getByRole('button', { name: /모듈 비교/ }).click()
  const tally = course.getByRole('status', { name: '선택 업무 집계' })
  const before = await tally.getAttribute('data-pending')
  await course.getByLabel('역할 분리 구현 가정').check()
  await course.getByLabel('결과 대조 구현 가정').check()
  const contract = await course.locator('[data-job="01"]').getAttribute('data-missing')
  const transfer = await course.locator('[data-job="47"]').getAttribute('data-missing')
  const external = await course.getByRole('region', { name: '외부 연동' }).count()
  await course.getByRole('region', { name: '모듈 지도' }).evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  await capture('course-modules')
  verify(check, () => {
    assert.equal(before, '3')
    assert.equal(contract, '1')
    assert.equal(transfer, '0')
    assert.equal(external, 1)
  })
  const after = await readback()
  verify('course-no-save', () => assert.deepEqual(after.patches, baseline.patches))
}

async function checkPanels(baseline, readback) {
  stage = 'panel-editor'
  check = 'panel-template'
  const choice = panelChoices(baseline).find(({ models, collections }) =>
    models.length && collections.some(({ step, connected }) => connected >= step.minAnswered))
  assert.ok(choice, 'Choose an editable flow with a wired collection')
  const { template: selected, models, collections } = choice
  const template = catalog => catalog.templates.find(item => item.templateId === selected.templateId)
  const { step: collection, connected } = collections.find(({ step, connected }) => connected >= step.minAnswered)
  const model = models[0]
  assert.equal(selected.patch.enabled, false)
  await page.setViewportSize({ width: 1440, height: 900 })
  await page.reload({ waitUntil: 'domcontentloaded' })
  await page.getByTestId('pb-preset-menu-btn').click()
  await page.getByTestId(`pb-template-${selected.templateId}`).click()
  const editor = page.getByTestId('pb-model-seats')
  await editor.locator('summary').click()
  const first = editor.getByTestId(`pb-model-seat-${model.id}`)
  const order = first.getByTestId('pb-judge-order')
  const flow = editor.getByTestId(`pb-model-flow-${collection.panelPreset}`)
  const name = flow.getByRole('textbox', { name: '모듈 ID' })
  const collector = editor.getByTestId(`pb-model-seat-${collection.id}`)
  const quorum = collector.getByLabel('최소 응답 수')
  const minimum = String(collection.minAnswered)
  assert.equal(await order.inputValue(), model.modelSeat.order ?? '')
  assert.equal(await quorum.inputValue(), minimum)
  receipt.panelLayouts = {}
  for (const [width, height] of [[1440, 900], [390, 844], [320, 784]]) {
    await page.setViewportSize({ width, height })
    await order.evaluate(el => el.scrollIntoView({ block: 'center' }))
    await measureFields(editor, `panel-${width}`, width)
  }
  await capture('panel-320')
  check = 'panel-keyboard'
  await name.fill('cost-review')
  await name.press('Tab')
  const add = flow.getByTestId(`pb-add-model-${collection.panelPreset}`)
  const focused = await add.evaluate(el => el === document.activeElement)
  verify(check, () => assert.ok(focused))
  await add.press('Enter')
  await editor.getByTestId('pb-model-seat-cost-review').waitFor()
  assert.equal(await name.inputValue(), '')
  check = 'panel-quorum'
  await quorum.fill(String(connected + 1))
  assert.equal(await quorum.getAttribute('aria-invalid'), 'true')
  const id = await quorum.getAttribute('aria-describedby')
  assert.ok(id)
  const warning = collector.locator(`[role="status"][id="${id}"]`)
  await warning.waitFor()
  await warning.evaluate(el => el.scrollIntoView({ block: 'center' }))
  await measureFields(editor, 'panel-unwired', 320)
  await capture('panel-unwired')
  check = 'panel-recovery'
  await quorum.fill(minimum)
  assert.equal(await quorum.getAttribute('aria-invalid'), 'false')
  assert.equal(await quorum.getAttribute('aria-describedby'), id)
  const after = await readback()
  verify('panel-recovery', () => {
    assert.deepEqual(template(after), selected)
    assert.deepEqual(after.patches, baseline.patches)
  })
}
try {
  const key = readFileSync(`${workspace}/.masc/auth/local-operator.key`, 'utf8').trim()
  const login = await context.request.post(`${origin}/api/v1/auth/local-login`, {
    headers: { origin }, data: { key }, maxRedirects: 0,
  })
  assert.equal(login.status(), 200, 'private fixture local operator login')
  const { csrf_token: csrfToken } = await login.json()
  async function readback() {
    check = 'readback-same-origin'
    assert.equal(new URL(page.url()).origin, origin)
    // Chromium owns the authenticated UI session. APIRequestContext uses a
    // different cookie transport: it drops Secure __Host cookies on HTTP IP
    // loopback, while Chromium treats this origin as potentially trustworthy.
    // This is a fresh HTTP query, not the editor's mutation result or cache.
    check = 'readback-fetch'
    const { status, jsonDecoded, result } = await page.evaluate(async ({ query, csrfToken }) => {
      const response = await fetch('/graphql', {
        method: 'POST', credentials: 'same-origin', redirect: 'error',
        headers: { 'content-type': 'application/json', 'x-masc-csrf-token': csrfToken },
        body: JSON.stringify({ query }),
      })
      try {
        return { status: response.status, jsonDecoded: true, result: await response.json() }
      } catch {
        return { status: response.status, jsonDecoded: false, result: null }
      }
    }, { query, csrfToken })
    // Only allowlisted scalars cross into public failure evidence. Never copy
    // response headers, GraphQL error messages or a Playwright call log.
    receipt.httpReadbacks.push({ stage, status, jsonDecoded,
      graphqlErrorCount: Array.isArray(result?.errors) ? result.errors.length : null })
    verify('readback-http-200', () => assert.equal(status, 200))
    verify('readback-json', () => assert.equal(jsonDecoded, true))
    verify('readback-no-graphql-errors', () => assert.equal(result?.errors, undefined))
    verify('readback-snapshot-shape', () => {
      assert.ok(Array.isArray(result?.data?.patchbay?.patches))
      assert.ok(Array.isArray(result?.data?.patchbay?.templates))
      assert.ok(Array.isArray(result?.data?.patchbay?.refusedTemplates))
      assert.ok(Array.isArray(result?.data?.patchbay?.refusedPatches))
    })
    return result.data.patchbay
  }
  // Both phases need the browser's real same-origin cookie transport. The
  // refusal phase starts a new browser after the installed server restarted.
  stage = phase === 'preset' ? 'preset-navigation' : 'refusal-navigation'
  check = 'dashboard-navigation'
  await page.goto(`${origin}/dashboard/lanes`, { waitUntil: 'domcontentloaded' })
  if (phase === 'preset') {
    check = 'patchbay-navigation'
    await page.getByTestId('lanes-view-patchbay').click()
    check = 'preset-menu-open'
    const menu = page.getByTestId('pb-preset-menu-btn')
    await menu.waitFor({ state: 'visible', timeout: 60000 })
    await menu.click()
    stage = 'preset-catalog'
    const catalog = await readback()
    verify('no-refused-templates', () => assert.deepEqual(catalog.refusedTemplates, []))
    // A server template is a preset exactly when it has a card. IDs carry no
    // classification. An absent or duplicated item must fail even at equal counts.
    const presets = catalog.templates.filter(template => template.card !== null)
    const selected = presets.find(template => template.templateId === presetId)
    verify('server-preset-present', () => assert.ok(selected))
    const deck = page.getByTestId('pb-preset-deck')
    const choice = deck.getByTestId(`pb-preset-${presetId}`)
    check = 'preset-menu-ready'
    await choice.waitFor()
    const shown = await deck.getByRole('menuitem').evaluateAll(items => items.map(item => item.dataset.testid))
    const expected = catalog.templates.map(({ templateId, card }) =>
      `${card === null ? 'pb-template' : 'pb-preset'}-${templateId}`)
    receipt.catalogCount = presets.length
    receipt.catalog = { templates: catalog.templates.length, cards: presets.length, menuItems: shown.length }
    verify('menu-matches-catalog', () => assert.deepEqual(shown.sort(), expected.sort()))
    stage = 'preset-preview'
    check = 'preset-select'
    await choice.click()
    await checkDrawing('preview-cables-match-template', selected.patch.cables)
    await capture('preview', true)
    stage = 'preset-save'
    check = 'preset-sheet-submit'
    await page.getByTestId('pb-preset-apply').click()
    await page.getByTestId('pb-preset-sheet').waitFor()
    await page.getByTestId('pb-preset-sheet-submit').click()
    check = 'preset-sheet-closed'
    await page.getByTestId('pb-preset-sheet').waitFor({ state: 'hidden' })
    stage = 'saved-readback'
    const saved = await readback()
    const stored = saved.patches.find(patch => patch.id === presetId)
    const template = saved.templates.find(item => item.templateId === presetId)?.patch
    receipt.savedReadback = {
      patchPresent: stored !== undefined, templatePresent: template !== undefined,
      patchCableCount: Array.isArray(stored?.cables) ? stored.cables.length : null,
      templateCableCount: Array.isArray(template?.cables) ? template.cables.length : null,
      patchDisabled: stored?.enabled === false,
      makeAndReviewPresent: saved.templates.some(item => item.templateId === 'make-and-review'),
    }
    verify('saved-patch-present', () => assert.ok(stored))
    verify('saved-patch-disabled', () => assert.equal(stored.enabled, false))
    verify('saved-real-submission-source', () => assert.equal(
      stored.cables.find(cable => cable.id === 'task-to-review')?.fromJack, controls['group-submission']))
    const retired = new Set(Object.values(invalidSources))
    verify('saved-no-retired-port', () => assert.ok(stored.cables.every(cable => !retired.has(cable.fromJack))))
    verify('server-template-present', () => assert.ok(template))
    verify('template-wiring-unchanged', () => assert.deepEqual(template.cables, selected.patch.cables))
    verify('saved-cables-match-template', () => assert.deepEqual(stored.cables, template.cables))
    verify('make-and-review-present', () => assert.ok(receipt.savedReadback.makeAndReviewPresent))
    stage = 'preset-reopen'
    check = 'preset-reload'
    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.getByTestId('patchbay-patch-select').waitFor({ timeout: 60000 })
    await page.getByTestId('patchbay-patch-select').selectOption(stored.id)
    receipt.domCableIds = await checkDrawing('reopened-drawing-matches-saved', stored.cables)
    check = 'reopened-is-not-a-preview'
    assert.equal(await page.getByTestId('pb-preset-apply').count(), 0)
    const reopened = await readback()
    const reopenedPatch = reopened.patches.find(patch => patch.id === stored.id)
    verify('reopened-cables-match-saved', () => assert.deepEqual(reopenedPatch?.cables, stored.cables))
    verify('reopened-patch-disabled', () => assert.equal(reopenedPatch?.enabled, false))
    const openedMode = await page.getByTestId('pb-mode-toggle').getAttribute('data-mode')
    verify('reopened-stored-view', () => assert.equal(openedMode, 'view'))
    await capture('reopened', true)
    check = 'write-preset-readback'
    writeReadback('preset', { saved, reopened })
    Object.assign(receipt, { savedId: stored.id, enabled: stored.enabled,
      cableCount: stored.cables.length, reopened: true })
    await checkHandbook(reopened, readback)
    await checkRecipeRoutes(reopened, readback)
    // An open menu can still put the first or last action off screen. Measure
    // before Playwright has a chance to scroll any of its items into view.
    stage = 'narrow-patchbay-menus'
    await page.setViewportSize({ width: 320, height: 784 })
    for (const item of ['preset', 'walkthrough', 'filter', 'modules', 'add']) {
      check = `narrow-${item}-menu`
      if (item === 'add') await page.getByTestId('pb-mode-toggle').click()
      const trigger = page.getByTestId(`pb-${item}-menu-btn`)
      await trigger.click()
      const menu = page.getByTestId('patchbay-efficiency-strip').getByRole(item === 'filter' ? 'dialog' : 'menu')
      const bounds = await menu.evaluate(el => {
        const { left, top, right, bottom, width, height } = el.getBoundingClientRect()
        return { left, top, right, bottom, width, height, scrollWidth: el.scrollWidth, clientWidth: el.clientWidth,
          viewportWidth: document.documentElement.clientWidth, viewportHeight: document.documentElement.clientHeight }
      })
      receipt.menus[item] = bounds
      verify(check, () => assert.ok(bounds.width > 0 && bounds.height > 0
        && bounds.left >= 0 && bounds.right <= bounds.viewportWidth
        && bounds.top >= 0 && bounds.bottom <= bounds.viewportHeight
        && bounds.scrollWidth <= bounds.clientWidth))
      check = `narrow-${item}-focus`
      await page.keyboard.press(item === 'filter' ? 'Tab' : 'End')
      const focus = await menu.evaluate((el) => {
        const target = document.activeElement
        const actions = el.querySelectorAll('button:enabled:not([aria-disabled="true"])')
        const expected = el.getAttribute('role') === 'dialog' ? actions[0] : actions[actions.length - 1]
        if (!target || target !== expected) return null
        const { x, y, width, height } = target.getBoundingClientRect()
        return { x, y, width, height, reachable: target.contains(document.elementFromPoint(x + width / 2, y + height / 2)) }
      })
      receipt.menus[item].focus = focus
      verify(check, () => assert.ok(focus?.reachable))
      await capture(`menu-${item}`)
      check = `narrow-${item}-return`
      await page.keyboard.press('Escape')
      const returned = await trigger.evaluate((el) => el === document.activeElement)
      verify(check, () => assert.ok(returned))
    }
    await checkPanels(reopened, readback)
    await checkCourse(reopened, readback)
  } else {
    stage = 'refusal-readback'
    const result = await readback()
    for (const [id, fromJack] of Object.entries(controls)) {
      const control = result.patches.find(patch => patch.id === id)
      verify(`${id}-accepted`, () => assert.deepEqual(control?.cables, [{
        id: cable.id, fromJack, toJack: cable.to,
      }]))
      verify(`${id}-disabled`, () => assert.equal(control.enabled, false))
    }
    stage = 'unsupported-sources-refused'
    verify(stage, () => {
      const invalidPatchIds = Object.keys(invalidSources)
      assert.ok(invalidPatchIds.length > 0)
      assert.deepEqual(result.refusedPatches.map(row => row.idOrFile).sort(), invalidPatchIds.sort())
      for (const row of result.refusedPatches) {
        assert.equal(row.reason, 'invalid_schema')
        assert.ok(!result.patches.some(patch => patch.id === row.idOrFile))
      }
    })
    // This is a fresh browser after the server restart. Compare to what this
    // installation actually saved, even when a rewire preserves the count.
    stage = 'restarted-patch'
    check = 'read-saved-preset'
    const first = JSON.parse(readFileSync(`${output}/preset-result.json`, 'utf8'))
    const bytes = readFileSync(`${output}/preset-readback.json`)
    verify('original-readback', () => {
      assert.equal(first.run, run)
      assert.equal(first.phase, 'preset')
      assert.equal(first.sourceSha, sourceSha)
      assert.equal(first.passed, true)
      assert.equal(first.readbackSha256, digest(bytes))
    })
    const { saved } = JSON.parse(bytes.toString('utf8'))
    const original = saved.patches.find(patch => patch.id === presetId)
    const restarted = result.patches.find(patch => patch.id === original.id)
    verify('restarted-cables-match-saved', () => assert.deepEqual(restarted?.cables, original.cables))
    verify('restarted-patch-disabled', () => assert.equal(restarted?.enabled, false))
    check = 'write-refusal-readback'
    writeReadback('refusal', result)
    Object.assign(receipt, { refusals: result.refusedPatches })
  }
  receipt.passed = true
} catch (error) {
  receipt.failure = { stage, check, kind: 'browser_check_failed' }
  // The probe redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
