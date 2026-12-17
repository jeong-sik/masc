/**
 * @generated SignedSource<<c11308e2920ffa0173afdbb24f3444c7>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type WikiLinkKind = "EXTERNAL" | "INVALID_NAME" | "OWN_FILE" | "PAGE" | "UNSUPPORTED" | "%future added value";
export type WikiLintKind = "BROKEN_ARTIFACT_EMBED" | "BROKEN_LINK" | "BROKEN_MEDIA_EMBED" | "BROKEN_WIKI_EMBED" | "HEARSAY_ONLY" | "INVALID_EMBED" | "MISSING_SOURCES" | "ORPHAN" | "ORPHAN_UNCONFIRMED" | "REVISION_LOG_GAP" | "REVISION_LOG_HOLE" | "UNREADABLE_PAGE" | "UNSUPPORTED_EMBED" | "UNSUPPORTED_LINK" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
export type WikiTabPageQuery$variables = {
  slug: string;
};
export type WikiTabPageQuery$data = {
  readonly wikiPage: {
    readonly author: string;
    readonly created: string;
    readonly detail: {
      readonly backlinks: ReadonlyArray<string>;
      readonly bodyMarkdown: string;
      readonly lintFindings: ReadonlyArray<{
        readonly file: string | null | undefined;
        readonly form: string | null | undefined;
        readonly kind: WikiLintKind;
        readonly line: number | null | undefined;
        readonly page: string | null | undefined;
        readonly reason: string | null | undefined;
        readonly subject: string;
        readonly target: string | null | undefined;
      }>;
      readonly outgoingLinks: ReadonlyArray<{
        readonly exists: boolean | null | undefined;
        readonly kind: WikiLinkKind;
        readonly line: number;
        readonly raw: string;
        readonly shape: string | null | undefined;
        readonly target: string;
        readonly text: string;
      }>;
    };
    readonly file: string;
    readonly id: string;
    readonly revision: number;
    readonly sha256: string;
    readonly slug: string;
    readonly source: WikiSource;
    readonly summary: string;
    readonly tags: ReadonlyArray<string>;
    readonly title: string;
    readonly updated: string;
  };
};
export type WikiTabPageQuery = {
  response: WikiTabPageQuery$data;
  variables: WikiTabPageQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "slug"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "target",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "line",
  "storageKey": null
},
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "slug",
        "variableName": "slug"
      }
    ],
    "concreteType": "WikiPage",
    "kind": "LinkedField",
    "name": "wikiPage",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "slug",
        "storageKey": null
      },
      (v1/*:: as any*/),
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
        "name": "sha256",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiPageDetail",
        "kind": "LinkedField",
        "name": "detail",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "bodyMarkdown",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiOutgoingLink",
            "kind": "LinkedField",
            "name": "outgoingLinks",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "text",
                "storageKey": null
              },
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "raw",
                "storageKey": null
              },
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "exists",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "shape",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "backlinks",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiLintFinding",
            "kind": "LinkedField",
            "name": "lintFindings",
            "plural": true,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "subject",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "page",
                "storageKey": null
              },
              (v1/*:: as any*/),
              (v4/*:: as any*/),
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "form",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "reason",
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabPageQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WikiTabPageQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "b65d79ccab5a3cdcd029351585fa8ab0",
    "id": null,
    "metadata": {},
    "name": "WikiTabPageQuery",
    "operationKind": "query",
    "text": "query WikiTabPageQuery(\n  $slug: String!\n) {\n  wikiPage(slug: $slug) {\n    id\n    slug\n    file\n    title\n    summary\n    source\n    author\n    created\n    updated\n    revision\n    tags\n    sha256\n    detail {\n      bodyMarkdown\n      outgoingLinks {\n        text\n        kind\n        target\n        raw\n        line\n        exists\n        shape\n      }\n      backlinks\n      lintFindings {\n        kind\n        subject\n        page\n        file\n        line\n        target\n        form\n        reason\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "8b3190de73f6dba49195e480d7847eeb";

export default node;
