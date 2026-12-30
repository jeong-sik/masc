/**
 * @generated SignedSource<<cab691c4248bfaf65aba0bf93b065654>>
 * @relayHash 3854b1318954e133217bab1531e210ff
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ced19dd9f60d364393b293ca303744ea41536c2329078c8893fc04c6ed9c6498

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
    readonly entry?: {
      readonly closed?: {
        readonly summary: string | null | undefined;
      } | null | undefined;
      readonly id: string;
      readonly successor?: {
        readonly postId: string;
      } | null | undefined;
    } | null | undefined;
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
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardPostCloseState",
  "kind": "LinkedField",
  "name": "closed",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "summary",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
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
                  (v4/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v5/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "BoardPost",
                        "kind": "LinkedField",
                        "name": "successor",
                        "plural": false,
                        "selections": [
                          (v6/*:: as any*/)
                        ],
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
                  (v4/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      (v5/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "BoardPost",
                        "kind": "LinkedField",
                        "name": "successor",
                        "plural": false,
                        "selections": [
                          (v6/*:: as any*/),
                          (v4/*:: as any*/)
                        ],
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
    "cacheID": "3854b1318954e133217bab1531e210ff",
    "id": "ced19dd9f60d364393b293ca303744ea41536c2329078c8893fc04c6ed9c6498",
    "metadata": {},
    "name": "BoardPostClosureCloseMutation",
    "operationKind": "mutation",
    "text": "mutation BoardPostClosureCloseMutation(\n  $input: CloseBoardPostInput!\n) {\n  closeBoardPost(input: $input) {\n    __typename\n    ...BoardEntryWrite_result\n    ... on BoardEntryWritten {\n      entry {\n        __typename\n        id\n        ... on BoardPost {\n          closed {\n            summary\n          }\n          successor {\n            postId\n            id\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment BoardEntryWrite_result on BoardEntryWriteResult {\n  __isBoardEntryWriteResult: __typename\n  __typename\n  ... on BoardEntryWritten {\n    __typename\n  }\n  ... on BoardWriteFailed {\n    detail\n  }\n}\n"
  }
};
})();

(node as any).hash = "1668f8b4684f1e55eee7543ade656aee";

export default node;
