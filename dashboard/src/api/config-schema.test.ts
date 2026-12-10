import { afterEach, describe, expect, it, vi } from 'vitest'
import { fetchConfigSchemaApi } from './config-schema'

function schemaWithField(type: string, provenance?: unknown): Response {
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
