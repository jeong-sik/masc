// The engine draws a page on the screen that the name of its frame stands for, and the board lays it out by the same name.
// This is no TypeScript file: the engine has its own settings for types, and those of the dashboard would refuse its files.

import { expect, it } from 'vitest'
import { isPhone, readFrame } from '../../../../tools/design/src/frames.ts'
import { screenOf } from './design-still'

it.each(['390', '390 dark', '699', '700', '1440 dark', '1080x1350', '480x270 dark'])('lays %s on the screen that the engine drew it on', name => {
  const frame = readFrame(name)
  expect(screenOf({ frame: name, width: frame.width })).toEqual({ ...frame, touched: isPhone(frame) })
})
