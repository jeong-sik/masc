// MASC Dashboard — Fusion run registry & detail GraphQL Relay readers.

import { graphql } from 'relay-runtime'
import type {
  DashboardFusionRunsQuery,
  DashboardFusionRunsQuery$data,
} from '../__generated__/DashboardFusionRunsQuery.graphql'
import type {
  DashboardFusionRunDetailQuery,
  DashboardFusionRunDetailQuery$data,
} from '../__generated__/DashboardFusionRunDetailQuery.graphql'
import { fetchRelayQuery } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'

/** Status of a tracked fusion deliberation, mirroring the backend
    Fusion_run_registry.status_label vocabulary: a run is `running`, or finished
    `completed` (judge ok) / `failed` (denied / sink-failed / aborted). */
export type FusionRunStatusLabel = 'running' | 'completed' | 'failed'

/** How a run reduced its panel, mirroring the backend
    Fusion_types.fusion_topology_to_string vocabulary. */
export type FusionTopologyLabel =
  | 'simple'
  | 'refine'
  | 'conditional'
  | 'judge_of_judges'
  | 'staged_judge_of_judges'

/** One row of the fusion run registry from GraphQL Query.fusionRuns.
    The registry tracks what the board-post view cannot: an in-progress
    deliberation has no board post yet, so only the registry shows it as
    `running`. Distinct from `FusionRunView` (board-meta-derived detail). */
export interface FusionRunRecord {
  runId: string
  keeper: string
  preset: string
  topology: FusionTopologyLabel
  startedAt: number // unix seconds
  finishedAt?: number // unix seconds, when the registry recorded a terminal result
  stage?: string
  status: FusionRunStatusLabel
  error?: string
  failureCode?: string
}

export interface DashboardFusionRunsResponse {
  runs: FusionRunRecord[]
  count: number
  generatedAt: string
  replay: FusionReplay
  historicalEvidence: FusionHistoricalEvidence[]
}

export type FusionReplay =
  | { status: 'not_replayed' | 'absent' }
  | { status: 'complete' | 'incomplete'; linesRead: number; malformedLines: number; droppedRunning: number }

export interface FusionHistoricalEvidence {
  runId: string
  postId: string
  title: string
  createdAt: number
}

const dashboardFusionRunsQuery = graphql`
  query DashboardFusionRunsQuery {
    fusionRuns {
      generatedAt
      count
      replay {
        status
        linesRead
        malformedLines
        droppedRunning
      }
      historicalEvidence {
        runId
        postId
        title
        createdAt
      }
      runs {
        runId
        keeper
        preset
        topology
        startedAt
        finishedAt
        stage
        status
        error
        failureCode
      }
    }
  }
`

const dashboardFusionRunDetailQuery = graphql`
  query DashboardFusionRunDetailQuery($runId: String!) {
    fusionRun(runId: $runId) {
      __typename
      ... on FusionRunDetailFound {
        generatedAt
        run {
          runId
          keeper
          preset
          roster {
            judgeRoute
            panelRoutes
          }
          topology
          startedAt
          finishedAt
          status
          stage
          progress {
            panelExpected
            panelAnswered
            panelFailed
          }
          decision
          summary
          error
          failureCode
        }
        evidence {
          status
          post {
            postId
            author
            title
            body
            postKind
            visibility
            audience {
              kind
              targets
            }
            createdAt
            contentUpdatedAt
            updatedAt
            expiresAt
            votesUp
            votesDown
            replyCount
            pinned
            hearth
            threadId
            classificationReason
            attachmentIds
            origin {
              turnRef
              source
              fusionRunId
              fusionProducer
            }
            closed {
              closedBy
              closedAt
              successorId
              summary
            }
            metaJson
          }
        }
      }
      ... on FusionRunDetailInvalidId {
        message
      }
      ... on FusionRunDetailNotFound {
        runId
        message
        historicalEvidence {
          runId
          postId
          title
          createdAt
        }
      }
    }
  }
`

function decodeError(code: string, message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code,
    message,
    retryable: false,
  }
}

function nonnegativeNumber(value: unknown, integer = false): number | null {
  if (
    typeof value !== 'number'
    || !Number.isFinite(value)
    || value < 0
    || (integer && !Number.isInteger(value))
  ) {
    return null
  }
  return value
}

type GqlRun = DashboardFusionRunsQuery$data['fusionRuns']['runs'][number]
type GqlReplay = DashboardFusionRunsQuery$data['fusionRuns']['replay']
type GqlDetailFound = Extract<
  DashboardFusionRunDetailQuery$data['fusionRun'],
  { readonly __typename: 'FusionRunDetailFound' }
>
type GqlEvidencePost = NonNullable<GqlDetailFound['evidence']['post']>

function mapTopology(raw: GqlRun['topology']): FusionTopologyLabel | null {
  switch (raw) {
    case 'SIMPLE':
      return 'simple'
    case 'REFINE':
      return 'refine'
    case 'CONDITIONAL':
      return 'conditional'
    case 'JUDGE_OF_JUDGES':
      return 'judge_of_judges'
    case 'STAGED_JUDGE_OF_JUDGES':
      return 'staged_judge_of_judges'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapStatus(raw: GqlRun['status']): FusionRunStatusLabel | null {
  switch (raw) {
    case 'RUNNING':
      return 'running'
    case 'COMPLETED':
      return 'completed'
    case 'FAILED':
      return 'failed'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapStage(raw: GqlRun['stage']): string | null {
  switch (raw) {
    case 'ACCEPTED':
      return 'accepted'
    case 'PANEL':
      return 'panel'
    case 'JUDGE':
      return 'judge'
    case 'COMPUTED':
      return 'computed'
    case 'RECORDING_EVIDENCE':
      return 'recording_evidence'
    case 'COMPLETED':
      return 'completed'
    case 'FAILED':
      return 'failed'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapReplay(raw: GqlReplay | null | undefined): Result<FusionReplay, ApiError> {
  if (!raw || typeof raw !== 'object') {
    return err(decodeError('invalid_fusion_runs', 'Invalid Fusion replay observation'))
  }
  switch (raw.status) {
    case 'NOT_REPLAYED':
      return ok({ status: 'not_replayed' })
    case 'ABSENT':
      return ok({ status: 'absent' })
    case 'COMPLETE':
    case 'INCOMPLETE': {
      const linesRead = nonnegativeNumber(raw.linesRead, true)
      const malformedLines = nonnegativeNumber(raw.malformedLines, true)
      const droppedRunning = nonnegativeNumber(raw.droppedRunning, true)
      if (linesRead === null || malformedLines === null || droppedRunning === null) {
        return err(decodeError('invalid_fusion_runs', 'Invalid Fusion replay counters'))
      }
      return ok({
        status: raw.status === 'COMPLETE' ? 'complete' : 'incomplete',
        linesRead,
        malformedLines,
        droppedRunning,
      })
    }
    default: {
      const _: '%future added value' = raw.status
      return err(decodeError('invalid_fusion_runs', `Unknown Fusion replay status: ${String(_)}`))
    }
  }
}

function mapEvidenceStatus(
  raw: GqlDetailFound['evidence']['status'],
): 'recorded' | 'pending' | 'absent' | null {
  switch (raw) {
    case 'RECORDED':
      return 'recorded'
    case 'PENDING':
      return 'pending'
    case 'ABSENT':
      return 'absent'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapPostKind(raw: GqlEvidencePost['postKind']): 'human' | 'automation' | 'system' | null {
  switch (raw) {
    case 'HUMAN':
      return 'human'
    case 'AUTOMATION':
      return 'automation'
    case 'SYSTEM':
      return 'system'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapPostVisibility(
  raw: GqlEvidencePost['visibility'],
): 'public' | 'unlisted' | 'internal' | 'direct' | null {
  switch (raw) {
    case 'PUBLIC':
      return 'public'
    case 'UNLISTED':
      return 'unlisted'
    case 'INTERNAL':
      return 'internal'
    case 'DIRECT':
      return 'direct'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapAudienceKind(
  raw: NonNullable<GqlEvidencePost['audience']>['kind'],
): 'targets' | 'broadcast' | 'thread_participants' | 'discoverable' | null {
  switch (raw) {
    case 'TARGETS':
      return 'targets'
    case 'BROADCAST':
      return 'broadcast'
    case 'THREAD_PARTICIPANTS':
      return 'thread_participants'
    case 'DISCOVERABLE':
      return 'discoverable'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapRunRow(raw: GqlRun, index: number): Result<FusionRunRecord, ApiError> {
  const context = `runs[${index}]`
  if (!raw || typeof raw !== 'object') {
    return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}: expected an object`))
  }
  if (typeof raw.runId !== 'string' || !raw.runId.trim()) {
    return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}.runId: empty identity`))
  }
  if (typeof raw.keeper !== 'string') {
    return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}.keeper: expected a string`))
  }
  if (typeof raw.preset !== 'string') {
    return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}.preset: expected a string`))
  }
  const topology = mapTopology(raw.topology)
  if (topology === null) {
    return err(decodeError('invalid_fusion_runs', `Unknown Fusion ${context}.topology: ${String(raw.topology)}`))
  }
  const startedAt = nonnegativeNumber(raw.startedAt)
  if (startedAt === null) {
    return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}.startedAt`))
  }
  let finishedAt: number | undefined
  if (raw.finishedAt != null) {
    const parsed = nonnegativeNumber(raw.finishedAt)
    if (parsed === null) {
      return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}.finishedAt`))
    }
    finishedAt = parsed
  }
  const stage = mapStage(raw.stage)
  if (stage === null) {
    return err(decodeError('invalid_fusion_runs', `Unknown Fusion ${context}.stage: ${String(raw.stage)}`))
  }
  const status = mapStatus(raw.status)
  if (status === null) {
    return err(decodeError('invalid_fusion_runs', `Unknown Fusion ${context}.status: ${String(raw.status)}`))
  }
  if (status === 'failed') {
    if (typeof raw.error !== 'string' || typeof raw.failureCode !== 'string') {
      return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}: failed run requires error and failureCode`))
    }
  } else if (raw.error != null || raw.failureCode != null) {
    return err(decodeError('invalid_fusion_runs', `Invalid Fusion ${context}: only failed runs may carry failure attribution`))
  }
  return ok({
    runId: raw.runId,
    keeper: raw.keeper,
    preset: raw.preset,
    topology,
    startedAt,
    finishedAt,
    stage,
    status,
    error: status === 'failed' ? raw.error ?? undefined : undefined,
    failureCode: status === 'failed' ? raw.failureCode ?? undefined : undefined,
  })
}

export function mapFusionRunsSnapshot(
  data: DashboardFusionRunsQuery$data['fusionRuns'] | null | undefined,
): Result<DashboardFusionRunsResponse, ApiError> {
  if (!data || typeof data !== 'object') {
    return err(decodeError('invalid_fusion_runs', 'Invalid Fusion response: expected an object'))
  }
  if (typeof data.generatedAt !== 'string') {
    return err(decodeError('invalid_fusion_runs', 'Invalid Fusion generatedAt: expected a string'))
  }
  if (!Array.isArray(data.runs)) {
    return err(decodeError('invalid_fusion_runs', 'Invalid Fusion runs: expected an array'))
  }
  const runs: FusionRunRecord[] = []
  const seenIds = new Set<string>()
  for (let i = 0; i < data.runs.length; i += 1) {
    const mapped = mapRunRow(data.runs[i]!, i)
    if (!mapped.ok) return mapped
    if (seenIds.has(mapped.value.runId)) {
      return err(decodeError('invalid_fusion_runs', 'Invalid Fusion runs: duplicate runId'))
    }
    seenIds.add(mapped.value.runId)
    runs.push(mapped.value)
  }
  const count = nonnegativeNumber(data.count, true)
  if (count === null || count !== runs.length) {
    return err(decodeError('invalid_fusion_runs', `Invalid Fusion count: ${String(data.count)} does not match ${runs.length} rows`))
  }
  const replay = mapReplay(data.replay)
  if (!replay.ok) return replay
  if (!Array.isArray(data.historicalEvidence)) {
    return err(decodeError('invalid_fusion_runs', 'Invalid Fusion historicalEvidence list'))
  }
  const historicalEvidence: FusionHistoricalEvidence[] = []
  for (const row of data.historicalEvidence) {
    if (
      !row
      || typeof row !== 'object'
      || typeof row.runId !== 'string'
      || !row.runId.trim()
      || typeof row.postId !== 'string'
      || !row.postId.trim()
      || typeof row.title !== 'string'
    ) {
      return err(decodeError('invalid_fusion_runs', 'Fusion historical evidence requires exact run and Board post identities'))
    }
    const createdAt = nonnegativeNumber(row.createdAt)
    if (createdAt === null) {
      return err(decodeError('invalid_fusion_runs', 'Invalid Fusion historical publication time'))
    }
    historicalEvidence.push({
      runId: row.runId,
      postId: row.postId,
      title: row.title,
      createdAt,
    })
  }
  return ok({
    runs,
    count,
    generatedAt: data.generatedAt,
    replay: replay.value,
    historicalEvidence,
  })
}

function parseMetaJson(metaJson: string | null | undefined): unknown {
  if (metaJson == null) return null
  try {
    return JSON.parse(metaJson) as unknown
  } catch {
    return metaJson
  }
}

export function mapFusionRunDetailResult(
  data: DashboardFusionRunDetailQuery$data['fusionRun'] | null | undefined,
): Result<Record<string, unknown>, ApiError> {
  if (!data || typeof data !== 'object') {
    return err(decodeError('invalid_fusion_run_detail', 'Query.fusionRun 응답이 비어 있습니다.'))
  }
  switch (data.__typename) {
    case 'FusionRunDetailInvalidId':
      return err({
        kind: 'validation',
        status: 400,
        code: 'invalid_fusion_run_id',
        message: data.message,
        retryable: false,
      })
    case 'FusionRunDetailNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'fusion_run_not_found',
        message: data.message,
        retryable: false,
      })
    case 'FusionRunDetailFound': {
      const mappedRun = mapRunRow(data.run, 0)
      if (!mappedRun.ok) return mappedRun
      const evidenceStatus = mapEvidenceStatus(data.evidence.status)
      if (evidenceStatus === null) {
        return err(decodeError('invalid_fusion_run_detail', `알 수 없는 FusionRunEvidenceStatus 값: ${String(data.evidence.status)}`))
      }
      let mappedPost: Record<string, unknown> | null = null
      const post = data.evidence.post
      if (post) {
        const postKind = mapPostKind(post.postKind)
        if (postKind === null) {
          return err(decodeError('invalid_fusion_run_detail', `알 수 없는 FusionRunEvidencePostKind 값: ${String(post.postKind)}`))
        }
        const visibility = mapPostVisibility(post.visibility)
        if (visibility === null) {
          return err(decodeError('invalid_fusion_run_detail', `알 수 없는 FusionRunEvidenceVisibility 값: ${String(post.visibility)}`))
        }
        let audience: Record<string, unknown> | null = null
        if (post.audience) {
          const kind = mapAudienceKind(post.audience.kind)
          if (kind === null) {
            return err(decodeError('invalid_fusion_run_detail', `알 수 없는 FusionRunEvidenceAudienceKind 값: ${String(post.audience.kind)}`))
          }
          audience = { kind, targets: [...post.audience.targets] }
        }
        mappedPost = {
          id: post.postId,
          author: post.author,
          title: post.title,
          body: post.body,
          post_kind: postKind,
          visibility,
          ...(audience ? { audience } : {}),
          created_at: post.createdAt,
          content_updated_at: post.contentUpdatedAt,
          updated_at: post.updatedAt,
          expires_at: post.expiresAt,
          votes_up: post.votesUp,
          votes_down: post.votesDown,
          reply_count: post.replyCount,
          pinned: post.pinned,
          ...(post.hearth != null ? { hearth: post.hearth } : {}),
          ...(post.threadId != null ? { thread_id: post.threadId } : {}),
          ...(post.classificationReason != null ? { classification_reason: post.classificationReason } : {}),
          attachment_ids: [...post.attachmentIds],
          ...(post.origin
            ? {
                origin: {
                  ...(post.origin.turnRef != null ? { turn_ref: post.origin.turnRef } : {}),
                  ...(post.origin.source != null ? { source: post.origin.source } : {}),
                  ...(post.origin.fusionRunId != null ? { fusion_run_id: post.origin.fusionRunId } : {}),
                  ...(post.origin.fusionProducer != null ? { fusion_producer: post.origin.fusionProducer } : {}),
                },
              }
            : {}),
          ...(post.closed
            ? {
                closed: {
                  closed_by: post.closed.closedBy,
                  closed_at: post.closed.closedAt,
                  ...(post.closed.successorId != null ? { successor_id: post.closed.successorId } : {}),
                  ...(post.closed.summary != null ? { summary: post.closed.summary } : {}),
                },
              }
            : {}),
          ...(post.metaJson != null ? { meta: parseMetaJson(post.metaJson) } : {}),
        }
      }
      const run = mappedRun.value
      return ok({
        generated_at: data.generatedAt,
        run: {
          run_id: run.runId,
          keeper: run.keeper,
          preset: run.preset,
          roster: {
            judge_route: data.run.roster.judgeRoute ?? null,
            panel_routes: data.run.roster.panelRoutes ? [...data.run.roster.panelRoutes] : null,
          },
          topology: run.topology,
          started_at: run.startedAt,
          ...(run.finishedAt !== undefined ? { finished_at: run.finishedAt } : {}),
          status: run.status,
          ...(run.stage !== undefined ? { stage: run.stage } : {}),
          ...(data.run.progress
            ? {
                progress: {
                  ...(data.run.progress.panelExpected != null ? { panel_expected: data.run.progress.panelExpected } : {}),
                  ...(data.run.progress.panelAnswered != null ? { panel_answered: data.run.progress.panelAnswered } : {}),
                  ...(data.run.progress.panelFailed != null ? { panel_failed: data.run.progress.panelFailed } : {}),
                },
              }
            : {}),
          ...(data.run.decision != null ? { decision: data.run.decision } : {}),
          ...(data.run.summary != null ? { summary: data.run.summary } : {}),
          ...(run.error !== undefined ? { error: run.error } : {}),
          ...(run.failureCode !== undefined ? { failure_code: run.failureCode } : {}),
        },
        evidence: {
          status: evidenceStatus,
          post: mappedPost,
        },
      })
    }
    default: {
      const _: '%other' = data.__typename
      return err(decodeError('invalid_fusion_run_detail', `알 수 없는 FusionRunDetailResult 분기: ${String(_)}`))
    }
  }
}

export async function fetchFusionRunsGql(opts?: {
  readonly signal?: AbortSignal
}): Promise<Result<DashboardFusionRunsResponse, ApiError>> {
  const res = await fetchRelayQuery<DashboardFusionRunsQuery>(
    dashboardFusionRunsQuery,
    {},
    { signal: opts?.signal },
  )
  if (!res.ok) return res
  return mapFusionRunsSnapshot(res.value.fusionRuns)
}

export async function fetchFusionRunDetailGql(
  runId: string,
  opts?: { readonly signal?: AbortSignal },
): Promise<Result<Record<string, unknown>, ApiError>> {
  const res = await fetchRelayQuery<DashboardFusionRunDetailQuery>(
    dashboardFusionRunDetailQuery,
    { runId },
    { signal: opts?.signal },
  )
  if (!res.ok) return res
  return mapFusionRunDetailResult(res.value.fusionRun)
}
