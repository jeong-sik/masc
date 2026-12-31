/**
 * @generated SignedSource<<5abfdb99b23bcef504549f501e159581>>
 * @relayHash 36834ba17390545e72f3ab1ead08cde0
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 3836bf675b748f37f66d9fe6aaa5c8ba96506ff41949492d5c7a3ca8ba2c1d3e

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type KeeperToolCallsReadTurnQuery$variables = {
  keeper: string;
  limit: number;
  turnRef: string;
};
export type KeeperToolCallsReadTurnQuery$data = {
  readonly keeperTurnToolCalls: {
    readonly clockReversed: boolean;
    readonly window: {
      readonly " $fragmentSpreads": FragmentRefs<"KeeperToolCallsRead_window">;
    };
  } | null | undefined;
};
export type KeeperToolCallsReadTurnQuery = {
  response: KeeperToolCallsReadTurnQuery$data;
  variables: KeeperToolCallsReadTurnQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "turnRef"
},
v3 = [
  {
    "kind": "Variable",
    "name": "keeper",
    "variableName": "keeper"
  },
  {
    "kind": "Variable",
    "name": "limit",
    "variableName": "limit"
  },
  {
    "kind": "Variable",
    "name": "turnRef",
    "variableName": "turnRef"
  }
],
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "clockReversed",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "from",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "until",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "truncated",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "ledgerFrom",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "health",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "staleReason",
  "storageKey": null
},
v12 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "ts",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "recordKind",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "tool",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "durationMs",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "outcome",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "failureClass",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "executionId",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "hasMcpView",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "turnRef",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "inputFingerprint",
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
    "name": "model",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "resultBytes",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "truncatedTo",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "inputJson",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "output",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperToolCallStoredOutput",
    "kind": "LinkedField",
    "name": "storedOutput",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "sha256",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "bytes",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "mime",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "preview",
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperToolCallsReadTurnQuery",
    "selections": [
      {
        "alias": null,
        "args": (v3/*:: as any*/),
        "concreteType": "KeeperTurnToolCalls",
        "kind": "LinkedField",
        "name": "keeperTurnToolCalls",
        "plural": false,
        "selections": [
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperToolCallWindow",
            "kind": "LinkedField",
            "name": "window",
            "plural": false,
            "selections": [
              {
                "kind": "InlineDataFragmentSpread",
                "name": "KeeperToolCallsRead_window",
                "selections": [
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperToolCall",
                    "kind": "LinkedField",
                    "name": "calls",
                    "plural": true,
                    "selections": [
                      {
                        "kind": "InlineDataFragmentSpread",
                        "name": "KeeperToolCallsRead_call",
                        "selections": (v12/*:: as any*/),
                        "args": null,
                        "argumentDefinitions": []
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "args": null,
                "argumentDefinitions": []
              }
            ],
            "storageKey": null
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
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v2/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperToolCallsReadTurnQuery",
    "selections": [
      {
        "alias": null,
        "args": (v3/*:: as any*/),
        "concreteType": "KeeperTurnToolCalls",
        "kind": "LinkedField",
        "name": "keeperTurnToolCalls",
        "plural": false,
        "selections": [
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperToolCallWindow",
            "kind": "LinkedField",
            "name": "window",
            "plural": false,
            "selections": [
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/),
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v11/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperToolCall",
                "kind": "LinkedField",
                "name": "calls",
                "plural": true,
                "selections": (v12/*:: as any*/),
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "36834ba17390545e72f3ab1ead08cde0",
    "id": "3836bf675b748f37f66d9fe6aaa5c8ba96506ff41949492d5c7a3ca8ba2c1d3e",
    "metadata": {},
    "name": "KeeperToolCallsReadTurnQuery",
    "operationKind": "query",
    "text": "query KeeperToolCallsReadTurnQuery(\n  $keeper: String!\n  $turnRef: String!\n  $limit: Int!\n) {\n  keeperTurnToolCalls(keeper: $keeper, turnRef: $turnRef, limit: $limit) {\n    clockReversed\n    window {\n      ...KeeperToolCallsRead_window\n    }\n  }\n}\n\nfragment KeeperToolCallsRead_call on KeeperToolCall {\n  ts\n  recordKind\n  tool\n  durationMs\n  outcome\n  failureClass\n  executionId\n  hasMcpView\n  turnRef\n  inputFingerprint\n  taskId\n  model\n  resultBytes\n  truncatedTo\n  inputJson\n  output\n  storedOutput {\n    sha256\n    bytes\n    mime\n    preview\n  }\n}\n\nfragment KeeperToolCallsRead_window on KeeperToolCallWindow {\n  keeper\n  from\n  until\n  truncated\n  ledgerFrom\n  health\n  staleReason\n  calls {\n    ...KeeperToolCallsRead_call\n  }\n}\n"
  }
};
})();

(node as any).hash = "390c17f51f1fe51f577d2c84341e8506";

export default node;
