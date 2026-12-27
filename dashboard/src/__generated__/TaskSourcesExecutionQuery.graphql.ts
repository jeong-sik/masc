/**
 * @generated SignedSource<<02be3762099ba74fe6af1e98f82c2b35>>
 * @relayHash 22ce8ed466f6db7b85acd07735a6bf5b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 6d43aadd465ac76d338cd45374315e366a75d5110e767b245b4dbce99dfb4640

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type TaskSourcesExecutionQuery$variables = Record<PropertyKey, never>;
export type TaskSourcesExecutionQuery$data = {
  readonly tasks: {
    readonly __typename: "TasksBacklogUnavailable";
    readonly detail: string;
  } | {
    readonly __typename: "TasksSnapshot";
    readonly backlog: {
      readonly awaitingVerification: number;
      readonly cancelled: number;
      readonly claimed: number;
      readonly done: number;
      readonly inProgress: number;
      readonly todo: number;
    };
    readonly currentTasks: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"TaskSourcesTask_task">;
    }>;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type TaskSourcesExecutionQuery = {
  response: TaskSourcesExecutionQuery$data;
  variables: TaskSourcesExecutionQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "description",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "priority",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "lastTransitionAt",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "goalId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "concreteType": "TaskContract",
  "kind": "LinkedField",
  "name": "contract",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "completionContract",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "requiredEvidence",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "todo",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "assigneeName",
  "storageKey": null
},
v11 = [
  (v10/*:: as any*/)
],
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationId",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "lifecycle",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v9/*:: as any*/)
      ],
      "type": "TaskTodo",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v11/*:: as any*/),
      "type": "TaskClaimed",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v11/*:: as any*/),
      "type": "TaskInProgress",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v10/*:: as any*/),
        (v12/*:: as any*/)
      ],
      "type": "TaskAwaitingVerification",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v11/*:: as any*/),
      "type": "TaskDone",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "cancelledBy",
          "storageKey": null
        },
        (v13/*:: as any*/)
      ],
      "type": "TaskCancelled",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "concreteType": "TaskUnansweredRejection",
  "kind": "LinkedField",
  "name": "unansweredRejection",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "committedAt",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "delivery",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v16 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "flawId",
    "storageKey": null
  },
  (v3/*:: as any*/)
],
v17 = {
  "alias": null,
  "args": null,
  "concreteType": "TaskFlawRejection",
  "kind": "LinkedField",
  "name": "flawRejections",
  "plural": true,
  "selections": [
    (v12/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "authorityKind",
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
      "concreteType": "TaskFlaw",
      "kind": "LinkedField",
      "name": "flaws",
      "plural": true,
      "selections": (v16/*:: as any*/),
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "progress",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "first",
              "storageKey": null
            }
          ],
          "type": "TaskFlawProgressFirst",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "shrunk",
              "storageKey": null
            }
          ],
          "type": "TaskFlawProgressShrunk",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "concreteType": "TaskFlaw",
              "kind": "LinkedField",
              "name": "previous",
              "plural": true,
              "selections": (v16/*:: as any*/),
              "storageKey": null
            }
          ],
          "type": "TaskFlawProgressNotShrinking",
          "abstractKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "rejectedAt",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v18 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v19 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "handoff",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "summary",
          "storageKey": null
        },
        (v13/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "nextStep",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "failureMode",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "evidenceRefs",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "updatedAt",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "updatedBy",
          "storageKey": null
        }
      ],
      "type": "TaskHandoffDecoded",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v18/*:: as any*/),
      "type": "TaskHandoffUnreadable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "concreteType": "TaskBacklogCounts",
  "kind": "LinkedField",
  "name": "backlog",
  "plural": false,
  "selections": [
    (v9/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "claimed",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "inProgress",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "awaitingVerification",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "done",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "cancelled",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v21 = {
  "kind": "InlineFragment",
  "selections": (v18/*:: as any*/),
  "type": "TasksBacklogUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "TaskSourcesExecutionQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "tasks",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Task",
                "kind": "LinkedField",
                "name": "currentTasks",
                "plural": true,
                "selections": [
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "TaskSourcesTask_task",
                    "selections": [
                      (v1/*:: as any*/),
                      (v2/*:: as any*/),
                      (v3/*:: as any*/),
                      (v4/*:: as any*/),
                      (v5/*:: as any*/),
                      (v6/*:: as any*/),
                      (v7/*:: as any*/),
                      (v8/*:: as any*/),
                      (v14/*:: as any*/),
                      (v15/*:: as any*/),
                      (v17/*:: as any*/),
                      (v19/*:: as any*/)
                    ],
                    "args": null,
                    "argumentDefinitions": []
                  }
                ],
                "storageKey": null
              },
              (v20/*:: as any*/)
            ],
            "type": "TasksSnapshot",
            "abstractKey": null
          },
          (v21/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "TaskSourcesExecutionQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "tasks",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Task",
                "kind": "LinkedField",
                "name": "currentTasks",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v14/*:: as any*/),
                  (v15/*:: as any*/),
                  (v17/*:: as any*/),
                  (v19/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              (v20/*:: as any*/)
            ],
            "type": "TasksSnapshot",
            "abstractKey": null
          },
          (v21/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "22ce8ed466f6db7b85acd07735a6bf5b",
    "id": "6d43aadd465ac76d338cd45374315e366a75d5110e767b245b4dbce99dfb4640",
    "metadata": {},
    "name": "TaskSourcesExecutionQuery",
    "operationKind": "query",
    "text": "query TaskSourcesExecutionQuery {\n  tasks {\n    __typename\n    ... on TasksSnapshot {\n      currentTasks {\n        ...TaskSourcesTask_task\n        id\n      }\n      backlog {\n        todo\n        claimed\n        inProgress\n        awaitingVerification\n        done\n        cancelled\n      }\n    }\n    ... on TasksBacklogUnavailable {\n      detail\n    }\n  }\n}\n\nfragment TaskSourcesTask_task on Task {\n  taskId\n  title\n  description\n  priority\n  createdAt\n  lastTransitionAt\n  goalId\n  contract {\n    completionContract\n    requiredEvidence\n  }\n  lifecycle {\n    __typename\n    ... on TaskTodo {\n      todo\n    }\n    ... on TaskClaimed {\n      assigneeName\n    }\n    ... on TaskInProgress {\n      assigneeName\n    }\n    ... on TaskAwaitingVerification {\n      assigneeName\n      verificationId\n    }\n    ... on TaskDone {\n      assigneeName\n    }\n    ... on TaskCancelled {\n      cancelledBy\n      reason\n    }\n  }\n  unansweredRejection {\n    committedAt\n    delivery\n  }\n  flawRejections {\n    verificationId\n    authorityKind\n    authorityActor\n    flaws {\n      flawId\n      description\n    }\n    progress {\n      __typename\n      ... on TaskFlawProgressFirst {\n        first\n      }\n      ... on TaskFlawProgressShrunk {\n        shrunk\n      }\n      ... on TaskFlawProgressNotShrinking {\n        previous {\n          flawId\n          description\n        }\n      }\n    }\n    rejectedAt\n  }\n  handoff {\n    __typename\n    ... on TaskHandoffDecoded {\n      summary\n      reason\n      nextStep\n      failureMode\n      evidenceRefs\n      updatedAt\n      updatedBy\n    }\n    ... on TaskHandoffUnreadable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "6619652cc6defec638e88e2253ef6844";

export default node;
