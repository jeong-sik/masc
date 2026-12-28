/**
 * @generated SignedSource<<61a97f82a72bcc6a2a229d33e16e2282>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type WorldMemoryDiffClaimChangeKind = "ADDED" | "RETRACTED" | "UPDATED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WorldMemoryDiffFlow_diff$data = {
  readonly changes: ReadonlyArray<{
    readonly __typename: "WorldMemoryDiffAddedEdge";
    readonly recordedAt: number | null | undefined;
  } | {
    readonly __typename: "WorldMemoryDiffClaimChange";
    readonly kind: WorldMemoryDiffClaimChangeKind;
    readonly recordedAt: number | null | undefined;
  } | {
    readonly __typename: "WorldMemoryDiffUpdatedIndex";
    readonly recordedAt: number | null | undefined;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  }>;
  readonly range: {
    readonly endTotal: number | null | undefined;
  };
  readonly " $fragmentType": "WorldMemoryDiffFlow_diff";
};
export type WorldMemoryDiffFlow_diff$key = {
  readonly " $data"?: WorldMemoryDiffFlow_diff$data;
  readonly " $fragmentSpreads": FragmentRefs<"WorldMemoryDiffFlow_diff">;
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
  "name": "WorldMemoryDiffFlow_diff",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "MemoryDiffRange",
      "kind": "LinkedField",
      "name": "range",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "endTotal",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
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
            (v0/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "kind",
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

(node as any).hash = "2dd4b0b9907603d8fe105b8a7db2ebbe";

export default node;
