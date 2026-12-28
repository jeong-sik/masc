// The manual gallery exercises the built rack and the actual prompt editor.
// Only reads are provided. The example channel and model IDs are local to this page.
import assert from 'node:assert/strict'
import { inJack, moduleAddrKey, outJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { gqlDashboardGateData, gqlDashboardGateHitl, gqlDashboardGateResolvedItem } from '../src/test-support/gate-graphql.ts'
import { resizeDashboard } from './theme-inspection.mjs'

const keeper = 'dawn'
const channel = { mappingId: 'C0123456789', name: 'sandbox' }
const address = moduleAddrKey({ kind: 'keeper', name: keeper })
const laneId = 'hitl_auto_judge'
const slots = ['example.first-high', 'example.second']
const instruction = '이 요청의 근거를 확인하고 판정합니다.'

function prompt(key, effective) {
  return {
    id: 'prompt:' + key, key, category: key.split('.')[0], operatorSurface: 'PRIMARY',
    authoringIssues: [], description: key, effective, source: 'FILE', fileValue: effective,
    filePath: 'prompts/example.md', override: null, revision: 'original', templateVariables: [],
  }
}

export async function checkApprovalRoute({ page, origin, size, capture }) {
  const rule = { keeper, writers: ['stranger', 'linked_person'], ask: ['answers_here', 'posts_elsewhere'] }
  const patch = {
    ...createEmptyPatch('channel-approval', '채널에서 부르면 답하기'),
    enabled: true, operatorAuthority: true, outsideText: [rule], judges: [], walks: [],
    mounted: [], bays: [], layout: null, selfRunningLoop: null, revision: 'a'.repeat(64),
    authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
    cables: [{
      id: 'called', fromJack: outJack(address, 'owner_mention'), toJack: inJack(address, 'inbox'),
      fromJackProduced: true, wake: 'NOW', whenFilter: 'channel:' + channel.mappingId, excludeActor: false,
      gate: null, judge: null, review: null, lastSubjectKey: null, lastFiredAt: null, passage: null,
    }],
  }
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const { op, vars } = parseGraphqlRequest(req.url(), { body: req.postData() }) ?? {}
    const answer = data => route.fulfill({ json: { data } })
    if (op === 'PatchbayRelayQuery') {
      const response = await route.fetch()
      const json = await response.json()
      Object.assign(json.data.patchbay, {
        patches: [{ ...patch, toml: renderPatchToml(patch) }],
        outsideTextWriters: rule.writers, outsideTextEffects: rule.ask,
      })
      return route.fulfill({ response, json })
    }
    if (op === 'GateSlackAppChannelsReadQuery' && vars.keeper === keeper) {
      return answer({ gateSlackAppChannels: [channel] })
    }
    if (op === 'DashboardGateQuery') return answer(gqlDashboardGateData({
      hitl: gqlDashboardGateHitl({
        gateMode: { __typename: 'DashboardGateModeReady', mode: 'ALWAYS_ALLOW', configured: true },
        judgeLane: { __typename: 'DashboardGateJudgeLaneAvailable', laneId, slots },
      }),
      recentResolved: {
        __typename: 'DashboardGateRecentResolvedReady',
        items: [gqlDashboardGateResolvedItem({
          keeperName: keeper, toolName: 'outside_text_auto', heldTool: 'keeper_surface_post', decisionSource: 'AUTO_JUDGE',
        })],
        page: { returned: 1, matched: 1, limit: 20, windowMinutes: 1440, truncated: false, scanExhausted: false },
      },
    }))
    if (op === 'PromptsTabCatalogQuery') return answer({
      prompts: { heldBack: [], prompts: [prompt('keeper', 'Keeper'), prompt('judge.effect', instruction)] },
    })
    return route.fallback()
  })
  await page.getByTestId('lanes-view-patchbay').click()
  const surface = page.getByTestId('pb-approval-route')
  const trigger = surface.locator('summary')
  await page.getByTestId('pb-flow-chip-1').filter({ hasText: '#' + channel.name }).waitFor()
  await trigger.getByText(laneId, { exact: true }).waitFor()
  if (size === 'phone') {
    await resizeDashboard(page, { width: 320, height: 720 })
    await trigger.scrollIntoViewIfNeeded()
  }
  await capture(page, size + '-approval-route')
  if (size === 'phone') await trigger.tap()
  else await trigger.press('Enter')
  await surface.getByText('keeper_surface_post', { exact: true }).waitFor()
  assert.deepEqual(await surface.getByRole('listitem').allTextContents(), slots)
  const overflow = await surface.evaluate(root => [root, root.querySelector('summary'), root.querySelector('.pb-route-detail')]
    .some(node => node.scrollWidth > node.clientWidth || node.getBoundingClientRect().right > innerWidth))
  assert.equal(overflow, false, 'The approval path must fit the viewport')
  if (size === 'phone') await trigger.evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
  await capture(page, size + '-approval-route-open')
  const link = surface.locator('a[href*="judge.effect"]')
  if (size === 'phone') {
    await link.scrollIntoViewIfNeeded()
    await capture(page, size + '-approval-route-links')
    await link.tap()
  } else await link.click()
  const editor = page.getByTestId('prompt-detail').locator('textarea')
  await editor.waitFor()
  assert.equal(await editor.inputValue(), instruction, 'The judge link must open its own prompt')
  await capture(page, size + '-approval-prompt')
}
