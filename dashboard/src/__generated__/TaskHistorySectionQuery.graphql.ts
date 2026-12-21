/**
 * @generated SignedSource<<6b41f656d32724a068ca6abc1288438b>>
 * @relayHash e55a78e6a1be594a11128c627b77d141
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7f1a85b204f1cead0de80eab02bfb08115b1500b68c3aa62a23bd4ef8161de4f

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type TaskHistorySectionQuery$variables = {
  taskId: string;
};
export type TaskHistorySectionQuery$data = {
  readonly taskInspection: {
    readonly __typename: "TaskInspectionArchive";
    readonly task: {
      readonly " $fragmentSpreads": FragmentRefs<"TaskHistorySectionList_task">;
    };
  } | {
    readonly __typename: "TaskInspectionBacklog";
    readonly task: {
      readonly " $fragmentSpreads": FragmentRefs<"TaskHistorySectionList_task">;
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
export type TaskHistorySectionQuery = {
  response: TaskHistorySectionQuery$data;
  variables: TaskHistorySectionQuery$variables;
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
        "name": "TaskHistorySectionList_task"
      }
    ],
    "storageKey": null
  }
],
v4 = {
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
  "type": "TaskInspectionInvalidRequest",
  "abstractKey": null
},
v5 = [
  {
    "kind": "Literal",
    "name": "first",
    "value": 20
  }
],
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "offset",
  "storageKey": null
},
v8 = [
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
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
      },
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "concreteType": "TaskHistoryConnection",
        "kind": "LinkedField",
        "name": "history",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "TaskHistoryEdge",
            "kind": "LinkedField",
            "name": "edges",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "TaskHistoryEvent",
                "kind": "LinkedField",
                "name": "node",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "source",
                    "storageKey": null
                  },
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "eventJson",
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
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "problem",
            "plural": false,
            "selections": [
              (v2/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  (v6/*:: as any*/),
                  (v7/*:: as any*/)
                ],
                "type": "TaskHistoryInvalidEvent",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "entry",
                    "storageKey": null
                  }
                ],
                "type": "TaskHistoryInvalidLayout",
                "abstractKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": "history(first:20)"
      },
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "filters": null,
        "handle": "connection",
        "key": "TaskHistorySectionList_history",
        "kind": "LinkedHandle",
        "name": "history"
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
    "name": "TaskHistorySectionQuery",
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
          (v4/*:: as any*/)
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
    "name": "TaskHistorySectionQuery",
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
            "selections": (v8/*:: as any*/),
            "type": "TaskInspectionBacklog",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v8/*:: as any*/),
            "type": "TaskInspectionArchive",
            "abstractKey": null
          },
          (v4/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "e55a78e6a1be594a11128c627b77d141",
    "id": "7f1a85b204f1cead0de80eab02bfb08115b1500b68c3aa62a23bd4ef8161de4f",
    "metadata": {},
    "name": "TaskHistorySectionQuery",
    "operationKind": "query",
    "text": "query TaskHistorySectionQuery(\n  $taskId: String!\n) {\n  taskInspection(taskId: $taskId) {\n    __typename\n    ... on TaskInspectionBacklog {\n      task {\n        ...TaskHistorySectionList_task\n        id\n      }\n    }\n    ... on TaskInspectionArchive {\n      task {\n        ...TaskHistorySectionList_task\n        id\n      }\n    }\n    ... on TaskInspectionDeletionRecorded {\n      __typename\n    }\n    ... on TaskInspectionInvalidRequest {\n      detail\n    }\n    ... on TaskInspectionNotObserved {\n      __typename\n    }\n    ... on TaskInspectionUnavailable {\n      __typename\n    }\n  }\n}\n\nfragment TaskHistorySectionList_task on Task {\n  id\n  history(first: 20) {\n    edges {\n      node {\n        source\n        file\n        offset\n        eventJson\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n    problem {\n      __typename\n      ... on TaskHistoryInvalidEvent {\n        file\n        offset\n      }\n      ... on TaskHistoryInvalidLayout {\n        entry\n      }\n      ... on TaskHistorySourceChanged {\n        __typename\n      }\n      ... on TaskHistoryUnavailable {\n        __typename\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "be41f3810a61e57431fd80047dd5419b";

export default node;
