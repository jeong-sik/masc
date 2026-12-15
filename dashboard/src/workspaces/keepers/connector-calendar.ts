import { googleCollection, googleRows } from './connector-google'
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
  readonly wallZones?: { readonly start?: string; readonly end?: string }
  readonly calendarReply?: string
  readonly guests: readonly { name: string; reply?: string; optional: boolean; resource: boolean }[]
  readonly omitted: boolean
  readonly meet: string | null
  readonly documents: readonly { name: string; href: string | null }[]
  readonly repeat: boolean
}

const dayKey = new Intl.DateTimeFormat('sv-SE', { year: 'numeric', month: '2-digit', day: '2-digit' })
const hours = { hourCycle: 'h23', hour: '2-digit', minute: '2-digit' } as const
const clock = new Intl.DateTimeFormat('ko-KR', hours)
const withOffset = new Intl.DateTimeFormat('ko-KR', { ...hours, timeZoneName: 'shortOffset' })

// A whole meeting can fit inside either copy of the repeated hour. Only
// add the offset when a second instant really maps to this local time.
function repeatedTime(date: Date) {
  const offset = date.getTimezoneOffset()
  return [-1, 1].some(direction => {
    const other = new Date(date.valueOf() + direction * 86_400_000).getTimezoneOffset()
    return other !== offset && new Date(date.valueOf() + (other - offset) * 60_000).getTimezoneOffset() === other
  })
}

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
  const time = (repeatedTime(date) ? withOffset : clock).format(date)
  return { day: dayKey.format(date), time, zone: clock.resolvedOptions().timeZone, ms: date.valueOf() }
}

function times(start: string, end?: string, startZone?: string, endZone?: string) {
  const first = moment(start, startZone)
  const last = end ? moment(end, endZone ?? startZone) : undefined
  if (!first || (end && !last)) return
  const wallZones = {
    start: first.ms === null ? first.zone : undefined,
    end: last?.ms === null ? last.zone : undefined,
  }
  if (!last) return { day: first.day, time: first.time, zone: first.zone, wallZones }
  if (first.ms !== null && last.ms !== null && last.ms < first.ms) return
  if (first.ms === null && last.ms === null && first.zone === last.zone && end) {
    // Compare only the recorded wall times. No UTC offset is implied.
    const wall = (value: string) => value.length === 16 ? value + ':00' : value.replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '')
    if (wall(end) < wall(start)) return
  }
  const other = last.day === first.day ? '' : last.day + ' '
  if (first.ms !== null && last.ms !== null
    && new Date(first.ms).getTimezoneOffset() !== new Date(last.ms).getTimezoneOffset()) {
    // The clock can move backwards mid-event. Name both offsets.
    return { day: first.day, time: `${withOffset.format(first.ms)} – ${other}${withOffset.format(last.ms)}`, zone: first.zone }
  }
  const time = last.zone === first.zone ? `${first.time} – ${other}${last.time}`
    : `${first.time} ${first.zone} – ${other}${last.time}`
  return { day: first.day, time, zone: last.zone, wallZones }
}

function human(person: Row | null) {
  if (!person || hasError(person)) return
  return asString(person.displayName) ?? asString(person.display_name) ?? asString(person.email)
}

function verifiedLink(values: unknown[], hosts: string[], identity: (url: URL) => string | undefined) {
  let target: string | undefined
  let href: string | null = null
  for (const value of values) {
    if (value == null || (typeof value === 'string' && !value.trim())) continue
    if (typeof value !== 'string' || !/^https:\/\/[a-z\d.-]+(?::443)?\//i.test(value) || /[\\\s]/.test(value)) return null
    const link = serviceLink(value, ...hosts)
    if (!link) return null
    const key = identity(new URL(link))
    if (!key || (target && key !== target)) return null
    target = key
    href ??= link
  }
  return href
}

function eventLink(row: Row) {
  return verifiedLink([row.htmlLink, row.display_url, row.web_link, row.url],
    ['calendar.google.com', 'www.google.com'], url => {
      const ids = url.searchParams.getAll('eid')
      if (/^\/calendar\/(?:u\/\d+\/)?event\/?$/.test(url.pathname)) return ids.length === 1 ? ids[0] : undefined
      const id = /^\/calendar\/(?:u\/\d+\/)?r\/eventedit\/([\w=-]+)\/?$/.exec(url.pathname)?.[1]
      return ids.length === 0 || (ids.length === 1 && ids[0] === id) ? id : undefined
    })
}

function meeting(row: Row) {
  if (row.status === 'cancelled') return null
  const conference = asRecord(row.conferenceData)
  const links = !hasError(conference) && Array.isArray(conference?.entryPoints)
    ? conference.entryPoints.map(asRecord).filter(p => p?.entryPointType === 'video' && !hasError(p)).map(p => p?.uri) : []
  return verifiedLink([row.hangoutLink, row.hangout_link, ...links], ['meet.google.com'],
    url => /^\/([a-z]{3}-[a-z]{4}-[a-z]{3})\/?$/.exec(url.pathname)?.[1])
}

function eventTime(row: Row) {
  const begin = asRecord(row.start)
  const finish = asRecord(row.end)
  if (hasError(begin) || hasError(finish)) return null
  const unset = row.endTimeUnspecified === true || row.end_time_unspecified === true
  const first = asString(begin?.date ?? row.start_date)
  const last = asString(finish?.date ?? row.end_date)
  const start = first ?? asString(begin?.dateTime ?? row.start)
  const end = unset ? undefined : last ?? asString(finish?.dateTime ?? row.end)
  if (!start || (begin?.date && begin.dateTime) || (finish?.date && finish.dateTime)) return null
  if (!unset && !end && (row.end != null || row.end_date != null)) return null
  const when = first ? dates(start, end) : times(start, end, asString(begin?.timeZone), asString(finish?.timeZone))
  return when ? { when, first, start, end, unset } : null
}

function event(row: Row): ConnectorItem | null {
  const title = asString(row.summary) ?? asString(row.display_title)
  const timing = eventTime(row)
  if (!title || !asString(row.id) || !timing) return null
  const { when, first, start, end, unset } = timing

  // Both search and detail RSVP fields describe this calendar copy, which may be shared.
  const calendarReplies = new Set<string>()
  const explicit = responses.get(asString(row.my_response_status) ?? '')
  if (explicit) calendarReplies.add(explicit)
  const guests = Array.isArray(row.attendees) ? row.attendees.flatMap(raw => {
    const guest = asRecord(raw)
    if (!guest || hasError(guest)) return []
    const reply = responses.get(asString(guest.responseStatus ?? guest.response_status) ?? '')
    if (reply && (guest.self === true || guest.is_self === true)
      && guest.self !== false && guest.is_self !== false) calendarReplies.add(reply)
    const name = human(guest) ?? (reply && '이름 미제공')
    if (!name) return []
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
    || (row.attendees != null && (!Array.isArray(row.attendees) || row.attendees.length !== guests.length))
  return {
    kind: 'event', title,
    href: eventLink(row),
    metadata: meta({
      start, end: first ? undefined : end, endExclusive: first ? end : undefined,
      organizer: human(asRecord(row.organizer)), status: row.status, location: row.location,
      guests: guests.map(guest => guest.name).join(', '),
    }),
    bodyText: asString(row.description),
    // A plain invitation can put its meeting URL in <https://…>.
    bodyFormat: /<(?!https?:\/\/)[a-z][^>]*>/i.test(asString(row.description) ?? '') ? 'html' : undefined,
    agenda: {
      ...when, time: unset ? when.time + ' · 종료 미정' : when.time,
      guests, documents, omitted, meet: meeting(row),
      calendarReply: calendarReplies.size === 1 ? [...calendarReplies][0] : undefined,
      repeat: !!asString(row.recurringEventId ?? row.recurring_event_id)
        || (Array.isArray(row.recurrence) && row.recurrence.length > 0),
    },
  }
}

const events: Template['decode'] = (value, row) => list(row?.items ?? row?.events ?? value, event)
const batch: Template['decode'] = (_, row) => {
  if (!Array.isArray(row?.responses)) return null
  // Only the batch tool declares a per-event error alternative. Other failures
  // and malformed events must still fall back to the original record.
  const records = row.responses.filter(raw => {
    const entry = asRecord(raw)
    return !entry || !asString(entry.error) || (entry.detail != null && typeof entry.detail !== 'string')
      || Object.keys(entry).some(key => key !== 'error' && key !== 'detail')
  })
  const unreadCount = row.responses.length - records.length
  if (unreadCount && !records.length) return null
  const result = list(records, event)
  if (!result || !unreadCount) return result
  const page = { more: false, incomplete: true, unreadCount }
  return { ...result, page }
}
const registration = (operation: string, decode: Template['decode']) => ({ service: 'googlecalendar' as const, operation, decode })
const suggestions: Template['decode'] = (_, row) => {
  if (!row || (row.omittedAttendees != null && !Array.isArray(row.omittedAttendees))) return null
  const slots = list(googleRows(row, 'timeSlots', ['omittedAttendees']), slot => {
    const timing = eventTime({ start: slot.start ?? slot.startTime, end: slot.end ?? slot.endTime })
    if (!timing?.end) return null
    const { when, start, end, first } = timing
    return { kind: 'event', title: '추천 시간', href: null,
      metadata: meta({ start, end: first ? undefined : end, endExclusive: first ? end : undefined }),
      agenda: { ...when, guests: [], documents: [], omitted: false, meet: null, repeat: false } }
  })
  const skipped = row.omittedAttendees?.length
  return slots && { ...slots, emptyLabel: '추천 시간이 없습니다.',
    note: skipped ? '참석자 ' + skipped + '명의 일정을 확인하지 못했습니다.' : undefined }
}

function calendar(row: Row): ConnectorItem | null {
  const title = asString(row.summary)
  if (!asString(row.id) || !title) return null
  return { kind: 'reference', title, href: null, metadata: meta({ timeZone: row.timeZone }),
    excerpt: asString(row.description) }
}

export const calendarTemplates: Registration[] = [
  ...operations('googlecalendar', ['list_calendars'], '캘린더', googleCollection('calendars', calendar)),
  ...operations('googlecalendar', ['suggest_time'], '추천 시간', suggestions),
  ...operations('googlecalendar', ['list_events', 'search_events', 'search'], '일정', events),
  ...operations('googlecalendar', ['get_event', 'read_event', 'fetch'], '일정 상세', single(event)),
  ...operations('googlecalendar', ['batch_read_event'], '일정 목록', batch),
  ['google_calendar_search_events', registration('일정', events)],
  ['google_calendar_search', registration('일정', events)],
  ['google_calendar_read_event', registration('일정 상세', single(event))],
  ['google_calendar_fetch', registration('일정 상세', single(event))],
  ['google_calendar_batch_read_event', registration('일정 목록', batch)],
]
