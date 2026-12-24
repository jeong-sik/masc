/** What keeps everything from being changed: the settings have to be read before that. */

import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { modelsLine, modelsRead } from './models-read'
import { useModels } from './models-view'
import { reasonsOf } from './refusal-reasons'
import type { Outcome } from './save-line'
import { clockWords, say } from './words'

export function Banner({ text, action, onAct }: { readonly text: string; readonly action: string; readonly onAct: () => void }) {
  return html`
    <div className="mdl-note" role="alert">
      <p className="mdl-note-text">${text}</p>
      <div className="mdl-note-acts"><button type="button" className="btn-ghost btn-sm" onClick=${onAct}>${action}</button></div>
    </div>
  `
}

/**
 * Reads the settings, and a server that waits for its settings file takes in the one there is with that. One that runs is
 * left with what it has, and `FileChanged` asks. While something else is out, or by somebody who may not change anything, it
 * is only a read.
 */
export function readAgain(mayChange: boolean, onReadIn?: () => void): void {
  void (mayChange && modelsLine.now.peek() === null ? heard(modelsLine.readAgain(), onReadIn) : modelsRead.refresh('manual'))
}

async function heard(reading: Promise<Outcome>, onReadIn?: () => void): Promise<void> {
  if ((await reading).kind === 'saved') onReadIn?.()
}

interface Heard {
  /** Called once the settings are read again, for what else on the screen was read before that. */
  readonly onReadIn?: () => void
}

/** The settings are those of the last read that came through, which may have been days ago. */
function Behind({ onReadIn }: Heard) {
  const { now: read, mayChange } = useModels()
  useNowSecondsTicker()
  const when = clockWords(read, nowSecondsSignal.value)
  return html`<${Banner}
    text=${say(`지금 상태를 읽지 못했습니다. ${when.ko}에 읽은 내용입니다.`, `Could not read what holds now. Last read: ${when.en}.`)}
    action=${say('다시 읽기', 'Read again')} onAct=${() => readAgain(mayChange, onReadIn)}
  />`
}

/** The server has not read the file as it is on disk. Somebody changed it by hand, so it may not be able to use it. */
function FileChanged({ file, onReadIn }: Heard & { readonly file: string }) {
  const { stored } = useModels()
  const last = modelsLine.notTakenIn.value
  const trouble = last?.file === file ? last.why : null
  const text = () => {
    switch (trouble?.kind) {
      case undefined:
        if (!stored.running) {
          return say(
            '서버가 아직 설정 파일을 읽지 않았습니다. 읽은 뒤에 고칠 수 있습니다.',
            'The server has not read the settings file yet. Read it in before you change anything.',
          )
        }
        return say(
          '설정 파일이 화면 밖에서 바뀌었습니다. 바뀐 내용을 읽은 뒤에 고칠 수 있습니다.',
          'The settings file was changed outside this screen. Read it in before you change anything.',
        )
      case 'refused':
        return [
          say('바뀐 설정 파일을 쓸 수 없습니다. 파일을 고친 뒤 다시 읽으세요.', 'The changed settings file cannot be used. Correct it, then read it again.'),
          ...reasonsOf(trouble, stored),
        ].join(' ')
      case 'failed':
        return `${say('바뀐 설정 파일을 읽지 못했습니다.', 'Could not read the changed settings file.')} ${trouble.message}`.trim()
      // Said of a change, and this is none.
      case 'overtaken':
      case 'gone':
        return ''
    }
  }
  const action = stored.running || trouble ? say('다시 읽기', 'Read again') : say('지금 읽기', 'Read it now')
  return html`<${Banner} text=${text()} action=${action} onAct=${() => { void heard(modelsLine.readFile(), onReadIn) }} />`
}

/** Stands at the top of the screen, and in a form that is open: neither can save until it is gone. */
export function Blocked({ onReadIn }: Heard) {
  const { stored, isBehind } = useModels()
  if (isBehind) return html`<${Behind} onReadIn=${onReadIn} />`
  return typeof stored.changedRevision === 'string' && html`<${FileChanged} file=${stored.changedRevision} onReadIn=${onReadIn} />`
}
