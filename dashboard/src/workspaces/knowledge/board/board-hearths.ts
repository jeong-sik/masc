/** Narrows the Board to one Hearth or one sub-board. */

import type { ChangeEvent } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { BoardHearths_query$data, BoardHearths_query$key } from '../../../__generated__/BoardHearths_query.graphql'
import { html } from '../../../lib/html'
import { isMobileViewport } from '../../../shell/shell-state'

const hearthsFragment = graphql`
  fragment BoardHearths_query on Query {
    boardHearths {
      name
      count
    }
    boardSubBoards {
      __typename
      ... on BoardSubBoardsReady {
        subBoards {
          slug
          name
          description
          postCount
        }
      }
      ... on BoardSubBoardsUnavailable {
        detail
      }
    }
  }
`

/** How many places stand as buttons beside the list that holds them all. */
const BUTTONS = 6

interface Place {
  readonly value: string
  readonly label: string
  readonly title: string
  readonly count: number
}

function subBoardPlaces(answer: BoardHearths_query$data['boardSubBoards']): {
  readonly places: readonly Place[]
  readonly failure: string | null
} {
  switch (answer.__typename) {
    case 'BoardSubBoardsReady':
      return {
        places: answer.subBoards.map(({ slug, name, description, postCount }) => ({
          value: slug, label: `/${slug}`, title: description || name, count: postCount,
        })),
        failure: null,
      }
    case 'BoardSubBoardsUnavailable':
      return { places: [], failure: answer.detail }
    default: {
      const unnamed: '%other' = answer.__typename
      void unnamed
      return { places: [], failure: '이 화면이 모르는 답입니다. 화면을 새로고침하세요.' }
    }
  }
}

export function BoardHearths(props: {
  /** `null` while the server has not told them: the pick, and the way back to all of them, are there. */
  readonly query: BoardHearths_query$key | null
  readonly picked: string
  readonly onPick: (hearth: string) => void
}) {
  const { picked, onPick } = props
  const told = useFragment(hearthsFragment, props.query)
  // A phone picks from the one list that holds them all, beside the other filters.
  const mobile = isMobileViewport.value
  const subBoards = told ? subBoardPlaces(told.boardSubBoards) : { places: [], failure: null }
  const places: readonly Place[] = [
    ...[...told?.boardHearths ?? []]
      .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name))
      .map(({ name, count }) => ({ value: name, label: `#${name}`, title: name, count })),
    ...subBoards.places,
  ]
  const buttons = places.filter((place, index) => index < BUTTONS || place.value === picked)
  const rest = Math.max(0, places.length - BUTTONS)
  return html`
    ${(places.length > 0 || picked !== '') && html`
      <div className="kn-hearth-bar">
        ${!mobile && html`
          <div className="kn-hearth-strip" role="group" aria-label="Hearth 및 Sub-board 필터">
            <button type="button" className="btn-ghost btn-sm" aria-pressed=${picked === ''} onClick=${() => onPick('')}>
              전체 Hearth
            </button>
            ${buttons.map((place) => html`
              <button
                key=${place.label}
                type="button"
                className="btn-ghost btn-sm"
                title=${place.title}
                aria-pressed=${place.value === picked}
                onClick=${() => onPick(place.value)}
              >
                ${place.label} <span className="kn-count">${place.count}</span>
              </button>
            `)}
          </div>
        `}
        ${(mobile || rest > 0) && html`
          <select
            className="kn-select kn-hearth-select"
            aria-label="전체 Hearth 선택"
            value=${picked}
            onChange=${(event: ChangeEvent<HTMLSelectElement>) => onPick(event.currentTarget.value)}
          >
            <option value="">${mobile ? '전체 Hearth' : `더보기 (+${rest})`}</option>
            ${picked !== '' && !places.some((place) => place.value === picked) && html`<option value=${picked}>${picked}</option>`}
            ${places.map((place) => html`<option key=${place.label} value=${place.value}>${place.label} (${place.count})</option>`)}
          </select>
        `}
      </div>
    `}
    ${subBoards.failure !== null && html`
      <div className="kn-notice kn-notice--err" role="alert">Sub-board 목록 조회 실패: ${subBoards.failure}</div>
    `}
  `
}
