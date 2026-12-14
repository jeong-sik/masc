/**
 * @generated SignedSource<<c98fa525e08e8c74b25092efe0c222d3>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
export type WikiTabIndexQuery$variables = Record<PropertyKey, never>;
export type WikiTabIndexQuery$data = {
  readonly wikiIndex: {
    readonly lint: {
      readonly totalFindings: number;
    };
    readonly pages: ReadonlyArray<{
      readonly author: string;
      readonly backlinkCount: number;
      readonly created: string;
      readonly file: string;
      readonly hearsayCount: number;
      readonly outgoingLinkCount: number;
      readonly revision: number;
      readonly sha256: string;
      readonly slug: string;
      readonly source: WikiSource;
      readonly sourcesCount: number;
      readonly summary: string;
      readonly tags: ReadonlyArray<string>;
      readonly title: string;
      readonly updated: string;
    }>;
    readonly pagesReadable: number;
    readonly pagesTotal: number;
    readonly pagesUnreadable: number;
    readonly unreadablePages: ReadonlyArray<{
      readonly file: string;
      readonly reason: string;
    }>;
  };
};
export type WikiTabIndexQuery = {
  response: WikiTabIndexQuery$data;
  variables: WikiTabIndexQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WikiIndex",
    "kind": "LinkedField",
    "name": "wikiIndex",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesReadable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesUnreadable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiPageSummary",
        "kind": "LinkedField",
        "name": "pages",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "slug",
            "storageKey": null
          },
          (v0/*:: as any*/),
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
            "name": "source",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "author",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "created",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "updated",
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
            "name": "tags",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "backlinkCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "outgoingLinkCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sourcesCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "hearsayCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sha256",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiUnreadablePage",
        "kind": "LinkedField",
        "name": "unreadablePages",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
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
        "concreteType": "WikiIndexLint",
        "kind": "LinkedField",
        "name": "lint",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalFindings",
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
    "name": "WikiTabIndexQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "WikiTabIndexQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "3bf3cfdb0d9ccca2e42481aecb23c2e9",
    "id": null,
    "metadata": {},
    "name": "WikiTabIndexQuery",
    "operationKind": "query",
    "text": "query WikiTabIndexQuery {\n  wikiIndex {\n    pagesTotal\n    pagesReadable\n    pagesUnreadable\n    pages {\n      slug\n      file\n      title\n      summary\n      source\n      author\n      created\n      updated\n      revision\n      tags\n      backlinkCount\n      outgoingLinkCount\n      sourcesCount\n      hearsayCount\n      sha256\n    }\n    unreadablePages {\n      file\n      reason\n    }\n    lint {\n      totalFindings\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "92a0194006cefa94546a8274871cc5b8";

export default node;
