/**
 * @generated SignedSource<<81d4d15f1bc56c1aaa3efa5c3d7d7c4f>>
 * @relayHash 5ea87ac18efae0a0108f8f0273c913dc
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 63f230c27c915064f9d18e6e3ee1cd61dbf644069d74bee4a236e103434638e8

import { ConcreteRequest } from 'relay-runtime';
export type HarnessVerdictDecision = "APPROVE" | "REJECT" | "%future added value";
export type HarnessCorrectionsQuery$variables = Record<PropertyKey, never>;
export type HarnessCorrectionsQuery$data = {
  readonly harnessCorrections: {
    readonly recent: ReadonlyArray<{
      readonly latestReadableLabel: {
        readonly decision: HarnessVerdictDecision;
        readonly timestamp: number;
      } | null | undefined;
      readonly verdict: {
        readonly agentName: string;
        readonly decision: HarnessVerdictDecision;
        readonly evaluatorRuntime: string;
        readonly notesHash: string;
        readonly reason: string;
        readonly taskId: string;
        readonly taskTitle: string;
        readonly timestamp: number;
      };
    }>;
    readonly unreadableRecordCount: number;
  };
};
export type HarnessCorrectionsQuery = {
  response: HarnessCorrectionsQuery$data;
  variables: HarnessCorrectionsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "timestamp",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "decision",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "HarnessCorrections",
    "kind": "LinkedField",
    "name": "harnessCorrections",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unreadableRecordCount",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "HarnessCorrection",
        "kind": "LinkedField",
        "name": "recent",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "HarnessVerdictRow",
            "kind": "LinkedField",
            "name": "verdict",
            "plural": false,
            "selections": [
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
                "name": "taskTitle",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "agentName",
                "storageKey": null
              },
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "evaluatorRuntime",
                "storageKey": null
              },
              (v1/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "reason",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "notesHash",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "HarnessHumanLabel",
            "kind": "LinkedField",
            "name": "latestReadableLabel",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              (v0/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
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
    "name": "HarnessCorrectionsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "HarnessCorrectionsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "5ea87ac18efae0a0108f8f0273c913dc",
    "id": "63f230c27c915064f9d18e6e3ee1cd61dbf644069d74bee4a236e103434638e8",
    "metadata": {},
    "name": "HarnessCorrectionsQuery",
    "operationKind": "query",
    "text": "query HarnessCorrectionsQuery {\n  harnessCorrections {\n    unreadableRecordCount\n    recent {\n      verdict {\n        taskId\n        taskTitle\n        agentName\n        timestamp\n        evaluatorRuntime\n        decision\n        reason\n        notesHash\n      }\n      latestReadableLabel {\n        decision\n        timestamp\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "20eee0420186544cb186320f6133c3ca";

export default node;
