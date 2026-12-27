// What a site of React can write with the elements of a release. It stands by
// itself, since a server draws it as well.
import { Suspense, lazy, type ReactNode } from 'react'

export interface State {
  readonly day: string | undefined
  readonly open: boolean
  readonly count: number
  readonly names: readonly string[]
  readonly slot: string | undefined
  readonly words: string | undefined
  readonly late: boolean
}
/** The elements of the design "reset". */
export const E = { card: 'day-card', link: 'more-link', item: 'loaf-item' } as const
/** Lets that come which one of them awaits. */
export let release = () => {}
const Late = lazy(() => new Promise<{ default: () => ReactNode }>(done => { release = () => done({ default: () => <i>came late</i> }) }))

/** What a site can write. Every value of the state changes something in or on an element of the design. */
export const Page = ({ day, open, count, names, slot, words, late }: State) => <>
  <E.card day={day} data-count={count}>
    {open && <p id="open">{count} left, <E.link to={day}>{names[0]}</E.link></p>}
    {count}개
    {names.map(name => <E.link key={name} to={name}>{name} {count}</E.link>)}
    <b slot={slot}>{day}</b>
  </E.card>
  <E.card day="Words">{words}</E.card>
  <E.link to="field"><input aria-label="note" /></E.link>
  <ul>{names.map(name => <E.item key={name} name={name}>{open ? <b>{count}</b> : count}</E.item>)}</ul>
  <Suspense fallback={<p>waiting</p>}><E.card day="Late">{late ? <Late /> : 'on time'}</E.card></Suspense>
</>

export const START: State = { day: 'Thursday', open: false, count: 3, names: ['rye', 'oats', 'barley'], slot: undefined, words: 'some', late: false }
