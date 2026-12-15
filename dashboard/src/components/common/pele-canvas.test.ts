import { fireEvent, render } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { PeleCanvas } from './pele-canvas'

vi.mock('pele/lazy', () => ({
  renderAsync: async () => ({
    svg: '<svg xmlns="http://www.w3.org/2000/svg" width="711" height="120"><text>ok</text></svg>',
  }),
}))

it('pans to both ends when a centered diagram grows wider than the stage', async () => {
  const view = render(html`<${PeleCanvas} source="flowchart LR" label="diagram" filename="flow.svg" />`)
  const stage = await view.findByRole('region', { name: 'diagram' })
  const img = view.getByRole('img', { name: 'diagram' })
  Object.defineProperties(stage, {
    clientWidth: { value: 1200 }, clientHeight: { value: 460 },
  })
  Object.defineProperties(img, { offsetWidth: { value: 711 }, offsetHeight: { value: 120 } })
  const transform = () => img.parentElement!.style.transform
  const x = () => Number(transform().match(/translate3d\(([-.\d]+)px/)?.[1])
  const zoom = view.getByRole('button', { name: '다이어그램 확대' })
  for (let i = 0; i < 10; i++) fireEvent.click(zoom)
  expect(x()).toBe(0)
  expect(transform()).toContain('scale(3)')
  const halfOverflow = (711 * 3 - 1200) / 2
  for (let i = 0; i < 10; i++) fireEvent.keyDown(stage, { key: 'ArrowLeft' })
  expect(x()).toBeGreaterThanOrEqual(halfOverflow)
  for (let i = 0; i < 20; i++) fireEvent.keyDown(stage, { key: 'ArrowRight' })
  expect(x()).toBeLessThanOrEqual(-halfOverflow)
})
