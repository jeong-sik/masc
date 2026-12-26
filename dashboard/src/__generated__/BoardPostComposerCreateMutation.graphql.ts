/**
 * @generated SignedSource<<700577e41643c082f94c25f686e93f07>>
 * @relayHash aeeb35fb4a1b1584776f42412706e767
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 8e8c52f2510ebd14cdff73100bde37edac73162f5a8162c024a43a1aef2e3076

import { ConcreteRequest } from 'relay-runtime';
export type CreateBoardPostInput = {
  attachmentIds?: ReadonlyArray<string> | null | undefined;
  body: string;
  hearth?: string | null | undefined;
  title: string;
};
export type BoardPostComposerCreateMutation$variables = {
  input: CreateBoardPostInput;
};
export type BoardPostComposerCreateMutation$data = {
  readonly createBoardPost: {
    readonly __typename: "BoardPostCreated";
    readonly post: {
      readonly id: string;
    };
  } | {
    readonly __typename: "BoardPostCreationUnconfirmed";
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
export type BoardPostComposerCreateMutation = {
  response: BoardPostComposerCreateMutation$data;
  variables: BoardPostComposerCreateMutation$variables;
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
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v2 = [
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
    "name": "createBoardPost",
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
          }
        ],
        "type": "BoardPostCreated",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "BoardPostCreationUnconfirmed",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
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
    "name": "BoardPostComposerCreateMutation",
    "selections": (v2/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "BoardPostComposerCreateMutation",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "aeeb35fb4a1b1584776f42412706e767",
    "id": "8e8c52f2510ebd14cdff73100bde37edac73162f5a8162c024a43a1aef2e3076",
    "metadata": {},
    "name": "BoardPostComposerCreateMutation",
    "operationKind": "mutation",
    "text": "mutation BoardPostComposerCreateMutation(\n  $input: CreateBoardPostInput!\n) {\n  createBoardPost(input: $input) {\n    __typename\n    ... on BoardPostCreated {\n      post {\n        id\n      }\n    }\n    ... on BoardPostCreationUnconfirmed {\n      detail\n    }\n    ... on BoardWriteFailed {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "8af7cde9d1ac751fe1e60a531c1a30f7";

export default node;
