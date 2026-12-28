/**
 * @generated SignedSource<<c7b427a7587849f8be7dadb1ef4c3b6e>>
 * @relayHash 9df5116bde8951c529a10a571d4c695e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7a8a41b1cee8c3b4cad9c80465158d6c7ab5419a676cee61195585b23d710c32

import { ConcreteRequest } from 'relay-runtime';
export type FeedTasksQuery$variables = Record<PropertyKey, never>;
export type FeedTasksQuery$data = {
  readonly tasks: {
    readonly __typename: "TasksBacklogUnavailable";
    readonly detail: string;
  } | {
    readonly __typename: "TasksSnapshot";
    readonly currentTasks: ReadonlyArray<{
      readonly lastTransitionAt: string;
      readonly lifecycle: {
        readonly __typename: "TaskAwaitingVerification";
        readonly assigneeName: string;
        readonly verificationId: string;
      } | {
        readonly __typename: "TaskCancelled";
        readonly cancelledBy: string;
      } | {
        readonly __typename: "TaskClaimed";
        readonly assigneeName: string;
      } | {
        readonly __typename: "TaskDone";
        readonly assigneeName: string;
      } | {
        readonly __typename: "TaskInProgress";
        readonly assigneeName: string;
      } | {
        readonly __typename: "TaskTodo";
        readonly todo: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly taskId: string;
      readonly title: string;
      readonly unansweredRejection: {
        readonly committedAt: string;
        readonly verificationId: string;
      } | null | undefined;
    }>;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type FeedTasksQuery = {
  response: FeedTasksQuery$data;
  variables: FeedTasksQuery$variables;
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
  "name": "lastTransitionAt",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "assigneeName",
  "storageKey": null
},
v5 = [
  (v4/*:: as any*/)
],
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationId",
  "storageKey": null
},
v7 = {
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
      "selections": (v5/*:: as any*/),
      "type": "TaskClaimed",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v5/*:: as any*/),
      "type": "TaskInProgress",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v4/*:: as any*/),
        (v6/*:: as any*/)
      ],
      "type": "TaskAwaitingVerification",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v5/*:: as any*/),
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
        }
      ],
      "type": "TaskCancelled",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "concreteType": "TaskUnansweredRejection",
  "kind": "LinkedField",
  "name": "unansweredRejection",
  "plural": false,
  "selections": [
    (v6/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "committedAt",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v9 = {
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
  "type": "TasksBacklogUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "FeedTasksQuery",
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
                  (v7/*:: as any*/),
                  (v8/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "TasksSnapshot",
            "abstractKey": null
          },
          (v9/*:: as any*/)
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
    "name": "FeedTasksQuery",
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
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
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
            ],
            "type": "TasksSnapshot",
            "abstractKey": null
          },
          (v9/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "9df5116bde8951c529a10a571d4c695e",
    "id": "7a8a41b1cee8c3b4cad9c80465158d6c7ab5419a676cee61195585b23d710c32",
    "metadata": {},
    "name": "FeedTasksQuery",
    "operationKind": "query",
    "text": "query FeedTasksQuery {\n  tasks {\n    __typename\n    ... on TasksSnapshot {\n      currentTasks {\n        taskId\n        title\n        lastTransitionAt\n        lifecycle {\n          __typename\n          ... on TaskTodo {\n            todo\n          }\n          ... on TaskClaimed {\n            assigneeName\n          }\n          ... on TaskInProgress {\n            assigneeName\n          }\n          ... on TaskAwaitingVerification {\n            assigneeName\n            verificationId\n          }\n          ... on TaskDone {\n            assigneeName\n          }\n          ... on TaskCancelled {\n            cancelledBy\n          }\n        }\n        unansweredRejection {\n          verificationId\n          committedAt\n        }\n        id\n      }\n    }\n    ... on TasksBacklogUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f8ba83eedcb2745edc7cf39c2a250c89";

export default node;
