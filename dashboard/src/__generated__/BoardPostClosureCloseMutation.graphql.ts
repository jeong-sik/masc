/**
 * @generated SignedSource<<7f61a6f8ec1f91bd871409157986785d>>
 * @relayHash a43b8204e81ee22e40ca76d06e309e5f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1ed53c7d53e3dfc4e1f333e322bc51c593841dd9843d8ac801af0440507bc352

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type CloseBoardPostInput = {
  expectedAuthorRevision: string;
  postId: string;
  successorPostId?: string | null | undefined;
  summary: string;
};
export type BoardPostClosureCloseMutation$variables = {
  input: CloseBoardPostInput;
};
export type BoardPostClosureCloseMutation$data = {
  readonly closeBoardPost: {
    readonly " $fragmentSpreads": FragmentRefs<"BoardEntryWrite_result">;
  };
};
export type BoardPostClosureCloseMutation = {
  response: BoardPostClosureCloseMutation$data;
  variables: BoardPostClosureCloseMutation$variables;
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
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardPostClosureCloseMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "closeBoardPost",
        "plural": false,
        "selections": [
          {
            "kind": "InlineDataFragmentSpread",
            "name": "BoardEntryWrite_result",
            "selections": [
              (v2/*:: as any*/),
              (v3/*:: as any*/)
            ],
            "args": null,
            "argumentDefinitions": []
          }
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
    "name": "BoardPostClosureCloseMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "closeBoardPost",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "TypeDiscriminator",
            "abstractKey": "__isBoardEntryWriteResult"
          },
          (v3/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "a43b8204e81ee22e40ca76d06e309e5f",
    "id": "1ed53c7d53e3dfc4e1f333e322bc51c593841dd9843d8ac801af0440507bc352",
    "metadata": {},
    "name": "BoardPostClosureCloseMutation",
    "operationKind": "mutation",
    "text": "mutation BoardPostClosureCloseMutation(\n  $input: CloseBoardPostInput!\n) {\n  closeBoardPost(input: $input) {\n    __typename\n    ...BoardEntryWrite_result\n  }\n}\n\nfragment BoardEntryWrite_result on BoardEntryWriteResult {\n  __isBoardEntryWriteResult: __typename\n  __typename\n  ... on BoardEntryWritten {\n    __typename\n  }\n  ... on BoardWriteFailed {\n    detail\n  }\n}\n"
  }
};
})();

(node as any).hash = "273b8d4fa2fa0431ac559e7a2629e2f6";

export default node;
