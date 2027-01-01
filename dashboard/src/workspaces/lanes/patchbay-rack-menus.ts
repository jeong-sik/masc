/** The popover menus of the rack's header: presets, walkthroughs, 추가, 분류 and the shown modules. */

import { useCallback, useState, type MouseEvent as ReactMouseEvent, type ReactNode, type SyntheticEvent } from 'react'
import { PopoverMenu, type PopoverMenuControls, type PopoverMenuProps } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { LaneHeadTile } from './lane-head-tile'
import {
  templateDraftId,
  type PatchbayControlKind,
  type PatchbaySnapshot,
  type PatchbayTemplate,
} from '../../patchbay/patchbay-model'
import type { ModuleListItem } from './patchbay-hidden-modules'
import { PATCHBAY_PRESET_CATEGORIES, type PatchbayPreset } from './patchbay-presets'
import { archetypeBadge, CATEGORY_TABS, templateTile, type OpenPopover } from './patchbay-rack-helpers'
import type { ShelfView } from './patchbay-shelf-view'
import { PATCHBAY_WALKTHROUGH_TRACKS, type WalkthroughTrack } from './patchbay-walkthrough'

type MenuName = NonNullable<OpenPopover>

/** At most one menu of the header is open. */
export interface OpenMenu {
  readonly name: OpenPopover
  readonly onOpenChange: (name: MenuName, open: boolean) => void
}

export interface OpenMenuControl extends OpenMenu {
  /** Stable. */
  readonly close: () => void
}

export function useOpenMenu(): OpenMenuControl {
  const [name, setName] = useState<OpenPopover>(null)
  return {
    name,
    onOpenChange: (menu, open) => setName((prev) => (open ? menu : prev === menu ? null : prev)),
    close: useCallback(() => setName(null), []),
  }
}

type RackMenuProps =
  & Omit<PopoverMenuProps, 'open' | 'onOpenChange' | 'fitViewport' | 'triggerIcon' | 'children'>
  & {
    readonly name: MenuName
    readonly menu: OpenMenu
    readonly children?: (controls: PopoverMenuControls) => ReactNode
  }

/** A press inside a menu is not a press on the rack, which would close it. */
export function RackMenu({ name, menu, children, ...popover }: RackMenuProps) {
  return html`
    <div className="pb-pop-anchor" onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}>
      <${PopoverMenu}
        fitViewport=${true}
        open=${menu.name === name}
        onOpenChange=${(open: boolean) => menu.onOpenChange(name, open)}
        triggerIcon=${name === 'head' ? undefined : html`<${ShellIcon} name="chevron" size=${12} />`}
        ...${popover}
      >
        ${children}
      <//>
    </div>
  `
}

export interface PresetMenuProps {
  readonly menu: OpenMenu
  readonly snapshot: PatchbaySnapshot | null
  readonly loadError: string | null
  readonly presets: readonly PatchbayPreset[]
  readonly activePresetId: string | null
  readonly takenPatchIds: readonly string[]
  readonly canWrite: boolean
  readonly saving: boolean
  readonly onOpenTemplate: (template: PatchbayTemplate) => void
  readonly onTogglePreset: (preset: PatchbayPreset) => void
}

const firstSentence = (text: string) => text.split(/(?<=[.!?。])\s+/, 1)[0]

export function PresetMenu(props: PresetMenuProps) {
  const { snapshot, presets, canWrite, saving, activePresetId } = props
  const serverTemplates = snapshot?.templates ?? []
  const presetIds = new Set(presets.map((preset) => preset.id))
  const otherTemplates = serverTemplates.filter((template) => !presetIds.has(template.templateId))
  return html`
    <${RackMenu}
      name="preset"
      menu=${props.menu}
      triggerClassName="pb-btn"
      triggerDisabled=${saving}
      triggerTestId="pb-preset-menu-btn"
      popoverClassName="pb-popover pb-popover--presets"
      popoverTestId="pb-preset-deck"
      triggerLabel="프리셋"
      ariaLabel="프리셋"
      triggerPressed=${activePresetId !== null && presetIds.has(activePresetId)}
    >
      ${({ close }: PopoverMenuControls) => html`
        ${snapshot === null && html`<p role="status">${props.loadError ?? '서버 템플릿을 불러오는 중입니다.'}</p>`}
        ${snapshot !== null && serverTemplates.length === 0 && html`<p data-testid="pb-presets-empty">이 서버가 제공하는 템플릿이 없습니다.</p>`}
        ${snapshot?.refusedTemplates.map((file) => html`<p key=${file.idOrFile} role="alert">${file.idOrFile}: ${file.detail}</p>`)}
        ${otherTemplates.length > 0 && html`
          <div className="pb-preset-cat" data-testid="pb-template-list">
            <div className="pb-preset-cat-head">서버 템플릿 · 꺼진 초안</div>
            ${otherTemplates.map((template) => html`
              <button
                key=${template.templateId}
                type="button"
                role="menuitem"
                tabIndex=${-1}
                className="pb-pop-item pb-pop-item--preset"
                data-testid=${`pb-template-${template.templateId}`}
                disabled=${!canWrite || saving}
                title=${canWrite ? undefined : '템플릿을 열려면 쓰기 권한이 필요합니다'}
                onClick=${() => { close(); props.onOpenTemplate(template) }}
              >
                ${templateTile({ ...template.patch, id: templateDraftId(template, props.takenPatchIds) }, 'thumb')}
                <span className="pb-pop-preset-copy">
                  <span className="pb-pop-title-row">
                    <span className="pb-pop-title">${template.patch.name || template.templateId}</span>
                    <span className="pb-pop-badge pb-pop-badge--count">${template.patch.cables.length}선</span>
                    ${archetypeBadge(template.patch)}
                  </span>
                  <span className="pb-pop-desc" title=${template.patch.description}>${firstSentence(template.patch.description)}</span>
                </span>
              </button>
            `)}
          </div>
        `}
        ${PATCHBAY_PRESET_CATEGORIES.map((cat) => {
          const items = presets.filter((preset) => preset.category === cat.id)
          if (items.length === 0) return null
          return html`
            <div key=${cat.id} className="pb-preset-cat" data-testid=${`pb-preset-cat-${cat.id}`}>
              <div className="pb-preset-cat-head">${cat.label}</div>
              ${items.map((preset) => html`
                <button
                  key=${preset.id}
                  type="button"
                  role="menuitem"
                  tabIndex=${-1}
                  className="pb-pop-item pb-pop-item--preset"
                  data-testid=${`pb-preset-${preset.id}`}
                  data-selected=${activePresetId === preset.id ? 'true' : 'false'}
                  onClick=${() => { close(); props.onTogglePreset(preset) }}
                >
                  ${templateTile(preset.patch, 'thumb')}
                  <span className="pb-pop-preset-copy">
                    <span className="pb-pop-title-row">
                      <span className="pb-pop-title">${preset.shortLabel}</span>
                      <span className="pb-pop-badge pb-pop-badge--count">${preset.patch.cables.length}선</span>
                      ${archetypeBadge(preset.patch)}
                    </span>
                    <span className="pb-pop-desc">${preset.summary}</span>
                  </span>
                </button>
              `)}
            </div>
          `
        })}
      `}
    <//>
  `
}

export function WalkthroughMenu(props: {
  readonly menu: OpenMenu
  readonly activeId: string | null
  readonly saving: boolean
  readonly onStart: (track: WalkthroughTrack) => void
}) {
  return html`
    <${RackMenu}
      name="walkthrough"
      menu=${props.menu}
      triggerClassName="pb-btn"
      triggerDisabled=${props.saving}
      triggerTestId="pb-walkthrough-menu-btn"
      popoverClassName="pb-popover pb-popover--walkthrough"
      popoverTestId="pb-walkthrough-deck"
      triggerLabel="따라해보기"
      ariaLabel="따라해보기"
      triggerPressed=${props.activeId !== null}
    >
      ${({ close }: PopoverMenuControls) => html`
        <div className="pb-preset-cat-head">연습 중에는 저장되지 않습니다.</div>
        ${PATCHBAY_WALKTHROUGH_TRACKS.map((track) => html`
          <button
            key=${track.id}
            type="button"
            role="menuitem"
            tabIndex=${-1}
            className="pb-pop-item pb-pop-item--preset"
            data-testid=${`pb-walkthrough-${track.id}`}
            data-selected=${props.activeId === track.id ? 'true' : 'false'}
            onClick=${() => { close(); props.onStart(track) }}
          >
            <${LaneHeadTile}
              archetype=${track.archetype}
              seed=${track.id}
              cover=${track.cover}
              size="thumb"
            />
            <span className="pb-pop-preset-copy">
              <span className="pb-pop-title-row">
                <span className="pb-pop-title">${track.title}</span>
                <span className="pb-pop-badge pb-pop-badge--count">${track.durationLabel}</span>
              </span>
              <span className="pb-pop-desc">${track.summary}</span>
            </span>
          </button>
        `)}
      `}
    <//>
  `
}

export interface AddMenuProps {
  readonly menu: OpenMenu
  readonly readOnly: boolean
  /** The walkthrough's current step points at this menu. */
  readonly pointedAt: boolean
  readonly onAddControl: (kind: PatchbayControlKind) => void
  /** Null for a reader who may not write a walk. */
  readonly onAddWalk: (() => void) | null
  /** Null for a reader who may not make a group. */
  readonly onAddGroup: (() => void) | null
  /** A new group's form was put away with typed text in it. */
  readonly holdsGroupDraft: boolean
}

export function AddMenu(props: AddMenuProps) {
  const { readOnly, onAddWalk, onAddGroup } = props
  return html`
    <${RackMenu}
      name="add"
      menu=${props.menu}
      triggerClassName="pb-btn"
      triggerTestId="pb-add-menu-btn"
      popoverClassName="pb-popover"
      popoverTestId="pb-add-menu"
      triggerLabel="추가"
      ariaLabel="추가"
      triggerData=${{ 'data-walkthrough-target': props.pointedAt ? 'true' : undefined }}
    >
      ${({ close }: PopoverMenuControls) => html`
        <button
          type="button"
          role="menuitem"
          tabIndex=${-1}
          className="pb-pop-item"
          data-testid="pb-add-gate"
          disabled=${readOnly}
          onClick=${() => { close(); props.onAddControl('GATE') }}
        >
          <span className="pb-pop-title">통과 조건</span>
          <span className="pb-pop-desc">그룹 대기·승인·목표 단계 확인</span>
        </button>
        <button
          type="button"
          role="menuitem"
          tabIndex=${-1}
          className="pb-pop-item"
          data-testid="pb-add-switch"
          disabled=${readOnly}
          onClick=${() => { close(); props.onAddControl('SWITCH') }}
        >
          <span className="pb-pop-title">판정 분기</span>
          <span className="pb-pop-desc">승인·반려에 따라 경로 분리</span>
        </button>
        ${onAddWalk !== null && html`
          <button
            type="button"
            role="menuitem"
            tabIndex=${-1}
            className="pb-pop-item"
            data-testid="pb-add-walk"
            onClick=${() => { close(); onAddWalk() }}
          >
            <span className="pb-pop-title">walk</span>
            <span className="pb-pop-desc">운영 Keeper를 빌려 정해 둔 도구와 지시문으로 답하기</span>
          </button>
        `}
        ${onAddGroup !== null && html`
          <div className="pb-pop-sep" role="separator"></div>
          <button
            type="button"
            role="menuitem"
            tabIndex=${-1}
            className="pb-pop-item"
            data-testid="pb-add-group"
            onClick=${() => { close(); onAddGroup() }}
          >
            <span className="pb-pop-title">${props.holdsGroupDraft ? '그룹 초안 계속' : '새 그룹'}</span>
          </button>
        `}
      `}
    <//>
  `
}

interface GoalChoices {
  readonly view: ShelfView
  readonly goalIds: readonly string[]
  readonly goalTitleById: ReadonlyMap<string, string>
}

/** The query belongs to the open menu. Only the chosen goal filters the patch. */
function GoalFilter({ view, goalIds, goalTitleById, close }: GoalChoices & PopoverMenuControls) {
  const [query, setQuery] = useState('')
  const focused = view.focusedGoalId
  const missing = focused !== null && !goalIds.includes(focused)
  function showAll() {
    view.focusGoal(null)
    setQuery('')
    // Clearing the last selection removes this section. Give focus back to the trigger.
    if (goalIds.length === 0) close()
  }
  const term = query.trim().normalize().toLowerCase()
  const matches = term === '' ? goalIds : goalIds.filter(id =>
    [id, goalTitleById.get(id)].some(text => text?.normalize().toLowerCase().includes(term)))
  return html`
    <div className="pb-pop-section pb-goal-filter">
      <div className="pb-goal-filter-head">
        <span className="pb-bar-label">목표별 집중</span>
        <button type="button" className="pb-seg-item" aria-pressed=${focused === null}
          onClick=${showAll}>모든 목표</button>
      </div>
      ${missing && html`<span className="pb-pop-desc" role="status">
        선택한 목표 <bdi>${focused}</bdi>가 현재 목록에 없습니다. 모든 목표를 누르면 해제됩니다.
      </span>`}
      ${goalIds.length > 0 && html`
        <input className="pb-quiet-input" type="search" aria-label="목표 이름 또는 ID 검색"
          placeholder="목표 이름 또는 ID 검색" value=${query}
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
        <div className="pb-goal-options" role="group" aria-label="목표 선택">
          ${matches.length === 0 && html`<p className="pb-pop-desc" role="status">일치하는 목표가 없습니다.</p>`}
          ${matches.map(id => {
            const name = goalTitleById.get(id) || id
            const selected = focused === id
            return html`
              <button key=${id} type="button" className="pb-pop-item" data-testid=${`pb-goal-chip-${id}`}
                aria-pressed=${selected} data-selected=${selected} title=${id} onClick=${() => view.toggleGoal(id)}>
                <span className="pb-pop-check-mark" aria-hidden="true">${selected ? '✓' : ''}</span>
                <span>${name}
                  ${name !== id && term && id.normalize().toLowerCase().includes(term)
                    ? html`<small className="pb-pop-desc">${id}</small>` : null}
                </span>
              </button>
            `
          })}
        </div>
      `}
    </div>
  `
}

export function FilterMenu(props: GoalChoices & { readonly menu: OpenMenu }) {
  const { view, goalIds, goalTitleById } = props
  const activeCount = (view.category !== 'all' ? 1 : 0) + (view.focusedGoalId !== null ? 1 : 0)
  const label = activeCount > 0 ? `분류 (${activeCount})` : '분류'
  return html`
    <${RackMenu}
      name="filter"
      menu=${props.menu}
      triggerClassName="pb-btn pb-btn--quiet"
      triggerTestId="pb-filter-menu-btn"
      popoverClassName="pb-popover pb-popover--wide pb-popover--filter"
      triggerLabel=${label}
      ariaLabel=${label}
      role="dialog"
      align="right"
      triggerPressed=${activeCount > 0}
    >
      ${({ close }: PopoverMenuControls) => html`
        <div className="pb-pop-section">
          <span className="pb-bar-label">모듈 분류</span>
          <div className="pb-pop-chips">
            ${CATEGORY_TABS.map((tab) => html`
              <button
                key=${tab.id}
                type="button"
                className="pb-seg-item"
                data-testid=${`pb-cat-${tab.id}`}
                aria-pressed=${view.category === tab.id}
                onClick=${() => view.setCategory(tab.id)}
              >
                ${tab.label}
              </button>
            `)}
          </div>
        </div>
        ${(goalIds.length > 0 || view.focusedGoalId !== null) && html`
          <${GoalFilter} view=${view} goalIds=${goalIds} goalTitleById=${goalTitleById} close=${close} />
        `}
      `}
    <//>
  `
}

export interface ModulesMenuProps {
  readonly menu: OpenMenu
  readonly items: readonly ModuleListItem[]
  readonly hidden: ReadonlySet<string>
  /** How many modules of the patch are hidden. */
  readonly hiddenCount: number
  readonly onSetHidden: (moduleKey: string, hidden: boolean) => void
  readonly onShowAll: () => void
}

export function ModulesMenu(props: ModulesMenuProps) {
  const { items, hidden, hiddenCount } = props
  const label = hiddenCount > 0 ? `모듈 (숨김 ${hiddenCount})` : '모듈'
  return html`
    <${RackMenu}
      name="modules"
      menu=${props.menu}
      triggerClassName="pb-btn pb-btn--quiet"
      triggerTestId="pb-modules-menu-btn"
      popoverClassName="pb-popover pb-popover--wide pb-popover--modules"
      popoverTestId="pb-modules-menu"
      triggerLabel=${label}
      ariaLabel=${label}
      triggerTitle="이 패치에서 표시할 모듈을 선택합니다. 이 브라우저에만 저장됩니다."
      align="right"
      triggerPressed=${hiddenCount > 0}
    >
      ${({ close }: PopoverMenuControls) => html`
        <span className="pb-bar-label">표시할 모듈</span>
        ${items.map((item) => {
          const shown = !hidden.has(item.key)
          return html`
            <button
              key=${item.key}
              type="button"
              role="menuitemcheckbox"
              tabIndex=${-1}
              className="pb-pop-item pb-pop-item--check"
              data-testid=${`pb-module-toggle-${item.key}`}
              aria-checked=${shown}
              title=${item.label}
              onClick=${() => props.onSetHidden(item.key, shown)}
            >
              <span className="pb-pop-check-mark" aria-hidden="true">${shown ? '✓' : ''}</span>
              <span className="pb-pop-title">${item.label}</span>
            </button>
          `
        })}
        ${hiddenCount > 0 && html`
          <div className="pb-pop-sep" role="separator"></div>
          <button
            type="button"
            role="menuitem"
            tabIndex=${-1}
            className="pb-pop-item"
            data-testid="pb-modules-show-all"
            onClick=${() => { close(); props.onShowAll() }}
          >
            <span className="pb-pop-title">모두 보이기</span>
          </button>
        `}
      `}
    <//>
  `
}
