/**
 * @generated SignedSource<<857c76146387a2fa34025ea0e800c636>>
 * @relayHash e02f9a6676531222bdcbb36100f7104c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1c6f8b0952a4aa6b865223bfe6e8b3242b7f8dc04da53c6e5531d4bee05cf717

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
      readonly " $fragmentSpreads": FragmentRefs<"WikiPageDetail_page" | "WikiUnsavedDrafts_page">;
    } | null | undefined;
  } | {
    readonly __typename: "SaveWikiPageSuccess";
    readonly action: WikiSaveAction;
    readonly revision: number;
    readonly savedPage: {
      readonly " $fragmentSpreads": FragmentRefs<"WikiPageDetail_page" | "WikiUnsavedDrafts_page">;
    } | null | undefined;
    readonly sha256: string;
    readonly warnings: ReadonlyArray<string>;
  } | {
    readonly __typename: "SaveWikiPageUnavailable";
    readonly message: string;
  } | {
    readonly __typename: "SaveWikiPageValidationFailure";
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
  "name": "revision",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sha256",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "warnings",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "slug",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "summary",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "tags",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bodyMarkdown",
  "storageKey": null
},
v13 = [
  {
    "args": null,
    "kind": "FragmentSpread",
    "name": "WikiPageDetail_page"
  },
  {
    "kind": "InlineDataFragmentSpread",
    "name": "WikiUnsavedDrafts_page",
    "selections": [
      (v7/*:: as any*/),
      (v8/*:: as any*/),
      (v9/*:: as any*/),
      (v10/*:: as any*/),
      (v11/*:: as any*/),
      (v4/*:: as any*/),
      (v5/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiPageDetail",
        "kind": "LinkedField",
        "name": "detail",
        "plural": false,
        "selections": [
          (v12/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "args": null,
    "argumentDefinitions": ([]/*:: as any*/)
  }
],
v14 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v15 = {
  "kind": "InlineFragment",
  "selections": (v14/*:: as any*/),
  "type": "SaveWikiPageValidationFailure",
  "abstractKey": null
},
v16 = {
  "kind": "InlineFragment",
  "selections": (v14/*:: as any*/),
  "type": "SaveWikiPageUnavailable",
  "abstractKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "target",
  "storageKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "line",
  "storageKey": null
},
v21 = [
  (v7/*:: as any*/),
  (v17/*:: as any*/),
  (v8/*:: as any*/),
  (v9/*:: as any*/),
  (v10/*:: as any*/),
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
  (v4/*:: as any*/),
  (v11/*:: as any*/),
  (v5/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": "WikiPageDetail",
    "kind": "LinkedField",
    "name": "detail",
    "plural": false,
    "selections": [
      (v12/*:: as any*/),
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
          (v18/*:: as any*/),
          (v19/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "raw",
            "storageKey": null
          },
          (v20/*:: as any*/),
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
          (v18/*:: as any*/),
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
          (v17/*:: as any*/),
          (v20/*:: as any*/),
          (v19/*:: as any*/),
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
];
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
              {
                "alias": "savedPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": (v13/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageSuccess",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": "currentPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": (v13/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageConflict",
            "abstractKey": null
          },
          (v15/*:: as any*/),
          (v16/*:: as any*/)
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
              {
                "alias": "savedPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": (v21/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageSuccess",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": "currentPage",
                "args": null,
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": (v21/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SaveWikiPageConflict",
            "abstractKey": null
          },
          (v15/*:: as any*/),
          (v16/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "e02f9a6676531222bdcbb36100f7104c",
    "id": "1c6f8b0952a4aa6b865223bfe6e8b3242b7f8dc04da53c6e5531d4bee05cf717",
    "metadata": {},
    "name": "WikiTabSaveMutation",
    "operationKind": "mutation",
    "text": "mutation WikiTabSaveMutation(\n  $input: SaveWikiPageInput!\n) {\n  saveWikiPage(input: $input) {\n    __typename\n    ... on SaveWikiPageSuccess {\n      action\n      revision\n      sha256\n      warnings\n      savedPage: page {\n        ...WikiPageDetail_page\n        ...WikiUnsavedDrafts_page\n        id\n      }\n    }\n    ... on SaveWikiPageConflict {\n      currentPage: page {\n        ...WikiPageDetail_page\n        ...WikiUnsavedDrafts_page\n        id\n      }\n    }\n    ... on SaveWikiPageValidationFailure {\n      message\n    }\n    ... on SaveWikiPageUnavailable {\n      message\n    }\n  }\n}\n\nfragment WikiPageDetail_page on WikiPage {\n  slug\n  file\n  title\n  summary\n  source\n  author\n  created\n  updated\n  revision\n  tags\n  sha256\n  detail {\n    bodyMarkdown\n    outgoingLinks {\n      text\n      kind\n      target\n      raw\n      line\n      exists\n      shape\n    }\n    backlinks\n    lintFindings {\n      kind\n      subject\n      page\n      file\n      line\n      target\n      form\n      reason\n    }\n  }\n}\n\nfragment WikiUnsavedDrafts_page on WikiPage {\n  slug\n  title\n  summary\n  source\n  tags\n  revision\n  sha256\n  detail {\n    bodyMarkdown\n  }\n}\n"
  }
};
})();

(node as any).hash = "7e545a60ae2f079d243446fe444da07d";

export default node;
