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
      vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'keeper', valueState)))
      const res = await fetchConfigSchemaApi('keeper:alpha')
      if (!res.ok) throw new Error(res.error.message)
      expect(res.value.categories[0]!.fields[0]!.value_state).toBe(valueState)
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
      entity: { kind: 'binding', provider: 'zai', model: 'glm-5-low', model_table: 'glm-5' },
      entity_title: 'Z.AI',
      sub_group: null,
    })))
    const res = await fetchConfigSchemaApi('runtime')
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.categories[0]!.fields[0]!.entity).toEqual({
      entity: { kind: 'binding', provider: 'zai', model: 'glm-5-low', model_table: 'glm-5' },
      title: 'Z.AI',
    })
    vi.stubGlobal('fetch', vi.fn(async () => schemaWithField('text', 'keeper', 'inherited')))
    const none = await fetchConfigSchemaApi('keeper:alpha')
    if (!none.ok) throw new Error(none.error.message)
    expect(none.value.categories[0]!.fields[0]!.entity).toBeNull()
  })

  // A screen groups models and providers by this, so an entity it cannot
  // place fails the schema instead of landing in a catch-all group.
  it('rejects an unknown entity kind or an entity without its title', async () => {
    for (const extra of [
      { entity: { kind: 'custom_bucket', id: 'x' }, entity_title: 'X' },
      { entity: { kind: 'model' }, entity_title: 'X' },
      { entity: { kind: 'model', id: 'glm-5' } },
      { entity: { kind: 'binding', provider: 'zai', model: 'glm-5' }, entity_title: 'Z.AI' },
      { entity: { kind: 'binding', provider: 'zai', model: 'glm-5', model_table: '' }, entity_title: 'Z.AI' },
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
