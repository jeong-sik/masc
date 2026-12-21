/**
 * @generated SignedSource<<8dd9c50cfba2d4e6bdf105e4b22bdabc>>
 * @relayHash 550c8d8993db132db2adf3718a2d39ea
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1b6bfb5fbe9df23924cd57bbaad759c275b71b6346ec921068447f2cb35c90d2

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
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "body",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "replyCount",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtIso",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postKind",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "FeedBoardPostsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v0/*:: as any*/),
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
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": "boardPosts(excludeSystem:true,limit:50,signalOnly:true,sortBy:\"RECENT\")"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "FeedBoardPostsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v0/*:: as any*/),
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
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": "boardPosts(excludeSystem:true,limit:50,signalOnly:true,sortBy:\"RECENT\")"
      }
    ]
  },
  "params": {
    "cacheID": "550c8d8993db132db2adf3718a2d39ea",
    "id": "1b6bfb5fbe9df23924cd57bbaad759c275b71b6346ec921068447f2cb35c90d2",
    "metadata": {},
    "name": "FeedBoardPostsQuery",
    "operationKind": "query",
    "text": "query FeedBoardPostsQuery {\n  boardPosts(sortBy: RECENT, limit: 50, signalOnly: true, excludeSystem: true) {\n    posts {\n      postId\n      title\n      body\n      author\n      replyCount\n      createdAtIso\n      postKind\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "5742ccad3baf03b610569b8de91472a9";

export default node;
