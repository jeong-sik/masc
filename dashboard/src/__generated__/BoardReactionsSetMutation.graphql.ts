/**
 * @generated SignedSource<<860bd6a74d2d86684808392bd46f1bc7>>
 * @relayHash c8e75142e1224e2143939ed0d93290af
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 60a70b872f1d72098c57030486c3b6b6b0019b0a6379457a2539a3cf10ce9171

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type SetBoardReactionInput = {
  active: boolean;
  emoji: string;
  targetId: string;
};
export type BoardReactionsSetMutation$variables = {
  input: SetBoardReactionInput;
};
export type BoardReactionsSetMutation$data = {
  readonly setBoardReaction: {
    readonly entry?: {
      readonly " $fragmentSpreads": FragmentRefs<"BoardReactions_entry">;
    } | null | undefined;
    readonly " $fragmentSpreads": FragmentRefs<"BoardEntryWrite_result">;
  };
};
export type BoardReactionsSetMutation$rawResponse = {
  readonly setBoardReaction: {
    readonly __typename: "BoardEntryWritten";
    readonly __isBoardEntryWriteResult: "BoardEntryWritten";
    readonly entry: {
      readonly __typename: string;
      readonly __isBoardEntry: string;
      readonly id: string;
      readonly reactions: ReadonlyArray<{
        readonly count: number;
        readonly emoji: string;
        readonly reacted: boolean;
      }> | null | undefined;
      readonly supportedReactionEmojis: ReadonlyArray<string>;
    } | null | undefined;
  } | {
    readonly __typename: "BoardWriteFailed";
    readonly __isBoardEntryWriteResult: "BoardWriteFailed";
    readonly detail: string;
  } | {
    readonly __typename: string;
    readonly __isBoardEntryWriteResult: string;
  };
};
export type BoardReactionsSetMutation = {
  rawResponse: BoardReactionsSetMutation$rawResponse;
  response: BoardReactionsSetMutation$data;
  variables: BoardReactionsSetMutation$variables;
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
    "name": "BoardReactionsSetMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "setBoardReaction",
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
    "name": "BoardReactionsSetMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "setBoardReaction",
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
    "cacheID": "c8e75142e1224e2143939ed0d93290af",
    "id": "60a70b872f1d72098c57030486c3b6b6b0019b0a6379457a2539a3cf10ce9171",
    "metadata": {},
    "name": "BoardReactionsSetMutation",
    "operationKind": "mutation",
    "text": "mutation BoardReactionsSetMutation(\n  $input: SetBoardReactionInput!\n) {\n  setBoardReaction(input: $input) {\n    __typename\n    ...BoardEntryWrite_result\n    ... on BoardEntryWritten {\n      entry {\n        __typename\n        ...BoardReactions_entry\n        id\n      }\n    }\n  }\n}\n\nfragment BoardEntryWrite_result on BoardEntryWriteResult {\n  __isBoardEntryWriteResult: __typename\n  __typename\n  ... on BoardEntryWritten {\n    __typename\n  }\n  ... on BoardWriteFailed {\n    detail\n  }\n}\n\nfragment BoardReactions_entry on BoardEntry {\n  __isBoardEntry: __typename\n  __typename\n  id\n  reactions {\n    emoji\n    count\n    reacted\n  }\n  supportedReactionEmojis\n}\n"
  }
};
})();

(node as any).hash = "2aadf8b6580bab815b700c801ed08b8d";

export default node;
