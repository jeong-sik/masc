/**
 * @generated SignedSource<<9ee631729c37c3c837fcd1d9612d8ece>>
 * @relayHash 68ff1d75de6978692ef97af4f6b2ba22
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b97bcf9f26b2237c9b57189be770db367eb59fb87ac124b5b458cf60e2c3f1b0

import { ConcreteRequest } from 'relay-runtime';
export type HarnessVerdictDecision = "APPROVE" | "REJECT" | "%future added value";
export type HarnessCorrectionsQuery$variables = Record<PropertyKey, never>;
export type HarnessCorrectionsQuery$data = {
  readonly harnessCorrections: {
    readonly recent: ReadonlyArray<{
      readonly latestReadableLabel: {
        readonly decision: HarnessVerdictDecision;
        readonly sharesSubmittedNote: boolean;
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
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sharesSubmittedNote",
                "storageKey": null
              }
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
    "cacheID": "68ff1d75de6978692ef97af4f6b2ba22",
    "id": "b97bcf9f26b2237c9b57189be770db367eb59fb87ac124b5b458cf60e2c3f1b0",
    "metadata": {},
    "name": "HarnessCorrectionsQuery",
    "operationKind": "query",
    "text": "query HarnessCorrectionsQuery {\n  harnessCorrections {\n    unreadableRecordCount\n    recent {\n      verdict {\n        taskId\n        taskTitle\n        agentName\n        timestamp\n        evaluatorRuntime\n        decision\n        reason\n        notesHash\n      }\n      latestReadableLabel {\n        decision\n        timestamp\n        sharesSubmittedNote\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "df197d9044ba7a09a88e5141f3dd043f";

export default node;
