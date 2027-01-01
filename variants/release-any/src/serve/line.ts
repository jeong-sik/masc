// One question a line, one answer a line. Answers come in any order.
import { readLine } from './questions.ts'
import { Refused } from './refused.ts'
import type { Answers, Ask, Hello, No, Question } from '../protocol.ts'
import { BrowserGone } from '../eyes/browser.ts'
import { reason } from '../reason.ts'
import { type Answerer } from './answers.ts'

export interface Studio { readonly hello: Answers['hello']; readonly answers: Answerer }

const no = (problem: unknown): No => {
  if (problem instanceof Refused) return { why: problem.why, say: problem.say }
  if (problem instanceof BrowserGone) return { why: 'browser_ended', say: [`the browser ended while it was at work (${problem.message}); ask again`] }
  // Where it went wrong is for whoever mends this program, and stands in its log.
  console.error(problem)
  return { why: 'fault', say: reason(problem).split('\n') }
}

/**
 * A text that was cut short can end in half of an emoji. JSON can write that
 * down, and a strict reader, like that of the worker, ends there.
 */
const told = (answer: unknown): string => JSON.stringify(answer, (_name, value: unknown) => typeof value === 'string' ? value.toWellFormed() : value)

function answered(by: Answerer, question: Exclude<Question, Hello>): Promise<Answers[Ask]> {
  switch (question.ask) {
    case 'read': return by.read(question)
    case 'changes': return by.changes(question)
    case 'frames': return by.frames(question)
    case 'element': return by.element(question)
    case 'edit': return by.edit(question)
    case 'try': return by.try(question)
    case 'fonts': return by.fonts(question)
    case 'draw': return by.draw(question)
    case 'differ': return by.differ(question)
    case 'place': return by.place(question)
    case 'named': return by.named(question)
    case 'measured': return by.measured(question)
    case 'look': return by.look(question)
    case 'beside': return by.beside(question)
    case 'carry': return by.carry(question)
    case 'lift': return by.lift(question)
  }
}

/** Answers lines by `say`, once `open` has made what a hello asks for. */
export function openLine(open: (hello: Hello) => Promise<Studio>, say: (line: string) => void): (line: string) => Promise<void> {
  let studio: Promise<Studio> | undefined
  const ask = async (question: Question): Promise<Answers[Ask]> => {
    if (question.ask === 'hello') {
      if (studio) throw new Refused('bad_question', ['hello was said before'])
      studio = open(question)
      return (await studio.catch((problem: unknown) => { studio = undefined; throw problem })).hello
    }
    if (!studio) throw new Refused('bad_question', ['say hello first'])
    return answered((await studio).answers, question)
  }
  return async line => {
    const { id, question } = readLine(line)
    try { say(told({ id, ok: await ask(question()) })) }
    catch (problem) { say(told({ id, no: no(problem) })) }
  }
}
