// The dashboard's templates: htm bound to React.
//
// Every function component rendered through `html`, `h` or `lazy` re-renders
// when a signal it read during render changes. The signals Babel transform does
// this for JSX components; the dashboard writes htm templates, which that
// transform does not recognise, so the same wrapping happens here, once.
//
// A component that React is handed some other way is not wrapped and will not
// follow signals: one passed to React.createElement directly, or one inside
// React.memo or React.forwardRef.

import htm from 'htm'
import { Component, Fragment, createElement, lazy as reactLazy } from 'react'
import type { Attributes, ComponentType, FunctionComponent, LazyExoticComponent, ReactElement, ReactNode } from 'react'
import { useSignals } from '@preact/signals-react/runtime'

// useSignals(1) is the "managed component" form the signals transform emits:
// the caller closes the tracking scope itself with `f()` when render ends.
const MANAGED_COMPONENT = 1

const followers = new WeakMap<object, object>()

function followsSignals<P>(component: FunctionComponent<P>): FunctionComponent<P> {
  const known = followers.get(component)
  if (known) return known as FunctionComponent<P>
  const follower: FunctionComponent<P> = (props) => {
    const scope = useSignals(MANAGED_COMPONENT)
    try {
      return component(props)
    } finally {
      scope.f()
    }
  }
  follower.displayName = component.displayName ?? component.name
  followers.set(component, follower)
  followers.set(follower, follower)
  return follower
}

function isFunctionComponent<P>(type: ComponentType<P>): type is FunctionComponent<P> {
  return typeof type === 'function' && !(type.prototype instanceof Component)
}

/** A class component renders in its own method, where this module cannot open a tracking scope. */
function following<P>(type: ComponentType<P>): ComponentType<P> {
  return isFunctionComponent(type) ? followsSignals(type) : type
}

/**
 * React.createElement for the dashboard. `type` may also be one of React's own
 * element types (Fragment, Suspense, a context, a lazy component), which arrive
 * as symbols or objects and are passed through untouched.
 */
export function h<P extends object>(
  type: string | ComponentType<P> | symbol | object,
  props?: (Attributes & P) | null,
  ...children: ReactNode[]
): ReactElement {
  const elementType = typeof type === 'function' ? following(type as ComponentType<P>) : type
  return createElement(elementType as ComponentType<P>, props, ...children)
}

const parse = htm.bind(h) as (strings: TemplateStringsArray, ...values: unknown[]) => ReactElement | ReactNode[]

/**
 * A template with one root is that element. htm hands back a template with
 * several roots as an array; here it becomes a Fragment. The roots are siblings
 * in the order they were written, which is what a Fragment says, while an array
 * tells React "a list" and React asks each item of a list for a key.
 */
export function html(strings: TemplateStringsArray, ...values: unknown[]): ReactElement {
  const parsed = parse(strings, ...values)
  return Array.isArray(parsed) ? createElement(Fragment, null, ...parsed) : parsed
}

/** React.lazy whose loaded component follows signals like any other. */
export function lazy<P extends object>(
  load: () => Promise<{ default: ComponentType<P> }>,
): LazyExoticComponent<ComponentType<P>> {
  return reactLazy(async () => ({ default: following((await load()).default) }))
}
