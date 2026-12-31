/**
 * @generated SignedSource<<3d08d3890f2fe32ef833db7529370d33>>
 * @relayHash 6b8eef9efe315e6e60b0df529f4d9a6a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 6ae7cf42ac50b69b809e36dbf141ae8f3f75855d247f04bdd201338c7bbc88d6

import { ConcreteRequest } from 'relay-runtime';
export type KeeperProviderInputPartRelayQuery$variables = {
  includeReplyEvidence?: boolean | null | undefined;
  index: number;
  keeper: string;
  turnRef: string;
};
export type KeeperProviderInputPartRelayQuery$data = {
  readonly keeperTurnDiagnostics: {
    readonly keeper: string;
    readonly providerInputPart: {
      readonly __typename: "KeeperProviderInputPartInvalidIndex";
      readonly invalidDetail: string;
    } | {
      readonly __typename: "KeeperProviderInputPartNotFound";
      readonly notFoundDetail: string;
    } | {
      readonly __typename: "KeeperProviderInputPartReady";
      readonly partJson: string;
    } | {
      readonly __typename: "KeeperProviderInputPartUnavailable";
      readonly unavailableDetail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly turnRef: string;
  };
};
export type KeeperProviderInputPartRelayQuery = {
  response: KeeperProviderInputPartRelayQuery$data;
  variables: KeeperProviderInputPartRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "includeReplyEvidence"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "index"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "turnRef"
},
v4 = [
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
        "args": [
          {
            "kind": "Variable",
            "name": "includeReplyEvidence",
            "variableName": "includeReplyEvidence"
          },
          {
            "kind": "Variable",
            "name": "index",
            "variableName": "index"
          }
        ],
        "concreteType": null,
        "kind": "LinkedField",
        "name": "providerInputPart",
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
                "name": "partJson",
                "storageKey": null
              }
            ],
            "type": "KeeperProviderInputPartReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "invalidDetail",
                "storageKey": null
              }
            ],
            "type": "KeeperProviderInputPartInvalidIndex",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "notFoundDetail",
                "storageKey": null
              }
            ],
            "type": "KeeperProviderInputPartNotFound",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unavailableDetail",
                "storageKey": null
              }
            ],
            "type": "KeeperProviderInputPartUnavailable",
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
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperProviderInputPartRelayQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperProviderInputPartRelayQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "6b8eef9efe315e6e60b0df529f4d9a6a",
    "id": "6ae7cf42ac50b69b809e36dbf141ae8f3f75855d247f04bdd201338c7bbc88d6",
    "metadata": {},
    "name": "KeeperProviderInputPartRelayQuery",
    "operationKind": "query",
    "text": "query KeeperProviderInputPartRelayQuery(\n  $keeper: String!\n  $turnRef: String!\n  $index: Int!\n  $includeReplyEvidence: Boolean\n) {\n  keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {\n    keeper\n    turnRef\n    providerInputPart(includeReplyEvidence: $includeReplyEvidence, index: $index) {\n      __typename\n      ... on KeeperProviderInputPartReady {\n        partJson\n      }\n      ... on KeeperProviderInputPartInvalidIndex {\n        invalidDetail\n      }\n      ... on KeeperProviderInputPartNotFound {\n        notFoundDetail\n      }\n      ... on KeeperProviderInputPartUnavailable {\n        unavailableDetail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4c855a1e526262422ab53c0fa413e085";

export default node;
