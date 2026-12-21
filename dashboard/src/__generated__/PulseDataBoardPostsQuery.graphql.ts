/**
 * @generated SignedSource<<a3b27b6d366d7a585c456ba774bad1cf>>
 * @relayHash fd203dab8b892b074c2fb3d13eab88b1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d875008293d8118d87ed099e5c0dc259180e733841110049dda3b2f6dc4deba3

import { ConcreteRequest } from 'relay-runtime';
export type PulseDataBoardPostsQuery$variables = Record<PropertyKey, never>;
export type PulseDataBoardPostsQuery$data = {
  readonly boardPosts: {
    readonly posts: ReadonlyArray<{
      readonly author: string;
      readonly body: string;
      readonly createdAtIso: string;
      readonly hearth: string | null | undefined;
      readonly metaJson: string | null | undefined;
      readonly postId: string;
      readonly replyCount: number;
      readonly title: string;
    }>;
  };
};
export type PulseDataBoardPostsQuery = {
  response: PulseDataBoardPostsQuery$data;
  variables: PulseDataBoardPostsQuery$variables;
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
    "value": 24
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
  "name": "hearth",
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
  "name": "replyCount",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "metaJson",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PulseDataBoardPostsQuery",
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
              (v8/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": "boardPosts(excludeSystem:true,limit:24,sortBy:\"RECENT\")"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PulseDataBoardPostsQuery",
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
              (v8/*:: as any*/),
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
        "storageKey": "boardPosts(excludeSystem:true,limit:24,sortBy:\"RECENT\")"
      }
    ]
  },
  "params": {
    "cacheID": "fd203dab8b892b074c2fb3d13eab88b1",
    "id": "d875008293d8118d87ed099e5c0dc259180e733841110049dda3b2f6dc4deba3",
    "metadata": {},
    "name": "PulseDataBoardPostsQuery",
    "operationKind": "query",
    "text": "query PulseDataBoardPostsQuery {\n  boardPosts(sortBy: RECENT, limit: 24, excludeSystem: true) {\n    posts {\n      postId\n      title\n      body\n      author\n      hearth\n      createdAtIso\n      replyCount\n      metaJson\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "592dd036bdf3b7b7059afc6c3e3d9733";

export default node;
