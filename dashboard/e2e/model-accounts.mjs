// Accounts that their provider refuses, one of them with a long name. What is said
// of them is longer than the room beside the name, on the desktop as on a phone.
import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { makeAccount, makeExample, makeService } from '../src/test-support/model-settings.ts'

export async function checkModelAccounts({ page, origin, size, capture }) {
  const refused = {
    billing: 'API_KEY', standing: { state: 'BLOCKED_ACCOUNT', cause: 'REQUEST', until: null },
    accountFactNotedAt: Date.now() / 1000 - 540,
  }
  const example = makeExample()
  const modelSettings = {
    ...example,
    services: [...example.services, makeService('harbour', [
      makeAccount('pier', 0, { ...refused, label: 'Harbour API (pier)' }),
      makeAccount('lighthouse', 1, { ...refused, label: 'Harbour API (north.lighthouse)' }),
      makeAccount('ferry', 2, { ...refused, label: 'ferry', login: 'ferry.at.the.north.harbour@example.com' }),
      makeAccount('buoy', null, { label: 'buoy', standing: null }),
    ], { kind: 'API' })],
  }
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    return graphqlOperation(req.url(), { body: req.postData() }) === 'modelsScreenQuery'
      ? route.fulfill({ json: { data: { modelSettings } } })
      : route.fallback()
  })
  await page.goto(origin + '/dashboard/#' + ROUTE.models)
  const card = page.getByTestId('models-service').filter({ hasText: 'Harbour API (pier)' })
  await card.waitFor()
  await card.scrollIntoViewIfNeeded()
  const rows = await card.getByTestId('models-account').evaluateAll(accounts => accounts.map(account => {
    const box = selector => account.querySelector(selector).getBoundingClientRect()
    const [name, state, button] = ['.mdl-account-name', '.mdl-account-state', '.mdl-close'].map(box)
    const line = account.querySelector('.mdl-account-line')
    const isUnder = state.top >= name.bottom - 1
    return {
      account: account.dataset.account,
      spills: line.scrollWidth - line.clientWidth,
      // Beside the name or under it, but never over the button.
      apart: state.right <= button.left && (state.left >= name.right || isUnder),
      underName: isUnder && Math.abs(state.left - name.left) <= 1,
    }
  }))
  await capture(page, size + '-model-accounts')
  assert.deepEqual(rows.filter(row => row.spills > 0 || !row.apart), [], 'What is said of an account must stay inside its card')
  assert.deepEqual(rows.filter(row => row.underName).map(row => row.account), ['pier', 'lighthouse', 'ferry'])
}
