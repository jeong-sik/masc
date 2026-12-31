/**
 * Infra > Disk: what the storage cleanup last did inside each Keeper's
 * sandbox. A Keeper to look at opens the list: a step that failed or left
 * something behind, a declaration it could not read, an attempt that has not
 * returned.
 */

import { useState } from 'react'
import { KeeperBadge } from '../../components/keeper-badge'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { settingsSectionTitle } from '../settings/settings-catalog'
import { formatBinaryBytes } from './host-storage-card'
import { Ago } from './repos-sections'
import type { KeeperCleanup } from './sandboxes-model'
import { WordText } from './sandboxes-tables'
import type { Word } from './sandboxes-words'

type CleanupPass = NonNullable<KeeperCleanup['pass']>
type CleanupResult = KeeperCleanup['results'][number]

function stepText(step: CleanupResult['step']): string {
  switch (step) {
    case 'GUEST_BUILDS': return '게스트 빌드 결과'
    case 'REMOTE_WORKSPACE': return '원격 작업 폴더'
    default: return step
  }
}

function freeSpaceText(result: CleanupResult): readonly string[] {
  if (result.availableBytes == null) return []
  const freed = Number(result.freedBytes ?? 0)
  const change = freed === 0 ? '' : ` (${freed > 0 ? '+' : '-'}${formatBinaryBytes(Math.abs(freed))})`
  return [`빈 공간 ${formatBinaryBytes(Number(result.availableBytes))}${change}`]
}

function outcomeText(result: CleanupResult): string {
  switch (result.outcome) {
    case 'RECLAIMED':
      return [
        `지움 ${result.removed ?? 0}`,
        ...(result.notRemoved ? [`못 지움 ${result.notRemoved}`] : []),
        ...(result.kept == null ? [] : [`남김 ${result.kept}`]),
        ...freeSpaceText(result),
      ].join(' · ')
    case 'DEFERRED': return '바빠서 미룸'
    case 'NOT_RUNNING': return '게스트가 꺼져 있음'
    case 'FAILED': return '실패'
    default: return result.outcome
  }
}

export function cleanupResultWord(result: CleanupResult): Word {
  return { text: outcomeText(result), tone: result.needsLook ? 'bad' : 'muted', raw: result.outcome }
}

/** The Keepers to look at, each once. */
export function cleanupToCheck(cleanup: KeeperCleanup): readonly string[] {
  return [...new Set([
    ...(cleanup.pass?.unreadable.map((unread) => unread.keeper) ?? []),
    ...(cleanup.pass?.stillRunning ?? []),
    ...cleanup.results.filter((result) => result.needsLook).map((result) => result.keeper),
  ])]
}

export function cleanupWord(cleanup: KeeperCleanup): Word {
  const toCheck = cleanupToCheck(cleanup).length
  if (toCheck > 0) return { text: `확인할 Keeper ${toCheck}`, tone: 'bad', raw: null }
  if (cleanup.pass == null) return { text: '서버가 켜진 뒤 정리한 적 없음', tone: 'muted', raw: null }
  // [scheduled] counts the Keepers whose cleanup was started. A busy Keeper or a
  // guest that is off is among them with nothing removed, so it says no more.
  return { text: `Keeper ${cleanup.pass.owners} 중 대상 ${cleanup.pass.scheduled}`, tone: 'muted', raw: null }
}

function passText(pass: CleanupPass): string {
  return pass.steps
    .map((step) => `${stepText(step.step)} ${step.enabled ? `대상 ${step.selected}` : '꺼짐'}`)
    .join(' · ')
}

/** Why the pass left Keepers alone, or null when it left none. The unreadable
 *  and still running ones have a row of their own. */
export function passedOverText(pass: CleanupPass): string | null {
  const reasons: readonly (readonly [string, number])[] = [
    ['운영자의 것이 아닌 Keeper', pass.notTheOperators],
    ['정리를 지원하지 않는 샌드박스', pass.noStep],
    ['설정에서 끔', pass.switchedOff],
    ['저장된 정보가 없거나 형식이 다름', pass.withoutMeta],
  ]
  const met = reasons.filter(([, keepers]) => keepers > 0)
  return met.length === 0 ? null : `정리하지 않은 Keeper: ${met.map(([why, keepers]) => `${why} ${keepers}`).join(' · ')}`
}

const UNREADABLE: Word = { text: '선언을 읽지 못해 건너뜀', tone: 'bad', raw: null }
const STILL_RUNNING: Word = { text: '앞선 정리가 아직 끝나지 않음', tone: 'bad', raw: null }

function PassedOver(props: { readonly keeper: string; readonly word: Word; readonly reason?: string }) {
  return html`
    <li className="sbx-cleanup-row">
      <span className="sbx-inline"><${KeeperBadge} id=${props.keeper} /><${WordText} word=${props.word} /></span>
      ${props.reason !== undefined && html`<div className="sbx-shim-detail">${props.reason}</div>`}
    </li>
  `
}

function ResultRow(props: { readonly result: CleanupResult }) {
  const { result } = props
  const earlier = result.outcome === 'RECLAIMED' ? null : result.reclaimedAt ?? null
  return html`
    <li className="sbx-cleanup-row">
      <span className="sbx-inline">
        <${KeeperBadge} id=${result.keeper} />
        <span>${stepText(result.step)}</span>
        <${WordText} word=${cleanupResultWord(result)} />
        <${Ago} atSec=${result.finishedAt} />
        ${earlier !== null && html`<span>마지막으로 끝까지 돈 때 <${Ago} atSec=${earlier} /></span>`}
      </span>
      ${result.reason != null && html`<div className="sbx-shim-detail">${result.reason}</div>`}
    </li>
  `
}

export function KeeperCleanupSection(props: { readonly cleanup: KeeperCleanup }) {
  const { pass, results } = props.cleanup
  const [openPref, setOpenPref] = useState<boolean | null>(null)
  const open = openPref ?? cleanupToCheck(props.cleanup).length > 0
  const passedOver = pass == null ? null : passedOverText(pass)
  return html`
    <div className="ap-disclosure" data-testid="sandbox-cleanup">
      <button
        type="button"
        className="ap-disclosure-trigger"
        data-testid="sandbox-cleanup-toggle"
        aria-expanded=${open}
        onClick=${() => setOpenPref(!open)}
      >
        <span className="sbx-inline">
          <span>${resolveCopy(settingsSectionTitle('sandbox', 'cleanup'))}</span>
          <span className="sbx-gc-summary">
            <${WordText} word=${cleanupWord(props.cleanup)} />
            ${pass != null && html`<${Ago} atSec=${pass.startedAt} />`}
          </span>
        </span>
      </button>
      ${open && html`
        <div className="ap-disclosure-body" data-testid="sandbox-cleanup-body">
          ${pass != null && html`<div className="sbx-shim-detail">${passText(pass)}</div>`}
          ${passedOver !== null && html`<div className="sbx-shim-detail">${passedOver}</div>`}
          <ul className="sbx-cleanup-list">
            ${pass?.unreadable.map((unread) => html`
              <${PassedOver} key=${`unread:${unread.keeper}`} keeper=${unread.keeper} word=${UNREADABLE} reason=${unread.reason} />
            `)}
            ${pass?.stillRunning.map((keeper) => html`
              <${PassedOver} key=${`running:${keeper}`} keeper=${keeper} word=${STILL_RUNNING} />
            `)}
            ${results.map((result) => html`
              <${ResultRow} key=${`${result.step}:${result.keeper}`} result=${result} />
            `)}
          </ul>
        </div>
      `}
    </div>
  `
}
