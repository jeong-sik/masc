// @vitest-environment happy-dom
import { act, fireEvent, render, within } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { parseRemoteMcp } from '../../../dev/remote-mcp'
import { html } from '../../lib/html'
import { heldUnderAnyAccount, OAuthServiceList } from './oauth-service-list'
import { remoteMcpClients } from './remote-mcp-setup'

describe('remote MCP configuration', () => {
  it('rejects ambiguous copy targets and non-literal arguments before bundling', () => {
    const entry = `[[clients]]
id = "example"
label = "Example"
help = "Add {provider}"
format = "command"
`
    const valid = entry + 'argv = ["sample", "add", "{provider}", "{url}"]\n'
    expect(parseRemoteMcp(valid).clients[0].format).toBe('command')
    expect(() => parseRemoteMcp(valid + valid)).toThrow()
    expect(() => parseRemoteMcp(valid + 'client_name = "example"')).toThrow()
    for (const args of [
      ['sample', '{provider}'],
      ['sample', '{provider}', '{url}', '{url}'],
      ['{provider}', '{url}'],
      ['sample', '--url={url}', '{provider}'],
      ['sample', 'bad;arg', '{provider}', '{url}'],
    ]) {
      expect(() => parseRemoteMcp(entry + 'argv = ' + JSON.stringify(args))).toThrow()
    }
  })

  it('produces client-specific configurations from one public endpoint', () => {
    const url = 'https://mcp.figma.com/mcp'
    const entries = remoteMcpClients('figma', url)
    const setting = (id: string) => entries.find(entry => entry.id === id)!.value
    expect(setting('claude')).toBe(`claude mcp add --transport http figma ${url}`)
    expect(setting('codex')).toBe(`codex mcp add figma --url ${url}`)
    expect(JSON.parse(setting('cursor'))).toEqual({ mcpServers: { figma: { url } } })
    expect(JSON.parse(setting('vscode'))).toEqual({ servers: { figma: { type: 'http', url } } })
    expect(setting('url')).toBe(url)
  })

  it('accepts public catalog links and rejects unsafe or incomplete pairs', () => {
    const config = (link: string) => `
      [[clients]]
      id = "url"
      label = "URL"
      format = "url"
      help = "Copy address"
      [catalogs.example]
      notice = "Requires approval"
      guide_url = "https://example.org/guide"
      ${link}
    `
    const link = 'https://example.org/request?type=client&source=guide'
    expect(parseRemoteMcp(config(`request_url = "${link}"`)).catalogs?.example?.request_url).toBe(link)
    expect(() => parseRemoteMcp(config(''))).toThrow()
    for (const url of [
      'javascript:alert(1)', '/path', 'http://example.org', 'https://user@example.org',
      'https:example.org/guide', 'https:/example.org/guide', 'https:///example.org/guide',
    ]) {
      expect(() => parseRemoteMcp(config(`request_url = "${url}"`))).toThrow()
    }
  })

  it('keeps a delayed copy result with the client that requested it', async () => {
    let finishCopy!: () => void
    const pending = new Promise<void>(resolve => { finishCopy = resolve })
    const writeText = vi.fn().mockReturnValueOnce(pending).mockResolvedValue(undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    try {
      const url = 'https://mcp.figma.com/mcp'
      const service = { provider: 'figma', provider_label: 'Figma', mcp_url: url }
      const view = render(html`<${OAuthServiceList} providers=${[service]} preferredProvider="figma"
        renderActions=${() => html`<button>연결</button>`} />`)
      const ui = within(view.container)
      const details = view.container.querySelector('details')!
      act(() => {
        details.open = true
        fireEvent(details, new Event('toggle'))
      })
      fireEvent.change(ui.getByRole('combobox'), { target: { value: 'claude' } })
      fireEvent.click(ui.getByRole('button', { name: 'Figma Claude Code 설정 복사' }))
      expect(writeText).toHaveBeenCalledWith(`claude mcp add --transport http figma ${url}`)
      fireEvent.change(ui.getByRole('combobox'), { target: { value: 'codex' } })
      await act(async () => {
        finishCopy()
        await pending
      })
      expect(ui.getByRole('status').textContent).toBe('')
      await act(async () => {
        fireEvent.click(ui.getByRole('button', { name: 'Figma Codex 설정 복사' }))
      })
      expect(writeText).toHaveBeenLastCalledWith(`codex mcp add figma --url ${url}`)
      expect(ui.getByRole('status').textContent).toBe('복사했습니다.')
    } finally {
      vi.unstubAllGlobals()
    }
  })

  it('does not render credentials, shell expressions, invalid origins or flags', () => {
    for (const url of ['https://user@host/mcp', 'https://host/?key=private', 'https://host/#frag',
      'https://host/mcp\narg', 'https://host/mcp;other', 'http://host/mcp', 'https://host:99999']) {
      expect(remoteMcpClients('demo', url)).toEqual([])
    }
    for (const id of ['--help', 'a b', 'a\nb', 'a;other']) {
      expect(remoteMcpClients(id, 'https://host/mcp')).toEqual([])
    }
  })
})

const providers = [
  { provider: 'googlecalendar', provider_label: 'Google Calendar', keywords: ['구글', '캘린더', '일정'] },
  { provider: 'gmail', provider_label: 'Gmail', keywords: ['구글', '메일'] },
  { provider: 'linear', provider_label: 'Linear' },
]

describe('OAuthServiceList search', () => {
  it('finds a service when every typed word matches its name or one of its keywords', () => {
    const view = render(html`<${OAuthServiceList} providers=${providers} renderActions=${() => html`<button>연결</button>`} />`)
    const ui = within(view.container)
    fireEvent.click(ui.getByRole('button', { name: /서비스 추가/ }))
    const search = ui.getByRole('searchbox', { name: '추가할 서비스 검색' })
    const shown = () => within(ui.getByRole('list', { name: '추가할 서비스' })).queryAllByRole('button')
      .map(choice => choice.querySelector('.ap-service-name')?.textContent)

    fireEvent.input(search, { target: { value: '구글 캘린더' } })
    expect(shown()).toEqual(['Google Calendar'])

    fireEvent.input(search, { target: { value: '구글' } })
    expect(shown()).toEqual(['Google Calendar', 'Gmail'])

    fireEvent.input(search, { target: { value: 'google calendar' } })
    expect(shown()).toEqual(['Google Calendar'])

    fireEvent.input(search, { target: { value: '구글 linear' } })
    expect(shown()).toEqual([])
  })
})

describe('OAuthServiceList for a reader who cannot connect', () => {
  it('opens a connected service and offers none to add', () => {
    const connected = { provider: 'github', provider_label: 'GitHub', attached: true, tools: ['gh_pr_view'] }
    const view = render(html`<${OAuthServiceList} providers=${[...providers, connected]} />`)
    const ui = within(view.container)
    expect(ui.queryByRole('button', { name: /서비스 추가/ })).toBeNull()
    expect(within(ui.getByRole('group', { name: 'GitHub' })).getByText('gh_pr_view')).toBeTruthy()
  })
})

describe('OAuthServiceList accounts', () => {
  it('counts a service held under another account alone as held', () => {
    expect(heldUnderAnyAccount({ provider: 'slack', attached: false, accounts: [{ account: 'work' }] })).toBe(true)
    expect(heldUnderAnyAccount({ provider: 'slack', attached: false, accounts: [] })).toBe(false)
  })

  it('warns on a row when one of its accounts does not read, where no chip shows it', () => {
    const view = render(html`<${OAuthServiceList} providers=${[{
      provider: 'slack',
      provider_label: 'Slack',
      attached: true,
      tools: ['a'],
      accounts: [{ account: 'default' }, { account: 'work', problem: 'catalog unreadable' }],
    }]} />`)
    expect(within(view.container).getByRole('group', { name: 'Slack' }).textContent).toContain('⚠ 계정 확인 필요')
  })
})
