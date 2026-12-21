/**
 * @generated SignedSource<<049ee830cec4e5bf2c6ec74ae13ed592>>
 * @relayHash 657e867538f17c73c68f6928ab36025e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 055d1d9fe2583b74d694448d2efe72b2358bc70927505a8b6f6ae8bfa5968f88

import { ConcreteRequest } from 'relay-runtime';
export type VerificationReviewState = "APPROVED" | "CANCELLED" | "COMMIT_FAILED" | "EXECUTION_PENDING" | "EXECUTION_REPAIR_REQUIRED" | "FAILED" | "NOT_REVIEWED" | "REJECTED" | "RUNNING" | "SUPERSEDED" | "UNAVAILABLE" | "UNOBSERVED" | "%future added value";
export type GoalsTabReadsVerificationRequestsQuery$variables = Record<PropertyKey, never>;
export type GoalsTabReadsVerificationRequestsQuery$data = {
  readonly verificationRequests: {
    readonly awaitingUnresolvedTotal: number | null | undefined;
    readonly backlogError: string | null | undefined;
    readonly backlogRecovery: string | null | undefined;
    readonly requests: ReadonlyArray<{
      readonly completionContract: ReadonlyArray<string>;
      readonly createdAt: string;
      readonly evidenceProjectionError: string | null | undefined;
      readonly requestId: string;
      readonly requiredArtifacts: ReadonlyArray<string>;
      readonly review: {
        readonly actor: string;
        readonly detail: string;
        readonly state: VerificationReviewState;
      };
      readonly submittedBy: string;
      readonly submittedEvidence: ReadonlyArray<string>;
      readonly submittedEvidenceError: string | null | undefined;
      readonly taskId: string;
      readonly taskTitle: string;
    }>;
    readonly truncated: boolean;
    readonly unreadableTotal: number;
  };
};
export type GoalsTabReadsVerificationRequestsQuery = {
  response: GoalsTabReadsVerificationRequestsQuery$data;
  variables: GoalsTabReadsVerificationRequestsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "limit",
        "value": 50
      },
      {
        "kind": "Literal",
        "name": "offset",
        "value": 0
      },
      {
        "kind": "Literal",
        "name": "view",
        "value": "AWAITING"
      }
    ],
    "concreteType": "VerificationRequestsResult",
    "kind": "LinkedField",
    "name": "verificationRequests",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "truncated",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "backlogError",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "backlogRecovery",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "awaitingUnresolvedTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unreadableTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "VerificationRequest",
        "kind": "LinkedField",
        "name": "requests",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "requestId",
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
            "name": "taskTitle",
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
            "name": "submittedBy",
            "storageKey": null
          },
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
            "name": "requiredArtifacts",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "submittedEvidence",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "submittedEvidenceError",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "evidenceProjectionError",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "VerificationReview",
            "kind": "LinkedField",
            "name": "review",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "state",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "detail",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "actor",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": "verificationRequests(limit:50,offset:0,view:\"AWAITING\")"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "GoalsTabReadsVerificationRequestsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "GoalsTabReadsVerificationRequestsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "657e867538f17c73c68f6928ab36025e",
    "id": "055d1d9fe2583b74d694448d2efe72b2358bc70927505a8b6f6ae8bfa5968f88",
    "metadata": {},
    "name": "GoalsTabReadsVerificationRequestsQuery",
    "operationKind": "query",
    "text": "query GoalsTabReadsVerificationRequestsQuery {\n  verificationRequests(view: AWAITING, limit: 50, offset: 0) {\n    truncated\n    backlogError\n    backlogRecovery\n    awaitingUnresolvedTotal\n    unreadableTotal\n    requests {\n      requestId\n      taskId\n      taskTitle\n      createdAt\n      submittedBy\n      completionContract\n      requiredArtifacts\n      submittedEvidence\n      submittedEvidenceError\n      evidenceProjectionError\n      review {\n        state\n        detail\n        actor\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "d3427a0c988d068a73a836e2a7a6fc5e";

export default node;
