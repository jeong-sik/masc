/**
 * @generated SignedSource<<52339e4987eef39af05910371abef120>>
 * @relayHash c66528322ec8b675aced41fbc50a89e3
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a91d88308faf88b77e4ef10dee3bea7b9699e374add0286a2681ba739ed97132

import { ConcreteRequest } from 'relay-runtime';
export type KeepersApiLinkedTasksQuery$variables = Record<PropertyKey, never>;
export type KeepersApiLinkedTasksQuery$data = {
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
      readonly goalId: string | null | undefined;
      readonly id: string;
      readonly lastTransitionAt: string;
      readonly lifecycle: {
        readonly __typename: "TaskAwaitingVerification";
        readonly assigneeName: string;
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
      readonly priority: number;
      readonly taskId: string;
      readonly title: string;
    }>;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type KeepersApiLinkedTasksQuery = {
  response: KeepersApiLinkedTasksQuery$data;
  variables: KeepersApiLinkedTasksQuery$variables;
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
  "name": "todo",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "assigneeName",
    "storageKey": null
  }
],
v3 = [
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
            "concreteType": "TaskBacklogCounts",
            "kind": "LinkedField",
            "name": "backlog",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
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
          {
            "alias": null,
            "args": null,
            "concreteType": "Task",
            "kind": "LinkedField",
            "name": "currentTasks",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "taskId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "title",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "priority",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "goalId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastTransitionAt",
                "storageKey": null
              },
              {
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
                      (v1/*:: as any*/)
                    ],
                    "type": "TaskTodo",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v2/*:: as any*/),
                    "type": "TaskClaimed",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v2/*:: as any*/),
                    "type": "TaskInProgress",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v2/*:: as any*/),
                    "type": "TaskAwaitingVerification",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v2/*:: as any*/),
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
              }
            ],
            "storageKey": null
          }
        ],
        "type": "TasksSnapshot",
        "abstractKey": null
      },
      {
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
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeepersApiLinkedTasksQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeepersApiLinkedTasksQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "c66528322ec8b675aced41fbc50a89e3",
    "id": "a91d88308faf88b77e4ef10dee3bea7b9699e374add0286a2681ba739ed97132",
    "metadata": {},
    "name": "KeepersApiLinkedTasksQuery",
    "operationKind": "query",
    "text": "query KeepersApiLinkedTasksQuery {\n  tasks {\n    __typename\n    ... on TasksSnapshot {\n      backlog {\n        todo\n        claimed\n        inProgress\n        awaitingVerification\n        done\n        cancelled\n      }\n      currentTasks {\n        id\n        taskId\n        title\n        priority\n        goalId\n        lastTransitionAt\n        lifecycle {\n          __typename\n          ... on TaskTodo {\n            todo\n          }\n          ... on TaskClaimed {\n            assigneeName\n          }\n          ... on TaskInProgress {\n            assigneeName\n          }\n          ... on TaskAwaitingVerification {\n            assigneeName\n          }\n          ... on TaskDone {\n            assigneeName\n          }\n          ... on TaskCancelled {\n            cancelledBy\n          }\n        }\n      }\n    }\n    ... on TasksBacklogUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4c4d1562c17c1d96402f4ea4d789cd17";

export default node;
