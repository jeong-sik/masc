/**
 * @generated SignedSource<<386103ce5e5161fa0967dcda9ca556f0>>
 * @relayHash 29df805ec987f99105dbe28dbb7caa50
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 252300ddeb56815dbe578bb10c20687a2cc6e09307da9bb09a3cb3c3bccb219c

import { ConcreteRequest } from 'relay-runtime';
export type VerificationReviewState = "APPROVED" | "CANCELLED" | "COMMIT_FAILED" | "EXECUTION_PENDING" | "EXECUTION_REPAIR_REQUIRED" | "FAILED" | "NOT_REVIEWED" | "REJECTED" | "RUNNING" | "SUPERSEDED" | "UNAVAILABLE" | "UNOBSERVED" | "%future added value";
export type TaskVerificationsReadQuery$variables = {
  taskId: string;
};
export type TaskVerificationsReadQuery$data = {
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
export type TaskVerificationsReadQuery = {
  response: TaskVerificationsReadQuery$data;
  variables: TaskVerificationsReadQuery$variables;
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
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "limit",
        "value": 10
      },
      {
        "kind": "Variable",
        "name": "taskId",
        "variableName": "taskId"
      },
      {
        "kind": "Literal",
        "name": "view",
        "value": "ALL"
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
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "TaskVerificationsReadQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "TaskVerificationsReadQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "id": "252300ddeb56815dbe578bb10c20687a2cc6e09307da9bb09a3cb3c3bccb219c",
    "metadata": {},
    "name": "TaskVerificationsReadQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "7e30fbc9247c83c947bce23b7f4b5415";

export default node;
