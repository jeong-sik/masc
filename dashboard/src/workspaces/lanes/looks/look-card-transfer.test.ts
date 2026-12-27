// @vitest-environment happy-dom
import { signal } from '@preact/signals-react'
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { h } from '../../../lib/html'
import { keeperRosterRows } from '../../../test-support/keeper-rows'
import { NOW } from '../../../flow-views/kit/scenes.test-fixture'
import { desk, DRAFT, FILED, flow, inbox, line, TEAM_ALL } from './lane-desk.test-fixture'
import { FlowCard } from './look-card-flow'
import { lineOrders } from '../../../flow-views/line-order'
import { readScene } from './read-scene'

const group = line('press', DRAFT, TEAM_ALL)
const direct = line('write', FILED, inbox('lee'))
const pick = () => screen.getByRole<HTMLSelectElement>('combobox', { name: '현재 받는 곳' })
const move = () => fireEvent.click(screen.getByRole('button', { name: '받는 곳 옮기기' }))

function open() {
  const room = desk([flow('press', [direct, group])])
  const keepers = keeperRosterRows(['lee', 'kim', 'min', 'park'].map(name => ({
    name, status: 'idle', health: 'healthy', phase: 'idle', keepalive_running: true,
  }))).map(k => ({ ...k, group: k.name === 'kim' || k.name === 'min' ? 'team' : null }))
  const card = (canWrite = true) => {
    const scene = readScene({
      keepers, turns: 'live', tasks: [], patches: room.read(), asks: [], reader: 'me',
      diskPct: null, tints: new Map(), laying: [], nowSec: NOW, keepersUntil: null,
      turnsUntil: null, flowsUntil: null, flowAgesHold: true, askAgesHold: true,
    }, null)
    const current = scene.flows?.[0]
    if (!current) throw new Error('flow missing')
    return h(FlowCard, {
      flow: current, order: lineOrders.volume, scene, clock: signal(NOW), until: null,
      faces: { loaded: signal(new Map()), want: () => {} }, moves: room.moves, canWrite, said: null,
    })
  }
  const view = render(card())
  return { ...room, refresh: (canWrite = true) => view.rerender(card(canWrite)) }
}

describe('moving an address from the flow card', () => {
  afterEach(cleanup)

  it('moves the group line to a member once while preserving a simultaneous direct line', async () => {
    const room = open()
    try {
      move()
      expect(pick().value).toBe('')
      expect(screen.queryByRole('textbox')).toBeNull()
      fireEvent.change(pick(), { target: { value: 'group:team' } })
      const target = screen.getByRole('textbox')
      expect(document.activeElement).toBe(pick())
      target.focus()
      fireEvent.input(target, { target: { value: 'kim' } })
      await act(async () => { fireEvent.keyDown(target, { key: 'Enter' }); await room.settled() })
      expect(room.savePatch).toHaveBeenCalledTimes(1)
      expect(room.lines('press')).toEqual([
        ['write', FILED, inbox('lee'), 'NOW'], ['press', DRAFT, inbox('kim'), 'NOW'],
      ])
      const undo = room.said()?.undo
      if (!undo) throw new Error('missing undo')
      await act(async () => { undo(); await room.settled() })
      expect(room.lines('press')?.map(l => l[2])).toEqual([inbox('lee'), TEAM_ALL])
    } finally { room.leave() }
  })

  it('does not transfer a stale selection to the remaining address or reopen it after loss of access', async () => {
    const room = open()
    try {
      move()
      fireEvent.change(pick(), { target: { value: 'group:team' } })
      fireEvent.input(screen.getByRole('textbox'), { target: { value: 'park' } })
      room.write(flow('press', [direct]))
      await room.reread()
      room.refresh()
      expect(pick().value).toBe('')
      expect(screen.queryByRole('textbox')).toBeNull()
      fireEvent.change(pick(), { target: { value: 'keeper:lee' } })
      expect(screen.getByRole<HTMLInputElement>('textbox').value).toBe('')
      room.refresh(false)
      expect(screen.queryByRole('combobox')).toBeNull()
      expect(screen.queryByRole('textbox')).toBeNull()
      room.refresh()
      expect(screen.queryByRole('textbox')).toBeNull()
      expect(room.savePatch).not.toHaveBeenCalled()
    } finally { room.leave() }
  })
})
