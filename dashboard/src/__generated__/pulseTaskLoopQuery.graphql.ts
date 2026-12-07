/**
 * @generated SignedSource<<685a4b6aa53f99cc94a95ce4d6b124b4>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type TaskLoopWindow = "DAY" | "MONTH" | "WEEK" | "%future added value";
export type pulseTaskLoopQuery$variables = {
  window: TaskLoopWindow;
};
export type pulseTaskLoopQuery$data = {
  readonly taskLoop: {
    readonly __typename: "TaskLoopSnapshot";
    readonly afterRejection: {
      readonly cancelled: number;
      readonly completed: number;
      readonly released: number;
      readonly resubmitted: number;
      readonly unanswered: number;
    };
    readonly approved: number;
    readonly generatedAt: string;
    readonly rejected: number;
    readonly rejectionToNextMove: {
      readonly p50Seconds: number;
      readonly p90Seconds: number;
      readonly samples: number;
    } | null | undefined;
    readonly rejectionToResubmission: {
      readonly p50Seconds: number;
      readonly p90Seconds: number;
      readonly samples: number;
    } | null | undefined;
    readonly submitToVerdict: {
      readonly p50Seconds: number;
      readonly p90Seconds: number;
      readonly samples: number;
    } | null | undefined;
    readonly unreadableRows: number;
    readonly verdictsWithoutSubmission: number;
    readonly windowDays: number;
    readonly windowEnd: string;
    readonly windowStart: string;
  } | {
    readonly __typename: "TaskLoopUnreadable";
    readonly error: string;
    readonly generatedAt: string;
    readonly windowDays: number;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type pulseTaskLoopQuery = {
  response: pulseTaskLoopQuery$data;
  variables: pulseTaskLoopQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "window"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "windowDays",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "generatedAt",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "samples",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "p50Seconds",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "p90Seconds",
    "storageKey": null
  }
],
v4 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "window",
        "variableName": "window"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "taskLoop",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "__typename",
        "storageKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "windowStart",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "windowEnd",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "approved",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "rejected",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "TaskLoopDurations",
            "kind": "LinkedField",
            "name": "submitToVerdict",
            "plural": false,
            "selections": (v3/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "verdictsWithoutSubmission",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "TaskLoopDurations",
            "kind": "LinkedField",
            "name": "rejectionToNextMove",
            "plural": false,
            "selections": (v3/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "TaskLoopDurations",
            "kind": "LinkedField",
            "name": "rejectionToResubmission",
            "plural": false,
            "selections": (v3/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "TaskLoopAfterRejection",
            "kind": "LinkedField",
            "name": "afterRejection",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "resubmitted",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "released",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cancelled",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "completed",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unanswered",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadableRows",
            "storageKey": null
          }
        ],
        "type": "TaskLoopSnapshot",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "error",
            "storageKey": null
          }
        ],
        "type": "TaskLoopUnreadable",
        "abstractKey": null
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
    "name": "pulseTaskLoopQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "pulseTaskLoopQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "3ec5d392d29d385982fdb1df59906c8f",
    "id": null,
    "metadata": {},
    "name": "pulseTaskLoopQuery",
    "operationKind": "query",
    "text": "query pulseTaskLoopQuery(\n  $window: TaskLoopWindow!\n) {\n  taskLoop(window: $window) {\n    __typename\n    ... on TaskLoopSnapshot {\n      windowDays\n      generatedAt\n      windowStart\n      windowEnd\n      approved\n      rejected\n      submitToVerdict {\n        samples\n        p50Seconds\n        p90Seconds\n      }\n      verdictsWithoutSubmission\n      rejectionToNextMove {\n        samples\n        p50Seconds\n        p90Seconds\n      }\n      rejectionToResubmission {\n        samples\n        p50Seconds\n        p90Seconds\n      }\n      afterRejection {\n        resubmitted\n        released\n        cancelled\n        completed\n        unanswered\n      }\n      unreadableRows\n    }\n    ... on TaskLoopUnreadable {\n      windowDays\n      generatedAt\n      error\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ca3a0dd1c9a027bfdc761f611601596a";

export default node;
