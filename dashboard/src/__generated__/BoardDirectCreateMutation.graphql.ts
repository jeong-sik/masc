/**
 * @generated SignedSource<<afeeeeb052aaa801e37359d1a567be25>>
 * @relayHash b276e6eaa73320075c1c42c2926d4846
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID fbddf07353cc97672ac96c85a1ee83b9c25222a96e695f59745a855c02c91aaf

import { ConcreteRequest } from 'relay-runtime';
export type BoardDirectSubmissionMode = "PUBLISH" | "RECOVER" | "%future added value";
export type CreateDirectBoardPostInput = {
  body: string;
  confirmedTargets: ReadonlyArray<string>;
  hearth?: string | null | undefined;
  submission?: BoardDirectSubmissionInput | null | undefined;
  title: string;
};
export type BoardDirectSubmissionInput = {
  id: string;
  mode: BoardDirectSubmissionMode;
};
export type BoardDirectCreateMutation$variables = {
  input: CreateDirectBoardPostInput;
};
export type BoardDirectCreateMutation$data = {
  readonly createDirectBoardPost: {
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
export type BoardDirectCreateMutation = {
  response: BoardDirectCreateMutation$data;
  variables: BoardDirectCreateMutation$variables;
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
    "name": "createDirectBoardPost",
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
    "name": "BoardDirectCreateMutation",
    "selections": (v2/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "BoardDirectCreateMutation",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "b276e6eaa73320075c1c42c2926d4846",
    "id": "fbddf07353cc97672ac96c85a1ee83b9c25222a96e695f59745a855c02c91aaf",
    "metadata": {},
    "name": "BoardDirectCreateMutation",
    "operationKind": "mutation",
    "text": "mutation BoardDirectCreateMutation(\n  $input: CreateDirectBoardPostInput!\n) {\n  createDirectBoardPost(input: $input) {\n    __typename\n    ... on BoardPostCreated {\n      post {\n        id\n      }\n    }\n    ... on BoardPostCreationUnconfirmed {\n      detail\n    }\n    ... on BoardWriteFailed {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "39502b14e14f8d2b7d65ad8855399289";

export default node;
