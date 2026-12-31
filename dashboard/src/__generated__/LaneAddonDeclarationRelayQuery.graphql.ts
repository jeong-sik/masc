/**
 * @generated SignedSource<<75e6feeadb2933128fc3b1f0859adade>>
 * @relayHash 3651861162f1e735cab05fa246766f1f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 93c961cdf1d817fedee5225b009d5bb0f50e73f16478cc7812b3b5eadf7019d5

import { ConcreteRequest } from 'relay-runtime';
export type LaneAddonDeclarationErrorCode = "INVALID_DECLARATION" | "INVALID_REQUEST" | "IO_ERROR" | "NOT_FOUND" | "REVISION_CONFLICT" | "%future added value";
export type LaneAddonWebhookDirection = "INBOUND" | "OUTBOUND" | "%future added value";
export type LaneAddonDeclarationRelayQuery$variables = {
  sourcePath: string;
};
export type LaneAddonDeclarationRelayQuery$data = {
  readonly laneAddonDeclaration: {
    readonly __typename: "LaneAddonDeclarationDocument";
    readonly bindingJson: string | null | undefined;
    readonly enabled: boolean | null | undefined;
    readonly fileName: string;
    readonly installationId: string | null | undefined;
    readonly messages: ReadonlyArray<string>;
    readonly runId: string | null | undefined;
    readonly sourcePath: string;
    readonly sourceRevision: string;
    readonly sourceText: string;
    readonly valid: boolean;
    readonly webhookPorts: ReadonlyArray<{
      readonly direction: LaneAddonWebhookDirection;
      readonly port: string;
      readonly portId: string;
    }> | null | undefined;
  } | {
    readonly __typename: "LaneAddonDeclarationError";
    readonly code: LaneAddonDeclarationErrorCode;
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type LaneAddonDeclarationRelayQuery = {
  response: LaneAddonDeclarationRelayQuery$data;
  variables: LaneAddonDeclarationRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "sourcePath"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "sourcePath",
        "variableName": "sourcePath"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "laneAddonDeclaration",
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "fileName",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sourcePath",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sourceText",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sourceRevision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "installationId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "enabled",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "runId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "bindingJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "LaneAddonDeclarationWebhookPort",
            "kind": "LinkedField",
            "name": "webhookPorts",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "portId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "direction",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "port",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "valid",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "messages",
            "storageKey": null
          }
        ],
        "type": "LaneAddonDeclarationDocument",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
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
            "name": "message",
            "storageKey": null
          }
        ],
        "type": "LaneAddonDeclarationError",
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
    "name": "LaneAddonDeclarationRelayQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "LaneAddonDeclarationRelayQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "3651861162f1e735cab05fa246766f1f",
    "id": "93c961cdf1d817fedee5225b009d5bb0f50e73f16478cc7812b3b5eadf7019d5",
    "metadata": {},
    "name": "LaneAddonDeclarationRelayQuery",
    "operationKind": "query",
    "text": "query LaneAddonDeclarationRelayQuery(\n  $sourcePath: String!\n) {\n  laneAddonDeclaration(sourcePath: $sourcePath) {\n    __typename\n    ... on LaneAddonDeclarationDocument {\n      fileName\n      sourcePath\n      sourceText\n      sourceRevision\n      installationId\n      enabled\n      runId\n      bindingJson\n      webhookPorts {\n        portId\n        direction\n        port\n      }\n      valid\n      messages\n    }\n    ... on LaneAddonDeclarationError {\n      code\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "21897389e06ad3f6b5723c8b5d8bbba6";

export default node;
