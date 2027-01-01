/**
 * @generated SignedSource<<ed04be7ad7a372163b3c85d07986af9f>>
 * @relayHash 59ed08e82994812fbd7b5762ceaaef82
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 285897420dbdbfafea7a920e9d7c6d87df64d5fa17b999a4b655e424530544c9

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
      readonly requiredArtifactsError: string | null | undefined;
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
    readonly total: number;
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
        "name": "total",
        "storageKey": null
      },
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
            "name": "requiredArtifactsError",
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
    "cacheID": "59ed08e82994812fbd7b5762ceaaef82",
    "id": "285897420dbdbfafea7a920e9d7c6d87df64d5fa17b999a4b655e424530544c9",
    "metadata": {},
    "name": "GoalsTabReadsVerificationRequestsQuery",
    "operationKind": "query",
    "text": "query GoalsTabReadsVerificationRequestsQuery {\n  verificationRequests(view: AWAITING, limit: 50, offset: 0) {\n    total\n    truncated\n    backlogError\n    backlogRecovery\n    awaitingUnresolvedTotal\n    unreadableTotal\n    requests {\n      requestId\n      taskId\n      taskTitle\n      createdAt\n      submittedBy\n      completionContract\n      requiredArtifacts\n      submittedEvidence\n      requiredArtifactsError\n      submittedEvidenceError\n      evidenceProjectionError\n      review {\n        state\n        detail\n        actor\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4ac78206bc5c061a5de54b8077621224";

export default node;
