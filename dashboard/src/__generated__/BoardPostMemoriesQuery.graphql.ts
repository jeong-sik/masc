/**
 * @generated SignedSource<<6e265822c4542781e8c45cc8fb0fa9f0>>
 * @relayHash 6cef64a3e3d0c5c30c61f8d20e4b4936
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 00573b0e7a35ed05f0a88b3292bea31ef09c10a6cf0cc3131fd1a1f5ec62f192

import { ConcreteRequest } from 'relay-runtime';
export type BoardPostMemoriesQuery$variables = Record<PropertyKey, never>;
export type BoardPostMemoriesQuery$data = {
  readonly boardPostMemories: {
    readonly groups: ReadonlyArray<{
      readonly createdAt: number;
      readonly memories: ReadonlyArray<{
        readonly claim: string;
        readonly firstSeen: number;
        readonly keeper: string;
        readonly memoryId: string;
      }>;
      readonly postId: string;
      readonly title: string;
    }>;
    readonly unreadableKeepers: ReadonlyArray<string>;
  };
};
export type BoardPostMemoriesQuery = {
  response: BoardPostMemoriesQuery$data;
  variables: BoardPostMemoriesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "BoardPostMemories",
    "kind": "LinkedField",
    "name": "boardPostMemories",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unreadableKeepers",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "BoardPostMemoryGroup",
        "kind": "LinkedField",
        "name": "groups",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "postId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "title",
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
            "concreteType": "BoardPostMemory",
            "kind": "LinkedField",
            "name": "memories",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "keeper",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "memoryId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "claim",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "firstSeen",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardPostMemoriesQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "BoardPostMemoriesQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "6cef64a3e3d0c5c30c61f8d20e4b4936",
    "id": "00573b0e7a35ed05f0a88b3292bea31ef09c10a6cf0cc3131fd1a1f5ec62f192",
    "metadata": {},
    "name": "BoardPostMemoriesQuery",
    "operationKind": "query",
    "text": "query BoardPostMemoriesQuery {\n  boardPostMemories {\n    unreadableKeepers\n    groups {\n      postId\n      title\n      createdAt\n      memories {\n        keeper\n        memoryId\n        claim\n        firstSeen\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "c652c054bb7f8dc93e19a62e4ff90ea6";

export default node;
