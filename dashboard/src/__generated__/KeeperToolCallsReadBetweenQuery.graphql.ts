/**
 * @generated SignedSource<<6185a8442fa50b3e3bb7d8de82589fba>>
 * @relayHash 116c1053131be1d57bdfa5ed4ac00f02
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1a7e3ac8ab1b2b6d47dedf86bd004c9b51f4f30071d1147eb41a76f6688a3b24

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type KeeperToolCallsReadBetweenQuery$variables = {
  from: number;
  keeper: string;
  limit: number;
  until: number;
};
export type KeeperToolCallsReadBetweenQuery$data = {
  readonly keeperToolCallsBetween: {
    readonly " $fragmentSpreads": FragmentRefs<"KeeperToolCallsRead_window">;
  };
};
export type KeeperToolCallsReadBetweenQuery = {
  response: KeeperToolCallsReadBetweenQuery$data;
  variables: KeeperToolCallsReadBetweenQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "from"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "until"
},
v4 = [
  {
    "kind": "Variable",
    "name": "from",
    "variableName": "from"
  },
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
    "name": "until",
    "variableName": "until"
  }
],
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
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperToolCallsReadBetweenQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": "KeeperToolCallWindow",
        "kind": "LinkedField",
        "name": "keeperToolCallsBetween",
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
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/),
      (v3/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperToolCallsReadBetweenQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": "KeeperToolCallWindow",
        "kind": "LinkedField",
        "name": "keeperToolCallsBetween",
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
    ]
  },
  "params": {
    "cacheID": "116c1053131be1d57bdfa5ed4ac00f02",
    "id": "1a7e3ac8ab1b2b6d47dedf86bd004c9b51f4f30071d1147eb41a76f6688a3b24",
    "metadata": {},
    "name": "KeeperToolCallsReadBetweenQuery",
    "operationKind": "query",
    "text": "query KeeperToolCallsReadBetweenQuery(\n  $keeper: String!\n  $from: Float!\n  $until: Float!\n  $limit: Int!\n) {\n  keeperToolCallsBetween(keeper: $keeper, from: $from, until: $until, limit: $limit) {\n    ...KeeperToolCallsRead_window\n  }\n}\n\nfragment KeeperToolCallsRead_call on KeeperToolCall {\n  ts\n  recordKind\n  tool\n  durationMs\n  outcome\n  failureClass\n  executionId\n  hasMcpView\n  turnRef\n  inputFingerprint\n  taskId\n  model\n  resultBytes\n  truncatedTo\n  inputJson\n  output\n  storedOutput {\n    sha256\n    bytes\n    mime\n    preview\n  }\n}\n\nfragment KeeperToolCallsRead_window on KeeperToolCallWindow {\n  keeper\n  from\n  until\n  truncated\n  ledgerFrom\n  health\n  staleReason\n  calls {\n    ...KeeperToolCallsRead_call\n  }\n}\n"
  }
};
})();

(node as any).hash = "d12f661f436c48d1f5d941053da6241d";

export default node;
