/**
 * The Models screen: 「계정」, who pays and answers, and 「순서」, which model is
 * called first and which next.
 *
 * The whole document is one query and is not split into fragments a component
 * reads for itself. The screen draws every part of it twice over: as the
 * server said it, and with the edits on top that are on their way, and
 * `useFragment` can only read the first.
 */

import { Suspense, useEffect, useMemo } from 'react'
import { RelayEnvironmentProvider, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
import type { modelsScreenQuery } from '../../__generated__/modelsScreenQuery.graphql'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import { useStoreRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { readInstantMs } from '../../lib/format-time'
import { html } from '../../lib/html'
import { entriesOn, withEdits } from './entries'
import { Banner, Body, Head } from './models-body'
import { followModelSettings, modelsLine, modelsRead } from './models-read'
import { ModelsContext, type ModelsView } from './models-view'
import { useReturns } from './use-returns'
import { say } from './words'
import './models.css'
import './models-edit.css'
import './models-accounts.css'

export const modelsScreenQueryNode = graphql`
  query modelsScreenQuery {
    modelSettings {
      generatedAt
      revision
      changedRevision
      contextCap
      defaultOrder
      spareOrder
      orders {
        name
        contextLimit
        window
        steps {
          ...modelsScreenStep_step @relay(mask: false)
        }
        answersNow {
          step
          account
        }
        resumesAt
        fusionSeats
        spareUnreached
      }
      services {
        name
        label
        kind
        start
        undecided
        accounts {
          name
          label
          place
          enabled
          billing
          login
          sameLoginAs
          standing {
            state
            cause
            until {
              at
              by
            }
          }
          accountFactNotedAt
          usage {
            window
            minutes
            label
            usedFraction
            remaining
            currency
            resetsAt
          }
          maxConcurrent
        }
        offers {
          model
          window
          efforts
          thinkingSwitch
          takesTools
          takesImages
          makesImages
        }
      }
      keepers {
        name
        order
        followsDefault
        next {
          order
          step
          account
        }
        resumesAt
        skipped {
          order
          step
          account
          standing {
            state
            cause
            until {
              at
              by
            }
          }
        }
        lastAnswered {
          runtimeId
          model
          effort
          at
        }
      }
      jobs {
        name
        required
        enabled
        maxOutputTokens
        followsDefault
        steps {
          ...modelsScreenStep_step @relay(mask: false)
        }
        lacks
        answersNow {
          step
          account
        }
        resumesAt
      }
      media {
        seat
        step {
          ...modelsScreenStep_step @relay(mask: false)
        }
      }
    }
  }
`

export const modelsScreenStepFragment = graphql`
  fragment modelsScreenStep_step on ModelStep {
    service
    model
    effort
    thinking
    ownAccounts
    request {
      key
      valueJson
    }
    window
    calls {
      account
      enabled
      standing {
        state
        cause
        until {
          at
          by
        }
      }
    }
    refusal
  }
`

interface NavigateProps {
  readonly onNavigate: (path: string) => void
}

function Settings({ queryRef, isBehind, onNavigate }: NavigateProps & {
  readonly queryRef: PreloadedQuery<modelsScreenQuery>
  readonly isBehind: boolean
}) {
  const { modelSettings: stored } = usePreloadedQuery<modelsScreenQuery>(modelsScreenQueryNode, queryRef)
  const line = modelsLine.entries.value
  const entries = useMemo(() => entriesOn(stored, line), [stored, line])
  const shown = useMemo(() => withEdits(stored, line), [stored, line])
  useEffect(() => modelsLine.settle(stored), [stored])
  useReturns(stored)
  const readAt = readInstantMs(stored.generatedAt)
  if (readAt === null) throw new Error(`modelSettings.generatedAt: ${stored.generatedAt}`)
  const mayChange = canManageWorkspaceContent(authSession.value)
  const view: ModelsView = {
    stored,
    shown,
    entries,
    now: readAt / 1000,
    mayChange,
    editable: mayChange && typeof stored.changedRevision !== 'string',
    onNavigate,
  }
  return html`<${ModelsContext.Provider} value=${view}><${Body} isBehind=${isBehind} /><//>`
}

/** The frame, with a block where each part will stand. */
function Waiting() {
  return html`
    <${Head} />
    <div className="mdl-columns" role="status" aria-label=${say('읽는 중입니다', 'Reading')}>
      <div className="mdl-orders">${[0, 1, 2].map((key) => html`<div key=${key} className="mdl-ghost" />`)}</div>
      <div className="mdl-services">${[0, 1].map((key) => html`<div key=${key} className="mdl-ghost" />`)}</div>
    </div>
  `
}

function Unread({ reason }: { readonly reason: string }) {
  return html`
    <${Head} />
    <${Banner}
      text=${`${say('모델 설정을 읽지 못했습니다.', 'Could not read the model settings.')} ${reason}`.trim()}
      action=${say('다시 읽기', 'Read again')} onAct=${() => { void modelsRead.refresh('manual') }}
    />
  `
}

function Opened({ onNavigate }: NavigateProps) {
  const opening = useStoreRead(modelsRead)
  useEffect(followModelSettings, [])
  switch (opening.kind) {
    case 'reading':
      return html`<${Waiting} />`
    case 'not_permitted':
      return html`<${Unread} reason=${say('관리자만 볼 수 있습니다.', 'Only an administrator can see them.')} />`
    case 'unreadable':
      return html`<${Unread} reason=${opening.read.kind === 'failed' ? opening.read.error.message : ''} />`
    case 'readable':
      return html`
        <${RelayEnvironmentProvider} environment=${opening.environment}>
          <${StoreReadBoundary}
            read=${modelsRead} unnamed=${say('이 화면이 모르는 답입니다.', 'This screen does not know the answer.')}
            fallback=${(reason: string) => html`<${Unread} reason=${reason} />`}
          >
            <${Suspense} fallback=${html`<${Waiting} />`}>
              <${Settings} queryRef=${opening.queryRef} isBehind=${opening.refreshError !== null} onNavigate=${onNavigate} />
            <//>
          <//>
        <//>
      `
  }
}

export function ModelsScreen({ onNavigate }: NavigateProps) {
  return html`<section className="mdl" aria-labelledby="mdl-title"><${Opened} onNavigate=${onNavigate} /></section>`
}
