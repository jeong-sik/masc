import { describe, expect, it } from 'vitest'
import { LANE_ADDON_UNCATEGORIZED, laneAddonMenuEntriesFromInspect } from '../../shell/lane-addon-menu'
import { configurationView, decodeLaneAddonConfiguration } from './addon-configuration'

const ctx = 'GET /api/v1/lane-addons'
const dir = '/w/.masc/config/lane-addons'
const exactProtocol = 'world.exact_protocol is missing; this server speaks Exact protocol 1'
const hostProcess = 'host_process execution requires operator configuration; only the operator allows it, with operator_authority = true'

interface WireConfiguration {
  directory: string
  complete: boolean
  issues: Record<string, unknown>[]
  declarations: Record<string, unknown>[]
}

/** The shape a 0.83.26 server answered on 2026-12-03 (#56653), cut to one declaration of each kind. */
function liveShape(): WireConfiguration {
  return {
    directory: dir,
    complete: true,
    issues: [
      { source_path: `${dir}/operator-quiz.toml`, id: 'operator-quiz', message: exactProtocol },
      { source_path: `${dir}/keeper-librarian.toml`, id: 'keeper-librarian', message: 'package "keeper-librarian" is not one this server carries: candle-appraiser, hitl-auto-judge' },
      { source_path: `${dir}/wkbl-pbp.toml`, id: 'wkbl-pbp', message: hostProcess },
    ],
    declarations: [
      { id: 'music-studio', source_path: `${dir}/music-studio.toml`, enabled: true, instance_id: 'i-1',
        application: { kind: 'applied', instance_id: 'i-1' }, source_revision: 'r', desired_revision: 'r', applied_revision: 'r', ui_category: 'voice_media' },
      { id: 'wkbl-pbp', source_path: `${dir}/wkbl-pbp.toml`, enabled: true, instance_id: null,
        application: { kind: 'failed', messages: [hostProcess] }, source_revision: 'r', desired_revision: 'r', applied_revision: null },
    ],
  }
}

describe('decodeLaneAddonConfiguration', () => {
  it('reads a server that has not read the folder, and an omitted field, as no configuration', () => {
    expect(decodeLaneAddonConfiguration(null, ctx)).toBeNull()
    expect(decodeLaneAddonConfiguration(undefined, ctx)).toBeNull()
  })

  it('keeps every issue and declaration of the live shape', () => {
    const configuration = decodeLaneAddonConfiguration(liveShape(), ctx)
    expect(configuration?.issues.map((issue) => issue.id)).toEqual(['operator-quiz', 'keeper-librarian', 'wkbl-pbp'])
    expect(configuration?.declarations.map((d) => d.application)).toEqual([
      { kind: 'applied', instance_id: 'i-1' },
      { kind: 'failed', messages: [hostProcess] },
    ])
  })

  it('keeps the package ui_category that the Add-on menu groups the same cached payload by', () => {
    const configuration = decodeLaneAddonConfiguration(liveShape(), ctx)
    expect(configuration?.declarations.map((d) => d.ui_category)).toEqual(['voice_media', null])
    expect(laneAddonMenuEntriesFromInspect(configuration).map((entry) => entry.uiCategory))
      .toEqual(['voice_media', LANE_ADDON_UNCATEGORIZED])
  })

  it('accepts an issue for a file that named no id', () => {
    const shape = { ...liveShape(), issues: [{ source_path: `${dir}/broken.toml`, id: null, message: 'TOML parse error' }] }
    expect(decodeLaneAddonConfiguration(shape, ctx)?.issues[0]?.id).toBeNull()
  })

  it('refuses an application kind the server does not send', () => {
    const shape = liveShape()
    shape.declarations[0] = { ...shape.declarations[0]!, application: { kind: 'paused', instance_id: 'i-1' } }
    expect(() => decodeLaneAddonConfiguration(shape, ctx)).toThrow(/paused/)
  })

  it('refuses a failed application without its messages', () => {
    const shape = liveShape()
    shape.declarations[1] = { ...shape.declarations[1]!, application: { kind: 'failed' } }
    expect(() => decodeLaneAddonConfiguration(shape, ctx)).toThrow(/messages/)
  })

  it('refuses a configuration that is not an object', () => {
    expect(() => decodeLaneAddonConfiguration('oops', ctx)).toThrow(/configuration/)
  })
})

describe('configurationView', () => {
  it('lists files the pass refused before they became declarations, and does not repeat a failed declaration as one', () => {
    const view = configurationView(decodeLaneAddonConfiguration(liveShape(), ctx)!)
    expect(view.refusedFiles.map((line) => line.id)).toEqual(['operator-quiz', 'keeper-librarian'])
    expect(view.declarations.map((line) => [line.id, line.state, line.reasons])).toEqual([
      ['music-studio', 'applied', []],
      ['wkbl-pbp', 'failed', [hostProcess]],
    ])
  })

  it('adds an issue that names a loaded declaration to that declaration when its sentence is new', () => {
    const shape = liveShape()
    shape.issues.push({ source_path: `${dir}/music-studio.toml`, id: 'music-studio', message: 'retained binding records are unreadable' })
    const view = configurationView(decodeLaneAddonConfiguration(shape, ctx)!)
    expect(view.declarations.find((line) => line.id === 'music-studio')?.reasons).toEqual(['retained binding records are unreadable'])
    expect(view.refusedFiles.some((line) => line.id === 'music-studio')).toBe(false)
  })

  it('lists an issue without an id as a refused file', () => {
    const shape = { ...liveShape(), issues: [{ source_path: `${dir}/broken.toml`, id: null, message: 'TOML parse error' }] }
    const view = configurationView(decodeLaneAddonConfiguration(shape, ctx)!)
    expect(view.refusedFiles).toEqual([{ sourcePath: `${dir}/broken.toml`, id: null, reasons: ['TOML parse error'] }])
  })

  it('counts one refused file when a duplicate declaration also has a load error', () => {
    const sourcePath = `${dir}/broken.toml`
    const shape = { ...liveShape(), issues: [
      { source_path: sourcePath, id: 'duplicate', message: 'duplicate declaration id' },
      { source_path: sourcePath, id: 'duplicate', message: 'package is unavailable' },
      { source_path: `${dir}/other.toml`, id: 'duplicate', message: 'duplicate declaration id' },
    ] }
    const view = configurationView(decodeLaneAddonConfiguration(shape, ctx)!)
    expect(view.refusedFiles.map((file) => file.sourcePath)).toEqual([sourcePath, `${dir}/other.toml`])
    expect(view.refusedFiles[0]?.reasons).toEqual(['duplicate declaration id', 'package is unavailable'])
  })
})
