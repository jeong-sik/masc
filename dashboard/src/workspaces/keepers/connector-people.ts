import { createContext, useContext, useMemo, useState, type ReactNode } from 'react'
import { Camera, RotateCcw, ExternalLink, Image as ImageIcon, Paperclip } from 'lucide-react'
import { html } from '../../lib/html'
import { columnNames, type ConnectorFile, type ConnectorItem, type ConnectorPerson, type Dimension } from './connector-model'
import './connector-people.css'

// Grant only the exact URLs in this recorded result. Switching between
// cards, a table and details keeps the selection. A new result starts empty.
interface Photos {
  readonly visible: ReadonlySet<string>
  readonly request: (url: string) => void
}

export const CurrentPhotos = createContext<Photos | null>(null)

export function useResultPhotos(items: readonly ConnectorItem[]) {
  const { urls, hosts } = useMemo(() => {
    const remote = new Set<string>()
    const collectAvatar = (avatar?: string) => {
      if (avatar && !avatar.startsWith('data:')) remote.add(avatar)
    }
    const collect = (person?: ConnectorPerson) => collectAvatar(person?.avatar)
    for (const item of items) {
      collectAvatar(item.portrait)
      item.people?.forEach(collect)
      collect(item.comment?.author)
      item.replies?.forEach(reply => {
        collectAvatar(reply.portrait)
        reply.people?.forEach(collect)
        collect(reply.comment?.author)
        reply.comments?.forEach(comment => collect(comment.author))
      })
      item.comments?.forEach(comment => collect(comment.author))
    }
    const hosts = [...new Set(Array.from(remote, url => new URL(url).hostname))]
    return { urls: remote, hosts }
  }, [items])
  const [choice, setChoice] = useState<{ source: typeof urls; selected: ReadonlySet<string> } | null>(null)
  const visible = choice?.source === urls ? choice.selected : new Set<string>()
  const all = visible.size === urls.size
  const request = (url: string) => {
    if (urls.has(url)) setChoice(previous => ({
      source: urls,
      selected: new Set(previous?.source === urls ? previous.selected : []).add(url),
    }))
  }
  const button = urls.size > 0 && html`
    <span className="cr-photo-actions">
      ${!all && html`<button type="button" className="cr-photo-toggle"
        title=${'이 결과의 프로필 사진을 불러옵니다 · ' + hosts.join(', ')}
        onClick=${() => setChoice({ source: urls, selected: urls })}>
        <${Camera} size=${14} aria-hidden="true" />${visible.size ? '나머지 사진 보기' : '프로필 사진 보기'}
      </button>`}
      ${visible.size > 0 && html`<button type="button" className="cr-photo-toggle"
        onClick=${() => setChoice(null)}>사진 숨기기</button>`}
    </span>`
  return { value: { visible, request }, button }
}

// Keep a failed attempt local to this exact URL. Retrying one person
// never grants permission for another photo or a whole host.
function PortraitImage({ src, children, name, initials, tint }: {
  src: string; children: ReactNode; name: string; initials: string; tint: number
}) {
  const [failed, setFailed] = useState(false)
  if (failed) {
    if (src.startsWith('data:')) return children
    return html`<button type="button" className="cr-avatar" data-tint=${tint}
      aria-label=${name + ' 프로필 사진 다시 불러오기'} title=${new URL(src).hostname + '에서 다시 불러오기'}
      onClick=${() => setFailed(false)}>${initials}<${RotateCcw} size=${11} aria-hidden="true" /></button>`
  }
  return html`<img className="cr-avatar" alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer"
      src=${src} onError=${() => setFailed(true)} />`
}

const segmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter(undefined, { granularity: 'grapheme' }) : null
function initial(part: string) {
  return segmenter?.segment(part)[Symbol.iterator]().next().value?.segment ?? Array.from(part)[0] ?? ''
}

// Embedded raster bytes are already local. Remote photos require a choice.
export function ConnectorPortrait({ avatar, name }: Pick<ConnectorPerson, 'name' | 'avatar'>) {
  const photos = useContext(CurrentPhotos)
  const parts = name.trim().replace(/^@/, '').normalize('NFC').split(/\s+/u)
  const first = initial(parts[0] ?? '') || '?'
  const tail = initial(parts.at(-1) ?? '')
  const initials = first + (parts.length > 1 ? tail : '')
  const tint = (first.codePointAt(0)! + (tail.codePointAt(0) ?? 0)) % 5
  const fallback = html`<span className="cr-avatar" data-tint=${tint} aria-hidden="true">${initials}</span>`
  if (!avatar) return fallback
  if (avatar.startsWith('data:') || photos?.visible.has(avatar)) return html`
    <${PortraitImage} src=${avatar} key=${avatar} name=${name} initials=${initials} tint=${tint}>${fallback}<//>`
  if (!photos) return fallback
  return html`<button type="button" className="cr-avatar" data-tint=${tint}
    title=${new URL(avatar).hostname + '에서 프로필 사진 불러오기'} aria-label=${name + ' 프로필 사진 불러오기'}
    onClick=${() => photos.request(avatar)}>${initials}<${Camera} size=${10} aria-hidden="true" /></button>`
}

export function itemPortrait(item: ConnectorItem) {
  if (item.kind !== 'message' && !item.portrait) return null
  const avatar = item.portrait ?? item.people?.[0]?.avatar
  return html`<${ConnectorPortrait} key=${avatar ?? item.title} avatar=${avatar} name=${item.title} />`
}

export function ConnectorByline({ person, label = true }: { readonly person: ConnectorPerson; readonly label?: boolean }) {
  return html`<span className="cr-person" title=${columnNames[person.field]}>
    ${label && html`<small>${columnNames[person.field]}</small>`}
    <${ConnectorPortrait} key=${person.avatar ?? person.name} name=${person.name} avatar=${person.avatar} />
    ${person.href ? html`<a href=${person.href} target="_blank" rel="noopener noreferrer">
      <bdi>${person.name}</bdi><${ExternalLink} size=${11} aria-hidden="true" /></a>` : html`<bdi>${person.name}</bdi>`}
    ${person.handle && html`<small><bdi>@${person.handle}</bdi></small>`}
  </span>`
}

export function bylines(item: ConnectorItem, field: Dimension, label = false) {
  const people = item.people?.filter(person => person.field === field)
  if (!people?.length) return null
  return people.map((person, i) => html`<${ConnectorByline} key=${field + i} person=${person} label=${label && i === 0} />`)
}

function FilePreview({ file }: { readonly file: ConnectorFile }) {
  const [requested, setRequested] = useState(false)
  const [failed, setFailed] = useState(false)
  const [large, setLarge] = useState(false)
  const src = file.thumbnail
  const visible = src && (src.startsWith('data:') || requested)
  return html`<div className="cr-file" data-large=${large}>
    ${src && !failed && (visible ? html`
      <button className="cr-thumb" type="button" aria-label=${file.name + (large ? ' 작게 보기' : ' 크게 보기')}
        aria-expanded=${large} onClick=${() => setLarge(!large)}>
        <img src=${src} alt=${file.name} decoding="async" loading="lazy" referrerPolicy="no-referrer"
          onError=${() => { setFailed(true); setLarge(false) }} />
      </button>` : html`
      <button className="cr-reveal" type="button" title=${new URL(src).hostname + '에서 불러오기'}
        aria-label=${file.name + ' 이미지 불러오기'} onClick=${() => setRequested(true)}>
        <${ImageIcon} size=${15} aria-hidden="true" />이미지 불러오기
      </button>`)}
    <div className="cr-file-name">
      <${Paperclip} size=${13} aria-hidden="true" />
      ${file.href ? html`<a target="_blank" rel="noopener noreferrer" href=${file.href} title=${file.href}>
        <bdi>${file.name}</bdi><${ExternalLink} size=${12} aria-hidden="true" /></a>` : html`<bdi>${file.name}</bdi>`}
    </div>
    ${failed && html`<small role="status">이미지를 표시할 수 없습니다.</small>`}
  </div>`
}

export function ConnectorFiles({ files }: { readonly files: readonly ConnectorFile[] }) {
  return html`<div className="cr-files">
    ${files.map((file, i) => html`<${FilePreview} key=${i + (file.thumbnail ?? file.href ?? file.name)} file=${file} />`)}
  </div>`
}
