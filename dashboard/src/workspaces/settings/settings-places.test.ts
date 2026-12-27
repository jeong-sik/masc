import { describe, expect, it } from 'vitest'
import type { ConfigEntity, ConfigFieldSpec } from '../../api/config-schema'
import { SETTINGS_PAGES, type SettingsSectionSpec } from './settings-catalog'
import { SETTINGS_FIELD_NAMES } from './settings-field-names'
import { placeSettings } from './settings-places'

const field = (full_key: string, entity: ConfigEntity | null = null): ConfigFieldSpec => ({
  table: full_key.split('.').slice(0, -1).join('.'), key: full_key.split('.').at(-1)!, full_key,
  env: null, kind: { type: 'string' }, current_value: null, default_value: null, shipped_value: null,
  provenance: 'default', value_state: 'inherited', reload_scope: 'hot_reload', secret: false, writable: true,
  description: '', entity: entity && { entity, title: 'Title' },
})

const category = (id: string, fields: readonly ConfigFieldSpec[]) => ({ id, title: id, field_count: fields.length, fields })

/** Page, section title, whether it starts closed, and its keys, for every section that holds something. */
const placed = (...categories: ReturnType<typeof category>[]) => placeSettings(categories, 'ko')
  .flatMap((page) => page.sections.map((section) => [
    page.id, section.title, section.closed, section.fields.map((entry) => entry.full_key),
  ]))
const titleOf = (pageId: string, sectionId: string) =>
  SETTINGS_PAGES.find(({ id }) => id === pageId)!.sections.find(({ id }) => id === sectionId)!.title.ko

describe('where a setting is listed', () => {
  it('gives each table and key one section', () => {
    const held = SETTINGS_PAGES.flatMap((page) => page.sections.flatMap((section: SettingsSectionSpec) => section.holds))
    expect(held.filter((key, index) => held.indexOf(key) !== index)).toEqual([])
  })

  it('puts a key a section names ahead of the rest of its table', () => {
    expect(placed(category('sandbox_infra', [
      field('sandbox.exec_timeout_sec'), field('sandbox.pids_limit'), field('sandbox.memory'),
    ]))).toEqual([
      ['sandbox', titleOf('sandbox', 'container'), false, ['sandbox.memory', 'sandbox.pids_limit']],
      ['sandbox', '도구와 프로그램', true, ['sandbox.exec_timeout_sec']],
    ])
  })

  it('gives each table the workspace named a section of its own', () => {
    expect(placed(
      category('routing_failover', [field('fusion.enabled'), field('fusion.presets.trio.judge'), field('fusion.presets.duo.judge')]),
      category('sandbox_infra', [field('exec.ssh.endpoints."build box".host', { kind: 'ssh_pool', id: 'build box' })]),
    )).toEqual([
      ['answers', '패널 심의', true, ['fusion.enabled']],
      ['answers', '패널 심의 · trio', true, ['fusion.presets.trio.judge']],
      ['answers', '패널 심의 · duo', true, ['fusion.presets.duo.judge']],
      ['sandbox', `${titleOf('sandbox', 'ssh')} · build box`, true, ['exec.ssh.endpoints."build box".host']],
    ])
  })

  it('leaves the hosts of a Keeper to the settings of that Keeper', () => {
    expect(placed(category('sandbox_infra', [
      field('egress.keepers.alpha.allow', { kind: 'section', id: 'egress' }), field('egress.keepers."a.b".allow', { kind: 'section', id: 'egress' }),
    ]))).toEqual([])
  })

  it('puts a table no section names last on the page of its category', () => {
    expect(placed(category('observability_ops', [
      field('new_table.size', { kind: 'section', id: 'new_table' }), field('wire_capture.max_bytes'),
    ]))).toEqual([
      ['records', '모델과 주고받은 원문', false, ['wire_capture.max_bytes']],
      ['records', 'Title', true, ['new_table.size']],
    ])
    expect(placed(category('a_category_added_later', [field('other.size')]))).toEqual([['server', 'other', true, ['other.size']]])
    // A key above every table, and two tables under one unknown parent, still say which is which.
    expect(placed(category('sandbox_infra', [field('loose'), field('new.first.size', { kind: 'section', id: 'new' }), field('new.second.size', { kind: 'section', id: 'new' })])))
      .toEqual([
        ['sandbox', '그 밖의 값', true, ['loose']],
        ['sandbox', 'Title · first', true, ['new.first.size']],
        ['sandbox', 'Title · second', true, ['new.second.size']],
      ])
  })

  it('leaves out what the Models screen and the connection cards edit', () => {
    expect(placed(
      category('runtime_providers', [
        field('providers.example.endpoint', { kind: 'provider', id: 'example' }),
        field('runtime.default', { kind: 'section', id: 'runtime:default' }),
        field('runtime.assignments.example', { kind: 'section', id: 'runtime:assignments' }),
        field('runtime.orders.example.steps', { kind: 'section', id: 'runtime:default' }),
        field('runtime.exact_output_lanes.example.steps', { kind: 'exact_lane', id: 'example' }),
        field('runtime.addon_exact_lanes.example.steps', { kind: 'addon_lane', id: 'example' }),
      ]),
      category('economy_connectors', [field('slack.enabled'), field('slack.trigger_policy'), field('slack.ack_timeout_sec'), field('imessage.reply_mode')]),
    )).toEqual([['connectors', 'Slack 연결을 확인하고 다시 잇는 시간', true, ['slack.ack_timeout_sec']]])
  })

  it('names a setting in Korean where it has a name, and as the server does elsewhere', () => {
    const labelled = (key: string) => ({ ...field(key), label: 'Server label', description: 'Server words' })
    const words = (lang: 'ko' | 'en', key: string) => placeSettings([category('routing_failover', [labelled(key)])], lang)
      .flatMap((page) => page.fields.map((entry) => [entry.label, entry.description]))
    expect(words('ko', 'autonomous.enabled')).toEqual([[...SETTINGS_FIELD_NAMES['autonomous.enabled']!]])
    expect(words('en', 'autonomous.enabled')).toEqual([['Server label', 'Server words']])
    expect(words('ko', 'fusion.presets.trio.judge')).toEqual([[...SETTINGS_FIELD_NAMES['fusion.presets.*.judge']!]])
    expect(words('ko', 'fusion.added_later')).toEqual([['Server label', 'Server words']])
  })

  it.each(['ko', 'en'] as const)('keeps each approval deadline with its own value, bounds and name in %s', (lang) => {
    const seconds = (key: string, value: number, max: number | null): ConfigFieldSpec => ({
      ...field(key), current_value: value, label: key, description: `Server description of ${key}`,
      kind: { type: 'float', unit: 'seconds', range: { min: 0, min_exclusive: false, max, max_exclusive: false } },
    })
    const times = [seconds('approval.wait_sec', 60, 3600), seconds('approval.late_window_sec', 0, null)]
    const sections = placeSettings([category('turn', times)], lang)
      .flatMap(page => page.sections).filter(section => section.fields.length > 0)
    expect(sections).toHaveLength(1)
    expect(sections[0]!.id).toBe('approval')
    const fields = sections[0]!.fields
    expect(fields).toHaveLength(times.length)
    for (const time of times) {
      const { full_key, current_value, kind } = time
      const [label, description] = lang === 'ko' ? SETTINGS_FIELD_NAMES[full_key]! : [time.label, time.description]
      expect(fields).toContainEqual(expect.objectContaining({ full_key, current_value, kind, label, description }))
    }
  })

  it('gives no two settings one Korean name', () => {
    const names = Object.values(SETTINGS_FIELD_NAMES).map(([name]) => name)
    expect(names.filter((name, index) => names.indexOf(name) !== index)).toEqual([])
  })
})
