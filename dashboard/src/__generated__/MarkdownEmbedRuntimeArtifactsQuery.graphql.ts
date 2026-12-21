/**
 * @generated SignedSource<<d6ca7248017e61a7cbe1d46f3f22212d>>
 * @relayHash cd45977aedb96e9092b74540383c40b0
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 75b863317d908385605a212d302fb2f3462aada9abf312cc2fda8b183c2b8a55

import { ConcreteRequest } from 'relay-runtime';
export type PublishedArtifactFormat = "HTML" | "MARKDOWN" | "%future added value";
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
            "concreteType": "PublishedArtifact",
            "kind": "LinkedField",
            "name": "publishedArtifacts",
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
    "cacheID": "cd45977aedb96e9092b74540383c40b0",
    "id": "75b863317d908385605a212d302fb2f3462aada9abf312cc2fda8b183c2b8a55",
    "metadata": {},
    "name": "MarkdownEmbedRuntimeArtifactsQuery",
    "operationKind": "query",
    "text": "query MarkdownEmbedRuntimeArtifactsQuery {\n  publishedArtifacts {\n    __typename\n    ... on PublishedArtifactsListing {\n      publishedArtifacts {\n        artifactId\n        latestRevision {\n          title\n          summary\n          format\n          revision\n        }\n      }\n    }\n    ... on PublishedArtifactsUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "23bd42eb61c99831b0f40153fc8f5812";

export default node;
