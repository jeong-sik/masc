/**
 * @generated SignedSource<<fa37134dc2d3e6ec7e93ee381cfe3a8d>>
 * @relayHash 20ed125cb7724359042582d8e7f401d0
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a7278ccb73081c88b0fe2500db3cc96d108db5a0b10e14f3d4bdb855521f5b1c

import { ConcreteRequest } from 'relay-runtime';
export type BoardSubBoardAccess = "MEMBERS_ONLY" | "OPEN" | "OWNER_ONLY" | "%future added value";
export type CreateBoardSubBoardInput = {
  access: BoardSubBoardAccess;
  description?: string | null | undefined;
  members: ReadonlyArray<string>;
  name: string;
  slug: string;
};
export type BoardSubBoardCreateMutation$variables = {
  input: CreateBoardSubBoardInput;
};
export type BoardSubBoardCreateMutation$data = {
  readonly createBoardSubBoard: {
    readonly __typename: "BoardSubBoard";
    readonly id: string;
    readonly name: string;
    readonly slug: string;
  } | {
    readonly __typename: "BoardSubBoardCreationUnconfirmed";
    readonly detail: string;
  } | {
    readonly __typename: "BoardWriteFailed";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardSubBoardCreateMutation = {
  response: BoardSubBoardCreateMutation$data;
  variables: BoardSubBoardCreateMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "input"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "input",
    "variableName": "input"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v4 = {
  "kind": "InlineFragment",
  "selections": [
    (v3/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "slug",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "name",
      "storageKey": null
    }
  ],
  "type": "BoardSubBoard",
  "abstractKey": null
},
v5 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v6 = {
  "kind": "InlineFragment",
  "selections": (v5/*:: as any*/),
  "type": "BoardSubBoardCreationUnconfirmed",
  "abstractKey": null
},
v7 = {
  "kind": "InlineFragment",
  "selections": (v5/*:: as any*/),
  "type": "BoardWriteFailed",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardSubBoardCreateMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "createBoardSubBoard",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v4/*:: as any*/),
          (v6/*:: as any*/),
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "BoardSubBoardCreateMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "createBoardSubBoard",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v4/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/)
            ],
            "type": "Node",
            "abstractKey": "__isNode"
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "20ed125cb7724359042582d8e7f401d0",
    "id": "a7278ccb73081c88b0fe2500db3cc96d108db5a0b10e14f3d4bdb855521f5b1c",
    "metadata": {},
    "name": "BoardSubBoardCreateMutation",
    "operationKind": "mutation",
    "text": "mutation BoardSubBoardCreateMutation(\n  $input: CreateBoardSubBoardInput!\n) {\n  createBoardSubBoard(input: $input) {\n    __typename\n    ... on BoardSubBoard {\n      id\n      slug\n      name\n    }\n    ... on BoardSubBoardCreationUnconfirmed {\n      detail\n    }\n    ... on BoardWriteFailed {\n      detail\n    }\n    ... on Node {\n      __isNode: __typename\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "b1a286db2b622e085d76d7de5cde3785";

export default node;
