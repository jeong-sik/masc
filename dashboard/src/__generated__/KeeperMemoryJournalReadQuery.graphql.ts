/**
 * @generated SignedSource<<070ae178e1ba0c16cefacc653a65bf78>>
 * @relayHash 0b547148509123253e1d26bf8f2b272a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID fedbd69a38de8e16103b7190f0c917af7b814ba8e69a681582ca2a18bc007a16

import { ConcreteRequest } from 'relay-runtime';
export type KeeperMemoryActivityKind = "ABSORBED" | "CREATED" | "INVALIDATED" | "RELATION_UNAVAILABLE" | "REMOVED" | "REOBSERVED" | "RETRACTED" | "REVISED" | "%future added value";
export type KeeperMemorySourceKind = "EXPLICIT_RETRACT" | "EXPLICIT_WRITE" | "LIBRARIAN" | "%future added value";
export type KeeperMemoryJournalReadQuery$variables = {
  includeActivity?: boolean | null | undefined;
  keeper: string;
  limit?: number | null | undefined;
};
export type KeeperMemoryJournalReadQuery$data = {
  readonly keeperMemoryJournal: {
    readonly __typename: "KeeperMemoryJournalReadError";
    readonly keeper: string;
    readonly readError: string;
  } | {
    readonly __typename: "KeeperMemoryJournalSnapshot";
    readonly activity: {
      readonly events: ReadonlyArray<{
        readonly after: ReadonlyArray<{
          readonly claim: string | null | undefined;
          readonly memoryId: string;
        }>;
        readonly before: ReadonlyArray<{
          readonly claim: string | null | undefined;
          readonly memoryId: string;
        }>;
        readonly identity: string;
        readonly kind: KeeperMemoryActivityKind;
        readonly reason: string | null | undefined;
        readonly recordedAt: number;
        readonly revision: number;
      }>;
      readonly notes: ReadonlyArray<string>;
    } | null | undefined;
    readonly entries: ReadonlyArray<{
      readonly __typename: "KeeperMemoryJournalCommittedEntry";
      readonly change: {
        readonly added: ReadonlyArray<{
          readonly category: string;
          readonly memoryId: string;
        }>;
        readonly invalidated: ReadonlyArray<{
          readonly missingPremiseIds: ReadonlyArray<string>;
        }>;
        readonly removed: ReadonlyArray<{
          readonly category: string;
          readonly memoryId: string;
        }>;
        readonly retained: number | null | undefined;
      };
      readonly recordedAt: number;
      readonly revision: number;
      readonly source: {
        readonly kind: KeeperMemorySourceKind;
      };
      readonly structuralId: string;
    } | {
      readonly __typename: "KeeperMemoryJournalUndecodableEntry";
      readonly error: string;
      readonly structuralId: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
    readonly keeper: string;
    readonly returned: number;
    readonly undecodableLines: number;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type KeeperMemoryJournalReadQuery = {
  response: KeeperMemoryJournalReadQuery$data;
  variables: KeeperMemoryJournalReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "includeActivity"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "structuralId",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "memoryId",
  "storageKey": null
},
v10 = [
  (v9/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "category",
    "storageKey": null
  }
],
v11 = [
  (v9/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "claim",
    "storageKey": null
  }
],
v12 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "includeActivity",
        "variableName": "includeActivity"
      },
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "keeperMemoryJournal",
    "plural": false,
    "selections": [
      (v3/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": [
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "readError",
            "storageKey": null
          }
        ],
        "type": "KeeperMemoryJournalReadError",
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
            "name": "returned",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "undecodableLines",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "entries",
            "plural": true,
            "selections": [
              (v3/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperMemoryUpdateSource",
                    "kind": "LinkedField",
                    "name": "source",
                    "plural": false,
                    "selections": [
                      (v8/*:: as any*/)
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperMemoryJournalChange",
                    "kind": "LinkedField",
                    "name": "change",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "KeeperMemorySnapshotFact",
                        "kind": "LinkedField",
                        "name": "added",
                        "plural": true,
                        "selections": (v10/*:: as any*/),
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "KeeperMemorySnapshotFact",
                        "kind": "LinkedField",
                        "name": "removed",
                        "plural": true,
                        "selections": (v10/*:: as any*/),
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "retained",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "KeeperMemoryJournalInvalidation",
                        "kind": "LinkedField",
                        "name": "invalidated",
                        "plural": true,
                        "selections": [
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
                    "storageKey": null
                  }
                ],
                "type": "KeeperMemoryJournalCommittedEntry",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "error",
                    "storageKey": null
                  }
                ],
                "type": "KeeperMemoryJournalUndecodableEntry",
                "abstractKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperMemoryActivity",
            "kind": "LinkedField",
            "name": "activity",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperMemoryActivityEvent",
                "kind": "LinkedField",
                "name": "events",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "identity",
                    "storageKey": null
                  },
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperMemoryActivityFact",
                    "kind": "LinkedField",
                    "name": "before",
                    "plural": true,
                    "selections": (v11/*:: as any*/),
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperMemoryActivityFact",
                    "kind": "LinkedField",
                    "name": "after",
                    "plural": true,
                    "selections": (v11/*:: as any*/),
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
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "notes",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "KeeperMemoryJournalSnapshot",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperMemoryJournalReadQuery",
    "selections": (v12/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperMemoryJournalReadQuery",
    "selections": (v12/*:: as any*/)
  },
  "params": {
    "cacheID": "0b547148509123253e1d26bf8f2b272a",
    "id": "fedbd69a38de8e16103b7190f0c917af7b814ba8e69a681582ca2a18bc007a16",
    "metadata": {},
    "name": "KeeperMemoryJournalReadQuery",
    "operationKind": "query",
    "text": "query KeeperMemoryJournalReadQuery(\n  $keeper: String!\n  $limit: Int\n  $includeActivity: Boolean\n) {\n  keeperMemoryJournal(keeper: $keeper, limit: $limit, includeActivity: $includeActivity) {\n    __typename\n    ... on KeeperMemoryJournalReadError {\n      keeper\n      readError\n    }\n    ... on KeeperMemoryJournalSnapshot {\n      keeper\n      returned\n      undecodableLines\n      entries {\n        __typename\n        ... on KeeperMemoryJournalCommittedEntry {\n          structuralId\n          recordedAt\n          revision\n          source {\n            kind\n          }\n          change {\n            added {\n              memoryId\n              category\n            }\n            removed {\n              memoryId\n              category\n            }\n            retained\n            invalidated {\n              missingPremiseIds\n            }\n          }\n        }\n        ... on KeeperMemoryJournalUndecodableEntry {\n          structuralId\n          error\n        }\n      }\n      activity {\n        events {\n          identity\n          recordedAt\n          revision\n          kind\n          before {\n            memoryId\n            claim\n          }\n          after {\n            memoryId\n            claim\n          }\n          reason\n        }\n        notes\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "342177818cdc116cd27e79aa0ab5d379";

export default node;
