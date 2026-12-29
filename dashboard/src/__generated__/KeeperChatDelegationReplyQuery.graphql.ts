/**
 * @generated SignedSource<<b6b9067eeb66b1a24aee1ccc44859f30>>
 * @relayHash f7afaf5b3fc4ecae0a99a255314d866d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7ce951ea6abe9e866373389f3479aa07bd2c8689d4932f724f5e3eb2cd465622

import { ConcreteRequest } from 'relay-runtime';
export type KeeperChatDelegationReplyQuery$variables = {
  execution: string;
  keeper: string;
  operation: string;
  peer: string;
  turn: string;
};
export type KeeperChatDelegationReplyQuery$data = {
  readonly keeperTurnCollaboration: {
    readonly replyText: string | null | undefined;
  } | null | undefined;
};
export type KeeperChatDelegationReplyQuery = {
  response: KeeperChatDelegationReplyQuery$data;
  variables: KeeperChatDelegationReplyQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "execution"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "operation"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "peer"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "turn"
},
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeperName",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "turnRef",
        "variableName": "turn"
      }
    ],
    "concreteType": "KeeperTurnCollaboration",
    "kind": "LinkedField",
    "name": "keeperTurnCollaboration",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": [
          {
            "kind": "Variable",
            "name": "executionTurnRef",
            "variableName": "execution"
          },
          {
            "kind": "Variable",
            "name": "operationRef",
            "variableName": "operation"
          },
          {
            "kind": "Variable",
            "name": "peer",
            "variableName": "peer"
          }
        ],
        "kind": "ScalarField",
        "name": "replyText",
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
      (v3/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperChatDelegationReplyQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v4/*:: as any*/),
      (v3/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperChatDelegationReplyQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "f7afaf5b3fc4ecae0a99a255314d866d",
    "id": "7ce951ea6abe9e866373389f3479aa07bd2c8689d4932f724f5e3eb2cd465622",
    "metadata": {},
    "name": "KeeperChatDelegationReplyQuery",
    "operationKind": "query",
    "text": "query KeeperChatDelegationReplyQuery(\n  $keeper: String!\n  $turn: String!\n  $peer: String!\n  $operation: String!\n  $execution: String!\n) {\n  keeperTurnCollaboration(keeperName: $keeper, turnRef: $turn) {\n    replyText(peer: $peer, operationRef: $operation, executionTurnRef: $execution)\n  }\n}\n"
  }
};
})();

(node as any).hash = "835270f8b9879e8eba3c138dfe8fca18";

export default node;
