/**
 * @generated SignedSource<<a08b85eac820947ab786c9d9c4578a70>>
 * @relayHash 5cfa644e097888024d28782a72f27260
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2d31946df0eb8e33b22bf59dd363b1418ba16f070a6e822e7ddaaed2b52f5d17

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardCurrentVote = "DOWN" | "NONE" | "UP" | "%future added value";
export type BoardVoteDirection = "DOWN" | "UP" | "%future added value";
export type CastBoardVoteInput = {
  direction: BoardVoteDirection;
  targetId: string;
};
export type BoardVotesCastMutation$variables = {
  input: CastBoardVoteInput;
};
export type BoardVotesCastMutation$data = {
  readonly castBoardVote: {
    readonly entry?: {
      readonly " $fragmentSpreads": FragmentRefs<"BoardVotes_entry">;
    } | null | undefined;
    readonly " $fragmentSpreads": FragmentRefs<"BoardEntryWrite_result">;
  };
};
export type BoardVotesCastMutation$rawResponse = {
  readonly castBoardVote: {
    readonly __typename: "BoardEntryWritten";
    readonly __isBoardEntryWriteResult: "BoardEntryWritten";
    readonly entry: {
      readonly __typename: string;
      readonly __isBoardEntry: string;
      readonly currentVote: BoardCurrentVote | null | undefined;
      readonly id: string;
      readonly votes: number;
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
export type BoardVotesCastMutation = {
  rawResponse: BoardVotesCastMutation$rawResponse;
  response: BoardVotesCastMutation$data;
  variables: BoardVotesCastMutation$variables;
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
    "name": "BoardVotesCastMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "castBoardVote",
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
                    "name": "BoardVotes_entry"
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
    "name": "BoardVotesCastMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "castBoardVote",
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
                    "kind": "ScalarField",
                    "name": "votes",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "currentVote",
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
    "cacheID": "5cfa644e097888024d28782a72f27260",
    "id": "2d31946df0eb8e33b22bf59dd363b1418ba16f070a6e822e7ddaaed2b52f5d17",
    "metadata": {},
    "name": "BoardVotesCastMutation",
    "operationKind": "mutation",
    "text": "mutation BoardVotesCastMutation(\n  $input: CastBoardVoteInput!\n) {\n  castBoardVote(input: $input) {\n    __typename\n    ...BoardEntryWrite_result\n    ... on BoardEntryWritten {\n      entry {\n        __typename\n        ...BoardVotes_entry\n        id\n      }\n    }\n  }\n}\n\nfragment BoardEntryWrite_result on BoardEntryWriteResult {\n  __isBoardEntryWriteResult: __typename\n  __typename\n  ... on BoardEntryWritten {\n    __typename\n  }\n  ... on BoardWriteFailed {\n    detail\n  }\n}\n\nfragment BoardVotes_entry on BoardEntry {\n  __isBoardEntry: __typename\n  __typename\n  id\n  votes\n  currentVote\n}\n"
  }
};
})();

(node as any).hash = "c367d9b5fb11f9d4a72de832b3849ec0";

export default node;
