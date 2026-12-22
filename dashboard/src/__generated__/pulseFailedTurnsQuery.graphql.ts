/**
 * @generated SignedSource<<f4691efe8e6e4b9c07b9d5fec77ddfa6>>
 * @relayHash ceefaa22171bdc5d4ef79bba15d5c259
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d385486c27486d030f4be6596f4e434051dc0ee0080870df43a7e2b996a35733

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnFailureCause = "ACCOUNT_BUSY" | "AUTHORIZATION_REFUSED" | "CONFIG_INVALID" | "CONTEXT_OVERFLOW" | "FAILED_AFTER_EFFECT" | "HOST_STOPPED" | "INTERNAL" | "INVALID_REQUEST" | "LOCAL_ADMISSION_TIMEOUT" | "NETWORK" | "OPAQUE_INTERNAL" | "PAYMENT_REQUIRED" | "PROVIDER_REPORTED" | "PROVIDER_UNAVAILABLE" | "QUOTA_EXHAUSTED" | "RATE_LIMITED" | "RESPONSE_UNREADABLE" | "RUNTIME_EXHAUSTED" | "SESSION_REFUSED" | "TIMED_OUT" | "TOOL_OR_AGENT" | "%future added value";
export type pulseFailedTurnsQuery$variables = {
  keepers: ReadonlyArray<string>;
};
export type pulseFailedTurnsQuery$data = {
  readonly keeperFailedTurns: {
    readonly failedRowsWithoutCause: number;
    readonly hiddenKeepers: number;
    readonly knownSince: ReadonlyArray<{
      readonly keeper: string;
      readonly knownSince: number;
    }>;
    readonly pulseFailedTurns: number;
    readonly turns: ReadonlyArray<{
      readonly at: number;
      readonly cause: KeeperTurnFailureCause;
      readonly error: string | null | undefined;
      readonly executedRuntimeId: string | null | undefined;
      readonly keeper: string;
      readonly traceId: string | null | undefined;
      readonly turnId: number | null | undefined;
    }>;
    readonly unreadableRows: number;
    readonly windowStart: number;
  };
};
export type pulseFailedTurnsQuery = {
  response: pulseFailedTurnsQuery$data;
  variables: pulseFailedTurnsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keepers"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keepers",
        "variableName": "keepers"
      }
    ],
    "concreteType": "KeeperFailedTurns",
    "kind": "LinkedField",
    "name": "keeperFailedTurns",
    "plural": false,
    "selections": [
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
        "concreteType": "KeeperFailedTurn",
        "kind": "LinkedField",
        "name": "turns",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "at",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "traceId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "turnId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cause",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "executedRuntimeId",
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
        "kind": "ScalarField",
        "name": "failedRowsWithoutCause",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pulseFailedTurns",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperFailedTurnsKnownSince",
        "kind": "LinkedField",
        "name": "knownSince",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "knownSince",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "hiddenKeepers",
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
    "name": "pulseFailedTurnsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "pulseFailedTurnsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "ceefaa22171bdc5d4ef79bba15d5c259",
    "id": "d385486c27486d030f4be6596f4e434051dc0ee0080870df43a7e2b996a35733",
    "metadata": {},
    "name": "pulseFailedTurnsQuery",
    "operationKind": "query",
    "text": "query pulseFailedTurnsQuery(\n  $keepers: [String!]!\n) {\n  keeperFailedTurns(keepers: $keepers) {\n    windowStart\n    turns {\n      keeper\n      at\n      traceId\n      turnId\n      cause\n      executedRuntimeId\n      error\n    }\n    unreadableRows\n    failedRowsWithoutCause\n    pulseFailedTurns\n    knownSince {\n      keeper\n      knownSince\n    }\n    hiddenKeepers\n  }\n}\n"
  }
};
})();

(node as any).hash = "c6c785ae4a7b26cbfe681b81f78f3e6e";

export default node;
