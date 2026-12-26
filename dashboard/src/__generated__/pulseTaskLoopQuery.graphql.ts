/**
 * @generated SignedSource<<1d2d47439c14db6aad02e93fabe4692b>>
 * @relayHash d8bb071a18248cee01d34b6d6a859d9b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 91190ef2eb7148d1ee82d299d64657cd589ceeee9e967e4059c588c2db9578fe

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type TaskLoopWindow = "DAY" | "MONTH" | "WEEK" | "%future added value";
export type pulseTaskLoopQuery$variables = {
  window: TaskLoopWindow;
};
export type pulseTaskLoopQuery$data = {
  readonly taskLoop: {
    readonly " $fragmentSpreads": FragmentRefs<"pulseTaskLoopResult_result">;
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
v1 = [
  {
    "kind": "Variable",
    "name": "window",
    "variableName": "window"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "windowDays",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "generatedAt",
  "storageKey": null
},
v4 = [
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
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "pulseTaskLoopQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "taskLoop",
        "plural": false,
        "selections": [
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "pulseTaskLoopResult_result"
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
    "name": "pulseTaskLoopQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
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
            "kind": "TypeDiscriminator",
            "abstractKey": "__isTaskLoopResult"
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v2/*:: as any*/),
              (v3/*:: as any*/),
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
                "kind": "ScalarField",
                "name": "unreadableRows",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "TaskLoopDurations",
                "kind": "LinkedField",
                "name": "submitToVerdict",
                "plural": false,
                "selections": (v4/*:: as any*/),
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
                "selections": (v4/*:: as any*/),
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "TaskLoopDurations",
                "kind": "LinkedField",
                "name": "rejectionToResubmission",
                "plural": false,
                "selections": (v4/*:: as any*/),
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
              }
            ],
            "type": "TaskLoopSnapshot",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v2/*:: as any*/),
              (v3/*:: as any*/),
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
    ]
  },
  "params": {
    "cacheID": "d8bb071a18248cee01d34b6d6a859d9b",
    "id": "91190ef2eb7148d1ee82d299d64657cd589ceeee9e967e4059c588c2db9578fe",
    "metadata": {},
    "name": "pulseTaskLoopQuery",
    "operationKind": "query",
    "text": "query pulseTaskLoopQuery(\n  $window: TaskLoopWindow!\n) {\n  taskLoop(window: $window) {\n    __typename\n    ...pulseTaskLoopResult_result\n  }\n}\n\nfragment pulseTaskLoopDetails_snapshot on TaskLoopSnapshot {\n  verdictsWithoutSubmission\n  rejectionToNextMove {\n    samples\n    p50Seconds\n    p90Seconds\n  }\n  rejectionToResubmission {\n    samples\n    p50Seconds\n    p90Seconds\n  }\n  afterRejection {\n    resubmitted\n    released\n    cancelled\n    completed\n    unanswered\n  }\n}\n\nfragment pulseTaskLoopPrimary_snapshot on TaskLoopSnapshot {\n  approved\n  rejected\n  submitToVerdict {\n    samples\n    p50Seconds\n    p90Seconds\n  }\n}\n\nfragment pulseTaskLoopResult_result on TaskLoopResult {\n  __isTaskLoopResult: __typename\n  __typename\n  ... on TaskLoopSnapshot {\n    windowDays\n    generatedAt\n    windowStart\n    windowEnd\n    approved\n    rejected\n    unreadableRows\n    ...pulseTaskLoopPrimary_snapshot\n    ...pulseTaskLoopDetails_snapshot\n  }\n  ... on TaskLoopUnreadable {\n    windowDays\n    generatedAt\n    error\n  }\n}\n"
  }
};
})();

(node as any).hash = "fa35d710be3424f76f3346f50cabd39c";

export default node;
