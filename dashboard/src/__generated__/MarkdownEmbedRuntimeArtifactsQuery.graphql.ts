/**
 * @generated SignedSource<<b17ebb9bce7e86ae96ecbe321c43dcc0>>
 * @relayHash c844ae6b13afcd70a5ed5b1673515ec1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ff8771dd0b09babc140568b79d897f94acd8ee8a316c455bf70bf3dd5847a143

import { ConcreteRequest } from 'relay-runtime';
export type PublishedArtifactFormat = "HTML" | "HTML_WITH_SCRIPTS" | "MARKDOWN" | "%future added value";
export type MarkdownEmbedRuntimeArtifactsQuery$variables = Record<PropertyKey, never>;
export type MarkdownEmbedRuntimeArtifactsQuery$data = {
  readonly publishedArtifacts: {
    readonly __typename: "PublishedArtifactsListing";
    readonly publishedArtifacts: ReadonlyArray<{
      readonly artifactId: string;
      readonly latestRevision: {
        readonly format: PublishedArtifactFormat;
        readonly revision: number;
        readonly summary: string;
        readonly title: string;
      };
    }>;
  } | {
    readonly __typename: "PublishedArtifactsUnavailable";
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type MarkdownEmbedRuntimeArtifactsQuery = {
  response: MarkdownEmbedRuntimeArtifactsQuery$data;
  variables: MarkdownEmbedRuntimeArtifactsQuery$variables;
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
  "name": "artifactId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "concreteType": "PublishedArtifactRevision",
  "kind": "LinkedField",
  "name": "latestRevision",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "title",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "summary",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "format",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "revision",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v3 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "message",
      "storageKey": null
    }
  ],
  "type": "PublishedArtifactsUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "MarkdownEmbedRuntimeArtifactsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "publishedArtifacts",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PublishedArtifact",
                "kind": "LinkedField",
                "name": "publishedArtifacts",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "PublishedArtifactsListing",
            "abstractKey": null
          },
          (v3/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "MarkdownEmbedRuntimeArtifactsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "publishedArtifacts",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PublishedArtifact",
                "kind": "LinkedField",
                "name": "publishedArtifacts",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "PublishedArtifactsListing",
            "abstractKey": null
          },
          (v3/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "c844ae6b13afcd70a5ed5b1673515ec1",
    "id": "ff8771dd0b09babc140568b79d897f94acd8ee8a316c455bf70bf3dd5847a143",
    "metadata": {},
    "name": "MarkdownEmbedRuntimeArtifactsQuery",
    "operationKind": "query",
    "text": "query MarkdownEmbedRuntimeArtifactsQuery {\n  publishedArtifacts {\n    __typename\n    ... on PublishedArtifactsListing {\n      publishedArtifacts {\n        artifactId\n        latestRevision {\n          title\n          summary\n          format\n          revision\n        }\n        id\n      }\n    }\n    ... on PublishedArtifactsUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "23bd42eb61c99831b0f40153fc8f5812";

export default node;
