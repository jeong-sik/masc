import { createContext, useContext, useMemo, useState } from 'react'
import { Camera, ExternalLink, Image as ImageIcon, Paperclip } from 'lucide-react'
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
  const urls = useMemo(() => {
    const remote = new Set<string>()
    const collect = (person?: ConnectorPerson) => {
      const avatar = person?.avatar
      if (avatar && !avatar.startsWith('data:')) remote.add(avatar)
    }
    for (const item of items) {
      item.people?.forEach(collect)
      item.comments?.forEach(comment => collect(comment.author))
    }
    return remote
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
  const hosts = [...new Set(Array.from(urls, url => new URL(url).hostname))]
  const button = urls.size > 0 && html`
    <button type="button" className="cr-photo-toggle" aria-pressed=${all}
      title=${all ? '외부 사진을 숨깁니다' : '이 결과의 프로필 사진을 불러옵니다 · ' + hosts.join(', ')}
      onClick=${() => setChoice(all ? null : { source: urls, selected: urls })}>
      <${Camera} size=${14} aria-hidden="true" />${all ? '사진 숨기기' : '프로필 사진 보기'}
    </button>`
  return { value: { visible, request }, button }
}

// Embedded raster bytes are already local. Remote photos require a choice.
export function ConnectorPortrait({ avatar, name }: Pick<ConnectorPerson, 'name' | 'avatar'>) {
  const photos = useContext(CurrentPhotos)
  const [failed, setFailed] = useState(false)
  const parts = name.replace(/^@/, '').split(/\s+/u)
  const first = Array.from(parts[0] ?? '')[0] ?? '?'
  const initials = first + (parts.length > 1 ? Array.from(parts.at(-1)!)[0] ?? '' : '')
  const tint = first.codePointAt(0)! % 5
  if (!avatar || failed) return html`<span className="cr-avatar" data-tint=${tint} aria-hidden="true">${initials}</span>`
  if (avatar.startsWith('data:') || photos?.visible.has(avatar)) return html`
    <img className="cr-avatar" alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer"
      crossOrigin="anonymous" src=${avatar} onError=${() => setFailed(true)} />`
  return html`<button type="button" className="cr-avatar" data-tint=${tint}
    title=${new URL(avatar).hostname + '에서 프로필 사진 불러오기'} aria-label=${name + ' 프로필 사진 불러오기'}
    onClick=${() => photos?.request(avatar)}>${initials}<${Camera} size=${10} aria-hidden="true" /></button>`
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
          crossOrigin="anonymous" onError=${() => { setFailed(true); setLarge(false) }} />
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
