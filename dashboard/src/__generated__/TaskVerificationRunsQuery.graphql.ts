/**
 * @generated SignedSource<<857e21f9e6dec8fcad4006fe200c626e>>
 * @relayHash 8f875026106fdab45ffad18285487c17
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID df369617a030139f7596201a498e4a9eab5c02d0df5506cfef29a652ee1dc203

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type TaskVerificationRunsQuery$variables = {
  taskId: string;
};
export type TaskVerificationRunsQuery$data = {
  readonly taskInspection: {
    readonly __typename: "TaskInspectionArchive";
    readonly task: {
      readonly " $fragmentSpreads": FragmentRefs<"TaskVerificationRunsList_task">;
    };
  } | {
    readonly __typename: "TaskInspectionBacklog";
    readonly task: {
      readonly " $fragmentSpreads": FragmentRefs<"TaskVerificationRunsList_task">;
    };
  } | {
    readonly __typename: "TaskInspectionDeletionRecorded";
    readonly __typename: "TaskInspectionDeletionRecorded";
  } | {
    readonly __typename: "TaskInspectionInvalidRequest";
    readonly detail: string;
  } | {
    readonly __typename: "TaskInspectionNotObserved";
    readonly __typename: "TaskInspectionNotObserved";
  } | {
    readonly __typename: "TaskInspectionUnavailable";
    readonly __typename: "TaskInspectionUnavailable";
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type TaskVerificationRunsQuery = {
  response: TaskVerificationRunsQuery$data;
  variables: TaskVerificationRunsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "taskId"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "taskId",
    "variableName": "taskId"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "Task",
    "kind": "LinkedField",
    "name": "task",
    "plural": false,
    "selections": [
      {
        "args": null,
        "kind": "FragmentSpread",
        "name": "TaskVerificationRunsList_task"
      }
    ],
    "storageKey": null
  }
],
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v5 = [
  (v4/*:: as any*/)
],
v6 = {
  "kind": "InlineFragment",
  "selections": (v5/*:: as any*/),
  "type": "TaskInspectionInvalidRequest",
  "abstractKey": null
},
v7 = [
  {
    "kind": "Literal",
    "name": "first",
    "value": 5
  }
],
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v9 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
],
v10 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "Task",
    "kind": "LinkedField",
    "name": "task",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": (v7/*:: as any*/),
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
                  (v8/*:: as any*/),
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
                                "selections": (v9/*:: as any*/),
                                "type": "VerificationOutcomeApproved",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": (v9/*:: as any*/),
                                "type": "VerificationOutcomeRejected",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": (v5/*:: as any*/),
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
                                  (v4/*:: as any*/)
                                ],
                                "type": "VerificationOutcomeNotReviewed",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": (v5/*:: as any*/),
                                "type": "VerificationOutcomeCommitFailed",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": (v5/*:: as any*/),
                                "type": "VerificationOutcomeExecutionPending",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": (v5/*:: as any*/),
                                "type": "VerificationOutcomeExecutionRepairRequired",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": (v5/*:: as any*/),
                                "type": "VerificationOutcomeRaised",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": (v5/*:: as any*/),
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
        "storageKey": "verificationRuns(first:5)"
      },
      {
        "alias": null,
        "args": (v7/*:: as any*/),
        "filters": null,
        "handle": "connection",
        "key": "TaskVerificationRunsList_verificationRuns",
        "kind": "LinkedHandle",
        "name": "verificationRuns"
      },
      (v8/*:: as any*/)
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "TaskVerificationRunsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "taskInspection",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "TaskInspectionBacklog",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "TaskInspectionArchive",
            "abstractKey": null
          },
          (v6/*:: as any*/)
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
    "name": "TaskVerificationRunsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "taskInspection",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v10/*:: as any*/),
            "type": "TaskInspectionBacklog",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v10/*:: as any*/),
            "type": "TaskInspectionArchive",
            "abstractKey": null
          },
          (v6/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "8f875026106fdab45ffad18285487c17",
    "id": "df369617a030139f7596201a498e4a9eab5c02d0df5506cfef29a652ee1dc203",
    "metadata": {},
    "name": "TaskVerificationRunsQuery",
    "operationKind": "query",
    "text": "query TaskVerificationRunsQuery(\n  $taskId: String!\n) {\n  taskInspection(taskId: $taskId) {\n    __typename\n    ... on TaskInspectionBacklog {\n      task {\n        ...TaskVerificationRunsList_task\n        id\n      }\n    }\n    ... on TaskInspectionArchive {\n      task {\n        ...TaskVerificationRunsList_task\n        id\n      }\n    }\n    ... on TaskInspectionDeletionRecorded {\n      __typename\n    }\n    ... on TaskInspectionInvalidRequest {\n      detail\n    }\n    ... on TaskInspectionNotObserved {\n      __typename\n    }\n    ... on TaskInspectionUnavailable {\n      __typename\n    }\n  }\n}\n\nfragment TaskVerificationRunsList_task on Task {\n  verificationRuns(first: 5) {\n    totalCount\n    edges {\n      node {\n        id\n        ...TaskVerificationRunsRow_run\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n  }\n  id\n}\n\nfragment TaskVerificationRunsRow_run on VerificationRun {\n  verificationId\n  authorityActor\n  state {\n    __typename\n    ... on VerificationRunRunning {\n      running\n    }\n    ... on VerificationRunCompleted {\n      evaluatorRuntime\n      outcome {\n        __typename\n        ... on VerificationOutcomeApproved {\n          reason\n        }\n        ... on VerificationOutcomeRejected {\n          reason\n        }\n        ... on VerificationOutcomeInfrastructureUnavailable {\n          detail\n        }\n        ... on VerificationOutcomeNotReviewed {\n          gate\n          detail\n        }\n        ... on VerificationOutcomeCommitFailed {\n          detail\n        }\n        ... on VerificationOutcomeExecutionPending {\n          detail\n        }\n        ... on VerificationOutcomeExecutionRepairRequired {\n          detail\n        }\n        ... on VerificationOutcomeRaised {\n          detail\n        }\n        ... on VerificationOutcomeReviewCancelled {\n          detail\n        }\n        ... on VerificationOutcomeSuperseded {\n          authority\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "eeaff504c78a1773514762525cd28ebb";

export default node;
