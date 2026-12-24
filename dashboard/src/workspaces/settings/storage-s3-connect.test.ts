import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { SharedFolder } from '../shared-storage'
import { SharedStoragePanel } from './shared-storage-panel'
import { registerS3Bucket, testS3Bucket } from './storage-grants'

const r2Folder: SharedFolder = {
  backend: 'S3',
  s3: {
    provider: 'CLOUDFLARE_R2',
    endpoint: 'https://acct123.r2.cloudflarestorage.com',
    region: 'auto',
    bucket: 'studio-assets',
    prefix: 'team',
    pathStyle: true,
    accessKeyHint: '****0001',
  },
  name: 'r2-studio',
  path: 's3://studio-assets/team',
  revision: 'rev-r2-1',
  directoryVerified: true,
  grants: [],
  laneGrants: [], volume: null,
}

function reply(data: unknown, status = 200) {
  return new Response(JSON.stringify({ data }), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function setupHost(initialFolders: SharedFolder[] = []) {
  const state = {
    folders: [...initialFolders],
    writes: [] as Array<{ readonly op: string; readonly variables: Record<string, unknown> }>,
    connectReply: () => reply({ registerSharedStorageS3: { outcome: 'CONNECTED', detail: null } }),
    probeReply: () => reply({ testSharedStorageS3: { outcome: 'REACHABLE', detail: null } }),
    removeReply: () => reply({ removeSharedStorage: 'REMOVED' }),
  }
  vi.stubGlobal('fetch', async (request: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(request), 'http://localhost')
    if (url.pathname !== '/graphql') return reply(null, 404)
    if (init?.method === 'POST') {
      const body = JSON.parse(String(init.body)) as {
        readonly query?: string
        readonly variables: Record<string, unknown>
      }
      if (body.query?.includes('registerSharedStorageS3')) {
        state.writes.push({ op: 'connect_s3', variables: body.variables })
        return state.connectReply()
      }
      if (body.query?.includes('testSharedStorageS3')) {
        state.writes.push({ op: 'test_s3', variables: body.variables })
        return state.probeReply()
      }
      if (body.query?.includes('removeSharedStorage')) {
        state.writes.push({ op: 'remove', variables: body.variables })
        return state.removeReply()
      }
    }
    return reply({
      sharedStorage: state.folders,
      sharedStorageAddons: [],
      sharedStoragePresets: [],
    })
  })
  return state
}

describe('S3 / Cloudflare R2 shared storage UI', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  it('connects a Cloudflare R2 bucket via Account ID, renders masked metadata, probes on demand, and removes with CAS', async () => {
    const server = setupHost([])
    server.connectReply = () => {
      server.folders = [r2Folder]
      return reply({ registerSharedStorageS3: { outcome: 'CONNECTED', detail: null } })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'S3 · Cloudflare R2 버킷 연결' }))
    fireEvent.click(section.getByRole('button', { name: /버킷 연결 추가/ }))

    const form = within(view.getByRole('form', { name: 'S3 버킷 연결 설정' }))
    fireEvent.input(form.getByRole('textbox', { name: 'Cloudflare Account ID' }), { target: { value: 'ACCT123' } })
    fireEvent.input(form.getByRole('textbox', { name: '버킷 이름' }), { target: { value: 'studio-assets' } })
    fireEvent.input(form.getByRole('textbox', { name: '접두사 경로 (선택)' }), { target: { value: 'team' } })
    fireEvent.input(form.getByRole('textbox', { name: '공유 저장소 이름' }), { target: { value: 'r2-studio' } })
    fireEvent.input(form.getByRole('textbox', { name: 'Access Key ID' }), { target: { value: 'TESTKEYID00000000001' } })
    fireEvent.input(form.getByLabelText('Secret Access Key'), { target: { value: 'test-secret-r2-ui-0001' } })

    expect(form.getByText('https://acct123.r2.cloudflarestorage.com')).toBeTruthy()
    expect(form.getByText('s3://studio-assets/team')).toBeTruthy()

    fireEvent.click(form.getByRole('button', { name: '연결 테스트 및 등록' }))
    await view.findByText(/r2-studio \(s3:\/\/studio-assets\/team\) 버킷을 연결했습니다/)
    await waitFor(() => expect(view.queryByRole('form', { name: 'S3 버킷 연결 설정' })).toBeNull())
    expect(server.writes[0]).toEqual({
      op: 'connect_s3',
      variables: {
        name: 'r2-studio',
        provider: 'CLOUDFLARE_R2',
        endpoint: 'https://acct123.r2.cloudflarestorage.com',
        region: 'auto',
        bucket: 'studio-assets',
        prefix: 'team',
        pathStyle: true,
        accessKeyId: 'TESTKEYID00000000001',
        secretAccessKey: 'test-secret-r2-ui-0001',
      },
    })

    // Verify rendered S3 card displays provider badge, masked key hint, and never the raw secret.
    const card = within(view.getByRole('article', { name: 'r2-studio' }))
    expect(card.getByText('Cloudflare R2')).toBeTruthy()
    expect(card.getByText('자격 증명 확인됨')).toBeTruthy()
    expect(card.getByText('****0001')).toBeTruthy()
    expect(view.container.textContent).not.toContain('test-secret-r2-ui-0001')

    // On-demand SigV4 probe.
    fireEvent.click(card.getByRole('button', { name: 'r2-studio 연결 확인' }))
    await view.findByText(/r2-studio 버킷 연결과 SigV4 인증이 정상 확인되었습니다/)
    expect(server.writes[1]).toEqual({ op: 'test_s3', variables: { storage: 'r2-studio' } })

    // Reopening the form must have cleared prior secret input.
    fireEvent.click(section.getByRole('button', { name: /버킷 연결 추가/ }))
    const reopened = within(view.getByRole('form', { name: 'S3 버킷 연결 설정' }))
    expect((reopened.getByLabelText('Secret Access Key') as HTMLInputElement).value).toBe('')
    fireEvent.click(reopened.getByRole('button', { name: '취소' }))

    // Two-step CAS removal deletes registration and mentions 0600 credentials cleanup.
    server.removeReply = () => {
      server.folders = []
      return reply({ removeSharedStorage: 'REMOVED' })
    }
    fireEvent.click(card.getByRole('button', { name: 'r2-studio 연결 해제' }))
    const confirm = within(view.getByRole('region', { name: 'r2-studio 연결 해제 확인' }))
    expect(confirm.getByText(/0600/)).toBeTruthy()
    fireEvent.click(confirm.getByRole('button', { name: '해제 확인' }))
    await view.findByText(/r2-studio 공유 폴더 연결을 해제했습니다/)
    expect(view.queryByRole('article', { name: 'r2-studio' })).toBeNull()
  })

  it('supports AWS S3 virtual-hosted region auto-endpoint and custom S3-compatible HTTPS endpoint', async () => {
    const server = setupHost([])
    server.connectReply = () => {
      server.folders = [{
        backend: 'S3',
        s3: {
          provider: 'AWS_S3',
          endpoint: 'https://s3.ap-northeast-2.amazonaws.com',
          region: 'ap-northeast-2',
          bucket: 'masc-shared',
          prefix: null,
          pathStyle: false,
          accessKeyHint: '****0002',
        },
        name: 'masc-shared',
        path: 's3://masc-shared',
        revision: 'rev-aws-1',
        directoryVerified: true,
        grants: [],
        laneGrants: [], volume: null,
      }]
      return reply({ registerSharedStorageS3: { outcome: 'CONNECTED', detail: null } })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'S3 · Cloudflare R2 버킷 연결' }))
    fireEvent.click(section.getByRole('button', { name: /버킷 연결 추가/ }))
    const form = within(view.getByRole('form', { name: 'S3 버킷 연결 설정' }))

    fireEvent.click(form.getByRole('button', { name: 'AWS S3' }))
    fireEvent.input(form.getByRole('textbox', { name: '버킷 이름' }), { target: { value: 'masc-shared' } })
    fireEvent.input(form.getByRole('textbox', { name: 'Access Key ID' }), { target: { value: 'TESTKEYID00000000002' } })
    fireEvent.input(form.getByLabelText('Secret Access Key'), { target: { value: 'test-secret-aws-ui-0002' } })
    fireEvent.click(form.getByRole('button', { name: '연결 테스트 및 등록' }))

    await view.findByText(/masc-shared \(s3:\/\/masc-shared\) 버킷을 연결했습니다/)
    expect(server.writes[0]?.variables).toMatchObject({
      provider: 'AWS_S3',
      endpoint: 'https://s3.ap-northeast-2.amazonaws.com',
      region: 'ap-northeast-2',
      bucket: 'masc-shared',
      pathStyle: false,
    })

    // Custom S3-compatible HTTPS endpoint + provider switch clears entered secrets + client-side validation.
    server.connectReply = () => {
      server.folders = [
        ...server.folders,
        {
          backend: 'S3',
          s3: {
            provider: 'S3_COMPATIBLE',
            endpoint: 'https://s3.example.com',
            region: 'eu-central-1',
            bucket: 'archive',
            prefix: 'backups',
            pathStyle: true,
            accessKeyHint: '****0003',
          },
          name: 'archive',
          path: 's3://archive/backups',
          revision: 'rev-s3c-1',
          directoryVerified: true,
          grants: [],
          laneGrants: [], volume: null,
        },
      ]
      return reply({ registerSharedStorageS3: { outcome: 'CONNECTED', detail: null } })
    }
    fireEvent.click(section.getByRole('button', { name: /버킷 연결 추가/ }))
    const customForm = within(view.getByRole('form', { name: 'S3 버킷 연결 설정' }))
    fireEvent.input(customForm.getByLabelText('Secret Access Key'), { target: { value: 'r2-secret-should-clear' } })
    fireEvent.click(customForm.getByRole('button', { name: 'S3 호환 (HTTPS)' }))
    expect((customForm.getByLabelText('Secret Access Key') as HTMLInputElement).value).toBe('')

    // Non-HTTPS endpoint fails client-side before sending secrets over the wire.
    fireEvent.input(customForm.getByRole('textbox', { name: 'HTTPS 엔드포인트' }), { target: { value: 'http://insecure.example.com' } })
    fireEvent.input(customForm.getByRole('textbox', { name: '리전' }), { target: { value: 'eu-central-1' } })
    fireEvent.input(customForm.getByRole('textbox', { name: '버킷 이름' }), { target: { value: 'archive' } })
    fireEvent.input(customForm.getByRole('textbox', { name: 'Access Key ID' }), { target: { value: 'TESTKEYID00000000003' } })
    fireEvent.input(customForm.getByLabelText('Secret Access Key'), { target: { value: 'test-secret-custom-0003' } })
    fireEvent.click(customForm.getByRole('button', { name: '연결 테스트 및 등록' }))
    expect((await customForm.findByRole('alert')).textContent).toMatch(/HTTPS 엔드포인트만 지원/)
    expect(server.writes).toHaveLength(1)

    fireEvent.input(customForm.getByRole('textbox', { name: 'HTTPS 엔드포인트' }), { target: { value: 'https://s3.example.com' } })
    fireEvent.input(customForm.getByRole('textbox', { name: '접두사 경로 (선택)' }), { target: { value: 'backups' } })
    fireEvent.click(customForm.getByRole('button', { name: '연결 테스트 및 등록' }))
    await view.findByText(/archive \(s3:\/\/archive\/backups\) 버킷을 연결했습니다/)
    expect(server.writes[1]?.variables).toMatchObject({
      provider: 'S3_COMPATIBLE',
      endpoint: 'https://s3.example.com',
      region: 'eu-central-1',
      bucket: 'archive',
      prefix: 'backups',
      pathStyle: true,
    })
  })

  it.each([
    ['AUTH_FAILED', null, /SigV4|인증에 실패/],
    ['BUCKET_NOT_FOUND', null, /버킷을 찾을 수 없습니다/],
    ['ENDPOINT_REFUSED', 'private network', /보안 정책.*private network/],
    ['ALREADY_REGISTERED', null, /이미 등록되어 있습니다/],
    ['INVALID_CONFIG', 'Invalid bucket', /형식이 올바르지 않습니다.*Invalid bucket/],
    ['CONNECTION_FAILED', 'timeout', /연결하지 못했습니다.*timeout/],
    ['UNCONFIRMED', null, /연결 결과를 확인할 수 없습니다/],
  ] as const)('reports honest failure on %s without retrying and keeps form open', async (outcome, detail, pattern) => {
    const server = setupHost([r2Folder])
    server.connectReply = () => reply({ registerSharedStorageS3: { outcome, detail } })
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: /버킷 연결 추가/ }))
    const form = within(view.getByRole('form', { name: 'S3 버킷 연결 설정' }))
    fireEvent.input(form.getByRole('textbox', { name: 'Cloudflare Account ID' }), { target: { value: 'acct123' } })
    fireEvent.input(form.getByRole('textbox', { name: '버킷 이름' }), { target: { value: 'studio-assets' } })
    fireEvent.input(form.getByRole('textbox', { name: 'Access Key ID' }), { target: { value: 'TESTKEYID00000000001' } })
    fireEvent.input(form.getByLabelText('Secret Access Key'), { target: { value: 'test-secret-fail-0001' } })
    fireEvent.click(form.getByRole('button', { name: '연결 테스트 및 등록' }))

    const alert = await view.findByRole('alert')
    expect(alert.textContent).toMatch(pattern)
    // The reason is beside the form, not above the folders that are already connected.
    expect(view.getByRole('heading', { name: '폴더 연결하기' }).nextElementSibling).toBe(alert)
    expect(view.getByRole('form', { name: 'S3 버킷 연결 설정' })).toBeTruthy()
    expect(server.writes).toHaveLength(1)
  })

  it('clears all form fields and receipts on session epoch change and hides S3 controls for non-admin views', async () => {
    const server = setupHost([r2Folder])
    const view = render(html`<${SharedStoragePanel} />`)
    const card = within(await view.findByRole('article', { name: 'r2-studio' }))
    fireEvent.click(card.getByRole('button', { name: 'r2-studio 연결 확인' }))
    await view.findByText(/r2-studio 버킷 연결과 SigV4 인증이 정상 확인되었습니다/)

    fireEvent.click(view.getByRole('button', { name: /버킷 연결 추가/ }))
    const form = within(view.getByRole('form', { name: 'S3 버킷 연결 설정' }))
    fireEvent.input(form.getByRole('textbox', { name: 'Cloudflare Account ID' }), { target: { value: 'acct-stale' } })
    fireEvent.input(form.getByLabelText('Secret Access Key'), { target: { value: 'ephemeral-secret' } })

    act(() => { bumpSessionEpoch() })
    await waitFor(() => expect(view.queryByRole('form', { name: 'S3 버킷 연결 설정' })).toBeNull())
    expect(view.queryByText(/r2-studio 버킷 연결과 SigV4 인증이 정상 확인되었습니다/)).toBeNull()

    // Reopening after epoch bump must show a clean empty form.
    fireEvent.click(view.getByRole('button', { name: /버킷 연결 추가/ }))
    const reopened = within(view.getByRole('form', { name: 'S3 버킷 연결 설정' }))
    expect((reopened.getByRole('textbox', { name: 'Cloudflare Account ID' }) as HTMLInputElement).value).toBe('')
    expect((reopened.getByLabelText('Secret Access Key') as HTMLInputElement).value).toBe('')
    view.unmount()

    const writesBeforeBlocked = server.writes.length
    authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
    const roView = render(html`<${SharedStoragePanel} />`)
    await roView.findByText('s3://studio-assets/team')
    expect(roView.queryByRole('region', { name: 'S3 · Cloudflare R2 버킷 연결' })).toBeNull()
    expect(roView.queryByRole('button', { name: 'r2-studio 연결 확인' })).toBeNull()
    expect(await registerS3Bucket({
      name: 'r2-studio',
      provider: 'CLOUDFLARE_R2',
      endpoint: 'https://acct123.r2.cloudflarestorage.com',
      region: 'auto',
      bucket: 'studio-assets',
      prefix: null,
      pathStyle: true,
      accessKeyId: 'TESTKEYID00000000001',
      secretAccessKey: 'blocked-secret',
    })).toBeNull()
    expect(await testS3Bucket('r2-studio')).toBeNull()
    expect(server.writes).toHaveLength(writesBeforeBlocked)
  })
})
