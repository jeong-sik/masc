/**
 * @generated SignedSource<<809409c093cb9052ddf25517dfc51573>>
 * @relayHash 0e7f5b519b3738d978a4400f9abc3e1f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1d467978bceaed82bcd97f7e715b6489f28c108408a335ea011d2706acbb3427

import { ConcreteRequest } from 'relay-runtime';
export type WorldConstitutionDebateQuery$variables = {
  count: number;
  id: string;
};
export type WorldConstitutionDebateQuery$data = {
  readonly node: {
    readonly sourceComment: {
      readonly audience: {
        readonly __typename: "BoardAudienceTargets";
        readonly targets: ReadonlyArray<string>;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
      readonly author: string;
      readonly commentId: string;
      readonly content: string;
      readonly createdAt: number;
      readonly post: {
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
        readonly closed: {
          readonly closedBy: string;
          readonly summary: string | null | undefined;
        } | null | undefined;
        readonly comments: {
          readonly edges: ReadonlyArray<{
            readonly node: {
              readonly author: string;
              readonly commentId: string;
              readonly content: string;
              readonly createdAt: number;
            };
          }>;
          readonly pageInfo: {
            readonly hasPreviousPage: boolean;
          };
        };
        readonly createdAt: number;
        readonly postId: string;
        readonly title: string;
      } | null | undefined;
    } | null | undefined;
    readonly sourcePost: {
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
      readonly closed: {
        readonly closedBy: string;
        readonly summary: string | null | undefined;
      } | null | undefined;
      readonly comments: {
        readonly edges: ReadonlyArray<{
          readonly node: {
            readonly author: string;
            readonly commentId: string;
            readonly content: string;
            readonly createdAt: number;
          };
        }>;
        readonly pageInfo: {
          readonly hasPreviousPage: boolean;
        };
      };
      readonly createdAt: number;
      readonly postId: string;
      readonly title: string;
    } | null | undefined;
  } | null | undefined;
};
export type WorldConstitutionDebateQuery = {
  response: WorldConstitutionDebateQuery$data;
  variables: WorldConstitutionDebateQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "count"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "id"
},
v2 = [
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "id"
  }
],
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "body",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "audience",
  "plural": false,
  "selections": [
    (v8/*:: as any*/),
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
v10 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardPostCloseState",
  "kind": "LinkedField",
  "name": "closed",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "closedBy",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "summary",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v11 = [
  {
    "kind": "Variable",
    "name": "last",
    "variableName": "count"
  }
],
v12 = {
  "alias": null,
  "args": null,
  "concreteType": "PageInfo",
  "kind": "LinkedField",
  "name": "pageInfo",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "hasPreviousPage",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "commentId",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "content",
  "storageKey": null
},
v15 = [
  (v3/*:: as any*/),
  (v4/*:: as any*/),
  (v5/*:: as any*/),
  (v6/*:: as any*/),
  (v7/*:: as any*/),
  (v9/*:: as any*/),
  (v10/*:: as any*/),
  {
    "alias": null,
    "args": (v11/*:: as any*/),
    "concreteType": "BoardCommentConnection",
    "kind": "LinkedField",
    "name": "comments",
    "plural": false,
    "selections": [
      (v12/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "BoardCommentEdge",
        "kind": "LinkedField",
        "name": "edges",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "BoardComment",
            "kind": "LinkedField",
            "name": "node",
            "plural": false,
            "selections": [
              (v13/*:: as any*/),
              (v5/*:: as any*/),
              (v14/*:: as any*/),
              (v6/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
],
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": (v11/*:: as any*/),
  "concreteType": "BoardCommentConnection",
  "kind": "LinkedField",
  "name": "comments",
  "plural": false,
  "selections": [
    (v12/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardCommentEdge",
      "kind": "LinkedField",
      "name": "edges",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "BoardComment",
          "kind": "LinkedField",
          "name": "node",
          "plural": false,
          "selections": [
            (v13/*:: as any*/),
            (v5/*:: as any*/),
            (v14/*:: as any*/),
            (v6/*:: as any*/),
            (v16/*:: as any*/)
          ],
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "WorldConstitutionDebateQuery",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "node",
        "plural": false,
        "selections": [
          {
            "fragment": {
              "kind": "InlineFragment",
              "selections": (v15/*:: as any*/),
              "type": "BoardPost",
              "abstractKey": null
            },
            "kind": "AliasedInlineFragmentSpread",
            "name": "sourcePost"
          },
          {
            "fragment": {
              "kind": "InlineFragment",
              "selections": [
                (v13/*:: as any*/),
                (v5/*:: as any*/),
                (v14/*:: as any*/),
                (v6/*:: as any*/),
                (v9/*:: as any*/),
                {
                  "alias": null,
                  "args": null,
                  "concreteType": "BoardPost",
                  "kind": "LinkedField",
                  "name": "post",
                  "plural": false,
                  "selections": (v15/*:: as any*/),
                  "storageKey": null
                }
              ],
              "type": "BoardComment",
              "abstractKey": null
            },
            "kind": "AliasedInlineFragmentSpread",
            "name": "sourceComment"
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
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "WorldConstitutionDebateQuery",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "node",
        "plural": false,
        "selections": [
          (v8/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v17/*:: as any*/)
            ],
            "type": "BoardPost",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v13/*:: as any*/),
              (v5/*:: as any*/),
              (v14/*:: as any*/),
              (v6/*:: as any*/),
              (v9/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPost",
                "kind": "LinkedField",
                "name": "post",
                "plural": false,
                "selections": [
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v17/*:: as any*/),
                  (v16/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "BoardComment",
            "abstractKey": null
          },
          (v16/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "0e7f5b519b3738d978a4400f9abc3e1f",
    "id": "1d467978bceaed82bcd97f7e715b6489f28c108408a335ea011d2706acbb3427",
    "metadata": {},
    "name": "WorldConstitutionDebateQuery",
    "operationKind": "query",
    "text": "query WorldConstitutionDebateQuery(\n  $id: ID!\n  $count: Int!\n) {\n  node(id: $id) {\n    __typename\n    ... on BoardPost {\n      postId\n      title\n      author\n      createdAt\n      body\n      audience {\n        __typename\n        ... on BoardAudienceTargets {\n          targets\n        }\n      }\n      closed {\n        closedBy\n        summary\n      }\n      comments(last: $count) {\n        pageInfo {\n          hasPreviousPage\n        }\n        edges {\n          node {\n            commentId\n            author\n            content\n            createdAt\n            id\n          }\n        }\n      }\n    }\n    ... on BoardComment {\n      commentId\n      author\n      content\n      createdAt\n      audience {\n        __typename\n        ... on BoardAudienceTargets {\n          targets\n        }\n      }\n      post {\n        postId\n        title\n        author\n        createdAt\n        body\n        audience {\n          __typename\n          ... on BoardAudienceTargets {\n            targets\n          }\n        }\n        closed {\n          closedBy\n          summary\n        }\n        comments(last: $count) {\n          pageInfo {\n            hasPreviousPage\n          }\n          edges {\n            node {\n              commentId\n              author\n              content\n              createdAt\n              id\n            }\n          }\n        }\n        id\n      }\n    }\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "12107adf0a73ab711e1af1cf76131803";

export default node;
