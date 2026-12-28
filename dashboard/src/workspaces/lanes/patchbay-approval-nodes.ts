import type { MouseEventHandler, ReactNode } from 'react'
import { html } from '../../lib/html'
import { ShellIcon, type ShellIconName } from '../../shell/icons'
import './patchbay-approval-route.css'

interface NodeProps {
  readonly title: string
  readonly value: ReactNode
  readonly icon: ShellIconName
  readonly action:
    | { readonly href: string }
    | { readonly click: MouseEventHandler<HTMLButtonElement>; readonly controls?: string; readonly expanded?: boolean }
}

/** Reference nodes cannot arm a jack. Buttons inspect a node in place and
 *  links open the resource it uses, with the normal unsaved-work guard. */
export function ApprovalNode({ title, value, icon, action }: NodeProps) {
  const content = html`
    <span className="pb-node-title"><${ShellIcon} name=${icon} size=${14} />${title}</span>
    <span className="pb-node-value">${value}</span>
  `
  return 'href' in action
    ? html`<a className="pb-approval-node" href=${action.href}>${content}<span aria-hidden="true">↗</span></a>`
    : html`<button type="button" className="pb-approval-node" onClick=${action.click}
        aria-expanded=${action.expanded} aria-controls=${action.controls}>${content}</button>`
}

/** A prompt supplies a judge, never the other way around. */
export function ApprovalEdge({ input = false }: { readonly input?: boolean }) {
  return html`<span className="pb-node-edge" data-input=${input} aria-hidden="true"></span>`
}
