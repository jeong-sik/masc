/**
 * @generated SignedSource<<5b2503bcef6237fabbe8225cce314da6>>
 * @relayHash dd2d91d5952a63eb3eb1f69eb6073feb
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 53ece7516ae9cb951aa2bcb050560c4e2e3f6c9fd8aa281369dd6251abb2450b

import { ConcreteRequest } from 'relay-runtime';
export type KeeperSandboxLogsState = "AVAILABLE" | "NO_INSTANCE" | "NO_LOCAL_STREAM" | "%future added value";
export type KeeperSandboxLogsReadQuery$variables = {
  keeper: string;
  tail?: number | null | undefined;
};
export type KeeperSandboxLogsReadQuery$data = {
  readonly keeperSandboxLogs: {
    readonly __typename: "KeeperSandboxLogsBackendFailed";
    readonly message: string;
  } | {
    readonly __typename: "KeeperSandboxLogsMetaReadFailed";
    readonly message: string;
  } | {
    readonly __typename: "KeeperSandboxLogsNotFound";
    readonly message: string;
  } | {
    readonly __typename: "KeeperSandboxLogsSnapshot";
    readonly backend: string | null | undefined;
    readonly instances: ReadonlyArray<{
      readonly error: string | null | undefined;
      readonly instanceId: string;
      readonly instanceName: string;
      readonly running: boolean | null | undefined;
      readonly stderr: string;
      readonly stdout: string;
    }>;
    readonly reason: string | null | undefined;
    readonly reasonCode: string | null | undefined;
    readonly state: KeeperSandboxLogsState;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type KeeperSandboxLogsReadQuery = {
  response: KeeperSandboxLogsReadQuery$data;
  variables: KeeperSandboxLogsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "tail"
  }
],
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "tail",
        "variableName": "tail"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "keeperSandboxLogs",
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
            "name": "backend",
            "storageKey": null
          },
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
            "name": "reason",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reasonCode",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperSandboxLogInstance",
            "kind": "LinkedField",
            "name": "instances",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "instanceId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "instanceName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "running",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "stdout",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "stderr",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "KeeperSandboxLogsSnapshot",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "KeeperSandboxLogsNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "KeeperSandboxLogsMetaReadFailed",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "KeeperSandboxLogsBackendFailed",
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
    "name": "KeeperSandboxLogsReadQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperSandboxLogsReadQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "dd2d91d5952a63eb3eb1f69eb6073feb",
    "id": "53ece7516ae9cb951aa2bcb050560c4e2e3f6c9fd8aa281369dd6251abb2450b",
    "metadata": {},
    "name": "KeeperSandboxLogsReadQuery",
    "operationKind": "query",
    "text": "query KeeperSandboxLogsReadQuery(\n  $keeper: String!\n  $tail: Int\n) {\n  keeperSandboxLogs(keeper: $keeper, tail: $tail) {\n    __typename\n    ... on KeeperSandboxLogsSnapshot {\n      backend\n      state\n      reason\n      reasonCode\n      instances {\n        instanceId\n        instanceName\n        running\n        stdout\n        stderr\n        error\n      }\n    }\n    ... on KeeperSandboxLogsNotFound {\n      message\n    }\n    ... on KeeperSandboxLogsMetaReadFailed {\n      message\n    }\n    ... on KeeperSandboxLogsBackendFailed {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "70f01f7d73dba7048ffa5a17cda13fe2";

export default node;
