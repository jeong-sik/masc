/**
 * @generated SignedSource<<769c03b982da1fddb0a6bac3d74bb538>>
 * @relayHash b5a7d6d51717ad4ef7c11c7e20db83fb
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a6a53bc2e772891a08595d32a87582dd1ac488f77ac690a5ec304e4128a5a80a

import { ConcreteRequest } from 'relay-runtime';
export type KeeperPersonalMemoryApiQuery$variables = {
  keeper: string;
};
export type KeeperPersonalMemoryApiQuery$data = {
  readonly keeperPersonalMemory: {
    readonly __typename: "KeeperPersonalMemoryAbsent";
    readonly keeper: string;
    readonly present: boolean;
  } | {
    readonly __typename: "KeeperPersonalMemoryPresent";
    readonly facts: ReadonlyArray<{
      readonly account: {
        readonly kind: string;
        readonly userId: string;
        readonly version: number;
      };
      readonly accountName: string | null | undefined;
      readonly channelName: string | null | undefined;
      readonly claim: string;
      readonly conversation: {
        readonly channelId: string;
        readonly guildId: string | null | undefined;
        readonly kind: string;
      };
      readonly evidenceMessageIds: ReadonlyArray<string>;
      readonly firstSeen: number;
      readonly lastSeen: number;
      readonly memoryId: string;
      readonly serverName: string | null | undefined;
    }>;
    readonly keeper: string;
    readonly present: boolean;
    readonly revision: number;
  } | {
    readonly __typename: "KeeperPersonalMemoryReadError";
    readonly keeper: string;
    readonly readError: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type KeeperPersonalMemoryApiQuery = {
  response: KeeperPersonalMemoryApiQuery$data;
  variables: KeeperPersonalMemoryApiQuery$variables;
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
  "name": "keeper",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "present",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v4 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "keeperPersonalMemory",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "__typename",
        "storageKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          (v2/*:: as any*/)
        ],
        "type": "KeeperPersonalMemoryAbsent",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          (v2/*:: as any*/),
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
            "concreteType": "KeeperPersonalMemoryFact",
            "kind": "LinkedField",
            "name": "facts",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "memoryId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperPersonalMemoryAccount",
                "kind": "LinkedField",
                "name": "account",
                "plural": false,
                "selections": [
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "version",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "userId",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "accountName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperPersonalMemoryConversation",
                "kind": "LinkedField",
                "name": "conversation",
                "plural": false,
                "selections": [
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "guildId",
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
                "name": "serverName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "channelName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "claim",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "firstSeen",
                "storageKey": null
              },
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
                "name": "evidenceMessageIds",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "KeeperPersonalMemoryPresent",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "readError",
            "storageKey": null
          }
        ],
        "type": "KeeperPersonalMemoryReadError",
        "abstractKey": null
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
    "name": "KeeperPersonalMemoryApiQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperPersonalMemoryApiQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "b5a7d6d51717ad4ef7c11c7e20db83fb",
    "id": "a6a53bc2e772891a08595d32a87582dd1ac488f77ac690a5ec304e4128a5a80a",
    "metadata": {},
    "name": "KeeperPersonalMemoryApiQuery",
    "operationKind": "query",
    "text": "query KeeperPersonalMemoryApiQuery(\n  $keeper: String!\n) {\n  keeperPersonalMemory(keeper: $keeper) {\n    __typename\n    ... on KeeperPersonalMemoryAbsent {\n      keeper\n      present\n    }\n    ... on KeeperPersonalMemoryPresent {\n      keeper\n      present\n      revision\n      facts {\n        memoryId\n        account {\n          kind\n          version\n          userId\n        }\n        accountName\n        conversation {\n          kind\n          guildId\n          channelId\n        }\n        serverName\n        channelName\n        claim\n        firstSeen\n        lastSeen\n        evidenceMessageIds\n      }\n    }\n    ... on KeeperPersonalMemoryReadError {\n      keeper\n      readError\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ec095d917e35e1ea0435df8d70a1305c";

export default node;
