/**
 * @generated SignedSource<<9617f106c339e4ec3a4e6b0604402261>>
 * @relayHash a2becb19be72fd3e2ea86bdcd701f3db
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 13e9aedddc0005c5779c05788ad722b32615a39574866e4cf8efb206c0676502

import { ConcreteRequest } from 'relay-runtime';
export type BoardPostKind = "AUTOMATION" | "HUMAN" | "SYSTEM" | "%future added value";
export type BoardSource = "COMMENTS" | "POSTS" | "REACTIONS" | "VOTES" | "%future added value";
export type FeedBoardPostsQuery$variables = Record<PropertyKey, never>;
export type FeedBoardPostsQuery$data = {
  readonly boardPosts: {
    readonly edges: ReadonlyArray<{
      readonly node: {
        readonly author: string;
        readonly createdAtIso: string;
        readonly postId: string;
        readonly postKind: BoardPostKind;
        readonly replyCount: number;
        readonly title: string;
      };
    }>;
    readonly unreadableSources: ReadonlyArray<BoardSource>;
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
    "name": "first",
    "value": 50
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
  "name": "author",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "replyCount",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtIso",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postKind",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "unreadableSources",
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
        "concreteType": "BoardPostConnection",
        "kind": "LinkedField",
        "name": "boardPosts",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "BoardPostEdge",
            "kind": "LinkedField",
            "name": "edges",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPost",
                "kind": "LinkedField",
                "name": "node",
                "plural": false,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": "boardPosts(excludeSystem:true,first:50,sortBy:\"RECENT\")"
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
        "concreteType": "BoardPostConnection",
        "kind": "LinkedField",
        "name": "boardPosts",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "BoardPostEdge",
            "kind": "LinkedField",
            "name": "edges",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPost",
                "kind": "LinkedField",
                "name": "node",
                "plural": false,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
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
            "storageKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": "boardPosts(excludeSystem:true,first:50,sortBy:\"RECENT\")"
      }
    ]
  },
  "params": {
    "cacheID": "a2becb19be72fd3e2ea86bdcd701f3db",
    "id": "13e9aedddc0005c5779c05788ad722b32615a39574866e4cf8efb206c0676502",
    "metadata": {},
    "name": "FeedBoardPostsQuery",
    "operationKind": "query",
    "text": "query FeedBoardPostsQuery {\n  boardPosts(first: 50, sortBy: RECENT, excludeSystem: true) {\n    edges {\n      node {\n        postId\n        title\n        author\n        replyCount\n        createdAtIso\n        postKind\n        id\n      }\n    }\n    unreadableSources\n  }\n}\n"
  }
};
})();

(node as any).hash = "8d208e55158b70de8b3ab4eba7777c82";

export default node;
