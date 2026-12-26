/**
 * @generated SignedSource<<0a397ae9e5db0a9be3e6dc905fc80cdb>>
 * @relayHash f20b874267d1c8d19e8f2c755f4928ce
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ad5e315c8712d8479a5826851ccc79d7d0672a6355e419466742037ad8b2f2ff

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiPageDetailQuery$variables = {
  slug: string;
};
export type WikiPageDetailQuery$data = {
  readonly wikiPage: {
    readonly " $fragmentSpreads": FragmentRefs<"WikiPageDetail_page" | "WikiUnsavedDrafts_page">;
  } | null | undefined;
};
export type WikiPageDetailQuery = {
  response: WikiPageDetailQuery$data;
  variables: WikiPageDetailQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "slug"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "slug",
    "variableName": "slug"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "slug",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "summary",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "tags",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sha256",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bodyMarkdown",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "target",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "line",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiPageDetailQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "WikiPage",
        "kind": "LinkedField",
        "name": "wikiPage",
        "plural": false,
        "selections": [
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "WikiPageDetail_page"
          },
          {
            "kind": "InlineDataFragmentSpread",
            "name": "WikiUnsavedDrafts_page",
            "selections": [
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "WikiPageDetail",
                "kind": "LinkedField",
                "name": "detail",
                "plural": false,
                "selections": [
                  (v9/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "args": null,
            "argumentDefinitions": []
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WikiPageDetailQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "WikiPage",
        "kind": "LinkedField",
        "name": "wikiPage",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v10/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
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
          (v7/*:: as any*/),
          (v6/*:: as any*/),
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiPageDetail",
            "kind": "LinkedField",
            "name": "detail",
            "plural": false,
            "selections": [
              (v9/*:: as any*/),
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
                  (v11/*:: as any*/),
                  (v12/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "raw",
                    "storageKey": null
                  },
                  (v13/*:: as any*/),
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
                  (v11/*:: as any*/),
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
                  (v10/*:: as any*/),
                  (v13/*:: as any*/),
                  (v12/*:: as any*/),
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
          },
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
    ]
  },
  "params": {
    "cacheID": "f20b874267d1c8d19e8f2c755f4928ce",
    "id": "ad5e315c8712d8479a5826851ccc79d7d0672a6355e419466742037ad8b2f2ff",
    "metadata": {},
    "name": "WikiPageDetailQuery",
    "operationKind": "query",
    "text": "query WikiPageDetailQuery(\n  $slug: String!\n) {\n  wikiPage(slug: $slug) {\n    ...WikiPageDetail_page\n    ...WikiUnsavedDrafts_page\n    id\n  }\n}\n\nfragment WikiPageDetail_page on WikiPage {\n  slug\n  file\n  title\n  summary\n  source\n  author\n  created\n  updated\n  revision\n  tags\n  sha256\n  detail {\n    bodyMarkdown\n    outgoingLinks {\n      text\n      kind\n      target\n      raw\n      line\n      exists\n      shape\n    }\n    backlinks\n    lintFindings {\n      kind\n      subject\n      page\n      file\n      line\n      target\n      form\n      reason\n    }\n  }\n}\n\nfragment WikiUnsavedDrafts_page on WikiPage {\n  slug\n  title\n  summary\n  source\n  tags\n  revision\n  sha256\n  detail {\n    bodyMarkdown\n  }\n}\n"
  }
};
})();

(node as any).hash = "81b6258ac120adea3b1fdb55705a6581";

export default node;
