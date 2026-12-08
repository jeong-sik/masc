/**
 * @generated SignedSource<<d4b99c39aefa63e78dd1dbd48bae0e47>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type pulseTaskLoopResult_result$data = {
  readonly __typename: "TaskLoopSnapshot";
  readonly approved: number;
  readonly details: {
    readonly " $fragmentSpreads": FragmentRefs<"pulseTaskLoopDetails_snapshot">;
  } | null | undefined;
  readonly generatedAt: string;
  readonly primary: {
    readonly " $fragmentSpreads": FragmentRefs<"pulseTaskLoopPrimary_snapshot">;
  } | null | undefined;
  readonly rejected: number;
  readonly unreadableRows: number;
  readonly windowDays: number;
  readonly windowEnd: string;
  readonly windowStart: string;
  readonly " $fragmentType": "pulseTaskLoopResult_result";
} | {
  readonly __typename: "TaskLoopUnreadable";
  readonly error: string;
  readonly generatedAt: string;
  readonly windowDays: number;
  readonly " $fragmentType": "pulseTaskLoopResult_result";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "pulseTaskLoopResult_result";
};
export type pulseTaskLoopResult_result$key = {
  readonly " $data"?: pulseTaskLoopResult_result$data;
  readonly " $fragmentSpreads": FragmentRefs<"pulseTaskLoopResult_result">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "windowDays",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "generatedAt",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "pulseTaskLoopResult_result",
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
        (v1/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "windowStart",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "windowEnd",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "approved",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "rejected",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "unreadableRows",
          "storageKey": null
        },
        {
          "fragment": {
            "kind": "InlineFragment",
            "selections": [
              {
                "args": null,
                "kind": "FragmentSpread",
                "name": "pulseTaskLoopPrimary_snapshot"
              }
            ],
            "type": "TaskLoopSnapshot",
            "abstractKey": null
          },
          "kind": "AliasedInlineFragmentSpread",
          "name": "primary"
        },
        {
          "fragment": {
            "kind": "InlineFragment",
            "selections": [
              {
                "args": null,
                "kind": "FragmentSpread",
                "name": "pulseTaskLoopDetails_snapshot"
              }
            ],
            "type": "TaskLoopSnapshot",
            "abstractKey": null
          },
          "kind": "AliasedInlineFragmentSpread",
          "name": "details"
        }
      ],
      "type": "TaskLoopSnapshot",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/),
        (v1/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "error",
          "storageKey": null
        }
      ],
      "type": "TaskLoopUnreadable",
      "abstractKey": null
    }
  ],
  "type": "TaskLoopResult",
  "abstractKey": "__isTaskLoopResult"
};
})();

(node as any).hash = "c7a887e830beceb8f9efe849aa0eb1bb";

export default node;
