/**
 * @generated SignedSource<<b3ecbc1787c2a343a28479a033988405>>
 * @relayHash 3d78c7621545fe41e3a5a1a3d2212c09
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID fe7a7589a82e32e195feaac72c8f9bf4c57c6843cb5e29b2a39c77cc556a5d45

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayUndeliveredReason = "ADDON_AMBIGUOUS" | "ADDON_NOT_LIVE" | "GATE_SHUT" | "GATE_UNREAD" | "GOAL_LINKS_UNREAD" | "GROUP_MEMBERS_UNREAD" | "KEEPER_ABSENT" | "KEEPER_OWNER_UNREAD" | "NO_GROUP_MEMBER" | "NO_POINTER" | "OPERATOR_PATCH_REQUIRED" | "OWNER_MISMATCH" | "PATCH_OWNER_INACTIVE" | "QUORUM_SHORT" | "RECEIVER_REFUSED" | "SELF_RUNNING_LOOP" | "WRITER_FILTERED" | "%future added value";
export type ConnectorPatchActivityQuery$variables = Record<PropertyKey, never>;
export type ConnectorPatchActivityQuery$data = {
  readonly patchbay: {
    readonly passageRecord: {
      readonly oldestAt: number | null | undefined;
      readonly readError: string | null | undefined;
      readonly unreadQueues: ReadonlyArray<string>;
      readonly unreadableLineCount: number | null | undefined;
    };
    readonly patches: ReadonlyArray<{
      readonly cables: ReadonlyArray<{
        readonly fromJack: string;
        readonly id: string;
        readonly lastFiredAt: number | null | undefined;
        readonly passage: {
          readonly undelivered: ReadonlyArray<{
            readonly count: number;
            readonly lastAt: number;
            readonly reason: PatchbayUndeliveredReason;
          }>;
          readonly waiting: {
            readonly oldestAt: number | null | undefined;
            readonly rowCount: number;
          } | null | undefined;
        } | null | undefined;
        readonly toJack: string;
      }>;
      readonly id: string;
      readonly name: string;
      readonly revision: string;
    }>;
    readonly refusedPatches: ReadonlyArray<{
      readonly idOrFile: string;
    }>;
  };
};
export type ConnectorPatchActivityQuery = {
  response: ConnectorPatchActivityQuery$data;
  variables: ConnectorPatchActivityQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "oldestAt",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbaySnapshot",
    "kind": "LinkedField",
    "name": "patchbay",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayRefusedFile",
        "kind": "LinkedField",
        "name": "refusedPatches",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "idOrFile",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayPassageRecord",
        "kind": "LinkedField",
        "name": "passageRecord",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "readError",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadQueues",
            "storageKey": null
          },
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadableLineCount",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayPatch",
        "kind": "LinkedField",
        "name": "patches",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "name",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCable",
            "kind": "LinkedField",
            "name": "cables",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "fromJack",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "toJack",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastFiredAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayCablePassage",
                "kind": "LinkedField",
                "name": "passage",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PatchbayUndelivered",
                    "kind": "LinkedField",
                    "name": "undelivered",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "reason",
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
                        "name": "lastAt",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PatchbayCableWaiting",
                    "kind": "LinkedField",
                    "name": "waiting",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "rowCount",
                        "storageKey": null
                      },
                      (v0/*:: as any*/)
                    ],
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
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ConnectorPatchActivityQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ConnectorPatchActivityQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "3d78c7621545fe41e3a5a1a3d2212c09",
    "id": "fe7a7589a82e32e195feaac72c8f9bf4c57c6843cb5e29b2a39c77cc556a5d45",
    "metadata": {},
    "name": "ConnectorPatchActivityQuery",
    "operationKind": "query",
    "text": "query ConnectorPatchActivityQuery {\n  patchbay {\n    refusedPatches {\n      idOrFile\n    }\n    passageRecord {\n      readError\n      unreadQueues\n      oldestAt\n      unreadableLineCount\n    }\n    patches {\n      id\n      name\n      revision\n      cables {\n        id\n        fromJack\n        toJack\n        lastFiredAt\n        passage {\n          undelivered {\n            reason\n            count\n            lastAt\n          }\n          waiting {\n            rowCount\n            oldestAt\n          }\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "e6f289945a7386633040b34cbaaa5e18";

export default node;
