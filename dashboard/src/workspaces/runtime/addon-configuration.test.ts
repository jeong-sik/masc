import { describe, expect, it } from 'vitest'
import { LANE_ADDON_UNCATEGORIZED, laneAddonMenuEntries } from '../../shell/lane-addon-menu'
import { configurationView } from './addon-configuration'
import type { LaneAddonConfiguration, LaneAddonConfigurationIssue } from './types'

const dir = '/w/.masc/config/lane-addons'
const exactProtocol = 'world.exact_protocol is missing; this server speaks Exact protocol 1'
const hostProcess = 'host_process execution requires operator configuration; only the operator allows it, with operator_authority = true'

/** The shape a 0.83.26 server answered on 2026-12-03 (#56653), cut to one declaration of each kind. */
function liveShape(): LaneAddonConfiguration {
  return {
    directory: dir,
    complete: true,
    issues: [
      { source_path: `${dir}/operator-quiz.toml`, id: 'operator-quiz', message: exactProtocol },
      { source_path: `${dir}/keeper-librarian.toml`, id: 'keeper-librarian', message: 'package "keeper-librarian" is not one this server carries: candle-appraiser' },
      { source_path: `${dir}/wkbl-pbp.toml`, id: 'wkbl-pbp', message: hostProcess },
    ],
    declarations: [
      { id: 'music-studio', source_path: `${dir}/music-studio.toml`, enabled: true, instance_id: 'i-1',
        application: { kind: 'applied', instance_id: 'i-1' }, source_revision: 'r', desired_revision: 'r', title: null, ui_category: 'voice_media' },
      { id: 'wkbl-pbp', source_path: `${dir}/wkbl-pbp.toml`, enabled: true, instance_id: null,
        application: { kind: 'failed', messages: [hostProcess] }, source_revision: 'r', desired_revision: 'r', title: null, ui_category: null },
    ],
  }
}

function withIssues(issues: readonly LaneAddonConfigurationIssue[]): LaneAddonConfiguration {
  return { ...liveShape(), issues }
}

it('groups the Add-on menu by the package ui_category of the same payload', () => {
  expect(laneAddonMenuEntries(liveShape()).map((entry) => entry.uiCategory))
    .toEqual(['voice_media', LANE_ADDON_UNCATEGORIZED])
})

describe('configurationView', () => {
  it('lists files the pass refused before they became declarations, and does not repeat a failed declaration as one', () => {
    const view = configurationView(liveShape())
    expect(view.refusedFiles.map((line) => line.id)).toEqual(['operator-quiz', 'keeper-librarian'])
    expect(view.declarations.map((line) => [line.id, line.state, line.reasons])).toEqual([
      ['music-studio', 'applied', []],
      ['wkbl-pbp', 'failed', [hostProcess]],
    ])
  })

  it('adds an issue that names a loaded declaration to that declaration when its sentence is new', () => {
    const view = configurationView(withIssues([
      ...liveShape().issues,
      { source_path: `${dir}/music-studio.toml`, id: 'music-studio', message: 'retained binding records are unreadable' },
    ]))
    expect(view.declarations.find((line) => line.id === 'music-studio')?.reasons).toEqual(['retained binding records are unreadable'])
    expect(view.refusedFiles.some((line) => line.id === 'music-studio')).toBe(false)
  })

  it('lists an issue without an id as a refused file', () => {
    const view = configurationView(withIssues([{ source_path: `${dir}/broken.toml`, id: null, message: 'TOML parse error' }]))
    expect(view.refusedFiles).toEqual([{ sourcePath: `${dir}/broken.toml`, id: null, reasons: ['TOML parse error'] }])
  })

  it('counts one refused file when a duplicate declaration also has a load error', () => {
    const sourcePath = `${dir}/broken.toml`
    const view = configurationView(withIssues([
      { source_path: sourcePath, id: 'duplicate', message: 'duplicate declaration id' },
      { source_path: sourcePath, id: 'duplicate', message: 'package is unavailable' },
      { source_path: `${dir}/other.toml`, id: 'duplicate', message: 'duplicate declaration id' },
    ]))
    expect(view.refusedFiles.map((file) => file.sourcePath)).toEqual([sourcePath, `${dir}/other.toml`])
    expect(view.refusedFiles[0]?.reasons).toEqual(['duplicate declaration id', 'package is unavailable'])
  })
})
