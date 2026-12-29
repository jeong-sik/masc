/**
 * @generated SignedSource<<74917a92ad3ef16309d10a21a4d7d4e6>>
 * @relayHash f2e3607284417efe12b751d81b7e6d85
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a4f06d151abf295f03e36ad96ddde56db84ade6c1b16a4e94e0432b286caa3ef

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WorldMemoryDiffReadsChangeQuery$variables = {
  seq: number;
};
export type WorldMemoryDiffReadsChangeQuery$data = {
  readonly worldMemoryDiff: {
    readonly __typename: "MemoryDiffUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentSpreads": FragmentRefs<"WorldMemoryChange_query">;
};
export type WorldMemoryDiffReadsChangeQuery = {
  response: WorldMemoryDiffReadsChangeQuery$data;
  variables: WorldMemoryDiffReadsChangeQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "seq"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "fromRev",
    "variableName": "seq"
  },
  {
    "kind": "Variable",
    "name": "toRev",
    "variableName": "seq"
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
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "seq",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "claimId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "concreteType": "WorldMemoryDiffCurrentRef",
  "kind": "LinkedField",
  "name": "currentRef",
  "plural": false,
  "selections": [
    (v7/*:: as any*/),
    (v8/*:: as any*/),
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
    "name": "WorldMemoryDiffReadsChangeQuery",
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
          (v3/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "args": null,
        "kind": "FragmentSpread",
        "name": "WorldMemoryChange_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WorldMemoryDiffReadsChangeQuery",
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
          (v3/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "observedRev",
                "storageKey": null
              },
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
                      (v4/*:: as any*/),
                      (v5/*:: as any*/),
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      (v8/*:: as any*/),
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
                      (v9/*:: as any*/)
                    ],
                    "type": "WorldMemoryDiffClaimChange",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v4/*:: as any*/),
                      (v5/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "fromFactId",
                        "storageKey": null
                      },
                      (v9/*:: as any*/),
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
                          (v6/*:: as any*/),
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
                      (v4/*:: as any*/),
                      (v5/*:: as any*/),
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
    "cacheID": "f2e3607284417efe12b751d81b7e6d85",
    "id": "a4f06d151abf295f03e36ad96ddde56db84ade6c1b16a4e94e0432b286caa3ef",
    "metadata": {},
    "name": "WorldMemoryDiffReadsChangeQuery",
    "operationKind": "query",
    "text": "query WorldMemoryDiffReadsChangeQuery(\n  $seq: Int!\n) {\n  worldMemoryDiff(fromRev: $seq, toRev: $seq) {\n    __typename\n    ... on MemoryDiffUnavailable {\n      detail\n    }\n  }\n  ...WorldMemoryChange_query\n}\n\nfragment WorldMemoryChange_query on Query {\n  worldMemoryDiff(fromRev: $seq, toRev: $seq) {\n    __typename\n    ... on WorldMemoryDiff {\n      ...WorldMemoryChronologyModel_diff\n    }\n  }\n}\n\nfragment WorldMemoryChronologyModel_diff on WorldMemoryDiff {\n  observedRev\n  missingEvidence\n  retainedFromSeq\n  range {\n    fromUnix\n    toUnix\n  }\n  changes {\n    __typename\n    ... on WorldMemoryDiffClaimChange {\n      seq\n      recordedAt\n      kind\n      claimId\n      revision\n      actor\n      summary\n      claim\n      previousClaim\n      currentRef {\n        claimId\n        revision\n        category\n      }\n    }\n    ... on WorldMemoryDiffAddedEdge {\n      seq\n      recordedAt\n      fromFactId\n      currentRef {\n        claimId\n        revision\n        category\n      }\n      replacement {\n        predecessorFactId\n        predecessorClaim\n        successorClaim\n      }\n      endpoints {\n        toFactId\n        fromClaim\n        toClaim\n        kind\n        reason\n      }\n    }\n    ... on WorldMemoryDiffUpdatedIndex {\n      seq\n      recordedAt\n      targetId\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9676f996e00aad447556444966a8fb60";

export default node;
