/**
 * @generated SignedSource<<985745268330bfae1b0751fd9f168e70>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type WorldMemoryDiffClaimChangeKind = "ADDED" | "RETRACTED" | "UPDATED" | "%future added value";
export type WorldMemoryEdgeKind = "CONTRADICTS" | "REFINES" | "SUPERSEDES" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WorldMemoryChronologyModel_diff$data = {
  readonly changes: ReadonlyArray<{
    readonly __typename: "WorldMemoryDiffAddedEdge";
    readonly currentRef: {
      readonly category: string;
      readonly claimId: string;
      readonly revision: number;
    } | null | undefined;
    readonly endpoints: {
      readonly fromClaim: string;
      readonly kind: WorldMemoryEdgeKind;
      readonly reason: string;
      readonly toClaim: string;
      readonly toFactId: string;
    } | null | undefined;
    readonly fromFactId: string;
    readonly recordedAt: number | null | undefined;
    readonly replacement: {
      readonly predecessorClaim: string;
      readonly predecessorFactId: string;
      readonly successorClaim: string;
    } | null | undefined;
    readonly seq: number;
  } | {
    readonly __typename: "WorldMemoryDiffClaimChange";
    readonly actor: string;
    readonly claim: string;
    readonly claimId: string;
    readonly currentRef: {
      readonly category: string;
      readonly claimId: string;
      readonly revision: number;
    } | null | undefined;
    readonly kind: WorldMemoryDiffClaimChangeKind;
    readonly previousClaim: string | null | undefined;
    readonly recordedAt: number | null | undefined;
    readonly revision: number;
    readonly seq: number;
    readonly summary: string;
  } | {
    readonly __typename: "WorldMemoryDiffUpdatedIndex";
    readonly recordedAt: number | null | undefined;
    readonly seq: number;
    readonly targetId: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  }>;
  readonly missingEvidence: number;
  readonly observedRev: number;
  readonly range: {
    readonly fromUnix: number | null | undefined;
    readonly toUnix: number | null | undefined;
  };
  readonly retainedFromSeq: number | null | undefined;
  readonly " $fragmentType": "WorldMemoryChronologyModel_diff";
};
export type WorldMemoryChronologyModel_diff$key = {
  readonly " $data"?: WorldMemoryChronologyModel_diff$data;
  readonly " $fragmentSpreads": FragmentRefs<"WorldMemoryChronologyModel_diff">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "WorldMemoryChronologyModel_diff"
};

(node as any).hash = "a395f4f255e2100d7f15f974c7e674cc";

export default node;
