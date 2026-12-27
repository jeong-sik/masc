// Unit and interaction tests for the Design Board Mixing Desk (DS-5).

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designDraftLink } from '../../routes/paths'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, designStudio, type Between, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import {
  readers,
  type Draft,
  type Facet,
  type FoundationView,
  type MixApplied,
  type MixPreview,
  type MixTokenLine,
  type Shot,
} from './design-answers'
import { DesignBoard } from './design-board'
import {
  buildMixPayload,
  clearAmendEntry,
  groupTokensByFacet,
  mixSelectionKey,
  pruneAmendEntries,
  renderIdOf,
  setAmendEntry,
  swatchColorOf,
  toggleFacet,
} from './design-mix'

const makeShot = (frame: string, fill: string): Shot => ({
  frame,
  width: frame === '1440' ? 1440 : 390,
  height: 900,
  picture: fill.repeat(64),
  glance: fill.repeat(64),
})

const line = (
  name: string,
  facet: MixTokenLine['facet'],
  value: string,
  extra: Partial<MixTokenLine> = {},
): MixTokenLine => ({
  name,
  facet,
  value,
  dark: null,
  because: null,
  deps: [],
  written: `${name} = ${value}`,
  origin: 'base',
  post_take_value: value,
  post_take_dark: null,
  ...extra,
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.restoreAllMocks()
})

describe('design-mix pure logic and wire schemas', () => {
  it('computes canonical render_id sorted by frame and null for undrawn drafts', () => {
    const multi = aDraft(1, [makeShot('390', 'a'), makeShot('1440', 'b')])
    expect(renderIdOf(multi)).toBe(`1440:${'b'.repeat(64)},390:${'a'.repeat(64)}`)
    expect(renderIdOf(aDraft(2, [], { state: 'drawing' }))).toBeNull()
    expect(renderIdOf(aDraft(3, [makeShot('390', 'c')], { state: 'not_drawn' }))).toBeNull()
  })

  it('toggles facets in canonical order and updates/clears amend overrides deterministically', () => {
    let facets = toggleFacet([], 'type')
    expect(facets).toEqual(['type'])
    facets = toggleFacet(facets, 'colour')
    expect(facets).toEqual(['colour', 'type'])
    facets = toggleFacet(facets, 'type')
    expect(facets).toEqual(['colour'])

    let amend = setAmendEntry([], 'paper', '#f5efe2')
    amend = setAmendEntry(amend, 'text.size', '17px')
    amend = setAmendEntry(amend, 'paper', '#efe8da')
    expect(amend).toEqual([
      { name: 'paper', value: '#efe8da' },
      { name: 'text.size', value: '17px' },
    ])
    expect(clearAmendEntry(amend, 'paper')).toEqual([{ name: 'text.size', value: '17px' }])
  })

  it('builds pinned mix payloads, selection keys, swatches, and facet groups cleanly', () => {
    const baseRender = `390:${'1'.repeat(64)}`
    const donorRender = `390:${'2'.repeat(64)}`
    const payload = buildMixPayload({
      design: 'slow-bread',
      baseDraft: 1,
      baseRender,
      donorDraft: 2,
      donorRender,
      facets: ['type', 'colour'],
      amend: [{ name: 'paper', value: '#f5efe2' }],
      note: '  새 조합  ',
    })
    expect(payload).toEqual({
      design: 'slow-bread',
      base_draft: 1,
      base_render: baseRender,
      donor_draft: 2,
      donor_render: donorRender,
      facets: ['colour', 'type'],
      amend: [{ name: 'paper', value: '#f5efe2' }],
      note: '새 조합',
    })

    const key1 = mixSelectionKey({
      design: 'slow-bread', baseDraft: 1, baseRender, donorDraft: 2, donorRender, facets: ['type', 'colour'], amend: [],
    })
    const key2 = mixSelectionKey({
      design: 'slow-bread', baseDraft: 1, baseRender, donorDraft: 2, donorRender, facets: ['colour', 'type'], amend: [],
    })
    const key3 = mixSelectionKey({
      design: 'slow-bread', baseDraft: 1, baseRender, donorDraft: 2, donorRender: `390:${'9'.repeat(64)}`, facets: ['colour', 'type'], amend: [],
    })
    expect(key1).toBe(key2)
    expect(key1).not.toBe(key3)

    expect(swatchColorOf('#faf6ee')).toBe('#faf6ee')
    expect(swatchColorOf('oklch(0.96 0.004 174)')).toBe('oklch(0.96 0.004 174)')
    expect(swatchColorOf('oklch(  )')).toBeNull()
    expect(swatchColorOf('oklch( . . . )')).toBeNull()
    expect(swatchColorOf('url(https://example.org/x.png)')).toBeNull()
    expect(swatchColorOf('"Gowun Batang", serif')).toBeNull()
    expect(
      pruneAmendEntries(
        [{ name: 'paper', value: '#eee' }, { name: 'donor.only', value: '#111' }],
        new Set(['paper', 'ink']),
      ),
    ).toEqual([{ name: 'paper', value: '#eee' }])

    const grouped = groupTokensByFacet([
      line('title.face', 'type', '"Gowun Batang", serif'),
      line('screen', null, '390px..1440px'),
      line('paper', 'colour', '#faf6ee'),
    ])
    expect(grouped.map(g => g.id)).toEqual(['top', 'colour', 'type'])
  })

  it('decodes valid foundation, mix_preview, and mix_apply payloads and rejects invalid ones', () => {
    const baseRender = `390:${'a'.repeat(64)}`
    const donorRender = `390:${'b'.repeat(64)}`
    const foundationPayload: FoundationView = {
      design: 'slow-bread',
      draft: 1,
      render: baseRender,
      name: 'slow-bread',
      about: null,
      lines: [line('paper', 'colour', '#faf6ee', { because: '따뜻한 종이' })],
      promises: [{ key: 'keep sizes', facet: 'scale', text: 'keep sizes <= 4', because: null, deps: [] }],
      order: ['paper'],
    }
    const previewPayload: MixPreview = {
      design: 'slow-bread',
      base: { design: 'slow-bread', draft: 1, render: baseRender },
      donor: { design: 'slow-bread', draft: 2, render: donorRender },
      facets: ['type'],
      lines: [
        line('paper', 'colour', '#f5efe2', { origin: 'amended', post_take_value: '#faf6ee' }),
        line('title.face', 'type', '"Gowun Batang", serif', { origin: 'taken' }),
      ],
      promises: [],
      order: ['paper', 'title.face'],
      pulled_deps: [],
      changed_names: ['paper', 'title.face'],
      stayed_names: [],
      took: { type: 'slow-bread/2' },
      text: 'foundation slow-bread\ncolour\n  paper = #f5efe2\ntype\n  title.face = "Gowun Batang", serif',
    }
    const appliedPayload: MixApplied = {
      draft: 3,
      from: 1,
      took: { type: 'slow-bread/2' },
      state: 'drawn',
    }

    expect(readers.foundation(foundationPayload)).toEqual(foundationPayload)
    expect(readers.mix_preview(previewPayload)).toEqual(previewPayload)
    expect(readers.mix_apply(appliedPayload)).toEqual(appliedPayload)

    expect(() => readers.foundation({ ...foundationPayload, draft: 0 })).toThrow()
    expect(() => readers.mix_preview({ ...previewPayload, facets: ['bogus'] })).toThrow()
    expect(() => readers.mix_apply({ ...appliedPayload, state: 'unknown' })).toThrow()
  })
})

describe('DesignMix drawer interaction and stale-response rejection', () => {
  const originalFetch = globalThis.fetch
  let counter = 0

  afterEach(() => {
    globalThis.fetch = originalFetch
  })

  function mountDraft(between: Between, initialCompare?: number) {
    const installation = `mix-board-${counter += 1}`
    const drafts: Draft[] = [
      aDraft(3, [makeShot('390', '3')]),
      aDraft(2, [makeShot('390', '2')]),
      aDraft(1, [makeShot('390', '1')]),
    ]
    const bread: KeptDesign = {
      design: 'slow-bread',
      brief: '동네 빵집',
      owner: 'bakery',
      frames: ['390'],
      drafts,
      rounds: [],
    }
    const studio = designStudio({ designs: [bread], installation, between })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        return new Response(JSON.stringify(studio.addons()), { headers: { 'Content-Type': 'application/json' } })
      }
      return await studio.fetch(url, init) ?? new Response('{}', { headers: { 'Content-Type': 'application/json' } })
    }) as typeof fetch
    authSession.value = makeSignedInSession()
    resetRouterForTests(designDraftLink(installation, 'slow-bread', 1, initialCompare !== undefined ? { compare: initialCompare } : undefined))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)
    return { drafts }
  }

  const actionOf = (body: Record<string, unknown>) =>
    (body.arguments as { readonly action?: Readonly<Record<string, unknown>> } | undefined)?.action

  it('toggles facets, amends and resets a token, and submits mix_apply cleanly', async () => {
    const actions: Readonly<Record<string, unknown>>[] = []
    const render1 = `390:${'1'.repeat(64)}`
    const render2 = `390:${'2'.repeat(64)}`
    const { drafts } = mountDraft(async (_path, body) => {
      const action = actionOf(body)
      if (!action) return undefined
      if (action.kind === 'mix_preview') {
        actions.push(action)
        const facets = (action.facets as readonly string[] | undefined) ?? []
        const amend = (action.amend as readonly { readonly name: string; readonly value: string }[] | undefined) ?? []
        const tookType = facets.includes('type')
        const paperOverride = amend.find(e => e.name === 'paper')?.value
        const titleValue = tookType ? '"Gowun Batang", serif' : '"Pretendard", sans-serif'
        const paperValue = paperOverride ?? '#faf6ee'
        const changedNames = [
          ...(paperOverride !== undefined ? ['paper'] : []),
          ...(tookType ? ['title.face'] : []),
        ]
        const preview: MixPreview = {
          design: 'slow-bread',
          base: { design: 'slow-bread', draft: 1, render: render1 },
          donor: { design: 'slow-bread', draft: 2, render: render2 },
          facets: tookType ? ['type'] : [],
          lines: [
            line('paper', 'colour', paperValue, {
              because: '따뜻한 종이',
              origin: paperOverride !== undefined ? 'amended' : 'base',
              post_take_value: '#faf6ee',
            }),
            line('title.face', 'type', titleValue, {
              origin: tookType ? 'taken' : 'base',
              post_take_value: titleValue,
            }),
          ],
          promises: [{ key: 'keep sizes', facet: 'scale', text: 'keep sizes <= 4', because: null, deps: [] }],
          order: ['paper', 'title.face'],
          pulled_deps: [],
          changed_names: changedNames,
          stayed_names: [],
          took: tookType ? { type: 'slow-bread/2' } : {},
          text: 'foundation slow-bread',
        }
        return Response.json({ status: 'confirmed', result: preview })
      }
      if (action.kind === 'mix_apply') {
        actions.push(action)
        const draft4 = aDraft(4, [makeShot('390', '4')], { from: 1, took: { type: 'slow-bread/2' } })
        drafts.unshift(draft4)
        return Response.json({
          status: 'confirmed',
          result: { draft: 4, from: 1, took: { type: 'slow-bread/2' }, state: 'drawn' },
        })
      }
      return undefined
    }, 2)

    fireEvent.click(await screen.findByRole('button', { name: '섞기' }))
    await screen.findByRole('region', { name: '섞는 책상' })

    // Donor defaults to currently compared draft (시안 2).
    const donorSelect = screen.getByLabelText<HTMLSelectElement>('가져올 시안')
    expect(donorSelect.value).toBe('2')

    // Toggle "글자체" facet pill -> fetches mix_preview with facets: ['type'].
    fireEvent.click(screen.getByRole('button', { name: '글자체' }))
    await waitFor(() => {
      expect(screen.getByLabelText<HTMLInputElement>('title.face 값').value).toBe('"Gowun Batang", serif')
    })
    expect(screen.getByText('가져옴')).toBeTruthy()

    // Amend paper value -> shows 수정됨 badge and 되돌리기 reset button.
    const paperInput = screen.getByLabelText<HTMLInputElement>('paper 값')
    fireEvent.change(paperInput, { target: { value: '#f5efe2' } })
    await waitFor(() => {
      expect(screen.getByText('수정됨')).toBeTruthy()
      expect(screen.getByRole('button', { name: 'paper 되돌리기' })).toBeTruthy()
    })

    // Click 1-click Reset -> restores post-take value (#faf6ee) while keeping taken type facet.
    fireEvent.click(screen.getByRole('button', { name: 'paper 되돌리기' }))
    await waitFor(() => {
      expect(screen.getByLabelText<HTMLInputElement>('paper 값').value).toBe('#faf6ee')
      expect(screen.queryByRole('button', { name: 'paper 되돌리기' })).toBeNull()
    })

    // Submit "새 시안으로 만들기" -> waits for store readDesign BEFORE navigating (no "그런 시안이 없습니다." flash).
    fireEvent.click(screen.getByRole('button', { name: '새 시안으로 만들기' }))
    await waitFor(() => {
      expect(actions.some(a => a.kind === 'mix_apply' && a.base_render === render1 && a.donor_render === render2)).toBe(true)
      expect(currentRoute.peek().query.draft).toBe('4')
    })
    expect(screen.queryByText('그런 시안이 없습니다.')).toBeNull()
    await screen.findByRole('heading', { name: /시안 4/ })
  })

  it('keeps token inputs and reset mounted on partial-typing errors and prunes donor-only overrides when facet drops', async () => {
    const render1 = `390:${'1'.repeat(64)}`
    const render2 = `390:${'2'.repeat(64)}`
    mountDraft(async (_path, body) => {
      const action = actionOf(body)
      if (!action || action.kind !== 'mix_preview') return undefined
      const facets = (action.facets as readonly Facet[] | undefined) ?? []
      const amend = (action.amend as readonly { readonly name: string; readonly value: string }[] | undefined) ?? []
      const tookType = facets.includes('type')
      for (const entry of amend) {
        if (entry.name === 'donor.font' && !tookType) {
          return Response.json({
            status: 'failed_before_effect',
            result: { code: 'invalid', message: '토대에 donor.font 항목이 없습니다.' },
          })
        }
        if (entry.value.startsWith('"') && !entry.value.endsWith('"')) {
          return Response.json({
            status: 'failed_before_effect',
            result: { code: 'invalid', message: '따옴표가 닫히지 않았습니다.' },
          })
        }
      }
      const paperOverride = amend.find(e => e.name === 'paper')?.value
      const donorFontOverride = amend.find(e => e.name === 'donor.font')?.value
      const lines: MixTokenLine[] = [
        line('paper', 'colour', paperOverride ?? '#faf6ee', {
          origin: paperOverride !== undefined ? 'amended' : 'base',
          post_take_value: '#faf6ee',
        }),
        ...(tookType
          ? [
              line('donor.font', 'type', donorFontOverride ?? '"Gowun Batang", serif', {
                origin: donorFontOverride !== undefined ? 'amended' : 'taken',
                post_take_value: '"Gowun Batang", serif',
              }),
            ]
          : []),
      ]
      const changedNames = [
        ...(paperOverride !== undefined ? ['paper'] : []),
        ...(tookType ? ['donor.font'] : []),
      ]
      const preview: MixPreview = {
        design: 'slow-bread',
        base: { design: 'slow-bread', draft: 1, render: render1 },
        donor: { design: 'slow-bread', draft: 2, render: render2 },
        facets,
        lines,
        promises: [],
        order: lines.map(l => l.name),
        pulled_deps: [],
        changed_names: changedNames,
        stayed_names: [],
        took: tookType ? { type: 'slow-bread/2' } : {},
        text: 'foundation slow-bread',
      }
      return Response.json({ status: 'confirmed', result: preview })
    }, 2)

    fireEvent.click(await screen.findByRole('button', { name: '섞기' }))
    const paperInput = await screen.findByLabelText<HTMLInputElement>('paper 값')

    // Partial invalid input shows preview error while keeping the input live and disabling submit.
    fireEvent.change(paperInput, { target: { value: '"MaruBuri' } })
    await screen.findByText(/따옴표가 닫히지 않았습니다/)
    expect(screen.getByLabelText<HTMLInputElement>('paper 값').value).toBe('"MaruBuri')
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '새 시안으로 만들기' }).disabled).toBe(true)

    // Finishing the valid value clears the error and re-enables submit without losing editor state.
    fireEvent.change(paperInput, { target: { value: '#f5efe2' } })
    await waitFor(() => {
      expect(screen.queryByText(/따옴표가 닫히지 않았습니다/)).toBeNull()
      expect(screen.getByRole<HTMLButtonElement>('button', { name: '새 시안으로 만들기' }).disabled).toBe(false)
    })

    // Take "글자체" facet (introduces donor-only token donor.font), amend donor.font, then toggle "글자체" OFF.
    fireEvent.click(screen.getByRole('button', { name: '글자체' }))
    const donorFontInput = await screen.findByLabelText<HTMLInputElement>('donor.font 값')
    fireEvent.change(donorFontInput, { target: { value: '"MaruBuri"' } })
    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'donor.font 되돌리기' })).toBeTruthy()
    })

    // Dropping "글자체" prunes donor.font override while keeping base paper override, with zero Unknown_token error.
    fireEvent.click(screen.getByRole('button', { name: '글자체' }))
    await waitFor(() => {
      expect(screen.queryByLabelText('donor.font 값')).toBeNull()
      expect(screen.getByLabelText<HTMLInputElement>('paper 값').value).toBe('#f5efe2')
      expect(screen.queryByText(/donor.font 항목이 없습니다/)).toBeNull()
    })
  })

  it('drops stale out-of-order mix_preview responses when donor parent switches', async () => {
    const render1 = `390:${'1'.repeat(64)}`
    const render2 = `390:${'2'.repeat(64)}`
    const render3 = `390:${'3'.repeat(64)}`
    let resolveSlowDonor2!: (response: Response) => void
    let previewCalls = 0
    let heldSlowDonor2 = false

    mountDraft((_path, body) => {
      const action = actionOf(body)
      if (!action || action.kind !== 'mix_preview') return undefined
      previewCalls += 1
      const donorDraft = action.donor_draft as number
      const facets = (action.facets as readonly Facet[] | undefined) ?? []
      if (donorDraft === 2 && facets.includes('type')) {
        // Hold the slow response for donor 2 when "글자체" is toggled.
        heldSlowDonor2 = true
        return new Promise<Response>(resolve => { resolveSlowDonor2 = resolve })
      }
      const isDonor3 = donorDraft === 3
      const font = isDonor3 ? '"Nanum Myeongjo", serif' : '"Pretendard", sans-serif'
      const preview: MixPreview = {
        design: 'slow-bread',
        base: { design: 'slow-bread', draft: 1, render: render1 },
        donor: { design: 'slow-bread', draft: donorDraft, render: isDonor3 ? render3 : render2 },
        facets,
        lines: [line('title.face', 'type', font, { origin: isDonor3 ? 'taken' : 'base' })],
        promises: [],
        order: ['title.face'],
        pulled_deps: [],
        changed_names: isDonor3 ? ['title.face'] : [],
        stayed_names: [],
        took: isDonor3 ? { type: 'slow-bread/3' } : {},
        text: 'foundation slow-bread',
      }
      return Promise.resolve(Response.json({ status: 'confirmed', result: preview }))
    }, 2)

    fireEvent.click(await screen.findByRole('button', { name: '섞기' }))
    await screen.findByLabelText('title.face 값')
    expect(previewCalls).toBe(1)

    // Toggle "글자체" while donor 2 is selected -> request #2 stays in flight.
    fireEvent.click(screen.getByRole('button', { name: '글자체' }))
    await waitFor(() => {
      expect(previewCalls).toBe(2)
      expect(heldSlowDonor2).toBe(true)
    })

    // Immediately switch donor from 2 to 3 BEFORE donor 2's response arrives.
    const donorSelect = screen.getByLabelText<HTMLSelectElement>('가져올 시안')
    fireEvent.change(donorSelect, { target: { value: '3' } })

    // Now donor 2's late stale response resolves with a distinct stale font.
    const staleDonor2Preview: MixPreview = {
      design: 'slow-bread',
      base: { design: 'slow-bread', draft: 1, render: render1 },
      donor: { design: 'slow-bread', draft: 2, render: render2 },
      facets: ['type'],
      lines: [line('title.face', 'type', '"STALE-DONOR-2-FONT", serif', { origin: 'taken' })],
      promises: [],
      order: ['title.face'],
      pulled_deps: [],
      changed_names: ['title.face'],
      stayed_names: [],
      took: { type: 'slow-bread/2' },
      text: 'foundation slow-bread',
    }
    await act(async () => {
      resolveSlowDonor2(Response.json({ status: 'confirmed', result: staleDonor2Preview }))
    })

    // Donor 3's response wins; stale donor 2 font MUST NEVER appear.
    await waitFor(() => {
      expect(screen.getByLabelText<HTMLInputElement>('title.face 값').value).toBe('"Nanum Myeongjo", serif')
    })
    expect(screen.queryByDisplayValue('"STALE-DONOR-2-FONT", serif')).toBeNull()
  })
})
