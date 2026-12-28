import { activeWorkspaceId, workspaceTargets } from '../../core/auth'
import { html } from '../../lib/html'

const loopback = new Set(['127.0.0.1', 'localhost', '[::1]'])
const unsafe = /[\p{Cc}\p{Cf}\\?#]/u

/** Reject ambiguous authority, credentials and hidden delimiters before the URL parser normalizes them. */
export function pageAddress(raw: string): URL | null {
  if (/\s/u.test(raw) || unsafe.test(raw)) return null
  try {
    if (unsafe.test(decodeURIComponent(raw))) return null
    const url = new URL(raw)
    if (url.protocol !== 'https:' && !(url.protocol === 'http:' && url.hostname === '127.0.0.1')) return null
    if (url.username || url.password || url.search || url.hash || !url.hostname) return null
    const authority = /^https?:\/\/([^/]+)/iu.exec(raw)?.[1]?.toLowerCase()
    const defaultPort = url.protocol === 'https:' ? '443' : '80'
    if (authority !== url.host && authority !== `${url.hostname}:${defaultPort}`) return null
    return url
  } catch {
    return null
  }
}

/** A loopback address belongs to the machine running the browser. A workspace proxy may lead elsewhere. */
export function pageHref(url: URL, dashboard: string, direct: boolean): string | null {
  if (url.protocol === 'https:' && !loopback.has(url.hostname)) return url.href
  if (!direct || !loopback.has(dashboard)) return null
  return url.protocol === 'https:' || (url.protocol === 'http:' && url.hostname === '127.0.0.1') ? url.href : null
}

export interface AddonPageReading {
  readonly label: string
  readonly address: string
}

export function AddonPage({ label, address, current, shortcut = false }: AddonPageReading & {
  readonly current: boolean
  readonly shortcut?: boolean
}) {
  const url = pageAddress(address)
  if (!url) return shortcut ? null : html`<span>페이지 주소를 확인할 수 없습니다.</span>`
  const workspace = workspaceTargets.value.find(item => item.id === activeWorkspaceId.value)
  const direct = workspace !== undefined && !workspace.baseUrl
  const href = current ? pageHref(url, window.location.hostname, direct) : null
  const text = html`<bdi>${address}</bdi>`
  if (!href) return shortcut ? null : text
  return html`<a className=${shortcut ? 'btn-primary la-page-link' : undefined}
    href=${href} target="_blank" rel="noopener noreferrer" aria-label=${`${label} · ${address}`}>
    ${shortcut ? html`<bdi>${label}</bdi><small><bdi>${url.host}</bdi></small>` : text}
    <span aria-hidden="true">↗</span>
  </a>`
}
