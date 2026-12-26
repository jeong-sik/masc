// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { h } from '../../../lib/html'
import { moduleAddrKey, outJack } from '../../../lib/patchbay-address'
import { desk, flow, inbox, line } from './lane-desk.test-fixture'
import { MoveQuestionCard } from './look-moves'

afterEach(cleanup)

it('connects the chosen installation even when both sender and event titles coincide', async () => {
  const addon = (installationId: string) => {
    const runId = 'desk'
    const key = moduleAddrKey({ kind: 'addon', runId, installationId })
    const jack = outJack(key, 'draft')
    return {
      key, jack, port: {
        runId, installationId, title: '편집실', outputs: ['draft'], actions: [], inPorts: [],
        outPorts: ['draft'], outJacks: [{ jack, produced: true }],
      },
    }
  }
  const a = addon('atlas'), b = addon('orbit')
  const { moves, keepers, stored, read, settled, savePatch } = desk([flow('news', [
    line('one', a.jack, inbox('lee')), line('two', b.jack, inbox('park')),
  ])])
  moves.know({
    patches: { ...read(), availableAddons: [a.port, b.port], outJacks: [...a.port.outJacks, ...b.port.outJacks] },
    isAdmin: true, canWrite: true, keeperOwners: new Map(), keepers,
  })
  moves.connect({ kind: 'flow', id: 'news' }, 'kim')
  const question = moves.question.peek()
  if (!question) throw new Error('expected a choice of sender')
  render(h(MoveQuestionCard, { question }))
  const sender = screen.getByText(b.key).closest('section')
  if (!sender) throw new Error('missing the second installation')
  expect(sender).not.toBe(screen.getByText(a.key).closest('section'))
  expect(savePatch).not.toHaveBeenCalled()
  fireEvent.click(within(sender).getByRole('button'))
  await settled()
  expect(stored.get('news')?.cables.at(-1)).toMatchObject({ fromJack: b.jack, toJack: inbox('kim') })
})
