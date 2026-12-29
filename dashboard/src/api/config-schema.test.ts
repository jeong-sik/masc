import { afterEach, describe, expect, it, vi } from 'vitest'
import { fetchConfigSchemaApi } from './config-schema'

const OMIT = Symbol('omit')

function schemaWithField(
  type: string,
  provenance?: unknown,
  valueState: unknown = 'written_unshipped',
  extra: Readonly<Record<string, unknown>> = {},
): Response {
  return new Response(JSON.stringify({
    schema_version: 1,
    instance_id: 'i1',
    generated_at_unix: 1,
    data: {
      target: 'keeper:alpha',
      file_exists: true,
      file_sha256: 'sha',
      categories: [{
        id: 'keepers_autonomy',
        title: 'Keepers',
        fields: [{
          table: 'keeper',
          key: 'instructions',
          full_key: 'keeper.instructions',
          type,
          current_value: '',
          ...(provenance === undefined ? {} : { provenance }),
          ...(valueState === OMIT ? {} : { value_state: valueState }),
          ...extra,
          reload_scope: 'next_turn',
          writable: true,
        }],
      }],
    },
  }), { status: 200, headers: { 'Content-Type': 'application/json' } })
}

describe('fetchConfigSchemaApi field kinds', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
  })

  // A field opened in an editor that does not fit its kind can change the
  // value on save, so a kind the dashboard does not know fails the schema.
  it('rejects a schema that names a field kind the dashboard does not know', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('markdown')))
    const res = await fetchConfigSchemaApi('keeper:alpha')
    expect(res.ok).toBe(false)
  })

  it('tells an offline pool from an ordinary SSH endpoint even without a default', async () => {
    const read = async (pools: unknown) => {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('enum', 'default', 'inherited', {
        key: 'remote_endpoint', full_key: 'keeper.remote_endpoint', enum_values: ['lab', 'pool'],
        workspace_pools: pools,
      })))
      return fetchConfigSchemaApi('keeper:alpha')
    }
    const result = await read(['pool'])
    if (!result.ok) throw new Error(result.error.message)
    expect(result.value.categories[0]?.fields[0]?.workspace_pools).toEqual(['pool'])
    expect((await read([false])).ok).toBe(false)
  })

  it('requires an explicit list of proxy runtimes for the Keeper network editor', async () => {
    const read = async (backends: unknown) => {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('enum', 'default', 'inherited', {
        key: 'network_mode', full_key: 'keeper.network_mode', enum_values: ['none', 'inherit', 'policy'],
        policy_backends: backends,
      })))
      return fetchConfigSchemaApi('keeper:alpha')
    }
    for (const invalid of [undefined, null, 'firecracker', [42]]) {
      expect((await read(invalid)).ok).toBe(false)
    }
    const closed = await read([])
    if (!closed.ok) throw new Error(closed.error.message)
    expect(closed.value.categories[0]?.fields[0]?.policy_backends).toEqual([])
  })

  // A range read as open would let the editor offer values the server
  // refuses, so a number without its range fails the schema.
  it('reads a number range the server sends and rejects one it cannot', async () => {
    const read = async (type: string, range: unknown) => {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField(type, undefined, 'written_unshipped', range === OMIT ? {} : { range })))
      return fetchConfigSchemaApi('keeper:alpha')
    }
    const integer = await read('integer', { kind: 'integer', min_inclusive: 1, max_inclusive: null })
    if (!integer.ok) throw new Error(integer.error.message)
    expect(integer.value.categories[0]!.fields[0]!.kind).toEqual({
      type: 'integer', unit: null, range: { min: 1, min_exclusive: false, max: null, max_exclusive: false },
    })
    const float = await read('float', { kind: 'float', min_inclusive: null, min_exclusive: 0, max_inclusive: 2, max_exclusive: null })
    if (!float.ok) throw new Error(float.error.message)
    expect(float.value.categories[0]!.fields[0]!.kind).toEqual({
      type: 'float', unit: null, range: { min: 0, min_exclusive: true, max: 2, max_exclusive: false },
    })
    // A share of a whole, such as the part of the history kept, stays below 1.
    const share = await read('float', { kind: 'float', min_inclusive: 0, min_exclusive: null, max_inclusive: null, max_exclusive: 1 })
    if (!share.ok) throw new Error(share.error.message)
    expect(share.value.categories[0]!.fields[0]!.kind).toEqual({
      type: 'float', unit: null, range: { min: 0, min_exclusive: false, max: 1, max_exclusive: true },
    })
    for (const [type, range] of [
      ['integer', OMIT],
      ['integer', { kind: 'float', min_inclusive: null, min_exclusive: null, max_inclusive: null, max_exclusive: null }],
      ['integer', { kind: 'integer', max_inclusive: null }],
      ['integer', { kind: 'integer', min_inclusive: '1', max_inclusive: null }],
      ['float', { kind: 'float', min_inclusive: 0, min_exclusive: 0, max_inclusive: null, max_exclusive: null }],
      ['float', { kind: 'float', min_inclusive: null, min_exclusive: null, max_inclusive: 1, max_exclusive: 1 }],
      ['float', { kind: 'float', min_inclusive: null, max_inclusive: null, max_exclusive: null }],
      ['float', { kind: 'float', min_inclusive: null, min_exclusive: null, max_inclusive: null }],
    ] as const) {
      expect((await read(type, range)).ok, JSON.stringify([type, range])).toBe(false)
    }
  })

  it('reads a text field as text', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text')))
    const res = await fetchConfigSchemaApi('keeper:alpha')
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.categories[0]!.fields[0]!.kind).toEqual({ type: 'text' })
  })
})

describe('fetchConfigSchemaApi field value state', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
  })

  // The settings screen sorts and hides fields by this state. A field
  // without one cannot be placed, so the schema fails instead of guessing.
  it('rejects a field whose value state is missing or unknown', async () => {
    for (const valueState of [OMIT, null, 'changed']) {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'keeper', valueState)))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      expect(res.ok).toBe(false)
    }
  })

  it('reads each value state the server writes', async () => {
    for (const valueState of ['optional_unset', 'inherited', 'written_as_shipped', 'written_unlike_shipped', 'written_unshipped']) {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'keeper', valueState, { shipped_value: 'shipped' })))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      if (!res.ok) throw new Error(res.error.message)
      expect(res.value.categories[0]!.fields[0]!.value_state).toBe(valueState)
    }
  })
})

describe('fetchConfigSchemaApi shipped value', () => {
  afterEach(() => vi.unstubAllGlobals())

  it('reads the value this build ships, and null where it ships none', async () => {
    const shippedOf = async (valueState: string, extra: Readonly<Record<string, unknown>>) => {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'project', valueState, extra)))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      if (!res.ok) throw new Error(res.error.message)
      return res.value.categories[0]!.fields[0]!.shipped_value
    }
    expect(await shippedOf('written_unlike_shipped', { shipped_value: 'GLM Coding Plan' })).toBe('GLM Coding Plan')
    expect(await shippedOf('written_unshipped', { shipped_value: null })).toBeNull()
    expect(await shippedOf('inherited', {})).toBeNull()
  })

  // The summary shows the shipped value as the value before, so a value
  // written unlike the shipped file without one is refused, not shown empty.
  it('refuses a value written unlike the shipped file without the shipped value', async () => {
    for (const extra of [{}, { shipped_value: null }]) {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'project', 'written_unlike_shipped', extra)))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      expect(res.ok).toBe(false)
    }
  })
})

describe('fetchConfigSchemaApi field environment variable', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
  })

  // The save preview says whether a save changes what the server uses from
  // which side wins, so a variable without its precedence fails the schema.
  it('reads a variable with the side that wins, and no variable as none', async () => {
    for (const precedence of ['env_over_file', 'file_over_env'] as const) {
      vi.stubGlobal('fetch', vi.fn(async () =>
        schemaWithField('text', 'keeper', 'inherited', { env: 'MASC_X', env_precedence: precedence })))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      if (!res.ok) throw new Error(res.error.message)
      expect(res.value.categories[0]!.fields[0]!.env).toEqual({ name: 'MASC_X', precedence })
    }
    vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'keeper', 'inherited')))
    const res = await fetchConfigSchemaApi('keeper:alpha')
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.categories[0]!.fields[0]!.env).toBeNull()
  })

  it('rejects a variable without a known precedence, or a precedence without a variable', async () => {
    for (const env of [{ env: 'MASC_X' }, { env: 'MASC_X', env_precedence: 'env_first' }, { env_precedence: 'env_over_file' }]) {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'keeper', 'inherited', env)))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      expect(res.ok).toBe(false)
    }
  })
})

describe('fetchConfigSchemaApi field entity', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
  })

  it('reads the entity a runtime field belongs to, and none for other fields', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'project', 'inherited', {
      entity: { kind: 'provider', id: 'zai' },
      entity_title: 'Z.AI',
      sub_group: null,
    })))
    const res = await fetchConfigSchemaApi('runtime')
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.categories[0]!.fields[0]!.entity).toEqual({
      entity: { kind: 'provider', id: 'zai' },
      title: 'Z.AI',
    })
    vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'keeper', 'inherited')))
    const none = await fetchConfigSchemaApi('keeper:alpha')
    if (!none.ok) throw new Error(none.error.message)
    expect(none.value.categories[0]!.fields[0]!.entity).toBeNull()
  })

  // Settings leaves out what the Models screen edits by this, so an entity it
  // cannot place fails the schema instead of landing in a catch-all group.
  it('rejects an unknown entity kind or an entity without its title', async () => {
    for (const extra of [
      { entity: { kind: 'custom_bucket', id: 'x' }, entity_title: 'X' },
      { entity: { kind: 'provider' }, entity_title: 'X' },
      { entity: { kind: 'provider', id: 'zai' } },
    ]) {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'project', 'inherited', extra)))
      const res = await fetchConfigSchemaApi('runtime')
      expect(res.ok).toBe(false)
    }
  })
})

describe('fetchConfigSchemaApi field provenance', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
  })

  // A field whose origin the server did not name read as 'default', so a
  // screen told the person it held the default value.
  it('reads a missing or unrecognized provenance as unknown, not default', async () => {
    for (const provenance of [undefined, 'toml']) {
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', provenance)))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      if (!res.ok) throw new Error(res.error.message)
      expect(res.value.categories[0]!.fields[0]!.provenance).toBe('unknown')
    }
  })
})
