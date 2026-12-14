// @vitest-environment happy-dom
import { fireEvent, render, within } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { OAuthServiceList } from './oauth-service-list'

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
