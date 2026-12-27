/**
 * @generated SignedSource<<f7e8b62b2c224a0bde6668f336dd73e6>>
 * @relayHash 5761001036db03c4958a6db6cbf2841d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 69f0cb4b249dabedbaecd2a544f9c795701e43c726ad0e061779fe23af84d025

import { ConcreteRequest } from 'relay-runtime';
export type EditBoardPostInput = {
  body: string;
  expectedAuthorRevision: string;
  postId: string;
  title: string;
};
export type BoardPostEditMutation$variables = {
  input: EditBoardPostInput;
};
export type BoardPostEditMutation$data = {
  readonly editBoardPost: {
    readonly __typename: "BoardPostEdited";
    readonly post: {
      readonly id: string;
    };
    readonly unresolvedRecipients: ReadonlyArray<string>;
  } | {
    readonly __typename: "BoardWriteFailed";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardPostEditMutation = {
  response: BoardPostEditMutation$data;
  variables: BoardPostEditMutation$variables;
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
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "input",
        "variableName": "input"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "editBoardPost",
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
            "concreteType": "BoardPost",
            "kind": "LinkedField",
            "name": "post",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unresolvedRecipients",
            "storageKey": null
          }
        ],
        "type": "BoardPostEdited",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "detail",
            "storageKey": null
          }
        ],
        "type": "BoardWriteFailed",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardPostEditMutation",
    "selections": (v1/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "BoardPostEditMutation",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "5761001036db03c4958a6db6cbf2841d",
    "id": "69f0cb4b249dabedbaecd2a544f9c795701e43c726ad0e061779fe23af84d025",
    "metadata": {},
    "name": "BoardPostEditMutation",
    "operationKind": "mutation",
    "text": "mutation BoardPostEditMutation(\n  $input: EditBoardPostInput!\n) {\n  editBoardPost(input: $input) {\n    __typename\n    ... on BoardPostEdited {\n      post {\n        id\n      }\n      unresolvedRecipients\n    }\n    ... on BoardWriteFailed {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "bb1c396287ed1af6ff57750583a2be00";

export default node;
