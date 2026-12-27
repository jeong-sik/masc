/**
 * @generated SignedSource<<e1be9c8edd63d04c892c808b7fb8cc4f>>
 * @relayHash 47f5de15b7e8d972cd2ed03e9e94b301
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 042f08dae1591cce1bf05591ac808ab841cc95c9c38d482ffbefa2b965ebb502

import { ConcreteRequest } from 'relay-runtime';
export type TaskPlanProblem = "INVALID_REVISION" | "REVISION_NOT_FOUND" | "UNREADABLE" | "%future added value";
export type TaskPlanSectionQuery$variables = {
  revision?: string | null | undefined;
  taskId: string;
};
export type TaskPlanSectionQuery$data = {
  readonly taskInspection: {
    readonly __typename: "TaskInspectionArchive";
    readonly runPlan: {
      readonly __typename: "TaskPlanNotStarted";
      readonly taskId: string;
    } | {
      readonly __typename: "TaskPlanRevision";
      readonly plan: string;
      readonly previousRevision: string | null | undefined;
      readonly revision: string;
      readonly taskId: string;
      readonly updatedAt: string;
    } | {
      readonly __typename: "TaskPlanUnavailable";
      readonly reason: TaskPlanProblem;
      readonly taskId: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly taskId: string;
  } | {
    readonly __typename: "TaskInspectionBacklog";
    readonly runPlan: {
      readonly __typename: "TaskPlanNotStarted";
      readonly taskId: string;
    } | {
      readonly __typename: "TaskPlanRevision";
      readonly plan: string;
      readonly previousRevision: string | null | undefined;
      readonly revision: string;
      readonly taskId: string;
      readonly updatedAt: string;
    } | {
      readonly __typename: "TaskPlanUnavailable";
      readonly reason: TaskPlanProblem;
      readonly taskId: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly taskId: string;
  } | {
    readonly __typename: "TaskInspectionDeletionRecorded";
    readonly __typename: "TaskInspectionDeletionRecorded";
  } | {
    readonly __typename: "TaskInspectionInvalidRequest";
    readonly __typename: "TaskInspectionInvalidRequest";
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
export type TaskPlanSectionQuery = {
  response: TaskPlanSectionQuery$data;
  variables: TaskPlanSectionQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "revision"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "taskId"
},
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
v4 = [
  (v3/*:: as any*/),
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "revision",
        "variableName": "revision"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "runPlan",
    "plural": false,
    "selections": [
      (v2/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": [
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "previousRevision",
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
            "name": "plan",
            "storageKey": null
          }
        ],
        "type": "TaskPlanRevision",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v3/*:: as any*/)
        ],
        "type": "TaskPlanNotStarted",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
        ],
        "type": "TaskPlanUnavailable",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
],
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "taskId",
        "variableName": "taskId"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "taskInspection",
    "plural": false,
    "selections": [
      (v2/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": (v4/*:: as any*/),
        "type": "TaskInspectionBacklog",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v4/*:: as any*/),
        "type": "TaskInspectionArchive",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "TaskPlanSectionQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "TaskPlanSectionQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "47f5de15b7e8d972cd2ed03e9e94b301",
    "id": "042f08dae1591cce1bf05591ac808ab841cc95c9c38d482ffbefa2b965ebb502",
    "metadata": {},
    "name": "TaskPlanSectionQuery",
    "operationKind": "query",
    "text": "query TaskPlanSectionQuery(\n  $taskId: String!\n  $revision: String\n) {\n  taskInspection(taskId: $taskId) {\n    __typename\n    ... on TaskInspectionBacklog {\n      taskId\n      runPlan(revision: $revision) {\n        __typename\n        ... on TaskPlanRevision {\n          taskId\n          revision\n          previousRevision\n          updatedAt\n          plan\n        }\n        ... on TaskPlanNotStarted {\n          taskId\n        }\n        ... on TaskPlanUnavailable {\n          taskId\n          reason\n        }\n      }\n    }\n    ... on TaskInspectionArchive {\n      taskId\n      runPlan(revision: $revision) {\n        __typename\n        ... on TaskPlanRevision {\n          taskId\n          revision\n          previousRevision\n          updatedAt\n          plan\n        }\n        ... on TaskPlanNotStarted {\n          taskId\n        }\n        ... on TaskPlanUnavailable {\n          taskId\n          reason\n        }\n      }\n    }\n    ... on TaskInspectionDeletionRecorded {\n      __typename\n    }\n    ... on TaskInspectionInvalidRequest {\n      __typename\n    }\n    ... on TaskInspectionNotObserved {\n      __typename\n    }\n    ... on TaskInspectionUnavailable {\n      __typename\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "0d5b2f0b97b9a8f206e637db85d42c8c";

export default node;
