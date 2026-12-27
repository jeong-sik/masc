// What stays where it was, since a foundation has no line for it.
import type { Sort } from './decides.ts'

/** What it is called, what it is for where that is known, and why it stays. */
export interface Stays { readonly what: string; readonly sort: Sort | undefined; readonly why: string }
