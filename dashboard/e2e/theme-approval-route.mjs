// The manual gallery exercises the built rack, local cable editing and the prompt editor.
// The example channel, passages and model IDs are local to this page.
import assert from 'node:assert/strict'
import { THEME_PRESETS, isPictureTheme } from '../src/lib/appearance-names.ts'
import { inJack, moduleAddrKey, outJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { patchbayPath } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { gqlDashboardGateData, gqlDashboardGateHitl, gqlDashboardGateResolvedItem } from '../src/test-support/gate-graphql.ts'
import { resizeDashboard, setContrast, waitForColours } from './theme-inspection.mjs'
import { contrastOn } from './theme-legibility.mjs'
import { useGalleryPalette } from './theme-palette-check.mjs'

const keeper = 'dawn'
const channel = { mappingId: 'C0123456789', name: 'sandbox' }
const address = moduleAddrKey({ kind: 'keeper', name: keeper })
const laneId = 'hitl_auto_judge'
const slots = ['example.first-high', 'example.second', 'example.final-review-model-high']
const instruction = '이 요청의 근거를 확인하고 판정합니다.\n\n{{input_speaker}}'
const toolTemplate = '이 패치에서 지정한 기준에 따라 판정합니다.\n\n{{instructions}}'
const own = { id: 'channel-check', instructions: '받는 채널을 확인합니다.', order: null }
const reason = '요청자가 지정한 스레드에 답합니다.'

function prompt(key, effective, templateVariables = []) {
  return {
    id: 'prompt:' + key, key, category: key.split('.')[0], operatorSurface: 'PRIMARY',
    authoringIssues: [], description: key, effective, source: 'FILE', fileValue: effective,
    filePath: 'prompts/example.md', override: null, revision: 'original', templateVariables,
  }
}

async function wireContrast(rack, name, state) {
  const ink = await contrastOn(rack, { selector: '.pb-cable--' + state + ' .pb-cable-core', property: 'stroke' })
  assert(ink.opaque && ink.ratio >= 3, name + ' ' + state + ' wire contrast ' + ink.ratio)
  return ink.ratio
}

// Switch themes with a connection selected. Its two ends have to land inside
// the actual jack buttons after the heading font and the rack frame change.
async function checkRackThemes({ page, size, choose, capture, wire, fromJack, toJack }) {
  const rack = page.getByTestId('patchbay-chassis')
  const head = page.locator('.pb-deck-head')
  const selected = await wire.elementHandle()
  const check = async (name, shot) => {
    await page.mouse.move(0, 0)
    await page.evaluate(() => document.fonts.ready)
    await head.evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
    await waitForColours(rack)
    const plugged = await wire.evaluate((target, { selected, fromJack, toJack }) => {
      if (target !== selected || target.getAttribute('aria-pressed') !== 'true') return false
      const path = target.parentElement.querySelector('.pb-cable-core')
      const sockets = target.closest('.pb-chassis').querySelectorAll('[data-pb-jack]')
      const meets = (jack, distance) => {
        const socket = [...sockets].find(node => node.dataset.pbJack === jack)
        const box = socket.getBoundingClientRect()
        const point = path.getPointAtLength(distance).matrixTransform(path.getScreenCTM())
        return point.x >= box.left && point.x <= box.right && point.y >= box.top && point.y <= box.bottom
      }
      return meets(fromJack, 0) && meets(toJack, path.getTotalLength())
    }, { selected, fromJack, toJack })
    assert(plugged, name + ' lost the selected connection or moved its ends off the jacks')
    for (const action of ['한 가닥 잇기', '신호 추적']) {
      const reachable = await head.getByRole('button', { name: action, exact: true }).evaluate(button => {
        const box = button.getBoundingClientRect()
        const picture = button.closest('.pb-deck-head').querySelector('.pb-deck-picture').getBoundingClientRect()
        const overlaps = box.left < picture.right && box.right > picture.left
          && box.top < picture.bottom && box.bottom > picture.top
        return !overlaps && button.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
      })
      assert(reachable, name + ' covered ' + action)
    }
    const picked = await wireContrast(rack, name, 'selected')
    if (size === 'phone') {
      const channelFits = await page.getByTestId('pb-flow-chip-1').locator('.pb-flow-channels').evaluate(node =>
        node.clientWidth > 0 && node.scrollWidth <= node.clientWidth && node.scrollHeight <= node.clientHeight)
      assert(channelFits, name + ' clipped the selected channel')
    }
    if (shot) await capture(page, size + '-rack-' + shot)
    // Release the selection so the other lines return to their normal opacity.
    await wire.press('Enter')
    await waitForColours(rack.locator('.pb-cable--silent'))
    const waiting = await wireContrast(rack, name, 'standby')
    const silent = await wireContrast(rack, name, 'silent')
    console.info('Patchbay connection', size, name, JSON.stringify({ picked, waiting, silent }))
    await wire.press('Enter')
  }
  await useGalleryPalette(page)
  await check('local palette', 'palette')
  for (const theme of THEME_PRESETS) {
    await choose(theme)
    await check(theme, isPictureTheme(theme) ? theme : null)
  }
  await setContrast(page, 'more')
  await page.locator('html[data-dashboard-look]').waitFor({ state: 'detached' })
  await check('high contrast', 'contrast')
  await setContrast(page, 'no-preference')
  await page.locator('html[data-dashboard-look]').waitFor({ state: 'attached' })
  await selected.dispose()
}

export async function checkApprovalRoute({ page, origin, size, capture, choose }) {
  const phone = size === 'phone'
  let invalidMode = phone
  let readCatalog = false
  const passageReads = []
  const eventRef = 'a'.repeat(64)
  const rule = { keeper, writers: ['stranger', 'linked_person'], ask: ['answers_here', 'posts_elsewhere'] }
  const passage = { waiting: null, undelivered: [], recentDeliveries: [] }
  const patch = {
    ...createEmptyPatch('channel-approval', '채널에서 부르면 답하기'),
    enabled: true, operatorAuthority: true, outsideText: [rule], judges: [own], walks: [],
    mounted: [], bays: [], selfRunningLoop: null, revision: 'a'.repeat(64),
    authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
    cables: [{
      id: 'called', fromJack: outJack(address, 'owner_mention'), toJack: inJack(address, 'inbox'),
      fromJackProduced: true, wake: 'NOW', whenFilter: 'channel:' + channel.mappingId, excludeActor: false,
      gate: null, judge: null, review: null, lastSubjectKey: 'channel-review-sample', lastFiredAt: 1782522101, passage,
    }, {
      id: 'last-reply', fromJack: outJack(address, 'connector_answer'), toJack: inJack(address, 'connector_reply'),
      // Put a silent jack beside a working one in the same themed bay.
      fromJackProduced: false, wake: 'NOW', whenFilter: 'writer:guest', excludeActor: false,
      gate: null, judge: null, review: null, lastSubjectKey: null, lastFiredAt: null, passage,
    }, {
      id: 'check-post', fromJack: outJack(address, 'tool_input'), toJack: inJack(address, 'tool_run'),
      fromJackProduced: true, wake: 'NOW', whenFilter: 'effect:posts_elsewhere', excludeActor: false,
      gate: null, judge: own.id, review: null, lastSubjectKey: null, lastFiredAt: null, passage,
    }],
  }
  const layout = {
    bays: [{ index: 0, bayId: 'auto-0', title: '1단', pinned: false, modules: [{ address, kind: 'KEEPER', slotIndex: 0 }] }],
    cables: patch.cables.map(({ id }) => ({
      cableId: id, geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0,
    })),
  }
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/config/schema'
    && url.searchParams.get('target') === 'runtime', async route => {
    const response = await route.fetch()
    const json = await response.json()
    json.data.categories.push({
      id: 'approval', title: 'Approval', field_count: 1, fields: [{
        table: 'approval', key: 'judge_reads_instructions_and_results', full_key: 'approval.judge_reads_instructions_and_results',
        type: 'boolean', current_value: phone, default_value: false, shipped_value: false,
        provenance: 'project', value_state: phone ? 'written_unlike_shipped' : 'written_as_shipped',
        reload_scope: 'hot_reload', secret: false, writable: true, description: '판정 입력',
      }],
    })
    return route.fulfill({ response, json })
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const { op, vars } = parseGraphqlRequest(req.url(), { body: req.postData() }) ?? {}
    const answer = data => route.fulfill({ json: { data } })
    if (op === 'PatchbayRelayQuery') {
      const response = await route.fetch()
      const json = await response.json()
      Object.assign(json.data.patchbay, {
        patches: [{ ...patch, layout, toml: renderPatchToml(patch) }],
        outsideTextWriters: rule.writers, outsideTextEffects: rule.ask,
      })
      return route.fulfill({ response, json })
    }
    if (op === 'GateSlackAppChannelsReadQuery' && vars.keeper === keeper) {
      return answer({ gateSlackAppChannels: [channel] })
    }
    if (op === 'PatchbayCablePassagesQuery') {
      passageReads.push(vars)
      return answer({ patchbayCablePassages: { __typename: 'PatchbayCablePassageLines', total: 1, waiting: null,
        unreadQueues: [], newest: [{ at: 1782522101, subjectKey: 'channel-review-sample', channelId: null, keeperName: keeper,
          outcome: 'DELIVERED', undelivered: null, refusalDetail: null, inQueue: false, eventRef,
          verificationId: null,
          turnHistory: vars.historyForEvent !== eventRef ? null : {
            boundary: 'LOG_START', runningSince: null,
            attempts: [{ turnRef: 'turn-channel-review-sample', openedAt: 1782522102, closedAt: 1782522110,
              callsUntil: 1782522111, outcome: 'ERRORED' }],
          },
        }] } })
    }
    if (op === 'DashboardGateQuery') return answer(gqlDashboardGateData({
      hitl: gqlDashboardGateHitl({
        gateMode: invalidMode
          ? { __typename: 'DashboardGateModeInvalid', mode: 'MANUAL', configured: true, readError: 'invalid' }
          : { __typename: 'DashboardGateModeReady', mode: 'ALWAYS_ALLOW', configured: true },
        judgeLane: { __typename: 'DashboardGateJudgeLaneAvailable', laneId, slots },
      }),
      recentResolved: {
        __typename: 'DashboardGateRecentResolvedReady',
        items: [gqlDashboardGateResolvedItem({
          keeperName: keeper, toolName: 'outside_text_auto', heldTool: 'keeper_surface_post', decisionSource: 'AUTO_JUDGE',
          approvalId: 'post-approval',
          exactAttempt: {
            __typename: 'DashboardGateExactAttemptBound', approvalId: 'post-approval', sequence: 2, slotId: slots[1],
            inputHash: 'a'.repeat(64), requestBodySha256: 'b'.repeat(64), planFingerprint: 'post', callId: 'call-2',
            status: 'COMPLETED', quarantineCause: null,
          },
          summaryStatus: {
            __typename: 'DashboardGateSummaryAvailable',
            summary: { summaryVersion: 1, generatedAt: 1782522123, modelRunId: 'run-2', contextSummary: 'context',
              keyQuestions: [], judgment: 'APPROVE', rationale: reason },
          },
        })],
        page: { returned: 1, matched: 1, limit: 20, windowMinutes: 1440, truncated: false, scanExhausted: false },
      },
    }))
    if (op === 'PromptsTabCatalogQuery') {
      readCatalog = true
      return answer({ prompts: { heldBack: [], prompts: [
        prompt('keeper', 'Keeper'),
        prompt('judge.effect', instruction, ['input_speaker']),
        prompt('judge.tool_call', toolTemplate, ['instructions']),
      ] } })
    }
    return route.fallback()
  })
  await page.getByTestId('lanes-view-patchbay').click()
  const surface = page.getByTestId('pb-approval-route')
  const trigger = surface.getByRole('button', { name: /공용 Judge/ })
  const reveal = element => element.evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
  await page.getByTestId('pb-flow-chip-1').filter({ hasText: '#' + channel.name }).waitFor()
  if (phone) {
    await resizeDashboard(page, { width: 320, height: 720 })
    const retry = surface.getByRole('button', { name: '승인 방식 다시 읽기' })
    await retry.waitFor()
    assert.equal(await trigger.count(), 0)
    assert.ok(await retry.evaluate(el => el.getBoundingClientRect().height >= parseFloat(getComputedStyle(el).getPropertyValue('--mobile-touch-target-min'))))
    await surface.getByRole('button', { name: /승인 Gate/ }).tap()
    assert.equal(await surface.getByRole('link', { name: '승인 방식 열기' }).getAttribute('href'), '#/work/inbox')
    await surface.getByRole('button', { name: '승인 경로 상세 닫기' }).tap()
    invalidMode = false
    await retry.tap()
  }
  await trigger.getByText(laneId, { exact: true }).waitFor()
  await choose('glass')
  if (phone) await reveal(surface)
  await capture(page, size + '-approval-route')
  await surface.getByRole('button', { name: /도구 호출/ }).click()
  await surface.getByText(/초대받은 손님.*답장 검토 없음/).waitFor()
  await reveal(phone ? surface.locator('.pb-route-detail') : surface)
  await capture(page, size + '-approval-route-rules')
  await surface.getByRole('button', { name: '승인 경로 상세 닫기' }).click()
  const local = page.getByTestId('pb-local-judges')
  await local.getByRole('button', { name: /전용 지시문/ }).click()
  await page.getByTestId('pb-judges').getByText(own.instructions, { exact: true }).waitFor()
  await page.getByTestId('pb-judges').locator('summary').click()
  if (phone) await trigger.tap()
  else await trigger.press('Enter')
  await surface.locator('.pb-route-input').filter({ hasText: phone ? /보냅니다/ : /제외합니다/ }).waitFor()
  assert.deepEqual(await surface.getByRole('listitem').allTextContents(), slots)
  await surface.getByRole('button', { name: '최근 승인 기록' }).click()
  await surface.getByText('keeper_surface_post', { exact: true }).waitFor()
  await surface.getByText(reason, { exact: true }).waitFor()
  assert.equal(await surface.locator('.pb-route-decision span code').innerText(), slots[1])
  await reveal(surface)
  await capture(page, size + '-approval-decision-trace')
  await trigger.click()
  for (const path of [surface, local]) {
    const overflow = await path.evaluate(root => [root, ...root.querySelectorAll('.pb-approval-node, .pb-route-detail')]
      .some(node => node.scrollWidth > node.clientWidth || node.getBoundingClientRect().right > innerWidth))
    assert.equal(overflow, false, 'Both paths must fit the viewport')
  }
  await reveal(surface)
  await capture(page, size + '-approval-route-open')
  assert.equal(readCatalog, false, 'Reading a decision does not fetch the whole prompt catalog')
  const peek = surface.getByRole('button', { name: '본문 보기' })
  if (phone) await peek.tap()
  else await peek.press('Enter')
  const template = surface.getByTestId('saved-prompt-preview')
  assert.equal(await template.innerText(), instruction)
  assert.ok(await template.evaluate(el => el.scrollWidth <= el.clientWidth), 'The saved template must wrap on a narrow screen')
  await reveal(phone ? surface.locator('.pb-template-control') : surface)
  await capture(page, size + '-approval-route-template')
  await surface.getByRole('button', { name: '본문 닫기' }).click()
  const link = surface.getByRole('link', { name: /판정 프롬프트/ })
  if (phone) {
    await reveal(surface.locator('.pb-route-detail'))
    await capture(page, size + '-approval-route-links')
    await link.tap()
  } else {
    await trigger.press('Escape')
    assert.ok(await trigger.evaluate(el => el === document.activeElement))
    await link.click()
  }
  const editor = page.getByTestId('prompt-detail').locator('textarea')
  await editor.waitFor()
  assert.equal(await editor.inputValue(), instruction, 'The judge link must open its own prompt')
  await capture(page, size + '-approval-prompt')
  await page.evaluate(path => { location.hash = path }, patchbayPath(patch.id))
  await local.getByRole('button', { name: /전용 지시문/ }).click()
  const localTemplate = page.getByTestId('pb-judges').getByRole('link', { name: /judge\.tool_call/ })
  await localTemplate.scrollIntoViewIfNeeded()
  await capture(page, size + '-approval-route-local')
  if (phone) await localTemplate.tap()
  else await localTemplate.press('Enter')
  await editor.waitFor()
  assert.equal(await editor.inputValue(), toolTemplate, 'The patch judge has its own template around its instructions')
  await capture(page, size + '-approval-prompt-tool')

  await page.evaluate(path => { location.hash = path }, patchbayPath(patch.id))
  await page.getByRole('button', { name: '신호 추적', exact: true }).click()
  await page.getByRole('combobox', { name: '통과 기록을 읽을 저장된 연결' }).selectOption('called')
  await page.getByTestId('pb-cable-passages').getByRole('button', { name: 'channel-review-sample' }).click()
  await page.getByRole('list', { name: '신호를 받은 턴' }).getByRole('link', { name: /^오류 기록/ }).waitFor()
  const fromJack = patch.cables[0].fromJack
  const toJack = patch.cables[0].toJack
  const read = passageReads.at(-1)
  assert.equal(passageReads[0].historyForEvent ?? null, null)
  assert.equal(read.historyForEvent, eventRef)
  assert.deepEqual([read.patchId, read.cableId, read.fromJack, read.toJack], [patch.id, 'called', fromJack, toJack])
  await reveal(page.getByTestId('pb-cable-passages'))
  await capture(page, size + '-cable-trace')
  await page.getByRole('button', { name: '신호 추적', exact: true }).click()

  const wire = page.getByTestId('patchbay-cable-called').getByRole('button')
  await wire.press('Enter')
  assert.equal(await wire.getAttribute('aria-pressed'), 'true')
  assert.ok(await wire.evaluate(el => el === document.activeElement), 'Picking a wire keeps focus on the rack')
  await checkRackThemes({ page, size, choose, capture, wire, fromJack, toJack })
  if (!phone) {
    // Hover a different cord crossing the picked one's caption. Inspect
    // actual paint order without making the label intercept clicks.
    const rack = page.getByTestId('patchbay-chassis')
    await reveal(rack)
    const other = page.getByTestId('patchbay-cable-last-reply').getByRole('button')
    const point = await other.evaluate(path => {
      for (const fraction of [0.06, 0.94, 0.12, 0.88, 0.5]) {
        const pt = path.getPointAtLength(path.getTotalLength() * fraction).matrixTransform(path.getScreenCTM())
        if (document.elementFromPoint(pt.x, pt.y) === path) return { x: pt.x, y: pt.y }
      }
      throw new Error('The reply cable is unreachable')
    })
    await page.mouse.move(point.x, point.y)
    await rack.locator('[data-cable-id="last-reply"].pb-cable--hovered').waitFor()
    const caption = rack.locator('[data-caption-for="called"]')
    assert.ok(await caption.evaluate(tag => {
      const box = tag.getBoundingClientRect()
      const x = box.left + box.width / 2
      const y = box.top + box.height / 2
      const cords = [...tag.ownerSVGElement.querySelectorAll('.pb-cable-core')]
      return document.elementFromPoint(x, y)?.matches('.pb-cable-hit')
        && cords.every(cord => cord.compareDocumentPosition(tag) & Node.DOCUMENT_POSITION_FOLLOWING)
    }), 'A crossing cable painted over the picked caption or the caption intercepted clicks')
    await capture(page, size + '-rack-hover')
    await page.mouse.move(0, 0)
  }
  const openSettings = page.getByRole('button', { name: '선택한 연결 보기' })
  await openSettings.click()
  const inspector = page.getByRole('complementary', { name: '선택한 연결' })
  assert.ok(await inspector.evaluate(el => el === document.activeElement), 'Opening the settings brings them into focus')
  const focusedWire = wire.and(page.locator(':focus'))
  await inspector.getByRole('button', { name: '설정 닫기' }).press('Enter')
  await inspector.waitFor({ state: 'hidden' })
  await focusedWire.waitFor()
  await wire.press('Enter')
  await openSettings.click()
  await inspector.press('Escape')
  await inspector.waitFor({ state: 'hidden' })
  await focusedWire.waitFor()
  await wire.press('Enter')
  await openSettings.press('Escape')
  await inspector.waitFor({ state: 'hidden' })
  await focusedWire.waitFor()
  await capture(page, size + '-wire-settings-closed')

  await choose('metro')
  await reveal(page.getByTestId('patchbay-chassis'))
  await capture(page, size + '-rack-jacks')
  await page.getByTestId('pb-view-stage').click()
  const stageWire = page.getByTestId('pb-stage-wire-called')
  await stageWire.press('Enter')
  await choose('city')
  assert.equal(await stageWire.getAttribute('aria-pressed'), 'true')
  await reveal(page.getByTestId('pb-stage'))
  await capture(page, size + '-rack-stages')
  await page.getByTestId('pb-view-diagram').click()
  const picture = page.getByTestId('pb-diagram').locator('img.pc-img')
  const previous = await picture.evaluate(async img => {
    await img.decode()
    return img.currentSrc
  })
  await choose('najeon')
  await page.waitForFunction(previous => {
    const img = document.querySelector('[data-testid="pb-diagram"] img.pc-img')
    return img?.complete && img.naturalWidth > 0 && img.currentSrc !== previous
  }, previous)
  const jacks = await picture.evaluate(async img => {
    await img.decode()
    const svg = decodeURIComponent(img.currentSrc.slice(img.currentSrc.indexOf(',') + 1))
    const doc = new DOMParser().parseFromString(svg, 'image/svg+xml')
    return [...doc.querySelectorAll('text')].filter(node => node.textContent.includes('↩')).length
  })
  assert.equal(jacks, patch.cables.length, 'Each local return has its own receiving jack')
  await reveal(page.getByTestId('pb-diagram'))
  await capture(page, size + '-rack-diagram')
  await page.getByTestId('pb-view-shelf').click()
  await choose('machine')
  await page.getByRole('button', { name: '한 가닥 잇기' }).click()
  const start = page.getByTestId('pb-jack-domain:tasks.out.task_submitted')
  const end = page.getByTestId('pb-jack-' + toJack)
  if (phone) await start.tap()
  else await start.press('Enter')
  const guide = page.getByRole('region', { name: '한 가닥 잇기' })
  await guide.getByRole('button', { name: '케이블 내려놓기' }).waitFor()
  await reveal(guide)
  await capture(page, size + '-guided-first-cable')
  const refused = page.getByTestId('pb-jack-' + patch.cables[1].toJack)
  if (phone) await refused.tap()
  else await refused.focus()
  const refusedStatus = guide.locator('[role="status"][data-compat="no"]')
  await refusedStatus.waitFor()
  if (!phone) {
    await end.hover()
    await guide.locator('[role="status"][data-compat="yes"]').waitFor()
    await start.hover()
    await refusedStatus.waitFor()
    assert.ok(await refused.evaluate(el => el === document.activeElement), 'The guide returns to the focused receiver')
    const ghost = page.getByTestId('patchbay-ghost-wire')
    assert.ok(await ghost.evaluate(el => !el.classList.contains('pb-ghost--bad')), 'The cord follows the pointer off the jack')
    await end.hover()
    await guide.locator('[role="status"][data-compat="yes"]').waitFor()
    await refused.press('Enter')
    await refusedStatus.waitFor()
  }
  assert.equal(await start.getAttribute('aria-pressed'), 'true', 'A refused receiver leaves the cable in hand')
  await reveal(guide)
  await capture(page, size + '-guided-incompatible-jack')
  if (phone) await end.tap()
  else await end.press('Enter')
  const newCableId = await page.locator('[data-pb-wire][aria-pressed="true"]').getAttribute('data-pb-wire')
  assert.ok(newCableId, 'Connecting the guided wire selects it')
  const newWire = page.getByTestId('patchbay-cable-' + newCableId).getByRole('button')
  await guide.getByRole('button', { name: '조건과 미리보기 열기' }).press('Escape')
  await newWire.and(page.locator(':focus')).waitFor()
  await newWire.press('Enter')
  const cable = page.getByTestId('patchbay-cable-strip')
  await cable.getByTestId('pb-cable-gate-kind').selectOption('always_closed')
  await cable.getByTestId('pb-cable-pulse').click()
  await cable.locator('[data-result="blocked"]').waitFor()
  const rack = page.getByTestId('patchbay-chassis')
  await wireContrast(rack, 'machine', 'closed')
  await reveal(cable)
  await capture(page, size + '-guided-cable-blocked')
  await cable.getByTestId('pb-cable-gate-kind').selectOption('always_open')
  await cable.getByTestId('pb-cable-pulse').click()
  await cable.locator('[data-result="open"]').waitFor()
  await reveal(cable)
  await capture(page, size + '-guided-cable-open')

  await cable.getByTestId('pb-cable-gate-kind').selectOption('approval_clear')
  await start.click({ modifiers: ['Shift'] })
  const stopped = rack.locator('[data-cable-id][data-preview-stop="dynamic"][data-pulsing="false"]')
  await stopped.waitFor()
  const stopLabel = rack.locator('[data-preview-for] .pb-preview-stop')
  await stopLabel.waitFor()
  await reveal(rack)
  assert.ok(await stopLabel.evaluate(element => {
    const box = element.getBoundingClientRect()
    return box.left >= 0 && box.right <= innerWidth
  }), 'The stopped wire label must fit the viewport')
  await capture(page, size + '-rack-preview-stop')
  await page.getByRole('button', { name: '미리보기 표시 지우기' }).press('Enter')
  await stopped.waitFor({ state: 'detached' })
  const rackTitle = page.getByRole('heading', { name: '배선 랙' })
  assert.ok(await rackTitle.evaluate(el => el === document.activeElement), 'Clearing a stop keeps focus in the rack')
}
