/**
 * @generated SignedSource<<ae7049c2521f356d735b6df10aed2b24>>
 * @relayHash 1b7ce589f589c6e52cad576fa71a5fba
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 488c0f22f77612c8a91aca6d7d25cc43bd5a43ccdf6a6241990cbf8836f87988

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ToggleBoardReactionInput = {
  emoji: string;
  targetId: string;
};
export type BoardReactionsToggleMutation$variables = {
  input: ToggleBoardReactionInput;
};
export type BoardReactionsToggleMutation$data = {
  readonly toggleBoardReaction: {
    readonly entry?: {
      readonly " $fragmentSpreads": FragmentRefs<"BoardReactions_entry">;
    } | null | undefined;
    readonly " $fragmentSpreads": FragmentRefs<"BoardEntryWrite_result">;
  };
};
export type BoardReactionsToggleMutation = {
  response: BoardReactionsToggleMutation$data;
  variables: BoardReactionsToggleMutation$variables;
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
    "name": "BoardReactionsToggleMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "toggleBoardReaction",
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
                    "args": null,
                    "kind": "FragmentSpread",
                    "name": "BoardReactions_entry"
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
    "name": "BoardReactionsToggleMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "toggleBoardReaction",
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
                    "kind": "TypeDiscriminator",
                    "abstractKey": "__isBoardEntry"
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "BoardReactionSummary",
                    "kind": "LinkedField",
                    "name": "reactions",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "emoji",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "count",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "reacted",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "supportedReactionEmojis",
                    "storageKey": null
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
    "cacheID": "1b7ce589f589c6e52cad576fa71a5fba",
    "id": "488c0f22f77612c8a91aca6d7d25cc43bd5a43ccdf6a6241990cbf8836f87988",
    "metadata": {},
    "name": "BoardReactionsToggleMutation",
    "operationKind": "mutation",
    "text": "mutation BoardReactionsToggleMutation(\n  $input: ToggleBoardReactionInput!\n) {\n  toggleBoardReaction(input: $input) {\n    __typename\n    ...BoardEntryWrite_result\n    ... on BoardEntryWritten {\n      entry {\n        __typename\n        ...BoardReactions_entry\n        id\n      }\n    }\n  }\n}\n\nfragment BoardEntryWrite_result on BoardEntryWriteResult {\n  __isBoardEntryWriteResult: __typename\n  __typename\n  ... on BoardEntryWritten {\n    __typename\n  }\n  ... on BoardWriteFailed {\n    detail\n  }\n}\n\nfragment BoardReactions_entry on BoardEntry {\n  __isBoardEntry: __typename\n  id\n  reactions {\n    emoji\n    count\n    reacted\n  }\n  supportedReactionEmojis\n}\n"
  }
};
})();

(node as any).hash = "d6cf1bdb545f05a5ac477b5c5f40045b";

export default node;
