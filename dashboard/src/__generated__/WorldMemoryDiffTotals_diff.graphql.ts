/**
 * @generated SignedSource<<b1987d283cbebb72f62491a3fc875f55>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type WorldMemoryDiffClaimChangeKind = "ADDED" | "RETRACTED" | "UPDATED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WorldMemoryDiffTotals_diff$data = {
  readonly changes: ReadonlyArray<{
    readonly __typename: "WorldMemoryDiffClaimChange";
    readonly kind: WorldMemoryDiffClaimChangeKind;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  }>;
  readonly retrievalHeat: {
    readonly cold: number;
    readonly hot: number;
    readonly neverRetrieved: number;
    readonly warm: number;
  } | null | undefined;
  readonly " $fragmentType": "WorldMemoryDiffTotals_diff";
};
export type WorldMemoryDiffTotals_diff$key = {
  readonly " $data"?: WorldMemoryDiffTotals_diff$data;
  readonly " $fragmentSpreads": FragmentRefs<"WorldMemoryDiffTotals_diff">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "WorldMemoryDiffTotals_diff",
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
              "name": "kind",
              "storageKey": null
            }
          ],
          "type": "WorldMemoryDiffClaimChange",
          "abstractKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "MemoryRetrievalHeat",
      "kind": "LinkedField",
      "name": "retrievalHeat",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "hot",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "warm",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "cold",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "neverRetrieved",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "WorldMemoryDiff",
  "abstractKey": null
};

(node as any).hash = "abf65d77df6bf2574aed1142afa72696";

export default node;
