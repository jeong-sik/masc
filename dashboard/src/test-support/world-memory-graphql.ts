// Test-support helper for stubbing `Query.worldMemory` (`MemoryTabWorldMemoryQuery`).

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

export function isWorldMemoryGraphql(input: RequestInfo | URL): boolean {
  const raw = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
  const url = new URL(raw, 'http://localhost')
  return url.pathname === '/graphql' && url.searchParams.get('operationName') === 'MemoryTabWorldMemoryQuery'
}

function mapProposals(provenance: unknown) {
  if (!isRecord(provenance)) return []
  if (provenance.kind === 'proposed_by') {
    return typeof provenance.keeper_id === 'string'
      ? [
          {
            keeperId: provenance.keeper_id,
            sourceFactIds: Array.isArray(provenance.source_fact_ids)
              ? provenance.source_fact_ids.map(String)
              : [],
          },
        ]
      : []
  }
  if (provenance.kind === 'proposed_by_keepers' && Array.isArray(provenance.proposals)) {
    return provenance.proposals
      .filter(isRecord)
      .filter((p) => typeof p.keeper_id === 'string')
      .map((p) => ({
        keeperId: String(p.keeper_id),
        sourceFactIds: Array.isArray(p.source_fact_ids) ? p.source_fact_ids.map(String) : [],
      }))
  }
  return []
}

function mapStage(raw: unknown): string {
  const upper = typeof raw === 'string' ? raw.trim().toUpperCase() : ''
  if (
    upper === 'WORKING'
    || upper === 'CONSOLIDATED'
    || upper === 'CANONICAL'
    || upper === 'SUPERSEDED'
    || upper === 'MOLTED'
  ) {
    return upper
  }
  return 'WORKING'
}

function mapWriterState(raw: unknown): string {
  const upper = typeof raw === 'string' ? raw.trim().toUpperCase() : ''
  if (
    upper === 'BOOTING'
    || upper === 'RETIRED'
    || upper === 'IDLE'
    || upper === 'ASKING'
    || upper === 'RESTING'
    || upper === 'REFUSED_AT_BOTTOM'
    || upper === 'STOPPED'
  ) {
    return upper
  }
  return 'IDLE'
}

export function worldMemoryGraphqlBody(restDoc: unknown) {
  const root = isRecord(restDoc) ? restDoc : {}
  const d = isRecord(root.data) ? root.data : root
  const state = d.ledger_state === 'missing' ? 'MISSING' : 'AVAILABLE'
  const inv = isRecord(d.inventory) ? d.inventory : {}
  const mvcc = isRecord(d.world_mvcc) ? d.world_mvcc : null
  const briefing = isRecord(d.briefing) ? d.briefing : null

  const claims = Array.isArray(d.claims)
    ? d.claims.filter(isRecord).map((c) => ({
        claimId: String(c.claim_id ?? ''),
        claim: String(c.claim ?? ''),
        stage: mapStage(c.stage),
        supportingKeepers: Array.isArray(c.supporting_keepers) ? c.supporting_keepers.map(String) : [],
        supportCount: typeof c.support_count === 'number' ? c.support_count : 0,
        category: typeof c.category === 'string' && c.category.trim() ? c.category : 'fact',
        scope: typeof c.scope === 'string' && c.scope.trim() ? c.scope : 'workspace',
        facets: Array.isArray(c.facets) ? c.facets.map(String) : [],
        revision: typeof c.revision === 'number' ? c.revision : 1,
        proposals: mapProposals(c.provenance),
      }))
    : []

  const edges = Array.isArray(d.edges)
    ? d.edges.filter(isRecord).map((e) => ({
        fromFactId: String(e.from_fact_id ?? ''),
        toFactId: String(e.to_fact_id ?? ''),
        kind: typeof e.kind === 'string' ? e.kind.trim().toUpperCase() : 'REFINES',
        reason: typeof e.reason === 'string' ? e.reason : '',
        createdSeq: typeof e.created_seq === 'number' ? e.created_seq : 0,
      }))
    : []

  const conflicts = Array.isArray(d.active_conflicts)
    ? d.active_conflicts.filter(isRecord).map((cf) => {
        const id = String(cf.conflict_id ?? '')
        const parts = id.split(':')
        const members = Array.isArray(cf.competing_claims)
          ? cf.competing_claims.filter(isRecord).map((cc) => ({
              claimId: String(cc.claim_sha256 ?? ''),
              claim: String(cc.claim ?? ''),
              stage: mapStage(cc.origin),
              supportingKeepers: typeof cc.keeper_id === 'string' ? [cc.keeper_id] : [],
              category: typeof cc.category === 'string' && cc.category.trim() ? cc.category : 'fact',
            }))
          : []
        return {
          fromFactId: parts[0] || members[0]?.claimId || id || 'from',
          toFactId: parts[1] || members[1]?.claimId || 'to',
          reason: String(cf.description ?? ''),
          members,
        }
      })
    : []

  const lw = isRecord(d.librarian_writers) ? d.librarian_writers : null
  const writers =
    lw && lw.writers === 'running'
      ? {
          errorCount: typeof lw.error === 'number' ? lw.error : 0,
          warnCount: typeof lw.warn === 'number' ? lw.warn : 0,
          keepers: Array.isArray(lw.keepers)
            ? lw.keepers.filter(isRecord).map((k) => {
                const row = isRecord(k.row) ? k.row : k
                const sf = isRecord(row.snapshot_file) ? row.snapshot_file : null
                let snapshotFile: Record<string, unknown> | null = null
                if (sf) {
                  if (typeof sf.fault === 'string') {
                    snapshotFile = { kind: sf.fault.toUpperCase(), sha: null, bytes: null }
                  } else if (typeof sf.sha === 'string') {
                    snapshotFile = {
                      kind: 'PRESENT',
                      sha: sf.sha,
                      bytes: typeof sf.bytes === 'number' ? sf.bytes : null,
                    }
                  }
                }
                return {
                  keeper: String(k.keeper ?? ''),
                  state: mapWriterState(row.state),
                  stopReason:
                    typeof row.stop === 'string'
                      ? row.stop
                      : typeof row.stop_reason === 'string'
                        ? row.stop_reason
                        : typeof row.stopped === 'string'
                          ? row.stopped
                          : null,
                  availableActs: Array.isArray(row.available_acts)
                    ? row.available_acts.map((a) => String(a).toUpperCase())
                    : [],
                  snapshotFile,
                }
              })
            : [],
        }
      : null

  const hasDigest =
    state === 'AVAILABLE'
    && (briefing?.status === 'current'
      || typeof mvcc?.digest_sha256 === 'string'
      || typeof inv.ledger_sha256 === 'string')

  const digest = hasDigest
    ? {
        sha256: String(mvcc?.digest_sha256 ?? inv.ledger_sha256 ?? 'digest-sha'),
        text: typeof briefing?.text === 'string' ? briefing.text : '',
        factCount:
          typeof briefing?.source_ids_count === 'number'
            ? briefing.source_ids_count
            : typeof inv.facts_count === 'number'
              ? inv.facts_count
              : claims.length,
        digestRevision: typeof mvcc?.digest_revision === 'number' ? mvcc.digest_revision : 1,
        canonicalCount: typeof mvcc?.canonical_count === 'number' ? mvcc.canonical_count : 0,
        wikiCount: typeof mvcc?.wiki_count === 'number' ? mvcc.wiki_count : 0,
        artifactCount: typeof mvcc?.artifact_count === 'number' ? mvcc.artifact_count : 0,
        resourceCount: typeof mvcc?.resource_count === 'number' ? mvcc.resource_count : 0,
      }
    : null

  const recent = isRecord(d.recent_batches) ? d.recent_batches : null
  const log =
    state === 'MISSING' || !recent
      ? null
      : recent.status === 'unavailable'
        ? { __typename: 'WorldMemoryLogUnavailable', error: String(recent.error ?? 'unavailable') }
        : recent.status === 'available'
          ? {
              __typename: 'WorldMemoryLogAvailable',
              lastCommittedSeq:
                typeof recent.last_committed_seq === 'number' ? recent.last_committed_seq : 0,
            }
          : null

  return {
    data: {
      worldMemory: {
        state,
        indexCount: typeof mvcc?.index_count === 'number' ? mvcc.index_count : 0,
        digest,
        claims,
        edges,
        conflicts,
        writers,
        log,
      },
    },
  }
}
