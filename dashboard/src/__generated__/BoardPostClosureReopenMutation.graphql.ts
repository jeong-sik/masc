/**
 * @generated SignedSource<<55cc720cd6600914c77603c72941275e>>
 * @relayHash f4e3bbf20bd37102a6492e3b324ebef2
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d4b58cdd5c09578369a1f3bb33ec7b05c881567f6cee1da2a4e4f89bffe7bf62

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ReopenBoardPostInput = {
  expectedAuthorRevision: string;
  postId: string;
};
export type BoardPostClosureReopenMutation$variables = {
  input: ReopenBoardPostInput;
};
export type BoardPostClosureReopenMutation$data = {
  readonly reopenBoardPost: {
    readonly " $fragmentSpreads": FragmentRefs<"BoardEntryWrite_result">;
  };
};
export type BoardPostClosureReopenMutation = {
  response: BoardPostClosureReopenMutation$data;
  variables: BoardPostClosureReopenMutation$variables;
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
    "name": "BoardPostClosureReopenMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "reopenBoardPost",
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
    "name": "BoardPostClosureReopenMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "reopenBoardPost",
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
    "cacheID": "f4e3bbf20bd37102a6492e3b324ebef2",
    "id": "d4b58cdd5c09578369a1f3bb33ec7b05c881567f6cee1da2a4e4f89bffe7bf62",
    "metadata": {},
    "name": "BoardPostClosureReopenMutation",
    "operationKind": "mutation",
    "text": "mutation BoardPostClosureReopenMutation(\n  $input: ReopenBoardPostInput!\n) {\n  reopenBoardPost(input: $input) {\n    __typename\n    ...BoardEntryWrite_result\n  }\n}\n\nfragment BoardEntryWrite_result on BoardEntryWriteResult {\n  __isBoardEntryWriteResult: __typename\n  __typename\n  ... on BoardEntryWritten {\n    __typename\n  }\n  ... on BoardWriteFailed {\n    detail\n  }\n}\n"
  }
};
})();

(node as any).hash = "48bb3ff347ea6725c104efeb7f26fad4";

export default node;
