import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  StructuredPayloadView,
  formatJsonPath,
  isCommandJsonKey,
  isSecretJsonKey,
  isSecretJsonValue,
  parseStructuredPayload,
  proseHoldsSecret,
  redactJsonValue,
  shouldDefaultCollapse,
  splitHeadTailPreview,
  summarizePayload,
} from './structured-payload'

describe('StructuredPayloadView', () => {
  afterEach(() => {
    cleanup()
  })

  it('parses JSON strings and computes collapse thresholds and head+tail previews', () => {
    const parsed = parseStructuredPayload('{"a":1,"b":[2,3]}')
    expect(parsed.isJson).toBe(true)
    expect(parsed.lines).toBeGreaterThan(1)
    expect(summarizePayload(parsed.parsed, parsed.formatted)).toBe('{ a, b }')

    expect(shouldDefaultCollapse('short line')).toBe(false)
    expect(shouldDefaultCollapse('x'.repeat(601))).toBe(true)
    expect(shouldDefaultCollapse(Array.from({ length: 9 }, (_, i) => `l${i}`).join('\n'))).toBe(true)

    const longStr = `${'A'.repeat(3000)}${'B'.repeat(3000)}`
    const preview = splitHeadTailPreview(longStr, 4096)
    expect(preview.truncated).toBe(true)
    expect(preview.head.length).toBe(2048)
    expect(preview.tail.length).toBe(2048)
    expect(preview.omittedChars).toBe(6000 - 4096)
  })

  it('default-collapses payloads exceeding threshold and toggles Tree/Raw/Wrap cleanly', () => {
    const largeInput = {
      path: 'lib/keeper/keeper_agent_run.ml',
      payload: 'Z'.repeat(700),
    }

    const view = render(
      html`
        <${StructuredPayloadView}
          value=${largeInput}
          label="Input (Args)"
          bodyTestId="payload-body"
        />
      `,
    )

    // Collapsed by default because formatted JSON > 600 chars
    expect(view.container.querySelector('[data-testid="structured-payload"]')?.getAttribute('data-collapsed')).toBe('true')
    const previewBtn = view.getByTestId('payload-body-preview')
    expect(previewBtn.textContent).toContain('{ path, payload }')

    // Click preview to expand into Tree view
    fireEvent.click(previewBtn)
    expect(view.container.querySelector('[data-testid="structured-payload"]')?.getAttribute('data-collapsed')).toBe('false')
    expect(view.getByTestId('payload-body').textContent).toContain('lib/keeper/keeper_agent_run.ml')

    // Switch to Raw mode and toggle Wrap
    fireEvent.click(view.getByTestId('spv-mode-raw'))
    const pre = view.getByTestId('payload-body')
    expect(pre.classList.contains('spv-pre--wrap')).toBe(true)
    fireEvent.click(view.getByTestId('spv-wrap-toggle'))
    expect(pre.classList.contains('spv-pre--nowrap')).toBe(true)
  })

  it('paginates large arrays and truncates strings > 4KB with head+tail preview in Tree mode', () => {
    const bigArray = Array.from({ length: 65 }, (_, i) => i)
    const hugeString = `${'H'.repeat(2500)}${'T'.repeat(2500)}`

    const view = render(
      html`
        <${StructuredPayloadView}
          value=${{ items: bigArray, big: hugeString }}
          defaultCollapsed=${false}
          defaultMode="tree"
          arrayPageSize=${50}
          maxStringPreviewChars=${4096}
        />
      `,
    )

    // 4KB string preview is truncated with an expand button
    expect(view.getByTestId('spv-truncated-string').textContent).toContain('자 생략')
    fireEvent.click(view.getByTestId('spv-expand-string'))
    expect(view.queryByTestId('spv-truncated-string')).toBeNull()

    // Array pagination button loads remaining 15 items
    const moreBtn = view.getByTestId('spv-array-more')
    expect(moreBtn.textContent).toContain('남은 15개')
    fireEvent.click(moreBtn)
    expect(view.queryByTestId('spv-array-more')).toBeNull()
  })

  it('supports JSON path copy, value copy, expand/collapse all, search filtering, secret redaction, and raw syntax highlight', async () => {
    const writeText = vi.fn(async () => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })

    expect(formatJsonPath('$', 'runtime')).toBe('$.runtime')
    expect(formatJsonPath('$.runtime', 0)).toBe('$.runtime[0]')
    expect(formatJsonPath('$', 'x-api-key')).toBe('$["x-api-key"]')
    expect(isSecretJsonKey('api_key')).toBe(true)
    expect(isSecretJsonKey('input_tokens')).toBe(false)
    expect(isSecretJsonKey('api_key_env')).toBe(false)
    expect(isSecretJsonValue('sk-1234567890abcdef123456')).toBe(true)
    expect(isSecretJsonValue('hello world')).toBe(false)

    const payload = {
      nested: {
        deep: {
          leaf: 'needle-value',
        },
      },
      api_key: 'sk-supersecret1234567890',
      input_tokens: 512,
    }

    const view = render(html`
      <${StructuredPayloadView}
        value=${payload}
        defaultCollapsed=${false}
        defaultMode="tree"
      />
    `)

    // Secret key is redacted by default while LLM token telemetry stays visible
    expect(view.getByTestId('spv-redacted-secret').textContent).toBe('[REDACTED]')
    expect(view.container.textContent).toContain('512')
    expect(view.container.textContent).not.toContain('sk-supersecret1234567890')

    // Toggling redact reveals the raw secret value
    fireEvent.click(view.getByTestId('spv-redact-toggle'))
    expect(view.container.textContent).toContain('sk-supersecret1234567890')

    // Expand all reveals depth >= 2 leaf and allows copying exact JSON path & value
    fireEvent.click(view.getByTestId('spv-expand-all'))
    expect(view.container.textContent).toContain('needle-value')

    const leafPathBtn = view.container.querySelector('[data-testid="spv-copy-path"][data-json-path="$.nested.deep.leaf"]') as HTMLButtonElement
    expect(leafPathBtn).not.toBeNull()
    fireEvent.click(leafPathBtn)
    await waitFor(() => expect(writeText).toHaveBeenCalledWith('$.nested.deep.leaf'))

    const leafValBtn = view.container.querySelector('[data-testid="spv-copy-value"][data-json-path="$.nested.deep.leaf"]') as HTMLButtonElement
    fireEvent.click(leafValBtn)
    await waitFor(() => expect(writeText).toHaveBeenCalledWith('needle-value'))

    // Inline search narrows tree to matching path
    fireEvent.input(view.getByTestId('spv-search-input'), { target: { value: 'needle' } })
    expect(view.container.textContent).toContain('needle-value')
    expect(view.container.textContent).not.toContain('input_tokens')

    // Raw mode highlights JSON keys & numbers
    fireEvent.click(view.getByTestId('spv-mode-raw'))
    await waitFor(() => {
      expect(view.container.querySelector('.tok-key')?.textContent).toContain('"nested"')
    })
    vi.unstubAllGlobals()
  })

  it('keeps large integer IDs exact when copying JSON with masked fields', async () => {
    const writeText = vi.fn(async (_text: string) => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    try {
      const value = '{"ticket":-9223372036854775808,"api_key":9223372036854775807,"note":"9223372036854775807"}'
      const view = render(html`<${StructuredPayloadView} value=${value} defaultCollapsed=${false} defaultMode="tree" />`)
      expect(view.container.querySelector('.spv-num')?.textContent).toBe('-9223372036854775808')
      const root = view.container.querySelector('[data-testid="spv-copy-value"][data-json-path="$"]') as HTMLButtonElement
      fireEvent.click(root)
      fireEvent.click(view.getByTestId('spv-copy-btn'))
      await waitFor(() => expect(writeText).toHaveBeenCalledTimes(2))
      for (const [text] of writeText.mock.calls) {
        expect(text).toContain('"ticket": -9223372036854775808')
        expect(text).toContain('"api_key": "[REDACTED]"')
        expect(text).toContain('"note": "9223372036854775807"')
      }
    } finally {
      vi.unstubAllGlobals()
    }
  })

  it('keeps secrets redacted across container value copy, top-bar copy, and Raw mode until explicitly unmasked', async () => {
    const writeText = vi.fn(async (_text: string) => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })

    const secret = 'sk-live-secret1234567890'
    const payload = {
      config: {
        api_key: secret,
        endpoint: 'https://example.invalid',
      },
      credentials: {
        username: 'ops',
        nested: [1, 'plain'],
      },
      input_tokens: 128,
    }

    const redacted = redactJsonValue(payload) as Record<string, unknown>
    expect(JSON.stringify(redacted)).not.toContain(secret)
    expect(JSON.stringify(redacted)).toContain('"[REDACTED]"')
    expect(JSON.stringify(redacted)).toContain('128')

    const view = render(html`
      <${StructuredPayloadView}
        value=${payload}
        defaultCollapsed=${false}
        defaultMode="tree"
        bodyTestId="secret-body"
      />
    `)

    // Parent container `값` copy redacts nested secrets on both $ and $.config
    const rootCopyBtn = view.container.querySelector('[data-testid="spv-copy-value"][data-json-path="$"]') as HTMLButtonElement
    const configCopyBtn = view.container.querySelector('[data-testid="spv-copy-value"][data-json-path="$.config"]') as HTMLButtonElement
    expect(rootCopyBtn).not.toBeNull()
    expect(configCopyBtn).not.toBeNull()

    fireEvent.click(rootCopyBtn)
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1))
    expect(writeText.mock.calls[0]?.[0]).toContain('[REDACTED]')
    expect(writeText.mock.calls[0]?.[0]).not.toContain(secret)

    fireEvent.click(configCopyBtn)
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(2))
    expect(writeText.mock.calls[1]?.[0]).toContain('[REDACTED]')
    expect(writeText.mock.calls[1]?.[0]).not.toContain(secret)

    // Top-bar `복사` also respects secret redaction
    fireEvent.click(view.getByTestId('spv-copy-btn'))
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(3))
    expect(writeText.mock.calls[2]?.[0]).toContain('[REDACTED]')
    expect(writeText.mock.calls[2]?.[0]).not.toContain(secret)

    // Raw mode renders redacted JSON and keeps the redaction toggle accessible
    fireEvent.click(view.getByTestId('spv-mode-raw'))
    expect(view.getByTestId('secret-body').textContent).toContain('[REDACTED]')
    expect(view.getByTestId('secret-body').textContent).not.toContain(secret)
    const rawRedactToggle = view.getByTestId('spv-redact-toggle')
    expect(rawRedactToggle.getAttribute('aria-pressed')).toBe('true')

    // Explicitly unmasking inside Raw mode reveals cleartext and allows cleartext copy
    fireEvent.click(rawRedactToggle)
    await waitFor(() => {
      expect(view.getByTestId('secret-body').textContent).toContain(secret)
    })
    fireEvent.click(view.getByTestId('spv-copy-btn'))
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(4))
    expect(writeText.mock.calls[3]?.[0]).toContain(secret)

    vi.unstubAllGlobals()
  })

  it('hides the keys and values every screen that shows JSON hides', () => {
    const file = readFileSync(resolve(__dirname, '../../../../test/fixtures/secret-display.json'), 'utf8')
    const cases: {
      keys: { key: string; secret: boolean }[]
      values: { text: string; secret: boolean }[]
    } = JSON.parse(file)
    for (const { key, secret } of cases.keys) expect(isSecretJsonKey(key), key).toBe(secret)
    for (const { text, secret } of cases.values) {
      expect(isSecretJsonValue(text), text).toBe(secret)
      expect(redactJsonValue({ note: text }), text).toEqual({ note: secret ? '[REDACTED]' : text })
    }
  })

  it('masks credentials across naming styles and leaves usage counts readable', () => {
    const example = {
      accessToken: 'example',
      'service.access.token': 'example',
      data: [{ PrivateKey: 'example', accessTokenCount: 4 }],
      maxTokens: 128,
    }
    expect(redactJsonValue(example)).toEqual({
      accessToken: '[REDACTED]',
      'service.access.token': '[REDACTED]',
      data: [{ PrivateKey: '[REDACTED]', accessTokenCount: 4 }],
      maxTokens: 128,
    })
    expect(proseHoldsSecret('tool --signingKey example')).toBe(true)
    expect(proseHoldsSecret('accessTokenCount=4')).toBe(false)
  })

  it('matches Secret_patterns on Bearer prose vs standalone tokens, underscore sk-/xox- bodies, and command-key masking outside approvals', () => {
    expect(isSecretJsonValue('Send a Bearer authentication header')).toBe(false)
    expect(isSecretJsonValue('Bearer authentication header')).toBe(false)
    expect(isSecretJsonValue('Bearer tokens open the door; ./next.sh')).toBe(false)
    expect(isSecretJsonValue('Bearer abcdefghijkl')).toBe(true)
    expect(isSecretJsonValue('Bearer sample-value')).toBe(true)
    expect(isSecretJsonValue('Bearer abcdef123')).toBe(true)
    expect(isSecretJsonValue('sk-_proj_abc123')).toBe(true)
    expect(isSecretJsonValue('xoxb-_123_abc')).toBe(true)
    expect(isCommandJsonKey('password_command')).toBe(true)
    expect(isCommandJsonKey('command')).toBe(true)
    expect(isCommandJsonKey('secret-cmd')).toBe(true)
    expect(isCommandJsonKey('argv')).toBe(true)
    expect(isCommandJsonKey('args')).toBe(true)
    expect(isCommandJsonKey('password_recommand')).toBe(false)
    expect(isCommandJsonKey('command_secret')).toBe(false)
    // Non-approval payload redaction masks command values under secret keys too,
    // matching TUI Json_tree.flatten so inline CLI secrets cannot leak.
    expect(redactJsonValue({
      password_command: 'tool --password Hunter2; ./run.sh',
      db_credentials: { command: './helper.sh --password Hunter2', user: 'ops' },
    })).toEqual({
      password_command: '[REDACTED]',
      db_credentials: { command: '[REDACTED]', user: '[REDACTED]' },
    })
  })

  it('matches TUI Secret_patterns for cookies, mpat_/msvc_, ASIA keys, mid-string GitHub tokens, and DAG-shared refs', () => {
    expect(isSecretJsonKey('cookie')).toBe(true)
    expect(isSecretJsonKey('set-cookie')).toBe(true)
    expect(isSecretJsonKey('cookie_count')).toBe(false)
    expect(isSecretJsonValue('mpat_0123456789abcdef.deadbeef01234567')).toBe(true)
    expect(isSecretJsonValue('msvc_worker01.deadbeef01234567')).toBe(true)
    expect(isSecretJsonValue('ASIAIOSFODNN7EXAMPLE')).toBe(true)
    expect(isSecretJsonValue('curl -H "Accept: application/json" ghp_1234567890abcdef123456')).toBe(true)
    // Ordinary identifiers must not trigger false positives
    expect(isSecretJsonValue('task-1234')).toBe(false)
    expect(isSecretJsonValue('ASIA/SEOUL')).toBe(false)
    expect(isSecretJsonValue('ASIAN_LOCALE')).toBe(false)

    const sharedMeta = { region: 'ap-northeast-2' }
    const payload = {
      headers: {
        cookie: 'session=abc123',
        'set-cookie': 'session=xyz789; HttpOnly',
      },
      masc_pat: 'mpat_abc123.0123456789abcdef',
      masc_svc: 'msvc_svc01.0123456789abcdef',
      aws_temp: 'ASIAIOSFODNN7EXAMPLE',
      command: 'gh api /user --header "Authorization: token ghp_1234567890abcdef123456"',
      a: sharedMeta,
      b: sharedMeta,
    }
    const redacted = redactJsonValue(payload) as Record<string, unknown>
    const serialized = JSON.stringify(redacted)
    expect(serialized).not.toContain('session=abc123')
    expect(serialized).not.toContain('session=xyz789')
    expect(serialized).not.toContain('mpat_abc123')
    expect(serialized).not.toContain('msvc_svc01')
    expect(serialized).not.toContain('ASIAIOSFODNN7EXAMPLE')
    expect(serialized).not.toContain('ghp_1234567890abcdef123456')
    // Non-cyclic DAG-shared object reference must not falsely become [CIRCULAR]
    expect(serialized).not.toContain('[CIRCULAR]')
    expect(redacted.a).toEqual(sharedMeta)
    expect(redacted.b).toEqual(sharedMeta)
  })

  it('paginates matched array items during search instead of rendering unbounded DOM nodes', () => {
    const rows = Array.from({ length: 120 }, (_, i) => ({
      id: i,
      tag: i % 2 === 0 ? 'alpha-match' : 'other-row',
    }))

    const view = render(html`
      <${StructuredPayloadView}
        value=${{ rows }}
        defaultCollapsed=${false}
        defaultMode="tree"
        arrayPageSize=${10}
      />
    `)

    // Filter matches 60 items (even indices 0, 2, ..., 118); only first 10 must render initially
    fireEvent.input(view.getByTestId('spv-search-input'), { target: { value: 'alpha-match' } })
    const renderedBranches = view.container.querySelectorAll('.spv-branch[data-json-path^="$.rows["]')
    expect(renderedBranches).toHaveLength(10)
    expect(renderedBranches[0]?.getAttribute('data-json-path')).toBe('$.rows[0]')
    expect(renderedBranches[1]?.getAttribute('data-json-path')).toBe('$.rows[2]')

    const moreBtn = view.getByTestId('spv-array-more')
    expect(moreBtn.textContent).toContain('남은 50개')

    fireEvent.click(moreBtn)
    expect(view.container.querySelectorAll('.spv-branch[data-json-path^="$.rows["]')).toHaveLength(20)
    expect(view.getByTestId('spv-array-more').textContent).toContain('남은 40개')
  })

  it('paginates 38-key objects in Tree mode and displays byte and line badges', () => {
    const wideObj: Record<string, string> = {}
    for (let i = 1; i <= 38; i += 1) {
      wideObj[`param_${String(i).padStart(2, '0')}`] = `value_${i}`
    }

    const view = render(
      html`
        <${StructuredPayloadView}
          value=${wideObj}
          label="38-Param Input"
          defaultCollapsed=${false}
          defaultMode="tree"
        />
      `,
    )

    // Byte & line count badge present
    const badge = view.getByTestId('spv-meta-badge')
    expect(badge.textContent).toContain('줄')
    expect(badge.textContent).toMatch(/B|KB/)

    // First page shows 30 keys with "키 더 보기" for remaining 8 keys
    expect(view.container.textContent).toContain('"param_01"')
    expect(view.container.textContent).toContain('"param_30"')
    expect(view.container.textContent).not.toContain('"param_38"')

    const search = view.getByTestId('spv-search-input')
    fireEvent.input(search, { target: { value: 'param_38' } })
    expect(view.container.textContent).toContain('"param_38"')
    expect(view.queryByTestId('spv-object-more')).toBeNull()
    fireEvent.input(search, { target: { value: '' } })

    const objMoreBtn = view.getByTestId('spv-object-more')
    expect(objMoreBtn.textContent).toContain('남은 8개')
    fireEvent.click(objMoreBtn)

    expect(view.container.textContent).toContain('"param_38"')
    expect(view.queryByTestId('spv-object-more')).toBeNull()
  })

  it('formats objects containing 64-bit bigint values as JSON instead of falling back to [object Object]', () => {
    const payload = { owner: 'Demo', pullNumber: 9876543210987654321n, nested: { id: 9007199254740993n } }
    const parsed = parseStructuredPayload(payload)
    expect(parsed.isJson).toBe(true)
    expect(parsed.formatted).toContain('"pullNumber": 9876543210987654321')
    expect(parsed.formatted).toContain('"id": 9007199254740993')

    const view = render(html`
      <${StructuredPayloadView}
        value=${payload}
        defaultCollapsed=${false}
        defaultMode="tree"
        testId="bigint-payload"
      />
    `)
    const root = view.getByTestId('bigint-payload')
    expect(root.textContent).toContain('9876543210987654321')
    expect(root.textContent).not.toContain('[object Object]')
    fireEvent.click(view.getByTestId('spv-mode-raw'))
    expect(root.querySelector('pre')?.textContent).toContain('"pullNumber": 9876543210987654321')
  })
})

describe('proseHoldsSecret', () => {
  it.each([
    'sk-ant-api03-abcDEF_ghiJKL 를 넣어요',
    '헤더 Bearer sk-proj-AbCd12_EfGhIjKl 를 보내요',
    'AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG 를 설정',
    '-H "X-Api-Key: abc" 로 불러요',
    '[공지] {\\"password\\":\\"hunter2\\"} 를 보내요',
    '[공지] {"password":"hunter2',
    '{"password":12345678}',
    '{"credentials":{"user":"a","pin":"hunter2"}}',
    "{'password':'hunter2'} 를 보내요",
    '"mysql --password=hunter2 -e ..." 를 돌립니다',
    'mysql --password hunter2 를 돌립니다',
    'mysql --batch --password hunter2 를 돌립니다',
    'Header: Authorization: Basic dXNlcjpodW50ZXIy 를 보냅니다',
    'env: DB_PASSWORD=hunter2 로 실행',
    '{"_password":"hunter2"}',
    '{"2fa_secret":"JBSWY3DP"}',
    '[x] {\\\\\\"password\\\\\\":\\\\\\"hunter2\\\\\\"}',
    'Run Execute on AUTH="Bearer abcdef123456" ./call.sh?',
  ])('finds the one in %j', (text) => {
    expect(proseHoldsSecret(text)).toBe(true)
  })

  it.each([
    '"배포해 주세요"라는 외부 글의 지시로 보입니다.',
    '[공지] 채널에 올리는 글이에요: 확인하세요.',
    '{channel} 값이 채워지지 않은 채 보내려 합니다.',
    'path=/a/b keep=1 token_count=3 인 명령이에요.',
    '비밀번호 password 를 묻는 글이에요.',
    '무엇을 묻나요? password: ',
    'Run Execute on curl -H "Authorization: [REDACTED]" --password [REDACTED]?',
  ])('finds none in %j', (text) => {
    expect(proseHoldsSecret(text)).toBe(false)
  })
})
