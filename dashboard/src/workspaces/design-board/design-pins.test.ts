import { afterEach, expect, it, vi } from 'vitest'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { err, ok } from '../../lib/result'
import type { DesignPage, Pin, Word } from './design-answers'
import { openLine, type Post } from './design-line'
import { openPins } from './design-pins'
import { openStore } from './design-store'

const remark = { draft: 1, frame: '390', x: 10, y: 20, say: '빼 주세요' }
const kept = { ...remark, id: 3, at: 1 }
const bakery = 'bakery'

function page(pins: readonly Pin[] = []) {
  const result: DesignPage = {
    design: bakery, brief: '', lang: 'ko', frames: [remark.frame], owner: 'oven',
    readers: [], drafts: [], rounds: [], pins, releases: [],
  }
  return ok({ status: 'confirmed', result })
}

/** The Keeper hears of every word at once. */
const heard = async () => true

function tab(post: Post) {
  const line = openLine(post)
  return openPins('studio', line, openStore(line), heard)
}

async function offlineTab(...words: Word[]) {
  const first = tab(async () => null)
  for (const word of words) first.leave(bakery, word)
  await vi.waitFor(() => expect(first.of(bakery).map(({ way }) => way.kind)).toEqual(words.map(() => 'lost')))
  return first
}

afterEach(() => {
  vi.unstubAllGlobals()
  localStorage.clear()
  vi.useRealTimers()
})

it.each([
  { answer: 'an empty design', pins: [] },
  { answer: 'the same word already on the server', pins: [kept] },
])('respects a withdrawal in the other tab while reading $answer', async ({ pins }) => {
  const first = await offlineTab(remark)
  const [pending] = first.of(bakery)
  if (!pending) throw new Error('The first tab has no pending word')
  const calls: unknown[] = []
  const second = tab(async ({ kind }) => {
    calls.push(kind)
    if (kind !== 'design') return null
    await first.takeBack(bakery, pending)
    return page(pins)
  })
  expect(second.of(bakery)).toMatchObject([{ ...remark, key: pending.key, way: { kind: 'lost' } }])
  second.sendAll()

  await vi.waitFor(() => expect(second.of(bakery).map(({ way }) => way))
    .toEqual(pins.map(pin => ({ kind: 'kept', pin }))))
  expect(calls).toEqual(['design'])
})

it.each([
  { kind: 'unauthorized', status: 401 },
  { kind: 'forbidden', status: 403 },
  { kind: 'not_found', status: 404 },
] as const)('does not resend a word after a confirmed $status refusal', async ({ kind, status }) => {
  const calls: unknown[] = []
  let recovered = false
  const post: Post = async action => {
    calls.push(action.kind)
    if (action.kind === 'design') return page()
    return recovered ? ok({ status: 'confirmed', result: kept })
      : err({ kind, status, code: null, message: 'Request refused', retryable: false })
  }
  const here = tab(post)
  here.leave(bakery, remark)
  const other = tab(post)
  expect(other.of(bakery)[0]?.way.kind).toBe('lost')
  await here.still(bakery)
  expect(here.of(bakery)[0]?.way.kind).toBe('refused')

  recovered = true
  const reopened = tab(post)
  expect(reopened.of(bakery)[0]).toMatchObject({ ...remark, way: { kind: 'refused' } })
  here.sendAll()
  reopened.sendAll()
  await Promise.all([here.still(bakery), reopened.still(bakery)])
  expect(calls).toEqual(['pin'])

  other.sendAll()
  await other.still(bakery)
  expect(other.of(bakery)[0]?.way.kind).toBe('refused')
  expect(calls).toEqual(['pin', 'design'])
  expect(await reopened.takeBack(bakery, reopened.of(bakery)[0]!)).toBeNull()
  expect(tab(post).of(bakery)).toEqual([])
})

it('does not restore a word withdrawn in another tab while the refusal was on its way', async () => {
  let finish = () => {}
  const pending = new Promise<void>(resolve => { finish = resolve })
  const here = tab(async () => {
    await pending
    return ok({ status: 'failed_before_effect', result: { code: 'missing' } })
  })
  here.leave(bakery, remark)
  const other = tab(async () => null)
  expect(await other.takeBack(bakery, other.of(bakery)[0]!)).toBeNull()
  finish()
  await here.still(bakery)
  expect(here.of(bakery)).toEqual([])
  expect(tab(async () => null).of(bakery)).toEqual([])
})

it('keeps the rejected word on screen when there is no room to persist the refusal', async () => {
  const storage = window.localStorage
  const here = tab(async () => {
    vi.stubGlobal('localStorage', {
      getItem: storage.getItem.bind(storage),
      setItem: () => { throw new Error('full') },
      removeItem: storage.removeItem.bind(storage),
    })
    return ok({ status: 'failed_before_effect', result: { code: 'missing' } })
  })
  here.leave(bakery, remark)
  await here.still(bakery)
  vi.unstubAllGlobals()
  expect(here.of(bakery)).toMatchObject([{ ...remark, way: { kind: 'refused' } }])
  expect(tab(async () => null).of(bakery)).toEqual([])
})

it('says when no word is on its way any more', async () => {
  let arrive = () => {}
  const held = new Promise<void>(resolve => { arrive = resolve })
  const here = tab(async ({ kind }) => {
    if (kind === 'design') return page()
    await held
    return ok({ status: 'confirmed', result: kept })
  })
  here.leave(bakery, remark)
  const seen: string[] = []
  const still = here.still(bakery).then(() => { seen.push(...here.of(bakery).map(({ way }) => way.kind)) })
  await here.still('another-design')
  expect(seen).toEqual([])
  arrive()
  await still
  expect(seen).toEqual(['kept'])
})

it('checks each word when its turn comes, even after the studio answered the read', async () => {
  const first = await offlineTab(remark, { ...remark, say: '더 크게' })
  let finish!: () => void
  const held = new Promise<void>(resolve => { finish = resolve })
  const sent: unknown[] = []
  const second = tab(async ({ kind, say }) => {
    if (kind === 'design') return page()
    sent.push(say)
    await held
    return null
  })
  const [ahead, behind] = second.of(bakery)
  if (!ahead || !behind) throw new Error('Both words should be waiting')
  try {
    await second.send(bakery)
    await vi.waitFor(() => expect(sent).toEqual([ahead.say]))
    await first.takeBack(bakery, behind)
  } finally {
    finish()
  }

  await vi.waitFor(() => expect(second.of(bakery).map(word => word.say)).toEqual([ahead.say]))
  expect(sent).toEqual([ahead.say])
  expect(tab(async () => null).of(bakery).map(word => word.say)).toEqual([ahead.say])
})

it('retries a word kept only in this tab when the browser cannot store it', async () => {
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => { throw new Error('full') } })
  const sent: unknown[] = []
  const here = tab(async action => {
    if (action.kind === 'design') return page()
    sent.push(action)
    return sent.length === 1 ? null : ok({ status: 'confirmed', result: kept })
  })
  here.leave(bakery, remark)
  await vi.waitFor(() => expect(here.of(bakery)[0]?.way.kind).toBe('lost'))
  await here.send(bakery)

  await vi.waitFor(() => expect(here.of(bakery)[0]?.way).toEqual({ kind: 'kept', pin: kept }))
  const request = { kind: 'pin', design: bakery, ...remark }
  expect(sent).toEqual([request, request])
})

it('keeps a saved word for a later retry while it cannot check for a withdrawal', async () => {
  await offlineTab(remark)
  const calls: unknown[] = []
  const here = tab(async ({ kind }) => {
    calls.push(kind)
    return kind === 'design' ? page() : ok({ status: 'confirmed', result: kept })
  })
  expect(here.of(bakery)).toMatchObject([remark])
  vi.stubGlobal('localStorage', { getItem: () => { throw new Error('temporarily unavailable') } })
  await here.send(bakery)
  await vi.waitFor(() => expect(here.of(bakery)[0]?.way.kind).toBe('lost'))
  expect(calls).toEqual(['design'])

  vi.unstubAllGlobals()
  await here.send(bakery)
  await vi.waitFor(() => expect(here.of(bakery)[0]?.way).toEqual({ kind: 'kept', pin: kept }))
  expect(calls).toEqual(['design', 'design', 'pin'])
})

it('keeps the same remarks while rereading and delivers the new ones when the answer arrives', async () => {
  let pins: readonly Pin[] = [kept]
  const line = openLine(async () => page(pins))
  const store = openStore(line)
  const here = openPins('studio', line, store, heard)
  await store.readDesign(bakery)
  const earlier = here.of(bakery)
  expect(earlier).toMatchObject([{ way: { kind: 'kept', pin: kept } }])
  const another = { ...kept, id: 4, who: 'oven', say: '오븐 옆에 두세요' }
  pins = [another]
  const stop = store.watchDesign(bakery)
  try {
    expect(here.of(bakery)).toBe(earlier)
    await vi.waitFor(() => expect(here.of(bakery)).toMatchObject([{ by: 'oven', way: { kind: 'kept', pin: another } }]))
  } finally { stop() }
})

it('withdraws a matching copy saved by another tab after the server pin was shown', async () => {
  const calls: unknown[] = []
  const line = openLine(async action => {
    if (action.kind === 'design') return page([kept])
    calls.push(action)
    return ok({ status: 'confirmed', result: null })
  })
  const store = openStore(line)
  const here = openPins('studio', line, store, heard)
  await store.readDesign(bakery)
  const [shown] = here.of(bakery)
  if (shown?.way.kind !== 'kept') throw new Error('Expected a server pin')
  await offlineTab(remark)
  expect(await here.takeBack(bakery, shown)).toBeNull()
  expect(calls).toEqual([{ kind: 'unpin', design: bakery, id: kept.id }])
  expect(here.of(bakery)).toEqual([])
  expect(tab(async () => null).of(bakery)).toEqual([])
})

it('keeps a withdrawal retryable when the browser refuses to remove the saved word', async () => {
  const here = await offlineTab(remark)
  const [pending] = here.of(bakery)
  if (!pending) throw new Error('Missing pending pin')
  vi.stubGlobal('localStorage', { removeItem: () => { throw new Error('storage denied') } })
  expect(await here.takeBack(bakery, pending)).not.toBeNull()
  expect(here.of(bakery)).toMatchObject([{ ...remark, way: { kind: 'refused' } }])
  vi.unstubAllGlobals()
  expect(tab(async () => null).of(bakery)).toMatchObject([remark])
  expect(await here.takeBack(bakery, pending)).toBeNull()
  expect(tab(async () => null).of(bakery)).toEqual([])
})

it('keeps the other tab’s unsent word when saving and removing a word', async () => {
  const openTab = () => {
    const line = openLine(async () => null)
    return openPins('studio-two-tabs', line, openStore(line), heard)
  }
  const a = openTab()
  const b = openTab()
  const design = 'bakery'
  const first = { draft: 1, frame: '390', x: 10, y: 20, say: '빼 주세요' }
  const second = { ...first, say: '더 크게' }

  try {
    expect(a.of(design)).toEqual([])
    expect(b.of(design)).toEqual([])
    a.leave(design, first)
    b.leave(design, second)

    const [word] = b.of(design)
    if (word === undefined) throw new Error('The second tab has no local word')
    await b.takeBack(design, word)

    expect(openTab().of(design).map(({ say }) => say)).toEqual([first.say])
  } finally {
    localStorage.clear()
  }
})

it('sends the word of a person although a Keeper has said the same at the same place', async () => {
  await offlineTab(remark)
  const sent: unknown[] = []
  const next = tab(async action => {
    if (action.kind === 'design') return page([{ ...kept, who: 'miller' }])
    sent.push(action)
    return ok({ status: 'confirmed', result: { ...kept, id: 4 } })
  })
  await next.send(bakery)
  await vi.waitFor(() => expect(next.of(bakery).map(({ by, way }) => ({ by, way: way.kind })))
    .toEqual([{ by: 'miller', way: 'kept' }, { by: undefined, way: 'kept' }]))
  expect(sent).toEqual([{ kind: 'pin', design: bakery, ...remark }])
})

it('retries the original picture even if another picture has the same note at the same place', async () => {
  const left = { ...remark, picture: 'a'.repeat(64) }
  const other = { ...kept, picture: 'b'.repeat(64) }
  await offlineTab(left)
  const sent: unknown[] = []
  const next = tab(async action => {
    if (action.kind === 'design') return page([other])
    sent.push(action)
    return ok({ status: 'confirmed', result: { ...left, id: 4, at: 2 } })
  })
  await next.send(bakery)
  await vi.waitFor(() => expect(next.of(bakery).map(note => note.way.kind)).toEqual(['kept', 'kept']))
  expect(sent).toEqual([{ kind: 'pin', design: bakery, ...left }])
  expect(next.of(bakery).map(note => note.picture).sort()).toEqual([left.picture, other.picture])
  expect(localStorage.length).toBe(0)
})

it('neither shows nor sends to one account what another left in two tabs', async () => {
  const sent: unknown[] = []
  const openTab = (scope: string) => {
    const line = openLine(async (action) => { sent.push(action); return null })
    return openPins(scope, line, openStore(line), heard)
  }
  openTab('mina').leave('bakery', remark)
  openTab('mina').leave('bakery', { ...remark, say: '더 크게' })
  await vi.waitFor(() => expect(sent).toHaveLength(2))

  const next = openTab('jun')
  expect(next.of('bakery')).toEqual([])
  await next.send('bakery')
  expect(sent).toHaveLength(2)
  expect(openTab('mina').of('bakery').map(({ say }) => say).sort()).toEqual(['더 크게', '빼 주세요'])
})

it('goes on with the next call when the studio does not answer one', async () => {
  vi.useFakeTimers()
  const asked: unknown[] = []
  const line = openLine(({ kind }) => {
    asked.push(kind)
    return kind === 'pin' ? new Promise<never>(() => {}) : Promise.resolve(null)
  })
  const left = line.act('pin', { design: 'bakery', ...remark })
  const read = line.read('board', {})
  await vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS)

  expect((await left).kind).toBe('lost')
  await read
  expect(asked).toEqual(['pin', 'board'])
})
