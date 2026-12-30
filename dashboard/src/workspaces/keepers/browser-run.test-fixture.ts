// What the tests of a browser run share: the call, its answers and its pictures as the server records them.

/** Opens a page, looks at the part around a button, presses it and looks at the whole page. */
export const signInCall = {
  action: 'workflow', tabId: 7, expectedUrl: 'about:blank',
  steps: [
    { method: 'goto', url: 'https://shop.example.org/login' },
    { method: 'screenshot', region: { x: 200, y: 100, width: 400, height: 200 } },
    { method: 'mouse.click', x: 300, y: 150 },
    { method: 'waitForQuiet', milliseconds: 3000 },
    { method: 'screenshot' },
  ],
}

/** A stored picture of the page at `region`, as an answer lists it. */
export function pictureRow(index: number, hex: string, title: string, region = { x: 0, y: 0, width: 1280, height: 720 }) {
  const sha = hex.repeat(64)
  return {
    index, title, url: 'https://shop.example.org/login', region,
    viewport: { documentId: 'doc-1', width: 1280, height: 720, scrollX: 0, scrollY: 0 },
    attachment_id: 'att_' + sha, attachment_url: '/api/v1/attachments/att_' + sha, artifact: sha,
    media_type: 'image/png', width: region.width, height: region.height, bytes: 68,
  }
}

export const signInButton = { outcome: 'clicked', element: 'button "로그인"', x: 300, y: 150 }

export const signInAnswer = {
  tabId: 7, action: 'workflow',
  pictures: [
    { ...pictureRow(1, 'a', '로그인', { x: 200, y: 100, width: 400, height: 200 }), clicks: [2] },
    { ...pictureRow(4, 'b', '내 주문'), url: 'https://shop.example.org/orders' },
  ],
  completed: [
    { index: 0, method: 'goto', receipt: null },
    { index: 1, method: 'screenshot', receipt: null },
    { index: 2, method: 'mouse.click', receipt: {}, landed: signInButton },
    { index: 3, method: 'waitForQuiet', receipt: { quiet: true, waitedMs: 420 } },
    { index: 4, method: 'screenshot', receipt: null },
  ],
  failure: null, url: 'https://shop.example.org/orders', title: '내 주문', snapshot: '…',
}

/** The failure a tool reports. `data` is what the browser said of the run, if it said anything. */
export function failedAnswer(message: string, data?: Record<string, unknown>) {
  return {
    message, 'masc.tool_disposition': 'failed', failure_class: 'workflow_rejection',
    data: {
      reply: 'issue',
      answer: { status: 'answered', payload: { ok: false, error: message, ...(data ? { data } : {}) } },
    },
  }
}
