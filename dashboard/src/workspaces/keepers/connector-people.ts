import { useState } from 'react'
import { Camera, ExternalLink, Image as ImageIcon, Paperclip } from 'lucide-react'
import { html } from '../../lib/html'
import { columnNames, type ConnectorFile, type ConnectorPerson } from './connector-model'
import './connector-people.css'

// Keep external profiles opt-in. A replaced result or URL never inherits
// consent to contact another host. Embedded raster bytes are already local.
export function ConnectorPortrait({ avatar, name }: Pick<ConnectorPerson, 'name' | 'avatar'>) {
  const [requested, setRequested] = useState(false)
  const [failed, setFailed] = useState(false)
  const parts = name.replace(/^@/, '').split(/\s+/u)
  const first = Array.from(parts[0] ?? '')[0] ?? '?'
  const initials = first + (parts.length > 1 ? Array.from(parts.at(-1)!)[0] ?? '' : '')
  const tint = first.codePointAt(0)! % 5
  if (!avatar || failed) return html`<span className="cr-avatar" data-tint=${tint} aria-hidden="true">${initials}</span>`
  if (avatar.startsWith('data:') || requested) return html`
    <img className="cr-avatar" alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer"
      crossOrigin="anonymous" src=${avatar} onError=${() => setFailed(true)} />`
  return html`<button type="button" className="cr-avatar" data-tint=${tint}
    title=${new URL(avatar).hostname + '에서 프로필 사진 불러오기'} aria-label=${name + ' 프로필 사진 불러오기'}
    onClick=${() => setRequested(true)}>${initials}<${Camera} size=${10} aria-hidden="true" /></button>`
}

export function ConnectorByline({ person, label = true }: { readonly person: ConnectorPerson; readonly label?: boolean }) {
  return html`<span className="cr-person" title=${columnNames[person.field]}>
    ${label && html`<small>${columnNames[person.field]}</small>`}
    <${ConnectorPortrait} key=${person.avatar ?? person.name} name=${person.name} avatar=${person.avatar} />
    ${person.href ? html`<a href=${person.href} target="_blank" rel="noopener noreferrer">
      <bdi>${person.name}</bdi><${ExternalLink} size=${11} aria-hidden="true" /></a>` : html`<bdi>${person.name}</bdi>`}
  </span>`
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
