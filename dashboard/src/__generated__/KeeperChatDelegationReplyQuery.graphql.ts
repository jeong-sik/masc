/**
 * @generated SignedSource<<60be4d637122dac7418fc131b71f00f1>>
 * @relayHash cb4903945a0f9bc63fcfbdc0e8e22894
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4f5a6c169648f2af10f9d6a14788803fd7e2dccad583fbf4b46a18807448f36e

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnCollaborationReplyStatus = "AMBIGUOUS" | "AVAILABLE" | "MISSING" | "UNREADABLE" | "%future added value";
export type KeeperChatDelegationReplyQuery$variables = {
  execution: string;
  keeper: string;
  operation: string;
  peer: string;
  turn: string;
};
export type KeeperChatDelegationReplyQuery$data = {
  readonly keeperTurnCollaboration: {
    readonly reply: {
      readonly status: KeeperTurnCollaborationReplyStatus;
      readonly text: string | null | undefined;
    } | null | undefined;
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
        "concreteType": "KeeperTurnCollaborationReply",
        "kind": "LinkedField",
        "name": "reply",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "status",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "text",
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
    "cacheID": "cb4903945a0f9bc63fcfbdc0e8e22894",
    "id": "4f5a6c169648f2af10f9d6a14788803fd7e2dccad583fbf4b46a18807448f36e",
    "metadata": {},
    "name": "KeeperChatDelegationReplyQuery",
    "operationKind": "query",
    "text": "query KeeperChatDelegationReplyQuery(\n  $keeper: String!\n  $turn: String!\n  $peer: String!\n  $operation: String!\n  $execution: String!\n) {\n  keeperTurnCollaboration(keeperName: $keeper, turnRef: $turn) {\n    reply(peer: $peer, operationRef: $operation, executionTurnRef: $execution) {\n      status\n      text\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "acedaee772f400704155824f80a33f59";

export default node;
