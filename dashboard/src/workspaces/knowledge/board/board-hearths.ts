/** Narrows the Board to one Hearth or one sub-board. */

import type { ChangeEvent } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { BoardHearths_query$data, BoardHearths_query$key } from '../../../__generated__/BoardHearths_query.graphql'
import { CopyIdButton } from '../../../components/common/short-id'
import { html } from '../../../lib/html'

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

interface Place {
  readonly value: string
  readonly label: string
  readonly count: number
}

interface SubBoardPlace extends Place {
  readonly title: string
  /** What the sub-board says it is for. */
  readonly about: string
}

function subBoardPlaces(answer: BoardHearths_query$data['boardSubBoards']): {
  readonly places: readonly SubBoardPlace[]
  readonly failure: string | null
} {
  switch (answer.__typename) {
    case 'BoardSubBoardsReady':
      return {
        places: answer.subBoards.map(({ slug, name, description, postCount }) => ({
          value: slug, title: name, label: name === slug ? `/${slug}` : `/${slug} ${name}`,
          about: description, count: postCount,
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
  readonly destinations?: string
  readonly onPick: (hearth: string) => void
}) {
  const { picked, onPick } = props
  const told = useFragment(hearthsFragment, props.query)
  const subBoards = told ? subBoardPlaces(told.boardSubBoards) : { places: [], failure: null }
  const sources: readonly Place[] = [
    ...[...told?.boardHearths ?? []]
      .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name))
      .map(({ name, count }) => ({ value: name, label: `#${name}`, count })),
    ...subBoards.places,
  ]
  // A Hearth and a sub-board can have the same name. The post takes a single
  // value, so show the sub-board's label for that destination.
  const destinations = new Map(sources.map(place => [place.value, place]))
  const places = Array.from(destinations.values())
  const active = subBoards.places.find(place => place.value === picked)
  return html`
    ${(places.length > 0 || picked !== '') && html`
      <select
        className="kn-select kn-hearth-select"
        aria-label="Hearth"
        value=${picked}
        onChange=${(event: ChangeEvent<HTMLSelectElement>) => onPick(event.currentTarget.value)}
      >
        <option value="">전체 Hearth</option>
        ${picked !== '' && !destinations.has(picked) && html`<option value=${picked}>${picked}</option>`}
        ${places.map((place) => html`<option key=${place.value} value=${place.value}>${place.label} (${place.count})</option>`)}
      </select>
    `}
    ${props.destinations && html`
      <datalist id=${props.destinations}>
        ${places.map(({ value, label }) => html`<option key=${value} value=${value} label=${label} />`)}
      </datalist>
    `}
    ${active && html`
      <p className="kn-row-meta kn-board-reference">
        ${active.title !== active.value && html`<strong className="kn-body-sm">${active.title}</strong>`}
        <code className="mono">/${active.value}</code>
        <${CopyIdButton} key=${active.value} value=${active.value} what="게시판 짧은 이름" />
      </p>
      ${active.about !== '' && html`<p className="kn-body-sm">${active.about}</p>`}
    `}
    ${subBoards.failure !== null && html`
      <p className="kn-notice kn-notice--err" role="alert">Sub-board 목록 조회 실패: ${subBoards.failure}</p>
    `}
  `
}
