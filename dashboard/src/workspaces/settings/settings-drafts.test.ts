import { beforeEach, describe, expect, it } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { forgetStagedEdits, stagedEdits, updateStagedEdits, type StagedEdit } from './settings-drafts'

function leavePage(): boolean {
  const event = new Event('beforeunload', { cancelable: true })
  window.dispatchEvent(event)
  return event.defaultPrevented
}

const LOG_LEVEL: StagedEdit = {
  draft: { op: 'set_string', table: 'server', key: 'log_level', full_key: 'server.log_level', value: 'debug' },
  from: 'info',
}

describe('unsaved settings', () => {
  beforeEach(() => {
    bumpSessionEpoch()
  })

  it('keeps an edit and warns on leaving while one is held', () => {
    updateStagedEdits((prev) => ({ ...prev, 'server.log_level': LOG_LEVEL }))
    expect(stagedEdits()).toEqual({ 'server.log_level': LOG_LEVEL })
    expect(leavePage()).toBe(true)

    updateStagedEdits(() => ({}))
    expect(leavePage()).toBe(false)

    updateStagedEdits((prev) => ({ ...prev, 'server.log_level': LOG_LEVEL }))
    forgetStagedEdits()
    expect(leavePage()).toBe(false)
  })

  it('drops every edit when the session changes', () => {
    updateStagedEdits((prev) => ({ ...prev, 'server.log_level': LOG_LEVEL }))
    bumpSessionEpoch()
    expect(stagedEdits()).toEqual({})
    expect(leavePage()).toBe(false)
  })
})
