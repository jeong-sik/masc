/**
 * @generated SignedSource<<1ccee20543e5648a31e49a6c5cb45341>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type CompletionAuthorityKind = "HUMAN_OPERATOR" | "SYSTEM_LLM_AGENT" | "%future added value";
export type TaskRejectionDelivery = "AWAITING_DELIVERY" | "DELIVERED" | "%future added value";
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
      readonly createdAt: string;
      readonly description: string;
      readonly flawRejections: ReadonlyArray<{
        readonly authorityActor: string;
        readonly authorityKind: CompletionAuthorityKind;
        readonly flaws: ReadonlyArray<{
          readonly description: string;
          readonly flawId: string;
        }>;
        readonly progress: {
          readonly __typename: "TaskFlawProgressFirst";
          readonly first: boolean;
        } | {
          readonly __typename: "TaskFlawProgressNotShrinking";
          readonly previous: ReadonlyArray<{
            readonly description: string;
            readonly flawId: string;
          }>;
        } | {
          readonly __typename: "TaskFlawProgressShrunk";
          readonly shrunk: boolean;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly rejectedAt: string;
        readonly verificationId: string;
      }>;
      readonly goalId: string | null | undefined;
      readonly handoff: {
        readonly __typename: "TaskHandoffDecoded";
        readonly evidenceRefs: ReadonlyArray<string>;
        readonly failureMode: string | null | undefined;
        readonly nextStep: string | null | undefined;
        readonly reason: string | null | undefined;
        readonly summary: string;
        readonly updatedAt: string | null | undefined;
        readonly updatedBy: string | null | undefined;
      } | {
        readonly __typename: "TaskHandoffUnreadable";
        readonly detail: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
      readonly id: string;
      readonly lastTransitionAt: string;
      readonly lifecycle: {
        readonly __typename: "TaskAwaitingVerification";
        readonly assignee: string;
        readonly verificationId: string;
      } | {
        readonly __typename: "TaskCancelled";
        readonly cancelledBy: string;
        readonly reason: string | null | undefined;
      } | {
        readonly __typename: "TaskClaimed";
        readonly assignee: string;
      } | {
        readonly __typename: "TaskDone";
        readonly assignee: string;
      } | {
        readonly __typename: "TaskInProgress";
        readonly assignee: string;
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
      readonly unansweredRejection: {
        readonly committedAt: string;
        readonly delivery: TaskRejectionDelivery;
      } | null | undefined;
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
  "name": "description",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "todo",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "assignee",
  "storageKey": null
},
v4 = [
  (v3/*:: as any*/)
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationId",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v7 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "flawId",
    "storageKey": null
  },
  (v1/*:: as any*/)
],
v8 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v9 = [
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
              (v1/*:: as any*/),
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
                "name": "createdAt",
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
                "kind": "ScalarField",
                "name": "goalId",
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
                      (v2/*:: as any*/)
                    ],
                    "type": "TaskTodo",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v4/*:: as any*/),
                    "type": "TaskClaimed",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v4/*:: as any*/),
                    "type": "TaskInProgress",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v3/*:: as any*/),
                      (v5/*:: as any*/)
                    ],
                    "type": "TaskAwaitingVerification",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v4/*:: as any*/),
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
                      (v6/*:: as any*/)
                    ],
                    "type": "TaskCancelled",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              {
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
              {
                "alias": null,
                "args": null,
                "concreteType": "TaskFlawRejection",
                "kind": "LinkedField",
                "name": "flawRejections",
                "plural": true,
                "selections": [
                  (v5/*:: as any*/),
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
                    "selections": (v7/*:: as any*/),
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
                            "selections": (v7/*:: as any*/),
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
              {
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
                      (v6/*:: as any*/),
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
                    "selections": (v8/*:: as any*/),
                    "type": "TaskHandoffUnreadable",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "TaskBacklogCounts",
            "kind": "LinkedField",
            "name": "backlog",
            "plural": false,
            "selections": [
              (v2/*:: as any*/),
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
          }
        ],
        "type": "TasksSnapshot",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v8/*:: as any*/),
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
    "name": "TaskSourcesExecutionQuery",
    "selections": (v9/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "TaskSourcesExecutionQuery",
    "selections": (v9/*:: as any*/)
  },
  "params": {
    "cacheID": "33ab444f9623eb0d97aaefc0598b7709",
    "id": null,
    "metadata": {},
    "name": "TaskSourcesExecutionQuery",
    "operationKind": "query",
    "text": "query TaskSourcesExecutionQuery {\n  tasks {\n    __typename\n    ... on TasksSnapshot {\n      currentTasks {\n        id\n        taskId\n        title\n        description\n        priority\n        createdAt\n        lastTransitionAt\n        goalId\n        lifecycle {\n          __typename\n          ... on TaskTodo {\n            todo\n          }\n          ... on TaskClaimed {\n            assignee\n          }\n          ... on TaskInProgress {\n            assignee\n          }\n          ... on TaskAwaitingVerification {\n            assignee\n            verificationId\n          }\n          ... on TaskDone {\n            assignee\n          }\n          ... on TaskCancelled {\n            cancelledBy\n            reason\n          }\n        }\n        unansweredRejection {\n          committedAt\n          delivery\n        }\n        flawRejections {\n          verificationId\n          authorityKind\n          authorityActor\n          flaws {\n            flawId\n            description\n          }\n          progress {\n            __typename\n            ... on TaskFlawProgressFirst {\n              first\n            }\n            ... on TaskFlawProgressShrunk {\n              shrunk\n            }\n            ... on TaskFlawProgressNotShrinking {\n              previous {\n                flawId\n                description\n              }\n            }\n          }\n          rejectedAt\n        }\n        handoff {\n          __typename\n          ... on TaskHandoffDecoded {\n            summary\n            reason\n            nextStep\n            failureMode\n            evidenceRefs\n            updatedAt\n            updatedBy\n          }\n          ... on TaskHandoffUnreadable {\n            detail\n          }\n        }\n      }\n      backlog {\n        todo\n        claimed\n        inProgress\n        awaitingVerification\n        done\n        cancelled\n      }\n    }\n    ... on TasksBacklogUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "bf62c0b49412e3604e161bc8e1de97e2";

export default node;
