/**
 * Questions that have no room of their own lie on one pile. They share its width, so a hand finds each of them by where
 * it points, and the look says whose it is.
 */

export interface Pile { readonly x: number; readonly y: number; readonly w: number; readonly h: number; /** The ids of the questions, from left to right. */ readonly asks: readonly string[] }

export function askOnPile({ x, y, w, h, asks }: Pile, atX: number, atY: number): string | null {
  if (atX < x || atX >= x + w || atY < y || atY >= y + h) return null
  return asks[Math.floor((atX - x) / w * asks.length)] ?? null
}

/** The part of the pile that is this question's. */
export function placeOnPile({ x, y, w, h, asks }: Pile, ask: string): { readonly x: number; readonly y: number; readonly width: number; readonly height: number } | null {
  const i = asks.indexOf(ask), width = w / asks.length
  return i < 0 ? null : { x: x + i * width, y, width, height: h }
}
