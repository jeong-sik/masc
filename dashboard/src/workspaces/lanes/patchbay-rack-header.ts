/** The rack's header: what the patch is and does, then the tools to set it up, edit it and look at it. */

import type { MouseEvent as ReactMouseEvent, ReactNode, Ref } from 'react'
import { html } from '../../lib/html'
import type { ResolvedPatchIdentity } from './lane-identity'
import type { AiCover } from './patchbay-ai-cover'
import type { EditRights } from './patchbay-edit-rights'
import {
  DeleteButtons,
  ModeButton,
  RackViewButtons,
  SaveButton,
  WebhooksButton,
  type SaveButtonProps,
} from './patchbay-header-buttons'
import { patchOwnerLabel, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { LaneHeadMenu, PatchPicker, PatchStatusLine } from './patchbay-patch-bar'
import type { PatchbayPreset } from './patchbay-presets'
import type { RackDraft } from './patchbay-rack-draft'
import {
  AddMenu,
  FilterMenu,
  ModulesMenu,
  PresetMenu,
  WalkthroughMenu,
  type AddMenuProps,
  type ModulesMenuProps,
  type OpenMenu,
} from './patchbay-rack-menus'
import type { RackMoves } from './patchbay-rack-moves'
import type { RackSandbox } from './patchbay-rack-sandbox'
import type { RackMode, RackView } from './patchbay-rack-scope'
import type { PatchStatusParts } from './patchbay-rack-status'
import type { ShelfView } from './patchbay-shelf-view'
import { CopyDraftButton } from './patchbay-unsaved-ask'
import type { WebhookInventory } from './patchbay-webhook-inventory'

export interface PatchStateProps {
  readonly menu: OpenMenu
  readonly desk: RackDraft
  readonly patches: readonly PatchbayPatch[]
  readonly preset: PatchbayPreset | null
  readonly identity: ResolvedPatchIdentity | null
  readonly status: PatchStatusParts | null
  /** What each saved patch is doing, in one line. */
  readonly statusById: ReadonlyMap<string, string>
  readonly rights: EditRights
  readonly isAdmin: boolean
  readonly saving: boolean
  readonly cover: AiCover
  readonly pickerRef: Ref<HTMLSelectElement>
  readonly onSelect: (patchId: string) => void
  /** Null for a reader who may not make a patch here. */
  readonly onNewPatch: (() => void) | null
  readonly draftActions: ReactNode
  readonly onChange: (updater: (prev: PatchbayPatch) => PatchbayPatch) => void
  /** The engine has just recorded a pass on a cable of the patch. */
  readonly observed: boolean
  /** The rack plays a preview of the wiring. */
  readonly previewing: boolean
  /** The patch holds edits that a step to another patch would drop. */
  readonly unsaved: boolean
  /** Offer a copy here when the question about leaving the draft isn't already offering it. */
  readonly offerCopy: boolean
  /** Beside the state only while 보기 holds edits not saved yet. */
  readonly save: SaveButtonProps | null
}

export function PatchState(props: PatchStateProps) {
  const { menu, desk, identity, status, rights, saving, onNewPatch, onChange } = props
  const { draft } = desk
  const owner = patchOwnerLabel(rights.access)
  const lock = rights.unlisted ? '원본 미확인'
    : rights.operatorOnly ? '운영자 전용'
    : rights.access?.editable === false ? (rights.canDelete ? '편집 불가 · 삭제 가능' : '읽기 전용')
    : null
  return html`
    <div className="pb-header-state" role="group" aria-label="상태" data-testid="pb-bar-state">
      <div className="pb-header-line">
        ${draft !== null && identity !== null && html`
          <${LaneHeadMenu}
            menu=${menu}
            patch=${draft}
            identity=${identity}
            status=${status}
            readOnly=${rights.readOnly}
            isAdmin=${props.isAdmin}
            cover=${props.cover}
            onChange=${(fields: Pick<Partial<PatchbayPatch>, 'archetype' | 'cover'>) =>
              onChange((prev) => ({ ...prev, ...fields }))}
          />
        `}
        <${PatchPicker}
          pickerRef=${props.pickerRef}
          patches=${props.patches}
          draft=${draft}
          isNew=${desk.isNew}
          unlisted=${rights.unlisted}
          selectedId=${desk.patchId}
          preset=${props.preset}
          statusById=${props.statusById}
          saving=${saving}
          onSelect=${props.onSelect}
        />
        ${onNewPatch !== null && html`
          <button
            type="button"
            className="pb-btn"
            data-testid="patchbay-new-patch-btn"
            disabled=${saving}
            onClick=${onNewPatch}
          >
            + 새 패치
          </button>
        `}
        ${props.draftActions}
        ${status !== null && html`
          <${PatchStatusLine}
            status=${status}
            locked=${rights.readOnly || saving}
            onTogglePower=${() => onChange((prev) => ({ ...prev, enabled: !prev.enabled }))}
            observed=${props.observed}
            previewing=${props.previewing}
          />
        `}
        ${props.unsaved && html`
          <span className="pb-unsaved-tag" data-testid="patchbay-unsaved-tag" role="status">저장 안 한 변경</span>
        `}
        ${props.save !== null && html`<${SaveButton} ...${props.save} />`}
        ${props.offerCopy && draft !== null && html`<${CopyDraftButton} patch=${draft} />`}
        ${lock !== null && html`<span className="pb-lock-tag" data-testid="patchbay-lock-badge">${lock}</span>`}
      </div>
      ${rights.unlisted && html`<p className="pb-patch-desc" role="status">${rights.blockedReason}</p>`}
      ${owner !== null && html`<p className="pb-patch-desc">${owner}</p>`}
      ${draft !== null && draft.description.trim() !== '' && html`
        <p className="pb-patch-desc" data-testid="patchbay-description">${draft.description}</p>
      `}
    </div>
  `
}

export interface SettingsToolsProps {
  readonly menu: OpenMenu
  /** A patch is on the rack. */
  readonly hasPatch: boolean
  readonly renameLocked: boolean
  readonly onRename: () => void
  readonly snapshot: PatchbaySnapshot | null
  readonly loadError: string | null
  readonly sandbox: RackSandbox
  readonly takenPatchIds: readonly string[]
  readonly canWrite: boolean
  readonly saving: boolean
  readonly moves: RackMoves
  readonly showsToml: boolean
  readonly onToggleToml: () => void
}

export function SettingsTools(props: SettingsToolsProps) {
  const { menu, hasPatch, sandbox, saving, moves } = props
  return html`
    <div className="pb-tool-group" role="group" aria-label="설정" data-testid="pb-group-settings">
      ${hasPatch && html`
        <button
          type="button"
          className="pb-btn pb-btn--quiet"
          data-testid="patchbay-rename-btn"
          disabled=${props.renameLocked}
          title="패치 이름과 설명을 바꿉니다"
          onClick=${props.onRename}
        >
          이름
        </button>
      `}
      <${PresetMenu}
        menu=${menu}
        snapshot=${props.snapshot}
        loadError=${props.loadError}
        presets=${sandbox.presets}
        activePresetId=${sandbox.presetId}
        takenPatchIds=${props.takenPatchIds}
        canWrite=${props.canWrite}
        saving=${saving}
        onOpenTemplate=${moves.openTemplate}
        onTogglePreset=${moves.togglePreset}
      />
      ${hasPatch && html`
        <button
          type="button"
          className="pb-btn pb-btn--quiet"
          data-testid="patchbay-toml-btn"
          aria-pressed=${props.showsToml}
          onClick=${props.onToggleToml}
        >
          TOML
        </button>
      `}
      <${WalkthroughMenu}
        menu=${menu}
        activeId=${sandbox.walkthroughId}
        saving=${saving}
        onStart=${moves.startWalkthrough}
      />
    </div>
  `
}

export interface EditToolsProps {
  readonly menu: OpenMenu
  /** Null if there is no patch or the reader cannot switch to editing. */
  readonly mode: RackMode | null
  readonly inWalkthrough: boolean
  readonly onSwitchMode: (mode: RackMode) => void
  /** Null where nothing can be added. */
  readonly add: Omit<AddMenuProps, 'menu'> | null
  readonly saving: boolean
  /** Null while there is nothing to drop. */
  readonly onRevert: (() => void) | null
  readonly save: SaveButtonProps | null
  readonly confirmsDelete: boolean
  readonly deleteWarning: string | null
  /** Null where the patch cannot be deleted. */
  readonly onDelete: (() => void) | null
  readonly onCancelDelete: () => void
}

export function EditTools(props: EditToolsProps) {
  const { mode, add, saving, onRevert, save, onDelete } = props
  return html`
    <div className="pb-tool-group" role="group" aria-label="편집" data-testid="pb-group-edit">
      ${mode !== null && html`
        <${ModeButton} mode=${mode} inWalkthrough=${props.inWalkthrough} onSwitch=${props.onSwitchMode} />
      `}
      ${add !== null && html`<${AddMenu} menu=${props.menu} ...${add} />`}
      ${onRevert !== null && html`
        <button
          type="button"
          className="pb-btn pb-btn--quiet"
          data-testid="patchbay-revert-btn"
          disabled=${saving}
          title="변경을 버리기 전에 초안을 복사할 수 있습니다"
          onClick=${onRevert}
        >
          변경 버리기
        </button>
      `}
      ${save !== null && html`<${SaveButton} ...${save} />`}
      ${onDelete !== null && html`
        <${DeleteButtons}
          confirming=${props.confirmsDelete}
          warning=${props.deleteWarning}
          saving=${saving}
          onPress=${onDelete}
          onCancel=${props.onCancelDelete}
        />
      `}
    </div>
  `
}

export interface ViewToolsProps {
  readonly menu: OpenMenu
  readonly view: ShelfView
  readonly goalIds: readonly string[]
  readonly goalTitleById: ReadonlyMap<string, string>
  /** Null where no module can be hidden. */
  readonly modules: Omit<ModulesMenuProps, 'menu'> | null
  /** Null while no patch is on the rack. */
  readonly rackView: RackView | null
  readonly onShowView: (view: RackView) => void
  /** Null for a reader who may not manage webhooks here. */
  readonly webhooks: WebhookInventory | null
  readonly fullscreen: boolean
  readonly fullscreenRef: Ref<HTMLButtonElement>
  readonly onToggleFullscreen: () => void
}

export function ViewTools(props: ViewToolsProps) {
  const { menu, modules, rackView, webhooks, fullscreen } = props
  return html`
    <div className="pb-tool-group pb-tool-group--view" role="group" aria-label="보기" data-testid="pb-group-view">
      <${FilterMenu} menu=${menu} view=${props.view} goalIds=${props.goalIds} goalTitleById=${props.goalTitleById} />
      ${modules !== null && html`<${ModulesMenu} menu=${menu} ...${modules} />`}
      ${rackView !== null && html`<${RackViewButtons} view=${rackView} onShow=${props.onShowView} />`}
      ${webhooks !== null && html`<${WebhooksButton} webhooks=${webhooks} />`}
      <button
        type="button"
        className="pb-btn pb-btn--sm pb-btn--quiet pb-fullscreen-btn"
        ref=${props.fullscreenRef}
        data-testid="pb-fullscreen-toggle"
        aria-pressed=${fullscreen}
        title=${fullscreen ? '랙 전체화면을 닫습니다 (Esc)' : '랙만 화면 가득 보입니다 (Esc로 닫습니다)'}
        onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
          e.stopPropagation()
          props.onToggleFullscreen()
        }}
      >
        ${fullscreen ? '전체화면 닫기' : '전체화면'}
      </button>
    </div>
  `
}
