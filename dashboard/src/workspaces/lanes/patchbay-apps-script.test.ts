import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { buildAppsScriptExample } from './patchbay-apps-script'

// Runs the generated script against stand-ins for the Apps Script services
// it calls, the way one Google account would run it.
interface Sent { readonly url: string; readonly authorization: string; readonly payload: string; readonly delivery: string }
interface FakeMessage { readonly id: string; readonly at: number; readonly inbox: boolean }
interface FakeTrigger { readonly handler: string; readonly getHandlerFunction: () => string }

const ACCOUNT = 'me@example.com'
const URL_ = 'https://hooks.example/api/v1/lane-webhooks/webhook/google-apps-script'
const MINUTE = 60 * 1000

function account(code: string) {
  const sent: Sent[] = []
  const properties = new Map<string, string>()
  const threads: { link: string; messages: FakeMessage[] }[] = []
  const triggers: FakeTrigger[] = []
  const deleted: FakeTrigger[] = []
  let uuid = 0
  const trigger = (handler: string): FakeTrigger => ({ handler, getHandlerFunction: () => handler })
  const created = (handler: string) => ({ create: () => { triggers.push(trigger(handler)) } })
  const services = {
    UrlFetchApp: {
      fetch: (url: string, options: { headers: { Authorization: string; 'Idempotency-Key': string }; payload: string }) => {
        sent.push({ url, authorization: options.headers.Authorization, payload: options.payload,
          delivery: options.headers['Idempotency-Key'] })
      },
    },
    Session: { getEffectiveUser: () => ({ getEmail: () => ACCOUNT }) },
    Utilities: { getUuid: () => `uuid-${++uuid}` },
    PropertiesService: {
      getUserProperties: () => ({
        getProperty: (key: string) => properties.get(key) ?? null,
        setProperty: (key: string, value: string) => { properties.set(key, value) },
      }),
    },
    GmailApp: {
      search: (_query: string, offset: number, limit: number) => threads.slice(offset, offset + limit).map(thread => ({
        getPermalink: () => thread.link,
        getMessages: () => thread.messages.map(m => ({
          getId: () => m.id,
          getDate: () => new Date(m.at),
          isInInbox: () => m.inbox,
          getSubject: () => `subject ${m.id}`,
          getFrom: () => 'sender@example.com',
        })),
      })),
    },
    ScriptApp: {
      getProjectTriggers: () => [...triggers],
      deleteTrigger: (trigger: FakeTrigger) => {
        deleted.push(trigger)
        triggers.splice(triggers.indexOf(trigger), 1)
      },
      newTrigger: (handler: string) => ({
        forUserCalendar: (email: string) => {
          expect(email).toBe(ACCOUNT)
          return { onEventUpdated: () => created(handler) }
        },
        timeBased: () => ({ everyMinutes: (n: number) => { expect(n).toBe(5); return created(handler) } }),
      }),
    },
  }
  const names = Object.keys(services) as (keyof typeof services)[]
  const run = new Function(...names, `${code}
return { MASC_URL, MASC_TOKEN, onCalendarChanged, checkNewMail, installTriggers }`)
  const script = run(...names.map(name => services[name])) as {
    MASC_URL: string; MASC_TOKEN: string
    onCalendarChanged: (e: { calendarId: string }) => void
    checkNewMail: () => void
    installTriggers: () => void
  }
  const bodies = () => sent.map(s => JSON.parse(s.payload) as { id: string; account: string; kind: string; detail: Record<string, unknown> })
  return { script, sent, bodies, threads, triggers, deleted, trigger, properties, gmail: services.GmailApp }
}

describe('the Apps Script a Google account pastes', () => {
  const start = Date.parse('2026-12-14T09:00:00Z')
  beforeEach(() => { vi.useFakeTimers({ now: start, toFake: ['Date'] }) })
  afterEach(() => { vi.useRealTimers() })

  it('keeps a quote or backslash in the address and token inside their strings', () => {
    const url = "https://hooks.example/api/v1/lane-webhooks/web'hook/google-apps-script"
    const token = 'tok\\en"with\'quotes'
    const { script } = account(buildAppsScriptExample(url, token))
    expect([script.MASC_URL, script.MASC_TOKEN]).toEqual([url, token])
    expect(account(buildAppsScriptExample(url)).script.MASC_TOKEN).toBe('<저장한-토큰>')
  })

  it('sends each new inbox mail under its own id with a body that does not change when it is read again', () => {
    const { script, sent, bodies, threads } = account(buildAppsScriptExample(URL_, 'secret'))
    const thread = {
      link: 'https://mail.google.com/mail/#all/t1',
      messages: [
        { id: 'old', at: start - 2 * 60 * MINUTE, inbox: true },
        { id: 'new', at: start - MINUTE, inbox: true },
        { id: 'my-reply', at: start - MINUTE / 2, inbox: false },
      ],
    }
    threads.push(thread)
    script.checkNewMail()
    expect(bodies()).toEqual([{
      id: `gmail:${ACCOUNT}:new`,
      account: ACCOUNT,
      kind: 'new_mail',
      detail: {
        subject: 'subject new',
        from: 'sender@example.com',
        received_at: new Date(start - MINUTE).toISOString(),
        link: 'https://mail.google.com/mail/#all/t1',
      },
    }])
    expect(sent[0]).toMatchObject({ url: URL_, authorization: 'Bearer secret' })
    expect(sent.map(s => s.delivery)).toEqual(bodies().map(body => body.id))

    // Five minutes later the overlap reads the same mail again. The receiver
    // drops a repeat only when id and body are both the same.
    vi.setSystemTime(start + 5 * MINUTE)
    thread.messages.push({ id: 'later', at: start + 4 * MINUTE, inbox: true })
    script.checkNewMail()
    expect(bodies().map(b => b.id)).toEqual([`gmail:${ACCOUNT}:new`, `gmail:${ACCOUNT}:new`, `gmail:${ACCOUNT}:later`])
    const payloads = sent.map(s => s.payload)
    expect(payloads[1]).toBe(payloads[0])

    // Once the last check is further past a mail than the overlap, it is not read again.
    vi.setSystemTime(start + 20 * MINUTE)
    script.checkNewMail()
    const before = sent.length
    vi.setSystemTime(start + 25 * MINUTE)
    script.checkNewMail()
    expect(sent).toHaveLength(before)
  })

  it('retries the original interval even if the very first poll fails', () => {
    const { script, threads, bodies, properties, gmail } = account(buildAppsScriptExample(URL_))
    threads.push({ link: 'thread', messages: [{ id: 'first', at: start - 9 * MINUTE, inbox: true }] })
    const original = gmail.search
    gmail.search = () => { throw new Error('Temporary search failure') }
    expect(() => script.checkNewMail()).toThrow('Temporary search failure')
    expect(properties.has('masc_mail_checked_at')).toBe(false)

    gmail.search = original
    vi.setSystemTime(start + 5 * MINUTE)
    script.checkNewMail()
    expect(bodies().map(b => b.id)).toEqual([`gmail:${ACCOUNT}:first`])
    expect(properties.get('masc_mail_checked_at')).toBe(String(start + 5 * MINUTE))
  })

  it('reads every page before advancing the last successful check', () => {
    const { script, threads, bodies, properties, gmail } = account(buildAppsScriptExample(URL_))
    script.checkNewMail()
    vi.setSystemTime(start + 5 * MINUTE)
    for (let i = 0; i < 41; i++) {
      threads.push({ link: 'thread-' + i, messages: [{ id: String(i), at: start - 4 * MINUTE, inbox: true }] })
    }
    const original = gmail.search
    gmail.search = (query, offset, limit) => {
      if (offset > 0) throw new Error('Temporary search failure')
      return original(query, offset, limit)
    }
    expect(() => script.checkNewMail()).toThrow('Temporary search failure')
    expect(properties.get('masc_mail_checked_at')).toBe(String(start))

    gmail.search = original
    vi.setSystemTime(start + 10 * MINUTE)
    const before = bodies().length
    script.checkNewMail()
    expect(bodies().slice(before).map(b => b.id)).toEqual(threads.map((_, i) => `gmail:${ACCOUNT}:${i}`))
    expect(properties.get('masc_mail_checked_at')).toBe(String(start + 10 * MINUTE))
  })

  it('gives every calendar change its own id, because two changes say the same thing', () => {
    const { script, bodies } = account(buildAppsScriptExample(URL_, 'secret'))
    script.onCalendarChanged({ calendarId: ACCOUNT })
    script.onCalendarChanged({ calendarId: ACCOUNT })
    const changes = bodies()
    expect(changes.map(b => [b.kind, b.detail.calendar_id])).toEqual([
      ['calendar_changed', ACCOUNT],
      ['calendar_changed', ACCOUNT],
    ])
    expect(new Set(changes.map(b => b.id)).size).toBe(2)
  })

  it('leaves one trigger per handler however often installTriggers runs, and keeps the project\'s other triggers', () => {
    const { script, triggers, deleted, trigger } = account(buildAppsScriptExample(URL_, 'secret'))
    triggers.push(trigger('somethingElse'))
    script.installTriggers()
    script.installTriggers()
    expect(triggers.map(t => t.handler).sort()).toEqual(['checkNewMail', 'onCalendarChanged', 'somethingElse'])
    expect(deleted.map(t => t.handler).sort()).toEqual(['checkNewMail', 'onCalendarChanged'])
  })
})
