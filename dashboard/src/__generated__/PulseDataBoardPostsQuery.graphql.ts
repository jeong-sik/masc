/**
 * @generated SignedSource<<80eccf0f2fff24878f31455338f0c053>>
 * @relayHash ffaf49653e3271198ff01dba7d4f74a6
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID dcbda20e3aa31c30473cca2e964516a4d81ee1da57b7458798bbc8e11551dcd4

import { ConcreteRequest } from 'relay-runtime';
export type BoardSource = "COMMENTS" | "POSTS" | "REACTIONS" | "VOTES" | "%future added value";
export type PulseDataBoardPostsQuery$variables = Record<PropertyKey, never>;
export type PulseDataBoardPostsQuery$data = {
  readonly boardPosts: {
    readonly edges: ReadonlyArray<{
      readonly node: {
        readonly author: string;
        readonly body: string;
        readonly createdAtIso: string;
        readonly hearth: string | null | undefined;
        readonly postId: string;
        readonly predecessorCount: number;
        readonly replyCount: number;
        readonly title: string;
      };
    }>;
    readonly unreadableSources: ReadonlyArray<BoardSource>;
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
    "name": "excludeSuperseded",
    "value": true
  },
  {
    "kind": "Literal",
    "name": "excludeSystem",
    "value": true
  },
  {
    "kind": "Literal",
    "name": "first",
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
  "name": "predecessorCount",
  "storageKey": null
},
v9 = {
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
    "name": "PulseDataBoardPostsQuery",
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
                  (v7/*:: as any*/),
                  (v8/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          (v9/*:: as any*/)
        ],
        "storageKey": "boardPosts(excludeSuperseded:true,excludeSystem:true,first:24,sortBy:\"RECENT\")"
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
            "storageKey": null
          },
          (v9/*:: as any*/)
        ],
        "storageKey": "boardPosts(excludeSuperseded:true,excludeSystem:true,first:24,sortBy:\"RECENT\")"
      }
    ]
  },
  "params": {
    "cacheID": "ffaf49653e3271198ff01dba7d4f74a6",
    "id": "dcbda20e3aa31c30473cca2e964516a4d81ee1da57b7458798bbc8e11551dcd4",
    "metadata": {},
    "name": "PulseDataBoardPostsQuery",
    "operationKind": "query",
    "text": "query PulseDataBoardPostsQuery {\n  boardPosts(first: 24, sortBy: RECENT, excludeSystem: true, excludeSuperseded: true) {\n    edges {\n      node {\n        postId\n        title\n        body\n        author\n        hearth\n        createdAtIso\n        replyCount\n        predecessorCount\n        id\n      }\n    }\n    unreadableSources\n  }\n}\n"
  }
};
})();

(node as any).hash = "c7a19b95928e84da9fec2ada081f98f4";

export default node;
