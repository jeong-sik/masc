import { afterEach, expect, it, vi } from 'vitest'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { openLine } from './design-line'
import { openPins } from './design-pins'
import { openStore } from './design-store'

const remark = { draft: 1, frame: '390', x: 10, y: 20, say: '빼 주세요' }

afterEach(() => {
  localStorage.clear()
  vi.useRealTimers()
})

it('keeps the other tab’s unsent word when saving and removing a word', async () => {
  const openTab = () => {
    const line = openLine(async () => null)
    return openPins('studio-two-tabs', line, openStore(line))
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

it('neither shows nor sends to one account what another left in two tabs', async () => {
  const sent: unknown[] = []
  const openTab = (scope: string) => {
    const line = openLine(async (action) => { sent.push(action); return null })
    return openPins(scope, line, openStore(line))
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
