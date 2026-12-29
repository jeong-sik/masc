/**
 * @generated SignedSource<<7d18f924a219b23836b80558bc38b392>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type WorldMemoryDiffClaimChangeKind = "ADDED" | "RETRACTED" | "UPDATED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WorldMemoryChronologyModel_diff$data = {
  readonly changes: ReadonlyArray<{
    readonly __typename: "WorldMemoryDiffAddedEdge";
    readonly endpoints: {
      readonly fromClaim: string;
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

(node as any).hash = "7472cc3c2c1c76fc41b1fee72adb6b91";

export default node;
