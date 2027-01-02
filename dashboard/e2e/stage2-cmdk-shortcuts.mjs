// Stage 2 E2E regression: Universal Command Palette (`⌘K`/`Ctrl+K`),
// empty-open 0-fetch invariant, `GlobalSearchRelayQuery` multi-bucket + `:file` / `~memo` hits,
// honest `degradedBuckets` + `unsearchedSandboxes` toggle, Korean IME composition safety,
// and priority modal layer isolation over global shell shortcuts (desktop + phone).
import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { installGraphqlMock, makeGlobalSearchResponse } from './stage2-4-fixtures.mjs'

async function assertNoHorizontalOverflow(page, label) {
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)
  assert(overflow <= 1, `${label}: horizontal overflow ${overflow}px`)
}

export async function checkStage2Cmdk({ page, origin, size, capture }) {
  const mobile = size === 'phone'

  const gql = await installGraphqlMock(page, {
    GlobalSearchRelayQuery(vars) {
      const { query, scopes, limitPerBucket } = vars
      const q = String(query ?? '')

      if (q.includes('degraded-check')) {
        return makeGlobalSearchResponse({
          query: q,
          scopes,
          limitPerBucket,
          hitsByScope: {
            TASKS: [{
              __typename: 'GlobalSearchTaskHit',
              nodeId: 'Task:task-deg-1',
              taskId: 'task-deg-1',
              title: 'degraded-check 부분 결과 작업',
              snippet: '일부 버킷이 시간 초과되어도 찾은 항목은 표시됩니다.',
              status: 'IN_PROGRESS',
              priority: 2,
              assignee: 'dawn',
              updatedAt: '2026-12-30T09:00:00Z',
            }],
          },
          degradedBuckets: [
            { scope: 'WIKI', reason: 'TIMEOUT', message: 'Wiki search timed out after 1500ms' },
            // Must be suppressed above the dedicated `unsearchedSandboxes` banner (no duplicate).
            { scope: 'FILES', reason: 'SANDBOX_UNSEARCHED', message: '2 sandboxes skipped' },
          ],
          unsearchedSandboxes: [
            { keeper: 'dawn', backend: 'MICRO_VM', reason: 'STOPPED_VM_NOT_BOOTED', message: 'Stopped microVM is never booted for search' },
            { keeper: 'mist', backend: 'REMOTE_SSH', reason: 'ENDPOINT_OWNED_TREE', message: 'Remote SSH endpoint tree not scanned from host' },
          ],
        })
      }

      if (scopes.length === 1 && scopes[0] === 'FILES') {
        return makeGlobalSearchResponse({
          query: q,
          scopes,
          limitPerBucket,
          hitsByScope: {
            FILES: [{
              __typename: 'GlobalSearchFileHit',
              repositoryId: 'masc-demo',
              repositoryName: 'masc-demo',
              path: 'lib/causal_waterfall.ml',
              matchedLine: 42,
              snippet: 'let build_causal_waterfall ~keeper ~turn_ref =',
              matchKind: 'CONTENT',
            }],
          },
        })
      }

      if (scopes.length === 1 && scopes[0] === 'MEMOS') {
        return makeGlobalSearchResponse({
          query: q,
          scopes,
          limitPerBucket,
          hitsByScope: {
            MEMOS: [{
              __typename: 'GlobalSearchMemoHit',
              repositoryId: 'masc-demo',
              repositoryName: 'masc-demo',
              path: 'lib/causal_waterfall.ml',
              memoLine: 18,
              author: 'dawn',
              kind: 'DECISION',
              text: 'Keep causal scope notice immutable on wire',
            }],
          },
        })
      }

      return makeGlobalSearchResponse({
        query: q,
        scopes,
        limitPerBucket,
        hitsByScope: {
          BOARD_POSTS: [{
            __typename: 'GlobalSearchBoardPostHit',
            nodeId: 'BoardPost:p-stage2',
            postId: 'p-stage2',
            title: 'Stage2 통합 검색 설계',
            snippet: 'multi-bucket 관측 결과',
            author: 'dawn',
            hearth: 'ops',
            visibility: 'INTERNAL',
            replyCount: 3,
            updatedAt: '2026-12-30T08:00:00Z',
          }],
          BOARD_COMMENTS: [{
            __typename: 'GlobalSearchBoardCommentHit',
            nodeId: 'BoardComment:c-stage2',
            commentId: 'c-stage2',
            postId: 'p-stage2',
            postTitle: 'Stage2 통합 검색 설계',
            offset: 1,
            author: 'mist',
            snippet: 'stage2 댓글 본문 일치',
            createdAt: '2026-12-30T08:10:00Z',
          }],
          WIKI: [{
            __typename: 'GlobalSearchWikiHit',
            nodeId: 'WikiPage:stage2-search',
            slug: 'stage2-search',
            title: 'Stage2 검색 아키텍처',
            summary: '글로벌 검색 위키 요약',
            snippet: 'stage2 위키 스니펫',
            snippetLine: 12,
            score: 0.95,
            updated: '2026-12-30T07:00:00Z',
            tags: ['search'],
          }],
          TASKS: [{
            __typename: 'GlobalSearchTaskHit',
            nodeId: 'Task:task-s2',
            taskId: 'task-s2',
            title: 'Stage2 E2E 회귀 검증',
            snippet: 'stage2 작업 설명',
            status: 'IN_PROGRESS',
            priority: 1,
            assignee: 'dawn',
            updatedAt: '2026-12-30T08:30:00Z',
          }],
          GOALS: [{
            __typename: 'GlobalSearchGoalHit',
            nodeId: 'Goal:goal-s2',
            goalId: 'goal-s2',
            title: 'Stage2 검색 품질 목표',
            snippet: 'stage2 목표 절차',
            phase: 'EXECUTING',
            priority: 1,
            updatedAt: '2026-12-30T08:40:00Z',
          }],
          FILES: [{
            __typename: 'GlobalSearchFileHit',
            repositoryId: 'masc-demo',
            repositoryName: 'masc-demo',
            path: 'dashboard/src/shell/command-palette.ts',
            matchedLine: 99,
            snippet: 'useGlobalPaletteSearch',
            matchKind: 'CONTENT',
          }],
          MEMOS: [{
            __typename: 'GlobalSearchMemoHit',
            repositoryId: 'masc-demo',
            repositoryName: 'masc-demo',
            path: 'dashboard/src/shell/command-palette.ts',
            memoLine: 14,
            author: 'mist',
            kind: 'QUESTION',
            text: 'stage2 memo hit check',
          }],
        },
      })
    },
  })

  await page.goto(origin + '/dashboard/#' + ROUTE.lanes)
  await page.getByTestId('lanes-spotlight-card-dawn').waitFor()

  const dialog = page.getByRole('dialog', { name: '명령 팔레트' })
  const combobox = dialog.getByRole('combobox', { name: '명령 검색' })

  // 1. Open via Control+k (or trigger button on phone) & verify empty-open 0-fetch invariant.
  if (mobile) {
    await page.getByTestId('cmdk-trigger').click()
  } else {
    await page.keyboard.press('Control+k')
  }
  await dialog.waitFor()
  await combobox.waitFor()
  assert(await combobox.evaluate(el => document.activeElement === el), `${size}: combobox must receive focus on open`)

  // Wait past GLOBAL_SEARCH_DEBOUNCE_MS (140ms) to confirm zero empty-open globalSearch fetches.
  await page.waitForTimeout(260)
  assert.equal(gql.callsFor('GlobalSearchRelayQuery').length, 0, `${size}: empty open must emit 0 GlobalSearchRelayQuery fetches`)

  // Local-only scope (`@dawn`) must also emit 0 GlobalSearchRelayQuery fetches.
  await combobox.fill('@dawn')
  await page.waitForTimeout(260)
  assert.equal(gql.callsFor('GlobalSearchRelayQuery').length, 0, `${size}: local-only @ scope must emit 0 GlobalSearchRelayQuery fetches`)

  // Close with Ctrl+k toggle on desktop, Escape on phone, and reopen cleanly.
  if (!mobile) {
    await page.keyboard.press('Control+k')
    await dialog.waitFor({ state: 'detached' })
    await page.keyboard.press('Control+k')
    await dialog.waitFor()
  } else {
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'detached' })
    await page.getByTestId('cmdk-trigger').click()
    await dialog.waitFor()
  }

  // 2. Multi-bucket GlobalSearchRelayQuery hits.
  await Promise.all([
    page.waitForResponse(res => (
      res.ok()
      && new URL(res.url()).pathname === '/graphql'
      && graphqlOperation(res.url(), { body: res.request().postData() }) === 'GlobalSearchRelayQuery'
    )),
    combobox.fill('stage2'),
  ])
  await dialog.locator('[data-command-id="board:p-stage2"]').waitFor()
  for (const cmdId of [
    'board:p-stage2',
    'board-comment:p-stage2:c-stage2',
    'wiki:stage2-search',
    'task:task-s2',
    'goal:goal-s2',
    'file:masc-demo:dashboard/src/shell/command-palette.ts:99',
    'memo:masc-demo:dashboard/src/shell/command-palette.ts:14:QUESTION:mist',
  ]) {
    assert.equal(await dialog.locator(`[data-command-id="${cmdId}"]`).count(), 1, `${size}: expected multi-bucket hit ${cmdId}`)
  }
  await assertNoHorizontalOverflow(page, `${size} stage2 multi-bucket`)
  await capture(page, `stage2-cmdk-${size}-multi-bucket`)

  // 3. `:file` and `~memo` prefix scoped queries.
  const beforeFileCount = gql.callsFor('GlobalSearchRelayQuery').length
  await combobox.fill(':file causal_waterfall')
  await dialog.locator('[data-command-id="file:masc-demo:lib/causal_waterfall.ml:42"]').waitFor()
  const fileCall = gql.callsFor('GlobalSearchRelayQuery').at(-1)
  assert(gql.callsFor('GlobalSearchRelayQuery').length > beforeFileCount, `${size}: :file query must hit GlobalSearchRelayQuery`)
  assert.deepEqual(fileCall.vars.scopes, ['FILES'], `${size}: :file prefix must request scopes=["FILES"]`)
  assert.match(
    await dialog.locator('[data-command-id="file:masc-demo:lib/causal_waterfall.ml:42"]').textContent(),
    /lib\/causal_waterfall\.ml:42/,
  )

  await combobox.fill('~memo scope notice')
  await dialog.locator('[data-command-id="memo:masc-demo:lib/causal_waterfall.ml:18:DECISION:dawn"]').waitFor()
  const memoCall = gql.callsFor('GlobalSearchRelayQuery').at(-1)
  assert.deepEqual(memoCall.vars.scopes, ['MEMOS'], `${size}: ~memo prefix must request scopes=["MEMOS"]`)

  // 4. Honest degradedBuckets + unsearchedSandboxes disclosure toggle.
  await combobox.fill('degraded-check')
  const degradedBar = dialog.getByTestId('cmdk-degraded-buckets')
  const unsearchedBar = dialog.getByTestId('cmdk-unsearched-sandboxes')
  await degradedBar.waitFor()
  await unsearchedBar.waitFor()
  assert.equal(await degradedBar.locator('[data-degraded-scope="WIKI"][data-degraded-reason="TIMEOUT"]').count(), 1)
  assert.equal(
    await degradedBar.locator('[data-degraded-reason="SANDBOX_UNSEARCHED"]').count(),
    0,
    `${size}: SANDBOX_UNSEARCHED must not duplicate when detailed unsearchedSandboxes banner is rendered`,
  )
  assert.equal(await unsearchedBar.getAttribute('data-expanded'), 'false')
  assert.equal(await dialog.getByTestId('cmdk-unsearched-list').count(), 0)

  const toggle = dialog.getByTestId('cmdk-unsearched-toggle')
  await toggle.click()
  assert.equal(await unsearchedBar.getAttribute('data-expanded'), 'true')
  assert.equal(await toggle.getAttribute('aria-expanded'), 'true')
  const unsearchedList = dialog.getByTestId('cmdk-unsearched-list')
  await unsearchedList.waitFor()
  assert.equal(await unsearchedList.locator('[data-unsearched-keeper="dawn"][data-unsearched-reason="STOPPED_VM_NOT_BOOTED"]').count(), 1)
  assert.equal(await unsearchedList.locator('[data-unsearched-keeper="mist"][data-unsearched-reason="ENDPOINT_OWNED_TREE"]').count(), 1)
  assert(await combobox.evaluate(el => document.activeElement === el), `${size}: toggling unsearched sandboxes must restore combobox focus`)
  await capture(page, `stage2-cmdk-${size}-degraded`)
  await toggle.click()
  assert.equal(await unsearchedBar.getAttribute('data-expanded'), 'false')

  // 5. Korean IME compositionstart / Enter / Escape safety:
  // While composing (`isComposing: true` / `keyCode: 229`), neither Enter nor Escape
  // may execute the selected hit or dismiss the Command Palette.
  const hashBeforeIme = await page.evaluate(() => location.hash)
  await dialog.locator('[data-command-id="task:task-deg-1"][aria-selected="true"]').waitFor()
  await combobox.evaluate(input => {
    input.focus()
    input.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true, data: 'ㄱ' }))
    for (const key of ['Enter', 'Escape']) {
      const ev = new KeyboardEvent('keydown', { key, isComposing: true, bubbles: true, cancelable: true })
      Object.defineProperty(ev, 'keyCode', { value: 229 })
      input.dispatchEvent(ev)
    }
    input.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: '감' }))
  })
  assert(await dialog.isVisible(), `${size}: IME composition Enter/Escape must not close the Command Palette`)
  assert.equal(await page.evaluate(() => location.hash), hashBeforeIme, `${size}: IME Enter must not execute/navigate`)

  // 6. Modal layer priority over global shell shortcuts (`2`, `?`, `i`, `b`).
  // Focus a non-editable button inside the modal so editable-input suppression alone
  // cannot explain why global shortcuts stay blocked — the `'modal'` layer must block them.
  const railExpandedBefore = !mobile
    ? await page.locator('.ap-rail').getAttribute('data-expanded')
    : null
  await toggle.focus()
  for (const key of ['2', '?', 'i', 'b']) {
    await page.keyboard.press(key)
  }
  assert(await dialog.isVisible(), `${size}: global keys must not dismiss Command Palette`)
  assert.equal(await page.evaluate(() => location.hash), hashBeforeIme, `${size}: global trunk key "2" must not fire behind modal`)
  assert.equal(await page.getByRole('dialog', { name: /단축키/ }).count(), 0, `${size}: "?" must not open shortcut help behind Command Palette`)
  if (!mobile) {
    assert.equal(
      await page.locator('.ap-rail').getAttribute('data-expanded'),
      railExpandedBefore,
      'desktop: "b" must not toggle rail while Command Palette modal is open',
    )
  }

  // Real Escape after compositionend closes the palette cleanly.
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })

  // Reverse modal priority check on desktop: open Shortcut Help with `?`, verify Ctrl+K
  // does NOT open Command Palette over another modal, then Escape closes Shortcut Help.
  if (!mobile) {
    await page.keyboard.press('?')
    const helpDialog = page.locator('[role="dialog"][aria-modal="true"]').first()
    await helpDialog.waitFor()
    await page.keyboard.press('Control+k')
    assert.equal(await dialog.count(), 0, 'desktop: Ctrl+K must not open Command Palette while Shortcut Help modal is open')
    await page.keyboard.press('Escape')
    await helpDialog.waitFor({ state: 'detached' })
  }

  await assertNoHorizontalOverflow(page, `${size} stage2 final`)
}
