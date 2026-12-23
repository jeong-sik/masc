import { describe, expect, it } from 'vitest'
import { parse } from 'smol-toml'
import { clientsNeedingAccountLimit, missingLimits, readRoles, RoleError, writeRoles } from './addon-role-toml'

const allowed = ['edit', 'edit_peer', 'edit_third']
const old = `[runtime]
default = "main"
[runtime.addon_exact_lanes."a.b".edit] # review
slots = [
  "a.x",
  "b.]#", # remain in the same list
] # keep this
thinking = true
max_output_tokens = 32768

[runtime.addon_exact_lanes.ab.edit]
slots = ["unrelated"]
[providers.eligible]
protocol = "acp"
driver = "antigravity"
[providers.other]
driver = "other"
`
const edit = { output: 'edit', primary: 'edit', slots: ['new.route'] }
const peer = { ...edit, output: 'edit_peer', slots: ['peer.a', 'peer.b'] }

describe('installed add-on route edits', () => {
  it('changes only the chosen installation and inherits the output reserve for a new voter', () => {
    expect(readRoles(old, 'a.b', allowed).get('edit')?.slots).toEqual(['a.x', 'b.]#'])
    const next = writeRoles(old, 'a.b', allowed, [edit, peer])
    const rows = readRoles(next, 'a.b', allowed)
    expect(rows.get('edit_peer')).toMatchObject({ budget: 32768, slots: peer.slots })
    expect(rows.get('edit')?.slots).toEqual(['new.route'])
    expect(readRoles(next, 'ab', allowed)).toEqual(readRoles(old, 'ab', allowed))
    expect(next).toContain(' # keep this\nthinking = true')
    expect(next).toContain('# remain in the same list')
    expect(next).not.toContain('b.]#')
    expect(next.match(/# remain/g)).toHaveLength(1)
    expect(writeRoles(next, 'a.b', allowed, [edit, peer])).toBe(next)
  })
  it('can make the first assignment and preserve existing line endings', () => {
    const newFile = writeRoles('[runtime]\r\n', 'plain', allowed, [edit])
    expect(newFile).toContain('[runtime.addon_exact_lanes.plain.edit]\r\nslots =')
    expect(parse(newFile)).toEqual({ runtime: { addon_exact_lanes: { plain: { edit: { slots: edit.slots } } } } })
    expect(readRoles(writeRoles(old.replaceAll('\n', '\r\n'), 'a.b', allowed, [edit]), 'a.b', allowed).get('edit')?.slots).toEqual(edit.slots)
  })
  it('rejects a fake table inside a multiline string, quoted inline tables and disabled routes', () => {
    for (const source of [
      `[runtime]\ncontent = """\n[runtime.addon_exact_lanes.atlas.edit]\nslots = ["old"]\n"""\n[runtime.addon_exact_lanes.atlas.edit]\nslots=["true"]`,
      '[runtime.addon_exact_lanes.atlas]\nedit = { slots = ["a.x"] }',
      '[runtime.addon_exact_lanes.atlas.edit]\nenabled = false\nslots = []',
    ]) expect(() => writeRoles(source, 'atlas', allowed, [edit])).toThrow()
  })
  it('uses the account limit without modifying any other client', () => {
    const text = old + '\n[peer.a]\n# untouched\n[peer.b]\nmax-concurrent = 3\n'
    const slot = { id: 'peer.a', provider_id: 'peer', model_table_id: 'a', binding_table_key: 'a', exact_slot_kind: 'cli' }
    const limits = missingLimits(text, [slot, { ...slot, id: 'peer.b', binding_table_key: 'b' }])
    expect(limits).toEqual([{ provider: 'peer', binding: 'a', limit: 3, id: 'peer.a' }])
    const next = writeRoles(text, 'a.b', allowed, [peer], limits)
    expect(next).toContain('[peer.a]\nmax-concurrent = 3\n# untouched\n[peer.b]\nmax-concurrent = 3')
    expect(() => writeRoles(text, 'a.b', allowed, [edit], limits)).toThrow()
    // Ownership is resolved from structured provider_id + binding_table_key, not an id prefix.
    const opaqueCatalog = [{ ...slot, id: 'opaque-slot-id' }, { ...slot, id: 'peer.b', binding_table_key: 'b' }]
    expect(missingLimits(text, [opaqueCatalog[0]!], opaqueCatalog)).toEqual([
      { provider: 'peer', binding: 'a', limit: 3, id: 'opaque-slot-id' },
    ])
    expect(() => missingLimits(text, [{ ...slot, provider_id: '' }])).toThrow()
    expect(() => missingLimits(text, [{ ...slot, provider_id: 'unknown' }])).toThrow(RoleError)
    const withoutLimit = text.replace('max-concurrent = 3', '')
    expect(clientsNeedingAccountLimit(withoutLimit, [slot])).toEqual(new Set([slot.id]))
    expect(() => missingLimits(withoutLimit, [slot])).toThrow(RoleError)
    expect(() => missingLimits(withoutLimit, [slot])).toThrow('peer 계정의 동시 실행 한도')
    const catalog = [slot, { ...slot, id: 'peer.b', binding_table_key: 'b' }, { ...slot, id: 'peer.c', binding_table_key: 'c' }]
    const conflict = text + '[peer.c]\nmax-concurrent = 5\n'
    expect(clientsNeedingAccountLimit(conflict, catalog)).toEqual(new Set([slot.id]))
    expect(() => missingLimits(conflict, [slot], catalog)).toThrow()
    // A row the server did not materialize cannot supply a limit, even if it looks enabled.
    expect(clientsNeedingAccountLimit(text, [slot])).toEqual(new Set([slot.id]))
    expect(missingLimits(conflict, [slot], catalog.slice(0, 2))[0]?.limit).toBe(3)
    const disabled = text.replace('[peer.b]', '[peer.b]\nenabled = false')
    expect(clientsNeedingAccountLimit(disabled, catalog.slice(0, 2))).toContain(slot.id)
    expect(() => missingLimits(disabled, [slot], catalog)).toThrow()
    expect(missingLimits(disabled + '[peer.c]\nmax-concurrent = 2\n', [slot], catalog)[0]?.limit).toBe(2)
  })
  it('adds capacity without losing an existing effort list or its comments', () => {
    const current = old + '\n[peer.a]\nefforts = ["high", "max"] # reviewed levels\n[peer.b]\nmax-concurrent = 3\n'
    const clients = ['a-high', 'a-max'].map(model => ({ id: 'peer.' + model,
      provider_id: 'peer', model_table_id: model, binding_table_key: 'a', exact_slot_kind: 'cli' }))
    const change = { ...peer, slots: clients.map(client => client.id) }
    const limits = missingLimits(current, clients, [...clients, { ...clients[0]!, id: 'peer.b', binding_table_key: 'b' }])
    expect(limits).toHaveLength(1)
    const next = writeRoles(current, 'a.b', allowed, [change], limits)
    expect(parse(next).peer).toEqual({ a: { efforts: ['high', 'max'], 'max-concurrent': 3 }, b: { 'max-concurrent': 3 } })
    expect(next).toContain('efforts = ["high", "max"] # reviewed levels')
    expect(clientsNeedingAccountLimit(next, clients).size).toBe(0)
    expect(missingLimits(next, clients)).toEqual([])
    expect(readRoles(next, 'a.b', allowed).get('edit_peer')?.slots).toEqual(change.slots)
  })

  it('never edits a same-named table for a client with no explicit binding', () => {
    const text = old + '\n[peer.a]\n'
    const client = { id: 'peer.a', provider_id: 'peer', model_table_id: 'a', exact_slot_kind: 'cli' }
    for (const slot of [client, { ...client, binding_table_key: null }]) {
      expect(clientsNeedingAccountLimit(text, [slot])).toEqual(new Set(['peer.a']))
      expect(() => missingLimits(text, [slot])).toThrow()
    }
  })

  it('inherits the declared account limit for explicit, expanded and order-generated clients', () => {
    const text = old + `
[providers.peer]
protocol = "claude-code"
max-concurrent = 4 # shared account
[peer.a]
[peer.b]
efforts = ["high", "max"]
`
    const slot = { id: 'peer.a', provider_id: 'peer', model_table_id: 'a', binding_table_key: 'a', exact_slot_kind: 'cli' }
    const clients = [
      slot,
      { ...slot, id: 'peer.b-high', model_table_id: 'b-high', binding_table_key: 'b' },
      { ...slot, id: 'peer.made-by-step', model_table_id: 'made-by-step', binding_table_key: null },
    ]
    const limits = missingLimits(text, clients)
    expect(limits).toEqual([])
    expect(writeRoles(text, 'a.b', allowed, [peer], limits).startsWith(text)).toBe(true)
    const staleLimit = { provider: 'peer', binding: 'a', limit: 1, id: 'peer.a' }
    expect(() => writeRoles(text, 'a.b', allowed, [peer], [staleLimit])).toThrow()
    expect(() => missingLimits(text.replace('[peer.a]', '[peer.a]\nmax-concurrent = 1'), [slot])).toThrow()
  })
  it('never converts an order into a slot list, including an inherited default', () => {
    const steps = 'steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]'
    for (const route of [steps, '', 'slots = []']) {
      const text = `[runtime]
default = "expert"
[runtime.orders.expert]
${steps}
[runtime.addon_exact_lanes.atlas.edit]
max_output_tokens = 32768
${route}
`
      const admitted = new Map([['edit', ['licensed.claude-opus-5-6-high']]])
      const role = readRoles(text, 'atlas', allowed, admitted).get('edit')
      expect(role?.slots).toEqual(admitted.get('edit'))
      expect(() => writeRoles(text, 'atlas', allowed, [edit])).toThrow()
    }
  })
  it('never creates undeclared or duplicate seats and never includes raw source in an error', () => {
    expect(() => writeRoles(old, 'a.b', ['edit'], [peer])).toThrow()
    expect(() => writeRoles(old, 'a.b', allowed, [edit, edit])).toThrow()
    expect(() => writeRoles(old, 'a.b', allowed, [{ ...edit, slots: [] }])).toThrow()
    expect(() => readRoles('secret = THIS_IS_PRIVATE', 'a.b', allowed)).toThrow(/부분 변경/)
  })
})
