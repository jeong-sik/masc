import { asRecord, asString } from '../../lib/json-coerce'
import { hasError, list, meta, operations, serviceLink, single, type ConnectorItem, type Registration, type Row, type Template } from './connector-model'

const responses = new Map([
  ['accepted', '참석'], ['declined', '불참'], ['tentative', '미정'], ['needsAction', '미응답'],
])
export interface Agenda {
  readonly day: string
  readonly time: string
  readonly range?: boolean
  readonly zone?: string
  readonly myReply?: string
  readonly guests: readonly { name: string; reply?: string; optional: boolean; resource: boolean }[]
  readonly omitted: boolean
  readonly meet: string | null
  readonly documents: readonly { name: string; href: string | null }[]
  readonly repeat: boolean
}

const dayKey = new Intl.DateTimeFormat('sv-SE', { year: 'numeric', month: '2-digit', day: '2-digit' })
const clock = new Intl.DateTimeFormat('ko-KR', { hourCycle: 'h23', hour: '2-digit', minute: '2-digit' })

function day(value: string) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return
  const d = new Date(value)
  return Number.isFinite(d.valueOf()) && d.toISOString().slice(0, 10) === value ? d : undefined
}

// Calendar all-day dates are civil dates. Applying the browser time zone
// here would move a date to the previous day in some workspaces.
function dates(start: string, end?: string) {
  const first = day(start)
  const last = end && day(end)
  if (!first || (end && (!last || last <= first))) return
  if (last) last.setUTCDate(last.getUTCDate() - 1)
  const through = last && last.toISOString().slice(0, 10)
  return { day: start, range: !!through && through !== start, time: through && through !== start ? `종일 · ${start} – ${through}` : '종일' }
}

function moment(raw: string, zone?: string) {
  const parts = /^(\d{4}-\d\d-\d\d)T([01]\d|2[0-3]):([0-5]\d)(?::[0-5]\d(?:\.\d+)?)?(Z|[+-]\d\d:\d\d)?$/.exec(raw)
  if (!parts || !day(parts[1]!)) return
  if (!parts[4]) {
    // A wall time supplied with an IANA zone cannot be safely interpreted
    // as a browser-local instant. Keep its given date and time together.
    if (!zone) return
    try { new Intl.DateTimeFormat('ko-KR', { timeZone: zone }) } catch { return }
    return { day: parts[1]!, time: parts[2] + ':' + parts[3], zone, ms: null }
  }
  const date = new Date(raw)
  if (!Number.isFinite(date.valueOf())) return
  return { day: dayKey.format(date), time: clock.format(date), zone: clock.resolvedOptions().timeZone, ms: date.valueOf() }
}

function times(start: string, end?: string, startZone?: string, endZone?: string) {
  const first = moment(start, startZone)
  const last = end ? moment(end, endZone ?? startZone) : undefined
  if (!first || (end && !last)) return
  if (!last) return { day: first.day, time: first.time, zone: first.zone }
  if (first.ms !== null && last.ms !== null && last.ms < first.ms) return
  const other = last.day === first.day ? '' : last.day + ' '
  const time = last.zone === first.zone ? `${first.time} – ${other}${last.time}`
    : `${first.time} ${first.zone} – ${other}${last.time}`
  return { day: first.day, time, zone: last.zone }
}

function human(person: Row | null) {
  if (!person || hasError(person)) return
  return asString(person.displayName) ?? asString(person.display_name) ?? asString(person.email)
}

function meeting(row: Row) {
  if (row.status === 'cancelled') return null
  const conference = asRecord(row.conferenceData)
  const links = !hasError(conference) && Array.isArray(conference?.entryPoints)
    ? conference.entryPoints.map(asRecord).filter(p => p?.entryPointType === 'video' && !hasError(p)).map(p => p?.uri) : []
  for (const raw of [row.hangoutLink, row.hangout_link, ...links]) {
    const href = serviceLink(raw, 'meet.google.com')
    if (href && new URL(href).pathname.length > 1) return href
  }
  return null
}

function event(row: Row): ConnectorItem | null {
  const title = asString(row.summary) ?? asString(row.display_title)
  const begin = asRecord(row.start)
  const finish = asRecord(row.end)
  if (!title || !asString(row.id) || hasError(begin) || hasError(finish)) return null
  const unset = row.endTimeUnspecified === true || row.end_time_unspecified === true
  const first = asString(begin?.date ?? row.start_date)
  const last = asString(finish?.date ?? row.end_date)
  const start = first ?? asString(begin?.dateTime ?? row.start)
  const end = unset ? undefined : last ?? asString(finish?.dateTime ?? row.end)
  if (!start || (begin?.date && begin.dateTime) || (finish?.date && finish.dateTime)) return null
  const when = first ? dates(start, end) : times(start, end, asString(begin?.timeZone), asString(finish?.timeZone))
  if (!when) return null

  const guests = Array.isArray(row.attendees) ? row.attendees.flatMap(raw => {
    const guest = asRecord(raw)
    const name = human(guest)
    if (!guest || !name) return []
    const reply = responses.get(asString(guest.responseStatus ?? guest.response_status) ?? '')
    return [{ name, reply, optional: guest.optional === true, resource: guest.resource === true }]
  }) : []
  const documents = Array.isArray(row.attachments) ? row.attachments.flatMap(raw => {
    const file = asRecord(raw)
    const name = asString(file?.title)
    return name && !hasError(file) ? [{
      name, href: serviceLink(file?.fileUrl ?? file?.file_url, 'drive.google.com', 'docs.google.com'),
    }] : []
  }) : []
  const omitted = row.attendeesOmitted === true || row.attendees_omitted === true
  return {
    kind: 'event', title,
    href: serviceLink(row.htmlLink ?? row.display_url ?? row.url, 'calendar.google.com', 'www.google.com'),
    metadata: meta({
      start, end: first ? undefined : end, endExclusive: first ? end : undefined,
      organizer: human(asRecord(row.organizer)), status: row.status, location: row.location,
      guests: guests.map(guest => guest.name).join(', '),
    }),
    bodyText: asString(row.description),
    agenda: {
      ...when, time: unset ? when.time + ' · 종료 미정' : when.time,
      guests, documents, omitted, meet: meeting(row),
      myReply: responses.get(asString(row.my_response_status) ?? ''),
      repeat: !!asString(row.recurringEventId ?? row.recurring_event_id)
        || (Array.isArray(row.recurrence) && row.recurrence.length > 0),
    },
  }
}

const events: Template['decode'] = (value, row) => list(row?.items ?? row?.events ?? value, event)
const batch: Template['decode'] = (_, row) => list(row?.responses, event)
const registration = (operation: string, decode: Template['decode']) => ({ service: 'googlecalendar' as const, operation, decode })
export const calendarTemplates: Registration[] = [
  ...operations('googlecalendar', ['list_events', 'search_events', 'search'], '일정', events),
  ...operations('googlecalendar', ['get_event', 'read_event', 'fetch'], '일정 상세', single(event)),
  ...operations('googlecalendar', ['batch_read_event'], '일정 목록', batch),
  ['google_calendar_search_events', registration('일정', events)],
  ['google_calendar_search', registration('일정', events)],
  ['google_calendar_read_event', registration('일정 상세', single(event))],
  ['google_calendar_fetch', registration('일정 상세', single(event))],
  ['google_calendar_batch_read_event', registration('일정 목록', batch)],
]
