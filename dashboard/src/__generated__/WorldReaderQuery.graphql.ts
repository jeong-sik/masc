/**
 * @generated SignedSource<<f46be511cc21135d724383200ff54467>>
 * @relayHash 8c6e36783ae29b95d4c2f9e229531358
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 86fcf970179f94e73a35f988821ea7e821f666f7a696f2f2e13ada3abf756f63

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type MemoryDiffWindow = "WINDOW_24H" | "WINDOW_30D" | "WINDOW_7D" | "%future added value";
export type WorldMemoryState = "AVAILABLE" | "MISSING" | "%future added value";
export type WorldReaderQuery$variables = {
  window: MemoryDiffWindow;
};
export type WorldReaderQuery$data = {
  readonly worldMemoryDiff: {
    readonly __typename: string;
    readonly detail?: string;
    readonly diff: {
      readonly observerLimits: {
        readonly excerptChars: number;
        readonly questionChars: number;
      };
      readonly storeState: WorldMemoryState;
      readonly " $fragmentSpreads": FragmentRefs<"WorldMemoryChronologyModel_diff">;
    } | null | undefined;
  };
};
export type WorldReaderQuery = {
  response: WorldReaderQuery$data;
  variables: WorldReaderQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "window"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "window",
    "variableName": "window"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "storeState",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "concreteType": "WorldObserverLimits",
  "kind": "LinkedField",
  "name": "observerLimits",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "questionChars",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "excerptChars",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observedRev",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "missingEvidence",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "retainedFromSeq",
  "storageKey": null
},
v8 = {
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
      "name": "fromUnix",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "toUnix",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "seq",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "claimId",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "concreteType": "WorldMemoryDiffCurrentRef",
  "kind": "LinkedField",
  "name": "currentRef",
  "plural": false,
  "selections": [
    (v12/*:: as any*/),
    (v13/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "category",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "changes",
  "plural": true,
  "selections": [
    (v2/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v9/*:: as any*/),
        (v10/*:: as any*/),
        (v11/*:: as any*/),
        (v12/*:: as any*/),
        (v13/*:: as any*/),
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
        },
        (v14/*:: as any*/)
      ],
      "type": "WorldMemoryDiffClaimChange",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v9/*:: as any*/),
        (v10/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "fromFactId",
          "storageKey": null
        },
        (v14/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": "WorldMemoryDiffReplacement",
          "kind": "LinkedField",
          "name": "replacement",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "predecessorFactId",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "predecessorClaim",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "successorClaim",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "WorldMemoryDiffEndpoints",
          "kind": "LinkedField",
          "name": "endpoints",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "toFactId",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "fromClaim",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "toClaim",
              "storageKey": null
            },
            (v11/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "reason",
              "storageKey": null
            }
          ],
          "storageKey": null
        }
      ],
      "type": "WorldMemoryDiffAddedEdge",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v9/*:: as any*/),
        (v10/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "targetId",
          "storageKey": null
        }
      ],
      "type": "WorldMemoryDiffUpdatedIndex",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v16 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "detail",
      "storageKey": null
    }
  ],
  "type": "MemoryDiffUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WorldReaderQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "worldMemoryDiff",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "fragment": {
              "kind": "InlineFragment",
              "selections": [
                (v3/*:: as any*/),
                (v4/*:: as any*/),
                {
                  "kind": "InlineDataFragmentSpread",
                  "name": "WorldMemoryChronologyModel_diff",
                  "selections": [
                    (v5/*:: as any*/),
                    (v6/*:: as any*/),
                    (v7/*:: as any*/),
                    (v8/*:: as any*/),
                    (v15/*:: as any*/)
                  ],
                  "args": null,
                  "argumentDefinitions": []
                }
              ],
              "type": "WorldMemoryDiff",
              "abstractKey": null
            },
            "kind": "AliasedInlineFragmentSpread",
            "name": "diff"
          },
          (v16/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WorldReaderQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "worldMemoryDiff",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/),
              (v15/*:: as any*/)
            ],
            "type": "WorldMemoryDiff",
            "abstractKey": null
          },
          (v16/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "8c6e36783ae29b95d4c2f9e229531358",
    "id": "86fcf970179f94e73a35f988821ea7e821f666f7a696f2f2e13ada3abf756f63",
    "metadata": {},
    "name": "WorldReaderQuery",
    "operationKind": "query",
    "text": "query WorldReaderQuery(\n  $window: MemoryDiffWindow!\n) {\n  worldMemoryDiff(window: $window) {\n    __typename\n    ... on WorldMemoryDiff {\n      storeState\n      observerLimits {\n        questionChars\n        excerptChars\n      }\n      ...WorldMemoryChronologyModel_diff\n    }\n    ... on MemoryDiffUnavailable {\n      detail\n    }\n  }\n}\n\nfragment WorldMemoryChronologyModel_diff on WorldMemoryDiff {\n  observedRev\n  missingEvidence\n  retainedFromSeq\n  range {\n    fromUnix\n    toUnix\n  }\n  changes {\n    __typename\n    ... on WorldMemoryDiffClaimChange {\n      seq\n      recordedAt\n      kind\n      claimId\n      revision\n      actor\n      summary\n      claim\n      previousClaim\n      currentRef {\n        claimId\n        revision\n        category\n      }\n    }\n    ... on WorldMemoryDiffAddedEdge {\n      seq\n      recordedAt\n      fromFactId\n      currentRef {\n        claimId\n        revision\n        category\n      }\n      replacement {\n        predecessorFactId\n        predecessorClaim\n        successorClaim\n      }\n      endpoints {\n        toFactId\n        fromClaim\n        toClaim\n        kind\n        reason\n      }\n    }\n    ... on WorldMemoryDiffUpdatedIndex {\n      seq\n      recordedAt\n      targetId\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "acdb2366a127e044f0d49e16d95c1492";

export default node;
