/**
 * @generated SignedSource<<a5e6d5ea015fd2d232697177bcb89ea3>>
 * @relayHash 2ffd714aa19b3637f4a5109f7a4c4ca4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f3942bf57052264bc9ef899bb0cc1076aa3d2019828df3bdc9e542fba59f73b6

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type MemoryDiffWindow = "WINDOW_24H" | "WINDOW_30D" | "WINDOW_7D" | "%future added value";
export type WorldMemoryDiffReadsQuery$variables = {
  window: MemoryDiffWindow;
};
export type WorldMemoryDiffReadsQuery$data = {
  readonly worldMemoryDiff: {
    readonly __typename: "MemoryDiffUnavailable";
    readonly detail: string;
  } | {
    readonly __typename: "WorldMemoryDiff";
    readonly observedRev: number;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentSpreads": FragmentRefs<"MemoryTabDiff_query">;
};
export type WorldMemoryDiffReadsQuery = {
  response: WorldMemoryDiffReadsQuery$data;
  variables: WorldMemoryDiffReadsQuery$variables;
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
  "name": "observedRev",
  "storageKey": null
},
v4 = {
  "kind": "InlineFragment",
  "selections": [
    (v3/*:: as any*/)
  ],
  "type": "WorldMemoryDiff",
  "abstractKey": null
},
v5 = {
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
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "seq",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "claimId",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "concreteType": "WorldMemoryDiffCurrentRef",
  "kind": "LinkedField",
  "name": "currentRef",
  "plural": false,
  "selections": [
    (v9/*:: as any*/),
    (v10/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "category",
      "storageKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WorldMemoryDiffReadsQuery",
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
          (v4/*:: as any*/),
          (v5/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "args": null,
        "kind": "FragmentSpread",
        "name": "MemoryTabDiff_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WorldMemoryDiffReadsQuery",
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
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "missingEvidence",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "retainedFromSeq",
                "storageKey": null
              },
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
                    "name": "fromUnix",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "toUnix",
                    "storageKey": null
                  },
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
                  (v2/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      (v8/*:: as any*/),
                      (v9/*:: as any*/),
                      (v10/*:: as any*/),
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
                      (v11/*:: as any*/)
                    ],
                    "type": "WorldMemoryDiffClaimChange",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "fromFactId",
                        "storageKey": null
                      },
                      (v11/*:: as any*/),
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
                          (v8/*:: as any*/),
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
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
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
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "2ffd714aa19b3637f4a5109f7a4c4ca4",
    "id": "f3942bf57052264bc9ef899bb0cc1076aa3d2019828df3bdc9e542fba59f73b6",
    "metadata": {},
    "name": "WorldMemoryDiffReadsQuery",
    "operationKind": "query",
    "text": "query WorldMemoryDiffReadsQuery(\n  $window: MemoryDiffWindow!\n) {\n  worldMemoryDiff(window: $window) {\n    __typename\n    ... on WorldMemoryDiff {\n      observedRev\n    }\n    ... on MemoryDiffUnavailable {\n      detail\n    }\n  }\n  ...MemoryTabDiff_query\n}\n\nfragment MemoryTabDiff_query on Query {\n  worldMemoryDiff(window: $window) {\n    __typename\n    ... on WorldMemoryDiff {\n      ...WorldMemoryChronologyModel_diff\n      ...WorldMemoryDiffTotals_diff\n      ...WorldMemoryDiffFlow_diff\n      ...WorldMemoryDiffChanges_diff\n    }\n  }\n}\n\nfragment WorldMemoryChronologyModel_diff on WorldMemoryDiff {\n  observedRev\n  missingEvidence\n  retainedFromSeq\n  range {\n    fromUnix\n    toUnix\n  }\n  changes {\n    __typename\n    ... on WorldMemoryDiffClaimChange {\n      seq\n      recordedAt\n      kind\n      claimId\n      revision\n      actor\n      summary\n      claim\n      previousClaim\n      currentRef {\n        claimId\n        revision\n        category\n      }\n    }\n    ... on WorldMemoryDiffAddedEdge {\n      seq\n      recordedAt\n      fromFactId\n      currentRef {\n        claimId\n        revision\n        category\n      }\n      replacement {\n        predecessorFactId\n        predecessorClaim\n        successorClaim\n      }\n      endpoints {\n        toFactId\n        fromClaim\n        toClaim\n        kind\n        reason\n      }\n    }\n    ... on WorldMemoryDiffUpdatedIndex {\n      seq\n      recordedAt\n      targetId\n    }\n  }\n}\n\nfragment WorldMemoryDiffChanges_diff on WorldMemoryDiff {\n  changes {\n    __typename\n    ... on WorldMemoryDiffClaimChange {\n      seq\n      recordedAt\n      kind\n      claimId\n      actor\n      summary\n      claim\n      previousClaim\n    }\n    ... on WorldMemoryDiffAddedEdge {\n      recordedAt\n    }\n    ... on WorldMemoryDiffUpdatedIndex {\n      recordedAt\n    }\n  }\n}\n\nfragment WorldMemoryDiffFlow_diff on WorldMemoryDiff {\n  range {\n    endTotal\n  }\n  changes {\n    __typename\n    ... on WorldMemoryDiffClaimChange {\n      recordedAt\n      kind\n    }\n    ... on WorldMemoryDiffAddedEdge {\n      recordedAt\n    }\n    ... on WorldMemoryDiffUpdatedIndex {\n      recordedAt\n    }\n  }\n}\n\nfragment WorldMemoryDiffTotals_diff on WorldMemoryDiff {\n  changes {\n    __typename\n    ... on WorldMemoryDiffClaimChange {\n      kind\n    }\n  }\n  retrievalHeat {\n    hot\n    warm\n    cold\n    neverRetrieved\n  }\n}\n"
  }
};
})();

(node as any).hash = "164d3654b5a3d68f0959db7696b927f1";

export default node;
