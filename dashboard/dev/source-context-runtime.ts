import htm from 'htm'
import { h } from '../src/lib/html'
import type { ComponentType, ReactNode } from 'react'

// Each instrumented HTM site owns its cache and source location. Creating
// elements through the dashboard's own `h` keeps refs, keys, handlers, nested
// templates and signal tracking as they are outside the dev server.
function bindSourceHtml(source: string) {
  return htm.bind((tag: string | ComponentType, props: Record<string, unknown> | null,
    ...children: ReactNode[]) => h(tag, typeof tag === 'string'
      ? { ...props, 'data-masc-source': source } : props, ...children))
}

// Source metadata includes file, expression position and source digest, so
// repeated calls share HTM's cache while changed HMR code gets a fresh site.
const sites = new Map<string, ReturnType<typeof bindSourceHtml>>()

export function sourceHtml(source: string) {
  const cached = sites.get(source)
  if (cached) return cached
  const tag = bindSourceHtml(source)
  sites.set(source, tag)
  return tag
}
