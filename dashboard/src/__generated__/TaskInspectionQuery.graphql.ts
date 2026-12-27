/**
 * @generated SignedSource<<89dd50825e14e7cdc49e04c014278132>>
 * @relayHash d4a7a4f0ed41f69633ce550b2ace075c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 99d0fa4f98b3abc8bd66943a1cba5bd44a7c88593af5d844c8293dbd709fa5bb

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type TaskDeletionCleanupState = "REQUIRED" | "VERIFIED" | "%future added value";
export type TaskInspectionQuery$variables = {
  taskId: string;
};
export type TaskInspectionQuery$data = {
  readonly taskInspection: {
    readonly __typename: "TaskInspectionArchive";
    readonly task: {
      readonly " $fragmentSpreads": FragmentRefs<"TaskSourcesTask_task">;
    };
    readonly taskId: string;
  } | {
    readonly __typename: "TaskInspectionBacklog";
    readonly task: {
      readonly " $fragmentSpreads": FragmentRefs<"TaskSourcesTask_task">;
    };
    readonly taskId: string;
  } | {
    readonly __typename: "TaskInspectionDeletionRecorded";
    readonly cleanup: TaskDeletionCleanupState;
    readonly requestedAt: string;
    readonly taskId: string;
  } | {
    readonly __typename: "TaskInspectionInvalidRequest";
    readonly detail: string;
  } | {
    readonly __typename: "TaskInspectionNotObserved";
    readonly taskId: string;
  } | {
    readonly __typename: "TaskInspectionUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type TaskInspectionQuery = {
  response: TaskInspectionQuery$data;
  variables: TaskInspectionQuery$variables;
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
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "description",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "priority",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "lastTransitionAt",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "goalId",
  "storageKey": null
},
v10 = {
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
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "assigneeName",
  "storageKey": null
},
v12 = [
  (v11/*:: as any*/)
],
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationId",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "lifecycle",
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
          "name": "todo",
          "storageKey": null
        }
      ],
      "type": "TaskTodo",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v12/*:: as any*/),
      "type": "TaskClaimed",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v12/*:: as any*/),
      "type": "TaskInProgress",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v11/*:: as any*/),
        (v13/*:: as any*/)
      ],
      "type": "TaskAwaitingVerification",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v12/*:: as any*/),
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
        (v14/*:: as any*/)
      ],
      "type": "TaskCancelled",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v16 = {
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
v17 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "flawId",
    "storageKey": null
  },
  (v5/*:: as any*/)
],
v18 = {
  "alias": null,
  "args": null,
  "concreteType": "TaskFlawRejection",
  "kind": "LinkedField",
  "name": "flawRejections",
  "plural": true,
  "selections": [
    (v13/*:: as any*/),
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
      "selections": (v17/*:: as any*/),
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
        (v2/*:: as any*/),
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
              "selections": (v17/*:: as any*/),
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
v19 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v20 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "handoff",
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
          "name": "summary",
          "storageKey": null
        },
        (v14/*:: as any*/),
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
      "selections": (v19/*:: as any*/),
      "type": "TaskHandoffUnreadable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v21 = [
  (v3/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": "Task",
    "kind": "LinkedField",
    "name": "task",
    "plural": false,
    "selections": [
      {
        "kind": "InlineDataFragmentSpread",
        "name": "TaskSourcesTask_task",
        "selections": [
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          (v9/*:: as any*/),
          (v10/*:: as any*/),
          (v15/*:: as any*/),
          (v16/*:: as any*/),
          (v18/*:: as any*/),
          (v20/*:: as any*/)
        ],
        "args": null,
        "argumentDefinitions": ([]/*:: as any*/)
      }
    ],
    "storageKey": null
  }
],
v22 = {
  "kind": "InlineFragment",
  "selections": [
    (v3/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "requestedAt",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "cleanup",
      "storageKey": null
    }
  ],
  "type": "TaskInspectionDeletionRecorded",
  "abstractKey": null
},
v23 = {
  "kind": "InlineFragment",
  "selections": [
    (v3/*:: as any*/)
  ],
  "type": "TaskInspectionNotObserved",
  "abstractKey": null
},
v24 = {
  "kind": "InlineFragment",
  "selections": (v19/*:: as any*/),
  "type": "TaskInspectionInvalidRequest",
  "abstractKey": null
},
v25 = {
  "kind": "InlineFragment",
  "selections": (v19/*:: as any*/),
  "type": "TaskInspectionUnavailable",
  "abstractKey": null
},
v26 = [
  (v3/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": "Task",
    "kind": "LinkedField",
    "name": "task",
    "plural": false,
    "selections": [
      (v3/*:: as any*/),
      (v4/*:: as any*/),
      (v5/*:: as any*/),
      (v6/*:: as any*/),
      (v7/*:: as any*/),
      (v8/*:: as any*/),
      (v9/*:: as any*/),
      (v10/*:: as any*/),
      (v15/*:: as any*/),
      (v16/*:: as any*/),
      (v18/*:: as any*/),
      (v20/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "TaskInspectionQuery",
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
            "selections": (v21/*:: as any*/),
            "type": "TaskInspectionBacklog",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v21/*:: as any*/),
            "type": "TaskInspectionArchive",
            "abstractKey": null
          },
          (v22/*:: as any*/),
          (v23/*:: as any*/),
          (v24/*:: as any*/),
          (v25/*:: as any*/)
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
    "name": "TaskInspectionQuery",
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
            "selections": (v26/*:: as any*/),
            "type": "TaskInspectionBacklog",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v26/*:: as any*/),
            "type": "TaskInspectionArchive",
            "abstractKey": null
          },
          (v22/*:: as any*/),
          (v23/*:: as any*/),
          (v24/*:: as any*/),
          (v25/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "d4a7a4f0ed41f69633ce550b2ace075c",
    "id": "99d0fa4f98b3abc8bd66943a1cba5bd44a7c88593af5d844c8293dbd709fa5bb",
    "metadata": {},
    "name": "TaskInspectionQuery",
    "operationKind": "query",
    "text": "query TaskInspectionQuery(\n  $taskId: String!\n) {\n  taskInspection(taskId: $taskId) {\n    __typename\n    ... on TaskInspectionBacklog {\n      taskId\n      task {\n        ...TaskSourcesTask_task\n        id\n      }\n    }\n    ... on TaskInspectionArchive {\n      taskId\n      task {\n        ...TaskSourcesTask_task\n        id\n      }\n    }\n    ... on TaskInspectionDeletionRecorded {\n      taskId\n      requestedAt\n      cleanup\n    }\n    ... on TaskInspectionNotObserved {\n      taskId\n    }\n    ... on TaskInspectionInvalidRequest {\n      detail\n    }\n    ... on TaskInspectionUnavailable {\n      detail\n    }\n  }\n}\n\nfragment TaskSourcesTask_task on Task {\n  taskId\n  title\n  description\n  priority\n  createdAt\n  lastTransitionAt\n  goalId\n  contract {\n    completionContract\n    requiredEvidence\n  }\n  lifecycle {\n    __typename\n    ... on TaskTodo {\n      todo\n    }\n    ... on TaskClaimed {\n      assigneeName\n    }\n    ... on TaskInProgress {\n      assigneeName\n    }\n    ... on TaskAwaitingVerification {\n      assigneeName\n      verificationId\n    }\n    ... on TaskDone {\n      assigneeName\n    }\n    ... on TaskCancelled {\n      cancelledBy\n      reason\n    }\n  }\n  unansweredRejection {\n    committedAt\n    delivery\n  }\n  flawRejections {\n    verificationId\n    authorityKind\n    authorityActor\n    flaws {\n      flawId\n      description\n    }\n    progress {\n      __typename\n      ... on TaskFlawProgressFirst {\n        first\n      }\n      ... on TaskFlawProgressShrunk {\n        shrunk\n      }\n      ... on TaskFlawProgressNotShrinking {\n        previous {\n          flawId\n          description\n        }\n      }\n    }\n    rejectedAt\n  }\n  handoff {\n    __typename\n    ... on TaskHandoffDecoded {\n      summary\n      reason\n      nextStep\n      failureMode\n      evidenceRefs\n      updatedAt\n      updatedBy\n    }\n    ... on TaskHandoffUnreadable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "fe68e856191dd2cc1a4e3a39b62af5b2";

export default node;
