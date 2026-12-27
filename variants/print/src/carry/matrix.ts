// How one space of a PDF lies in another (8.3.4 of its standard): a point at x, y
// of the one is at ax + cy + e, bx + dy + f of the other.

export type Matrix = readonly [a: number, b: number, c: number, d: number, e: number, f: number]

export const SAME: Matrix = [1, 0, 0, 1, 0, 0]
/** First the one and then the other. */
export const times = ([a, b, c, d, e, f]: Matrix, [g, h, i, j, k, l]: Matrix): Matrix => [a * g + b * i, a * h + b * j, c * g + d * i, c * h + d * j, e * g + f * i + k, e * h + f * j + l]
/** The matrix of these numbers. Where a PDF has none, nothing is moved. */
export const matrixOf = ([a, b, c, d, e, f]: readonly number[]): Matrix =>
  (a === undefined || b === undefined || c === undefined || d === undefined || e === undefined || f === undefined ? SAME : [a, b, c, d, e, f])
