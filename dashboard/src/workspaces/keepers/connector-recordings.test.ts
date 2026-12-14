// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function card(tool: string, raw: unknown, input?: unknown) {
  const result = connectorResult(tool, JSON.stringify(raw), input)
  if (!result) throw new Error('No media result')
  return html`<${ConnectorOutput} result=${result}>Original<//>`
}

const spotify = 'https://open.spotify.com/'
const image = 'https://i.scdn.co/image/album'
const track = {
  type: 'track', id: 'A', name: 'Gate', duration_ms: 142000, external_urls: { spotify: spotify + 'track/A' },
  album: { name: 'Exhibit', release_date: '2024', images: [{ url: image }], external_urls: { spotify: spotify + 'album/B' } },
  artists: [{ name: 'Duo', id: 'artist1', external_urls: { spotify: spotify + 'artist/artist1' } }],
  explicit: true, track_number: 1, disc_number: 2,
}

describe('Studio recordings and art direction', () => {
  afterEach(cleanup)

  it('retains playlist gaps, prefers current items, keeps track, artist and album URLs distinct and requests covers only by choice', () => {
    const view = render(card('spotify_get_playlist_items', { items: [
      { item: track, track: { name: 'Outdated' } }, { item: null, track },
      { track: { type: 'episode', name: 'Stage', show: { name: 'Behind', publisher: 'Host' }, duration_ms: 3723000 } },
    ] }))
    expect(view.queryByText('Outdated')).toBeNull()
    expect(view.getAllByRole('listitem')).toHaveLength(3)
    expect(view.getByText('1:02:03')).toBeTruthy()
    expect(view.getByText('Host')).toBeTruthy()
    expect(view.getByText('2024')).toBeTruthy()
    for (const [title, path] of [['Gate', 'track/A'], ['Duo', 'artist/artist1'], ['Exhibit', 'album/B']]) {
      expect(view.getByRole('link', { name: title }).getAttribute('href')).toBe(spotify + path)
    }
    fireEvent.click(view.getByRole('button', { name: 'Gate 곡 정보' }))
    expect(view.getByText('디스크 2')).toBeTruthy()
    expect(view.getByText('트랙 1')).toBeTruthy()
    expect(view.container.querySelector('img')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Exhibit 표지 불러오기' }))
    expect(view.getByRole('img').getAttribute('src')).toBe(image)
    view.rerender(card('spotify_get_track', { ...track, album: { name: 'Another', images: [{ url: image + 'new' }] } }))
    expect(view.container.querySelector('img')).toBeNull()
  })

  it('retains playlist offsets through unavailable entries and nested track pages', () => {
    const page = { offset: 50, items: [{ item: track }, { item: null }, { item: { ...track, name: 'Final' } }] }
    for (const [tool, raw] of [['spotify_get_playlist_items', page], ['spotify_get_playlist_tracks', { tracks: page }]] as const) {
      const view = render(card(tool, raw))
      const rows = view.getAllByRole('listitem')
      for (const [index, row] of rows.entries()) expect(within(row).getByText(String(index + 51))).toBeTruthy()
      expect(rows[1]?.textContent).toContain('불러올 수 없는 항목')
      view.unmount()
    }
  })

  it.each(['HORIZONTAL', 'VERTICAL'])('marks distributed %s spacing as automatic', layoutMode => {
    const frame = { id: '1:1', name: 'Header', type: 'FRAME', layoutMode, itemSpacing: 0 }
    const view = render(card('figma_get_node', { ...frame, primaryAxisAlignItems: 'SPACE_BETWEEN' }))
    expect(view.getByText(/자동 간격/)).toBeTruthy()
    expect(view.queryByText(/간격 0px/)).toBeNull()
    view.rerender(card('figma_get_node', { ...frame, primaryAxisAlignItems: 'MIN' }))
    expect(view.getByText(/간격 0px/)).toBeTruthy()
  })

  it('hides mismatched track and video links and never treats a lookalike image host as artwork', () => {
    const view = render(card('spotify_get_track', {
      ...track, id: 'Z', album: { images: [{ url: 'https://i.scdn.co.example.org/other' }] },
    }))
    expect(view.queryByRole('link', { name: 'Gate' })).toBeNull()
    expect(view.queryByRole('button', { name: /표지 불러오기/ })).toBeNull()
    view.rerender(card('youtube_list_videos', { items: [{
      id: 'abcdefghijk', snippet: { title: 'Clip', thumbnails: { high: { url: 'https://i.ytimg.com/vi/00000000000/hqdefault.jpg' } } },
      statistics: { viewCount: '0', commentCount: '12', likeCount: '5' }, contentDetails: { duration: 'PT1H2M3S' },
    }] }))
    expect(view.queryByRole('button', { name: /썸네일/ })).toBeNull()
    expect(view.getByText('1:02:03')).toBeTruthy()
    expect(view.getByText('조회 수 0')).toBeTruthy()
    expect(view.getByText('좋아요 5')).toBeTruthy()
    expect(view.container.querySelector('iframe')).toBeNull()
  })

  it('uses the supplied Apple artwork template and falls back on image failure', () => {
    const view = render(card('applemusic_get_songs', { data: [{ attributes: {
      name: 'Day', artistName: 'Wind', trackNumber: 2, genreNames: ['Soul'], albumName: 'Door',
      artwork: { url: 'https://is1-ssl.mzstatic.com/image/thumb/1/{w}x{h}bb.jpg', width: 300, height: 300 },
    } }] }))
    expect(view.container.querySelector('img')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Door 표지 불러오기' }))
    const cover = view.getByRole('img')
    expect(cover.getAttribute('src')).toBe('https://is1-ssl.mzstatic.com/image/thumb/1/300x300bb.jpg')
    expect(cover.getAttribute('referrerpolicy')).toBe('no-referrer')
    fireEvent.error(cover)
    expect(view.getByRole('status')).toBeTruthy()
    expect(view.getByText('Day')).toBeTruthy()
  })

  it.each([
    ['spotify_get_tracks', { tracks: [
      { ...track, name: 'Hour', duration_ms: 3600000 }, { ...track, name: 'Later', duration_ms: 120900 },
      { ...track, name: 'Earlier', duration_ms: 120100 }, { ...track, name: 'Zero', duration_ms: 0 },
    ] }, ['Zero', 'Earlier', 'Later', 'Hour']],
    ['applemusic_get_songs', { data: [
      { attributes: { name: 'Hour', artistName: 'Band', durationInMillis: 3600000 } },
      { attributes: { name: 'Short', artistName: 'Band', durationInMillis: 120000 } },
    ] }, ['Short', 'Hour']],
    ['youtube_list_videos', { items: [
      { id: 'abcdefghijk', snippet: { title: 'Hour' }, contentDetails: { duration: 'PT1H' } },
      { id: 'lmnopqrstuv', snippet: { title: 'Short' }, contentDetails: { duration: 'PT2M' } },
    ] }, ['Short', 'Hour']],
  ] as const)('orders %s by exact playback length without changing the displayed time', (tool, value, order) => {
    const view = render(card(tool, value))
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    const header = table.getByRole('columnheader', { name: /길이/ })
    const sort = within(header).getByRole('button')
    fireEvent.click(sort)
    if (header.getAttribute('aria-sort') === 'descending') fireEvent.click(sort)
    expect(header.getAttribute('aria-sort')).toBe('ascending')
    const titles = () => table.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[0]?.textContent)
    expect(titles()).toEqual(order)
    expect(table.getByText('1:00:00')).toBeTruthy()
    expect(table.getAllByText('2:00').length).toBeGreaterThan(0)
    fireEvent.click(sort)
    expect(titles()).toEqual([...order].reverse())
  })

  it('keeps missing lengths last in both directions and preserves playlist order for ties and cards', () => {
    const titles = ['Unknown', 'Twin B', 'Zero', '불러올 수 없는 항목', 'Twin A', 'Long']
    const view = render(card('spotify_get_playlist_items', { offset: 50, items: [
      { item: { ...track, name: 'Unknown', duration_ms: undefined } }, { item: { ...track, name: 'Twin B', duration_ms: 9000 } },
      { item: { ...track, name: 'Zero', duration_ms: 0 } }, { item: null },
      { item: { ...track, name: 'Twin A', duration_ms: 9000 } }, { item: { ...track, name: 'Long', duration_ms: 17000 } },
    ] }))
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    const header = table.getByRole('columnheader', { name: /길이/ })
    const sort = within(header).getByRole('button')
    const order = () => table.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[0]?.textContent)
    expect(order()).toEqual(titles)
    const orders = new Map<string | null, ReturnType<typeof order>>()
    for (let i = 0; i < 2; i++) {
      fireEvent.click(sort)
      orders.set(header.getAttribute('aria-sort'), order())
    }
    expect(orders.get('ascending')).toEqual(['Zero', 'Twin B', 'Twin A', 'Long', 'Unknown', '불러올 수 없는 항목'])
    expect(orders.get('descending')).toEqual(['Long', 'Twin B', 'Twin A', 'Zero', 'Unknown', '불러올 수 없는 항목'])
    fireEvent.click(sort)
    expect(order()).toEqual(titles)
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    for (const [index, row] of view.getAllByRole('listitem').entries()) {
      expect(within(row).getByText(String(index + 51))).toBeTruthy()
      expect(row.textContent).toContain(titles[index])
    }
  })

  it('keeps a decoded layer selected only at its original position in the same frame and file', () => {
    const rect = { x: 10, y: 20, width: 100, height: 500 }
    const layer = { id: '1:2', name: 'Circle', absoluteBoundingBox: { ...rect, x: 15, y: 30 },
      fills: [{ type: 'SOLID', color: { r: 0, g: 0, b: 0 } }] }
    const other = { ...layer, id: '1:3' }
    const frame = { id: '1:1', type: 'FRAME', name: 'Poster', absoluteBoundingBox: rect, children: [layer, other] }
    const result = (node = frame, fileKey = 'fileA') => card('figma_get_node', node, { fileKey })
    const view = render(result())
    const buttons = () => within(view.getByRole('group', { name: '레이어 선택' })).getAllByRole('button')
    for (const change of [
      result({ ...frame, id: '2:1' }), result(frame, 'fileB'), result({ ...frame, children: [other] }),
      result({ ...frame, children: [other, layer] }),
      result({ ...frame, children: [{ ...layer, absoluteBoundingBox: { ...rect, x: 19 } }, other] }),
    ]) {
      fireEvent.click(buttons()[0]!)
      view.rerender(result())
      expect(buttons()[0]?.getAttribute('aria-pressed')).toBe('true')
      expect(buttons()[1]?.getAttribute('aria-pressed')).toBe('false')
      expect(view.getByRole('status').textContent).toContain('X 5 · Y 10')
      view.rerender(change)
      expect(view.queryByRole('status')).toBeNull()
      view.rerender(result())
      expect(view.queryByRole('status')).toBeNull()
    }
  })

  it('selects a layer and uses the documented parent offset, not its absolute position', () => {
    const rect = { x: 10, y: 20, width: 100, height: 500 }
    const node = {
      id: 'a', type: 'FRAME', name: 'Poster', absoluteBoundingBox: rect, layoutMode: 'HORIZONTAL', itemSpacing: 0,
      children: [{ name: 'Circle', opacity: 0.75, absoluteBoundingBox: { ...rect, x: 15, y: 30 },
        fills: [{ type: 'SOLID', color: { r: 0, g: 0, b: 0 } }] }],
    }
    const view = render(card('figma_get_node', node))
    expect(view.getByText('가로 · 간격 0px')).toBeTruthy()
    const layer = within(view.getByRole('group', { name: '레이어 선택' })).getByRole('button')
    fireEvent.click(layer)
    view.rerender(card('figma_get_node', node))
    expect(view.getByRole('status').textContent).toContain('X 5 · Y 10')
    expect(view.getByText('레이어 불투명도 75%')).toBeTruthy()
    fireEvent.click(layer)
    expect(view.queryByRole('status')).toBeNull()
    fireEvent.click(layer)
    view.rerender(card('figma_get_node', { ...node, children: [{ ...node.children[0], opacity: 0.5 }] }))
    expect(view.queryByRole('status')).toBeNull()
  })
})
