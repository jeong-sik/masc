/**
 * @generated SignedSource<<15bacc49212b77e5d329bd3712520350>>
 * @relayHash 947a4a551cc89f4e8f3d3695efa13d61
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2c66dc12211b2f6d753e0ac136a9a511be23099073e9d1e80796deed615aa9ec

import { ConcreteRequest } from 'relay-runtime';
export type KeeperProviderInputManifestRelayQuery$variables = {
  includeReplyEvidence?: boolean | null | undefined;
  keeper: string;
  turnRef: string;
};
export type KeeperProviderInputManifestRelayQuery$data = {
  readonly keeperTurnDiagnostics: {
    readonly keeper: string;
    readonly providerInputManifest: {
      readonly __typename: "KeeperProviderInputManifestNotFound";
      readonly notFoundDetail: string;
    } | {
      readonly __typename: "KeeperProviderInputManifestReady";
      readonly manifestJson: string;
    } | {
      readonly __typename: "KeeperProviderInputManifestUnavailable";
      readonly unavailableDetail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly turnRef: string;
  };
};
export type KeeperProviderInputManifestRelayQuery = {
  response: KeeperProviderInputManifestRelayQuery$data;
  variables: KeeperProviderInputManifestRelayQuery$variables;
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
  "name": "keeper"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "turnRef"
},
v3 = [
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
          }
        ],
        "concreteType": null,
        "kind": "LinkedField",
        "name": "providerInputManifest",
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
                "name": "manifestJson",
                "storageKey": null
              }
            ],
            "type": "KeeperProviderInputManifestReady",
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
            "type": "KeeperProviderInputManifestNotFound",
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
            "type": "KeeperProviderInputManifestUnavailable",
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
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperProviderInputManifestRelayQuery",
    "selections": (v3/*:: as any*/),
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
    "name": "KeeperProviderInputManifestRelayQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "947a4a551cc89f4e8f3d3695efa13d61",
    "id": "2c66dc12211b2f6d753e0ac136a9a511be23099073e9d1e80796deed615aa9ec",
    "metadata": {},
    "name": "KeeperProviderInputManifestRelayQuery",
    "operationKind": "query",
    "text": "query KeeperProviderInputManifestRelayQuery(\n  $keeper: String!\n  $turnRef: String!\n  $includeReplyEvidence: Boolean\n) {\n  keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {\n    keeper\n    turnRef\n    providerInputManifest(includeReplyEvidence: $includeReplyEvidence) {\n      __typename\n      ... on KeeperProviderInputManifestReady {\n        manifestJson\n      }\n      ... on KeeperProviderInputManifestNotFound {\n        notFoundDetail\n      }\n      ... on KeeperProviderInputManifestUnavailable {\n        unavailableDetail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "8654c1ae3f07f8498b9d0a083f65654b";

export default node;
