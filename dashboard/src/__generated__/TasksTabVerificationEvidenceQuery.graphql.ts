/**
 * @generated SignedSource<<6924ab03aab8cc52af67ab0a58c7a9f6>>
 * @relayHash 4e0c562d9ab3ee624b6a6602a2b410e7
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 3fb342bdacc5fe30d32a13a65f188f1a334bb6f8ba326da7ab7ba2249723b60a

import { ConcreteRequest } from 'relay-runtime';
export type CompletionAuthorityKind = "HUMAN_OPERATOR" | "SYSTEM_LLM_AGENT" | "%future added value";
export type VerificationEvidenceUnreadableCode = "CHANGED_DURING_READ" | "INVALID_UTF8" | "MISSING" | "NOT_REGULAR_FILE" | "OUTSIDE_WORKER_PLAYGROUND" | "READ_ERROR" | "STORAGE_FAILED" | "SYMBOLIC_LINK" | "TOO_LARGE" | "%future added value";
export type VerificationSubmittedFilesState = "DIFFERS_FROM_CHECKED" | "NOT_COMPARED" | "PARTLY_CHECKED" | "SAME_AS_CHECKED" | "%future added value";
export type TasksTabVerificationEvidenceQuery$variables = {
  taskId: string;
  verificationId: string;
};
export type TasksTabVerificationEvidenceQuery$data = {
  readonly verificationEvidence: {
    readonly access: {
      readonly __typename: "VerificationEvidenceAvailable";
      readonly items: ReadonlyArray<{
        readonly __typename: "VerificationEvidenceArtifact";
        readonly bytes: number;
        readonly content: string;
        readonly reference: string;
      } | {
        readonly __typename: "VerificationEvidenceBinary";
        readonly body: string | null | undefined;
        readonly bytes: number;
        readonly format: string;
        readonly reference: string;
        readonly sha256: string;
      } | {
        readonly __typename: "VerificationEvidenceCheck";
        readonly reference: string;
        readonly run: string;
        readonly submittedFiles: VerificationSubmittedFilesState;
        readonly uncheckedFiles: ReadonlyArray<string>;
        readonly uncomparedFile: {
          readonly reason: string;
          readonly reference: string;
        } | null | undefined;
      } | {
        readonly __typename: "VerificationEvidenceCollaboration";
        readonly content: string;
        readonly reference: string;
        readonly sha256: string;
      } | {
        readonly __typename: "VerificationEvidenceInvalidReference";
        readonly invalidReference: boolean;
      } | {
        readonly __typename: "VerificationEvidenceNote";
        readonly content: string;
      } | {
        readonly __typename: "VerificationEvidenceStoredBody";
        readonly bytes: number;
        readonly reference: string;
        readonly sha256: string;
      } | {
        readonly __typename: "VerificationEvidenceUnreadable";
        readonly atLeast: number | null | undefined;
        readonly cap: number | null | undefined;
        readonly code: VerificationEvidenceUnreadableCode;
        readonly detail: string | null | undefined;
        readonly reference: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      }>;
    } | {
      readonly __typename: "VerificationEvidenceUnavailable";
      readonly reason: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly authorityActor: string;
    readonly authorityKind: CompletionAuthorityKind;
    readonly producer: string | null | undefined;
    readonly taskId: string;
    readonly verificationId: string;
  };
};
export type TasksTabVerificationEvidenceQuery = {
  response: TasksTabVerificationEvidenceQuery$data;
  variables: TasksTabVerificationEvidenceQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "taskId"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "verificationId"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "content",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reference",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bytes",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sha256",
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
    "args": [
      {
        "kind": "Variable",
        "name": "taskId",
        "variableName": "taskId"
      },
      {
        "kind": "Variable",
        "name": "verificationId",
        "variableName": "verificationId"
      }
    ],
    "concreteType": "VerificationEvidence",
    "kind": "LinkedField",
    "name": "verificationEvidence",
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
        "name": "verificationId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "producer",
        "storageKey": null
      },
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "access",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "items",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v2/*:: as any*/)
                    ],
                    "type": "VerificationEvidenceNote",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v3/*:: as any*/),
                      (v2/*:: as any*/),
                      (v4/*:: as any*/)
                    ],
                    "type": "VerificationEvidenceArtifact",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v3/*:: as any*/),
                      (v4/*:: as any*/),
                      (v5/*:: as any*/)
                    ],
                    "type": "VerificationEvidenceStoredBody",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v3/*:: as any*/),
                      (v4/*:: as any*/),
                      (v5/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "format",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "body",
                        "storageKey": null
                      }
                    ],
                    "type": "VerificationEvidenceBinary",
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
                        "name": "run",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "submittedFiles",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "uncheckedFiles",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "VerificationUncomparedFile",
                        "kind": "LinkedField",
                        "name": "uncomparedFile",
                        "plural": false,
                        "selections": [
                          (v3/*:: as any*/),
                          (v6/*:: as any*/)
                        ],
                        "storageKey": null
                      }
                    ],
                    "type": "VerificationEvidenceCheck",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v3/*:: as any*/),
                      (v2/*:: as any*/),
                      (v5/*:: as any*/)
                    ],
                    "type": "VerificationEvidenceCollaboration",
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
                        "name": "code",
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
                        "name": "cap",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "atLeast",
                        "storageKey": null
                      }
                    ],
                    "type": "VerificationEvidenceUnreadable",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "invalidReference",
                        "storageKey": null
                      }
                    ],
                    "type": "VerificationEvidenceInvalidReference",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "VerificationEvidenceAvailable",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v6/*:: as any*/)
            ],
            "type": "VerificationEvidenceUnavailable",
            "abstractKey": null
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
    "name": "TasksTabVerificationEvidenceQuery",
    "selections": (v7/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "TasksTabVerificationEvidenceQuery",
    "selections": (v7/*:: as any*/)
  },
  "params": {
    "cacheID": "4e0c562d9ab3ee624b6a6602a2b410e7",
    "id": "3fb342bdacc5fe30d32a13a65f188f1a334bb6f8ba326da7ab7ba2249723b60a",
    "metadata": {},
    "name": "TasksTabVerificationEvidenceQuery",
    "operationKind": "query",
    "text": "query TasksTabVerificationEvidenceQuery(\n  $taskId: String!\n  $verificationId: String!\n) {\n  verificationEvidence(taskId: $taskId, verificationId: $verificationId) {\n    taskId\n    verificationId\n    producer\n    authorityKind\n    authorityActor\n    access {\n      __typename\n      ... on VerificationEvidenceAvailable {\n        items {\n          __typename\n          ... on VerificationEvidenceNote {\n            content\n          }\n          ... on VerificationEvidenceArtifact {\n            reference\n            content\n            bytes\n          }\n          ... on VerificationEvidenceStoredBody {\n            reference\n            bytes\n            sha256\n          }\n          ... on VerificationEvidenceBinary {\n            reference\n            bytes\n            sha256\n            format\n            body\n          }\n          ... on VerificationEvidenceCheck {\n            reference\n            run\n            submittedFiles\n            uncheckedFiles\n            uncomparedFile {\n              reference\n              reason\n            }\n          }\n          ... on VerificationEvidenceCollaboration {\n            reference\n            content\n            sha256\n          }\n          ... on VerificationEvidenceUnreadable {\n            reference\n            code\n            detail\n            cap\n            atLeast\n          }\n          ... on VerificationEvidenceInvalidReference {\n            invalidReference\n          }\n        }\n      }\n      ... on VerificationEvidenceUnavailable {\n        reason\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "7978d9916894cbd2e13db4930e8c6dd8";

export default node;
