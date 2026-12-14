// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function card(tool: string, raw: unknown) {
  const result = connectorResult(tool, JSON.stringify(raw))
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

  it('selects a layer and uses the documented parent offset, not its absolute position', () => {
    const rect = { x: 10, y: 20, width: 100, height: 500 }
    const view = render(card('figma_get_node', {
      id: 'a', type: 'FRAME', name: 'Poster', absoluteBoundingBox: rect, layoutMode: 'HORIZONTAL', itemSpacing: 0,
      children: [{ name: 'Circle', opacity: 0.75, absoluteBoundingBox: { ...rect, x: 15, y: 30 },
        fills: [{ type: 'SOLID', color: { r: 0, g: 0, b: 0 } }] }],
    }))
    expect(view.getByText('가로 · 간격 0px')).toBeTruthy()
    const layer = within(view.getByRole('group', { name: '레이어 선택' })).getByRole('button')
    fireEvent.click(layer)
    expect(view.getByRole('status').textContent).toContain('X 5 · Y 10')
    expect(view.getByText('레이어 불투명도 75%')).toBeTruthy()
    fireEvent.click(layer)
    expect(view.queryByRole('status')).toBeNull()
  })
})
