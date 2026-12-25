/**
 * @generated SignedSource<<d3c5403f2379801c9d6d9f0125f37b92>>
 * @relayHash 2c478d6f35d129d06b43a0449d10b37c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 012fc962350ff422d018804875b71a98fd4d4f2e8e3108079bb4f03102746022

import { ConcreteRequest } from 'relay-runtime';
export type DeleteBoardPostInput = {
  postId: string;
};
export type BoardPostModerationDeleteMutation$variables = {
  connections: ReadonlyArray<string>;
  input: DeleteBoardPostInput;
};
export type BoardPostModerationDeleteMutation$data = {
  readonly deleteBoardPost: {
    readonly __typename: "BoardPostDeleted";
    readonly deletedId: string;
  } | {
    readonly __typename: "BoardPostDeletionPending";
    readonly detail: string;
    readonly goneId: string | null | undefined;
  } | {
    readonly __typename: "BoardWriteFailed";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardPostModerationDeleteMutation = {
  response: BoardPostModerationDeleteMutation$data;
  variables: BoardPostModerationDeleteMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "connections"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "input"
},
v2 = [
  {
    "kind": "Variable",
    "name": "input",
    "variableName": "input"
  }
],
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "deletedId",
  "storageKey": null
},
v5 = {
  "alias": "goneId",
  "args": null,
  "kind": "ScalarField",
  "name": "deletedId",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v7 = {
  "kind": "InlineFragment",
  "selections": [
    (v6/*:: as any*/)
  ],
  "type": "BoardWriteFailed",
  "abstractKey": null
},
v8 = [
  {
    "kind": "Variable",
    "name": "connections",
    "variableName": "connections"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardPostModerationDeleteMutation",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "deleteBoardPost",
        "plural": false,
        "selections": [
          (v3/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/)
            ],
            "type": "BoardPostDeleted",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v5/*:: as any*/),
              (v6/*:: as any*/)
            ],
            "type": "BoardPostDeletionPending",
            "abstractKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "BoardPostModerationDeleteMutation",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "deleteBoardPost",
        "plural": false,
        "selections": [
          (v3/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "filters": null,
                "handle": "deleteEdge",
                "key": "",
                "kind": "ScalarHandle",
                "name": "deletedId",
                "handleArgs": (v8/*:: as any*/)
              }
            ],
            "type": "BoardPostDeleted",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v5/*:: as any*/),
              {
                "alias": "goneId",
                "args": null,
                "filters": null,
                "handle": "deleteEdge",
                "key": "",
                "kind": "ScalarHandle",
                "name": "deletedId",
                "handleArgs": (v8/*:: as any*/)
              },
              (v6/*:: as any*/)
            ],
            "type": "BoardPostDeletionPending",
            "abstractKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "2c478d6f35d129d06b43a0449d10b37c",
    "id": "012fc962350ff422d018804875b71a98fd4d4f2e8e3108079bb4f03102746022",
    "metadata": {},
    "name": "BoardPostModerationDeleteMutation",
    "operationKind": "mutation",
    "text": "mutation BoardPostModerationDeleteMutation(\n  $input: DeleteBoardPostInput!\n) {\n  deleteBoardPost(input: $input) {\n    __typename\n    ... on BoardPostDeleted {\n      deletedId\n    }\n    ... on BoardPostDeletionPending {\n      goneId: deletedId\n      detail\n    }\n    ... on BoardWriteFailed {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "7d27bc4f7ec5d38ed877eacc4981b2ac";

export default node;
