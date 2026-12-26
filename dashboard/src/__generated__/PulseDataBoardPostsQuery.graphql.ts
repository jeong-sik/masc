/**
 * @generated SignedSource<<b54d93d99ee6ebec264fb1883fb1dfa7>>
 * @relayHash 4aa71d993d55052fd9af15a44e712bed
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2fc391887a46cca95dc49d0b2886768288f89bbf06fd214873c1bad7a82c4411

import { ConcreteRequest } from 'relay-runtime';
export type PulseDataBoardPostsQuery$variables = Record<PropertyKey, never>;
export type PulseDataBoardPostsQuery$data = {
  readonly boardPosts: {
    readonly posts: ReadonlyArray<{
      readonly audience: {
        readonly __typename: "BoardAudienceTargets";
        readonly targets: ReadonlyArray<string>;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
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
  "concreteType": null,
  "kind": "LinkedField",
  "name": "audience",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "__typename",
      "storageKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "targets",
          "storageKey": null
        }
      ],
      "type": "BoardAudienceTargets",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtIso",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "replyCount",
  "storageKey": null
},
v9 = {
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
              (v8/*:: as any*/),
              (v9/*:: as any*/)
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
              (v9/*:: as any*/),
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
    "cacheID": "4aa71d993d55052fd9af15a44e712bed",
    "id": "2fc391887a46cca95dc49d0b2886768288f89bbf06fd214873c1bad7a82c4411",
    "metadata": {},
    "name": "PulseDataBoardPostsQuery",
    "operationKind": "query",
    "text": "query PulseDataBoardPostsQuery {\n  boardPosts(sortBy: RECENT, limit: 24, excludeSystem: true) {\n    posts {\n      postId\n      title\n      body\n      author\n      hearth\n      audience {\n        __typename\n        ... on BoardAudienceTargets {\n          targets\n        }\n      }\n      createdAtIso\n      replyCount\n      metaJson\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "fa8620db90573fddee586163c9b1fc62";

export default node;
