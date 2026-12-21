/**
 * @generated SignedSource<<ee783e5bf73a39cc389f01c473da7f00>>
 * @relayHash 6a765219f0e268e5d3dace2c839047da
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID dbd70c02c4e9827230e3efe4d6a7ab3cfb29c51c47298b5030433f02319839f1

import { ConcreteRequest } from 'relay-runtime';
export type PublishedArtifactFormat = "HTML" | "MARKDOWN" | "%future added value";
export type MarkdownEmbedRuntimeArtifactsQuery$variables = Record<PropertyKey, never>;
export type MarkdownEmbedRuntimeArtifactsQuery$data = {
  readonly publishedArtifacts: {
    readonly __typename: "PublishedArtifactsListing";
    readonly artifacts: ReadonlyArray<{
      readonly artifactId: string;
      readonly format: PublishedArtifactFormat;
      readonly revision: number;
      readonly summary: string;
      readonly title: string;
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
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "publishedArtifacts",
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
            "concreteType": "PublishedArtifactSummary",
            "kind": "LinkedField",
            "name": "artifacts",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "artifactId",
                "storageKey": null
              },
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
          }
        ],
        "type": "PublishedArtifactsListing",
        "abstractKey": null
      },
      {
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
    "name": "MarkdownEmbedRuntimeArtifactsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "MarkdownEmbedRuntimeArtifactsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "6a765219f0e268e5d3dace2c839047da",
    "id": "dbd70c02c4e9827230e3efe4d6a7ab3cfb29c51c47298b5030433f02319839f1",
    "metadata": {},
    "name": "MarkdownEmbedRuntimeArtifactsQuery",
    "operationKind": "query",
    "text": "query MarkdownEmbedRuntimeArtifactsQuery {\n  publishedArtifacts {\n    __typename\n    ... on PublishedArtifactsListing {\n      artifacts {\n        artifactId\n        title\n        summary\n        format\n        revision\n      }\n    }\n    ... on PublishedArtifactsUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "86bbe27dfa934248fc4e79d26b65a788";

export default node;
