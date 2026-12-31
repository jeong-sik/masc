// @vitest-environment jsdom
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import { readTriggerTicket, triggerTicketKey } from './patchbay-wizard-write-ticket'
import { PatchbayTriggerWizard } from './patchbay-trigger-wizard'
import { jsonResponse, multiPortWebhookDecl, savedUdpInventory, setUpWebhooks, triggerEditor } from './patchbay-webhooks.test-fixture'

describe('the module that the wizard writes to', () => {
  setUpWebhooks()

  it('names the carried signal-triggers package for a new signal module, whatever another declaration names', async () => {
    const privateWebhookOnly: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'alice-private',
      packageId: 'webhook',
      manifestPath: '/pkg/webhook/lane.toml',
      bindings: [{
        ...multiPortWebhookDecl.bindings[0]!,
        id: 'alice-gh',
        identity: { kind: 'keeper', keeper: 'alice' },
        canProvision: false,
      }],
    }
    const editedBaseTexts: string[] = []
    const createdTexts: string[] = []
    const requestedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        editedBaseTexts.push(String(body.source_text))
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        if (body.mode === 'create') createdTexts.push(String(body.source_text))
        return jsonResponse({
          document: {
            file_name: 'signal-hub.toml',
            source_path: '/cfg/lane-addons/signal-hub.toml',
            source_text: String(body.source_text),
            source_revision: 'e'.repeat(64),
            installation_id: 'signal-hub',
            enabled: true,
            run_id: 'default',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'created', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        return jsonResponse({ state: 'provisioned', installation_id: 'signal-hub', binding_id: 'udp-in' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[privateWebhookOnly]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    await waitFor(() => expect(createdTexts).toHaveLength(1))
    expect(editedBaseTexts).toHaveLength(1)
    expect(editedBaseTexts[0]).toContain('package = "signal-triggers"\n')
    expect(editedBaseTexts[0]).not.toContain('manifest_path')
    expect(createdTexts[0]).toContain('package = "signal-triggers"\n')
    expect(requestedUrls).not.toContain('/api/v1/lane-addons/package-catalog')
  })

  it.each(['wrong operation', 'other source', 'other run', 'other port', 'disk', 'owner', 'withheld', 'not applied'])(
    'stops before credentials and wiring when creation needs verification (%s)', async issue => {
      const edited = triggerEditor()
      const writes: string[] = []
      const refresh = vi.fn(() => 2)
      const wire = vi.fn()
      const select = vi.fn()
      const requests: string[] = []
      let failRead = issue === 'disk'
      let nameReads = 0
      let published: { file_name: string; source_path: string; source_text: string; installation_id: string } | undefined
      globalThis.fetch = async (input, init) => {
        const url = String(input)
        if (init?.method !== 'POST') {
          if (url.endsWith('?file_name=signal-hub.toml') && issue === 'not applied' && !published) {
            nameReads += 1
            return nameReads === 1 ? jsonResponse({}, 404)
              : jsonResponse({ code: 'not_found', error: 'declaration file is absent', current: null }, 404)
          }
          if (published && laneAddonDeclarationSourcePath(input, init) === published.source_path) {
            if (failRead) {
              failRead = false
              return jsonResponse({}, 503)
            }
            return jsonResponse(laneAddonDeclarationRelayData({
              ...published, source_revision: 'b'.repeat(64), enabled: true, run_id: 'default',
              binding: { sources: [] }, webhook_ports: edited.ports, validation: { valid: true, messages: [] },
            }))
          }
          return jsonResponse({}, 404)
        }
        writes.push(url)
        if (url.endsWith('/declaration/edit')) return edited.edit(init)
        if (!url.endsWith('/declaration')) return jsonResponse({}, 400)
        requests.push(String(init.body))
        const body = JSON.parse(String(init.body))
        if (issue === 'not applied' && requests.length === 1) return jsonResponse({})
        published = {
          file_name: body.file_name, source_path: `/cfg/lane-addons/${body.file_name}`,
          source_text: body.source_text, installation_id: body.file_name.slice(0, -5),
        }
        return jsonResponse({
          document: issue === 'withheld' ? null : {
            file_name: body.file_name, source_path: `/cfg/lane-addons/${body.file_name}`,
            source_text: issue === 'other source' ? 'id="other"' : body.source_text,
            source_revision: 'b'.repeat(64), enabled: true, run_id: issue === 'other run' ? 'elsewhere' : 'default',
            installation_id: body.file_name.slice(0, -5), binding: { sources: [] },
            webhook_ports: issue === 'other port' ? [] : edited.ports, validation: { valid: true, messages: [] },
          },
          write: {
            state: issue === 'wrong operation' ? 'saved' : 'created',
            owner_recheck_required: issue === 'owner' || issue === 'withheld',
            durability: issue === 'disk' ? 'unconfirmed' : 'durable',
            detail: issue === 'disk' ? 'storage unavailable' : null,
          },
          application: 'pending_reconciliation',
        })
      }
      const recoveryRef = { current: null }
      const wizard = (declarations: readonly WebhookDeclarationInventory[], complete = false) =>
        html`<${PatchbayTriggerWizard} declarations=${declarations} keepers=${['maker']} groups=${[]}
          inventoryRead=${{ id: 2, complete }} recoveryRef=${recoveryRef}
          onSelectInstallation=${select} onRefreshAll=${refresh} onWireCable=${wire} />`
      const view = render(wizard([]))
      await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp')) })
      await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
      await view.findByTestId('pb-wiz-pending')
      expect(writes).toEqual(['/api/v1/lane-addons/declaration/edit', '/api/v1/lane-addons/declaration'])
      expect(wire).not.toHaveBeenCalled()
      expect(select).not.toHaveBeenCalled()
      expect(refresh).toHaveBeenCalled()
      expect(view.queryByTestId('pb-trigger-wizard-step2')).toBeNull()
      expect(view.queryByTestId('pb-wiz-choice-sig-udp')).toBeNull()
      const verify = () => act(async () => { fireEvent.click(view.getByRole('button', { name: '저장한 선언 확인' })) })
      await verify()
      expect(view.getByTestId('pb-wiz-pending')).toBeTruthy()
      expect(view.queryByRole('button', { name: '같은 파일에 다시 저장' })).toBeNull()
      if (issue === 'not applied') {
        view.rerender(html`<div />`)
        view.rerender(wizard([], true))
        await verify()
        await act(async () => { fireEvent.click(view.getByRole('button', { name: '같은 파일에 다시 저장' })) })
        expect(requests).toEqual([requests[0], requests[0]])
        expect(nameReads).toBe(2)
      }
      if (!published) throw new Error('expected the first write to publish a declaration')
      view.rerender(wizard([{
        ...multiPortWebhookDecl,
        installationId: published.installation_id, fileName: published.file_name, sourcePath: published.source_path,
        sourceRevision: 'b'.repeat(64),
      }]))
      await verify()
      if (issue === 'disk') {
        expect(view.getByTestId('pb-wiz-pending')).toBeTruthy()
        expect(view.queryByRole('button', { name: '같은 파일에 다시 저장' })).toBeNull()
        await verify()
      }
      expect(view.getByTestId('pb-wiz-observed').textContent).toContain(published.installation_id)
      if (issue === 'not applied') expect(view.queryByRole('button', { name: '기존 설정으로 이어가기' })).toBeNull()
      expect(select).toHaveBeenCalledWith(published.installation_id)
      expect(wire).not.toHaveBeenCalled()
      expect(writes).toEqual([
        '/api/v1/lane-addons/declaration/edit', '/api/v1/lane-addons/declaration',
        ...(issue === 'not applied' ? ['/api/v1/lane-addons/declaration'] : []),
      ])
    },
  )

  it('reopens a missing save against the original file after remount', async () => {
    const edited = triggerEditor()
    const writes: string[] = []
    const filenames: string[] = []
    let lookups = 0
    let answer: (response: Response) => void = () => { throw new Error('save did not start') }
    const blocked = new Promise<Response>(resolve => { answer = resolve })
    globalThis.fetch = async (input, init) => {
      const url = String(input)
      writes.push(url)
      if (url.endsWith('/declaration/edit')) return edited.edit(init)
      if (url.endsWith('/declaration') && init?.method === 'POST') {
        filenames.push(JSON.parse(String(init.body)).file_name)
        return filenames.length === 1 ? blocked : jsonResponse({})
      }
      if (url.endsWith('?file_name=signal-hub.toml')) {
        lookups++
        if (lookups === 1) return jsonResponse({}, 404)
        if (lookups === 2) return jsonResponse({ error: 'unavailable' }, 503)
        return jsonResponse({ code: 'not_found', error: 'declaration file is absent', current: null }, 404)
      }
      return jsonResponse({}, 404)
    }
    const wizard = (complete = false, declarations: readonly WebhookDeclarationInventory[] = []) =>
      html`<${PatchbayTriggerWizard} declarations=${declarations} keepers=${['maker']} groups=${[]}
      inventoryRead=${{ id: 2, complete }} recoveryRef=${{ current: null }}
      onSelectInstallation=${vi.fn()} onRefreshAll=${() => 2} />`
    const view = render(wizard())
    fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    const firstKey = (view.getByTestId('pb-wiz-secret') as HTMLInputElement).value
    try {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
      await waitFor(() => expect(writes).toHaveLength(2))
      const ticket = readTriggerTicket(triggerTicketKey())
      expect(ticket).toMatchObject({ fileName: 'signal-hub.toml', bindingId: 'udp-in' })
      expect(ticket).not.toHaveProperty('sourceText')
      view.rerender(html`<div />`)
      view.rerender(wizard())
      expect(view.getByTestId('pb-wiz-restored').textContent).toContain('signal-hub.toml')
      expect(view.queryByTestId('pb-wiz-choice-sig-udp')).toBeNull()
    } finally {
      await act(async () => { answer(jsonResponse({})) })
    }
    expect(writes).toHaveLength(2)
    const check = () => act(async () => { fireEvent.click(view.getByRole('button', { name: '저장한 선언 확인' })) })
    await check()
    expect(view.queryByRole('button', { name: '같은 파일에 설정 다시 입력' })).toBeNull()
    view.rerender(wizard(true))
    await check()
    expect(view.queryByRole('button', { name: '같은 파일에 설정 다시 입력' })).toBeNull()
    await check()
    fireEvent.click(view.getByRole('button', { name: '같은 파일에 설정 다시 입력' }))
    expect(filenames).toHaveLength(1)
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).not.toBe(firstKey)
    view.rerender(wizard(true, [{ ...multiPortWebhookDecl, installationId: 'signal-hub' }]))
    fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    await waitFor(() => expect(filenames).toEqual(['signal-hub.toml', 'signal-hub.toml']))
    await waitFor(() => expect(view.getByTestId('pb-wiz-pending')).toBeTruthy())
  })

  it.each(['created', 'saved', 'peer key', 'other owner', 'changed', 'incomplete', 'conflict', 'uncertain',
    'late key', 'wrong receipt', 'page hidden', 'other patch'])(
    'resumes only the original trigger after a lost response (%s)', async scenario => {
      const create = scenario === 'created'
      const base = multiPortWebhookDecl
      const moduleId = create ? 'signal-hub' : base.installationId
      const runId = create ? 'default' : base.runId
      const fileName = moduleId + '.toml'
      const path = '/cfg/lane-addons/' + fileName
      const revision = 'b'.repeat(64)
      const edited = triggerEditor()
      const writes: Record<string, unknown>[] = []
      const keys: Record<string, unknown>[] = []
      const select = vi.fn()
      const wire = vi.fn(async () => ({ state: 'skipped', reason: 'test' }))
      const source = () => ({
        installation_id: moduleId, file_name: fileName, source_path: path, run_id: runId, enabled: true,
        source_revision: writes.length > 0 ? revision : base.sourceRevision,
        source_text: writes[0]?.source_text ?? 'id="webhook"\n', binding: { sources: [] },
        webhook_ports: edited.ports, validation: { valid: true, messages: [] },
      })
      globalThis.fetch = async (input, init) => {
        const url = String(input)
        if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonResponse(laneAddonDeclarationRelayData(source()))
        if (url === '/api/v1/lane-addons/webhooks?installation_id=' + moduleId) {
          const inventory = await savedUdpInventory(revision).json()
          if (scenario === 'incomplete') inventory.complete = false
          const declaration = inventory.declarations[0]
          Object.assign(declaration, {
            installation_id: moduleId, run_id: runId, source_path: path, file_name: fileName,
            source_revision: scenario === 'changed' ? 'c'.repeat(64) : revision,
          })
          declaration.bindings[0].credential_status = scenario === 'peer key' ? 'ready' : 'missing'
          if (scenario === 'other owner') declaration.bindings[0].identity = { kind: 'keeper', keeper: 'bob' }
          return jsonResponse(inventory)
        }
        if (init?.method !== 'POST') return jsonResponse({}, 404)
        if (url.endsWith('/declaration/edit')) return edited.edit(init)
        const body = JSON.parse(String(init.body))
        if (url.endsWith('/declaration')) {
          writes.push(body)
          if (writes.length === 1) throw new TypeError('response lost after publishing')
          if (scenario === 'conflict') return jsonResponse({ error: 'changed', code: 'revision_conflict' }, 409)
          return jsonResponse({
            document: source(), application: 'pending_reconciliation',
            write: { state: 'unchanged', durability: 'durable', owner_recheck_required: scenario === 'uncertain', detail: null },
          })
        }
        if (url.endsWith('/webhook-credentials')) {
          keys.push(body)
          if (scenario === 'late key') return jsonResponse({ code: 'credential_exists', error: 'conflict' }, 409)
          return jsonResponse({ state: 'provisioned', installation_id: moduleId,
            binding_id: scenario === 'wrong receipt' ? 'other' : 'udp-in' })
        }
        return jsonResponse({}, 400)
      }
      const wizard = (published: boolean) => html`<${PatchbayTriggerWizard}
        declarations=${published ? [{ ...base, installationId: moduleId, sourcePath: path, fileName, sourceRevision: revision, runId }]
          : create ? [] : [base]}
        keepers=${['maker']} groups=${[]} onSelectInstallation=${select} onRefreshAll=${vi.fn()} onWireCable=${wire}
        wirePatch=${{ kind: 'create', id: published && scenario === 'other patch' ? 'other' : 'requested' }} />`
      const view = render(wizard(false))
      await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp')) })
      const originalKey = (view.getByTestId('pb-wiz-secret') as HTMLInputElement).value
      await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
      await view.findByTestId('pb-wiz-pending')
      expect(writes.map(write => write.mode)).toEqual([create ? 'create' : 'save'])
      expect(writes[0]?.file_name).toBe(fileName)
      view.rerender(wizard(true))
      await act(async () => { fireEvent.click(view.getByRole('button', { name: '저장한 선언 확인' })) })
      expect(select).toHaveBeenCalledWith(moduleId)
      expect(writes).toHaveLength(1)
      expect(keys).toHaveLength(0)
      expect(wire).not.toHaveBeenCalled()
      const resume = view.getByRole('button', { name: '기존 설정으로 이어가기' })
      if (scenario === 'page hidden') {
        await act(async () => { window.dispatchEvent(new Event('pagehide')) })
        expect(view.queryByTestId('pb-wiz-observed')).toBeNull()
        expect(writes).toHaveLength(1)
        expect(keys).toHaveLength(0)
        return
      }
      await act(async () => { fireEvent.click(resume); fireEvent.click(resume) })
      if (['created', 'saved', 'other patch', 'peer key', 'late key', 'wrong receipt'].includes(scenario)) await view.findByTestId('pb-trigger-wizard-done')
      else await view.findByTestId('pb-wiz-pending')
      expect(edited.ports).toHaveLength(1)
      if (['other owner', 'changed', 'incomplete'].includes(scenario)) {
        expect(writes).toHaveLength(1)
      } else {
        expect(writes).toHaveLength(2)
        expect(writes[1]).toEqual({ mode: 'save', file_name: fileName,
          expected_source_revision: revision, source_text: writes[0]?.source_text })
      }
      if (scenario === 'peer key' || scenario === 'late key') {
        expect(keys).toHaveLength(scenario === 'peer key' ? 0 : 1)
        if (scenario === 'late key') expect(keys[0]).toMatchObject({ key: originalKey, create_only: true })
        expect(wire).not.toHaveBeenCalled()
        expect(view.getByRole('alert').textContent).toContain('기존 키를 변경하지 않았습니다')
        expect(view.getByRole('button', { name: '이 키로 교체하고 이어가기' })).toBeTruthy()
        fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
        expect(view.getByTestId('pb-wiz-command').textContent).toContain(originalKey)
        return
      }
      if (['created', 'saved', 'other patch', 'wrong receipt'].includes(scenario)) {
        expect(keys).toHaveLength(1)
        expect(keys[0]).toMatchObject({ installation_id: moduleId, binding_id: 'udp-in',
          expected_source_revision: revision, key: originalKey, create_only: true })
        if (scenario === 'wrong receipt') {
          expect(wire).not.toHaveBeenCalled()
          expect(view.queryByTestId('pb-wiz-test-poke')).toBeNull()
          expect(view.getByRole('alert').textContent).toContain('요청한 연결의 키 등록을 확인하지 못했습니다')
          fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
          expect(view.getByTestId('pb-wiz-command').textContent).toContain(originalKey)
          await act(async () => { fireEvent.click(view.getByRole('button', { name: '키 상태만 확인' })) })
          expect(keys).toHaveLength(1)
          expect(wire).not.toHaveBeenCalled()
        } else if (scenario === 'other patch') expect(wire).not.toHaveBeenCalled()
        else {
          expect(wire).toHaveBeenCalledOnce()
          expect(wire).toHaveBeenCalledWith('addon:' + runId + '/' + moduleId + '.out.udp', 'keeper:maker.in.inbox')
        }
      } else {
        expect(keys).toHaveLength(0)
        expect(wire).not.toHaveBeenCalled()
        expect(view.getByTestId('pb-wiz-pending')).toBeTruthy()
        fireEvent.click(view.getByRole('button', { name: '초안 닫기' }))
        expect(view.queryByTestId('pb-wiz-pending')).toBeNull()
      }
    },
  )

  it('shows the server refusing a new module whose package is not installed', async () => {
    const refusal = 'lane addon declaration package signal-triggers is not installed; masc carried-addon-setup writes it'
    const requestedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        return jsonResponse({ error: refusal, code: 'invalid_declaration', current: null }, 400)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    const onSelectInstallation = vi.fn()

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${onSelectInstallation}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    expect((await view.findByTestId('pb-wiz-error')).textContent).toContain(refusal)
    expect(requestedUrls).not.toContain('/api/v1/lane-addons/webhook-credentials')
    expect(onSelectInstallation).not.toHaveBeenCalled()
  })

  it('aborts with CAS conflict when declaration sourceRevision changed since Step 2 opened', async () => {
    const mutatedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nenabled = false\noperator_authority = false\n',
          source_revision: 'f'.repeat(64),
          installation_id: 'webhook',
          enabled: false,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        }))
      }
      if (init?.method === 'POST') mutatedUrls.push(url)
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onRefreshAll = vi.fn()
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${onRefreshAll}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    expect(mutatedUrls).toEqual([])
    expect(onRefreshAll).toHaveBeenCalledTimes(1)
    expect(view.getByTestId('pb-wiz-error').textContent).toContain('그사이 바뀌었습니다')
  })

  function coldGithubWizard(loading: boolean) {
    const declarations = loading ? [] : [{ ...multiPortWebhookDecl, installationId: 'tenant-a' }]
    return html`
      <${PatchbayTriggerWizard} declarations=${declarations} loading=${loading}
        initialChoiceId="wh-github" keepers=${['reviewer']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
  }

  it('빠른 연결에서 전송 전에 잘못된 조건을 고치고 정수 조건을 저장 요청에 넣는다', async () => {
    const writes: unknown[] = []
    globalThis.fetch = vi.fn<typeof fetch>(async (input, init) => {
      if (String(input) === '/api/v1/lane-addons/declaration/edit') {
        const request: unknown = JSON.parse(String(init?.body))
        writes.push(request)
      }
      return jsonResponse({ error: 'stop after the draft' }, 400)
    })
    const view = render(coldGithubWizard(false))
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: '__create_new__' } })
    const toggle = view.getByTestId('pb-wiz-advanced-toggle')
    fireEvent.click(toggle)
    fireEvent.click(view.getByRole('button', { name: '조건 추가' }))
    fireEvent.input(view.getByLabelText('본문 경로'), { target: { value: '/issue/number' } })
    fireEvent.change(view.getByLabelText('비교 방법'), { target: { value: 'gte' } })
    fireEvent.input(view.getByLabelText('기준 정수'), { target: { value: '100.5' } })
    fireEvent.click(toggle)
    const submit = () => act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    await submit()
    expect(writes).toEqual([])
    expect(view.getByLabelText('기준 정수')).toHaveProperty('value', '100.5')
    fireEvent.input(view.getByLabelText('기준 정수'), { target: { value: '101' } })
    fireEvent.input(view.getByLabelText('본문 경로'), { target: { value: '/issue/number\n' } })
    await submit()
    expect(writes).toEqual([])
    fireEvent.input(view.getByLabelText('본문 경로'), { target: { value: '/issue/number' } })
    await submit()
    expect(writes).toMatchObject([{ change: { kind: 'add_webhook', fields: {
      direction: 'inbound', deliver_when: { '/issue/number': { gte: 101 } },
    } } }])
  })

  it('keeps an explicitly chosen Keeper when a shared installation arrives during setup', async () => {
    const requests: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({ url: String(input), body: init?.body ? JSON.parse(String(init.body)) : null })
      return jsonResponse({ error: 'stop after the draft' }, 400)
    }) as typeof fetch
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    const owner = view.getByRole('combobox', { name: '키 소유 주체' }) as HTMLSelectElement
    fireEvent.change(owner, { target: { value: 'keeper' } })

    view.rerender(coldGithubWizard(false))
    expect(owner.value).toBe('keeper')
    expect(owner.disabled).toBe(false)
    expect((view.getByLabelText('소유 Keeper') as HTMLInputElement).value).toBe('reviewer')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(requests).toEqual([{
      url: '/api/v1/lane-addons/declaration/edit',
      body: {
        source_text: expect.stringContaining('id = "webhook-hub"'),
        change: expect.objectContaining({
          kind: 'add_webhook',
          fields: expect.objectContaining({ identity: { kind: 'keeper', keeper: 'reviewer' } }),
        }),
      },
    }])
  })

  it.each([
    ['연결 ID (binding id)', 'gh-pr', 'github_event'],
    ['Patchbay 포트 이름', 'alerts', 'alerts'],
  ])('keeps the new module after editing %s before inventory arrives', (label, value, port) => {
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    const field = view.getByLabelText(label) as HTMLInputElement
    fireEvent.input(field, { target: { value } })

    view.rerender(coldGithubWizard(false))
    expect(field.value).toBe(value)
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain(`addon:default/webhook-hub.out.${port}`)
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: 'tenant-a' } })
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/tenant-a.out.github_event_2')
  })

  it('still suggests the only shared module when the operator only inspected the advanced settings', () => {
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    view.rerender(coldGithubWizard(false))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/tenant-a.out.github_event_2')
  })

  const tenantA = { ...multiPortWebhookDecl, installationId: 'tenant-a' }
  const tenantB = { ...multiPortWebhookDecl, installationId: 'tenant-b' }
  function namedGithubWizard(declarations?: WebhookDeclarationInventory[]) {
    return html`
      <${PatchbayTriggerWizard} declarations=${declarations ?? []} loading=${declarations === undefined}
        initialChoiceId="wh-github" preferredInstallationId="tenant-b" keepers=${['maker', 'reviewer']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
  }

  it('keeps a hidden Keeper key owner when changing direction on the same module', async () => {
    const changes: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/declaration/edit') {
        changes.push(JSON.parse(String(init?.body)).change)
      }
      return jsonResponse({ error: 'stop after the draft' }, 400)
    }) as typeof fetch
    const view = render(coldGithubWizard(false))
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: '__create_new__' } })
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    fireEvent.change(view.getByRole('combobox', { name: '키 소유 주체' }), { target: { value: 'keeper' } })
    fireEvent.input(view.getByLabelText('소유 Keeper'), { target: { value: 'maker' } })
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    fireEvent.click(view.getByTestId('pb-wiz-dir-outbound'))
    fireEvent.input(view.getByTestId('pb-wiz-destination'), { target: { value: 'https://example.test/events' } })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(changes).toMatchObject([{
      kind: 'add_webhook',
      fields: { direction: 'outbound', identity: { kind: 'keeper', keeper: 'maker' } },
    }])
  })

  it.each(['wh-github', 'sig-git_watch'])('waits for a named module missing from a cached inventory (%s)', choice => {
    const wizard = (loading: boolean) => html`
      <${PatchbayTriggerWizard} declarations=${loading ? [tenantA] : [tenantA, tenantB]} loading=${loading}
        initialChoiceId=${choice} preferredInstallationId="tenant-b" keepers=${['maker']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard(true))
    const module = () => (view.getByRole('combobox', { name: '저장할 모듈' }) as HTMLSelectElement).value
    expect(module()).toBe('tenant-b')
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(wizard(false))
    expect(module()).toBe('tenant-b')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/tenant-b.out.')
  })

  it('resolves the named installation after picking a Keeper target while the inventory loads', () => {
    const view = render(namedGithubWizard())
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    const installation = view.getByRole('combobox', { name: '저장할 모듈' }) as HTMLSelectElement
    expect(installation.value).toBe('tenant-b')
    expect(installation.selectedOptions[0]?.textContent).toContain('확인 중')
    expect(view.queryByTestId('pb-wiz-route-preview')).toBeNull()
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(namedGithubWizard([tenantA, tenantB]))
    expect(installation.value).toBe('tenant-b')
    const route = view.getByTestId('pb-wiz-route-preview').textContent
    expect(route).toContain('addon:ops/tenant-b.out.github_event_2')
    expect(route).toContain('@reviewer')
  })

  it('keeps an unnamed draft separate after a Keeper target was explicitly chosen', () => {
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    view.rerender(coldGithubWizard(false))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
  })

  it('keeps explicit ownership in a new module even when a shared installation was named', () => {
    const view = render(namedGithubWizard())
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    const owner = view.getByRole('combobox', { name: '키 소유 주체' }) as HTMLSelectElement
    fireEvent.change(owner, { target: { value: 'keeper' } })
    view.rerender(namedGithubWizard([tenantA, tenantB]))
    expect(owner.value).toBe('keeper')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    expect(view.getByRole('status').textContent).toMatch(/tenant-b.*새 모듈/)
  })

  it.each(['missing', 'private'])('explains the new module fallback when the requested installation is %s', (reason) => {
    const view = render(namedGithubWizard())
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    const privateB: WebhookDeclarationInventory = {
      ...tenantB,
      bindings: tenantB.bindings.map(b => ({ ...b, identity: { kind: 'keeper', keeper: 'maker' } })),
    }
    view.rerender(namedGithubWizard(reason === 'missing' ? [tenantA] : [tenantA, privateB]))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    const notice = view.getByRole('status').textContent
    expect(notice).toMatch(/tenant-b.*새 모듈/)
    expect(notice).toContain(reason === 'missing' ? '찾을 수 없' : 'Keeper 전용')
  })

  it.each([
    ['git-watch-2', 'studio_updates'],
    ['git-watch', 'fs_watch'],
    ['git-watch', 'stdin_pipe'],
  ])('stops an unrecoverable Git signal before any declaration write (%s, %s)', async (id, port) => {
    const requests: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push((init?.method ?? 'GET') + ' ' + String(input))
      return jsonResponse({}, 404)
    }) as typeof fetch
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]} keepers=${[]} groups=${[]} activePatchName=${null}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-sig-git_watch')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle')) })
    await act(async () => {
      fireEvent.input(view.getByLabelText(/binding id/), { target: { value: id } })
      fireEvent.input(view.getByLabelText(/Patchbay 포트 이름/), { target: { value: port } })
    })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(requests).toEqual([])
    expect(view.getByTestId('pb-wiz-error').textContent).toContain('git_watch')
  })

  it.each(['empty', 'stale'])('offers a separate module for a second device after inventory refresh (%s) and keeps explicit reuse', state => {
    const previous = state === 'empty' ? [] : [{ ...multiPortWebhookDecl, bindings: [] }]
    const occupied = { ...multiPortWebhookDecl, bindings: [
      { ...multiPortWebhookDecl.bindings[0]!, id: 'git-watch', port: 'git_watch', protocol: 'masc_v1' },
    ] }
    const wizard = (loading: boolean) => html`
      <${PatchbayTriggerWizard} initialChoiceId="sig-git_watch" loading=${loading}
        declarations=${loading ? previous : [occupied]} keepers=${['maker']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard(true))
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(wizard(false))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/signal-hub.out.git_watch')
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: 'webhook' } })
    const route = view.getByTestId('pb-wiz-route-preview')
    expect(route.textContent).toContain('addon:ops/webhook.out.git_watch')
    expect(route.textContent).not.toContain('git_watch_2')
    expect(view.getByRole('status').textContent).toContain('배선을 공유합니다')
  })
})
