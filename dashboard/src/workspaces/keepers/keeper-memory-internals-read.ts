/**
 * The Memory OS internals of one Keeper (`Query.keeperMemoryOsInternals`):
 * compaction, canonical turns, the digest and the librarian's molt state.
 *
 * Every field is typed by the schema, so the only text that still needs parsing
 * is the pending molt, which the server sends as the JSON it holds.
 */

import { graphql } from 'relay-runtime'
import type { KeeperMemoryInternalsReadQuery } from '../../__generated__/KeeperMemoryInternalsReadQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { memoryRecoveryAct, type MemoryRecoveryAct } from '../../lib/memory-recovery'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import type { KeeperMemoryInternalsLive } from './keeper-memory-graph-data'
import { decodeFailed } from '../../core/transport'

const keeperMemoryInternalsReadQuery = graphql`
  query KeeperMemoryInternalsReadQuery($keeper: String!) {
    keeperMemoryOsInternals(keeper: $keeper) {
      keeper
      compaction {
        present
        epochCount
        archivedTurnsCount
        anchorBytes
        latestEpochId
        observationsCount
        coversThroughTurn
        archivedEpochsThrough
        readError
      }
      canonicalTurns {
        present
        turnCount
        latestTurnId
        compactionWatermarkSeq
        compactionWatermarkEpoch
        historyResetsCount
        readError
      }
      memoryDigest {
        present
        revision
        digestSha256
        bytes
        factCount
        derivedCount
      }
      librarianMolt {
        writerKind
        writerState
        pendingMoltJson
        pendingMoltCategories
        availableActs
      }
    }
  }
`

type InternalsAnswer = KeeperMemoryInternalsReadQuery['response']['keeperMemoryOsInternals']

/** The pending molt as the JSON object the server holds; `null` when none is pending. */
function pendingMoltOf(pendingMoltJson: string | null | undefined): Result<unknown, ApiError> {
  if (pendingMoltJson === null || pendingMoltJson === undefined) return ok(null)
  try {
    return ok(JSON.parse(pendingMoltJson))
  } catch {
    return err(decodeFailed('Memory OS 응답의 대기 molt 값을 읽을 수 없습니다.'))
  }
}

function decodeKeeperMemoryInternals(
  answer: InternalsAnswer,
): Result<KeeperMemoryInternalsLive, ApiError> {
  const pendingMolt = pendingMoltOf(answer.librarianMolt.pendingMoltJson)
  if (!pendingMolt.ok) return pendingMolt
  const availableActs: MemoryRecoveryAct[] = []
  for (const name of answer.librarianMolt.availableActs) {
    const act = memoryRecoveryAct(name)
    if (act === null) return err(decodeFailed(`Memory OS 응답에 모르는 조치가 있습니다: ${name}`))
    availableActs.push(act)
  }
  const { compaction, canonicalTurns, memoryDigest, librarianMolt } = answer
  return ok({
    keeper: answer.keeper,
    compaction: {
      present: compaction.present,
      epoch_count: compaction.epochCount,
      archived_turns_count: compaction.archivedTurnsCount,
      anchor_bytes: compaction.anchorBytes,
      latest_epoch_id: compaction.latestEpochId ?? null,
      observations_count: compaction.observationsCount,
      covers_through_turn: compaction.coversThroughTurn ?? null,
      archived_epochs_through: compaction.archivedEpochsThrough ?? null,
      read_error: compaction.readError ?? null,
    },
    canonical_turns: {
      present: canonicalTurns.present,
      turn_count: canonicalTurns.turnCount,
      latest_turn_id: canonicalTurns.latestTurnId ?? null,
      compaction_watermark_seq: canonicalTurns.compactionWatermarkSeq ?? null,
      compaction_watermark_epoch: canonicalTurns.compactionWatermarkEpoch ?? null,
      history_resets_count: canonicalTurns.historyResetsCount,
      read_error: canonicalTurns.readError ?? null,
    },
    memory_digest: {
      present: memoryDigest.present,
      revision: memoryDigest.revision ?? null,
      digest_sha256: memoryDigest.digestSha256 ?? null,
      bytes: memoryDigest.bytes,
      fact_count: memoryDigest.factCount,
      derived_count: memoryDigest.derivedCount,
    },
    librarian_molt: {
      writer_kind: librarianMolt.writerKind,
      writer_state: librarianMolt.writerState ?? null,
      pending_molt: pendingMolt.value,
      pending_molt_categories: librarianMolt.pendingMoltCategories,
      available_acts: availableActs,
    },
  })
}

export async function readKeeperMemoryInternals(
  keeper: string,
  opts: FetchRelayQueryOptions,
): Promise<Result<KeeperMemoryInternalsLive, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperMemoryInternalsReadQuery>(
    keeperMemoryInternalsReadQuery,
    { keeper },
    opts,
  )
  if (!res.ok) return res
  // An answer without the object is a broken contract, not an empty Memory. The
  // check reads an `unknown` alias so the decoder keeps the generated type.
  const answered: unknown = res.value.keeperMemoryOsInternals
  if (!isRecord(answered) || !isRecord(answered.compaction) || !isRecord(answered.canonicalTurns)
    || !isRecord(answered.memoryDigest) || !isRecord(answered.librarianMolt)) {
    return err(decodeFailed('Memory OS 응답을 확인할 수 없습니다.'))
  }
  return decodeKeeperMemoryInternals(res.value.keeperMemoryOsInternals)
}
