/**
 * @generated SignedSource<<6b8fc83da86cc5dd70935e27958f9574>>
 * @relayHash d92c764d1c2451edf05038ef2f777b38
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2cab576e80a0fccfff09d200a822832901bd3bad9abe477cb38ca309725acf7b

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnTranscriptRole = "ASSISTANT" | "REQUEST_FAILURE" | "USER" | "%future added value";
export type KeeperTurnTranscriptRelayQuery$variables = {
  keeper: string;
  turnRef: string;
};
export type KeeperTurnTranscriptRelayQuery$data = {
  readonly keeperTurnDiagnostics: {
    readonly keeper: string;
    readonly turnRef: string;
    readonly turnTranscript: {
      readonly __typename: "KeeperTurnTranscriptReady";
      readonly assistant: ReadonlyArray<{
        readonly content: string;
        readonly role: KeeperTurnTranscriptRole;
        readonly ts: number;
      }>;
      readonly found: boolean;
      readonly user: ReadonlyArray<{
        readonly content: string;
        readonly role: KeeperTurnTranscriptRole;
        readonly ts: number;
      }>;
    } | {
      readonly __typename: "KeeperTurnTranscriptUnavailable";
      readonly detail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  };
};
export type KeeperTurnTranscriptRelayQuery = {
  response: KeeperTurnTranscriptRelayQuery$data;
  variables: KeeperTurnTranscriptRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "turnRef"
  }
],
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "role",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "content",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "ts",
    "storageKey": null
  }
],
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "turnRef",
        "variableName": "turnRef"
      }
    ],
    "concreteType": "KeeperTurnDiagnostics",
    "kind": "LinkedField",
    "name": "keeperTurnDiagnostics",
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
        "kind": "ScalarField",
        "name": "turnRef",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "turnTranscript",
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
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "found",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperTurnTranscriptLine",
                "kind": "LinkedField",
                "name": "user",
                "plural": true,
                "selections": (v1/*:: as any*/),
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperTurnTranscriptLine",
                "kind": "LinkedField",
                "name": "assistant",
                "plural": true,
                "selections": (v1/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "KeeperTurnTranscriptReady",
            "abstractKey": null
          },
          {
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
            "type": "KeeperTurnTranscriptUnavailable",
            "abstractKey": null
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperTurnTranscriptRelayQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperTurnTranscriptRelayQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "d92c764d1c2451edf05038ef2f777b38",
    "id": "2cab576e80a0fccfff09d200a822832901bd3bad9abe477cb38ca309725acf7b",
    "metadata": {},
    "name": "KeeperTurnTranscriptRelayQuery",
    "operationKind": "query",
    "text": "query KeeperTurnTranscriptRelayQuery(\n  $keeper: String!\n  $turnRef: String!\n) {\n  keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {\n    keeper\n    turnRef\n    turnTranscript {\n      __typename\n      ... on KeeperTurnTranscriptReady {\n        found\n        user {\n          role\n          content\n          ts\n        }\n        assistant {\n          role\n          content\n          ts\n        }\n      }\n      ... on KeeperTurnTranscriptUnavailable {\n        detail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "db43b4cdb760a0b45d0c1ef59ad91cec";

export default node;
