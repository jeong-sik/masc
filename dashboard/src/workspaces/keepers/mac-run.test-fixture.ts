// What the tests of a Mac run share: the call, its answer and its pictures as the server records them.

const WINDOW = { x: 0, y: 0, width: 800, height: 600 }

/** The image block of a stored picture, in an add-on's answer. */
export function pictureBlock(hex: string, { width, height }: { width: number; height: number } = WINDOW) {
  const sha = hex.repeat(64)
  return {
    type: 'image', mimeType: 'image/png', base64_chars: 92, bytes: 68, width, height,
    attachment_id: 'att_' + sha, url: '/api/v1/attachments/att_' + sha, artifact: sha,
  }
}

/** What the answer says of a picture that it has not. */
export function noPicture(index: number | null, missing: string, more: object = {}) {
  return { ...(index === null ? {} : { index }), title: '장보기', app: '메모', missing, ...more }
}

/** What the answer says of a picture. The one of how a run ended is of no step. */
export function pictureShows(index: number | null, clicks: number[], region = WINDOW) {
  return { ...(index === null ? {} : { index }), title: '장보기', app: '메모', region, clicks }
}

export function answerOf(content: object[], structuredContent: object | undefined) {
  return { content, ...(structuredContent ? { structuredContent } : {}), isError: false }
}

export const newNote = { x: 40, y: 30, element: 'button "새로운 메모"' }

/** Makes a note, looks at the part around it, writes in it and saves it. */
export const noteCall = {
  window: 12,
  steps: [
    { kind: 'click', element: 3 },
    { kind: 'screenshot', region: { x: 0, y: 0, width: 400, height: 300 } },
    { kind: 'fill', element: 7, text: '우유, 달걀' },
    { kind: 'waitForQuiet' },
    { kind: 'keyboard.press', key: 'Meta+s' },
  ],
}

export const noteOutcome = {
  completed: [
    { index: 0, kind: 'click', landed: newNote },
    { index: 1, kind: 'screenshot' },
    { index: 2, kind: 'fill', landed: { x: 500, y: 300, element: 'text area' } },
    {
      index: 3, kind: 'waitForQuiet',
      doubt: { kind: 'moves', after_ms: 15_000, region: { x: 700, y: 10, width: 80, height: 20 } },
    },
    { index: 4, kind: 'keyboard.press' },
  ],
  pictures: [
    pictureShows(1, [0], { x: 0, y: 0, width: 400, height: 300 }),
    pictureShows(null, [2]),
  ],
}

export const noteAnswer = answerOf([
  { type: 'text', text: '1 pressed [3] button "새로운 메모".' }, pictureBlock('a', { width: 800, height: 600 }),
  { type: 'text', text: 'Now window 12 "장보기", 800x600.' }, pictureBlock('b'),
], noteOutcome)
