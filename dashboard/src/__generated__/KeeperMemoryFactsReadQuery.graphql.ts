/**
 * @generated SignedSource<<9543af5fabdcd4aae5f3b069959bc348>>
 * @relayHash ee737ebe586a216e2d66dd2983c4ce0b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID cd1ac2afecf7e22739d1312805efd9dc259a77f5faf48b5aead07f7e77c20441

import { ConcreteRequest } from 'relay-runtime';
export type KeeperMemoryFactOrigin = "AUTHORED" | "INJECTED" | "%future added value";
export type KeeperMemorySearchHistoryStatus = "ABSENT" | "AVAILABLE" | "PARTIAL" | "UNAVAILABLE" | "%future added value";
export type KeeperMemorySourceInvalidationReason = "SOURCE_CHANGED" | "SOURCE_UNAVAILABLE" | "%future added value";
export type KeeperMemoryFactsReadQuery$variables = {
  keeper: string;
};
export type KeeperMemoryFactsReadQuery$data = {
  readonly keeperMemoryFacts: {
    readonly eventsReadError: string | null | undefined;
    readonly eventsUnreadableLines: number;
    readonly keeper: string;
    readonly ordinary: {
      readonly __typename: "KeeperMemoryOrdinaryAbsent";
      readonly present: boolean;
    } | {
      readonly __typename: "KeeperMemoryOrdinaryPresent";
      readonly facts: ReadonlyArray<{
        readonly basis: {
          readonly __typename: "KeeperMemoryBasisDerived";
          readonly derivations: ReadonlyArray<{
            readonly premiseIds: ReadonlyArray<string>;
            readonly ruleId: string;
          }>;
        } | {
          readonly __typename: "KeeperMemoryBasisObserved";
          readonly kind: string;
        } | {
          readonly __typename: "KeeperMemoryBasisObservedBoard";
          readonly board: {
            readonly commentId: string | null | undefined;
            readonly postId: string;
          };
        } | {
          readonly __typename: "KeeperMemoryBasisPersonal";
          readonly messageIds: ReadonlyArray<string>;
          readonly scope: {
            readonly channelId: string;
            readonly connector: string;
          };
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly category: string;
        readonly claim: string;
        readonly events: {
          readonly retrievedCount: number;
          readonly revisedFrom: ReadonlyArray<string>;
          readonly searchTurns: ReadonlyArray<{
            readonly count: number;
            readonly recordedAt: number;
            readonly turnRef: string;
          }>;
        };
        readonly firstSeen: number;
        readonly lastSeen: number;
        readonly memoryId: string;
        readonly mergedFrom: ReadonlyArray<string>;
        readonly origin: KeeperMemoryFactOrigin;
      }>;
      readonly revision: number;
      readonly snapshotSha256: string;
      readonly supportInvalidations: ReadonlyArray<{
        readonly claim: string;
        readonly memoryId: string;
        readonly missingPremiseIds: ReadonlyArray<string>;
      }>;
      readonly updatedAt: number;
    } | {
      readonly __typename: "KeeperMemoryOrdinaryReadError";
      readonly readError: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly searchHistory: {
      readonly scope: string;
      readonly source: string;
      readonly status: KeeperMemorySearchHistoryStatus;
    };
    readonly sourceBound: {
      readonly __typename: "KeeperMemorySourceBoundAbsent";
      readonly present: boolean;
    } | {
      readonly __typename: "KeeperMemorySourceBoundPresent";
      readonly facts: ReadonlyArray<{
        readonly claim: string;
        readonly firstSeen: number;
        readonly path: string;
        readonly sha256: string;
      }>;
      readonly invalidations: ReadonlyArray<{
        readonly invalidatedAt: number;
        readonly reason: KeeperMemorySourceInvalidationReason;
        readonly sourcePath: string;
      }>;
      readonly revision: number;
      readonly updatedAt: number;
    } | {
      readonly __typename: "KeeperMemorySourceBoundReadError";
      readonly readError: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  };
};
export type KeeperMemoryFactsReadQuery = {
  response: KeeperMemoryFactsReadQuery$data;
  variables: KeeperMemoryFactsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "present",
    "storageKey": null
  }
],
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "readError",
    "storageKey": null
  }
],
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAt",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "memoryId",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "claim",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "firstSeen",
  "storageKey": null
},
v9 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      }
    ],
    "concreteType": "KeeperMemoryFacts",
    "kind": "LinkedField",
    "name": "keeperMemoryFacts",
    "plural": false,
    "selections": [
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "ordinary",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v2/*:: as any*/),
            "type": "KeeperMemoryOrdinaryAbsent",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "KeeperMemoryOrdinaryReadError",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "snapshotSha256",
                "storageKey": null
              },
              (v5/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperMemoryOrdinaryFact",
                "kind": "LinkedField",
                "name": "facts",
                "plural": true,
                "selections": [
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "category",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "origin",
                    "storageKey": null
                  },
                  (v8/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "lastSeen",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "mergedFrom",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "basis",
                    "plural": false,
                    "selections": [
                      (v1/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "kind",
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperMemoryBasisObserved",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "concreteType": "KeeperMemoryBoardRef",
                            "kind": "LinkedField",
                            "name": "board",
                            "plural": false,
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "postId",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "commentId",
                                "storageKey": null
                              }
                            ],
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperMemoryBasisObservedBoard",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "concreteType": "KeeperMemoryPersonalScope",
                            "kind": "LinkedField",
                            "name": "scope",
                            "plural": false,
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "connector",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "channelId",
                                "storageKey": null
                              }
                            ],
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "messageIds",
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperMemoryBasisPersonal",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "concreteType": "KeeperMemoryDerivation",
                            "kind": "LinkedField",
                            "name": "derivations",
                            "plural": true,
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "ruleId",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "premiseIds",
                                "storageKey": null
                              }
                            ],
                            "storageKey": null
                          }
                        ],
                        "type": "KeeperMemoryBasisDerived",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperMemoryFactEvents",
                    "kind": "LinkedField",
                    "name": "events",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "retrievedCount",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "revisedFrom",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "KeeperMemorySearchTurn",
                        "kind": "LinkedField",
                        "name": "searchTurns",
                        "plural": true,
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "turnRef",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "recordedAt",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "count",
                            "storageKey": null
                          }
                        ],
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperMemorySupportInvalidation",
                "kind": "LinkedField",
                "name": "supportInvalidations",
                "plural": true,
                "selections": [
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "missingPremiseIds",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "KeeperMemoryOrdinaryPresent",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "sourceBound",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v2/*:: as any*/),
            "type": "KeeperMemorySourceBoundAbsent",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "KeeperMemorySourceBoundReadError",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperMemorySourceFact",
                "kind": "LinkedField",
                "name": "facts",
                "plural": true,
                "selections": [
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "path",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sha256",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperMemorySourceInvalidation",
                "kind": "LinkedField",
                "name": "invalidations",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sourcePath",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "invalidatedAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "reason",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "KeeperMemorySourceBoundPresent",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperMemorySearchHistory",
        "kind": "LinkedField",
        "name": "searchHistory",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "source",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "scope",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "status",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "eventsUnreadableLines",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "eventsReadError",
        "storageKey": null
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
    "name": "KeeperMemoryFactsReadQuery",
    "selections": (v9/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperMemoryFactsReadQuery",
    "selections": (v9/*:: as any*/)
  },
  "params": {
    "cacheID": "ee737ebe586a216e2d66dd2983c4ce0b",
    "id": "cd1ac2afecf7e22739d1312805efd9dc259a77f5faf48b5aead07f7e77c20441",
    "metadata": {},
    "name": "KeeperMemoryFactsReadQuery",
    "operationKind": "query",
    "text": "query KeeperMemoryFactsReadQuery(\n  $keeper: String!\n) {\n  keeperMemoryFacts(keeper: $keeper) {\n    keeper\n    ordinary {\n      __typename\n      ... on KeeperMemoryOrdinaryAbsent {\n        present\n      }\n      ... on KeeperMemoryOrdinaryReadError {\n        readError\n      }\n      ... on KeeperMemoryOrdinaryPresent {\n        revision\n        snapshotSha256\n        updatedAt\n        facts {\n          memoryId\n          claim\n          category\n          origin\n          firstSeen\n          lastSeen\n          mergedFrom\n          basis {\n            __typename\n            ... on KeeperMemoryBasisObserved {\n              kind\n            }\n            ... on KeeperMemoryBasisObservedBoard {\n              board {\n                postId\n                commentId\n              }\n            }\n            ... on KeeperMemoryBasisPersonal {\n              scope {\n                connector\n                channelId\n              }\n              messageIds\n            }\n            ... on KeeperMemoryBasisDerived {\n              derivations {\n                ruleId\n                premiseIds\n              }\n            }\n          }\n          events {\n            retrievedCount\n            revisedFrom\n            searchTurns {\n              turnRef\n              recordedAt\n              count\n            }\n          }\n        }\n        supportInvalidations {\n          memoryId\n          claim\n          missingPremiseIds\n        }\n      }\n    }\n    sourceBound {\n      __typename\n      ... on KeeperMemorySourceBoundAbsent {\n        present\n      }\n      ... on KeeperMemorySourceBoundReadError {\n        readError\n      }\n      ... on KeeperMemorySourceBoundPresent {\n        revision\n        updatedAt\n        facts {\n          claim\n          firstSeen\n          path\n          sha256\n        }\n        invalidations {\n          sourcePath\n          invalidatedAt\n          reason\n        }\n      }\n    }\n    searchHistory {\n      source\n      scope\n      status\n    }\n    eventsUnreadableLines\n    eventsReadError\n  }\n}\n"
  }
};
})();

(node as any).hash = "24a0cf3024158a266a28055f1092a15f";

export default node;
