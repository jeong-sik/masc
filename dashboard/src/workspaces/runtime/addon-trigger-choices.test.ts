import { describe, expect, it } from 'vitest'
import { WEBHOOK_PROTOCOLS, WEBHOOK_PROTOCOL_INFO, WEBHOOK_QUICK_PRESETS } from './addon-webhooks'
import { filterWizardTriggers, WIZARD_TRIGGER_CHOICES } from './addon-trigger-choices'

describe('the triggers that a person can pick', () => {
  it('keeps wizard choices and presets aligned with each registered protocol and its directions', () => {
    const choices = filterWizardTriggers('', 'http_webhook')
    expect(choices.filter(choice => !choice.example).map(choice => choice.defaultProtocol).sort()).toEqual([...WEBHOOK_PROTOCOLS].sort())
    for (const preset of WEBHOOK_QUICK_PRESETS) {
      const info = WEBHOOK_PROTOCOL_INFO[preset.protocol]
      expect(preset.direction === 'inbound' ? info.inboundSupported : info.outboundSupported).toBe(true)
      expect(preset.defaultPort).toBe(preset.direction === 'inbound' ? info.suggestedInboundPort : info.suggestedOutboundPort)
    }
    for (const [name, protocol] of [['Resend', 'standard_v1'], ['Svix', 'standard_v1'], ['Sentry', 'hmac_sha256_v1'],
      ['Vercel', 'vercel_v1'], ['X-Vercel-Signature', 'vercel_v1'], ['Sentry-Hook-Signature', 'hmac_sha256_v1']] as const) {
      expect(filterWizardTriggers(name, 'http_webhook').map(item => item.defaultProtocol)).toEqual([protocol])
    }
    expect(filterWizardTriggers('Vercel', 'popular')[0]).toMatchObject({
      defaultDirection: 'inbound', bidirectional: false, defaultPort: 'vercel_event',
    })
    expect(filterWizardTriggers('discord', 'http_webhook')[0]).toMatchObject({
      defaultDirection: 'outbound', bidirectional: false,
    })
    // Search from the default tab also finds less common non-HTTP sources.
    const mqttHits = filterWizardTriggers('mqtt', 'popular')
    expect(mqttHits.map((c) => c.id)).toContain('sig-mqtt')
    const midiHits = filterWizardTriggers('건반 midi', 'popular')
    expect(midiHits.map((c) => c.id)).toContain('sig-midi')
    const procHits = filterWizardTriggers('dune 프로세스', 'popular')
    expect(procHits.map((c) => c.id)).toContain('sig-process_watch')
    expect(filterWizardTriggers('깃헙', 'http_webhook').map((c) => c.id)).toEqual(['wh-github'])
  })

  it('finds the Apps Script sender by what a person wants to send', () => {
    for (const query of ['캘린더', '메일', '단축어']) {
      expect(filterWizardTriggers(query, 'popular').map((c) => c.id)).toContain('wh-apps-script')
    }
    const choice = WIZARD_TRIGGER_CHOICES.find((c) => c.id === 'wh-apps-script')!
    expect(choice.defaultProtocol).toBe('bearer_v1')
    expect(choice.example).toBe('apps_script')
    const calendar = filterWizardTriggers('캘린더', 'popular').find(c => c.id === 'wh-google-calendar')
    expect(calendar).toMatchObject({ defaultProtocol: 'bearer_v1', defaultDirection: 'inbound',
      defaultPort: 'calendar_event', example: 'google_calendar' })
    expect(filterWizardTriggers('메일', 'popular').map(c => c.id)).not.toContain('wh-google-calendar')
  })

  it('finds the Google Forms sender by what a person wants to receive', () => {
    for (const query of ['신청서', '구글 폼', '설문', '접수']) {
      expect(filterWizardTriggers(query, 'popular').map((c) => c.id)).toContain('wh-google-forms')
    }
  })
})
