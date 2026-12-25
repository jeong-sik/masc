/**
 * @generated SignedSource<<40580e33aedc2916f6d3cd99b7656146>>
 * @relayHash a7b60b2b3d78a216645047a4f8c236ed
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID bacb4c8bb37105c9d52b11fff8bc9e678bda67e4e1c5d8b9ffd2a21a24702d46

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type SetBoardPostPinnedInput = {
  pinned: boolean;
  postId: string;
};
export type BoardPostModerationPinMutation$variables = {
  input: SetBoardPostPinnedInput;
};
export type BoardPostModerationPinMutation$data = {
  readonly setBoardPostPinned: {
    readonly entry?: {
      readonly BoardPostModeration_post: {
        readonly " $fragmentSpreads": FragmentRefs<"BoardPostModeration_post">;
      } | null | undefined;
    } | null | undefined;
    readonly " $fragmentSpreads": FragmentRefs<"BoardEntryWrite_result">;
  };
};
export type BoardPostModerationPinMutation = {
  response: BoardPostModerationPinMutation$data;
  variables: BoardPostModerationPinMutation$variables;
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
    "name": "BoardPostModerationPinMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "setBoardPostPinned",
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
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "entry",
                "plural": false,
                "selections": [
                  {
                    "fragment": {
                      "kind": "InlineFragment",
                      "selections": [
                        {
                          "args": null,
                          "kind": "FragmentSpread",
                          "name": "BoardPostModeration_post"
                        }
                      ],
                      "type": "BoardPost",
                      "abstractKey": null
                    },
                    "kind": "AliasedInlineFragmentSpread",
                    "name": "BoardPostModeration_post"
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "BoardEntryWritten",
            "abstractKey": null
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
    "name": "BoardPostModerationPinMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "setBoardPostPinned",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "TypeDiscriminator",
            "abstractKey": "__isBoardEntryWriteResult"
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "entry",
                "plural": false,
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "pinned",
                        "storageKey": null
                      }
                    ],
                    "type": "BoardPost",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "BoardEntryWritten",
            "abstractKey": null
          },
          (v3/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "a7b60b2b3d78a216645047a4f8c236ed",
    "id": "bacb4c8bb37105c9d52b11fff8bc9e678bda67e4e1c5d8b9ffd2a21a24702d46",
    "metadata": {},
    "name": "BoardPostModerationPinMutation",
    "operationKind": "mutation",
    "text": "mutation BoardPostModerationPinMutation(\n  $input: SetBoardPostPinnedInput!\n) {\n  setBoardPostPinned(input: $input) {\n    __typename\n    ...BoardEntryWrite_result\n    ... on BoardEntryWritten {\n      entry {\n        __typename\n        ...BoardPostModeration_post\n        id\n      }\n    }\n  }\n}\n\nfragment BoardEntryWrite_result on BoardEntryWriteResult {\n  __isBoardEntryWriteResult: __typename\n  __typename\n  ... on BoardEntryWritten {\n    __typename\n  }\n  ... on BoardWriteFailed {\n    detail\n  }\n}\n\nfragment BoardPostModeration_post on BoardPost {\n  id\n  pinned\n}\n"
  }
};
})();

(node as any).hash = "02db9675d0ae445869dc2db1b9196b8a";

export default node;
