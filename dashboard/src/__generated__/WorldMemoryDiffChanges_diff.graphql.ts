/**
 * @generated SignedSource<<3b8479c2bfcbab30bb241937c277ad9c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type WorldMemoryDiffClaimChangeKind = "ADDED" | "RETRACTED" | "UPDATED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WorldMemoryDiffChanges_diff$data = {
  readonly changes: ReadonlyArray<{
    readonly __typename: "WorldMemoryDiffAddedEdge";
    readonly recordedAt: number | null | undefined;
  } | {
    readonly __typename: "WorldMemoryDiffClaimChange";
    readonly actor: string;
    readonly claim: string;
    readonly claimId: string;
    readonly kind: WorldMemoryDiffClaimChangeKind;
    readonly previousClaim: string | null | undefined;
    readonly recordedAt: number | null | undefined;
    readonly seq: number;
    readonly summary: string;
  } | {
    readonly __typename: "WorldMemoryDiffUpdatedIndex";
    readonly recordedAt: number | null | undefined;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  }>;
  readonly " $fragmentType": "WorldMemoryDiffChanges_diff";
};
export type WorldMemoryDiffChanges_diff$key = {
  readonly " $data"?: WorldMemoryDiffChanges_diff$data;
  readonly " $fragmentSpreads": FragmentRefs<"WorldMemoryDiffChanges_diff">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v1 = [
  (v0/*:: as any*/)
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "WorldMemoryDiffChanges_diff",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "changes",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "__typename",
          "storageKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "seq",
              "storageKey": null
            },
            (v0/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "kind",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "claimId",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "actor",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "summary",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "claim",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "previousClaim",
              "storageKey": null
            }
          ],
          "type": "WorldMemoryDiffClaimChange",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "WorldMemoryDiffAddedEdge",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "WorldMemoryDiffUpdatedIndex",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "WorldMemoryDiff",
  "abstractKey": null
};
})();

(node as any).hash = "adc822ed80eb6c8bafb2ad204cca2c6c";

export default node;
