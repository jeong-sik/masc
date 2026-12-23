/**
 * @generated SignedSource<<e27458741ffff7f41abdde95c33a46aa>>
 * @relayHash 9487b67b09add343ed304c5910450453
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7c00d806b8d58af3022e1da6482817f1fdd7fa780f01c74daf2b2e99ee1b7704

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalVerificationRunsQuery$variables = {
  id: string;
};
export type GoalVerificationRunsQuery$data = {
  readonly node: {
    readonly __typename: string;
    readonly goal: {
      readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsList_goal">;
    } | null | undefined;
  } | null | undefined;
};
export type GoalVerificationRunsQuery = {
  response: GoalVerificationRunsQuery$data;
  variables: GoalVerificationRunsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "id"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "id"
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
  "name": "id",
  "storageKey": null
},
v4 = [
  {
    "kind": "Literal",
    "name": "first",
    "value": 5
  }
],
v5 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "GoalVerificationRunsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "node",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "fragment": {
              "kind": "InlineFragment",
              "selections": [
                {
                  "args": null,
                  "kind": "FragmentSpread",
                  "name": "GoalVerificationRunsList_goal"
                }
              ],
              "type": "Goal",
              "abstractKey": null
            },
            "kind": "AliasedInlineFragmentSpread",
            "name": "goal"
          }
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
    "name": "GoalVerificationRunsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "node",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": (v4/*:: as any*/),
                "concreteType": "GoalVerificationReviewRunConnection",
                "kind": "LinkedField",
                "name": "verificationRuns",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "totalCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "GoalVerificationReviewRunEdge",
                    "kind": "LinkedField",
                    "name": "edges",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "GoalVerificationReviewRun",
                        "kind": "LinkedField",
                        "name": "node",
                        "plural": false,
                        "selections": [
                          (v3/*:: as any*/),
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "runId",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "authorityActor",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "concreteType": null,
                            "kind": "LinkedField",
                            "name": "state",
                            "plural": false,
                            "selections": [
                              (v2/*:: as any*/),
                              {
                                "kind": "InlineFragment",
                                "selections": [
                                  {
                                    "alias": null,
                                    "args": null,
                                    "kind": "ScalarField",
                                    "name": "running",
                                    "storageKey": null
                                  }
                                ],
                                "type": "GoalVerificationRunRunning",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": [
                                  {
                                    "alias": null,
                                    "args": null,
                                    "kind": "ScalarField",
                                    "name": "evaluatorRuntime",
                                    "storageKey": null
                                  },
                                  {
                                    "alias": null,
                                    "args": null,
                                    "concreteType": "GoalEvaluatedVerdict",
                                    "kind": "LinkedField",
                                    "name": "evaluatedVerdict",
                                    "plural": false,
                                    "selections": [
                                      {
                                        "alias": null,
                                        "args": null,
                                        "kind": "ScalarField",
                                        "name": "decision",
                                        "storageKey": null
                                      },
                                      {
                                        "alias": null,
                                        "args": null,
                                        "kind": "ScalarField",
                                        "name": "reason",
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
                                    "name": "outcome",
                                    "plural": false,
                                    "selections": [
                                      (v2/*:: as any*/),
                                      {
                                        "kind": "InlineFragment",
                                        "selections": [
                                          {
                                            "alias": null,
                                            "args": null,
                                            "kind": "ScalarField",
                                            "name": "reviewed",
                                            "storageKey": null
                                          }
                                        ],
                                        "type": "GoalVerificationOutcomeReviewed",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": [
                                          {
                                            "alias": null,
                                            "args": null,
                                            "kind": "ScalarField",
                                            "name": "committed",
                                            "storageKey": null
                                          }
                                        ],
                                        "type": "GoalVerificationOutcomeCommitted",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v5/*:: as any*/),
                                        "type": "GoalVerificationOutcomeDeferred",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v5/*:: as any*/),
                                        "type": "GoalVerificationOutcomeRaised",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v5/*:: as any*/),
                                        "type": "GoalVerificationOutcomeSuperseded",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v5/*:: as any*/),
                                        "type": "GoalVerificationOutcomeReviewCancelled",
                                        "abstractKey": null
                                      }
                                    ],
                                    "storageKey": null
                                  }
                                ],
                                "type": "GoalVerificationRunCompleted",
                                "abstractKey": null
                              }
                            ],
                            "storageKey": null
                          },
                          (v2/*:: as any*/)
                        ],
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "cursor",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PageInfo",
                    "kind": "LinkedField",
                    "name": "pageInfo",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "endCursor",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "hasNextPage",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "storageKey": "verificationRuns(first:5)"
              },
              {
                "alias": null,
                "args": (v4/*:: as any*/),
                "filters": null,
                "handle": "connection",
                "key": "GoalVerificationRunsList_verificationRuns",
                "kind": "LinkedHandle",
                "name": "verificationRuns"
              }
            ],
            "type": "Goal",
            "abstractKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "9487b67b09add343ed304c5910450453",
    "id": "7c00d806b8d58af3022e1da6482817f1fdd7fa780f01c74daf2b2e99ee1b7704",
    "metadata": {},
    "name": "GoalVerificationRunsQuery",
    "operationKind": "query",
    "text": "query GoalVerificationRunsQuery(\n  $id: ID!\n) {\n  node(id: $id) {\n    __typename\n    ...GoalVerificationRunsList_goal\n    id\n  }\n}\n\nfragment GoalVerificationRunsList_goal on Goal {\n  verificationRuns(first: 5) {\n    totalCount\n    edges {\n      node {\n        id\n        ...GoalVerificationRunsRow_run\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n  }\n  id\n}\n\nfragment GoalVerificationRunsRow_run on GoalVerificationReviewRun {\n  runId\n  authorityActor\n  state {\n    __typename\n    ... on GoalVerificationRunRunning {\n      running\n    }\n    ... on GoalVerificationRunCompleted {\n      evaluatorRuntime\n      evaluatedVerdict {\n        decision\n        reason\n      }\n      outcome {\n        __typename\n        ... on GoalVerificationOutcomeReviewed {\n          reviewed\n        }\n        ... on GoalVerificationOutcomeCommitted {\n          committed\n        }\n        ... on GoalVerificationOutcomeDeferred {\n          detail\n        }\n        ... on GoalVerificationOutcomeRaised {\n          detail\n        }\n        ... on GoalVerificationOutcomeSuperseded {\n          detail\n        }\n        ... on GoalVerificationOutcomeReviewCancelled {\n          detail\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "5eb11ff39394688df54dbc70e2ea8c05";

export default node;
