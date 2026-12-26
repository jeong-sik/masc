import { afterEach, expect, it } from 'vitest'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { AddonOverview, AddonSection, purposeOf, roleOf, status } from './addon-overview'
import { AddonRackView } from './addon-rack-view'
import { modulesOf, rackOf, type Rack } from './addon-rack'
import type { LaneAddonInstanceRow } from './types'

afterEach(cleanup)
const instance: LaneAddonInstanceRow = {
  instance_id: 'studio', incarnation: 'first', run_id: 'records', addon_id: 'workbook', title: '수집함',
  runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, action_schema: null,
  revision: 'rev', observation_seq: 3, rows_count: 1, visibility: { kind: 'operator' }, binding: { sources: [] },
  package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint',
    model_access: 'disabled', presentation: { description: '자료를 모아서 확인합니다.',
      readings: [{ lane_id: 'index', path: ['count'], label: '문서 수', unit: '개', format: 'number' }] } },
}
const rack = rackOf({ configuration: null, instances: [instance], rows: [], coverage: [] }, [])
const module = modulesOf(rack)[0]!
const rows = [
  { lane_id: 'other/index', kind: 'value', observed_at: 50, fields: { count: 3 } },
  { lane_id: 'studio/index', kind: 'value', observed_at: 20, fields: { count: 17 } },
  { lane_id: 'studio/index', kind: 'value', observed_at: 10, fields: { count: 5 } },
]

it('keeps the manifest description even when a package has a familiar ID', () => {
  const camera = { ...instance, addon_id: 'camera' }
  const installed = modulesOf(rackOf({ configuration: null, instances: [camera], rows: [], coverage: [] }, []))[0]!
  expect(purposeOf(installed)).toBe(instance.package?.presentation?.description)
  expect(purposeOf({ ...installed, workerHidden: true })).not.toBe(installed.description)
})

it('keeps the newest local reading out of technical details, and stale data out of the summary', () => {
  const overview = (stale: boolean) => html`<${AddonOverview} module=${module} rack=${rack} rows=${rows}
    title=${undefined} stale=${stale} settings=${false} actions=${null} />`
  const view = render(overview(false))
  expect(view.getByText('17 개')).toBeDefined()
  expect(view.queryByText('3 개')).toBeNull()
  expect(view.queryByText('5 개')).toBeNull()
  view.rerender(overview(true))
  expect(view.queryByText('17 개')).toBeNull()
})

it('attributes a connection only to its two actual ends, and counts each destination once', () => {
  const wire = { kind: 'lane_output', state: 'connected', fromModuleId: module.id, toModuleId: 'other',
    sourceId: 'public', installationId: 'public', outputId: 'notes' } as const
  const receiver = { ...module, id: 'other', instance: { ...instance, instance_id: 'second' } }
  const linked: Rack = { ...rack, solo: [module, receiver], cables: [wire, { ...wire, outputId: 'stats' }, { ...wire, state: 'other_run', toModuleId: 'else' }] }
  expect(roleOf(module, linked)).toBe('출력 연결 1곳')
  expect(roleOf(receiver, linked)).toBe('입력 연결 1곳')
  expect(roleOf({ ...module, id: 'else' }, linked)).toBe('')
  const closing = { ...receiver, instance: { ...receiver.instance, stopping: true } }
  expect(status(closing)).toBe('종료 중')
  expect(roleOf(module, { ...linked, solo: [module, closing] })).toBe('')
  expect(status({ ...closing, workerHidden: true })).toBe('상세 보기 제한')
})

it('switches the same two modules to a diagram, dropping live joins for a stopped or stale target', () => {
  const wire = { kind: 'lane_output', state: 'connected', fromModuleId: module.id, toModuleId: 'target',
    sourceId: 'source', installationId: 'source', outputId: 'out' } as const
  const renderRack = (diagram: boolean, stopping = false, stale = false) => {
    const receiver = { ...module, id: 'target', instance: { ...instance, instance_id: 'receiver', stopping } }
    const linked: Rack = { ...rack, solo: [module, receiver], shared: [], unplaced: [], cables: [wire] }
    return html`<${AddonRackView} rack=${linked} configuration=${null} subscriptions=${null} subscriptionsReadAt=${null}
      subscriptionEditing=${null} onDeclarationRemoved=${null} selectedModuleId=${module.id} onSelect=${() => {}}
      diagram=${diagram} stale=${stale} />`
  }
  const view = render(renderRack(false))
  expect(view.container.querySelectorAll('[data-module-id]')).toHaveLength(2)
  expect(view.container.querySelector('.rack-cables')).toBeNull()
  view.rerender(renderRack(true))
  expect(view.container.querySelector('[data-join="connected"]')).toBeTruthy()
  view.rerender(renderRack(true, true))
  expect(view.container.querySelector('[data-join="connected"]')).toBeNull()
  expect(view.container.querySelector('[data-join="inactive"]')).toBeTruthy()
  view.rerender(renderRack(true, false, true))
  expect(view.container.querySelector('.rack-cables')).toBeNull()
})

it('does not carry an expanded control group to a different installation', () => {
  const panel = (key: string) => html`<${AddonSection} key=${key} title="설정" hint="보기">${key}<//>`
  const view = render(panel('first'))
  const opened = () => view.container.querySelector('details')!.open
  expect(opened()).toBe(false)
  fireEvent.click(view.container.querySelector('summary')!)
  expect(opened()).toBe(true)
  view.rerender(panel('second'))
  expect(opened()).toBe(false)
})
