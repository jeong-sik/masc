/**
 * The Models screen: 「계정」, who pays and answers, and 「모델 순서」, which model is
 * called first and which next.
 *
 * The whole document is one query and is not split into fragments a component
 * reads for itself. The screen draws every part of it twice over: as the
 * server said it, and with the change that is on its way, and `useFragment`
 * can only read the first.
 */

import { Suspense, useEffect } from 'react'
import { RelayEnvironmentProvider, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
import type { modelsScreenQuery } from '../../__generated__/modelsScreenQuery.graphql'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import { useStoreRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { readInstantMs } from '../../lib/format-time'
import { html } from '../../lib/html'
import { Banner, readAgain } from './blocked'
import { Body, Head } from './models-body'
import { followModelSettings, isReadBehind, modelsRead } from './models-read'
import { ModelsContext, useModelsView } from './models-view'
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
      running
      changedRevision
      refusal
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
        spareUnreached
        takesSpare
        goesOnToSpare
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
          loginCommand
          sameLoginAs
          scopeId
          routeRevision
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
            observedAt
          }
          maxConcurrent
          listsModels
        }
        offers {
          model
          window
          efforts
          unverifiedEfforts
          thinkingSwitch
          takesTools
          takesImages
          makesImages
          described
        }
        unknownModelEfforts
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
        nextAfter {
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
        description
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
        answersNow {
          step
          account
        }
        picked {
          model
          effort
          account
        }
      }
      patches {
        id
        name
        orders
        followsDefault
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

interface ScreenProps {
  /** The internal job a link on another screen led to. */
  readonly linkedJob?: string | undefined
  /** The shared account a link on another screen led to. */
  readonly linkedAccount?: string | undefined
  readonly onNavigate: (path: string) => void
}

function Settings({ queryRef, isBehind, linkedJob, linkedAccount, onNavigate }: ScreenProps & {
  readonly queryRef: PreloadedQuery<modelsScreenQuery>
  readonly isBehind: boolean
}) {
  const { modelSettings: stored } = usePreloadedQuery<modelsScreenQuery>(modelsScreenQueryNode, queryRef)
  const readAtMs = readInstantMs(stored.generatedAt)
  if (readAtMs === null) throw new Error(`modelSettings.generatedAt: ${stored.generatedAt}`)
  const now = readAtMs / 1000
  useReturns(stored, now)
  const view = useModelsView({ stored, now, mayChange: canManageWorkspaceContent(authSession.value), isBehind, onNavigate })
  return html`<${ModelsContext.Provider} value=${view}><${Body} linkedJob=${linkedJob} linkedAccount=${linkedAccount} /><//>`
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
      action=${say('다시 불러오기', 'Reload')} onAct=${() => readAgain(canManageWorkspaceContent(authSession.peek()))}
    />
  `
}

function Opened({ linkedJob, linkedAccount, onNavigate }: ScreenProps) {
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
            read=${modelsRead} unnamed=${say('알 수 없는 응답입니다. 페이지를 새로고침하세요.', 'Unknown response. Reload the page.')}
            fallback=${(reason: string) => html`<${Unread} reason=${reason} />`}
          >
            <${Suspense} fallback=${html`<${Waiting} />`}>
              <${Settings} queryRef=${opening.queryRef} isBehind=${opening.refreshError !== null || isReadBehind()} linkedJob=${linkedJob} linkedAccount=${linkedAccount} onNavigate=${onNavigate} />
            <//>
          <//>
        <//>
      `
  }
}

export function ModelsScreen({ linkedJob, linkedAccount, onNavigate }: ScreenProps) {
  return html`<section className="mdl" aria-labelledby="mdl-title"><${Opened} linkedJob=${linkedJob} linkedAccount=${linkedAccount} onNavigate=${onNavigate} /></section>`
}
