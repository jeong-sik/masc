import { describe, expect, it } from 'vitest'
import { parseRuntimeResolvedResponse } from '../../api/schemas/runtime-resolved'
import { resolveRuntimeMediaCapabilities, type RuntimeResolution } from './types'
import { UNVERIFIED } from './runtime-standing.test-fixture'

describe('Runtime derived Vision / Image Gen capabilities', () => {
  it('parses derived capabilities and optional [runtime.media] from /api/v1/runtime/resolved', () => {
    const parsed = parseRuntimeResolvedResponse({
      config_path: '/cfg/runtime.toml',
      default_route: 'coding',
      default_runtime: {
        id: 'openai.gpt-4o',
        provider: 'OpenAI',
        provider_id: 'openai',
        model: 'gpt-4o',
        model_table_id: 'gpt-4o',
        effective_max_context: 128000,
        max_context_source: 'capability',
        max_output_tokens: 16384,
        is_local: false,
        is_default: true,
        quota_rest: null,
        account_fact_noted_at: null,
        standing: UNVERIFIED,
        last_success: null,
        capabilities: { supports_image_input: true, supports_image_output: true },
      },
      runtimes: [
        {
          id: 'openai.gpt-4o',
          provider: 'OpenAI',
          provider_id: 'openai',
          model: 'gpt-4o',
          model_table_id: 'gpt-4o',
          effective_max_context: 128000,
          max_context_source: 'capability',
          max_output_tokens: 16384,
          is_local: false,
          is_default: true,
          quota_rest: null,
          account_fact_noted_at: null,
          standing: UNVERIFIED,
          last_success: null,
          capabilities: { supports_image_input: true, supports_image_output: true },
        },
        {
          id: 'anthropic.sonnet',
          provider: 'Anthropic',
          provider_id: 'anthropic',
          model: 'claude-sonnet-4',
          model_table_id: 'claude-sonnet-4',
          effective_max_context: 200000,
          max_context_source: 'capability',
          max_output_tokens: 8192,
          is_local: false,
          is_default: false,
          quota_rest: null,
          account_fact_noted_at: null,
          standing: UNVERIFIED,
          last_success: null,
          capabilities: { vision_input: true, image_output: false },
        },
      ],
      lanes: [{ id: 'coding', declared: true, runtime_ids: ['anthropic.sonnet', 'openai.gpt-4o'] }],
      exact_lanes: { state: 'read', lanes: [] }, assignments: [],
      media: { vision_reader: null, image_generator: 'openai.gpt-4o' },
    })

    expect(parsed.media).toEqual({ vision_reader: null, image_generator: 'openai.gpt-4o' })
    const map = new Map<string, RuntimeResolution>(parsed.runtimes.map((r) => [r.id, r]))
    expect(resolveRuntimeMediaCapabilities(map.get('openai.gpt-4o'))).toEqual({ visionInput: true, imageOutput: true })
    expect(resolveRuntimeMediaCapabilities(map.get('anthropic.sonnet'))).toEqual({ visionInput: true, imageOutput: false })
  })
})
