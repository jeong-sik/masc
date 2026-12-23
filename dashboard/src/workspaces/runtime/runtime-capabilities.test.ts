import { describe, expect, it } from 'vitest'
import { resolveRuntimeMediaCapabilities, type RuntimeResolution } from './types'
import { UNVERIFIED } from './runtime-standing.test-fixture'

describe('Runtime derived Vision / Image Gen capabilities', () => {
  it('reads a runtime from either name of a capability', () => {
    const runtime = (capabilities: RuntimeResolution['capabilities']): RuntimeResolution => ({
      id: 'provider.model',
      provider: 'Provider',
      provider_id: 'provider',
      model: 'model',
      model_table_id: 'model',
      effective_max_context: 128000,
      max_context_source: 'capability',
      max_output_tokens: null,
      is_local: false,
      is_default: false,
      quota_rest: null,
      account_fact_noted_at: null,
      standing: UNVERIFIED,
      last_success: null,
      capabilities,
    })
    expect(resolveRuntimeMediaCapabilities(runtime({ supports_image_input: true, supports_image_output: true })))
      .toEqual({ visionInput: true, imageOutput: true })
    expect(resolveRuntimeMediaCapabilities(runtime({ vision_input: true, image_output: false })))
      .toEqual({ visionInput: true, imageOutput: false })
  })
})
