/**
 * @generated SignedSource<<c37645dd0313067e02500026173107b4>>
 * @relayHash 16cb8f2a6ba1326e0236b921dca7bb1c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 57b248fbf0c9bda8b052b8f62394d9bd5d925990170f24acd654c905fc5bdf5b

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type KeeperToolCallsReadRecentQuery$variables = {
  keeper: string;
  limit: number;
};
export type KeeperToolCallsReadRecentQuery$data = {
  readonly keeperToolCalls: {
    readonly calls: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"KeeperToolCallsRead_call">;
    }>;
    readonly count: number;
    readonly health: string;
    readonly keeper: string;
    readonly staleReason: string | null | undefined;
  };
};
export type KeeperToolCallsReadRecentQuery = {
  response: KeeperToolCallsReadRecentQuery$data;
  variables: KeeperToolCallsReadRecentQuery$variables;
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
    "name": "limit"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "keeper",
    "variableName": "keeper"
  },
  {
    "kind": "Variable",
    "name": "limit",
    "variableName": "limit"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "count",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "health",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "staleReason",
  "storageKey": null
},
v6 = [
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperToolCallsReadRecentQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperToolCalls",
        "kind": "LinkedField",
        "name": "keeperToolCalls",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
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
                "selections": (v6/*:: as any*/),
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperToolCallsReadRecentQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperToolCalls",
        "kind": "LinkedField",
        "name": "keeperToolCalls",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperToolCall",
            "kind": "LinkedField",
            "name": "calls",
            "plural": true,
            "selections": (v6/*:: as any*/),
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "16cb8f2a6ba1326e0236b921dca7bb1c",
    "id": "57b248fbf0c9bda8b052b8f62394d9bd5d925990170f24acd654c905fc5bdf5b",
    "metadata": {},
    "name": "KeeperToolCallsReadRecentQuery",
    "operationKind": "query",
    "text": "query KeeperToolCallsReadRecentQuery(\n  $keeper: String!\n  $limit: Int!\n) {\n  keeperToolCalls(keeper: $keeper, limit: $limit) {\n    keeper\n    count\n    health\n    staleReason\n    calls {\n      ...KeeperToolCallsRead_call\n    }\n  }\n}\n\nfragment KeeperToolCallsRead_call on KeeperToolCall {\n  ts\n  recordKind\n  tool\n  durationMs\n  outcome\n  failureClass\n  executionId\n  hasMcpView\n  turnRef\n  inputFingerprint\n  taskId\n  model\n  resultBytes\n  truncatedTo\n  inputJson\n  output\n  storedOutput {\n    sha256\n    bytes\n    mime\n    preview\n  }\n}\n"
  }
};
})();

(node as any).hash = "eb12ad716852b600e0619783a5029381";

export default node;
