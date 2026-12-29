// Lean Result<A, E> primitive replacing `effect` runtime usage.

export type Result<A, E> =
  | { readonly ok: true; readonly value: A }
  | { readonly ok: false; readonly error: E }

export function ok<A, E = never>(value: A): Result<A, E> {
  return { ok: true, value }
}

export function err<E, A = never>(error: E): Result<A, E> {
  return { ok: false, error }
}
