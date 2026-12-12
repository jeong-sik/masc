import type { BrowserClientRow, LaneAddonInstanceRow, LaneAddonsPayload } from './types'

export const blue: BrowserClientRow = {
  clientId: 'blue-connection', browser: 'ego_lite', version: '1', transport: 'ego_task_space',
  space: { id: 17, name: 'Blue' }, interactions: [],
}
export const green: BrowserClientRow = {
  ...blue, clientId: 'green-connection', space: { id: 23, name: 'Green' },
}

export function browserWorker(id: string, over: Partial<LaneAddonInstanceRow> = {}): LaneAddonInstanceRow {
  return {
    instance_id: id, addon_id: 'browser-ego', title: 'Browser', revision: 'pkg', incarnation: id,
    run_id: 'browsers', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1,
    action_schema: null, binding: { sources: [] }, visibility: { kind: 'shared' },
    package: {
      service: 'browser', ui_category: 'browser', outputs: { browser: {} }, exported_tools: ['browser'],
      contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled',
    },
    ...over,
  }
}

export function browserRack(sequence = 1, client = blue): LaneAddonsPayload {
  const worker = browserWorker('first', { observation_seq: sequence })
  const other = browserWorker('second')
  const observation = (w: LaneAddonInstanceRow, connection: BrowserClientRow) => ({
    id: `${w.instance_id}/${w.observation_seq}/browser`, lane_id: `${w.instance_id}/browser/connections`,
    observed_at: 1_790_000_000 + w.observation_seq,
    fields: { state: 'serving', clients: [connection] },
  })
  return {
    instances: [worker, other], rows: [observation(other, green), observation(worker, client)], coverage: [],
    configuration: {
      directory: '/config', complete: true, issues: [],
      declarations: [{
        id: 'browser', source_path: '/config/browser.toml', enabled: true, instance_id: worker.instance_id,
        title: worker.title, ui_category: 'browser', source_revision: 'source', desired_revision: 'rev',
        application: { kind: 'applied', instance_id: worker.instance_id },
      }],
    },
  }
}
