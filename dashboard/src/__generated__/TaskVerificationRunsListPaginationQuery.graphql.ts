/**
 * @generated SignedSource<<7bd051664b36aed7bf5b5a85c6c15652>>
 * @relayHash 929d36fe97f2d94edeca5e5a478984cf
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 8e224e6f4033bb0714fa17c10e437889df87db0e48863b67551b985c9d36a773

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type TaskVerificationRunsListPaginationQuery$variables = {
  count?: number | null | undefined;
  cursor?: string | null | undefined;
  id: string;
};
export type TaskVerificationRunsListPaginationQuery$data = {
  readonly node: {
    readonly " $fragmentSpreads": FragmentRefs<"TaskVerificationRunsList_task">;
  } | null | undefined;
};
export type TaskVerificationRunsListPaginationQuery = {
  response: TaskVerificationRunsListPaginationQuery$data;
  variables: TaskVerificationRunsListPaginationQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": 5,
    "kind": "LocalArgument",
    "name": "count"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "cursor"
  },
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
    "kind": "Variable",
    "name": "after",
    "variableName": "cursor"
  },
  {
    "kind": "Variable",
    "name": "first",
    "variableName": "count"
  }
],
v5 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
],
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v7 = [
  (v6/*:: as any*/)
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "TaskVerificationRunsListPaginationQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "node",
        "plural": false,
        "selections": [
          {
            "args": [
              {
                "kind": "Variable",
                "name": "count",
                "variableName": "count"
              },
              {
                "kind": "Variable",
                "name": "cursor",
                "variableName": "cursor"
              }
            ],
            "kind": "FragmentSpread",
            "name": "TaskVerificationRunsList_task"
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
    "name": "TaskVerificationRunsListPaginationQuery",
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
                "concreteType": "VerificationRunConnection",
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
                    "concreteType": "VerificationRunEdge",
                    "kind": "LinkedField",
                    "name": "edges",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "VerificationRun",
                        "kind": "LinkedField",
                        "name": "node",
                        "plural": false,
                        "selections": [
                          (v3/*:: as any*/),
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "verificationId",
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
                                "type": "VerificationRunRunning",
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
                                    "concreteType": null,
                                    "kind": "LinkedField",
                                    "name": "outcome",
                                    "plural": false,
                                    "selections": [
                                      (v2/*:: as any*/),
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v5/*:: as any*/),
                                        "type": "VerificationOutcomeApproved",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v5/*:: as any*/),
                                        "type": "VerificationOutcomeRejected",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v7/*:: as any*/),
                                        "type": "VerificationOutcomeInfrastructureUnavailable",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": [
                                          {
                                            "alias": null,
                                            "args": null,
                                            "kind": "ScalarField",
                                            "name": "gate",
                                            "storageKey": null
                                          },
                                          (v6/*:: as any*/)
                                        ],
                                        "type": "VerificationOutcomeNotReviewed",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v7/*:: as any*/),
                                        "type": "VerificationOutcomeCommitFailed",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v7/*:: as any*/),
                                        "type": "VerificationOutcomeExecutionPending",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v7/*:: as any*/),
                                        "type": "VerificationOutcomeExecutionRepairRequired",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v7/*:: as any*/),
                                        "type": "VerificationOutcomeRaised",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": (v7/*:: as any*/),
                                        "type": "VerificationOutcomeReviewCancelled",
                                        "abstractKey": null
                                      },
                                      {
                                        "kind": "InlineFragment",
                                        "selections": [
                                          {
                                            "alias": null,
                                            "args": null,
                                            "kind": "ScalarField",
                                            "name": "authority",
                                            "storageKey": null
                                          }
                                        ],
                                        "type": "VerificationOutcomeSuperseded",
                                        "abstractKey": null
                                      }
                                    ],
                                    "storageKey": null
                                  }
                                ],
                                "type": "VerificationRunCompleted",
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
                "storageKey": null
              },
              {
                "alias": null,
                "args": (v4/*:: as any*/),
                "filters": null,
                "handle": "connection",
                "key": "TaskVerificationRunsList_verificationRuns",
                "kind": "LinkedHandle",
                "name": "verificationRuns"
              }
            ],
            "type": "Task",
            "abstractKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "929d36fe97f2d94edeca5e5a478984cf",
    "id": "8e224e6f4033bb0714fa17c10e437889df87db0e48863b67551b985c9d36a773",
    "metadata": {},
    "name": "TaskVerificationRunsListPaginationQuery",
    "operationKind": "query",
    "text": "query TaskVerificationRunsListPaginationQuery(\n  $count: Int = 5\n  $cursor: String\n  $id: ID!\n) {\n  node(id: $id) {\n    __typename\n    ...TaskVerificationRunsList_task_1G22uz\n    id\n  }\n}\n\nfragment TaskVerificationRunsList_task_1G22uz on Task {\n  verificationRuns(first: $count, after: $cursor) {\n    totalCount\n    edges {\n      node {\n        id\n        ...TaskVerificationRunsRow_run\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n  }\n  id\n}\n\nfragment TaskVerificationRunsRow_run on VerificationRun {\n  verificationId\n  authorityActor\n  state {\n    __typename\n    ... on VerificationRunRunning {\n      running\n    }\n    ... on VerificationRunCompleted {\n      evaluatorRuntime\n      outcome {\n        __typename\n        ... on VerificationOutcomeApproved {\n          reason\n        }\n        ... on VerificationOutcomeRejected {\n          reason\n        }\n        ... on VerificationOutcomeInfrastructureUnavailable {\n          detail\n        }\n        ... on VerificationOutcomeNotReviewed {\n          gate\n          detail\n        }\n        ... on VerificationOutcomeCommitFailed {\n          detail\n        }\n        ... on VerificationOutcomeExecutionPending {\n          detail\n        }\n        ... on VerificationOutcomeExecutionRepairRequired {\n          detail\n        }\n        ... on VerificationOutcomeRaised {\n          detail\n        }\n        ... on VerificationOutcomeReviewCancelled {\n          detail\n        }\n        ... on VerificationOutcomeSuperseded {\n          authority\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "997e68195832440534b96e613eda2b7f";

export default node;
