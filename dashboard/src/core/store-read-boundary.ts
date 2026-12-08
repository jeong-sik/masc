/**
 * The boundary of a view that draws an answer from the Relay store
 * (`store-read-boundary.ts`).
 */

import { Component, createElement, type ReactNode } from 'react'
import type { StoreReadAnswers } from './relay-store-read'

/** The words of a failure to draw an answer that is in the store. */
function failureReason(error: unknown, unnamed: string): string {
  return error instanceof Error && error.message.trim().length > 0 ? error.message : unnamed
}

interface RefusalBoundaryProps {
  /** `StoreRead.answers`: a refusal to draw one answer is not held against the next. */
  readonly answer: number
  /** What a refusal is called when it carries no message. */
  readonly unnamed: string
  readonly onRefusal: (reason: string) => void
  readonly fallback: (reason: string) => ReactNode
  readonly children: ReactNode
}

interface RefusalBoundaryState {
  /** What was thrown while drawing the answer; `null` while it draws. */
  readonly failure: { readonly error: unknown } | null
  readonly answer: number
}

class RefusalBoundary extends Component<RefusalBoundaryProps, RefusalBoundaryState> {
  constructor(props: RefusalBoundaryProps) {
    super(props)
    this.state = { failure: null, answer: props.answer }
  }

  static getDerivedStateFromError(error: unknown): Pick<RefusalBoundaryState, 'failure'> {
    return { failure: { error } }
  }

  static getDerivedStateFromProps(
    props: RefusalBoundaryProps,
    state: RefusalBoundaryState,
  ): RefusalBoundaryState | null {
    return props.answer === state.answer ? null : { failure: null, answer: props.answer }
  }

  override componentDidCatch(error: unknown) {
    this.props.onRefusal(failureReason(error, this.props.unnamed))
  }

  override render() {
    const { failure } = this.state
    if (failure === null) return this.props.children
    return this.props.fallback(failureReason(failure.error, this.props.unnamed))
  }
}

/**
 * Catches an answer the view refuses to draw (an enum value this build does
 * not know). The refusal stands until the store receives another answer.
 *
 * The read records such an answer as current, so within its TTL the next
 * opening would read nothing and show the refusal again. A refused answer
 * is therefore marked stale (`StoreReadAnswers.refuse`). A read that brings
 * the same answer records it as current once more and Relay hands the view
 * the same object, so the mark is made each time the view refuses it, which
 * is each time it is opened on the answer, not each time the answer changes.
 */
export function StoreReadBoundary(props: {
  readonly read: StoreReadAnswers
  /** What a refusal is called when it carries no message. */
  readonly unnamed: string
  readonly onError?: (reason: string) => void
  readonly fallback: (reason: string) => ReactNode
  readonly children: ReactNode
}) {
  const { read, unnamed, onError, fallback, children } = props
  return createElement(RefusalBoundary, {
    answer: read.answers.value,
    unnamed,
    onRefusal: (reason: string) => {
      read.refuse()
      onError?.(reason)
    },
    fallback,
    children,
  })
}
