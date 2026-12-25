/** What the reader asks of the Board's list. */

import type { BoardListQuery$variables, BoardSortOrder } from '../../../__generated__/BoardListQuery.graphql'

/** How many posts one page brings. */
export const BOARD_FEED_PAGE = 50

/** How many comments one page brings. */
export const BOARD_COMMENT_PAGE = 40

/** The longest list `boardPosts` and `BoardPost.comments` give at once. */
export const BOARD_MOST_ROWS = 1000

export interface BoardFilters {
  /** Leaves out the posts a system or a verification wrote. */
  readonly signalOnly: boolean
  readonly sortBy: BoardSortOrder
  /** The name of a Hearth or the slug of a sub-board. Empty for all of them. */
  readonly hearth: string
  readonly search: string
}

export const OPENING_FILTERS: BoardFilters = { signalOnly: true, sortBy: 'RECENT', hearth: '', search: '' }

export const SORT_LABELS = {
  RECENT: '최신순',
  HOT: '인기순',
  TRENDING: '트렌딩',
  DISCUSSED: '댓글순',
} as const satisfies Partial<Record<BoardSortOrder, string>>

export function boardQuestion({ hearth, search, signalOnly, sortBy }: BoardFilters): BoardListQuery$variables {
  return { count: BOARD_FEED_PAGE, hearth: hearth || null, search: search || null, signalOnly, sortBy }
}
