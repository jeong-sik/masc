/**
 * @generated SignedSource<<58a6caf0aa50484be04d6bec4945228f>>
 * @relayHash cdb8a4c85b94682f02e19f0d28d07838
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID cd355d5ca5f9b2d3b31ea34c96b249a4ebdf264c4491e1708646761bfa630b61

import { ConcreteRequest } from 'relay-runtime';
export type BoardPostKind = "AUTOMATION" | "HUMAN" | "SYSTEM" | "%future added value";
export type FeedBoardPostsQuery$variables = Record<PropertyKey, never>;
export type FeedBoardPostsQuery$data = {
  readonly boardPosts: {
    readonly posts: ReadonlyArray<{
      readonly author: string;
      readonly body: string;
      readonly createdAtIso: string;
      readonly postId: string;
      readonly postKind: BoardPostKind;
      readonly replyCount: number;
      readonly title: string;
    }>;
  };
};
export type FeedBoardPostsQuery = {
  response: FeedBoardPostsQuery$data;
  variables: FeedBoardPostsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "excludeSystem",
        "value": true
      },
      {
        "kind": "Literal",
        "name": "limit",
        "value": 50
      },
      {
        "kind": "Literal",
        "name": "signalOnly",
        "value": true
      },
      {
        "kind": "Literal",
        "name": "sortBy",
        "value": "RECENT"
      }
    ],
    "concreteType": "BoardPostsPage",
    "kind": "LinkedField",
    "name": "boardPosts",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "BoardPost",
        "kind": "LinkedField",
        "name": "posts",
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
            "name": "body",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "author",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "replyCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "createdAtIso",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "postKind",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": "boardPosts(excludeSystem:true,limit:50,signalOnly:true,sortBy:\"RECENT\")"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "FeedBoardPostsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "FeedBoardPostsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "cdb8a4c85b94682f02e19f0d28d07838",
    "id": "cd355d5ca5f9b2d3b31ea34c96b249a4ebdf264c4491e1708646761bfa630b61",
    "metadata": {},
    "name": "FeedBoardPostsQuery",
    "operationKind": "query",
    "text": "query FeedBoardPostsQuery {\n  boardPosts(sortBy: RECENT, limit: 50, signalOnly: true, excludeSystem: true) {\n    posts {\n      postId\n      title\n      body\n      author\n      replyCount\n      createdAtIso\n      postKind\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "5742ccad3baf03b610569b8de91472a9";

export default node;
