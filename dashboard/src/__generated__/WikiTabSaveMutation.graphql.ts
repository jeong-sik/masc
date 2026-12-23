/**
 * @generated SignedSource<<2d5dae88aaca90c74356f984696b4f25>>
 * @relayHash 1fcb9930a351379a9c4d87f43f3d2deb
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 0038323cb9fb42d28a2514fd3ae2aeed546c5531a47c5aef2d79a6db5d1a6afb

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiSaveAction = "CREATED" | "UPDATED" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
export type SaveWikiPageInput = {
  body: string;
  expectedRevision?: number | null | undefined;
  expectedSha256?: string | null | undefined;
  note?: string | null | undefined;
  slug: string;
  source?: WikiSource | null | undefined;
  summary?: string | null | undefined;
  tags?: ReadonlyArray<string> | null | undefined;
  title?: string | null | undefined;
};
export type WikiTabSaveMutation$variables = {
  input: SaveWikiPageInput;
};
export type WikiTabSaveMutation$data = {
  readonly saveWikiPage: {
    readonly __typename: "SaveWikiPageConflict";
    readonly currentPage: {
      readonly " $fragmentSpreads": FragmentRefs<"WikiPageDetail_inline" | "WikiPageDetail_page">;
    } | null | undefined;
    readonly message: string;
  } | {
    readonly __typename: "SaveWikiPageSuccess";
    readonly action: WikiSaveAction;
    readonly missingMediaRefs: ReadonlyArray<string>;
    readonly revision: number;
    readonly savedPage: {
      readonly " $fragmentSpreads": FragmentRefs<"WikiPageDetail_page">;
    } | null | undefined;
    readonly sha256: string;
    readonly slug: string;
    readonly warnings: ReadonlyArray<string>;
  } | {
    readonly __typename: "SaveWikiPageUnavailable";
    readonly message: string;
  } | {
    readonly __typename: "SaveWikiPageValidationFailure";
    readonly field: string | null | undefined;
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type WikiTabSaveMutation = {
  response: WikiTabSaveMutation$data;
  variables: WikiTabSaveMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "input"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "input",
    "variableName": "input"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "action",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "slug",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sha256",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "warnings",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "missingMediaRefs",
  "storageKey": null
},
v9 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "WikiPageDetail_page"
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "message",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "target",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "line",
  "storageKey": null
},
v15 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "id",
    "storageKey": null
  },
  (v4/*:: as any*/),
  (v11/*:: as any*/),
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
  (v5/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "tags",
    "storageKey": null
  },
  (v6/*:: as any*/),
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
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "raw",
            "storageKey": null
          },
          (v14/*:: as any*/),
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
          (v12/*:: as any*/),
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
          (v11/*:: as any*/),
          (v14/*:: as any*/),
          (v13/*:: as any*/),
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
v16 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "field",
      "storageKey": null
    },
    (v10/*:: as any*/)
  ],
  "type": "SaveWikiPageValidationFailure",
  "abstractKey": null
},
v17 = {
  "kind": "InlineFragment",
  "selections": [
    (v10/*:: as any*/)
  ],
  "type": "SaveWikiPageUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabSaveMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "saveWikiPage",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/),
              {
                "alias": "savedPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": [
                  (v9/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageSuccess",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v10/*:: as any*/),
              {
                "alias": "currentPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": [
                  (v9/*:: as any*/),
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "WikiPageDetail_inline",
                    "selections": (v15/*:: as any*/),
                    "args": null,
                    "argumentDefinitions": []
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageConflict",
            "abstractKey": null
          },
          (v16/*:: as any*/),
          (v17/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WikiTabSaveMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "saveWikiPage",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/),
              {
                "alias": "savedPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": (v15/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageSuccess",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v10/*:: as any*/),
              {
                "alias": "currentPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": (v15/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageConflict",
            "abstractKey": null
          },
          (v16/*:: as any*/),
          (v17/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "1fcb9930a351379a9c4d87f43f3d2deb",
    "id": "0038323cb9fb42d28a2514fd3ae2aeed546c5531a47c5aef2d79a6db5d1a6afb",
    "metadata": {},
    "name": "WikiTabSaveMutation",
    "operationKind": "mutation",
    "text": "mutation WikiTabSaveMutation(\n  $input: SaveWikiPageInput!\n) {\n  saveWikiPage(input: $input) {\n    __typename\n    ... on SaveWikiPageSuccess {\n      action\n      slug\n      revision\n      sha256\n      warnings\n      missingMediaRefs\n      savedPage: page {\n        ...WikiPageDetail_page\n        id\n      }\n    }\n    ... on SaveWikiPageConflict {\n      message\n      currentPage: page {\n        ...WikiPageDetail_page\n        ...WikiPageDetail_inline\n        id\n      }\n    }\n    ... on SaveWikiPageValidationFailure {\n      field\n      message\n    }\n    ... on SaveWikiPageUnavailable {\n      message\n    }\n  }\n}\n\nfragment WikiPageDetail_inline on WikiPage {\n  id\n  slug\n  file\n  title\n  summary\n  source\n  author\n  created\n  updated\n  revision\n  tags\n  sha256\n  detail {\n    bodyMarkdown\n    outgoingLinks {\n      text\n      kind\n      target\n      raw\n      line\n      exists\n      shape\n    }\n    backlinks\n    lintFindings {\n      kind\n      subject\n      page\n      file\n      line\n      target\n      form\n      reason\n    }\n  }\n}\n\nfragment WikiPageDetail_page on WikiPage {\n  id\n  slug\n  file\n  title\n  summary\n  source\n  author\n  created\n  updated\n  revision\n  tags\n  sha256\n  detail {\n    bodyMarkdown\n    outgoingLinks {\n      text\n      kind\n      target\n      raw\n      line\n      exists\n      shape\n    }\n    backlinks\n    lintFindings {\n      kind\n      subject\n      page\n      file\n      line\n      target\n      form\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ff8f101e4acc55c8485b32b6ca063ce5";

export default node;
