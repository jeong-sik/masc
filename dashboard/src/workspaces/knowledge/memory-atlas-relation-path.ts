import { makeEdgePath, readWorldAtlasRelation, type GraphEdge, type GraphEdgePath, type GraphNodeBox, type WorldSynthesisSnapshot } from './memory-graph-model'

interface ArchivedRelation {
  readonly snapshot: WorldSynthesisSnapshot
  readonly ordinal: number
}

/** Preserve authoritative relation evidence and build SVG paths only when a scene reads them. */
export class WorldAtlasPlacedRelation implements GraphEdgePath {
  readonly fromId: string
  readonly toId: string
  private metadata?: GraphEdge
  private geometry?: ReturnType<typeof makeEdgePath>

  constructor(
    private readonly source: GraphEdge | ArchivedRelation,
    private readonly from: GraphNodeBox,
    private readonly to: GraphNodeBox,
  ) {
    this.fromId = from.id
    this.toId = to.id
  }

  private get relation() {
    const { source } = this
    return this.metadata ??= 'snapshot' in source
      ? readWorldAtlasRelation(source.snapshot, source.ordinal, this.from.rawId, this.to.rawId)
      : source
  }

  private get path() {
    return this.geometry ??= makeEdgePath(this.from, this.to, true)
  }

  get id() { return this.relation.id }
  get kind() { return this.relation.kind }
  get label() { return this.relation.label }
  get reason() { return this.relation.reason }
  get replacementRevision() { return this.relation.replacementRevision }
  get dashed() { return this.relation.dashed }
  get tone() { return this.relation.tone }
  get pathD() { return this.path.pathD }
  get pathBounds() { return this.path.pathBounds }
  get labelX() { return this.path.labelX }
  get labelY() { return this.path.labelY }
}
