/** The plain buttons of the rack's header: save, delete, 보기 and 편집, the three views and the webhook drawer. */

import { Webhook } from 'lucide-react'
import { useRef, type KeyboardEvent as ReactKeyboardEvent, type MouseEvent as ReactMouseEvent } from 'react'
import { canRestoreFocus } from '../../lib/focus-scope'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import type { RackMode, RackView } from './patchbay-rack-scope'
import type { WebhookInventory } from './patchbay-webhook-inventory'

export interface SaveButtonProps {
  readonly dirty: boolean
  readonly saving: boolean
  readonly disabled: boolean
  /** Why this patch is not saved here. */
  readonly note: string | undefined
  readonly onSave: (event: ReactMouseEvent<HTMLButtonElement>) => void
}

export function SaveButton(props: SaveButtonProps & { readonly inspector?: { readonly scopeId: string } }) {
  const { dirty, saving, inspector } = props
  return html`
    <button
      type="button"
      className=${`pb-btn ${dirty ? 'pb-btn--primary' : ''}`}
      data-testid=${inspector ? 'pb-cable-save-patch' : 'patchbay-save-btn'}
      aria-busy=${saving}
      aria-describedby=${inspector?.scopeId}
      disabled=${props.disabled}
      title=${props.note}
      onClick=${props.onSave}
    >
      ${saving ? '저장 중…' : inspector ? '패치 저장' : dirty ? '저장 *' : '저장'}
    </button>
  `
}

export function DeleteButtons(props: {
  /** The next press deletes the patch. */
  readonly confirming: boolean
  /** What else stops when the patch goes, read before the second press. Null when nothing does. */
  readonly warning: string | null
  readonly saving: boolean
  readonly onPress: () => void
  readonly onCancel: () => void
}) {
  const { confirming, warning } = props
  const deleteBtnRef = useRef<HTMLButtonElement>(null)
  const cancelBtnRef = useRef<HTMLButtonElement>(null)
  const cancelConfirm = () => {
    if (props.saving) return
    const shouldRestore = canRestoreFocus(cancelBtnRef.current) || canRestoreFocus(deleteBtnRef.current)
    props.onCancel()
    if (shouldRestore) deleteBtnRef.current?.focus()
  }
  const handleDeleteKeyDown = (event: ReactKeyboardEvent<HTMLButtonElement>) => {
    if (confirming && isDismissEscape(event)) {
      event.preventDefault()
      event.stopPropagation()
      if (!props.saving) cancelConfirm()
      return
    }
    preventRepeatedEnter(event)
  }
  const handleCancelKeyDown = (event: ReactKeyboardEvent<HTMLButtonElement>) => {
    if (!confirming || !isDismissEscape(event)) return
    event.preventDefault()
    event.stopPropagation()
    if (!props.saving) cancelConfirm()
  }
  return html`
    <button
      ref=${deleteBtnRef}
      type="button"
      className=${`pb-btn ${confirming ? 'pb-btn--danger-solid' : 'pb-btn--danger pb-btn--quiet'}`}
      data-testid="patchbay-delete-btn"
      data-confirm=${confirming ? 'true' : 'false'}
      aria-busy=${props.saving && confirming}
      disabled=${props.saving}
      onClick=${props.onPress}
      onKeyDown=${handleDeleteKeyDown}
    >
      ${confirming ? '삭제 확인' : '삭제'}
    </button>
    ${confirming && html`
      <button
        ref=${cancelBtnRef}
        type="button"
        className="pb-btn pb-btn--quiet"
        data-testid="patchbay-delete-cancel"
        disabled=${props.saving}
        onClick=${cancelConfirm}
        onKeyDown=${handleCancelKeyDown}
      >
        취소
      </button>
    `}
    ${confirming && warning !== null && html`
      <p className="pb-alert pb-delete-warning" role="alert" data-testid="patchbay-delete-warning">${warning}</p>
    `}
  `
}

export function ModeButton(props: {
  readonly mode: RackMode
  readonly inWalkthrough: boolean
  readonly onSwitch: (mode: RackMode) => void
}) {
  const { mode, inWalkthrough } = props
  const viewing = mode === 'view'
  return html`
    <button
      type="button"
      className="pb-btn"
      data-testid="pb-mode-toggle"
      data-mode=${mode}
      disabled=${inWalkthrough}
      title=${inWalkthrough
        ? '따라해보기는 편집에서 진행합니다'
        : viewing
          ? '잭을 잇거나 케이블 설정을 바꿉니다'
          : '이 패치가 쓰는 모듈만 봅니다'}
      onClick=${() => props.onSwitch(viewing ? 'edit' : 'view')}
    >
      ${viewing ? '편집 시작' : '보기로 돌아가기'}
    </button>
  `
}

const RACK_VIEWS: readonly { readonly view: RackView; readonly label: string; readonly title: string }[] = [
  { view: 'shelf', label: '선반', title: '모듈 선반에서 잭을 잇습니다' },
  { view: 'stage', label: '신호 단', title: '신호가 지나는 순서대로 모듈을 한 장씩 봅니다' },
  { view: 'diagram', label: '그림', title: '같은 단을 상자와 화살표로 그린 흐름도로 봅니다' },
]

export function RackViewButtons({ view, onShow }: {
  readonly view: RackView
  readonly onShow: (view: RackView) => void
}) {
  return html`
    <div className="pb-seg-group" role="group" aria-label="랙 보기" data-testid="pb-view-toggle">
      ${RACK_VIEWS.map((item) => html`
        <button
          key=${item.view}
          type="button"
          className="pb-seg-item"
          data-testid=${`pb-view-${item.view}`}
          aria-pressed=${view === item.view}
          title=${item.title}
          onClick=${() => onShow(item.view)}
        >
          ${item.label}
        </button>
      `)}
    </div>
  `
}

export function WebhooksButton({ webhooks }: { readonly webhooks: WebhookInventory }) {
  const { counts, drawer } = webhooks
  return html`
    <button
      type="button"
      className="pb-btn pb-btn--sm pb-btn--quiet pb-webhooks-btn"
      data-testid="pb-webhooks-btn"
      aria-expanded=${drawer.open}
      title="Patchbay 안에서 모든 Webhook 수신·발신 연결과 서명 키를 관리합니다"
      onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
        e.stopPropagation()
        if (drawer.open) webhooks.closeDrawer()
        else webhooks.openDrawer(undefined, 'wizard')
      }}
    >
      <${Webhook} size=${14} aria-hidden="true" />
      <span>트리거 · Webhook</span>
      ${counts.bindings > 0 && html`
        <span
          className="pb-wh-btn-count"
          data-tone=${counts.unready > 0 ? 'err' : 'ok'}
        >${counts.bindings}</span>
      `}
    </button>
  `
}
