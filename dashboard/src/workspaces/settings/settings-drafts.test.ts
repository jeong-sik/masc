import { beforeEach, describe, expect, it } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { forgetSettingsDrafts, settingsDrafts, updateSettingsDrafts } from './settings-drafts'

function leavePage(): boolean {
  const event = new Event('beforeunload', { cancelable: true })
  window.dispatchEvent(event)
  return event.defaultPrevented
}

const LOG_LEVEL = { op: 'set_string', table: 'server', key: 'log_level', value: 'debug' } as const

describe('settings drafts', () => {
  beforeEach(() => {
    bumpSessionEpoch()
  })

  it('keeps each target its own edits and warns on leaving while one is held', () => {
    updateSettingsDrafts('runtime', (prev) => ({ ...prev, 'server.log_level': LOG_LEVEL }))

    expect(settingsDrafts('runtime')).toEqual({ 'server.log_level': LOG_LEVEL })
    expect(settingsDrafts('keeper:vin')).toEqual({})
    expect(leavePage()).toBe(true)
  })

  it('stops warning once the last edit is gone', () => {
    updateSettingsDrafts('runtime', (prev) => ({ ...prev, 'server.log_level': LOG_LEVEL }))
    updateSettingsDrafts('runtime', (prev) => {
      const next = { ...prev }
      delete next['server.log_level']
      return next
    })
    expect(leavePage()).toBe(false)

    updateSettingsDrafts('keeper:vin', (prev) => ({ ...prev, 'server.log_level': LOG_LEVEL }))
    forgetSettingsDrafts('keeper:vin')
    expect(leavePage()).toBe(false)
  })

  it('drops every edit when the session changes', () => {
    updateSettingsDrafts('runtime', (prev) => ({ ...prev, 'server.log_level': LOG_LEVEL }))
    bumpSessionEpoch()

    expect(settingsDrafts('runtime')).toEqual({})
    expect(leavePage()).toBe(false)
  })

  it('gives the same empty value while a target holds nothing, so a render can compare it', () => {
    expect(settingsDrafts('runtime')).toBe(settingsDrafts('keeper:vin'))
  })
})
