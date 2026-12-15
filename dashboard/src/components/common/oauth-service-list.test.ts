// @vitest-environment happy-dom
import { fireEvent, render, within } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { heldUnderAnyAccount, OAuthServiceList } from './oauth-service-list'
import { remoteMcpClients } from './remote-mcp-setup'

describe('remote MCP configuration', () => {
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
    const view = render(html`<${OAuthServiceList} providers=${providers} />`)
    const ui = within(view.container)
    fireEvent.click(ui.getByRole('button', { name: /미연결 서비스/ }))
    const search = ui.getByRole('searchbox', { name: '미연결 서비스 검색' })
    const shown = () => ui.queryAllByRole('group').map(row => row.getAttribute('aria-label'))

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
