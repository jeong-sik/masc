/**
 * @generated SignedSource<<fed88e305ec4daf4b3733809a769ad60>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type WikiLinkKind = "EXTERNAL" | "INVALID_NAME" | "OWN_FILE" | "PAGE" | "UNSUPPORTED" | "%future added value";
export type WikiLintKind = "BROKEN_ARTIFACT_EMBED" | "BROKEN_LINK" | "BROKEN_MEDIA_EMBED" | "BROKEN_WIKI_EMBED" | "HEARSAY_ONLY" | "INVALID_EMBED" | "MISSING_SOURCES" | "ORPHAN" | "ORPHAN_UNCONFIRMED" | "REVISION_LOG_GAP" | "REVISION_LOG_HOLE" | "UNREADABLE_PAGE" | "UNSUPPORTED_EMBED" | "UNSUPPORTED_LINK" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WikiPageDetail_page$data = {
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
  readonly " $fragmentType": "WikiPageDetail_page";
};
export type WikiPageDetail_page$key = {
  readonly " $data"?: WikiPageDetail_page$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiPageDetail_page">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "target",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "line",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "WikiPageDetail_page",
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
            (v1/*:: as any*/),
            (v2/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "raw",
              "storageKey": null
            },
            (v3/*:: as any*/),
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
            (v1/*:: as any*/),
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
            (v0/*:: as any*/),
            (v3/*:: as any*/),
            (v2/*:: as any*/),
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
  "type": "WikiPage",
  "abstractKey": null
};
})();

(node as any).hash = "e6676a4842acb0481a8d4929d32bd92f";

export default node;
