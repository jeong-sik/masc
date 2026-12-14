/**
 * @generated SignedSource<<5e557b523d1e13fe79f6c73cbce23da9>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PulseDataKeeperAsksQuery$variables = Record<PropertyKey, never>;
export type PulseDataKeeperAsksQuery$data = {
  readonly keeperAsks: {
    readonly __typename: "KeeperAsksList";
    readonly asks: ReadonlyArray<{
      readonly askId: string;
      readonly askedAt: number;
      readonly keeper: string;
      readonly questions: ReadonlyArray<{
        readonly prompt: string;
      }>;
      readonly resolution: {
        readonly __typename: "KeeperAskAnswered";
        readonly answeredAt: number;
      } | {
        readonly __typename: "KeeperAskOpen";
        readonly open: boolean;
      } | {
        readonly __typename: "KeeperAskWithdrawn";
        readonly withdrawnAt: number;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
  } | {
    readonly __typename: "KeeperAsksNotFound";
    readonly detail: string;
    readonly keeperName: string;
  } | {
    readonly __typename: "KeeperAsksUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PulseDataKeeperAsksQuery = {
  response: PulseDataKeeperAsksQuery$data;
  variables: PulseDataKeeperAsksQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "includeResolved",
        "value": false
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "keeperAsks",
    "plural": false,
    "selections": [
      (v0/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperAsk",
            "kind": "LinkedField",
            "name": "asks",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "askId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "keeper",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "askedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperAskQuestion",
                "kind": "LinkedField",
                "name": "questions",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "prompt",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "resolution",
                "plural": false,
                "selections": [
                  (v0/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "open",
                        "storageKey": null
                      }
                    ],
                    "type": "KeeperAskOpen",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "answeredAt",
                        "storageKey": null
                      }
                    ],
                    "type": "KeeperAskAnswered",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "withdrawnAt",
                        "storageKey": null
                      }
                    ],
                    "type": "KeeperAskWithdrawn",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "KeeperAsksList",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeperName",
            "storageKey": null
          },
          (v1/*:: as any*/)
        ],
        "type": "KeeperAsksNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/)
        ],
        "type": "KeeperAsksUnavailable",
        "abstractKey": null
      }
    ],
    "storageKey": "keeperAsks(includeResolved:false)"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PulseDataKeeperAsksQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PulseDataKeeperAsksQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "ee08b3651d93ae8455240ee0df377b6e",
    "id": null,
    "metadata": {},
    "name": "PulseDataKeeperAsksQuery",
    "operationKind": "query",
    "text": "query PulseDataKeeperAsksQuery {\n  keeperAsks(includeResolved: false) {\n    __typename\n    ... on KeeperAsksList {\n      asks {\n        askId\n        keeper\n        askedAt\n        questions {\n          prompt\n        }\n        resolution {\n          __typename\n          ... on KeeperAskOpen {\n            open\n          }\n          ... on KeeperAskAnswered {\n            answeredAt\n          }\n          ... on KeeperAskWithdrawn {\n            withdrawnAt\n          }\n        }\n      }\n    }\n    ... on KeeperAsksNotFound {\n      keeperName\n      detail\n    }\n    ... on KeeperAsksUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "a882baf9f830f407af031bd19a5aa0b9";

export default node;
