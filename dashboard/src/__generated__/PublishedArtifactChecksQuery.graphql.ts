/**
 * @generated SignedSource<<cdcdde420ff53724b9477562a7ca8afb>>
 * @relayHash 776d0f803b29693546ea42fbd8bf92cc
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 9623244f7ecd4b22f3c31a186d33103413e4581fd5c7c29e896558ced5268f62

import { ConcreteRequest } from 'relay-runtime';
export type ArtifactCheckState = "CHECKED" | "UNCHECKED" | "%future added value";
export type PublishedArtifactChecksQuery$variables = Record<PropertyKey, never>;
export type PublishedArtifactChecksQuery$data = {
  readonly publishedArtifactChecks: {
    readonly __typename: "ArtifactChecksListing";
    readonly checks: ReadonlyArray<{
      readonly artifactId: string;
      readonly bodySha256: string;
      readonly changeId: string;
      readonly changedAt: string;
      readonly changedBy: string;
      readonly revision: number;
      readonly state: ArtifactCheckState;
    }>;
    readonly diagnostics: ReadonlyArray<{
      readonly error: string;
      readonly file: string;
    }>;
  } | {
    readonly __typename: "ArtifactChecksUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PublishedArtifactChecksQuery = {
  response: PublishedArtifactChecksQuery$data;
  variables: PublishedArtifactChecksQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "publishedArtifactChecks",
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
            "concreteType": "ArtifactCheck",
            "kind": "LinkedField",
            "name": "checks",
            "plural": true,
            "selections": [
              {
                "alias": "artifactId",
                "args": null,
                "kind": "ScalarField",
                "name": "id",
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
                "kind": "ScalarField",
                "name": "bodySha256",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "state",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "changeId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "changedBy",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "changedAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ArtifactCheckDiagnostic",
            "kind": "LinkedField",
            "name": "diagnostics",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "file",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "ArtifactChecksListing",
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
        "type": "ArtifactChecksUnavailable",
        "abstractKey": null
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
    "name": "PublishedArtifactChecksQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PublishedArtifactChecksQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "776d0f803b29693546ea42fbd8bf92cc",
    "id": "9623244f7ecd4b22f3c31a186d33103413e4581fd5c7c29e896558ced5268f62",
    "metadata": {},
    "name": "PublishedArtifactChecksQuery",
    "operationKind": "query",
    "text": "query PublishedArtifactChecksQuery {\n  publishedArtifactChecks {\n    __typename\n    ... on ArtifactChecksListing {\n      checks {\n        artifactId: id\n        revision\n        bodySha256\n        state\n        changeId\n        changedBy\n        changedAt\n      }\n      diagnostics {\n        file\n        error\n      }\n    }\n    ... on ArtifactChecksUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "90ed0d8ca616d19966c7baa566426d5d";

export default node;
