import { expect, it } from 'vitest'
import { openLine } from './design-line'
import { openPins } from './design-pins'
import { openStore } from './design-store'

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
